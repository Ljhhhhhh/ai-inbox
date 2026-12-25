package app.shiye.mobile.sunset

import android.graphics.Color.TRANSPARENT
import android.content.ContextWrapper
import android.net.ConnectivityManager
import androidx.activity.BackEventCompat
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.PredictiveBackHandler
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.*
import androidx.compose.animation.core.SeekableTransitionState
import androidx.compose.animation.core.rememberTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.shiye.mobile.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.ZoneId

private const val ReceiptMillis = 4000L

/** 旧界面和通知用的路由名换成新的。 */
internal fun landing(route: String): String = when (val head = route.substringBefore(':')) {
    "", "inbox", "review" -> AppState.Home
    "archive", "bookmarks" -> AppState.Library
    "sync" -> "settings"
    "conversation" -> "talk:" + route.substringAfter(':')
    else -> if (head in Pages) route else AppState.Home
}

private val Pages = setOf("home", "library", "search", "ask", "reask", "settings", "pending", "scan", "invite", "conflict",
    "detail", "judge", "talk", "time", "edit", "share", "memory", "snapshot", "manual")

@Composable
internal fun SunsetApp(store: Store, network: Network, voice: Voice, quick: QuickCapture, destination: String, request: Int, foreground: Boolean) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val app = remember { AppState(context, store, network, voice, quick, scope) }
    ObserveSunsetData(app)
    KeepWhenLeaving(app.recorder)
    val sun = remember { SunState() }

    var savedRoute by rememberSaveable { mutableStateOf(AppState.Home) }
    var savedStack by rememberSaveable { mutableStateOf(listOf<String>()) }
    var savedLibraryTab by rememberSaveable { mutableStateOf("all") }
    // 切深色、改字号会重建界面。要赶在下面的转场状态建好之前放回原来那一页，否则画面会停在首页。
    remember(app) {
        if (savedRoute != AppState.Home) app.restore(savedRoute, savedStack)
        app.libraryTab = savedLibraryTab
    }
    LaunchedEffect(app.route, app.stack, app.libraryTab) {
        savedRoute = app.route; savedStack = app.stack; savedLibraryTab = app.libraryTab
        app.askVisits.keep(app.stack + app.route)
    }

    val transitionState = remember { SeekableTransitionState(app.route) }
    var reducedMotion by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { reducedMotion = motionOff() }
    // 数据读完前页面还没挂上，切页会被忽略，读完后要再对一次。
    LaunchedEffect(app.route, app.data.ready) {
        val off = motionOff()
        reducedMotion = off
        if (transitionState.currentState != app.route || transitionState.targetState != app.route) {
            if (off) transitionState.snapTo(app.route)
            else transitionState.animateTo(app.route)
        }
    }
    PredictiveBackHandler(enabled = !home(app.route)) { events ->
        val current = app.route
        val target = app.stack.lastOrNull() ?: AppState.Home
        var lastEdge: Int? = null
        var sought = false
        try {
            events.collect { event ->
                lastEdge = event.swipeEdge
                if (event.progress > 0f && !reducedMotion) {
                    sought = true
                    app.prepareBack(event.swipeEdge)
                    transitionState.seekTo(event.progress.coerceIn(0f, 0.999f), target)
                }
            }
            app.back(lastEdge)
        } catch (ex: CancellationException) {
            if (sought) {
                scope.launch {
                    if (app.route == current) {
                        if (motionOff()) transitionState.snapTo(current)
                        else transitionState.animateTo(current)
                    }
                }
            }
            throw ex
        }
    }
    LaunchedEffect(app.route) { focus.clearFocus(); app.recorder.abortIfActive(); sun.toggled = false }
    LaunchedEffect(request) { if (request > 0 && destination.isNotBlank()) app.go(landing(destination)) }
    // 全新安装的判断和旧界面共用一处，之后换回去也不会当成新用户。
    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) {
            store.sunsetTransaction {
                if (store.get(Starter.Key).isBlank()) {
                    val fresh = runCatching {
                        context.packageManager.getPackageInfo(context.packageName, 0).let { it.firstInstallTime == it.lastUpdateTime }
                    }.getOrDefault(false)
                    store.set(Starter.Key, Starter.opened("", fresh, store.hasRecords(), network.everPaired))
                }
            }
        }
    }

    LaunchedEffect(app.receipt) {
        if (app.receipt != null) {
            // 回执等日落山才浮出来，从看得见时开始算。
            delay(ReceiptMillis + sun.receiptDelay)
            app.receipt = null
        }
    }
    QuickReceipts(app)
    LaunchedEffect(foreground) { if (foreground) app.returned++ }
    LaunchedEffect(foreground) {
        while (foreground) {
            app.online = context.getSystemService(ConnectivityManager::class.java).activeNetwork != null
            delay(3000)
        }
    }
    LaunchedEffect(foreground, app.data.paired) {
        while (foreground && app.data.paired) { SyncWorker.enqueue(context); delay(8000) }
    }

    Bars(app)
    if (!app.data.ready) {
        Box(Modifier.fillMaxSize().background(tones.skyTop))
        return
    }
    val pages = rememberSaveableStateHolder()
    val settled = remember { booleanArrayOf(false) }
    val transition = rememberTransition(transitionState, label = "page")
    transition.AnimatedContent(
        modifier = Modifier.fillMaxSize(),
        transitionSpec = { turn(initialState, targetState, app.returning, app.backEdge, reducedMotion) },
        contentKey = { if (it == AppState.Library) AppState.Home else it },
    ) { route ->
        Box(Modifier.fillMaxSize().pageInput(route == app.route || (home(route) && home(app.route)))) {
            val key = if (route == AppState.Library) AppState.Home else route
            // 往前进一页从头看；返回，或旋转、被系统收走后重开，都接着原来的位置。
            remember(key) { if (settled[0] && !app.returning) pages.removeState(key); settled[0] = true }
            pages.SaveableStateProvider(key) { Page(app, route, sun) }
        }
    }
    if (app.primer.isNotBlank()) NotifyPaper(app, app.primer) { app.primer = "" }
}

