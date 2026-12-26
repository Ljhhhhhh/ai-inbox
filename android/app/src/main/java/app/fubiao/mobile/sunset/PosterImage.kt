package app.fubiao.mobile.sunset

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidPath
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.PathParser
import app.fubiao.mobile.ShareParts
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.common.BitMatrix
import com.google.zxing.qrcode.QRCodeWriter
import java.net.URI
import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

internal enum class PosterStyle(val label: String) { Sea("海面"), Night("夜航"), Plain("素纸") }

/** [shortened]：标题超过四行收了尾。[cut]：正文长过一张图能装下的高度，图上和界面都要说。 */
internal class ReadingPoster(val bitmap: Bitmap, val shortened: Boolean, val cut: Boolean)

private const val ProjectLink = "https://github.com/Ljhhhhhh/ai-inbox"

/** 版本 10。再密的码在手机上就难扫了。 */
private const val MaxModules = 57

internal class PosterLink(val url: String, val caption: String, val modules: BitMatrix)

/** 二维码指向哪里：网址能用就指向原文，否则指向项目主页，说明文字跟着换。 */
internal fun posterLink(source: String): PosterLink {
    fun modules(url: String) = QRCodeWriter().encode(url, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.MARGIN to 0))
    val own = runCatching {
        val uri = URI(source.trim())
        check(uri.scheme.lowercase() in setOf("http", "https") && !uri.rawAuthority.isNullOrBlank())
        val url = uri.toASCIIString()
        PosterLink(url, "扫码看原文", modules(url))
    }.getOrNull()
    return own?.takeIf { it.modules.width <= MaxModules }
        ?: PosterLink(ProjectLink, "先收下，再决定下一步", modules(ProjectLink))
}

/** 二维码一格几个像素：取整，四周各留两格白边。 */
internal fun qrCell(box: Float, modules: Int): Int = (box / (modules + 4)).toInt().coerceAtLeast(1)

/** 图宽 360 格。高到 [MaxHeight] 为止：三倍输出时 15000 像素，约 65 MB。 */
private const val GridWidth = 360f
private const val MaxHeight = 5000f
/** 图尾署名、二维码，加上「放不下了」那一行。 */
private const val FooterRoom = 144f
/** 远超一张图装得下的字数，免得为画不进去的字排版。 */
private const val MaxChars = 20_000
private const val Side = 24f
private const val TextWidth = 312f

private fun fill(color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color }

private fun semibold(): Typeface =
    if (Build.VERSION.SDK_INT >= 28) Typeface.create(Typeface.DEFAULT, 600, false)
    else Typeface.create("sans-serif-medium", Typeface.NORMAL)

/**
 * 三种样式、预览和导出都从这里出来。版面按 360 格排，最后整体放大到 [width] 像素宽，
 * 所以预览和发出去的图换行完全一样；[maxPixels] 给预览省内存。
 */
