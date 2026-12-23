package app.shiye.mobile

import android.content.ClipData
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.text.StaticLayout
import android.text.TextPaint
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.time.LocalDate
import java.time.format.DateTimeFormatter

private const val REPOSITORY = "https://github.com/Ljhhhhhh/ai-inbox"
private const val PAPER = 0xFFFBFBF6.toInt()
private const val PINE = 0xFF143E35.toInt()
private const val INK = 0xFF1C302A.toInt()
private const val QUIET = 0xFF60716A.toInt()
private const val ORANGE = 0xFFDA532B.toInt()
private const val RUST = 0xFF9B371E.toInt()
private const val TINT = 0xFFF0F3EA.toInt()
private const val RULE = 0xFFCFDAD0.toInt()

private fun fill(color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color }

private fun type(size: Float, color: Int = INK, bold: Boolean = false, face: Typeface = Typeface.SERIF) =
    TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.LINEAR_TEXT_FLAG or Paint.SUBPIXEL_TEXT_FLAG).apply {
        textSize = size
        this.color = color
        typeface = Typeface.create(face, if (bold) Typeface.BOLD else Typeface.NORMAL)
    }

private fun layout(text: String, paint: TextPaint, width: Int, leading: Float = 0f) =
    StaticLayout.Builder.obtain(text, 0, text.length, paint, width).setLineSpacing(leading, 1f).setIncludePad(false).build()

private fun Canvas.put(text: StaticLayout, x: Float, y: Float) {
    save(); translate(x, y); text.draw(this); restore()
}

/** 分享海报。版式与 macOS 的 SharePoster.swift 一致，固定浅色，宽 360 单位、按 3 倍导出。 */
internal fun renderPoster(record: JSONObject, date: LocalDate = LocalDate.now()): Bitmap {
    val parts = record.shareParts()
    val steps = mutableListOf<(Canvas) -> Unit>()
    var y = 20f

    steps += { canvas ->
        drawMark(canvas, 24f, 20f, 22f)
        canvas.drawText("拾页", 53f, 37f, type(16f, PINE, bold = true))
        canvas.drawText(date.format(DateTimeFormatter.ofPattern("yyyy.MM.dd")), 336f, 35f,
            type(11f, QUIET).apply { textAlign = Paint.Align.RIGHT })
    }
    y += 22f + 22f

    fun text(value: String, paint: TextPaint, leading: Float = 0f, x: Float = 24f, width: Int = 312) {
        val block = layout(value, paint, width, leading)
        val top = y
        steps += { it.put(block, x, top) }
        y += block.height
    }

    val kind = Kind.from(record.str("type"))
    val tag = listOf(kind.label,
        if (parts.idea) "" else Capture.sourceLabel(record.str("source_type")),
        if (parts.idea) "" else record.str("category")).filter { it.isNotBlank() }.joinToString(" · ")
    val dot = y + 8f
    steps += { it.drawCircle(27f, dot, 3f, fill(if (parts.idea) ORANGE else PINE)) }
    text(tag, type(12f, QUIET), x = 37f, width = 299)

    if (parts.title.isNotEmpty()) { y += 10f; text(parts.title, type(23f, PINE, bold = true), 7f) }
    if (parts.body.isNotEmpty()) {
        // 短想法放大当主角，长文按正文排。
        val large = parts.body.length <= 90
        y += 14f
        text(parts.body, type(if (large) 21f else 15f, if (large) PINE else INK), if (large) 10f else 8f)
    }
    if (parts.summary.isNotEmpty()) {
        y += 18f
        val heading = layout("内容提炼", type(13f, PINE, bold = true), 280)
        val body = layout(parts.summary, type(14f), 280, 8f)
        val top = y
        val height = 14f + heading.height + 8f + body.height + 14f
        steps += {
            it.drawRoundRect(RectF(24f, top, 336f, top + height), 12f, 12f, fill(TINT))
            it.put(heading, 40f, top + 14f)
            it.put(body, 40f, top + 14f + heading.height + 8f)
        }
        y += height
    }
    if (parts.points.isNotEmpty()) {
        y += 20f
        text("要点", type(13f, PINE, bold = true))
        y += 10f
        parts.points.forEachIndexed { index, point ->
            val top = y
            val number = type(14f, PINE, bold = true)
            val body = layout(point, type(14f), 286, 6f)
            steps += {
                it.drawText("%02d".format(index + 1), 24f, top + body.getLineBaseline(0), number)
                it.put(body, 50f, top)
            }
            y += body.height + 9f
        }
    }
    if (parts.partialNotice.isNotEmpty()) { y += 14f; text(parts.partialNotice, type(11f, RUST), 4f) }
    val host = runCatching { java.net.URI(parts.source).host }.getOrNull().orEmpty().removePrefix("www.")
    if (host.isNotEmpty()) { y += if (parts.partialNotice.isEmpty()) 14f else 6f; text("原文 $host", type(11f, QUIET)) }

    val footer = y + 18f
    val height = footer + 150f
    steps += { canvas -> drawFooter(canvas, footer) }

    // 很长的内容降低倍率，避免位图超出系统上限。
    val scale = minOf(3f, 12000f / height)
    val bitmap = Bitmap.createBitmap((360 * scale).toInt(), (height * scale).toInt(), Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bitmap)
    canvas.scale(scale, scale)
    canvas.drawColor(PAPER)
    steps.forEach { it(canvas) }
    return bitmap
}