@Composable
internal fun ObserveSunsetData(app: AppState) {
    LaunchedEffect(app) {
        app.store.changes.collect { revision ->
            if (revision <= app.data.revision) return@collect
            val snapshot = withContext(Dispatchers.IO) { Data.read(app.store, app.network) }
            app.publishData(snapshot)
        }
    }
}

/** 说到一半来电话或切走了：已经说的先收下，不丢。 */
@Composable
internal fun KeepWhenLeaving(recorder: VoiceCaptureController) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, recorder) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_PAUSE) recorder.finishOrCancel(cancel = false) }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
}

/** 收下之后说一句结果，能撤销。首页和桌面上的快速收下共用。 */
@Composable
internal fun QuickReceipts(app: AppState) {
    LaunchedEffect(app.quick.receipt) {
        val receipt = app.quick.receipt ?: return@LaunchedEffect
        app.quick.acknowledge()
        val at = instantOf(receipt.remindAt)
        when {
            receipt.needsRepair -> app.warn("原文留在本机了。里面有服务器收不下的字符，要改一下才能传。")
            receipt.duplicate -> {
                val merged = receipt.sunset as? SunsetCaptureResult.Merged
                app.say(if (merged?.addedNote == true) "这一页收过了，备注加上去了" else "这一页收过了", "看看") { app.go("detail:${receipt.id}") }
            }
            else -> {
                val token = (receipt.sunset as? SunsetCaptureResult.Created)?.undo
                val text = if (at != null) {
                    "收下了，已在本机选好${TodoTime.headline(at, Instant.now(), ZoneId.systemDefault())}的时间"
                } else "收下了，已存本机"
                app.say(text, act = token?.let {
                    {
                        app.scope.launch {
                            app.undoCapture(token).onSuccess { restored ->
                                when (restored) {
                                    CaptureRestored.Deleted -> app.say("已撤销本机收录")
                                    CaptureRestored.Draft -> app.say("已撤销，内容回到草稿")
                                    CaptureRestored.SavedForLater -> app.say("已撤销，原草稿另存了", "找回") {
                                        app.scope.launch {
                                            app.recoverCaptureDraft(token.id)
                                                .onSuccess { app.say("草稿找回来了") }
                                                .onFailure { app.warn(it.message ?: "没能找回草稿。") }
                                        }
                                    }
                                }
                            }.onFailure { app.warn(it.message ?: "没能撤销。") }
                        }
                    }
                })
            }
        }
        app.offerPrimer(receipt.remindAt)
    }
}

/** 系统栏图标跟着脚下的颜色走：近山和山里是深色，图标用浅的；纸面上按日夜。 */
@Composable
private fun Bars(app: AppState) {
    val view = LocalView.current
    val head = app.route.substringBefore(':')
    // 选时页的天色跟着选的时间走，其余页面跟着日夜走。
    val dark = if (head == "time") app.timeSky ?: tones.dark else tones.dark
    val within = head in setOf("search", "ask", "reask", "scan")
    // 第 52 页：首屏列表改为单层悬浮输入条，底部回到纸面底色，仅选时页保留深色近山底。
    val hill = head == "time"
    val lightStatus = !dark && !within
    val lightNav = !dark && !within && !hill
    val enforceContrast = !(hill || within)
    fun applyBars() {
        val activity = generateSequence(view.context) { (it as? ContextWrapper)?.baseContext }
            .filterIsInstance<ComponentActivity>().firstOrNull() ?: return
        fun style(light: Boolean) = if (light) SystemBarStyle.light(TRANSPARENT, TRANSPARENT) else SystemBarStyle.dark(TRANSPARENT)
        activity.enableEdgeToEdge(style(lightStatus), style(lightNav))
        val window = activity.window
        if (android.os.Build.VERSION.SDK_INT >= 29) {
            window.isNavigationBarContrastEnforced = enforceContrast
        }
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = lightStatus
        controller.isAppearanceLightNavigationBars = lightNav
    }
    // SideEffect 晚于 MainActivity 的 DisposableEffect(darkTheme) 执行，防止切日夜或从详情/设置返回时被盖回浅底暗图标。
    SideEffect { applyBars() }
    DisposableEffect(dark, within, hill, app.route, app.returned) {
        applyBars()
        onDispose {}
    }
}

