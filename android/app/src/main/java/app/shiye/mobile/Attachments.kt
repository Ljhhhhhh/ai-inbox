package app.shiye.mobile

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import kotlin.math.max
import kotlin.math.roundToInt

data class DraftAttachment(
    val id: String,
    val kind: String,
    val filename: String,
    val mimeType: String,
    val byteSize: Long,
    val sha256: String,
    val durationMs: Long? = null
) {
    fun encode(): JSONObject = json(
        "id" to id,
        "kind" to kind,
        "filename" to filename,
        "mime_type" to mimeType,
        "byte_size" to byteSize,
        "sha256" to sha256,
        "state" to "pending"
    ).apply {
        durationMs?.takeIf { it > 0L }?.let { put("duration_ms", it) }
    }

    fun toWireJson(): JSONObject = json(
        "id" to id,
        "kind" to kind,
        "filename" to filename,
        "mime_type" to mimeType,
        "byte_size" to byteSize,
        "sha256" to sha256
    ).apply {
        durationMs?.takeIf { it > 0L }?.let { put("duration_ms", it) }
    }

    companion object {
        fun decode(obj: JSONObject): DraftAttachment? {
            val id = obj.str("id")
            val kind = obj.str("kind")
            if (id.isBlank() || kind.isBlank()) return null
            return DraftAttachment(
                id = id,
                kind = kind,
                filename = obj.str("filename").ifBlank { "file" },
                mimeType = obj.str("mime_type").ifBlank { "application/octet-stream" },
                byteSize = obj.optLong("byte_size"),
                sha256 = obj.str("sha256"),
                durationMs = obj.optLong("duration_ms").takeIf { it > 0L }
            )
        }

        fun decodeList(array: JSONArray?): List<DraftAttachment> {
            if (array == null) return emptyList()
            return (0 until array.length()).mapNotNull { i ->
                array.optJSONObject(i)?.let(::decode)
            }
        }
    }
}

internal object MediaImport {
    const val MAX_ATTACHMENT_BYTES = 200L * 1024 * 1024
    const val MAX_ATTACHMENTS = 20
    private const val MAX_IMAGE_DIM = 2048
    private const val JPEG_QUALITY = 82

    fun createCameraTarget(context: Context): Pair<File, Uri> {
        val dir = File(context.cacheDir, "camera").apply { mkdirs() }
        val file = File(dir, "photo_${System.currentTimeMillis()}.jpg")
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        return file to uri
    }

    fun importCameraFile(store: Store, rawFile: File): DraftAttachment {
        require(rawFile.isFile && rawFile.length() > 0L) { "拍照文件为空。" }
        val id = uuid()
        val dest = store.attachment(id)
        try {
            val compressed = compressImageFile(rawFile, dest)
            if (!compressed) {
                rawFile.copyTo(dest, overwrite = true)
            }
            require(dest.length() in 1..MAX_ATTACHMENT_BYTES) { "图片超过 200 MiB 上限。" }
            val hash = sha256(dest)
            val name = "photo_${System.currentTimeMillis() / 1000}.jpg"
            return DraftAttachment(id, "image", name, "image/jpeg", dest.length(), hash)
        } catch (ex: Exception) {
            dest.delete()
            throw ex
        } finally {
            rawFile.delete()
        }
    }

    fun importUri(context: Context, store: Store, uri: Uri, forceImage: Boolean = false): DraftAttachment {
        val resolver = context.contentResolver
        val origName = queryDisplayName(context, uri) ?: "file_${System.currentTimeMillis() / 1000}"
        val origMime = resolver.getType(uri)?.takeIf { it.isNotBlank() }
            ?: guessMimeFromName(origName)
            ?: if (forceImage) "image/jpeg" else "application/octet-stream"
        val isImage = forceImage || origMime.startsWith("image/")
        val id = uuid()
        val dest = store.attachment(id)
        try {
            var finalName = origName
            var finalMime = origMime
            if (isImage && origMime != "image/gif") {
                val compressed = compressImageUri(context, uri, dest)
                if (compressed) {
                    val base = origName.substringBeforeLast('.', origName).ifBlank { "image" }
                    finalName = "$base.jpg"
                    finalMime = "image/jpeg"
                } else {
                    copyUriToFile(context, uri, dest)
                }
            } else {
                copyUriToFile(context, uri, dest)
            }
            require(dest.length() > 0L) { "「$finalName」为空文件，无法上传。" }
            require(dest.length() <= MAX_ATTACHMENT_BYTES) { "「$finalName」超过 200 MiB 上限。" }
            return DraftAttachment(
                id = id,
                kind = if (isImage) "image" else "file",
                filename = finalName,
                mimeType = finalMime,
                byteSize = dest.length(),
                sha256 = sha256(dest)
            )
        } catch (ex: Exception) {
            dest.delete()
            throw ex
        }
    }

