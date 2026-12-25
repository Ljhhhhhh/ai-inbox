package app.shiye.mobile.sunset

import android.content.ClipData
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.provider.MediaStore
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.layout.Layout
import androidx.core.content.FileProvider
import androidx.core.content.res.ResourcesCompat
import app.shiye.mobile.*
import app.shiye.mobile.R
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import kotlin.math.ceil
import java.io.File
import java.net.URI

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PosterPage(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val palette = tones
    val scope = rememberCoroutineScope()
    // 预览、导出图和纯文本都只读这一份，别处不再回读记录。
    val share = remember(record) { buildReadShare(record) }
    val content = (share as? ReadShareResult.Ready)?.content
    val fields = content?.availableFields.orEmpty()
    // -1 表示还没自己挑过，跟着默认走。
    var picked by rememberSaveable(id) { mutableStateOf(-1) }
    val mask = if (picked < 0) content?.defaultMask ?: 0 else picked
    val selected = remember(content, mask) { content?.select(mask) }
    val selectedText = selected?.toPlainText().orEmpty()
    var choosing by rememberSaveable(id) { mutableStateOf(false) }
    var preview by remember(selected) { mutableStateOf<ReadingPoster?>(null) }
    var error by remember(selected) { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var documentImage by remember { mutableStateOf<Bitmap?>(null) }
    val createDocument = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("image/png")) { uri ->
        val poster = documentImage
        documentImage = null
        if (uri != null && poster != null) scope.launch {
            val stored = withContext(Dispatchers.IO) { runCatching {
                checkNotNull(app.context.contentResolver.openOutputStream(uri)).use {
                    check(poster.compress(Bitmap.CompressFormat.PNG, 100, it))
                }
            }.isSuccess }
            if (stored) app.say("海报已保存", act = null) else app.warn("没能保存海报")
        }
    }

    LaunchedEffect(selected) {
        val chosen = selected
        if (chosen != null && selectedText.isNotBlank()) {
            try {
                preview = withContext(Dispatchers.Default) { renderReadingPoster(app.context, chosen.toShareParts()) }
            } catch (failure: CancellationException) {
                throw failure
            } catch (_: Exception) {
                error = "没能生成预览，可以先发文字。"
            }
        }
    }
    val outer = if (palette.dark) palette.skyLow else Color(0xFFDDE7E1)
    val note = if (palette.dark) palette.quiet else Color(0xFF3F544A)
    PlainPage(app, outer) {
        // 图缩到一屏放得下，「发出去」首屏完整可见。
        BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.statusBars.union(WindowInsets.displayCutout))
            .navigationBarsPadding()) {
            val viewport = maxHeight
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Margin)
                .padding(bottom = 16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                BackArrow(Modifier.align(Alignment.Start).offset(x = -BackInset))
                if (content == null) {
                    Say("没有可分享的内容", 22f, Modifier.padding(top = 60.dp).semantics { heading() }, strong = true,
                        align = TextAlign.Center)
                    Say((share as ReadShareResult.Unavailable).reason, 16f, Modifier.padding(top = 12.dp), color = note,
                        align = TextAlign.Center, line = 28f / 16f)
                    return@Column
                }
                val poster = preview?.bitmap
                FitFirst(viewport - 64.dp, {
                    if (poster != null) {
                        Image(poster.asImageBitmap(), "分享海报预览", Modifier.widthIn(max = 300.dp)
                            .aspectRatio(poster.width.toFloat() / poster.height),
                            contentScale = androidx.compose.ui.layout.ContentScale.FillBounds)
                    } else {
                        val status = if (selectedText.isEmpty()) "还没选要分享的内容。" else error.ifBlank { "正在生成海报" }
                        Say(status, 16f, Modifier.padding(vertical = 30.dp), color = note)
                    }
                }) {
                Say("你的备注、对话和内容判断不会带出去。", 15f, Modifier.padding(top = 16.dp), color = note,
                    align = TextAlign.Center, line = 24f / 15f)
                if (content.omittedNotice.isNotBlank()) Say(content.omittedNotice + if ("核对" in content.omittedNotice) "。" else "。发出去前请看一眼。", 14f,
                    Modifier.padding(top = 8.dp), color = palette.fair, align = TextAlign.Center)
                if (preview?.shortened == true) Say("海报上有省略。只发文字可以带上所选全文。", 14f,
                    Modifier.padding(top = 8.dp), color = note, align = TextAlign.Center)
                FlowRow(Modifier.padding(top = 16.dp).width(300.dp), horizontalArrangement = Arrangement.spacedBy(12.dp),
                    itemVerticalAlignment = Alignment.CenterVertically) {
                    Act("发出去", enabled = poster != null && !busy, width = 104.dp) {
                        if (poster == null) return@Act
                        busy = true
                        scope.launch {
                            try {
                                shareReadingImage(app.context, poster)
                            } catch (failure: CancellationException) {
                                throw failure
                            } catch (_: Exception) {
                                app.warn("没能打开分享")
                            } finally {
                                busy = false
                            }
                        }
                    }
                    Quiet("存到相册", enabled = poster != null && !busy) {
                        if (poster == null) return@Quiet
                        if (Build.VERSION.SDK_INT < 29) {
                            documentImage = poster
                            createDocument.launch("拾页.png")
                        } else {
                            busy = true
                            scope.launch {
                                val stored = withContext(Dispatchers.IO) {
                                    runCatching { saveReadingPoster(app.context, poster) }.isSuccess
                                }
                                busy = false
                                if (stored) app.say("已存到相册", act = null) else app.warn("没能存到相册，请再试一次")
                            }
                        }
                    }
                    if (fields.isNotEmpty()) Quiet("选内容") { choosing = true }
                    Quiet("只发文字", enabled = selectedText.isNotBlank() && !busy) {
                        runCatching { app.context.startActivity(readingChooser(app.context, Intent(Intent.ACTION_SEND)
                            .setType("text/plain").putExtra(Intent.EXTRA_TEXT, selectedText))) }
                            .onFailure { app.warn("没能打开分享") }
                    }
                }
                }
            }
        }
    }
    if (choosing) Paper({ choosing = false }) {
        Say("带上哪些内容？", 23f, Modifier.semantics { heading() }, strong = true)
        fields.forEach { field ->
            val included = field.isSelected(mask)
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp)
                .toggleable(included, role = Role.Checkbox) { picked = mask xor field.bit },
                horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Checkbox(included, onCheckedChange = null, colors = CheckboxDefaults.colors(
                    checkedColor = palette.act, uncheckedColor = palette.quiet, checkmarkColor = palette.onAct))
                Say(field.label, 16f)
            }
        }
        Act("看预览") { choosing = false }
    }
}