/** 选时弹窗有自己的窗口，直接设；选时页只上报天色，离开时才不会盖掉下一页的系统栏。 */
@Composable
internal fun SunsetTimeBars(app: AppState, darkSky: Boolean) {
    val view = LocalView.current
    DisposableEffect(view, darkSky) {
        val dialog = (view.parent as? DialogWindowProvider)?.window
        if (dialog == null) app.timeSky = darkSky
        else WindowCompat.getInsetsController(dialog, view).isAppearanceLightStatusBars = !darkSky
        onDispose {}
    }
}

private fun home(route: String) = route == AppState.Home || route == AppState.Library

/** 返回退出方向：从左边缘右滑返回时当前页往右走（+1），从右边缘左滑返回时当前页往左走（-1）；非边缘返回默认向右退出（+1）。 */
internal fun backExitSign(edge: Int?): Int = if (edge == BackEventCompat.EDGE_RIGHT) -1 else 1

/** 山里的页面从下面升上来，纸面上的页面从右边推入；返回跟着边缘手势方向走。 */
private fun turn(from: String, to: String, back: Boolean, backEdge: Int?, reducedMotion: Boolean): ContentTransform {
    if (reducedMotion) return ContentTransform(EnterTransition.None, ExitTransition.None, sizeTransform = null)
    // 选好时间后日已经落进山里，再横推一次会打断它（边缘手势返回仍跟手指）。
    if (back && backEdge == null && from.startsWith("time:")) {
        return ContentTransform(fadeIn(tween(180)), fadeOut(tween(140)), sizeTransform = null)
    }
    val rising = setOf("search", "ask", "reask")
    val up = if (back) from.substringBefore(':') in rising else to.substringBefore(':') in rising
    if (up && (!back || backEdge == null)) {
        return if (back) ContentTransform(
            fadeIn(tween(200)),
            slideOutVertically(tween(280, easing = EaseIn)) { it / 3 } + fadeOut(tween(220)),
            targetContentZIndex = -1f,
            sizeTransform = null,
        ) else ContentTransform(
            slideInVertically(tween(360, easing = EaseOut)) { it / 4 } + fadeIn(tween(200)),
            fadeOut(tween(160)),
            sizeTransform = null,
        )
    }
    if (back) {
        val exitSign = backExitSign(backEdge)
        return ContentTransform(
            targetContentEnter = slideInHorizontally(tween(260, easing = EaseOut)) { -exitSign * it / 5 } + fadeIn(tween(200)),
            initialContentExit = slideOutHorizontally(tween(260, easing = EaseOut)) { exitSign * it },
            targetContentZIndex = -1f,
            sizeTransform = null,
        )
    }
    return ContentTransform(
        targetContentEnter = slideInHorizontally(tween(260, easing = EaseOut)) { it / 3 } + fadeIn(tween(170, easing = EaseOut)),
        initialContentExit = slideOutHorizontally(tween(220, easing = EaseOut)) { -it / 6 } + fadeOut(tween(140)),
        sizeTransform = null,
    )
}

@Composable
private fun Page(app: AppState, route: String, sun: SunState) {
    val head = route.substringBefore(':')
    val rest = route.substringAfter(':', "")
    val id = rest.substringBefore('/')
    val tail = rest.substringAfter('/', "")
    when (head) {
        AppState.Home, AppState.Library -> { HomePage(app, sun); return }
        "search", "ask", "reask" -> { FindPage(app, route); return }
        "settings" -> { SettingsPage(app); return }
        "pending" -> { PendingPage(app); return }
        "scan" -> { ScanPage(app); return }
        "invite" -> { InvitePage(app); return }
        "memory" -> { MemoryPage(app, app.record(id), id, tail); return }
    }
    // 本机删了、服务器又改过的一页，仍要能打开来选版本。
    val undecided = head == "conflict" && id in app.data.conflicts
    val record = app.record(id)?.takeIf { undecided || it.str("deleted_at").isBlank() }
    // 和服务器上已有的一页合并后，本机这一页换了号。
    val moved = remember(app.data.revision, id) { app.store.get("redirect:$id") }
    LaunchedEffect(moved, record == null) { if (record == null && moved.isNotBlank()) app.swap(route.replace(id, moved)) }
    if (record == null) { GonePage(app); return }
    when (head) {
        "detail" -> when (Kind.from(record.str("type"))) {
            Kind.article -> ArticlePage(app, record)
            Kind.task -> TaskPage(app, record)
            else -> IdeaPage(app, record)
        }
        "judge" -> JudgePage(app, record)
        "talk" -> TalkPage(app, record)
        "time" -> TimePage(app, record)
        "edit" -> EditPage(app, record)
        "share" -> PosterPage(app, record)
        "snapshot" -> SnapshotPage(app, record, tail)
        "manual" -> ManualPage(app, record)
        "conflict" -> ConflictPage(app, record)
        else -> GonePage(app)
    }
}
