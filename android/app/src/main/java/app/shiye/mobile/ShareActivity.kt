package app.shiye.mobile

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

data class SharedInput(
    val text: String,
    val title: String,
    val uris: List<Uri>,
    val mimeType: String?
) {
    val url: String = Capture.link(text)
    val defaultKind: Kind = ShareIntake.defaultKind(text, uris.isNotEmpty())
    val sourceBadge: String = ShareIntake.sourceBadge(text, uris.size, mimeType)
    val hasContent: Boolean = text.isNotBlank() || uris.isNotEmpty()
}

object ShareIntake {
    fun normalizeSharedText(rawText: String?, rawHtml: String? = null, rawDataUrl: String? = null): String {
        val text = rawText?.trim().orEmpty()
        if (text.isNotBlank()) return text
        val html = rawHtml?.trim().orEmpty()
        if (html.isNotBlank()) {
            val stripped = html.replace(Regex("<[^>]+>"), " ").replace(Regex("\\s+"), " ").trim()
            if (stripped.isNotBlank()) return stripped
        }
        val dataUrl = rawDataUrl?.trim().orEmpty()
        if (dataUrl.startsWith("http://", ignoreCase = true) || dataUrl.startsWith("https://", ignoreCase = true)) {
            return dataUrl
        }
        return ""
    }

    fun resolveTitle(subject: String?, extraTitle: String?): String =
        subject?.trim().orEmpty().ifBlank { extraTitle?.trim().orEmpty() }

    fun defaultKind(text: String, hasUris: Boolean): Kind =
        if (Capture.link(text).isNotBlank()) Kind.article else Kind.idea

    fun sourceBadge(text: String, uriCount: Int, mimeType: String?): String {
        val url = Capture.link(text)
        if (url.isNotBlank()) {
            val label = Capture.sourceLabel(Capture.source(url))
            return if (label == "X") "来自 X" else label
        }
        if (uriCount > 0) {
            val suffix = if (uriCount > 1) " · $uriCount 项" else ""
            return when {
                mimeType?.startsWith("image/") == true -> "图片$suffix"
                mimeType?.startsWith("audio/") == true -> "音频$suffix"
                mimeType == "application/pdf" -> "PDF$suffix"
                else -> "文件$suffix"
            }
        }
        return "文字"
    }

    fun buildRecord(
        sharedText: String,
        suppliedTitle: String,
        remark: String,
        audioId: String,
        think: Boolean,
        kind: Kind,
        attachments: List<DraftAttachment>
    ): JSONObject {
        val cleanRemark = remark.trim()
        val effectiveText = when {
            sharedText.isBlank() -> cleanRemark
            cleanRemark.isBlank() -> sharedText
            else -> "$sharedText\n\n$cleanRemark"
        }
        val record = Capture.record(effectiveText, suppliedTitle, audioId, think, kind, attachments)
        if (cleanRemark.isNotBlank()) {
            record.put("note", cleanRemark)
        }
        return record
    }