private fun drawMark(canvas: Canvas, x: Float, y: Float, size: Float) {
    canvas.save()
    canvas.translate(x, y)
    canvas.scale(size / 240f, size / 240f)
    canvas.drawPath(Path().apply {
        moveTo(118f, 28f)
        cubicTo(158f, 28f, 202f, 72f, 202f, 112f)
        cubicTo(180f, 113f, 148f, 114f, 132f, 98f)
        cubicTo(116f, 82f, 117f, 50f, 118f, 28f)
        close()
    }, fill(ORANGE))
    canvas.drawPath(Path().apply {
        moveTo(38f, 158f); lineTo(38f, 68f)
        cubicTo(38f, 44f, 54f, 28f, 78f, 28f); lineTo(118f, 28f)
        cubicTo(158f, 28f, 202f, 72f, 202f, 112f); lineTo(202f, 172f)
        cubicTo(202f, 196f, 186f, 212f, 162f, 212f); lineTo(92f, 212f)
    }, fill(PINE).apply {
        style = Paint.Style.STROKE; strokeWidth = 22f
        strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
    })
    canvas.restore()
}

/** 淡彩远山在下，宣传语和二维码在上。 */
private fun drawFooter(canvas: Canvas, top: Float) {
    canvas.save()
    canvas.translate(0f, top)
    canvas.drawCircle(220f, 42f, 16f, fill(ORANGE).apply { alpha = 41 })
    canvas.drawPath(Path().apply {
        moveTo(0f, 112f)
        cubicTo(50f, 100f, 82f, 62f, 128f, 66f)
        cubicTo(172f, 70f, 190f, 98f, 232f, 82f)
        cubicTo(276f, 64f, 300f, 48f, 360f, 62f)
        lineTo(360f, 150f); lineTo(0f, 150f); close()
    }, fill(PINE).apply { alpha = 15 })
    canvas.drawPath(Path().apply {
        moveTo(0f, 138f)
        cubicTo(70f, 130f, 118f, 102f, 176f, 112f)
        cubicTo(232f, 122f, 290f, 86f, 360f, 100f)
        lineTo(360f, 150f); lineTo(0f, 150f); close()
    }, fill(PINE).apply { alpha = 18 })

    val slogan = type(20f, PINE, bold = true)
    canvas.drawText("先收下，", 24f, 60f, slogan)
    canvas.drawText("再决定下一步。", 24f, 88f, slogan)
    canvas.drawText("拾页 · 自托管的个人收件箱", 24f, 110f, type(11.5f, QUIET))
    canvas.drawText(REPOSITORY.removePrefix("https://"), 24f, 126f, type(9.5f, QUIET, face = Typeface.MONOSPACE))

    val card = RectF(240f, 18f, 336f, 128f)
    canvas.drawRoundRect(card, 10f, 10f, fill(android.graphics.Color.WHITE))
    canvas.drawRoundRect(card, 10f, 10f, fill(RULE).apply { style = Paint.Style.STROKE; strokeWidth = 1f })
    val matrix = QRCodeWriter().encode(REPOSITORY, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.MARGIN to 0))
    val cell = 80f / matrix.width
    val module = Paint().apply { color = PINE }
    for (row in 0 until matrix.height) for (column in 0 until matrix.width) {
        if (matrix[column, row]) canvas.drawRect(248f + column * cell, 26f + row * cell,
            248f + (column + 1) * cell, 26f + (row + 1) * cell, module)
    }
    canvas.drawText("扫码看项目", 288f, 120f, type(10f, QUIET).apply { textAlign = Paint.Align.CENTER })
    canvas.restore()
}

