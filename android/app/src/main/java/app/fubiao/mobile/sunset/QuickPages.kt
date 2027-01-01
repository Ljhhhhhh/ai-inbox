package app.fubiao.mobile.sunset

import android.appwidget.AppWidgetManager
import android.content.Intent
import android.graphics.Color.TRANSPARENT
import android.os.Bundle
import android.view.WindowManager
import android.view.accessibility.AccessibilityManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.PredictiveBackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ExitToApp
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.fubiao.mobile.*
import app.fubiao.mobile.Edition
import app.fubiao.mobile.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.URI
import java.time.ZoneId
import java.time.ZonedDateTime

/** 盖在别的应用或桌面上的一页，做完就走。 */
abstract class OverlayActivity : ComponentActivity() {
    private lateinit var voice: Voice
    private val quick: QuickCapture by viewModels()

    @Composable
    internal abstract fun Content(app: AppState)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        SpaceManager.ensureInitialized(this)
        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        voice = Voice(this)
        enableEdgeToEdge()
        setContent {
            val session by SpaceManager.sessionFlow(this).collectAsState()
            val themeFlow by DevicePrefs.themeMode.collectAsState()
            val theme = themeFlow ?: remember { DevicePrefs.readThemeMode(this) }
            val dark = when (theme) {
                ThemeMode.dark -> true
                ThemeMode.light -> false
                ThemeMode.system -> isSystemInDarkTheme()
            }
            DisposableEffect(session.generation) {
                quick.rebind(session)
                voice.closePlayback()
                onDispose {}
            }
            LaunchedEffect(dark) {
                val bars = if (dark) SystemBarStyle.dark(TRANSPARENT) else SystemBarStyle.light(TRANSPARENT, TRANSPARENT)
                enableEdgeToEdge(bars, bars)
            }
            key(session.generation) {
                val scope = rememberCoroutineScope()
                val app = remember(session.store, session.network) {
                    AppState(this, session.store, session.network, voice, quick, scope)
                }
                ObserveSunsetData(app)
                KeepWhenLeaving(app.recorder)
                val life = LocalLifecycleOwner.current.lifecycle
                DisposableEffect(life) {
                    val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_RESUME) app.returned++ }
                    life.addObserver(observer)
                    onDispose { life.removeObserver(observer) }
                }
                // 「看看」这类跳转交给主界面。
                LaunchedEffect(app.route) { if (app.route != AppState.Home) { open(app.route); finish() } }
                SunsetTheme(dark) { Content(app) }
            }
        }
    }

    protected fun open(route: String) = startActivity(Intent(this, MainActivity::class.java).putExtra(MainActivity.EXTRA_OPEN_ROUTE, route)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP))

    override fun onDestroy() {
        if (::voice.isInitialized) voice.close()
        super.onDestroy()
    }
}

/**
 * 样子和 [TideSheet] 一样，但画在本页窗口里：[TideSheet] 是单独的对话框窗口，全屏的录音面板盖不住它。
 * [closing] 置真后落下去，落完调 [gone]；[dismissible] 为假时下拉、点空白和返回都不关。
 * 三键导航时纸面停在按键上方：盖在别的窗口上时系统按下面那个窗口决定按键颜色，垫纸面可能白键落白纸。
 * 给了 [surf] 就是「潮水」外形：上沿两层浪和浮标，没有把手；[receipt] 非空时整块收矮成回执。
 */
