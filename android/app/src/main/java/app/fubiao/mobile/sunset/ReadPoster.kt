package app.fubiao.mobile.sunset

import android.content.ClipData
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.os.Build
import android.provider.MediaStore
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.PageSize
import androidx.compose.foundation.pager.PagerState
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import app.fubiao.mobile.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.min
import kotlin.math.sin

/** 本机记住上次选的样式。 */
private const val StyleKey = "share_style"
private const val PreviewPixels = 4_000_000
private val PreviewWidth = 262.dp
private val PreviewHeight = 430.dp

/** 一张预览和它画的是什么；内容换了，旧图留着等新图。 */
private class Preview(val parts: ShareParts, val poster: ReadingPoster)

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
    val parts = remember(selected) { selected?.takeIf { selectedText.isNotBlank() }?.toShareParts() }
    val remembered = remember {
        PosterStyle.entries.firstOrNull { it.name == DevicePrefs.readShareStyle(app.context) } ?: PosterStyle.Sea
    }
    val pager = rememberPagerState(remembered.ordinal) { PosterStyle.entries.size }
    val previews = remember { mutableStateMapOf<PosterStyle, Preview>() }
    var failed by remember(parts) { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var documentImage by remember { mutableStateOf<Bitmap?>(null) }
    val motion = remember { PosterMotion() }
    val previewPixels = with(LocalDensity.current) { PreviewWidth.roundToPx() }

    LaunchedEffect(parts) {
        val wanted = parts ?: return@LaunchedEffect
        // 先出正在看的样式，再出两边。
        for (style in PosterStyle.entries.sortedBy { abs(it.ordinal - pager.currentPage) }) {
            if (previews[style]?.parts == wanted) continue
            try {
                previews[style] = Preview(wanted, withContext(Dispatchers.Default) {
                    renderReadingPoster(wanted, style, previewPixels, PreviewPixels)
                })
            } catch (failure: CancellationException) {
                throw failure
            } catch (_: Exception) {
                failed = true
            } catch (_: OutOfMemoryError) {
                failed = true
            }
        }
    }
    LaunchedEffect(pager) {
        snapshotFlow { pager.settledPage }.collect {
            withContext(Dispatchers.IO) { DevicePrefs.writeShareStyle(app.context, PosterStyle.entries[it].name) }
        }
    }
    LaunchedEffect(Unit) { motion.enter(motionOff()) }

    /** 导出时才画全尺寸。 */
    fun export(use: suspend (Bitmap) -> Unit) {
        val wanted = parts ?: return
        val style = PosterStyle.entries[pager.currentPage]
        if (busy) return
        busy = true
        scope.launch {
            try {
                val image = try {
                    withContext(Dispatchers.Default) { renderReadingPoster(wanted, style).bitmap }
                } catch (failure: CancellationException) {
                    throw failure
                } catch (_: Exception) {
                    null
                } catch (_: OutOfMemoryError) {
                    null
                }
                if (image == null) app.warn("没能生成图片，可以先发文字") else use(image)
            } finally {
                busy = false
            }
        }
    }
    fun saved() {
        app.say("已存到相册", act = null)
        scope.launch { motion.sink(motionOff()) }
    }
    val createDocument = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("image/png")) { uri ->
        val image = documentImage
        documentImage = null
        if (uri != null && image != null) scope.launch {
            val stored = withContext(Dispatchers.IO) { runCatching {
                checkNotNull(app.context.contentResolver.openOutputStream(uri)).use {
                    check(image.compress(Bitmap.CompressFormat.PNG, 100, it))
                }
            }.isSuccess }
            if (stored) saved() else app.warn("没能保存海报")
        }
    }
    val ready = parts != null && !busy

    TidePage(app, "分享这一页", { app.back() }, dock = if (content == null) null else ({
        FlowRow(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            TideSoft("存图", Modifier.heightIn(min = 50.dp), enabled = ready) {
                export { image ->
                    if (Build.VERSION.SDK_INT < 29) {
                        documentImage = image
                        createDocument.launch("浮标.png")
                    } else {
                        val stored = withContext(Dispatchers.IO) { runCatching { saveReadingPoster(app.context, image) }.isSuccess }
                        if (stored) saved() else app.warn("没能存到相册，请再试一次")
                    }
                }
            }
            TideSoft("发文字", Modifier.heightIn(min = 50.dp), enabled = selectedText.isNotBlank() && !busy) {
                runCatching { app.context.startActivity(readingChooser(app.context, Intent(Intent.ACTION_SEND)
                    .setType("text/plain").putExtra(Intent.EXTRA_TEXT, selectedText))) }
                    .onFailure { app.warn("没能打开分享") }
            }
            TidePrimary("发出去", Modifier.weight(1f).widthIn(min = 120.dp).heightIn(min = 50.dp), enabled = ready) {
                export { image ->
                    try {
                        shareReadingImage(app.context, image)
                    } catch (failure: CancellationException) {
                        throw failure
                    } catch (_: Exception) {
                        app.warn("没能打开分享")
                    }
                }
            }
        }
    })) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val viewport = maxHeight
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally) {
                if (content == null) {
                    Say("没有可分享的内容", 22f, Modifier.padding(top = 60.dp, start = Margin, end = Margin).semantics { heading() },
                        strong = true, align = TextAlign.Center)
                    Say((share as ReadShareResult.Unavailable).reason, 16f, Modifier.padding(horizontal = Margin, vertical = 12.dp),
                        color = palette.sub, align = TextAlign.Center, line = 28f / 16f)
                    return@Column
                }
                FitFirst(viewport - 8.dp, {
                    PosterPreviews(pager, motion, previews, when {
                        parts == null -> "还没选要分享的内容。"
                        failed -> "没能生成预览，可以先发文字。"
                        else -> "正在生成海报"
                    })
                }) {
                    StyleDots(pager) { scope.launch { pager.animateScrollToPage(it) } }
                    FlowRow(Modifier.fillMaxWidth().padding(horizontal = 20.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        fields.forEach { field ->
                            val included = field.isSelected(mask)
                            // 最后一项不能取消。
                            ContentPill(field.label, included, enabled = !included || mask != field.bit) { picked = mask xor field.bit }
                        }
                    }
                    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
                        @Composable
                        fun note(text: String, color: Color = palette.sub) = Say(text, 12.5f, Modifier.padding(top = 4.dp),
                            color = color, line = 20f / 12.5f)
                        note("你的备注、对话和内容判断不会带出去")
                        if (content.omittedNotice.isNotBlank()) note(content.omittedNotice +
                            if ("核对" in content.omittedNotice) "。" else "。发出去前请看一眼。", palette.fair)
                        val shown = previews[PosterStyle.entries[pager.currentPage]]?.poster
                        if (shown?.cut == true) note("内容太长，图上没放完。发文字可以带上所选全文。", palette.fair)
                        else if (shown?.shortened == true) note("图上的标题有省略。发文字可以带上所选全文。")
                    }
                }
            }
        }
    }
}