/**
 * 先量下面的字和按钮，图用剩下的高度缩放，按钮就留在首屏。
 * 字太大、剩下不足 200 dp 时图不再缩，整页滚动。
 */
@Composable
private fun FitFirst(height: Dp, image: @Composable () -> Unit, rest: @Composable ColumnScope.() -> Unit) = Layout(
    contents = listOf(image, { Column(horizontalAlignment = Alignment.CenterHorizontally, content = rest) })
) { (top, below), constraints ->
    val loose = constraints.copy(minWidth = 0, minHeight = 0)
    val under = below.map { it.measure(loose) }
    val room = (height.roundToPx() - under.sumOf { it.height }).coerceAtLeast(200.dp.roundToPx())
    val over = top.map { it.measure(loose.copy(maxHeight = room)) }
    layout(constraints.maxWidth, (over + under).sumOf { it.height }) {
        var y = 0
        (over + under).forEach { it.place((constraints.maxWidth - it.width) / 2, y); y += it.height }
    }
}

private const val ProjectLink = "https://github.com/Ljhhhhhh/ai-inbox"
private data class ReadingPoster(val bitmap: Bitmap, val shortened: Boolean)

/** 画板 45G 的两道山，坐标是 300×500 海报内的坐标。 */
private val PosterFar = listOf(Knot(-6f, 372f, right = 20f, slope = -.3f), Knot(70f, 336f, 18f, 16f), Knot(150f, 372f, 34f, 18f),
    Knot(214f, 344f, 14f, 24f), Knot(306f, 380f, 46f, slope = .2f))