@Composable
private fun OverlaySheet(closing: Boolean, dismissible: Boolean, close: () -> Unit, gone: () -> Unit,
                         footer: @Composable ColumnScope.() -> Unit, surf: Surf? = null,
                         receipt: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val c = tones
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val focus = LocalFocusManager.current
    val slide = remember { Animatable(1f) }
    var height by remember { mutableFloatStateOf(1f) }
    val keys = WindowInsets.tappableElement.getBottom(density)
    val threshold = with(density) { 72.dp.toPx() }
    val fling = with(density) { 400.dp.toPx() }
    val canDismiss by rememberUpdatedState(dismissible && !closing)
    val dismiss by rememberUpdatedState(close)
    val finished by rememberUpdatedState(gone)

    LaunchedEffect(closing) {
        if (closing) focus.clearFocus()
        val target = if (closing) 1f else 0f
        if (motionOff()) slide.snapTo(target)
        else slide.animateTo(target, if (closing) tween(TideMotion.SheetOutMs, easing = EaseIn)
            else if (surf != null) spring(.78f, 300f, .001f) else tween(TideMotion.SheetInMs, easing = EaseOut))
        if (closing) finished()
    }
    suspend fun settle() {
        if (motionOff()) slide.snapTo(0f) else slide.animateTo(0f, tween(220, easing = EaseOut))
    }
    fun drag(delta: Float): Float {
        if (!canDismiss || height <= 1f) return 0f
        val previous = slide.value
        val next = (previous + delta / height).coerceIn(0f, 1f)
        if (next != previous) scope.launch { slide.snapTo(next) }
        return (next - previous) * height
    }
    fun release(velocity: Float) {
        if (closing) return
        if (canDismiss && (slide.value * height >= threshold || velocity >= fling)) dismiss()
        else scope.launch { settle() }
    }
    val nested = remember {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset =
                if (source == NestedScrollSource.UserInput && slide.value > 0f && available.y < 0f)
                    Offset(0f, drag(available.y)) else Offset.Zero
            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset =
                if (source == NestedScrollSource.UserInput && available.y > 0f) Offset(0f, drag(available.y)) else Offset.Zero
            override suspend fun onPreFling(available: Velocity): Velocity {
                if (slide.value <= 0f) return Velocity.Zero
                release(available.y)
                return available
            }
        }
    }
    // 存到一半按返回也不让页面走掉。
    PredictiveBackHandler { events ->
        var peeked = false
        try {
            events.collect { event ->
                if (event.progress > 0f && canDismiss && !motionOff()) {
                    peeked = true
                    slide.snapTo(event.progress.coerceIn(0f, 1f) * .45f)
                }
            }
            if (canDismiss) dismiss() else if (peeked) settle()
        } catch (ex: CancellationException) {
            if (peeked) scope.launch { settle() }
            throw ex
        }
    }

    Box(Modifier.fillMaxSize()) {
        Box(Modifier.matchParentSize().graphicsLayer { alpha = 1f - slide.value }.background(c.scrim)
            .clickable(remember { MutableInteractionSource() }, null, enabled = dismissible && !closing, onClickLabel = "返回上一应用") { dismiss() })
        val body: @Composable ColumnScope.() -> Unit = {
            Column(Modifier.weight(1f, fill = false).fillMaxWidth().nestedScroll(nested).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(6.dp), content = content)
            Column(Modifier.fillMaxWidth().padding(bottom = 8.dp), content = footer)
        }
        val inset = Modifier.windowInsetsPadding(WindowInsets.ime.union(WindowInsets.navigationBars).only(WindowInsetsSides.Bottom))
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().statusBarsPadding()
            .padding(top = if (surf == null) 24.dp else SurfPeek)
            .windowInsetsPadding(WindowInsets.tappableElement.only(WindowInsetsSides.Bottom))
            .onSizeChanged { height = it.height.toFloat().coerceAtLeast(1f) }
            .graphicsLayer {
                // 露在面板外的浮标要一起落下去。
                translationY = slide.value * (size.height + keys + if (surf == null) 0f else SurfPeek.toPx())
            }
            .draggable(rememberDraggableState { drag(it) }, Orientation.Vertical, enabled = dismissible && !closing,
                onDragStopped = { release(it) })
            .then(if (surf == null) Modifier.clip(RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).background(c.raised)
                else Modifier.surfSheet(surf, c.raised))
            .clickable(remember { MutableInteractionSource() }, null) {}
            .then(if (surf == null) inset else Modifier)) {
            if (surf == null) {
                Box(Modifier.align(Alignment.CenterHorizontally).padding(top = 10.dp, bottom = 8.dp)
                    .size(40.dp, 4.dp).background(c.grab, CircleShape))
                body()
            } else {
                SurfBand(surf)
                Column(Modifier.fillMaxWidth().background(c.raised).then(inset)) {
                    SurfSettle(surf, receipt) { Column(content = body) }
                }
            }
        }
    }
}