    private fun copyUriToFile(context: Context, uri: Uri, dest: File) {
        val input = checkNotNull(context.contentResolver.openInputStream(uri)) { "无法读取所选文件。" }
        input.use { src ->
            dest.outputStream().use { out ->
                val buffer = ByteArray(65536)
                var total = 0L
                while (true) {
                    val read = src.read(buffer)
                    if (read < 0) break
                    total += read
                    require(total <= MAX_ATTACHMENT_BYTES) { "文件超过 200 MiB 上限。" }
                    out.write(buffer, 0, read)
                }
            }
        }
    }

    private fun compressImageUri(context: Context, uri: Uri, dest: File): Boolean = runCatching {
        val bitmap: Bitmap? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val source = ImageDecoder.createSource(context.contentResolver, uri)
            ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val maxSide = max(info.size.width, info.size.height)
                if (maxSide > MAX_IMAGE_DIM) {
                    val scale = MAX_IMAGE_DIM.toFloat() / maxSide.toFloat()
                    decoder.setTargetSize(
                        max(1, (info.size.width * scale).roundToInt()),
                        max(1, (info.size.height * scale).roundToInt())
                    )
                }
            }
        } else {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            val sample = computeInSampleSize(bounds.outWidth, bounds.outHeight, MAX_IMAGE_DIM)
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
        }
        if (bitmap == null) return false
        try {
            val scaled = scaleDownIfNeeded(bitmap, MAX_IMAGE_DIM)
            try {
                dest.outputStream().use { out ->
                    scaled.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, out)
                }
                dest.length() > 0L
            } finally {
                if (scaled !== bitmap) scaled.recycle()
            }
        } finally {
            bitmap.recycle()
        }
    }.getOrDefault(false)

    private fun compressImageFile(rawFile: File, dest: File): Boolean = runCatching {
        val bitmap: Bitmap? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val source = ImageDecoder.createSource(rawFile)
            ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val maxSide = max(info.size.width, info.size.height)
                if (maxSide > MAX_IMAGE_DIM) {
                    val scale = MAX_IMAGE_DIM.toFloat() / maxSide.toFloat()
                    decoder.setTargetSize(
                        max(1, (info.size.width * scale).roundToInt()),
                        max(1, (info.size.height * scale).roundToInt())
                    )
                }
            }
        } else {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(rawFile.absolutePath, bounds)
            val sample = computeInSampleSize(bounds.outWidth, bounds.outHeight, MAX_IMAGE_DIM)
            BitmapFactory.decodeFile(rawFile.absolutePath, BitmapFactory.Options().apply { inSampleSize = sample })
        }
        if (bitmap == null) return false
        try {
            val scaled = scaleDownIfNeeded(bitmap, MAX_IMAGE_DIM)
            try {
                dest.outputStream().use { out ->
                    scaled.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, out)
                }
                dest.length() > 0L
            } finally {
                if (scaled !== bitmap) scaled.recycle()
            }
        } finally {
            bitmap.recycle()
        }
    }.getOrDefault(false)

    private fun scaleDownIfNeeded(bitmap: Bitmap, maxDim: Int): Bitmap {
        val maxSide = max(bitmap.width, bitmap.height)
        if (maxSide <= maxDim) return bitmap
        val scale = maxDim.toFloat() / maxSide.toFloat()
        val w = max(1, (bitmap.width * scale).roundToInt())
        val h = max(1, (bitmap.height * scale).roundToInt())
        return Bitmap.createScaledBitmap(bitmap, w, h, true)
    }

    fun decodeThumb(file: File, maxDim: Int = 360): Bitmap? = runCatching {
        if (!file.isFile) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        val sample = computeInSampleSize(bounds.outWidth, bounds.outHeight, maxDim)
        BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply { inSampleSize = sample })
    }.getOrNull()

    private fun computeInSampleSize(width: Int, height: Int, maxDim: Int): Int {
        var sample = 1
        val maxSide = max(width, height)
        while (maxSide / sample > maxDim * 2) {
            sample *= 2
        }
        return sample
    }

    fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(65536)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                digest.update(buf, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun queryDisplayName(context: Context, uri: Uri): String? = runCatching {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0)?.takeIf { it.isNotBlank() } else null
        }
    }.getOrNull() ?: uri.lastPathSegment?.substringAfterLast('/')

    private fun guessMimeFromName(name: String): String? {
        val ext = name.substringAfterLast('.', "").lowercase()
        if (ext.isBlank()) return null
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
    }

    fun formatBytes(bytes: Long): String = when {
        bytes < 1024L -> "${bytes} B"
        bytes < 1024L * 1024L -> String.format("%.1f KB", bytes / 1024.0)
        else -> String.format("%.1f MB", bytes / (1024.0 * 1024.0))
    }

    fun openFileExternally(context: Context, source: File, filename: String, mimeType: String, show: (String) -> Unit) {
        runCatching {
            val safeName = filename.replace("/", "_").ifBlank { "attachment" }
            val dir = File(context.cacheDir, "open_attachments").apply { mkdirs() }
            val copy = File(dir, safeName)
            source.copyTo(copy, overwrite = true)
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", copy)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mimeType.ifBlank { "*/*" })
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(intent, "打开附件"))
        }.onFailure {
            show("没有找到可打开此文件的应用。")
        }
    }
}

@Composable
internal fun DraftAttachmentsBar(
    attachments: List<DraftAttachment>,
    store: Store,
    enabled: Boolean = true,
    onRemove: (DraftAttachment) -> Unit
) {
    if (attachments.isEmpty()) return
    val palette = ShiyePalette
    Row(
        Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 12.dp, vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        attachments.forEach { att ->
            if (att.kind == "image") {
                val bitmap by produceState<Bitmap?>(null, att.id) {
                    value = withContext(Dispatchers.IO) { MediaImport.decodeThumb(store.attachment(att.id), 240) }
                }
                Box(Modifier.size(56.dp)) {
                    Box(
                        Modifier
                            .matchParentSize()
                            .clip(RoundedCornerShape(8.dp))
                            .background(palette.elevated)
                            .border(0.5.dp, palette.rule, RoundedCornerShape(8.dp)),
                        contentAlignment = Alignment.Center
                    ) {
                        if (bitmap != null) {
                            Image(
                                bitmap!!.asImageBitmap(),
                                contentDescription = att.filename,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.matchParentSize()
                            )
                        } else {
                            Text("图", color = palette.quiet, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                    if (enabled) {
                        Box(
                            Modifier
                                .align(Alignment.TopEnd)
                                .padding(2.dp)
                                .size(18.dp)
                                .clip(CircleShape)
                                .background(Color.Black.copy(alpha = 0.65f))
                                .clickable(role = Role.Button) { onRemove(att) },
                            contentAlignment = Alignment.Center
                        ) {
                            Text("×", color = Color.White, style = MaterialTheme.typography.labelSmall)
                        }
                    }
                }
            } else {
                Row(
                    Modifier
                        .height(48.dp)
                        .clip(RoundedCornerShape(8.dp))
                        .background(palette.elevated)
                        .border(0.5.dp, palette.rule, RoundedCornerShape(8.dp))
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Column(Modifier.widthIn(max = 150.dp)) {
                        Text(
                            att.filename,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            color = palette.ink,
                            style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium)
                        )
                        Text(
                            MediaImport.formatBytes(att.byteSize),
                            color = palette.quiet,
                            style = MaterialTheme.typography.labelSmall
                        )
                    }
                    if (enabled) {
                        Text(
                            "×",
                            color = palette.quiet,
                            style = MaterialTheme.typography.titleSmall,
                            modifier = Modifier
                                .clip(CircleShape)
                                .clickable(role = Role.Button) { onRemove(att) }
                                .padding(horizontal = 4.dp)
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun AttachmentsGallery(
    attachments: List<JSONObject>,
    store: Store,
    network: Network,
    show: (String) -> Unit
) {
    val visible = remember(attachments) { attachments.filter { it.str("kind") != "audio" } }
    if (visible.isEmpty()) return
    val images = remember(visible) { visible.filter { it.str("kind") == "image" } }
    val files = remember(visible) { visible.filter { it.str("kind") == "file" } }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val palette = ShiyePalette
    var previewing by remember { mutableStateOf<JSONObject?>(null) }
    var openingId by remember { mutableStateOf("") }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (images.isNotEmpty()) {
            FlowRow(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                images.forEach { att ->
                    val attId = att.str("id")
                    val bitmap by produceState<Bitmap?>(null, attId) {
                        value = withContext(Dispatchers.IO) {
                            val local = store.attachment(attId)
                            if (local.isFile) MediaImport.decodeThumb(local, 420)
                            else {
                                val thumb = runCatching { network.downloadThumbnail(attId) }.getOrNull()
                                thumb?.let { MediaImport.decodeThumb(it, 420) }
                            }
                        }
                    }
                    Box(
                        Modifier
                            .size(if (images.size == 1) 180.dp else 104.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(palette.elevated)
                            .border(0.5.dp, palette.rule, RoundedCornerShape(10.dp))
                            .clickable(role = Role.Button) { previewing = att },
                        contentAlignment = Alignment.Center
                    ) {
                        if (bitmap != null) {
                            Image(
                                bitmap!!.asImageBitmap(),
                                contentDescription = att.str("filename"),
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.matchParentSize()
                            )
                        } else {
                            Text("图片", color = palette.quiet, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                }
            }
        }
        files.forEach { att ->
            val attId = att.str("id")
            val filename = att.str("filename").ifBlank { "文件" }
            val size = att.optLong("byte_size")
            val state = att.str("state")
            val extractState = att.str("extract_state")
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .background(palette.elevated)
                    .border(0.5.dp, palette.rule, RoundedCornerShape(10.dp))
                    .clickable(enabled = openingId != attId, role = Role.Button) {
                        openingId = attId
                        scope.launch {
                            runCatching {
                                withContext(Dispatchers.IO) {
                                    val local = store.attachment(attId)
                                    if (local.isFile) local else network.downloadAttachment(attId)
                                }
                            }.onSuccess { file ->
                                MediaImport.openFileExternally(context, file, filename, att.str("mime_type"), show)
                            }.onFailure {
                                show(it.message ?: "无法下载附件。")
                            }
                            openingId = ""
                        }
                    }
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        filename,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        color = palette.ink,
                        style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium)
                    )
                    val meta = buildList {
                        if (size > 0) add(MediaImport.formatBytes(size))
                        if (state.isNotBlank() && state != "ready") add("等待上传")
                        else if (extractState == "succeeded") add("已提取文本")
                    }.joinToString(" · ")
                    if (meta.isNotBlank()) Meta(meta)
                }
                if (openingId == attId) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = palette.pine)
                } else {
                    Text("打开", color = palette.pine, style = MaterialTheme.typography.labelLarge)
                }
            }
        }
    }

    previewing?.let { att ->
        ImageLightboxDialog(att, store, network) { previewing = null }
    }
}

@Composable
private fun ImageLightboxDialog(att: JSONObject, store: Store, network: Network, onDismiss: () -> Unit) {
    val attId = att.str("id")
    var scale by remember(attId) { mutableFloatStateOf(1f) }
    var offsetX by remember(attId) { mutableFloatStateOf(0f) }
    var offsetY by remember(attId) { mutableFloatStateOf(0f) }
    val bitmap by produceState<Bitmap?>(null, attId) {
        value = withContext(Dispatchers.IO) {
            val file = store.attachment(attId).takeIf { it.isFile }
                ?: runCatching { network.downloadAttachment(attId) }.getOrNull()
                ?: runCatching { network.downloadThumbnail(attId) }.getOrNull()
            file?.let { MediaImport.decodeThumb(it, 2048) }
        }
    }
    val extracted = att.str("extracted_text")

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(
            Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.94f))
                .statusBarsPadding()
                .navigationBarsPadding()
        ) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    att.str("filename").ifBlank { "图片" },
                    Modifier.weight(1f),
                    color = Color.White,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.titleSmall
                )
                TextButton(onClick = onDismiss) { Text("关闭", color = Color.White) }
            }
            Box(
                Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .pointerInput(attId) {
                        detectTransformGestures { _, pan, zoom, _ ->
                            val next = (scale * zoom).coerceIn(1f, 4f)
                            scale = next
                            if (next > 1f) {
                                offsetX += pan.x
                                offsetY += pan.y
                            } else {
                                offsetX = 0f
                                offsetY = 0f
                            }
                        }
                    },
                contentAlignment = Alignment.Center
            ) {
                if (bitmap != null) {
                    Image(
                        bitmap!!.asImageBitmap(),
                        contentDescription = att.str("filename"),
                        contentScale = ContentScale.Fit,
                        modifier = Modifier
                            .fillMaxSize()
                            .graphicsLayer(scaleX = scale, scaleY = scale, translationX = offsetX, translationY = offsetY)
                    )
                } else {
                    CircularProgressIndicator(color = Color.White)
                }
            }
            if (extracted.isNotBlank()) {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .heightIn(max = 160.dp)
                        .background(Color.Black.copy(alpha = 0.65f))
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = 16.dp, vertical = 10.dp)
                ) {
                    Text("识图结果", color = Color.White.copy(alpha = 0.7f), style = MaterialTheme.typography.labelSmall)
                    Spacer(Modifier.height(4.dp))
                    Text(extracted, color = Color.White.copy(alpha = 0.92f), style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
}