    fun extract(context: Context, intent: Intent): SharedInput {
        val action = intent.action.orEmpty()
        val uris = LinkedHashSet<Uri>()

        if (action == Intent.ACTION_SEND) {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { uris.add(it) }
        } else if (action == Intent.ACTION_SEND_MULTIPLE) {
            @Suppress("DEPRECATION")
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.forEach { uris.add(it) }
        }

        val clip = intent.clipData
        var clipText = ""
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                val item = clip.getItemAt(i)
                item.uri?.let { uri ->
                    if (uri.scheme in listOf("content", "file")) {
                        uris.add(uri)
                    } else if (clipText.isBlank() && uri.scheme in listOf("http", "https")) {
                        clipText = uri.toString()
                    }
                }
                if (clipText.isBlank()) {
                    val text = runCatching { item.coerceToText(context)?.toString() }.getOrNull().orEmpty().trim()
                    if (text.isNotBlank() && !text.startsWith("content://")) {
                        clipText = text
                    }
                }
            }
        }

        val extraText = when (action) {
            Intent.ACTION_PROCESS_TEXT -> intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
            else -> intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        }
        val htmlText = intent.getStringExtra(Intent.EXTRA_HTML_TEXT)
        val dataUrl = intent.dataString
        val text = normalizeSharedText(extraText ?: clipText, htmlText, dataUrl)
        val title = resolveTitle(
            intent.getStringExtra(Intent.EXTRA_SUBJECT),
            intent.getStringExtra(Intent.EXTRA_TITLE)
        )
        return SharedInput(
            text = text,
            title = title,
            uris = uris.toList(),
            mimeType = intent.type
        )
    }

    fun saveShared(
        context: Context,
        store: Store,
        input: SharedInput,
        remark: String,
        kind: Kind,
        think: Boolean
    ): Pair<String, Boolean> {
        var audio = ""
        val attachments = mutableListOf<DraftAttachment>()
        if (input.mimeType?.startsWith("audio/") == true && input.uris.size == 1) {
            val uri = input.uris.first()
            audio = uuid()
            val source = checkNotNull(context.contentResolver.openInputStream(uri)) { "无法读取分享的音频。" }
            val output = store.audio(audio)
            try {
                source.use { stream ->
                    output.outputStream().use { target ->
                        val buffer = ByteArray(65536)
                        var size = 0L
                        while (true) {
                            val read = stream.read(buffer)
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
        } else if (input.uris.isNotEmpty()) {
            val forceImg = input.mimeType?.startsWith("image/") == true
            input.uris.take(MediaImport.MAX_ATTACHMENTS).forEach { uri ->
                attachments.add(MediaImport.importUri(context, store, uri, forceImage = forceImg))
            }
        }
        require(input.text.isNotBlank() || remark.isNotBlank() || audio.isNotEmpty() || attachments.isNotEmpty()) {
            "分享内容为空。"
        }
        val record = buildRecord(input.text, input.title, remark, audio, think, kind, attachments)
        if (audio.isNotBlank()) record.put("audio_mime", input.mimeType)
        return store.capture(record)
    }
}

class ShareActivity : ComponentActivity() {
    private lateinit var store: Store

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        store = Store.of(this)
        val input = ShareIntake.extract(this, intent)
        if (!input.hasContent) {
            Toast.makeText(this, "未识别到可保存的分享内容。", Toast.LENGTH_SHORT).show()
            finish()
            return
        }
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
                ShareSheet(
                    input = input,
                    onCancel = { finish() },
                    onSave = { remark, kind, think, openAfter ->
                        val result = withContext(Dispatchers.IO) {
                            ShareIntake.saveShared(this@ShareActivity, store, input, remark, kind, think)
                        }
                        SyncWorker.enqueue(this@ShareActivity)
                        val message = when {
                            containsNullCharacter(input.text) || containsNullCharacter(input.title) || containsNullCharacter(remark) ->
                                "已保留原文。内容含 U+0000，需修正同步稿。"
                            result.second -> "已有这条记录，已合并到原记录"
                            else -> "已保存到拾页"
                        }
                        Toast.makeText(this@ShareActivity, message, Toast.LENGTH_SHORT).show()
                        if (openAfter) {
                            startActivity(
                                Intent(this@ShareActivity, MainActivity::class.java).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                                    putExtra(MainActivity.EXTRA_OPEN_ROUTE, "detail:${result.first}")
                                }
                            )
                        }
                        finish()
                    }
                )
            }
        }
    }
}