@Composable
internal fun PosterDialog(record: JSONObject, show: (String) -> Unit, close: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val colors = ShiyePalette
    var poster by remember { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(Unit) {
        runCatching { withContext(Dispatchers.Default) { renderPoster(record) } }
            .onSuccess { poster = it }
            .onFailure { show("海报生成失败。"); close() }
    }
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(colors.paper).safeDrawingPadding().padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Box(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()), Alignment.TopCenter) {
                val image = poster
                if (image == null) CircularProgressIndicator()
                else {
                    val shape = RoundedCornerShape(14.dp)
                    Image(image.asImageBitmap(), "分享海报预览",
                        Modifier.fillMaxWidth().clip(shape).border(1.dp, colors.rule, shape), contentScale = ContentScale.FillWidth)
                }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                TextButton(close) { Text("关闭", color = colors.quiet) }
                Spacer(Modifier.weight(1f))
                // Android 10 起写相册不需要存储权限；更早的版本走分享面板保存。
                if (Build.VERSION.SDK_INT >= 29) TextButton(enabled = poster != null, onClick = {
                    val image = poster ?: return@TextButton
                    scope.launch {
                        val saved = withContext(Dispatchers.IO) { runCatching { savePoster(context, image) }.isSuccess }
                        show(if (saved) "已保存到相册。" else "保存失败。")
                    }
                }) { Text("保存到相册", color = colors.pine) }
                Button(enabled = poster != null, onClick = {
                    val image = poster ?: return@Button
                    scope.launch {
                        runCatching { sharePoster(context, image) }.onFailure { show("无法打开分享面板。") }
                    }
                }) { Text("分享") }
            }
        }
    }
}

private suspend fun sharePoster(context: Context, image: Bitmap) {
    val uri = withContext(Dispatchers.IO) {
        val file = File(context.cacheDir, "share/shiye-poster.png").apply { parentFile?.mkdirs() }
        file.outputStream().use { check(image.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
    }
    val send = Intent(Intent.ACTION_SEND).setType("image/png")
        .putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    send.clipData = ClipData.newRawUri("分享海报", uri)
    context.startActivity(Intent.createChooser(send, "分享").putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS,
        arrayOf(ComponentName(context, ShareActivity::class.java))))
}

private fun savePoster(context: Context, image: Bitmap) {
    if (Build.VERSION.SDK_INT < 29) return
    val values = ContentValues().apply {
        put(MediaStore.Images.Media.DISPLAY_NAME, "shiye-${System.currentTimeMillis()}.png")
        put(MediaStore.Images.Media.MIME_TYPE, "image/png")
        put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/拾页")
    }
    val uri: Uri = checkNotNull(context.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values))
    runCatching {
        checkNotNull(context.contentResolver.openOutputStream(uri)).use { check(image.compress(Bitmap.CompressFormat.PNG, 100, it)) }
    }.onFailure { context.contentResolver.delete(uri, null, null) }.getOrThrow()
}