private val PosterNear = listOf(Knot(-6f, 398f, right = 26f, slope = .2f), Knot(84f, 412f, 38f, 44f), Knot(220f, 380f, 62f, 30f),
    Knot(306f, 394f, 30f, slope = .24f))

private fun posterRidge(knots: List<Knot>, floor: Float) = Path().apply {
    moveTo(knots.first().x, knots.first().y)
    knots.zipWithNext { a, b ->
        cubicTo(a.x + a.right, a.y + a.slope * a.right, b.x - b.left, b.y - b.slope * b.left, b.x, b.y)
    }
    lineTo(knots.last().x, floor)
    lineTo(knots.first().x, floor)
    close()
}

/** 预览和导出取同一张位图，选项只改变实际画进去的内容。 */
private fun renderReadingPoster(context: Context, parts: ShareParts): ReadingPoster {
    // 收图的人没有选深色：导出固定用日间色，画板也只有日间。
    val c = Day
    val kai = ResourcesCompat.getFont(context, R.font.shiye_kai_medium) ?: Typeface.SERIF
    val blocks = mutableListOf<(Canvas) -> Unit>()
    var y = 28f
    var bottom = y
    var shortened = false
    /** 行高和设计稿一样按整行算，字在行里居中。[hang] 是首行开头书名号向左悬出的量。 */
    fun block(value: String, size: Float, line: Float, color: Int, maxLines: Int, face: Typeface = Typeface.DEFAULT,
              x: Float = 24f, hang: Int = 0, balanced: Boolean = false) {
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = size; this.color = color; typeface = face }
        val extra = line - paint.getFontMetricsInt(null)
        val left = x - hang
        fun wrap(firstShort: Int) = StaticLayout.Builder.obtain(value, 0, value.length, paint, (276f - left).toInt())
            .setMaxLines(maxLines).setEllipsize(TextUtils.TruncateAt.END)
            .setIndents(intArrayOf(0, hang), intArrayOf(firstShort, 0))
            .setLineSpacing(extra, 1f).setIncludePad(false).build()
        var layout = wrap(0)
        // 系统的均衡断行对中文不起作用：两行标题按总宽对半收窄首行（画板首行较短，也免得末行落单），禁则仍由系统管。
        if (balanced && layout.lineCount == 2) {
            val half = ceil((layout.getLineMax(0) + layout.getLineMax(1)) / 2).toInt()
            val even = wrap((layout.width - half).coerceAtLeast(0))
            if (even.lineCount == 2 && even.getEllipsisCount(1) == 0) layout = even
        }
        shortened = shortened || layout.getEllipsisCount(layout.lineCount - 1) > 0
        val top = y
        blocks += { canvas ->
            canvas.save()
            canvas.translate(left, top + extra / 2)
            layout.draw(canvas)
            canvas.restore()
        }
        y += layout.lineCount * line
        bottom = y
    }
    if (parts.title.isNotBlank()) {
        block(parts.title, 28f, 42f, c.ink.toArgb(), 7, kai, hang = if (parts.title.first() in "《“「『【（") 13 else 0, balanced = true)
        y += 22f
    }
    if (parts.body.isNotBlank()) {
        block(parts.body, 20f, 32f, c.ink.toArgb(), 28, kai)
        y += 18f
    }
    if (parts.partialNotice.isNotBlank()) {
        block(parts.partialNotice, 12f, 18f, c.fair.toArgb(), 8)
        y += 10f
    }
    if (parts.summary.isNotBlank()) {
        block(parts.summary, 14f, 24f, c.ink.toArgb(), 16)
        y += 17f
    }
    if (parts.points.size > 6) shortened = true
    parts.points.take(6).forEach { point ->
        val top = y
        blocks += { it.drawCircle(28.5f, top + 11.5f, 2.5f, posterPaint(c.act.toArgb())) }
        block(point, 14f, 24f, c.ink.toArgb(), 12, x = 40f)
        y += 7f
    }
    if (parts.source.isNotBlank()) {
        y += 16f
        val source = runCatching { URI(parts.source).host }.getOrNull().orEmpty().ifBlank { parts.source }
        block("原文 $source", 12f, 18f, c.quiet.toArgb(), 4)
    }
    // 标准 300×500；内容长了山脚跟着往下走。
    val height = maxOf(500f, bottom + 208f)
    val scale = minOf(3f, 11000f / height)
    val bitmap = Bitmap.createBitmap((300 * scale).toInt().coerceAtLeast(1), (height * scale).toInt(), Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bitmap)
    canvas.scale(scale, scale)
    canvas.clipPath(Path().apply { addRoundRect(RectF(0f, 0f, 300f, height), 20f, 20f, Path.Direction.CW) })
    canvas.drawColor(0xFFF9FBF8.toInt())
    blocks.forEach { it(canvas) }
    canvas.translate(0f, height - 500f)
    drawReadingFooter(canvas)
    return ReadingPoster(bitmap, shortened)
}