@Composable
private fun SheetIcon(icon: ImageVector, label: String, enabled: Boolean = true, turn: Float = 0f, act: () -> Unit) {
    Box(Modifier.size(48.dp).clip(CircleShape).tideClick(enabled, action = act).semantics { contentDescription = label },
        contentAlignment = Alignment.Center) {
        Icon(icon, null, Modifier.size(22.dp).rotate(turn), tint = tones.teal)
    }
}

@Composable
private fun SheetClose(enabled: Boolean = true, act: () -> Unit) {
    Box(Modifier.size(48.dp).clip(CircleShape).tideClick(enabled, action = act).semantics { contentDescription = "关掉" },
        contentAlignment = Alignment.Center) {
        Icon(painterResource(R.drawable.fubiao_down), null, Modifier.size(18.dp), tint = tones.sub)
    }
}

/** 和首页写字面板同一个顺序。 */
private val QuickKinds = listOf(Kind.idea, Kind.article, Kind.task, Kind.note)

/** 从桌面小组件进来：说一句或写一句，收下就回桌面。 */
class QuickCaptureActivity : OverlayActivity() {
    /** 这一次真的存进本机了。没存上、取消都保持 false。 */
    private var stored = false

    /** 盖着桌面的这一层走掉以后，小组件上的动画才看得见。 */
    override fun onStop() {
        super.onStop()
        if (stored && isFinishing && intent.getBooleanExtra(EXTRA_FROM_WIDGET, false)) {
            stored = false
            Edition.celebrateWidget(
                this,
                intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID),
            )
        }
    }

    @Composable
    override fun Content(app: AppState) {
        val c = tones
        val voiceKey = remember { VoiceKeyState() }
        val now = rememberNow()
        var writing by rememberSaveable { mutableStateOf(intent.action != CaptureAction.VOICE) }
        val session = rememberWriteSession(app.quick)
        val pending = rememberPendingVoices(app, voiceKey)
        var saved by rememberSaveable { mutableStateOf(false) }
        SideEffect { stored = saved }
        var saving by remember { mutableStateOf(false) }
        var opening by remember { mutableStateOf(false) }
        var closing by remember { mutableStateOf(false) }
        var drawer by rememberSaveable { mutableStateOf(false) }
        val focus = remember { FocusRequester() }
        val focusManager = LocalFocusManager.current
        val pick = rememberDraftAttachments(app, session)
        val camera = rememberDraftCamera(app, session)
        val draft = app.quick.draft
        val kind = writeKind(draft)
        val at = writeTime(draft, now)
        val zone = ZoneId.systemDefault()
        val suggested = if (kind == Kind.task && at == null && !draft.remindOff)
            draft.copy(chosen = Kind.task).reminder(ZonedDateTime.now()) else null
        val busy = saving || opening || session.importing || app.quick.busy

        fun openMain() {
            intent.removeExtra(EXTRA_FROM_WIDGET) // 去了主应用，桌面看不见，不播。
            open(AppState.Home)
            finish()
        }
        suspend fun keep(audio: String, duration: Long): Boolean = pending.keep(audio, duration).also {
            saved = it
            if (it) writing = false
            if (opening) openMain()
        }
        fun close() {
            if (!opening && !voiceKey.working && !session.importing && !app.quick.busy) {
                app.recorder.finishOrCancel(cancel = false)
                closing = true
            }
        }
        fun submit() {
            if (busy || !draft.canSubmit) return
            saving = true
            app.scope.launch {
                try {
                    val result = session.submit(app, writeTime(app.quick.draft, now))
                    if (result != null && result !is SunsetCaptureResult.Failed) {
                        saved = true
                        writing = false
                    }
                } finally {
                    saving = false
                }
            }
        }
        fun openFromHere() {
            if (opening || voiceKey.working || session.importing || app.quick.busy) return
            opening = true
            if (app.recorder.recording) {
                app.receipt = null
                app.recorder.finishOrCancel(cancel = false)
            } else app.scope.launch {
                session.leaving = true
                val current = app.quick.draft
                val ready = !writing || withContext(Dispatchers.IO) {
                    sunsetStorageResult { app.store.saveSunsetDraft(current, current.generation) }.getOrDefault(false)
                }
                if (ready) openMain()
                else {
                    session.leaving = false
                    opening = false
                    session.message = "草稿还没存好，请再试一次"
                }
            }
        }

        LaunchedEffect(opening, app.receipt) {
            if (opening && app.receipt?.good == false && pending.items.isEmpty()) opening = false
        }
        LaunchedEffect(Unit) { if (!writing && pending.reload().isEmpty()) voiceKey.wake = true }
        LaunchedEffect(draft.text) {
            if (draft.text != session.field.text) session.field = TextFieldValue(draft.text, TextRange(draft.text.length))
        }
        LaunchedEffect(writing) { if (writing) focus.requestFocus() }
        QuickReceipts(app)
        // 没收下时的提示和主界面一样到时消失；收下后的回执留到页面自己收起。
        LaunchedEffect(app.receipt) {
            if (app.receipt != null && !saved) {
                delay(4000)
                if (!saved) app.receipt = null
            }
        }
        // 录音提示停完再收起；撤销和改主意失败换上的提示，照下面的时间走。
        var voiceReceipt by remember { mutableStateOf<VoiceSaved?>(null) }
        LaunchedEffect(app.receipt, app.primer, saved) {
            val receipt = app.receipt
            if (receipt?.voice != null) {
                voiceReceipt = receipt.voice
                return@LaunchedEffect
            }
            if (app.primer.isNotBlank() || !saved) return@LaunchedEffect
            if (receipt == null) {
                if (voiceReceipt?.undoing == false && !motionOff()) closing = true
                return@LaunchedEffect
            }
            if (!motionOff()) {
                delay(2640)
                if (app.receipt == receipt) closing = true
            }
        }

        OverlaySheet(closing, dismissible = !opening && !voiceKey.working && !session.importing && !app.quick.busy,
            close = ::close, gone = ::finish, footer = {
                PageToast(app, Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
                if (writing) QuickTools(drawer, busy, saving, draft.canSubmit, app.data.everPaired, !draft.thinkOff,
                    toggleDrawer = {
                        drawer = !drawer
                        if (drawer) focusManager.clearFocus() else focus.requestFocus()
                    },
                    openApp = ::openFromHere,
                    think = { on -> session.edit(app.quick) { it.copy(thinkOff = !on) } },
                    submit = ::submit)
            }) {
            if (writing) key(session.generation) {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    TideChips(QuickKinds, kind, { it.label }, Modifier.weight(1f), enabled = !busy) { chosen ->
                        if (chosen != kind) session.edit(app.quick) {
                            if (chosen == Kind.task) it.copy(chosen = chosen)
                            else it.copy(chosen = chosen, remindAt = "", remindOff = false)
                        }
                    }
                    SheetClose(act = ::close)
                }
                ComposerText(value = session.field, onValueChange = { next ->
                    if (!busy && session.edit(app.quick) { it.copy(text = next.text) }) {
                        if (next.text != session.field.text) session.message = ""
                        session.field = next
                    }
                }, hint = composerHint(voiceAvailable = false, writing = true, chosen = draft.chosen), open = true, maxLines = 6,
                    readOnly = busy, focus = focus, start = 0.dp, end = 0.dp,
                    modifier = Modifier.padding(horizontal = 6.dp).heightIn(min = 60.dp).semantics { contentDescription = "记一句，或贴链接" })
                if (kind == Kind.article && remember(draft.text) { Capture.link(draft.text).isNotEmpty() })
                    Recognized(Modifier.padding(horizontal = 23.dp))
                if (kind == Kind.task) Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Row(Modifier.weight(1f, fill = false).clip(RoundedCornerShape(14.dp))
                        .tideClick(!busy) { focusManager.clearFocus(); session.choosingTime = true }
                        .heightIn(min = 48.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                        Icon(painterResource(R.drawable.fubiao_bell), null, Modifier.size(16.dp), tint = if (at != null) c.rust else c.teal)
                        Say(when {
                            at != null -> "${TodoTime.headline(at, now, zone)} 提醒"
                            suggested != null -> "${TodoTime.headline(suggested, now, zone)} 提醒？"
                            draft.remindOff -> "不提醒"
                            else -> "定个提醒时间"
                        }, 13.5f, color = if (at != null) c.rust else c.sub, strong = at != null, lines = 2, line = 19f / 13.5f)
                    }
                    if (at != null || suggested != null) TideLink("不用提醒", color = c.sub, enabled = !busy) {
                        session.edit(app.quick) { it.copy(remindOff = true, remindAt = "", chosen = Kind.task) }
                    }
                }
                ComposerAttachmentStrip(app, draft.attachments, enabled = !busy) { file ->
                    session.edit(app.quick) { it.copy(attachments = it.attachments.filterNot { old -> old.id == file.id }) }
                }
                if (drawer) ComposerAttachmentActions(
                    photos = { drawer = false; pick(true) }, files = { drawer = false; pick(false) },
                    camera = { drawer = false; camera() }, enabled = !busy,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp))
                val message = if (session.importing) "正在复制附件" else app.quick.error.ifBlank { session.message }
                if (message.isNotBlank()) Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                    Say(message, 13.5f, Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                        color = if (session.importing) c.sub else c.rust, strong = !session.importing)
                    if (!session.importing && draft.canSubmit && !saving && !app.quick.busy) TideLink("重试", color = c.rust, act = ::submit)
                }
            } else {
                Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (!saved) TideLink("不要了", color = c.sub, act = ::close)
                    Spacer(Modifier.weight(1f))
                    TideLink("打开浮标", act = ::openFromHere)
                    SheetClose(act = ::close)
                }
                if (pending.items.isNotEmpty()) PendingVoiceRows(app, pending, retry = ::keep)
                if (!saved) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp).heightIn(min = 58.dp)
                        .border(BorderStroke(1.dp, c.stroke), CircleShape).padding(end = 6.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.weight(1f).heightIn(min = 58.dp).clip(CircleShape)
                            .clickable(onClickLabel = "改成写一句") { if (!app.recorder.recording) writing = true }
                            .padding(horizontal = 20.dp, vertical = 8.dp), contentAlignment = Alignment.CenterStart) {
                            Say("写一句，或贴个链接", 16.5f, color = c.hint)
                        }
                        VoiceKey(VoiceRole.Speak("按住说话", ::keep), voiceKey, app.recorder, recordingScope = app.scope,
                            onTyping = { writing = true }, onCancelled = { app.say("没有留下录音", act = null) },
                            choice = app.data.everPaired)
                    }
                }
            }
        }
        VoicePanel(app.recorder, modifier = Modifier.windowInsetsPadding(WindowInsets.tappableElement.only(WindowInsetsSides.Bottom)),
            banner = voiceCaptureBannerText(
                kind = kind,
                cancelling = app.recorder.cancelling,
                tapped = voiceKey.toggled,
            ),
            choice = app.data.everPaired, kindNote = voiceKindNote(draft),
            tapped = voiceKey.toggled, onFinish = { cancel ->
                app.recorder.finishOrCancel(cancel)
                voiceKey.toggled = false
                if (cancel) app.say("没有留下录音", act = null)
            })
        if (session.choosingTime) TimeDialog(app, draft.text.ifBlank { "这件事" }, zone, (at ?: suggested)?.toString().orEmpty(),
            close = { session.choosingTime = false }) { value ->
            session.choosingTime = false
            session.message = ""
            session.edit(app.quick) { it.copy(chosen = Kind.task, remindAt = value, remindOff = false) }
        }
        if (app.primer.isNotBlank()) NotifyPaper(app, app.primer) { app.primer = "" }
    }
}

