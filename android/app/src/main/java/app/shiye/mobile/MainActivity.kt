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
            Edition.App(darkTheme, store, network, voice, quickCapture, destination, destinationCount, foreground)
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
        quickCapture.reload()
        // 新版把提醒扫描挪出界面线程，登记完再排同步。
        if (BuildConfig.BUILD_TYPE == "sunset") {
            val app = applicationContext
            lifecycleScope.launch(Dispatchers.IO) { Reminders.refresh(app); SyncWorker.enqueue(app) }
        } else {
            Reminders.refresh(this)
            SyncWorker.enqueue(this)
        }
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
        // 经清单里的别名进来的是外部调用（新版只把别名对外开放）：只打开应用，不认路由，也不收录。
        if (intent.component?.className.let { it != null && it != MainActivity::class.java.name }) return
        val openRoute = intent.getStringExtra(EXTRA_OPEN_ROUTE).orEmpty()
        if (openRoute.isNotBlank()) {
            destination = openRoute
            destinationCount++
            return
        }
        if (intent.action == Reminders.OPEN) {
            destination = "detail:" + intent.data?.lastPathSegment.orEmpty()
            destinationCount++
            return
        }
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return
        val input = ShareIntake.extract(this, intent)
        lifecycleScope.launch {
            runCatching {
                val result = withContext(Dispatchers.IO) {
                    ShareIntake.saveShared(this@MainActivity, store, input, "", input.defaultKind, false)
                }
                destination = "detail:" + result.first
                destinationCount++
                val message = when {
                    containsNullCharacter(input.text) || containsNullCharacter(input.title) -> "已保留原文。内容含 U+0000，需修正同步稿。"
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

    companion object {
        const val EXTRA_OPEN_ROUTE = "app.shiye.mobile.OPEN_ROUTE"
    }
}