private fun posterPaint(color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color }

private fun drawReadingFooter(canvas: Canvas) {
    val c = Day
    fun gradient(top: Float, bottom: Float, from: Int, to: Int, stop: Float = 1f) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(0f, top, 0f, bottom, intArrayOf(from, to), floatArrayOf(0f, stop), Shader.TileMode.CLAMP)
    }
    canvas.drawPath(posterRidge(PosterFar, 460f), gradient(336f, 460f, c.far.toArgb(), c.far.copy(alpha = 0f).toArgb()))
    canvas.drawCircle(219f, 377f, 29f, gradient(348f, 406f, c.sunHigh.toArgb(), c.sun.toArgb(), .72f))
    canvas.drawPath(posterRidge(PosterNear, 500f), gradient(378f, 560f, c.near.toArgb(), c.nearLow.toArgb(), .5f))
    fun line(text: String, x: Float, top: Float, height: Float, size: Float, color: Int, face: Typeface) {
        val paint = posterPaint(color).apply { textSize = size; typeface = face }
        canvas.drawText(text, x, top + height / 2 - (paint.ascent() + paint.descent()) / 2, paint)
    }
    line("拾页", 24f, 442f, 22f, 15f, c.onNear.toArgb(), Typeface.create("sans-serif-medium", Typeface.NORMAL))
    line("先收下，再决定下一步", 24f, 464f, 18f, 12f, 0xFFC6D9CF.toInt(), Typeface.DEFAULT)
    canvas.drawRoundRect(RectF(234f, 438f, 282f, 486f), 7f, 7f, posterPaint(Day.onAct.toArgb()))
    val matrix = QRCodeWriter().encode(ProjectLink, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.MARGIN to 0))
    val cell = 38f / matrix.width
    val module = posterPaint(Day.ink.toArgb())
    for (row in 0 until matrix.height) for (column in 0 until matrix.width) {
        if (matrix[column, row]) canvas.drawRect(239f + column * cell, 443f + row * cell,
            239f + (column + 1) * cell, 443f + (row + 1) * cell, module)
    }
}

private fun readingChooser(context: Context, send: Intent): Intent =
    Intent.createChooser(send, "分享").putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS,
        arrayOf(ComponentName(context, ShareInActivity::class.java)))

private suspend fun shareReadingImage(context: Context, image: Bitmap) {
    val uri = withContext(Dispatchers.IO) {
        val dir = File(context.cacheDir, "share").apply { mkdirs() }
        val file = File.createTempFile("shiye-poster-", ".png", dir)
        try {
            file.outputStream().use { check(image.compress(Bitmap.CompressFormat.PNG, 100, it)) }
            FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        } catch (failure: Exception) {
            file.delete()
            throw failure
        }
    }
    val send = Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    send.clipData = ClipData.newRawUri("分享海报", uri)
    context.startActivity(readingChooser(context, send))
}

private fun saveReadingPoster(context: Context, image: Bitmap) {
    val resolver = context.contentResolver
    val name = "shiye-${System.currentTimeMillis()}.png"
    val values = ContentValues().apply {
        put(MediaStore.Images.Media.DISPLAY_NAME, name)
        put(MediaStore.Images.Media.MIME_TYPE, "image/png")
        put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/拾页")
        put(MediaStore.Images.Media.IS_PENDING, 1)
    }
    val uri = checkNotNull(resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values))
    try {
        checkNotNull(resolver.openOutputStream(uri)).use { check(image.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        check(resolver.update(uri, ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }, null, null) == 1)
    } catch (failure: Exception) {
        resolver.delete(uri, null, null)
        throw failure
    }
}