/** 写字时钉在键盘上方的一行；字放大放不下时「收下」单独换到下一行右边。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun QuickTools(drawer: Boolean, busy: Boolean, saving: Boolean, canSubmit: Boolean, offerThink: Boolean, thinking: Boolean,
                       toggleDrawer: () -> Unit, openApp: () -> Unit, think: (Boolean) -> Unit, submit: () -> Unit) {
    val c = tones
    FlowRow(Modifier.fillMaxWidth().padding(start = 8.dp, end = 14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SheetIcon(Icons.Outlined.Add, if (drawer) "收起附件选项" else "添加照片、拍照或文件", !busy,
                turn = if (drawer) 45f else 0f, act = toggleDrawer)
            SheetIcon(Icons.AutoMirrored.Outlined.ExitToApp, "打开浮标", !busy, act = openApp)
            if (offerThink) {
                Icon(painterResource(R.drawable.fubiao_sparkle), null, Modifier.size(16.dp), tint = if (thinking) c.teal else c.sub)
                ThinkChip(thinking, enabled = !busy, change = think)
            }
        }
        Box(Modifier.weight(1f).heightIn(min = 48.dp), contentAlignment = Alignment.CenterEnd) {
            ComposerSendButton(enabled = canSubmit && !busy, busy = saving, onClick = submit)
        }
    }
}

@Composable
private fun Recognized(modifier: Modifier = Modifier) {
    Row(modifier.heightIn(min = 24.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(painterResource(R.drawable.sunset_tick), null, Modifier.size(16.dp), tint = tones.teal)
        Say("已识别为阅读", 13.5f, color = tones.teal, strong = true, line = 20f / 13.5f)
    }
}

/** 分享来的东西是什么，一句话说清。 */
internal fun sharedFrom(badge: String, link: Boolean): String {
    val name = badge.replace(" · ", "，").removePrefix("来自 ")
    return if (!link || name == "网页") name else "链接，来自" + (if (name.firstOrNull()?.code?.let { it < 128 } == true) " " else "") + name
}