internal fun renderReadingPoster(parts: ShareParts, style: PosterStyle, width: Int = 1080,
                                 maxPixels: Int = Int.MAX_VALUE): ReadingPoster {
    val c = if (style == PosterStyle.Night) Night else Day
    val blocks = mutableListOf<(Canvas) -> Unit>()
    var y = 0f
    var shortened = false
    var cut = false

    fun paint(size: Float, color: Color, face: Typeface = Typeface.DEFAULT) =
        TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = size; this.color = color.toArgb(); typeface = face }

    /** 行高按整行算，字在行里居中。 */
    fun place(layout: StaticLayout, x: Float, top: Float, extra: Float) {
        blocks += { canvas ->
            canvas.save()
            canvas.translate(x, top + extra / 2)
            layout.draw(canvas)
            canvas.restore()
        }
    }

    fun block(value: String, size: Float, line: Float, color: Color, x: Float = Side) {
        val room = ((MaxHeight - FooterRoom - y) / line).toInt()
        if (cut || room < 1) {
            cut = true
            return
        }
        val text = value.take(MaxChars)
        val paint = paint(size, color)
        val extra = line - paint.getFontMetricsInt(null)
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, (Side + TextWidth - x).toInt())
            .setMaxLines(room).setEllipsize(TextUtils.TruncateAt.END)
            .setLineSpacing(extra, 1f).setIncludePad(false).build()
        val last = layout.lineCount - 1
        if (text.length < value.length || layout.getEllipsisCount(last) > 0 || layout.getLineEnd(last) < text.length) {
            cut = true
        }
        place(layout, x, y, extra)
        y += layout.lineCount * line
    }

    /** 标题最多四行；开头的书名号向左悬出，两行时尽量两行匀称。 */
    fun title(value: String, top: Float): Float {
        val paint = paint(27f, c.ink, semibold())
        val extra = 39f - paint.getFontMetricsInt(null)
        val hang = if (value.first() in "《“「『【（") 13 else 0
        fun wrap(firstShort: Int, text: String = value) =
            StaticLayout.Builder.obtain(text, 0, text.length, paint, TextWidth.toInt() + hang)
                .setMaxLines(4).setEllipsize(TextUtils.TruncateAt.END)
                .setIndents(intArrayOf(0, hang), intArrayOf(firstShort, 0))
                .setLineSpacing(extra, 1f).setIncludePad(false).build()
        var layout = wrap(0)
        // 系统的均衡断行对中文不起作用：有停顿时在最靠近中间的停顿后断行，没有就对半收窄首行。
        if (layout.lineCount == 2) {
            val pause = value.indices.filter { value[it] in "，、：；？！。" && it < value.lastIndex }
                .minByOrNull { kotlin.math.abs(it + 1 - value.length / 2) }
            val split = pause?.let { wrap(0, value.substring(0, it + 1) + "\n" + value.substring(it + 1)) }
            if (split != null && split.lineCount == 2 && split.getEllipsisCount(1) == 0) layout = split
            else {
                val half = ceil((layout.getLineMax(0) + layout.getLineMax(1)) / 2).toInt()
                val even = wrap((layout.width - half).coerceAtLeast(0))
                if (even.lineCount == 2 && even.getEllipsisCount(1) == 0) layout = even
            }
        }
        shortened = layout.getEllipsisCount(layout.lineCount - 1) > 0
        place(layout, Side - hang, top, extra)
        return layout.lineCount * 39f
    }

    val scene: (Canvas) -> Unit
    var waterline = 0f
    if (style == PosterStyle.Plain) {
        val height = if (parts.title.isBlank()) 0f else title(parts.title, 116f)
        y = if (parts.title.isBlank()) 116f else 116f + height + 18f
        scene = { canvas ->
            val line = fill(0xFF78C6BF.toInt()).apply { this.style = Paint.Style.STROKE; strokeWidth = 2.5f }
            canvas.drawPath(seaPath("M0 88Q30 79 60 88T120 88T180 88T240 88T300 88T360 88"), line)
            drawBuoy(canvas, 54f, 88f, 58f, night = false, BuoyPose(rotation = 7f))
        }
    } else {
        val height = if (parts.title.isBlank()) 0f else title(parts.title, 28f)
        // 天空给标题让位，海景整体跟着下移；没有标题也留一行的天。
        val skyText = 28f + maxOf(height, 39f) + 6f
        val unit = GridWidth / SeaPaths.Width
        val top = skyText - 132f * unit
        val horizon = top + 284f * unit
        waterline = top + 330f * unit
        y = waterline + 26f
        scene = { drawPosterSea(it, style == PosterStyle.Night, top, horizon) }
    }

    if (parts.body.isNotBlank()) {
        block(parts.body, 15f, 26f, c.body)
        y += 16f
    }
    if (parts.partialNotice.isNotBlank()) {
        block(parts.partialNotice, 12f, 18f, c.fair)
        y += 10f
    }
    if (parts.summary.isNotBlank()) {
        block(parts.summary, 15f, 26f, c.body)
        y += 16f
    }
    for ((index, point) in parts.points.withIndex()) {
        val top = y
        block(point, 15f, 26f, c.body, x = 46f)
        if (y == top) break
        val number = paint(14f, c.teal, semibold())
        blocks += { it.drawText("${index + 1}", Side, top + 13f - (number.ascent() + number.descent()) / 2, number) }
        y += 10f
    }
    if (cut) {
        val notice = paint(12f, c.sub)
        val top = y
        blocks += { it.drawText("后面的内容图上放不下了", Side, top + 9f - (notice.ascent() + notice.descent()) / 2, notice) }
        y += 28f
    }

    val link = posterLink(parts.source)
    val code = y + 10f
    val height = code + 72f + 24f
    /** 二维码左边这一栏宽 232；返回实际用掉的宽度。 */
    fun label(text: String, top: Float, paint: TextPaint, right: Boolean = false): Float {
        val shown = TextUtils.ellipsize(text, paint, 232f, TextUtils.TruncateAt.END).toString()
        val used = paint.measureText(shown)
        blocks += { it.drawText(shown, if (right) 256f - used else Side, top - (paint.ascent() + paint.descent()) / 2, paint) }
        return used
    }
    label("浮标", code + 21f, paint(14f, c.ink, semibold()))
    val small = paint(12f, c.sub)
    var used = 0f
    if (parts.source.isNotBlank()) {
        val host = runCatching { URI(parts.source).host }.getOrNull().orEmpty().ifBlank { parts.source }
        used = label("原文 $host", code + 43f, small)
    }
    // 说明和原文网站同一行，放不下才换到下一行。
    label(link.caption, code + if (used + 12f + small.measureText(link.caption) <= 232f) 43f else 61f, small, right = true)

    val scale = min(width / GridWidth, sqrt(maxPixels / (GridWidth * height)))
    val bitmap = Bitmap.createBitmap((GridWidth * scale).roundToInt(), (height * scale).roundToInt(), Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bitmap)
    canvas.save()
    canvas.scale(scale, scale)
    canvas.drawColor(c.paper.toArgb())
    scene(canvas)
    if (style != PosterStyle.Plain) drawPaperWave(canvas, waterline, height, c.paper.toArgb())
    blocks.forEach { it(canvas) }
    canvas.drawRoundRect(264f, code, 336f, code + 72f, 8f, 8f, fill(-1))
    canvas.restore()
    // 二维码按整像素画，缩放后格子边缘才不发虚。
    val box = 72f * scale
    val cell = qrCell(box, link.modules.width)
    val inset = (box - cell * link.modules.width) / 2
    val left = (264f * scale + inset).roundToInt()
    val top = (code * scale + inset).roundToInt()
    val dark = fill(Day.ink.toArgb()).apply { isAntiAlias = false }
    for (row in 0 until link.modules.height) for (column in 0 until link.modules.width) {
        if (link.modules[column, row]) canvas.drawRect((left + column * cell).toFloat(), (top + row * cell).toFloat(),
            (left + (column + 1) * cell).toFloat(), (top + (row + 1) * cell).toFloat(), dark)
    }
    return ReadingPoster(bitmap, shortened, cut)
}