/** 进来时图从下面浮起、晃一下；存好以后往下一沉。只做一次。 */
private class PosterMotion {
    val rise = Animatable(0f)
    val appear = Animatable(0f)
    private val entering = Animatable(0f)
    private val sinking = Animatable(0f)

    suspend fun enter(still: Boolean) {
        if (still) {
            rise.snapTo(1f)
            appear.snapTo(1f)
            return
        }
        kotlinx.coroutines.coroutineScope {
            launch { delay(60); rise.animateTo(1f, spring(.74f, 240f, .001f)) }
            launch { appear.animateTo(1f, tween(200, 60)) }
            launch { entering.animateTo(1600f, tween(1600, easing = LinearEasing)) }
        }
    }

    suspend fun sink(still: Boolean) {
        if (still) return
        sinking.snapTo(0f)
        sinking.animateTo(1400f, tween(1400, easing = LinearEasing))
    }

    /** 下沉的位移，dp。 */
    fun dip(): Float {
        val t = sinking.value
        return if (t <= 0f || t >= 820f) 0f else 18f * sin(2f * PI.toFloat() * t / 820f) * exp(-t / 380f)
    }

    fun sway(): Float = BuoyMotion.sway(entering.value - 160f, 2.6f, 560f, 1440f, 900f) +
        BuoyMotion.sway(sinking.value, 2.2f, 420f, 1400f, 700f)
}