/** 存好以后回执上的两行字。重复、只存原文、部分收下都沿用原来的说法。 */
internal fun shareReceipt(needsRepair: Boolean, duplicate: Boolean, accepted: Int, skipped: Int): Pair<String, String> = when {
    needsRepair -> "原文留在本机了，要改一下才能传" to ""
    duplicate -> "这一页收过了" to ""
    skipped > 0 -> "收下了" to "已存本机，收下 $accepted 件，跳过 $skipped 件"
    else -> "收下了" to "已存本机"
}

/** 纸条卡的标题和来源各一行话。链接没有标题时拿链接当标题，网页的来源写域名。 */
internal fun shareCardText(title: String, text: String, link: String, badge: String, names: List<String>): Pair<String, String> {
    val body = text.takeUnless { it.trim() == link }.orEmpty()
    val heading = title.ifBlank { body }.ifBlank { link }.ifBlank { names.joinToString("、") }.trim()
    val from = sharedFrom(badge, link.isNotBlank())
    val host = if (from == "网页") runCatching { URI(link).host }.getOrNull().orEmpty() else ""
    return heading to host.ifBlank { from }
}

/** 从别的应用分享进来：看一眼是什么，点一下收下，回去接着看。 */
class ShareInActivity : OverlayActivity() {
    @Composable
    override fun Content(app: AppState) {
        val c = tones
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
        var doneTitle by rememberSaveable { mutableStateOf("") }
        var doneDetail by rememberSaveable { mutableStateOf("") }
        var fresh by remember { mutableStateOf(false) }
        var closing by remember { mutableStateOf(false) }
        var working by remember { mutableStateOf(false) }
        val surf = rememberSurf()
        val focusManager = LocalFocusManager.current
        fun close() {
            if (!saving && !working) closing = true
        }

        suspend fun keep(draft: ShareDraft) {
            val allowPartial = partial != null
            saving = true
            error = ""
            try {
                val result = ShareImport.save(this@ShareInActivity, app.store, draft, submission, remark, kind,
                    think && app.data.everPaired, allowPartial = allowPartial)
                val (title, detail) = shareReceipt(result.needsRepair, result.duplicate, result.accepted,
                    result.skipped.size + result.failed.size)
                doneTitle = title
                doneDetail = detail
                // 动画从保存成功这个结果开始。
                fresh = true
                savedId = result.id
                focusManager.clearFocus()
            } catch (ex: CancellationException) {
                throw ex
            } catch (ex: ShareFailure) {
                partial = if (ex.failed.isNotEmpty() && (ex.readable > 0 || draft.text.isNotBlank())) {
                    if (ex.readable > 0) "只收能读的 ${ex.readable} 件" else "只收文字"
                } else null
                error = ex.message.orEmpty()
            } catch (ex: Exception) {
                error = ex.message ?: "请再试一次"
            } finally {
                saving = false
            }
        }
        fun submit(draft: ShareDraft) {
            if (working || closing || savedId.isNotBlank()) return
            working = true
            app.scope.launch {
                try {
                    keep(draft)
                } finally {
                    working = false
                }
            }
        }
        LaunchedEffect(Unit) { surf.rise(motionOff()) }
        // 存到一半页面重建了，接着存完。
        LaunchedEffect(loaded) { if (loaded != null && saving && savedId.isBlank()) submit(loaded) }
        LaunchedEffect(savedId) {
            if (savedId.isBlank()) return@LaunchedEffect
            // 重建后回到已经存好的页面，直接摆成回执，不重播。
            val still = motionOff()
            launch { surf.settle(still || !fresh) }
            val reading = getSystemService(AccessibilityManager::class.java)?.isTouchExplorationEnabled == true
            if (!still && !reading) {
                delay(2500)
                closing = true
            }
        }

        val blocked = loaded?.blocked
        val link = loaded?.url.orEmpty()
        val open = savedId.isBlank() && !saving
        OverlaySheet(closing, dismissible = !saving && !working, close = ::close, gone = ::finish, surf = surf, footer = {
            val side = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 4.dp)
            if (loaded != null && (blocked == null || saving || savedId.isNotBlank())) {
                if (error.isNotBlank()) Say("没存成：$error\n内容还在这里，可以再点一次。", 13.5f,
                    side.semantics { liveRegion = LiveRegionMode.Polite }, color = c.rust, strong = true)
                ShareBar(side.surfRow(surf, 3), think.takeIf { app.data.everPaired }, enabled = open, think = { think = it }) { wide ->
                    TidePrimary(if (saving) "正在收下" else partial ?: "收下", wide.heightIn(min = 50.dp),
                        enabled = open && !closing) { submit(loaded) }
                }
            }
        }, receipt = if (savedId.isBlank()) null else ({
            Row(Modifier.fillMaxWidth().heightIn(min = 134.dp).padding(horizontal = 20.dp), verticalAlignment = Alignment.Top) {
                Column(Modifier.weight(1f).padding(top = 8.dp).heightIn(min = 48.dp).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
                    verticalArrangement = Arrangement.Center) {
                    Say(doneTitle, 18f, strong = true, line = 28f / 18f)
                    if (doneDetail.isNotBlank()) Say(doneDetail, 13.5f, color = c.sub, line = 22f / 13.5f)
                }
                TideLink("打开", Modifier.padding(top = 8.dp)) { app.go("detail:$savedId") }
            }
        })) {
            Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Say("收进浮标", 20f, Modifier.surfRow(surf, 0).semantics { heading() }, strong = true, line = 1.5f)
                if (loaded == null) {
                    Say("正在读取分享", 15f, color = c.sub)
                    return@Column
                }
                if (blocked != null && !saving && savedId.isBlank()) {
                    Say(if (blocked == ShareProblem.NoContent) blocked.message else "没存成：${blocked.message}", 15f,
                        Modifier.padding(bottom = 16.dp), color = c.rust)
                    return@Column
                }
                ShareCard(loaded, kind, Modifier.surfCard(surf))
                if (loaded.skipped.isNotEmpty()) Column(Modifier.surfRow(surf, 1)) {
                    Say("能收 ${loaded.files.size} 件，跳过 ${loaded.skipped.size} 件", 15f, color = c.rust)
                    Say(loaded.skipped.groupBy { it.problem }.entries.joinToString("，") { (reason, items) ->
                        "${items.size} 件${reason.message}"
                    }, 13.5f, color = c.sub)
                }
                TideChips(QuickKinds, kind, { it.label }, Modifier.fillMaxWidth().surfRow(surf, 1), enabled = open) { selectedKind = it.name }
                Column(Modifier.surfRow(surf, 2)) {
                    BasicTextField(remark, { remark = it }, Modifier.fillMaxWidth().heightIn(min = 48.dp)
                        .semantics { contentDescription = "加一句备注" }, enabled = open, maxLines = 4,
                        textStyle = sayStyle(15.5f, c.body, line = 28f / 15.5f), cursorBrush = SolidColor(c.teal),
                        decorationBox = { inner ->
                            Box(Modifier.padding(vertical = 10.dp)) {
                                HintedField(if (remark.isEmpty()) ({
                                    Say(if (link.isNotBlank() && kind == Kind.article) "给这篇文章加一句话…" else "加一句备注，不加也行",
                                        15.5f, color = c.hint, line = 28f / 15.5f)
                                }) else null, Modifier, inner)
                            }
                        })
                    Box(Modifier.fillMaxWidth().height(1.dp).background(c.line))
                }
            }
        }
    }
}

