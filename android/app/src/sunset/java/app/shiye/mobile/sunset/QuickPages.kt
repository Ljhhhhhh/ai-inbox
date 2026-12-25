package app.shiye.mobile.sunset

import android.content.Intent
import android.graphics.Color.TRANSPARENT
import android.os.Bundle
import android.view.WindowManager
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.activity.compose.BackHandler
import androidx.activity.compose.PredictiveBackHandler
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ExitToApp
import androidx.compose.material.icons.outlined.Close
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import app.shiye.mobile.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

/** 盖在别的应用或桌面上的一页，做完就走。 */
abstract class OverlayActivity : ComponentActivity() {
    private lateinit var voice: Voice
    private val quick: QuickCapture by viewModels()

    @Composable
    internal abstract fun Content(app: AppState)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        val store = Store.of(this)
        val network = Network(this)
        voice = Voice(this)
        enableEdgeToEdge()
        setContent {
            val revision by store.changes.collectAsState()
            val theme by produceState(ThemeMode.system, revision) {
                value = withContext(Dispatchers.IO) { ThemeMode.from(store.get("theme_mode")) }
            }
            val dark = when (theme) {
                ThemeMode.dark -> true
                ThemeMode.light -> false
                ThemeMode.system -> isSystemInDarkTheme()
            }
            val scope = rememberCoroutineScope()
            val app = remember { AppState(this, store, network, voice, quick, scope) }
            ObserveSunsetData(app)
            KeepWhenLeaving(app.recorder)
            val life = LocalLifecycleOwner.current.lifecycle
            DisposableEffect(life) {
                val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_RESUME) app.returned++ }
                life.addObserver(observer)
                onDispose { life.removeObserver(observer) }
            }
            LaunchedEffect(dark) {
                // 底下是深色的近山，导航栏图标一直用浅色。
                enableEdgeToEdge(if (dark) SystemBarStyle.dark(TRANSPARENT) else SystemBarStyle.light(TRANSPARENT, TRANSPARENT), SystemBarStyle.dark(TRANSPARENT))
            }
            // 「看看」这类跳转交给主界面。
            LaunchedEffect(app.route) { if (app.route != AppState.Home) { open(app.route); finish() } }
            SunsetTheme(dark) { Content(app) }
        }
    }

    protected fun open(route: String) = startActivity(Intent(this, MainActivity::class.java).putExtra(MainActivity.EXTRA_OPEN_ROUTE, route)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP))

    override fun onDestroy() {
        if (::voice.isInitialized) voice.close()
        super.onDestroy()
    }
}