private fun seaPath(d: String): Path = PathParser().parsePathString(d).toPath().asAndroidPath()

private fun vertical(start: Float, end: Float, stops: Array<Pair<Float, Color>>) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
    shader = LinearGradient(0f, start, 0f, end, IntArray(stops.size) { stops[it].second.toArgb() },
        FloatArray(stops.size) { stops[it].first }, Shader.TileMode.CLAMP)
}

/** 天、日月、远山、海、浮标和灯塔。颜色与首页海景同一份，几何是 [SeaPaths]。 */
private fun drawPosterSea(canvas: Canvas, night: Boolean, top: Float, horizon: Float) {
    val unit = GridWidth / SeaPaths.Width
    fun shapes(items: List<SeaShape>, alphaScale: Float = 1f) {
        for (shape in items) {
            val paint = fill(shape.color.toInt()).apply {
                alpha = (alpha * shape.alpha * alphaScale).toInt()
                if (shape.stroke > 0f) {
                    style = Paint.Style.STROKE
                    strokeWidth = shape.stroke
                    strokeCap = Paint.Cap.ROUND
                    strokeJoin = Paint.Join.ROUND
                }
            }
            canvas.drawPath(seaPath(shape.d), paint)
        }
    }
    fun inScene(draw: () -> Unit) {
        canvas.save()
        canvas.translate(0f, top)
        canvas.scale(unit, unit)
        draw()
        canvas.restore()
    }
    canvas.drawRect(0f, 0f, GridWidth, horizon + 2f, vertical(0f, horizon + 2f, if (night) NightSkyStops else DaySkyStops))
    inScene {
        if (night) shapes(SeaPaths.Stars)
        val x = if (night) 288f else 281f
        val y = if (night) 197f else 209f
        val radius = if (night) 28f else 41f
        val body = if (night) arrayOf(0f to MoonColor, 1f to MoonColor) else arrayOf(0f to SunTopColor, 1f to SunBottomColor)
        canvas.drawCircle(x, y, radius, vertical(y - radius, y + radius, body))
        shapes(SeaPaths.Clouds, if (night) .1f else 1f)
        // 燕鸥往下挪一点，最高那只才不碰标题末行。
        canvas.translate(0f, 14f)
        shapes(SeaPaths.Terns, if (night) .2f else 1f)
        canvas.translate(0f, -14f)
        shapes(SeaPaths.FarHills, if (night) .35f else 1f)
    }
    val water = if (night) arrayOf(0f to Color(0xFF42707A), .23f to Color(0xFF2A5C6C), .64f to Color(0xFF14465A), 1f to Color(0xFF012A41))
    else SeaWaterStops
    canvas.drawRect(0f, horizon, GridWidth, horizon + 90f, vertical(horizon, horizon + 90f, water))
    inScene {
        shapes(SeaPaths.Ripples, if (night) .35f else 1f)
        if (night) {
            val beam = fill(LampBeamColor.toArgb()).apply {
                shader = LinearGradient(336f, 0f, 176f, 0f, LampBeamColor.copy(alpha = .5f).toArgb(),
                    LampBeamColor.copy(alpha = 0f).toArgb(), Shader.TileMode.CLAMP)
            }
            canvas.drawPath(seaPath("M336 150L176 122L176 204L336 162Z"), beam)
        }
        shapes(SeaPaths.Headland)
        shapes(SeaPaths.Tower)
        shapes(SeaPaths.Trees)
        if (night) canvas.drawRect(333f, 160f, 339f, 172f, fill(LampWindowColor.toArgb()))
    }
    drawBuoy(canvas, 96f, horizon + 30f, 74f, night, BuoyPose(rotation = 7f))
}

/** 纸的上沿是一道浪。 */
private fun drawPaperWave(canvas: Canvas, top: Float, bottom: Float, color: Int) {
    val amp = 4.5f
    fun crest(x: Float) = top + amp + amp * sin(.9f + 2f * PI.toFloat() * x / 150f)
    val path = Path().apply {
        moveTo(0f, bottom)
        var x = 0f
        while (x <= GridWidth + 4f) {
            lineTo(x, crest(x))
            x += 4f
        }
        lineTo(GridWidth + 4f, bottom)
        close()
    }
    canvas.drawPath(path, fill(color))
}