/** 纸条卡：类型底板（或最多三张缩略图）、标题两行、来源一行。 */
@Composable
private fun ShareCard(draft: ShareDraft, kind: Kind, modifier: Modifier) {
    val c = tones
    val context = LocalContext.current
    val side = with(LocalDensity.current) { 44.dp.roundToPx() }
    val thumbs by produceState(emptyList<ImageBitmap>(), draft) {
        value = withContext(Dispatchers.IO) {
            draft.files.asSequence()
                .filter { (context.contentResolver.getType(it.uri) ?: draft.mimeType).orEmpty().startsWith("image/") }
                .mapNotNull { decodeShareThumb(context, it.uri, side)?.asImageBitmap() }
                .take(3).toList()
        }
    }
    val (title, source) = shareCardText(draft.title, draft.text, draft.url, draft.sourceBadge, draft.files.map { it.name })
    Row(modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(c.field).heightIn(min = 72.dp)
        .padding(14.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        if (thumbs.isEmpty()) KindTile(kind)
        else Box(Modifier.size(44.dp + 10.dp * (thumbs.size - 1), 44.dp)) {
            // 第一张在最上面，后面几张依次露出右边一条。
            for (index in thumbs.indices.reversed()) Image(thumbs[index], null,
                Modifier.offset(x = 10.dp * index).size(44.dp).clip(RoundedCornerShape(14.dp))
                    .border(1.5.dp, c.field, RoundedCornerShape(14.dp)),
                contentScale = ContentScale.Crop)
        }
        Column(Modifier.weight(1f)) {
            if (title.isNotBlank()) Say(title, 15.5f, strong = true, lines = 2, line = 23f / 15.5f)
            Say(source, 13f, color = c.sub, lines = 1, line = 20f / 13f)
        }
    }
}

/** 底栏：左边「主动思考」，右边主按钮；字放大放不下时主按钮单独占一行。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ShareBar(modifier: Modifier, thinking: Boolean?, enabled: Boolean, think: (Boolean) -> Unit,
                     button: @Composable (Modifier) -> Unit) {
    val c = tones
    FlowRow(modifier, horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp),
        itemVerticalAlignment = Alignment.CenterVertically) {
        if (thinking != null) Row(Modifier.align(Alignment.CenterVertically), verticalAlignment = Alignment.CenterVertically) {
            Icon(painterResource(R.drawable.fubiao_sparkle), null, Modifier.size(16.dp), tint = if (thinking) c.teal else c.sub)
            ThinkChip(thinking, enabled = enabled, change = think)
        }
        button(Modifier.weight(1f).widthIn(min = 120.dp))
    }
}