@Composable
private fun ShareSheet(
    input: SharedInput,
    onCancel: () -> Unit,
    onSave: suspend (remark: String, kind: Kind, think: Boolean, openAfter: Boolean) -> Unit
) {
    val scope = rememberCoroutineScope()
    var kind by remember { mutableStateOf(input.defaultKind) }
    var remark by remember { mutableStateOf("") }
    var think by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }

    fun submit(openAfter: Boolean) {
        if (saving) return
        saving = true
        error = ""
        scope.launch {
            runCatching { onSave(remark, kind, think, openAfter) }.onFailure { err ->
                if (err is CancellationException) throw err
                saving = false
                error = err.message ?: "保存失败，请重试。"
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = { if (!saving) onCancel() }
            ),
        contentAlignment = Alignment.BottomCenter
    ) {
        Surface(
            shape = RoundedCornerShape(topStart = 22.dp, topEnd = 22.dp),
            color = ShiyePalette.paper,
            tonalElevation = 4.dp,
            shadowElevation = 12.dp,
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .imePadding()
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = {}
                )
        ) {
            Column(
                modifier = Modifier.padding(horizontal = 20.dp, vertical = 18.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                // Header
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        ShiyeMark(Modifier.size(22.dp))
                        Text(
                            "保存到拾页",
                            style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = ShiyePalette.pine
                        )
                        Surface(
                            color = ShiyePalette.moss,
                            shape = RoundedCornerShape(8.dp)
                        ) {
                            Text(
                                input.sourceBadge,
                                style = MaterialTheme.typography.bodySmall,
                                color = ShiyePalette.pine,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                            )
                        }
                    }
                    IconButton(onClick = { if (!saving) onCancel() }, modifier = Modifier.size(36.dp)) {
                        Icon(Icons.Outlined.Close, "关闭", tint = ShiyePalette.quiet)
                    }
                }

                // Preview card
                Surface(
                    color = ShiyePalette.moss,
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        if (input.title.isNotBlank()) {
                            Text(
                                input.title,
                                style = MaterialTheme.typography.titleMedium,
                                color = ShiyePalette.ink,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        if (input.text.isNotBlank()) {
                            Text(
                                input.text,
                                style = MaterialTheme.typography.bodySmall,
                                color = if (input.title.isNotBlank()) ShiyePalette.quiet else ShiyePalette.ink,
                                maxLines = 3,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        if (input.uris.isNotEmpty()) {
                            Text(
                                "附带 ${input.uris.size} 个媒体/文件，保存后将同步到服务器",
                                style = MaterialTheme.typography.bodySmall,
                                color = ShiyePalette.quiet
                            )
                        }
                    }
                }

                // Kind pills + Think toggle
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    listOf(Kind.article, Kind.idea, Kind.task, Kind.note).forEach { item ->
                        val selected = kind == item
                        Surface(
                            color = if (selected) ShiyePalette.pine else ShiyePalette.paper,
                            border = BorderStroke(1.dp, if (selected) ShiyePalette.pine else ShiyePalette.rule),
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier
                                .heightIn(min = 36.dp)
                                .clickable(enabled = !saving) { kind = item }
                        ) {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier.padding(horizontal = 11.dp, vertical = 6.dp)
                            ) {
                                Text(
                                    item.label,
                                    style = MaterialTheme.typography.bodySmall.copy(
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal
                                    ),
                                    color = if (selected) ShiyePalette.onPine else ShiyePalette.quiet
                                )
                            }
                        }
                    }
                    Spacer(Modifier.weight(1f))
                    Surface(
                        color = if (think) ShiyePalette.moss else ShiyePalette.paper,
                        border = BorderStroke(1.dp, if (think) ShiyePalette.pine else ShiyePalette.rule),
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier
                            .heightIn(min = 36.dp)
                            .clickable(enabled = !saving) { think = !think }
                    ) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
                        ) {
                            Text(
                                if (think) "✓ 主动思考" else "仅保存",
                                style = MaterialTheme.typography.bodySmall.copy(
                                    fontWeight = if (think) FontWeight.SemiBold else FontWeight.Normal
                                ),
                                color = if (think) ShiyePalette.pine else ShiyePalette.quiet
                            )
                        }
                    }
                }

                // Optional remark
                OutlinedTextField(
                    value = remark,
                    onValueChange = { remark = it },
                    enabled = !saving,
                    singleLine = false,
                    maxLines = 3,
                    placeholder = { Text("加一句备注（可选）…", color = ShiyePalette.quiet) },
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth()
                )

                if (error.isNotBlank()) {
                    Text(error, color = ShiyePalette.rust, style = MaterialTheme.typography.bodySmall)
                }

                // Action buttons
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    OutlinedButton(
                        onClick = { submit(openAfter = true) },
                        enabled = !saving,
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp)
                    ) {
                        Text("保存并打开")
                    }
                    Button(
                        onClick = { submit(openAfter = false) },
                        enabled = !saving,
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.weight(1.25f).heightIn(min = 48.dp)
                    ) {
                        if (saving) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp).padding(end = 6.dp),
                                strokeWidth = 2.dp,
                                color = ShiyePalette.onPine
                            )
                        }
                        Text(if (saving) "正在保存…" else "保存到拾页")
                    }
                }
            }
        }
    }
}
