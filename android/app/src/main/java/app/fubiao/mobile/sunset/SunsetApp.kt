package app.fubiao.mobile.sunset

import android.content.ContextWrapper
import android.net.ConnectivityManager
import androidx.activity.BackEventCompat
import androidx.activity.ComponentActivity
import androidx.activity.compose.PredictiveBackHandler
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
import app.fubiao.mobile.*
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

private val Pages = setOf("home", "library", "search", "ask", "reask", "settings", "pending", "login", "scan", "invite", "conflict",
    "detail", "judge", "talk", "time", "edit", "share", "memory", "snapshot", "manual")

@Composable
internal fun SunsetApp(store: Store, network: Network, voice: Voice, quick: QuickCapture, destination: String, request: Int, foreground: Boolean) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val app = remember(store, network) { AppState(context, store, network, voice, quick, scope) }
    ObserveSunsetData(app)
    KeepWhenLeaving(app.recorder)
    val sun = remember { VoiceKeyState() }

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
        if (app.receipt != null && app.receipt?.voice == null) {
            delay(ReceiptMillis)
            app.receipt = null
        }
    }
    LaunchedEffect(app.data.ready) {
        if (app.data.ready) {
            SpaceManager.consumeNotice()?.let { app.say(it, act = null) }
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
    LaunchedEffect(foreground, app.data.paired, store.space) {
        while (foreground && app.data.paired) { SyncWorker.enqueue(context, store.space); delay(8000) }
    }

    val barHost = remember { TideBarsHost() }
    val activeBarRoute = if (app.data.ready) barRouteKey(app.route) else null
    if (!app.data.ready) {
        HomeLoadingPlaceholder()
        ApplyTideBars(barHost, activeRoute = null, defaultDark = tones.dark, foreground = foreground)
        return
    }
    val pages = rememberSaveableStateHolder()
    val settled = remember { booleanArrayOf(false) }
    val transition = rememberTransition(transitionState, label = "page")
    transition.AnimatedContent(
        modifier = Modifier.fillMaxSize(),
        transitionSpec = { turn(initialState, targetState, app.returning, app.backEdge, reducedMotion) },
        contentKey = { barRouteKey(it) },
    ) { route ->
        val key = barRouteKey(route)
        val active = key == activeBarRoute
        Box(Modifier.fillMaxSize().pageInput(active)) {
            // 往前进一页从头看；返回，或旋转、被系统收走后重开，都接着原来的位置。
            remember(key) { if (settled[0] && !app.returning) pages.removeState(key); settled[0] = true }
            pages.SaveableStateProvider(key) {
                CompositionLocalProvider(
                    LocalTideBarsActive provides active,
                    LocalTideBarsSlot provides remember(barHost, key) { TideBarsSlot(barHost, key) },
                ) {
                    Page(app, route, sun)
                }
            }
        }
    }
    RowMenuHost(app)
    ApplyTideBars(barHost, activeRoute = activeBarRoute, defaultDark = tones.dark, foreground = foreground)
    val pendingLocalImport by SpaceManager.pendingLocalImportFlow(context).collectAsState()
    val matchingImport = pendingLocalImport?.takeIf { it.target == store.space }
    if (matchingImport != null) {
        LocalImportConfirmSheet(app, matchingImport)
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

/** 说到一半来电话、切走或切账号空间：已经说的先收进原空间，不丢也不写进新空间。 */
@Composable
internal fun KeepWhenLeaving(recorder: VoiceCaptureController) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, recorder) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_PAUSE) recorder.finishOrCancel(cancel = false) }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            recorder.abortIfActive()
        }
    }
}

/** 录音提示的计时，以及离开页面、又开始录时撤下它。撤下即放行上传。 */
@Composable
private fun VoiceReceiptLife(app: AppState) {
    val voice = app.receipt?.voice
    if (voice != null) LaunchedEffect(voice, app.landing, voice.changes) {
        if (app.landing) return@LaunchedEffect
        if (voice.changes == 0) app.holdWhileShown(voice)
        delay(voice.stayMillis)
        if (app.receipt?.voice === voice) app.receipt = null
    }
    LaunchedEffect(app.recorder.recording) { if (app.recorder.recording) app.dismissVoiceReceipt() }
    LaunchedEffect(app.route) {
        val shown = app.receipt?.voice ?: return@LaunchedEffect
        if (barRouteKey(shown.route) != barRouteKey(app.route)) app.dismissVoiceReceipt()
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, app) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) app.dismissVoiceReceipt() }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            app.dismissVoiceReceipt()
        }
    }
}

/** 收下之后说一句结果，能撤销。首页和桌面上的快速收下共用。 */
@Composable
internal fun QuickReceipts(app: AppState) {
    VoiceReceiptLife(app)
    val context = LocalContext.current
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
                val undo: (() -> Unit)? = token?.let {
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
                }
                if ((receipt.sunset as? SunsetCaptureResult.Created)?.held == true) {
                    val time = at?.let { "${TodoTime.headline(it, Instant.now(), ZoneId.systemDefault())} 提醒" }.orEmpty()
                    app.receipt = Receipt(VoiceSaved(receipt.id,
                        app.store.record(receipt.id)?.str("processing_mode") == "think", time,
                        voiceToastMillis(context), app.route), undo)
                } else app.say(text, act = undo)
            }
        }
        app.offerPrimer(receipt.remindAt)
    }
}

/** 单个页面的系统栏诉求：深浅状态栏与导航栏图标。 */
internal data class TideBarSpec(val darkStatus: Boolean, val darkNavigation: Boolean)

/**
 * 活动窗口的系统栏仲裁器。
 * 每一页把诉求挂在对应路由槽位上，转场退出中或预测返回预览中的页面不会覆盖当前页；
 * 未声明的页面回退到当前主题的 [defaultDark]，避免旧页系统栏泄漏。
 */