/** 从桌面小组件进来：说一句或写一句，收下就回桌面。 */
class QuickCaptureActivity : OverlayActivity() {
    @Composable
    override fun Content(app: AppState) {
        val c = tones
        val sun = remember { SunState().apply { quick = true } }
        val now = rememberNow()
        var writing by rememberSaveable { mutableStateOf(intent.action != CaptureActivity.VOICE) }
        SideEffect { sun.editor = writing }
        val session = rememberWriteSession(app.quick)
        val canSubmit by remember(app.quick) { derivedStateOf { app.quick.draft.canSubmit } }
        val pending = rememberPendingVoices(app, sun)
        var saved by rememberSaveable { mutableStateOf(false) }
        var opening by remember { mutableStateOf(false) }
        fun openMain() {
            open(AppState.Home)
            finish()
        }
        suspend fun keep(audio: String, duration: Long): Boolean = pending.keep(audio, duration).also {
            saved = it
            if (opening) openMain()
        }
        LaunchedEffect(opening, app.receipt) {
            if (opening && app.receipt?.good == false && pending.items.isEmpty()) opening = false
        }

        val paper = remember { Animatable(0f) }
        LaunchedEffect(Unit) {
            launch { if (motionOff()) paper.snapTo(1f) else HomeMotion.quickPaper.play(paper, 1f) }
            launch { sun.arrive() }
            if (!writing && pending.reload().isEmpty()) sun.wake = true
        }
        QuickReceipts(app)
        LaunchedEffect(app.receipt, app.primer, saved) {
            val receipt = app.receipt ?: return@LaunchedEffect
            if (app.primer.isNotBlank() || !saved) return@LaunchedEffect
            if (!motionOff()) {
                delay(2640)
                if (app.receipt == receipt) finish()
            }
        }
        fun close() {
            if (!opening && !sun.working && !session.importing && !app.quick.busy) {
                app.recorder.finishOrCancel(cancel = false)
                finish()
            }
        }
        BackHandler { close() }
        val alpha = paper.value
        val veil = Brush.verticalGradient(0f to c.skyTop.copy(alpha = .94f * alpha),
            .5f to c.skyTop.copy(alpha = .98f * alpha), 1f to c.skyTop.copy(alpha = alpha))
        val failed = pending.items
        val role = when {
            saved -> SunRole.Tap("已收下", enabled = false) { null }
            writing -> SunRole.Tap("点一下收下", enabled = canSubmit && !session.importing && !opening && !app.quick.busy) {
                when (session.submit(app, writeTime(app.quick.draft, now))) {
                    null -> null
                    is SunsetCaptureResult.Failed -> false
                    else -> { saved = true; writing = false; true }
                }
            }
            else -> SunRole.Speak("按住说话", ::keep)
        }
        fun openFromHere() {
            if (opening || sun.working || session.importing || app.quick.busy) return
            opening = true
            if (app.recorder.recording) {
                app.receipt = null
                app.recorder.finishOrCancel(cancel = false)
            } else app.scope.launch {
                session.leaving = true
                val draft = app.quick.draft
                val ready = !writing || withContext(Dispatchers.IO) {
                    sunsetStorageResult { app.store.saveSunsetDraft(draft, draft.generation) }.getOrDefault(false)
                }
                if (ready) openMain()
                else {
                    session.leaving = false
                    opening = false
                    session.message = "草稿还没存好，请再试一次"
                }
            }
        }
        HillPage(app, role, if (writing) emptyList() else listOf(HillAction("不要了") { close() }), state = sun,
            tools = if (writing) ({
                // 独占一行：类型按钮吃掉剩下的宽度，字放大了在它里面收紧，不折行。
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    IconAct(Icons.Outlined.Close, "关掉", tint = c.ink) { close() }
                    WriteTools(app, session, ink = c.quiet, compact = true)
                    Spacer(Modifier.weight(1f))
                    IconAct(Icons.AutoMirrored.Outlined.ExitToApp, "打开拾页", tint = c.act) { openFromHere() }
                }
            }) else null, background = veil, row = writing) {
            Column(Modifier.fillMaxSize()) {
                // 写字时关闭和「打开拾页」在键盘上那一行。
                if (!writing) TopRow(::close, icon = Icons.Outlined.Close, label = "关掉") {
                    Quiet("打开拾页") { openFromHere() }
                }
                when {
                    writing -> key(session.generation) { WriteArea(app, session, Modifier.weight(1f).fillMaxWidth(), now, top = 12.dp) }
                    failed.isNotEmpty() -> Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(top = 24.dp)) {
                        PendingVoiceRows(app, pending, retry = ::keep)
                        Quiet("改成写一句", Modifier.padding(start = Margin)) { writing = true }
                    }
                    !saved -> Box(Modifier.weight(1f).fillMaxWidth().clickable(remember { MutableInteractionSource() }, null, onClickLabel = "改成写一句") { if (!app.recorder.recording) writing = true }) {
                        Column(Modifier.padding(horizontal = Margin).padding(top = 24.dp)) {
                            Say("写一句，或贴个链接", 21f, color = c.hint, line = 1.42f)
                            if (app.data.everPaired) ThinkChip(!app.quick.draft.thinkOff, Modifier.padding(top = 14.dp),
                                enabled = !app.recorder.recording && !app.quick.busy) { on -> session.edit(app.quick) { it.copy(thinkOff = !on) } }
                        }
                    }
                }
            }
        }
        if (app.primer.isNotBlank()) NotifyPaper(app, app.primer) { app.primer = "" }
    }
}

