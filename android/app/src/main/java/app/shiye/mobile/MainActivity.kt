package app.shiye.mobile

import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    private val quickCapture by viewModels<QuickCapture>()
    private lateinit var store: Store
    private lateinit var network: Network
    private lateinit var voice: Voice
    private var destination by mutableStateOf("")
    private var destinationCount by mutableStateOf(0)
    private var foreground by mutableStateOf(false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        store = Store.of(this)
        network = Network(this)
        voice = Voice(this)
        enableEdgeToEdge()
        setContent {
            val revision by store.changes.collectAsState()
            val themeMode = remember(revision) { ThemeMode.from(store.get("theme_mode")) }
            val darkTheme = when (themeMode) {
                ThemeMode.dark -> true
                ThemeMode.light -> false
                ThemeMode.system -> isSystemInDarkTheme()
            }
            DisposableEffect(darkTheme) {
                val barStyle = if (darkTheme) {
                    SystemBarStyle.dark(Color.TRANSPARENT)
                } else {
                    SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                }
                enableEdgeToEdge(statusBarStyle = barStyle, navigationBarStyle = barStyle)
                onDispose {}
            }
            ShiyeTheme(darkTheme = darkTheme) {
                ShiyeApp(store, network, voice, quickCapture, destination, destinationCount, foreground)
            }
        }
        if (savedInstanceState == null) receive(intent)
        SyncWorker.periodic(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receive(intent)
    }

    override fun onResume() {
        super.onResume()
        foreground = true
        Reminders.refresh(this)
        SyncWorker.enqueue(this)
    }

    override fun onPause() {
        foreground = false
        super.onPause()
    }

    override fun onDestroy() {
        voice.close()
        super.onDestroy()
    }

    private fun receive(intent: Intent) {
        if (intent.action == Reminders.OPEN) {
            destination = "detail:" + intent.data?.lastPathSegment.orEmpty()
            destinationCount++
            return
        }
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty()
        val title = intent.getStringExtra(Intent.EXTRA_SUBJECT).orEmpty()
        lifecycleScope.launch {
            runCatching {
                val result = withContext(Dispatchers.IO) {
                    var audio = ""
                    val attachments = mutableListOf<DraftAttachment>()
                    val uris: List<android.net.Uri> = when (intent.action) {
                        Intent.ACTION_SEND -> {
                            @Suppress("DEPRECATION")
                            listOfNotNull(intent.getParcelableExtra<android.net.Uri>(Intent.EXTRA_STREAM))
                        }
                        Intent.ACTION_SEND_MULTIPLE -> {
                            @Suppress("DEPRECATION")
                            intent.getParcelableArrayListExtra<android.net.Uri>(Intent.EXTRA_STREAM).orEmpty()
                        }
                        else -> emptyList()
                    }
                    if (intent.type?.startsWith("audio/") == true && uris.size == 1) {
                        val uri = uris.first()
                        audio = uuid()
                        val source = checkNotNull(contentResolver.openInputStream(uri))
                        val output = store.audio(audio)
                        try {
                            source.use { input ->
                                output.outputStream().use { target ->
                                    val buffer = ByteArray(65536)
                                    var size = 0L
                                    while (true) {
                                        val read = input.read(buffer)
                                        if (read < 0) break
                                        size += read
                                        require(size <= 200L * 1024 * 1024) { "音频超过 200 MiB，无法收录。" }
                                        target.write(buffer, 0, read)
                                    }
                                }
                            }
                        } catch (ex: Exception) {
                            output.delete()
                            throw ex
                        }
                    } else if (uris.isNotEmpty()) {
                        val forceImg = intent.type?.startsWith("image/") == true
                        uris.take(MediaImport.MAX_ATTACHMENTS).forEach { uri ->
                            attachments.add(MediaImport.importUri(this@MainActivity, store, uri, forceImage = forceImg))
                        }
                    }
                    require(text.isNotBlank() || audio.isNotEmpty() || attachments.isNotEmpty()) { "分享内容为空。" }
                    val record = Capture.record(text, title, audio, false, Kind.idea, attachments)
                    if (audio.isNotBlank()) record.put("audio_mime", intent.type)
                    store.capture(record)
                }
                destination = "detail:" + result.first
                destinationCount++
                val message = when {
                    containsNullCharacter(text) || containsNullCharacter(title) -> "已保留原文。内容含 U+0000，需修正同步稿。"
                    result.second -> "已收录，打开原记录"
                    else -> "已收下，保存在本机"
                }
                Toast.makeText(this@MainActivity, message, Toast.LENGTH_SHORT).show()
                SyncWorker.enqueue(this@MainActivity)
            }.onFailure {
                if (it is kotlinx.coroutines.CancellationException) throw it
                Toast.makeText(this@MainActivity, it.message ?: "未能保存分享内容。", Toast.LENGTH_LONG).show()
            }
        }
    }
}