internal class TideBarsHost {
    private val slots = mutableMapOf<String, LinkedHashMap<Any, TideBarSpec>>()
    var version by mutableIntStateOf(0)
        private set

    fun set(route: String, token: Any, spec: TideBarSpec) {
        val map = slots.getOrPut(route) { LinkedHashMap() }
        if (map[token] == spec) return
        map[token] = spec
        version++
    }

    fun clear(route: String, token: Any) {
        val map = slots[route] ?: return
        if (map.remove(token) != null) {
            if (map.isEmpty()) slots.remove(route)
            version++
        }
    }

    fun resolve(activeRoute: String?, defaultDark: Boolean): TideBarSpec {
        val custom = activeRoute?.let { slots[it]?.values?.lastOrNull() }
        return custom ?: TideBarSpec(defaultDark, defaultDark)
    }
}

private class TideBarsSlot(private val host: TideBarsHost, private val route: String) {
    fun set(token: Any, spec: TideBarSpec) = host.set(route, token, spec)
    fun clear(token: Any) = host.clear(route, token)
}

private val LocalTideBarsSlot = compositionLocalOf<TideBarsSlot?> { null }
internal val LocalTideBarsActive = compositionLocalOf { true }

internal fun barRouteKey(route: String): String = if (home(route)) AppState.Home else route

/** 转场时只有当前页能接管系统栏，调用放在画出实际背景的页面。 */
@Composable
internal fun TideBars(darkStatus: Boolean, darkNavigation: Boolean = tones.dark) {
    val view = LocalView.current
    val dialogWindow = (view.parent as? DialogWindowProvider)?.window
    if (dialogWindow != null) {
        SideEffect { applySystemBars(dialogWindow, darkStatus, darkNavigation) }
        return
    }
    val slot = LocalTideBarsSlot.current
    if (slot != null) {
        val token = remember { Any() }
        val spec = TideBarSpec(darkStatus, darkNavigation)
        DisposableEffect(slot, token) {
            slot.set(token, spec)
            onDispose { slot.clear(token) }
        }
        SideEffect { slot.set(token, spec) }
    } else if (LocalTideBarsActive.current) {
        SideEffect {
            val window = view.activityWindow() ?: return@SideEffect
            applySystemBars(window, darkStatus, darkNavigation)
        }
    }
}

@Composable
private fun ApplyTideBars(host: TideBarsHost, activeRoute: String?, defaultDark: Boolean, foreground: Boolean) {
    val view = LocalView.current
    val version = host.version
    SideEffect {
        val window = view.activityWindow() ?: return@SideEffect
        val spec = host.resolve(activeRoute, defaultDark)
        applySystemBars(window, spec.darkStatus, spec.darkNavigation)
    }
    @Suppress("UNUSED_EXPRESSION")
    version to foreground
}

private fun android.view.View.activityWindow() =
    generateSequence(context) { (it as? ContextWrapper)?.baseContext }
        .filterIsInstance<ComponentActivity>().firstOrNull()?.window

private fun applySystemBars(window: android.view.Window, darkStatus: Boolean, darkNavigation: Boolean) {
    if (android.os.Build.VERSION.SDK_INT >= 29) window.isNavigationBarContrastEnforced = false
    WindowCompat.getInsetsController(window, window.decorView).apply {
        isAppearanceLightStatusBars = !darkStatus
        isAppearanceLightNavigationBars = !darkNavigation
    }
}
private fun home(route: String) = route == AppState.Home || route == AppState.Library

/** 返回退出方向：从左边缘右滑返回时当前页往右走（+1），从右边缘左滑返回时当前页往左走（-1）；非边缘返回默认向右退出（+1）。 */
internal fun backExitSign(edge: Int?): Int = if (edge == BackEventCompat.EDGE_RIGHT) -1 else 1

/** 搜索从顶部出现，翻页和预测返回沿用横向方向。 */
private fun turn(from: String, to: String, back: Boolean, backEdge: Int?, reducedMotion: Boolean): ContentTransform {
    if (reducedMotion) return ContentTransform(EnterTransition.None, ExitTransition.None, sizeTransform = null)
    val searchEnter = !back && to.substringBefore(':') == "search"
    val searchExit = back && backEdge == null && from.substringBefore(':') == "search"
    if (searchEnter || searchExit) {
        return if (searchEnter) ContentTransform(
            fadeIn(tween(200)) + slideInVertically(tween(260, easing = EaseOut)) { -it / 12 },
            fadeOut(tween(160)), sizeTransform = null,
        ) else ContentTransform(
            fadeIn(tween(200)), fadeOut(tween(180)) + slideOutVertically(tween(260, easing = EaseIn)) { -it / 12 },
            targetContentZIndex = -1f, sizeTransform = null,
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
private fun Page(app: AppState, route: String, sun: VoiceKeyState) {
    val head = route.substringBefore(':')
    val rest = route.substringAfter(':', "")
    val id = rest.substringBefore('/')
    val tail = rest.substringAfter('/', "")
    when (head) {
        AppState.Home, AppState.Library -> { HomePage(app, sun); return }
        "search", "ask", "reask" -> { FindPage(app, route); return }
        "settings" -> { SettingsPage(app); return }
        "pending" -> { PendingPage(app); return }
        "login" -> { LoginPage(app); return }
        "scan" -> { ScanPage(app); return }
        "invite" -> { InvitePage(app); return }
        "memory" -> { MemoryPage(app, app.record(id), id, tail); return }
    }
    // 别处删掉、还没选的一页，从哪条路进来都先选。
    if (id in app.data.gone) { HeldPage(app, id); return }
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