/** 分享来的东西是什么，一句话说清。 */
internal fun sharedFrom(badge: String, link: Boolean): String {
    val name = badge.replace(" · ", "，").removePrefix("来自 ")
    return if (!link || name == "网页") name else "链接，来自" + (if (name.firstOrNull()?.code?.let { it < 128 } == true) " " else "") + name
}

/** 标题折两行时，开关和备注也都在第一眼里（按 347×754 dp 核对）。 */
private val ShareHeight = 560.dp

/** 从别的应用分享进来：看一眼是什么，点一下收下，回去接着看。 */
class ShareInActivity : OverlayActivity() {
    @Composable
    override fun Content(app: AppState) {
        val c = tones
        val sun = remember { SunState().apply { share = true } }
        val lift = rememberLift()
        val density = LocalDensity.current
        val input by produceState<ShareDraft?>(null) { value = ShareImport.read(this@ShareInActivity, intent) }
        val loaded = input
        val submission = rememberSaveable { uuid() }
        var selectedKind by rememberSaveable { mutableStateOf<String?>(null) }
        val kind = selectedKind?.let(Kind::from) ?: loaded?.defaultKind ?: Kind.note
        var remark by rememberSaveable { mutableStateOf("") }
        var think by rememberSaveable { mutableStateOf(true) }
        var error by rememberSaveable { mutableStateOf("") }
        var partial by rememberSaveable { mutableStateOf<String?>(null) }
        var saving by rememberSaveable { mutableStateOf(false) }
        var savedId by rememberSaveable { mutableStateOf("") }
        val scope = rememberCoroutineScope()
        var closing by remember { mutableStateOf(false) }
        var sheetHeight by remember { mutableFloatStateOf(with(density) { ShareHeight.toPx() }) }
        val dismissThresholdPx = with(density) { 72.dp.toPx() }
        val dismissVelocityPx = with(density) { 400.dp.toPx() }
        val slide = remember { Animatable(1f) }
        val shade = remember { Animatable(0f) }
        LaunchedEffect(closing) {
            if (closing) {
                if (motionOff()) {
                    shade.snapTo(0f)
                    slide.snapTo(1f)
                } else {
                    coroutineScope {
                        launch { HomeMotion.shadeOut.play(shade, 0f) }
                        HomeMotion.sharePaperOut.play(slide, 1f)
                    }
                }
                finish()
            } else {
                if (motionOff()) {
                    shade.snapTo(1f)
                    slide.snapTo(0f)
                } else {
                    launch { HomeMotion.shadeIn.play(shade, 1f) }
                    HomeMotion.sharePaperIn.play(slide, 0f)
                }
            }
        }
        fun close() {
            if (!saving && !sun.working) closing = true
        }
        fun dragSheet(deltaY: Float): Float {
            if (saving || closing || sun.working || sheetHeight <= 1f) return 0f
            val previous = slide.value
            val next = (previous + deltaY / sheetHeight).coerceIn(0f, 1f)
            if (next != previous) {
                scope.launch {
                    slide.snapTo(next)
                    shade.snapTo((1f - next).coerceIn(0f, 1f))
                }
            }
            return (next - previous) * sheetHeight
        }
        fun releaseSheet(velocityY: Float) {
            if (saving || closing || sun.working) return
            val pulledPx = slide.value * sheetHeight
            if (pulledPx >= dismissThresholdPx || velocityY >= dismissVelocityPx) {
                closing = true
            } else {
                scope.launch {
                    if (motionOff()) {
                        slide.snapTo(0f); shade.snapTo(1f)
                    } else {
                        launch { shade.animateTo(1f, tween(200, easing = EaseOut)) }
                        slide.animateTo(0f, tween(220, easing = EaseOut))
                    }
                }
            }
        }
        val sheetNestedScroll = remember {
            object : NestedScrollConnection {
                override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                    if (source != NestedScrollSource.UserInput) return Offset.Zero
                    if (slide.value > 0f && available.y < 0f) return Offset(0f, dragSheet(available.y))
                    return Offset.Zero
                }
                override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                    if (source != NestedScrollSource.UserInput || available.y <= 0f) return Offset.Zero
                    return Offset(0f, dragSheet(available.y))
                }
                override suspend fun onPreFling(available: Velocity): Velocity {
                    if (slide.value > 0f) {
                        releaseSheet(available.y)
                        return available
                    }
                    return Velocity.Zero
                }
            }
        }
        PredictiveBackHandler(enabled = !saving && !sun.working) { events ->
            var peeked = false
            try {
                events.collect { event ->
                    if (event.progress > 0f && !motionOff()) {
                        peeked = true
                        val p = event.progress.coerceIn(0f, 1f) * .45f
                        slide.snapTo(p)
                        shade.snapTo(1f - p)
                    }
                }
                close()
            } catch (ex: CancellationException) {
                if (peeked) {
                    scope.launch {
                        if (motionOff()) { slide.snapTo(0f); shade.snapTo(1f) }
                        else {
                            launch { shade.animateTo(1f, tween(200, easing = EaseOut)) }
                            slide.animateTo(0f, tween(200, easing = EaseOut))
                        }
                    }
                }
                throw ex
            }
        }

        suspend fun keep(draft: ShareDraft): Boolean {
            val allowPartial = partial != null
            saving = true
            error = ""
            return try {
                val result = ShareImport.save(this@ShareInActivity, app.store, draft, submission, remark, kind,
                    think && app.data.everPaired, allowPartial = allowPartial)
                savedId = result.id
                val skipped = result.skipped.size + result.failed.size
                val copy = when {
                    result.needsRepair -> "原文留在本机了，要改一下才能传"
                    result.duplicate -> "这一页收过了"
                    skipped > 0 -> "已存本机，收下 ${result.accepted} 件，跳过 $skipped 件"
                    else -> "收下了，已存本机"
                }
                app.say(copy, "打开") { app.go("detail:${result.id}") }
                true
            } catch (ex: CancellationException) {
                throw ex
            } catch (ex: ShareFailure) {
                partial = if (ex.failed.isNotEmpty() && (ex.readable > 0 || draft.text.isNotBlank())) {
                    if (ex.readable > 0) "只收能读的 ${ex.readable} 件" else "只收文字"
                } else null
                error = ex.message.orEmpty()
                false
            } finally {
                saving = false
            }
        }
        LaunchedEffect(loaded) {
            if (loaded != null && saving && savedId.isBlank() && !sun.working) sun.settle { keep(loaded) }
        }
        LaunchedEffect(savedId) {
            if (savedId.isNotBlank() && !motionOff()) {
                delay(2500)
                closing = true
            }
        }
        BoxWithConstraints(Modifier.fillMaxSize()) {
            Box(Modifier.matchParentSize().graphicsLayer { alpha = shade.value }.background(Color(0x6B0C1512))
                .clickable(remember { MutableInteractionSource() }, null, enabled = !saving && !closing, onClickLabel = "返回上一应用") { close() })
            Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                // 键盘升起时只重新排版，不逐帧重组整张纸。
                .layout { measurable, constraints ->
                    val height = (ShareHeight.roundToPx() + lift().roundToInt()).coerceAtMost(constraints.maxHeight)
                    val paper = measurable.measure(constraints.copy(minHeight = height, maxHeight = height))
                    layout(paper.width, height) { paper.place(0, 0) }
                }
                .onSizeChanged { sheetHeight = it.height.toFloat().coerceAtLeast(1f) }
                .graphicsLayer { translationY = slide.value * size.height }
                .draggable(
                    state = rememberDraggableState { delta -> dragSheet(delta) },
                    orientation = Orientation.Vertical,
                    enabled = !saving && !closing && !sun.working,
                    onDragStopped = { velocity -> releaseSheet(velocity) },
                )
                .clip(RoundedCornerShape(topStart = 32.dp, topEnd = 32.dp)).background(c.skyTop)
                .clickable(remember { MutableInteractionSource() }, null) {}) {
                val role = SunRole.Tap("点一下收下", enabled = loaded != null && loaded.blocked == null && !saving && !closing && savedId.isBlank()) {
                    loaded?.let { keep(it) }
                }
                NearHill(app, role, sun, emptyList(), lift, tools = if (saving || savedId.isNotBlank()) null else
                    ({ KindPicker(kind, { selectedKind = it.name }) })) {
                    Column(Modifier.fillMaxSize().nestedScroll(sheetNestedScroll).verticalScroll(rememberScrollState()).padding(horizontal = Margin)
                        .padding(top = 14.dp).pageScrollPadding()) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Say("收进拾页", 14f, Modifier.weight(1f), color = c.quiet, line = 22f / 14f)
                            IconAct(Icons.Outlined.Close, "关掉", Modifier.offset(x = 12.dp)) { close() }
                        }
                        if (loaded == null) {
                            Say("正在读取分享", 15f, color = c.quiet)
                            return@Column
                        }
                        val blocked = loaded.blocked
                        if (blocked != null && !saving) {
                            Say(if (blocked == ShareProblem.NoContent) blocked.message else "没存成：${blocked.message}", 15f, color = c.rust)
                            return@Column
                        }
                        val body = loaded.text.takeUnless { it.trim() == loaded.url }.orEmpty()
                        val title = loaded.title.ifBlank { body }.ifBlank { loaded.url }
                        if (title.isNotBlank()) Kai(title.trim(), 28f, Modifier.semantics { heading() }, lines = if (loaded.title.isBlank()) 3 else 2, line = 42f / 28f)
                        Say(sharedFrom(loaded.sourceBadge, loaded.url.isNotBlank()), 14f, Modifier.padding(top = 10.dp), color = c.quiet, line = 22f / 14f)
                        if (loaded.skipped.isNotEmpty()) {
                            Say("能收 ${loaded.files.size} 件，跳过 ${loaded.skipped.size} 件", 15f, color = c.rust)
                            Say(loaded.skipped.groupBy { it.problem }.entries.joinToString("，") { (reason, items) ->
                                "${items.size} 件${reason.message}"
                            }, 13f, color = c.quiet)
                        }
                        // 放在备注上面：备注写长了、键盘升起来，开关都还在原处。
                        if (app.data.everPaired) ThinkRow(think, kind, Modifier.padding(top = 18.dp),
                            enabled = savedId.isBlank() && !saving) { think = it }
                        BasicTextField(remark, { remark = it }, Modifier.fillMaxWidth().padding(top = 20.dp).heightIn(min = 48.dp)
                            .semantics { contentDescription = "加一句备注" }, enabled = savedId.isBlank() && !saving, maxLines = 4,
                            textStyle = kaiStyle(19f, c.ink, line = 1.56f), cursorBrush = SolidColor(c.editCursor),
                            decorationBox = { inner ->
                                val empty = remark.isEmpty()
                                HintedField(if (empty) ({
                                    Say("加一句备注，不加也行", 19f, Modifier.padding(start = 12.dp), color = c.hint, line = 30f / 19f)
                                }) else null, if (!empty) Modifier else Modifier.drawBehind {
                                    drawRoundRect(c.editCursor, size = Size(2.5.dp.toPx(), 24.dp.toPx()),
                                        topLeft = androidx.compose.ui.geometry.Offset(0f, 3.dp.toPx()),
                                        cornerRadius = CornerRadius(2.dp.toPx()))
                                }, inner)
                            })
                        if (saving) Say("正在存到本机", 15f, color = c.quiet)
                        if (error.isNotBlank()) Say("没存成：$error\n内容还在这里，可以再点一次。", 15f, Modifier.padding(top = 10.dp), color = c.rust)
                        partial?.let { Say(it, 15f, color = c.rust, strong = true) }
                    }
                }
            }
        }
    }
}
