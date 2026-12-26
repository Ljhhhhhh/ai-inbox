package app.fubiao.mobile

import androidx.compose.ui.draw.clip
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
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
        Capture.defaultKind(text)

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
        return store.capture(record).also { if (store.get(Starter.Shared) != "true") store.set(Starter.Shared, "true") }
    }
}