/** 预览就是要发出去的那张图：窗宽固定，长图在窗里上下滑。 */
@Composable
private fun PosterPreviews(pager: PagerState, motion: PosterMotion, previews: Map<PosterStyle, Preview>, waiting: String) {
    BoxWithConstraints(Modifier.fillMaxWidth().heightIn(max = PreviewHeight).fillMaxHeight()) {
        HorizontalPager(pager, Modifier.fillMaxSize(), pageSize = PageSize.Fixed(PreviewWidth),
            contentPadding = PaddingValues(horizontal = ((maxWidth - PreviewWidth) / 2).coerceAtLeast(0.dp)),
            pageSpacing = 14.dp, beyondViewportPageCount = 2) { page ->
            val style = PosterStyle.entries[page]
            Box(Modifier.fillMaxSize().graphicsLayer {
                val position = pager.currentPage + pager.currentPageOffsetFraction
                val away = page - position
                val near = min(1f, abs(away))
                // 跟着手势歪一点，停下摆正。
                val lean = sin(PI.toFloat() * (position - floor(position))) *
                    (if (pager.targetPage < pager.settledPage) 3f else -3f)
                rotationZ = (motion.sway() + lean) * (1f - near * .4f) + away.coerceIn(-1f, 1f) * 1.2f
                scaleX = 1f - near * .08f
                scaleY = scaleX
                translationY = ((1f - motion.rise.value) * 260f + near * 6f + motion.dip()).dp.toPx()
                alpha = motion.appear.value
            }, contentAlignment = Alignment.Center) {
                Crossfade(previews[style]?.poster, animationSpec = tween(160), label = "poster") { poster ->
                    if (poster == null) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Say(waiting, 14f, color = tones.sub, align = TextAlign.Center)
                    } else Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Box(Modifier.width(PreviewWidth).padding(horizontal = 1.dp)
                            .shadow(6.dp, RoundedCornerShape(18.dp)).clip(RoundedCornerShape(18.dp))
                            .verticalScroll(rememberScrollState())) {
                            val image = remember(poster) { poster.bitmap.asImageBitmap() }
                            Image(image, "${style.label}样式的分享图预览",
                                Modifier.fillMaxWidth().aspectRatio(image.width.toFloat() / image.height),
                                contentScale = ContentScale.FillBounds)
                        }
                    }
                }
            }
        }
    }
}

private val StyleSwatches = mapOf(
    PosterStyle.Sea to arrayOf(0f to Color(0xFFD9F1F5), .3f to Color(0xFFD9F1F5), .55f to Color(0xFFFFE4BD),
        .56f to Color(0xFF359FA6), 1f to Color(0xFF359FA6)),
    PosterStyle.Night to arrayOf(0f to Color(0xFF0A233A), .3f to Color(0xFF0A233A), .55f to Color(0xFFD3816E),
        .56f to Color(0xFF14465A), 1f to Color(0xFF14465A)),
    PosterStyle.Plain to arrayOf(0f to Color.White, .6f to Color.White, .61f to Color(0xFFCFE6E0),
        .66f to Color(0xFFCFE6E0), .67f to Color.White, 1f to Color.White),
)

@Composable
private fun StyleDots(pager: PagerState, pick: (Int) -> Unit) {
    val c = tones
    Row(Modifier.padding(top = 4.dp).selectableGroup(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        PosterStyle.entries.forEach { style ->
            val on = pager.currentPage == style.ordinal
            Column(Modifier.sizeIn(minWidth = 48.dp).selectable(on, role = Role.RadioButton) { pick(style.ordinal) }
                .padding(vertical = 2.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Box(Modifier.size(40.dp).border(2.dp, if (on) c.fill else c.line, CircleShape).padding(4.dp)
                    .clip(CircleShape).background(Brush.verticalGradient(colorStops = StyleSwatches.getValue(style))))
                Say(style.label, 12f, color = if (on) c.teal else c.sub, strong = on, line = 1.5f)
            }
        }
    }
}

/** 可多选的内容胶囊，外观同 [TideChips]。 */
@Composable
private fun ContentPill(label: String, included: Boolean, enabled: Boolean, toggle: () -> Unit) {
    val c = tones
    Box(Modifier.clip(CircleShape).toggleable(included, enabled = enabled, role = Role.Checkbox) { toggle() }
        .sizeIn(minWidth = 48.dp, minHeight = 48.dp).padding(vertical = 6.dp)
        .clip(CircleShape).background(if (included) c.mint else c.field).padding(horizontal = 13.dp, vertical = 7.dp),
        contentAlignment = Alignment.Center) {
        Say(label, 13.5f, color = if (included) c.teal else c.sub, strong = included, line = 20f / 13.5f)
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

private fun readingChooser(context: Context, send: Intent): Intent =
    Intent.createChooser(send, "分享").putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS,
        arrayOf(ComponentName(context, ShareInActivity::class.java)))

private suspend fun shareReadingImage(context: Context, image: Bitmap) {
    val uri = withContext(Dispatchers.IO) {
        val dir = File(context.cacheDir, "share").apply { mkdirs() }
        val file = File.createTempFile("fubiao-poster-", ".png", dir)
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
    val name = "fubiao-${System.currentTimeMillis()}.png"
    val values = ContentValues().apply {
        put(MediaStore.Images.Media.DISPLAY_NAME, name)
        put(MediaStore.Images.Media.MIME_TYPE, "image/png")
        put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/浮标")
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
