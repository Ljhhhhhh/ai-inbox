package app.fubiao.mobile.sunset

import android.content.pm.PackageManager
import android.view.HapticFeedbackConstants
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.layout
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.fubiao.mobile.*
import app.fubiao.mobile.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import kotlin.math.roundToInt

private const val SeenRelationsKey = "tide_seen_relations"
private val ComposerOrderedKinds = listOf(Kind.idea, Kind.article, Kind.task, Kind.note)
private var boatArrivedThisSession = false

/**
 * 浮标首页（docs/android-fubiao.md）：
 * - 上方海景承载今日最要紧的一件事，上滑先收海景再滚列表，下滑反过来，全开后继续下拉进入搜索。
 * - 下方圆角纸面放五类标签（跟手小潮线）、列表、唯一关联卡、空白引导。
 * - 底部收起为悬浮输入条与声波键，点按展开写字面板，长按或点按录音，存好后飞进第一行底板。
 */
@Composable
internal fun HomePage(app: AppState, sun: VoiceKeyState) {
    val c = tones
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val view = LocalView.current
    val now = rememberNow()
    val zone = ZoneId.systemDefault()
    val data = app.data

    val session = rememberWriteSession(app.quick)
    val pending = rememberPendingVoices(app, sun)
    val listening = app.recorder.recording
    val imeVisible = rememberImeVisible()
    val player = rememberRecordingPlayer(listening)
    DisposableEffect(player) {
        onDispose { player.stop() }
    }

    var writingOpen by rememberSaveable { mutableStateOf(false) }
    // 写字面板或键盘盖住提示，就当它没了，照常上传。
    LaunchedEffect(writingOpen, imeVisible) { if (writingOpen || imeVisible) app.dismissVoiceReceipt() }
    var drawerOpen by rememberSaveable { mutableStateOf(false) }
    var rescheduleTarget by remember { mutableStateOf<JSONObject?>(null) }
    var relationSheet by remember { mutableStateOf<HomeRelationCard?>(null) }
    var composerHeightPx by remember { mutableIntStateOf(0) }
    var headlineHeightPx by remember { mutableIntStateOf(0) }

    // 防止连点与动画中重复提交
    var inFlightTodos by remember { mutableStateOf(emptySet<String>()) }
    var doneCollapsed by rememberSaveable { mutableStateOf(false) }
    var pinnedToday by remember { mutableStateOf<Map<String, JSONObject>>(emptyMap()) }
    var visualDoneIds by remember { mutableStateOf(emptySet<String>()) }
    var justDone by remember { mutableStateOf<JustDoneReminder?>(null) }
    var justDoneUndo by remember { mutableStateOf<TaskUndo?>(null) }

    // 离开首页时收起「今天的提醒都完成了」
    DisposableEffect(Unit) {
        onDispose {
            app.landing = false
            justDone = null
            justDoneUndo = null
        }
    }

    // 本机记录的已看/已收起关联卡
    var dismissedRelations by remember { mutableStateOf<Set<String>>(emptySet()) }
    LaunchedEffect(Unit) {
        val loaded = withContext(Dispatchers.IO) { readSeenRelations(app.store) }
        dismissedRelations = loaded
    }
    fun dismissRelation(key: String) {
        if (key in dismissedRelations) return
        val next = dismissedRelations + key
        dismissedRelations = next
        app.scope.launch(Dispatchers.IO) { writeSeenRelations(app.store, next) }
    }

    // 刚存好的新记录与「收下飞进第一行」动画状态（坐标仅存普通容器，摆放回调不触发重组）
    var deferredLandId by remember { mutableStateOf("") }
    var landedId by remember { mutableStateOf("") }
    val voiceButtonCenter = remember { arrayOf(Offset.Zero) }
    // 松手时滑块或按钮的位置；没有时从声波键起飞。
    val releaseSpot = remember { arrayOf(Offset.Zero) }
    var flyThink by remember { mutableStateOf(false) }
    val listTopLeftInRoot = remember { arrayOf(Offset.Zero) }
    var flyingActive by remember { mutableStateOf(false) }
    var flyStart by remember { mutableStateOf(Offset.Zero) }
    var flyTarget by remember { mutableStateOf(Offset.Zero) }
    var flyTab by remember { mutableStateOf(LibraryTab.All) }
    val flyElapsedMs = remember { Animatable(0f) }

    val tabCrossFade = remember { Animatable(1f) }
    var reduceMotion by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { reduceMotion = motionOff() }

    // 冷启动帆船从左滑进 14 dp，仅一次
    val boatOffsetDp = remember {
        Animatable(if (boatArrivedThisSession) 0f else TideMotion.BoatStartOffsetDp)
    }
    LaunchedEffect(Unit) {
        if (!boatArrivedThisSession) {
            boatArrivedThisSession = true
            if (motionOff()) boatOffsetDp.snapTo(0f)
            else boatOffsetDp.animateTo(0f, TideMotion.boatSpec())
        }
    }

    // 海景只停在展开或收起（离开再回首页保持原状态，冷启动展开）
    var savedCollapsed by rememberSaveable { mutableStateOf(false) }
    val collapse = remember { SeaCollapseState(savedCollapsed) }
    val buoy = remember { HomeBuoyState() }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(collapse) {
        snapshotFlow { collapse.collapsed }.collect { savedCollapsed = it }
    }
    val seaGeometry = remember { SeaAnchors() }
    SideEffect {
        collapse.scope = scope
        collapse.slopPx = with(density) { 12.dp.toPx() }
        collapse.onCommit = { view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK) }
        collapse.reducedMotion = reduceMotion
        buoy.visible = { !collapse.collapsed && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) }
    }

    // 系统栏深浅在独立轻量组合里按过线同步，滚动途中不触发整个首页重组
    val nightValue = if (c.dark) 1f else 0f
    HomeSystemBarsSync(collapse = collapse, nightValue = nightValue)

    val messagesByItem by produceState(emptyMap(), data.revision) {
        value = withContext(Dispatchers.IO) { loadMessagesByItem(app.store, data.queue) }
    }
    val pendingByItem = remember(data.revision) { data.queue.groupBy { it.target } }
    val minuteBucket = now.epochSecond / 60L

    // 海面写哪一件事
    val isBlankHome = data.alive.isEmpty()
    val seaHeadline = remember(data.revision, minuteBucket, justDone) {
        headline(data.records, now, zone, justDone)
    }
    val headlineRecordId = if (isBlankHome) "" else seaHeadline.recordId.takeIf {
        seaHeadline.kind == SeaHeadlineKind.TodayScheduled ||
            seaHeadline.kind == SeaHeadlineKind.EarlierOverdue ||
            seaHeadline.kind == SeaHeadlineKind.TodayProposed
    }.orEmpty()
    // 在列表第一行点圈做完时，让它停在原位把对勾放完，再换下一条。
    var heldHeadlineId by remember { mutableStateOf<String?>(null) }
    val listHeadlineId = heldHeadlineId ?: headlineRecordId
    val headlineFlies = headlineRecordId.isNotEmpty() && listHeadlineId == headlineRecordId
    SideEffect { collapse.headlineFlies = headlineFlies }
    // 海面那条换了内容，或要开面板：立即停到当前停靠端。
    LaunchedEffect(
        headlineRecordId, seaHeadline.kind, seaHeadline.label, seaHeadline.timeText, seaHeadline.title,
        listening, writingOpen,
    ) { collapse.snap() }

    // 太阳下沉与灯塔亮灯（今天最后一条提醒完成时落 26 dp、亮灯；撤销时升回）
    val sunDropDp = remember { Animatable(0f) }
    val lampAlpha = remember { Animatable(0f) }
    LaunchedEffect(seaHeadline.kind, reduceMotion) {
        if (seaHeadline.kind == SeaHeadlineKind.JustDone) {
            if (reduceMotion) {
                sunDropDp.snapTo(TideMotion.SunDropMaxDp)
                lampAlpha.snapTo(1f)
            } else {
                coroutineScope {
                    launch { sunDropDp.animateTo(TideMotion.SunDropMaxDp, TideMotion.sunSetSpec()) }
                    launch { lampAlpha.animateTo(1f, TideMotion.sunSetSpec()) }
                }
            }
        } else if (sunDropDp.value > 0f || lampAlpha.value > 0f) {
            if (reduceMotion) {
                sunDropDp.snapTo(0f)
                lampAlpha.snapTo(0f)
            } else {
                coroutineScope {
                    launch { sunDropDp.animateTo(0f, TideMotion.sunUndoSpec()) }
                    launch { lampAlpha.animateTo(0f, TideMotion.sunUndoSpec()) }
                }
            }
        }
    }

    // 关联卡（最多一张）
    val homeRelation = remember(data.revision, minuteBucket, dismissedRelations, isBlankHome) {
        if (isBlankHome) null else pickHomeRelation(data.records, now, zone, dismissedRelations)
    }

    val initialTabIndex = remember { LibraryTab.indexOf(app.libraryTab) }
    val pagerState = rememberPagerState(
        initialPage = initialTabIndex,
        pageCount = { LibraryTab.entries.size },
    )
    var preloadNeighbours by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        withFrameNanos {}
        withFrameNanos {}
        preloadNeighbours = true
    }
    HomePagerTabSync(app = app, pagerState = pagerState, collapse = collapse, listening = listening, writingOpen = writingOpen, imeVisible = imeVisible)
    // 切类型、进别的页面、开浮层：同样立即到位。
    LaunchedEffect(collapse, pagerState) {
        snapshotFlow {
            val tab = LibraryTab.at(pagerState.currentPage)
            val sheet = rescheduleTarget != null || relationSheet != null
            listOf(tab, pagerState.currentPageOffsetFraction != 0f, app.route, sheet)
        }.collect {
            val tab = it[0]
            collapse.snap()
            buoy.poke()
            collapse.tabFlies = tab == LibraryTab.All || tab == LibraryTab.Task
        }
    }

    val initialTab = remember { LibraryTab.at(initialTabIndex) }
    var precomputed by remember { mutableStateOf<Map<LibraryTab, List<LibraryEntry>>>(emptyMap()) }
    var precomputedKey by remember { mutableStateOf<List<Any?>>(emptyList()) }
    val computeKey = listOf(
        data.revision, minuteBucket, data.paired, messagesByItem,
        pinnedToday, visualDoneIds, deferredLandId, doneCollapsed, listHeadlineId,
    )
    LaunchedEffect(computeKey) {
        val snapshot = data.records
        val paired = data.paired
        val pendingMap = pendingByItem
        val conflicts = data.conflicts
        val msgs = messagesByItem
        val pinned = pinnedToday
        val doneIds = visualDoneIds
        val hiddenId = deferredLandId
        val collapsedDone = doneCollapsed
        val headId = listHeadlineId
        val computed = withContext(Dispatchers.Default) {
            LibraryTab.entries.associateWith { tab ->
                buildPrecomputedEntries(
                    records = snapshot,
                    tab = tab,
                    now = now,
                    zone = zone,
                    paired = paired,
                    pendingByItem = pendingMap,
                    conflicts = conflicts,
                    messagesByItem = msgs,
                    pinnedToday = pinned,
                    visualDoneIds = doneIds,
                    excludeId = hiddenId,
                    doneCollapsed = collapsedDone,
                    headlineId = headId,
                )
            }
        }
        precomputed = computed
        precomputedKey = computeKey
    }
    val initialTabEntries = remember(
        data.revision, minuteBucket, initialTab, pinnedToday, visualDoneIds,
        deferredLandId, doneCollapsed, listHeadlineId,
    ) {
        if (precomputedKey == computeKey) precomputed[initialTab].orEmpty()
        else buildPrecomputedEntries(
            records = data.records,
            tab = initialTab,
            now = now,
            zone = zone,
            paired = data.paired,
            pendingByItem = pendingByItem,
            conflicts = data.conflicts,
            messagesByItem = messagesByItem,
            pinnedToday = pinnedToday,
            visualDoneIds = visualDoneIds,
            excludeId = deferredLandId,
            doneCollapsed = doneCollapsed,
            headlineId = listHeadlineId,
        )
    }
    fun entriesFor(tab: LibraryTab): List<LibraryEntry> =
        if (precomputedKey == computeKey) precomputed[tab].orEmpty()
        else if (tab == initialTab) initialTabEntries
        else precomputed[tab] ?: emptyList()

    fun closeWritingPanel() {
        writingOpen = false
        drawerOpen = false
        focusManager.clearFocus()
        keyboard?.hide()
    }

    fun openWritingFor(kind: Kind? = null, openAttachments: Boolean = false) {
        if (kind != null) {
            session.edit(app.quick) {
                if (kind == Kind.task) it.copy(chosen = kind)
                else it.copy(chosen = kind, remindAt = "", remindOff = false)
            }
        }
        writingOpen = true
        drawerOpen = openAttachments
    }

    // 返回键优先级：先收附件抽屉 → 收写字面板 → 其他分类先回「最近收下」 → 退出应用
    BackHandler(drawerOpen) { drawerOpen = false }
    BackHandler(!drawerOpen && writingOpen && !listening) { closeWritingPanel() }
    HomeTabBackHandler(app = app, pagerState = pagerState, enabled = !drawerOpen && !writingOpen && !listening)

    fun undoTaskWithGuard(id: String, token: TaskUndo, settled: () -> Unit = {}) {
        app.scope.launch {
            app.undoTask(id, token)
                .onSuccess {
                    settled()
                    pinnedToday = pinnedToday - id
                    visualDoneIds = visualDoneIds - id
                    if (justDone?.id == id) {
                        justDone = null
                        justDoneUndo = null
                    }
                    app.say("已撤销", act = null)
                }
                .onFailure { err ->
                    app.warn(err.message.orEmpty().ifBlank { "没能撤销。" })
                }
        }
    }

    fun completeTodoFromHeadline(record: JSONObject) {
        val id = record.str("id")
        if (id in inFlightTodos || !record.openTask()) return
        inFlightTodos = inFlightTodos + id
        val title = rowTitle(record)
        app.scope.launch {
            val result = app.changeTask(id, TaskChange.Complete)
            result.onSuccess { token ->
                view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
                val remaining = app.data.records.filterNot { it.str("id") == id }
                val nextHead = headline(remaining, Instant.now(), zone, null)
                if (nextHead.kind == SeaHeadlineKind.Quiet) {
                    justDone = JustDoneReminder(id, title)
                    justDoneUndo = token
                }
                buoy.done()
                app.say("做完了") { undoTaskWithGuard(id, token, buoy::undone) }
            }.onFailure { err ->
                app.warn(err.message ?: "没能标成做完，请再试一次。")
            }
            inFlightTodos = inFlightTodos - id
        }
    }

    fun completeTodoFromCircle(record: JSONObject, section: LibrarySection) {
        val id = record.str("id")
        if (id in inFlightTodos || id in visualDoneIds || !record.openTask()) return
        inFlightTodos = inFlightTodos + id
        val holdInToday = section == LibrarySection.TodayTodo
        if (holdInToday) pinnedToday = pinnedToday + (id to record)
        val holdOnTop = section == LibrarySection.SeaHeadline
        if (holdOnTop) heldHeadlineId = id
        app.scope.launch {
            val result = app.changeTask(id, TaskChange.Complete)
            result.onSuccess { token ->
                view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
                visualDoneIds = visualDoneIds + id
                buoy.done()
                app.say("做完了") { undoTaskWithGuard(id, token, buoy::undone) }
                if (holdInToday || holdOnTop) {
                    if (!motionOff()) delay(520)
                    pinnedToday = pinnedToday - id
                    if (heldHeadlineId == id) heldHeadlineId = null
                }
                visualDoneIds = visualDoneIds - id
                inFlightTodos = inFlightTodos - id
            }.onFailure { err ->
                pinnedToday = pinnedToday - id
                if (heldHeadlineId == id) heldHeadlineId = null
                visualDoneIds = visualDoneIds - id
                inFlightTodos = inFlightTodos - id
                app.warn(err.message ?: "没能标成做完，请再试一次。")
            }
        }
    }

    fun reopenTodoFromCircle(record: JSONObject) {
        val id = record.str("id")
        if (id in inFlightTodos || !record.done()) return
        inFlightTodos = inFlightTodos + id
        app.scope.launch {
            val result = app.changeTask(id, TaskChange.Reopen)
            result.onSuccess { token ->
                view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                buoy.undone()
                app.say("重新打开了") { undoTaskWithGuard(id, token, buoy::done) }
            }.onFailure { err ->
                app.warn(err.message ?: "没能重新打开，请再试一次。")
            }
            inFlightTodos = inFlightTodos - id
        }
    }

    fun confirmProposedFromRow(record: JSONObject, proposedAt: String, proposedZone: String) {
        val id = record.str("id")
        if (id in inFlightTodos || proposedAt.isBlank()) return
        inFlightTodos = inFlightTodos + id
        app.scope.launch {
            val result = app.changeTask(id, TaskChange.Confirm, time = proposedAt, zone = proposedZone)
            result.onSuccess { token ->
                view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
                app.offerPrimer(proposedAt)
                app.say("已设提醒") { undoTaskWithGuard(id, token) }
            }.onFailure { err ->
                app.warn(err.message ?: "没能确认提醒时间。")
            }
            inFlightTodos = inFlightTodos - id
        }
    }

    fun hasSeaRow(tab: LibraryTab): Boolean =
        (entriesFor(tab).firstOrNull() as? LibraryEntry.Item)?.section == LibrarySection.SeaHeadline

    /** 列表里某一行底板中心的根坐标；那一行还没摆出来时给列表里第一个普通行的位置。 */
    fun landingPoint(tab: LibraryTab, key: String?, skipSeaRow: Boolean): Offset {
        val list = app.libraryLists.getValue(tab)
        val item = if (key == null) null else list.layoutInfo.visibleItemsInfo.firstOrNull { it.key == key }
        val rowHeight = seaGeometry.row(tab).height
        val scrolled = if (list.firstVisibleItemIndex == 0) list.firstVisibleItemScrollOffset.toFloat() else rowHeight
        val below = hasSeaRow(tab) && (item?.index ?: 0) > 0
        val shift = if (below) seaRowShift(rowHeight, collapse.pose()[SeaCh.GAP], scrolled) else 0f
        val top = item?.offset?.toFloat() ?: if (skipSeaRow && hasSeaRow(tab)) rowHeight - scrolled else 0f
        val extra = if (item == null && skipSeaRow && hasSeaRow(tab) && !collapse.collapsed) rowHeight else 0f
        return with(density) {
            Offset(
                x = listTopLeftInRoot[0].x + 42.dp.toPx(),
                y = listTopLeftInRoot[0].y + 2.dp.roundToPx() + top - shift - extra + 33.dp.toPx(),
            )
        }
    }

    /**
     * 存好之后才播「收下飞进第一行」：
     * - 当前类型看不到新记录时先切到「最近收下」，海景保持原样，列表回顶；
     * - 44 dp 的 fill 圆从录音键/按钮真实位置飞向第一行底板真实位置（0–620 ms），300 ms 起下方行让出位置。
     */
    fun landNewRecord(newId: String, kind: Kind, launchFrom: Offset = voiceButtonCenter[0]) {
        deferredLandId = newId
        landedId = newId
        scope.launch {
            val active = LibraryTab.at(pagerState.currentPage)
            val targetTab = if (tabShowsKind(active, kind)) active else LibraryTab.All
            val targetIdx = LibraryTab.entries.indexOf(targetTab)
            val listState = app.libraryLists.getValue(targetTab)
            if (targetTab != active) {
                app.libraryTab = targetTab.key
                if (motionOff()) {
                    pagerState.scrollToPage(targetIdx)
                    if (listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 0) {
                        listState.scrollToItem(0)
                    }
                } else {
                    tabCrossFade.animateTo(0f, tween(100, easing = EaseOut))
                    pagerState.scrollToPage(targetIdx)
                    if (listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 0) {
                        listState.scrollToItem(0)
                    }
                    tabCrossFade.animateTo(1f, tween(130, easing = EaseOut))
                }
            } else if (listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 0) {
                if (motionOff()) {
                    listState.scrollToItem(0)
                } else {
                    if (listState.firstVisibleItemIndex > 20) listState.scrollToItem(15)
                    listState.animateScrollToItem(0)
                }
            }

            val record = app.store.record(newId)
            val records = if (record == null) app.data.records
                else app.data.records.filterNot { it.str("id") == newId } + record
            val onSeaTab = targetTab == LibraryTab.All || targetTab == LibraryTab.Task
            val becomesSea = onSeaTab && headline(records, Instant.now(), zone, justDone).recordId == newId
            // 展开时它写在海面上，列表里没有它的底板，不飞。
            val hasSlot = !(becomesSea && !collapse.collapsed)
            val slotKey = if (becomesSea) null else landingSlotKey(
                next = buildLibraryEntries(
                    records, targetTab, Instant.now(), zone, pinnedToday,
                    doneCollapsed = doneCollapsed, headlineId = listHeadlineId,
                ),
                currentKeys = entriesFor(targetTab).mapTo(HashSet()) { it.key },
                newId = newId,
            )
            val dest = landingPoint(targetTab, slotKey, skipSeaRow = !becomesSea)
            val canFly = !motionOff() && hasSlot && launchFrom != Offset.Zero
            // 会思考的圆里是星，只存着的是声波。
            flyThink = record != null && record.str("audio_id").isNotBlank() && record.str("processing_mode") == "think"
            if (canFly) {
                flyStart = launchFrom
                flyTarget = dest
                flyTab = targetTab
                flyElapsedMs.snapTo(0f)
                flyingActive = true
                coroutineScope {
                    launch {
                        var landed = false
                        flyElapsedMs.animateTo(
                            TideMotion.FlyTotalMs.toFloat(),
                            tween(TideMotion.FlyTotalMs, easing = LinearEasing),
                        ) {
                            // 圆点落定那一刻浮标沉一下。
                            if (!landed && value >= TideMotion.FlyGlideEndMs) {
                                landed = true
                                app.landing = false
                                buoy.saved()
                            }
                        }
                    }
                    launch {
                        delay(TideMotion.FlyRowsShiftStartMs.toLong())
                        deferredLandId = ""
                    }
                }
                flyingActive = false
            } else {
                deferredLandId = ""
                buoy.saved()
            }
            app.landing = false
            delay(900)
            if (landedId == newId) landedId = ""
        }
    }

    suspend fun keepVoice(audioId: String, duration: Long): Boolean {
        // 录音提示等圆点落定再升起。
        app.landing = true
        var saved = false
        try {
            saved = pending.keep(audioId, duration)
        } finally {
            if (!saved) app.landing = false
        }
        if (saved) {
            val createdKind = Kind.from(app.store.record(audioId)?.str("type").orEmpty().ifBlank { Kind.idea.name })
            val from = releaseSpot[0].takeIf { it != Offset.Zero } ?: voiceButtonCenter[0]
            releaseSpot[0] = Offset.Zero
            landNewRecord(audioId, createdKind, launchFrom = from)
        }
        return saved
    }

    val nestedScroll = remember(app, pagerState, density, collapse) {
        collapse.nestedScrollConnection(
            scope = scope,
            density = density.density,
            canPullToSearch = { !listening && !writingOpen && !drawerOpen && !imeVisible && !pagerState.isScrollInProgress },
            isListAtTop = {
                if (isBlankHome) true
                else {
                    val tab = LibraryTab.at(pagerState.currentPage)
                    val ls = app.libraryLists.getValue(tab)
                    ls.firstVisibleItemIndex == 0 && ls.firstVisibleItemScrollOffset == 0
                }
            },
            onPullReadyHaptic = { view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK) },
            onOpenSearch = {
                view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
                app.go("search")
            },
        )
    }

    val navBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val statusTop = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val measuredComposerDp = with(density) { composerHeightPx.toDp() }
    val bottomClearance = maxOf(measuredComposerDp + 18.dp, 86.dp + navBottom)
    val tabsScroll = rememberScrollState()

    val isQuietHeight = !isBlankHome && seaHeadline.compact
    val configScreenWidthDp = androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp.dp
    val basePaperTopDp = if (isQuietHeight) {
        quietPaperTopDp(configScreenWidthDp, statusTop)
    } else {
        SeaPaperTopTallDp + (statusTop - 36.dp).coerceAtLeast(0.dp)
    }
    val measuredHeadlineDp = with(density) { headlineHeightPx.toDp() }
    val hasMoreChip = !isBlankHome && seaHeadline.moreCount > 0
    val largeFont = density.fontScale > 1.25f
    val headlineBoxTopDp = when {
        largeFont -> statusTop + SeaTopBarHeightDp + 8.dp
        hasMoreChip -> (statusTop + SeaTopBarHeightDp - 16.dp).coerceAtLeast(statusTop)
        else -> (statusTop + SeaTopBarHeightDp - 4.dp).coerceAtLeast(statusTop)
    }
    val headlineTopOffset = when {
        largeFont -> 0.dp
        isQuietHeight || isBlankHome -> 12.dp
        hasMoreChip -> 0.dp
        else -> 4.dp
    }
    val minTopForHeadline = headlineBoxTopDp + headlineTopOffset + measuredHeadlineDp + 14.dp
    val targetPaperTopDp = maxOf(basePaperTopDp, minTopForHeadline)
    val animatedPaperTopDp by animateDpAsState(
        targetValue = targetPaperTopDp,
        animationSpec = if (reduceMotion) tween(0) else tween(TideMotion.SeaHeightMs, easing = EaseOut),
        label = "sea-paper-top",
    )
    // 无提醒缩矮海面时，海景多往下留 28 dp 垫在纸面后，免得灯塔顶压到右上图标、帆船压到文字。
    val compactSeaExtraDp by animateDpAsState(
        targetValue = if (isQuietHeight) 28.dp else 0.dp,
        animationSpec = if (reduceMotion) tween(0) else tween(TideMotion.SeaHeightMs, easing = EaseOut),
        label = "sea-compact-extra",
    )
    val collapsedPaperTopDp = statusTop + SeaTopBarHeightDp
    val maxCollapsePx = with(density) { (animatedPaperTopDp - collapsedPaperTopDp).coerceAtLeast(0.dp).toPx() }
    SideEffect { collapse.updateMaxCollapse(maxCollapsePx) }

    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .background(c.paper)
            .trackSeaFinger(collapse)
            .nestedScroll(nestedScroll)
    ) {
        val screenWidth = maxWidth
        val seaHeight = seaHeightForPaperTop(animatedPaperTopDp, screenWidth) + compactSeaExtraDp
        // 文字区右沿不超过屏宽 55%（太阳左沿在 58.2%），长标题与大字号下都不压日头
        val headlineMaxWidth = (screenWidth * 0.55f - 20.dp).coerceAtLeast(150.dp)
        val buoyQuiet = animateFloatAsState(
            targetValue = if (isQuietHeight) 1f else 0f,
            animationSpec = if (reduceMotion) tween(0) else tween(TideMotion.SeaHeightMs, easing = EaseOut),
            label = "home-buoy-quiet",
        )
        // 有提醒时按钮就在桅杆上方，矮海面时字在桅杆上方，都不画帆船；「都完成了」只在字放大碰到时不画。
        val boatTopDp = animatedPaperTopDp - screenWidth * ((SeaPaperTopDesignY - 272f) / SeaPaths.Width)
        val headlineBottomDp = headlineBoxTopDp + headlineTopOffset + measuredHeadlineDp
        val hideBoat = !isBlankHome && (seaHeadline.kind != SeaHeadlineKind.JustDone ||
            headlineBottomDp > boatTopDp || density.fontScale > 1.3f)
        // 不画时停在屏幕左边外面，要画时驶进来。
        val boatAwayDp = animateFloatAsState(
            targetValue = if (hideBoat) -140f else 0f,
            animationSpec = when {
                reduceMotion -> tween(0)
                hideBoat -> tween(TideMotion.SeaHeightMs, easing = EaseIn)
                else -> TideMotion.boatSpec()
            },
            label = "home-boat",
        )
        val seaLook = remember(collapse, sunDropDp, lampAlpha, boatOffsetDp, nightValue) {
            SeaLook(
                parallaxPx = { collapse.collapsePx * 0.5f },
                sunDropDp = { sunDropDp.value },
                lamp = { lampAlpha.value },
                boatOffsetDp = { boatAwayDp.value + boatOffsetDp.value },
                night = { nightValue },
            )
        }

        // Layer 0：海景（贴纸面上沿对齐，视差只读 draw 阶段值，不随收起重建图层）
        SeaScene(
            modifier = Modifier
                .fillMaxWidth()
                .height(seaHeight)
                .zIndex(0f),
            look = seaLook,
        )

        // Layer 0.5：浮标，独立图层，逐帧只重画自己
        HomeBuoyLayer(
            state = buoy,
            collapse = collapse,
            recorder = app.recorder,
            active = !writingOpen && rescheduleTarget == null && relationSheet == null,
            quiet = buoyQuiet,
            // 字放大后矮海面的两行字会伸到 189 那个位置，浮标让到高海面的位置。
            largeFont = density.fontScale > 1.15f,
            paperTop = animatedPaperTopDp,
            seaExtra = compactSeaExtraDp,
            night = c.dark,
            sunset = { sunDropDp.value / TideMotion.SunDropMaxDp },
            modifier = Modifier
                .fillMaxWidth()
                .height(seaHeight)
                .zIndex(.5f),
        )

        // Layer 1：海面文字与按钮（裁切在顶栏之下，上滑收起不压住顶栏文字）
        Box(
            Modifier
                .fillMaxWidth()
                .padding(top = headlineBoxTopDp)
                .height((animatedPaperTopDp - headlineBoxTopDp).coerceAtLeast(0.dp))
                .clipToBounds()
                .zIndex(1f)
                .draggable(
                    orientation = Orientation.Vertical,
                    enabled = !listening && !writingOpen && !isBlankHome,
                    state = rememberDraggableState { delta -> collapse.drag(-delta, -collapse.fingerVelocityY()) },
                    onDragStopped = { velocity -> collapse.release(-velocity) },
                )
                .homeBuoyTouch(
                    state = buoy,
                    collapse = collapse,
                    top = headlineBoxTopDp,
                    enabled = !listening && !writingOpen && !drawerOpen && !imeVisible,
                ) { view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK) }
        ) {
            HomeSeaHeadline(
                headline = seaHeadline,
                welcomeMode = isBlankHome,
                now = now,
                zone = zone,
                collapse = collapse,
                listening = listening,
                maxContentWidth = headlineMaxWidth,
                busy = seaHeadline.recordId in inFlightTodos,
                reduceMotion = reduceMotion,
                onOpenDetail = { id -> app.go("detail:$id") },
                onOpenTodos = {
                    app.libraryTab = LibraryTab.Task.key
                    scope.launch {
                        val idx = LibraryTab.entries.indexOf(LibraryTab.Task)
                        if (motionOff()) pagerState.scrollToPage(idx)
                        else pagerState.animateScrollToPage(idx)
                    }
                },
                onComplete = ::completeTodoFromHeadline,
                onConfirmProposed = ::confirmProposedFromRow,
                onReschedule = { rec -> rescheduleTarget = rec },
                geometry = seaGeometry,
                onMore = { id, anchor ->
                    app.data.records.firstOrNull { it.str("id") == id }?.let { record ->
                        app.rowMenu = RowMenuTarget(id, anchor) { completeTodoFromHeadline(record) }
                    }
                },
                onUndoJustDone = {
                    val done = justDone ?: return@HomeSeaHeadline
                    val token = justDoneUndo ?: return@HomeSeaHeadline
                    undoTaskWithGuard(done.id, token)
                },
                modifier = Modifier
                    .wrapContentHeight(align = Alignment.Top, unbounded = true)
                    .padding(start = 20.dp, top = headlineTopOffset)
                    .onSizeChanged { headlineHeightPx = it.height },
            )
        }

        // Layer 2：纸面（上圆角 26 dp，摆放与图层阶段读 collapsePx / 下拉搜索偏移，滑动全程零重组）
        val paperExpandedPx = with(density) { animatedPaperTopDp.toPx() }
        val paperShape = remember { RoundedCornerShape(topStart = SeaPaperRadiusDp, topEnd = SeaPaperRadiusDp) }
        val showPullBanner by remember(collapse) { derivedStateOf { collapse.rawPullDp > 2f } }
        fun paperTopPx(): Int = (paperExpandedPx - collapse.collapsePx + with(density) { collapse.dampedPullDp.dp.toPx() })
            .roundToInt()
            .coerceAtLeast(with(density) { collapsedPaperTopDp.roundToPx() })

        Column(
            Modifier
                .fillMaxSize()
                .zIndex(2f)
                .offset { IntOffset(0, paperTopPx()) }
                .graphicsLayer {
                    shape = if (collapse.progress >= 0.96f) RectangleShape else paperShape
                    clip = true
                }
                .background(c.paper)
        ) {
            // 下拉进搜索提示条（海景全开后继续下拉才出现，连续位移只在布局和图层阶段读）
            if (showPullBanner) {
                HomePullSearchBanner(collapse = collapse)
            }

            if (isBlankHome) {
                Column(
                    Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                        .padding(bottom = bottomClearance),
                ) {
                    val status = syncLine(app)
                    if (status != null) {
                        HomeSyncNotice(status = status, hasError = data.conflicts.isNotEmpty() || data.queue.any { it.error.isNotBlank() }) {
                            app.go("pending")
                        }
                    }
                    if (pending.items.isNotEmpty()) {
                        PendingVoiceRows(app, pending, retry = ::keepVoice)
                    }
                    HomeEmptyWelcome(
                        paired = data.paired,
                        onPickKind = { kind -> openWritingFor(kind = kind) },
                        onEmailLogin = { app.go("login") },
                        onConnectServer = { app.go("scan") },
                    )
                }
            } else {
                // 类型行（最近收下、阅读、想法、待办、笔记）+ 小潮线
                HomeTypeTabs(
                    pagerState = pagerState,
                    tabsScroll = tabsScroll,
                    enabled = !listening,
                    modifier = Modifier.padding(top = 2.dp),
                )

                val status = syncLine(app)
                if (status != null) {
                    HomeSyncNotice(
                        status = status,
                        hasError = data.conflicts.isNotEmpty() || data.queue.any { it.error.isNotBlank() },
                    ) { app.go("pending") }
                }

                if (pending.items.isNotEmpty()) {
                    PendingVoiceRows(app, pending, retry = ::keepVoice)
                }

                HorizontalPager(
                    state = pagerState,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .onGloballyPositioned { coords ->
                            listTopLeftInRoot[0] = coords.boundsInRoot().topLeft
                            seaGeometry.listInPaper = coords.positionInParent().y
                        }
                        .graphicsLayer { alpha = tabCrossFade.value },
                    beyondViewportPageCount = if (preloadNeighbours) 1 else 0,
                    userScrollEnabled = !listening,
                    key = { LibraryTab.at(it).key },
                ) { page ->
                    val tab = LibraryTab.at(page)
                    val entries = entriesFor(tab)
                    val listState = app.libraryLists.getValue(tab)
                    if (entries.isEmpty()) {
                        HomeTabEmptyState(tab = tab, bottomClearance = bottomClearance)
                    } else {
                        val hasSea = (entries.first() as? LibraryEntry.Item)?.section == LibrarySection.SeaHeadline
                        // 海面那条刚插入或撤走的这两帧不做行位移动画，否则和让位的平移叠在一起会跳。
                        var settledSea by remember { mutableStateOf(hasSea) }
                        val seaChanging = settledSea != hasSea
                        LaunchedEffect(hasSea) {
                            withFrameNanos {}
                            withFrameNanos {}
                            settledSea = hasSea
                        }
                        // 列表停在顶部时，新排到最前的条目要露出来，不能被按键值留在视口上面。
                        val firstKey = entries.first().key
                        if (app.libraryFirstKeys[tab] != firstKey) {
                            Snapshot.withoutReadObservation {
                                if (listState.firstVisibleItemIndex == 0 && listState.firstVisibleItemScrollOffset == 0) {
                                    listState.requestScrollToItem(0)
                                }
                            }
                            app.libraryFirstKeys[tab] = firstKey
                        }
                        val seaRow = seaGeometry.row(tab)
                        // 第一行以下各行在图层阶段平移让位，不改排版高度。
                        fun belowSea(index: Int): Modifier = if (!hasSea) Modifier else Modifier.graphicsLayer {
                            if (collapse.idle && collapse.collapsed) {
                                translationY = 0f
                                return@graphicsLayer
                            }
                            val scrolled = if (listState.firstVisibleItemIndex == 0) {
                                listState.firstVisibleItemScrollOffset.toFloat()
                            } else seaRow.height
                            val order = index - 1
                            val gap = collapse.pose()[SeaCh.GAP + order.coerceIn(0, SeaCh.ROWS - 1)]
                            val dip = collapse.leg?.rowDip(order, collapse.legMs) ?: 0f
                            translationY = dip.dp.toPx() - seaRowShift(seaRow.height, gap, scrolled)
                        }
                        LazyColumn(
                            state = listState,
                            modifier = Modifier
                                .fillMaxSize()
                                .drawWithContent {
                                    drawContent()
                                    val scrolledPx = if (listState.firstVisibleItemIndex > 0) 999f
                                    else listState.firstVisibleItemScrollOffset.toFloat()
                                    val fadeAlpha = (scrolledPx / 12.dp.toPx()).coerceIn(0f, 1f)
                                    if (fadeAlpha > 0.001f) {
                                        val fadeH = 10.dp.toPx()
                                        drawRect(
                                            Brush.verticalGradient(
                                                0f to c.paper.copy(alpha = fadeAlpha),
                                                1f to c.paper.copy(alpha = 0f),
                                                startY = 0f,
                                                endY = fadeH,
                                            ),
                                            topLeft = Offset.Zero,
                                            size = Size(size.width, fadeH),
                                        )
                                    }
                                },
                            userScrollEnabled = !listening,
                            contentPadding = PaddingValues(top = 2.dp, bottom = bottomClearance + collapsedPaperTopDp),
                        ) {
                            itemsIndexed(
                                entries,
                                key = { _, entry -> entry.key },
                                contentType = { _, entry -> entry.contentType },
                            ) { index, entry ->
                                when (entry) {
                                    is LibraryEntry.Header -> {
                                        val headerMod = if (reduceMotion) Modifier
                                        else Modifier.animateItem(
                                            fadeInSpec = tween(200, easing = EaseOut),
                                            fadeOutSpec = tween(160, easing = EaseOut),
                                            placementSpec = if (seaChanging) null else tween(TideMotion.FlyRowsShiftDurationMs, easing = EaseOut),
                                        )
                                        HomeSectionHeader(
                                            entry = entry,
                                            first = index == 0 || (index == 1 && hasSea),
                                            enabled = !listening,
                                            onToggleCollapse = { doneCollapsed = !doneCollapsed },
                                            modifier = headerMod.then(belowSea(index)),
                                        )
                                    }
                                    is LibraryEntry.Item -> {
                                        val record = entry.record
                                        val row = entry.row ?: return@itemsIndexed
                                        val id = row.id
                                        val busy = id in inFlightTodos
                                        val audioId = record.str("audio_id")
                                        val playbackState = if (audioId.isNotBlank()) {
                                            player.stateFor(audioId, record.optLong("voice_duration"))
                                        } else null
                                        val showRelationBelow = (tab == LibraryTab.All || tab == LibraryTab.Article) &&
                                            homeRelation != null && homeRelation.articleId == id
                                        val showDivider = !showRelationBelow && entries.getOrNull(index + 1) is LibraryEntry.Item
                                        val isSea = entry.section == LibrarySection.SeaHeadline
                                        // 海面那条右上角接着写提醒时间，和海面上的大时间是同一个。
                                        val shortTime = remember(id, record.captureTime(), record.str("remind_at"), record.str("proposed_at"), minuteBucket, isSea) {
                                            if (isSea) homeSeaRowTime(record, zone) else homeRowShortTime(record, now, zone)
                                        }
                                        val itemMod = if (reduceMotion) Modifier else Modifier.animateItem(
                                            fadeInSpec = tween(180, easing = EaseOut),
                                            fadeOutSpec = tween(160, easing = EaseOut),
                                            placementSpec = if (seaChanging) null else tween(TideMotion.FlyRowsShiftDurationMs, easing = EaseOut),
                                        )
                                        val seaMod = if (!isSea) belowSea(index) else Modifier
                                            .onSizeChanged { seaRow.height = it.height.toFloat() }
                                            .then(seaRow.rootModifier)
                                            .graphicsLayer { alpha = collapse.rowAlpha }
                                            // 展开停稳时这一行不画、点不到、读屏也读不到。
                                            .placedWhen { collapse.rowPlaced }

                                        Column(itemMod.then(seaMod)) {
                                            HomeRecordRow(
                                                row = row,
                                                record = record,
                                                app = app,
                                                shortTime = shortTime,
                                                canComplete = row.canComplete && !busy,
                                                canReopen = row.canReopen && !busy,
                                                canConfirm = row.canConfirmTime && !busy,
                                                showDivider = showDivider,
                                                justLanded = id == landedId,
                                                playback = playbackState,
                                                onTogglePlay = if (audioId.isNotBlank()) {
                                                    {
                                                        player.toggle(audioId, record.optLong("voice_duration")) {
                                                            resolveRecordingFile(app, audioId)
                                                        }
                                                    }
                                                } else null,
                                                seaRow = if (isSea) seaRow else null,
                                                seaRowHidden = { collapse.active },
                                                onOpen = {
                                                    if (writingOpen) closeWritingPanel()
                                                    else app.go("detail:$id")
                                                },
                                                onComplete = { completeTodoFromCircle(record, entry.section) },
                                                onReopen = { reopenTodoFromCircle(record) },
                                                onConfirmTime = { confirmProposedFromRow(record, row.proposedAt, row.proposedZone) },
                                                onMore = { anchor ->
                                                    if (writingOpen) closeWritingPanel()
                                                    else app.rowMenu = RowMenuTarget(id, anchor) { completeTodoFromCircle(record, entry.section) }
                                                },
                                            )
                                            if (showRelationBelow && homeRelation != null) {
                                                HomeRelationInlineCard(
                                                    relation = homeRelation,
                                                    onClick = { relationSheet = homeRelation },
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // 飞行层：纸面之上、顶栏之下
        SeaFlightLayer(
            collapse = collapse,
            geometry = seaGeometry,
            currentTab = { LibraryTab.at(pagerState.currentPage) },
            listState = { app.libraryLists.getValue(it) },
            paperTopPx = { paperTopPx().toFloat() },
            due = seaHeadline.due,
            modifier = Modifier.zIndex(2.5f),
        )

        // Layer 3：固定顶栏（叠在海景和纸面之上）
        HomeTopBar(
            collapse = collapse,
            enabled = !listening,
            onOpenSearch = { app.go("search") },
            onOpenSettings = { app.go("settings") },
            modifier = Modifier.align(Alignment.TopCenter).zIndex(3f),
        )

        // Layer 4：展开写字面板时点空白处收起
        if (writingOpen && !listening) {
            Box(
                Modifier
                    .fillMaxSize()
                    .zIndex(4f)
                    .background(c.scrim)
                    .clickable(remember { MutableInteractionSource() }, null, onClickLabel = "收起写字面板") {
                        closeWritingPanel()
                    }
            )
        }

        // Layer 5：底部回执 + 悬浮输入条 / 写字面板
        val barAlpha by animateFloatAsState(
            targetValue = if (listening) 0f else 1f,
            animationSpec = if (reduceMotion) tween(0) else tween(TideMotion.VoiceBarFadeOutMs),
            label = "home-bar-alpha",
        )
        Column(
            Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .zIndex(5f)
                .graphicsLayer { alpha = barAlpha }
        ) {
            if (!listening && !writingOpen && !imeVisible) {
                PageToast(app, Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
            }
            key(session.generation) {
                AnimatedContent(
                    targetState = writingOpen,
                    transitionSpec = {
                        if (reduceMotion) {
                            fadeIn(tween(0)) togetherWith fadeOut(tween(0))
                        } else if (targetState) {
                            (slideInVertically(tween(240, easing = EaseOut)) { it / 3 } + fadeIn(tween(160))) togetherWith
                                fadeOut(tween(110))
                        } else {
                            fadeIn(tween(180)) togetherWith
                                (slideOutVertically(tween(200, easing = EaseIn)) { it / 3 } + fadeOut(tween(140)))
                        }
                    },
                    label = "home-composer-mode",
                ) { isWriting ->
                    if (isWriting) {
                        HomeWritingSheet(
                            app = app,
                            session = session,
                            now = now,
                            drawerOpen = drawerOpen,
                            setDrawerOpen = { drawerOpen = it },
                            onClose = ::closeWritingPanel,
                            onSaved = { result, kind, submitCenter ->
                                closeWritingPanel()
                                if (result is SunsetCaptureResult.Created) {
                                    landNewRecord(result.id, kind, launchFrom = submitCenter)
                                } else if (result is SunsetCaptureResult.Merged) buoy.saved()
                            },
                            modifier = Modifier.onSizeChanged { composerHeightPx = it.height },
                        )
                    } else {
                        HomeCollapsedInputBar(
                            app = app,
                            sun = sun,
                            blankHome = isBlankHome,
                            onOpenWriting = { openAttachments -> openWritingFor(openAttachments = openAttachments) },
                            onVoiceRecorded = { audioId, duration -> keepVoice(audioId, duration) },
                            onVoiceCancelled = { app.say("没有留下录音", act = null) },
                            onVoiceKeyCenter = { voiceButtonCenter[0] = it },
                            modifier = Modifier.onSizeChanged { composerHeightPx = it.height },
                        )
                    }
                }
            }
        }

        // Layer 6：半屏录音面板（海面上的时间仍看得见）
        val draft = app.quick.draft
        val voiceBanner = voiceCaptureBannerText(
            kind = writeKind(draft),
            cancelling = app.recorder.cancelling,
            tapped = sun.toggled,
        )
        VoicePanel(
            controller = app.recorder,
            banner = voiceBanner,
            modifier = Modifier.zIndex(6f),
            tapped = sun.toggled,
            choice = app.data.everPaired,
            kindNote = voiceKindNote(draft),
            launchFrom = { releaseSpot[0] = it },
            onFinish = { cancel ->
                app.recorder.finishOrCancel(cancel)
                sun.toggled = false
                if (cancel) app.say("没有留下录音", act = null)
            },
        )

        // Layer 7：「收下飞进第一行」44 dp fill 飞行圆（仅绘制阶段读时间值）
        if (flyingActive) {
            val fillColor = c.fill
            val onFillColor = c.onFill
            val liftPx = with(density) { 48.dp.toPx() }
            val landingKeyEnd = ":$landedId"
            val radiusPx = with(density) { 22.dp.toPx() }
            val barStrokePx = with(density) { 1.8.dp.toPx() }
            val starPainter = painterResource(R.drawable.fubiao_star)
            Canvas(Modifier.fillMaxSize().zIndex(7f)) {
                // 新行露面后改追它自己的底板。
                val own = app.libraryLists.getValue(flyTab).layoutInfo.visibleItemsInfo.firstOrNull {
                    val key = it.key as? String
                    key != null && key.startsWith("i:") && key.endsWith(landingKeyEnd)
                }
                val blend = ((flyElapsedMs.value - TideMotion.FlyRowsShiftStartMs) / 150f).coerceIn(0f, 1f)
                val target = if (own == null || blend <= 0f) flyTarget else {
                    val real = landingPoint(flyTab, own.key as String, skipSeaRow = false)
                    Offset(flyTarget.x + (real.x - flyTarget.x) * blend, flyTarget.y + (real.y - flyTarget.y) * blend)
                }
                val frame = flyDotFrameAt(flyElapsedMs.value, flyStart, target, liftPx)
                if (frame.alpha > 0.001f) {
                    val r = radiusPx * frame.scale
                    drawCircle(color = fillColor, radius = r, center = frame.center, alpha = frame.alpha)
                    if (flyThink) {
                        translate(frame.center.x - r / 2, frame.center.y - r / 2) {
                            with(starPainter) { draw(Size(r, r), alpha = frame.alpha, colorFilter = ColorFilter.tint(onFillColor)) }
                        }
                        return@Canvas
                    }
                    val span = r * 1.05f
                    val step = span / 4f
                    val heights = floatArrayOf(0.18f, 0.34f, 0.46f, 0.34f, 0.18f)
                    for (i in 0..4) {
                        val x = frame.center.x + (i - 2) * step
                        val half = r * heights[i]
                        drawLine(
                            color = onFillColor.copy(alpha = frame.alpha * 0.92f),
                            start = Offset(x, frame.center.y - half),
                            end = Offset(x, frame.center.y + half),
                            strokeWidth = barStrokePx * frame.scale,
                            cap = StrokeCap.Round,
                        )
                    }
                }
            }
        }
    }

    // 改时间浮层（第一包公共零件）
    rescheduleTarget?.let { target ->
        RescheduleSheet(app = app, record = target, close = { rescheduleTarget = null })
    }

    // 关联卡浮层
    relationSheet?.let { rel ->
        HomeRelationSheet(
            relation = rel,
            now = now,
            zone = zone,
            onDismiss = {
                dismissRelation(rel.key)
                relationSheet = null
            },
            onOpenRelated = {
                dismissRelation(rel.key)
                relationSheet = null
                app.go("detail:${rel.relatedId}")
            },
        )
    }
}

@Composable
private fun HomePagerTabSync(
    app: AppState,
    pagerState: androidx.compose.foundation.pager.PagerState,
    collapse: SeaCollapseState,
    listening: Boolean,
    writingOpen: Boolean,
    imeVisible: Boolean,
) {
    LaunchedEffect(app.libraryTab) {
        val target = LibraryTab.indexOf(app.libraryTab)
        if (pagerState.currentPage != target && !pagerState.isScrollInProgress) {
            pagerState.scrollToPage(target)
        }
    }
    LaunchedEffect(pagerState) {
        snapshotFlow { pagerState.settledPage }.collect { page ->
            val key = LibraryTab.at(page).key
            if (app.libraryTab != key) app.libraryTab = key
        }
    }
    LaunchedEffect(pagerState, listening, writingOpen, imeVisible) {
        snapshotFlow { pagerState.currentPage }.collect {
            if (collapse.rawPullDp > 0f) collapse.resetPull()
        }
    }
}

@Composable
private fun HomeTabBackHandler(
    app: AppState,
    pagerState: androidx.compose.foundation.pager.PagerState,
    enabled: Boolean,
) {
    val scope = rememberCoroutineScope()
    val notFirst by remember(pagerState) { derivedStateOf { pagerState.currentPage != 0 } }
    BackHandler(enabled && notFirst) {
        app.libraryTab = LibraryTab.All.key
        scope.launch {
            if (motionOff()) pagerState.scrollToPage(0)
            else pagerState.animateScrollToPage(0)
        }
    }
}

@Composable
private fun HomeSystemBarsSync(collapse: SeaCollapseState, nightValue: Float) {
    val c = tones
    val headerCollapsed by remember(collapse) { derivedStateOf { collapse.progress >= 0.85f } }
    val seaDarkStatus = nightValue >= 0.5f
    TideBars(darkStatus = if (headerCollapsed) c.dark else seaDarkStatus, darkNavigation = c.dark)
}

@Composable
private fun HomeSyncNotice(status: String, hasError: Boolean, onClick: () -> Unit) {
    TideNotice(
        tone = if (hasError) Tint.Error else Tint.Warn,
        icon = R.drawable.fubiao_cloud_alert,
        title = status,
        modifier = Modifier.padding(horizontal = 20.dp, vertical = 4.dp),
        action = onClick,
    )
}

@Composable
private fun HomeSectionHeader(
    entry: LibraryEntry.Header,
    first: Boolean,
    enabled: Boolean,
    onToggleCollapse: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = tones
    val topPad = if (first) 2.dp else 8.dp
    if (entry.collapsible) {
        Row(
            modifier
                .fillMaxWidth()
                .tideClick(enabled = enabled, role = Role.Button, action = onToggleCollapse)
                .padding(start = 20.dp, end = 20.dp, top = topPad, bottom = 2.dp)
                .defaultMinSize(minHeight = 48.dp)
                .semantics(mergeDescendants = true) { heading() },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Say("${entry.label} ${entry.count}", 12.5f, color = c.sub, strong = true, line = 18f / 12.5f)
            Icon(
                painterResource(R.drawable.fubiao_down),
                null,
                Modifier
                    .size(13.dp)
                    .graphicsLayer { rotationZ = if (entry.collapsed) -90f else 0f },
                tint = c.sub,
            )
        }
    } else {
        Say(
            entry.label,
            12.5f,
            modifier
                .padding(start = 20.dp, end = 20.dp, top = topPad, bottom = 2.dp)
                .semantics { heading() },
            color = c.sub,
            strong = true,
            line = 18f / 12.5f,
        )
    }
}

@Composable
private fun HomeTabEmptyState(tab: LibraryTab, bottomClearance: Dp) {
    val (icon, title, detail) = when (tab) {
        LibraryTab.All -> Triple(R.drawable.fubiao_inbox, "这里没有没归档的记录", "下拉页面可以搜到归档内容。")
        LibraryTab.Article -> Triple(R.drawable.fubiao_book, "还没有收过文章", "贴个链接，或从别的应用分享进来，都会排在这里。")
        LibraryTab.Idea -> Triple(R.drawable.fubiao_idea, "还没有记过想法", "按住底部声波键说一句，或直接写一句，先安静存着。")
        LibraryTab.Task -> Triple(R.drawable.fubiao_task, "没有待办", "说到时间或提醒的事，会归到待办里。")
        LibraryTab.Note -> Triple(R.drawable.fubiao_note, "还没有记过笔记", "随手记下的备忘和语音，都会排在这里。")
    }
    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp)
            .padding(top = 24.dp, bottom = bottomClearance),
    ) {
        TideState(icon = icon, title = title, detail = detail)
    }
}

@Composable
private fun HomePullSearchBanner(collapse: SeaCollapseState) {
    val c = tones
    val ready by remember(collapse) { derivedStateOf { collapse.pullReady } }
    val pillBg by animateColorAsState(
        if (ready) c.mint else c.field,
        tween(140),
        label = "pull-search-bg",
    )
    val accentColor = if (ready) c.teal else c.sub
    Box(
        Modifier
            .fillMaxWidth()
            .layout { measurable, constraints ->
                val targetH = (collapse.dampedPullDp * 0.72f).coerceIn(0f, 64f).dp.roundToPx()
                val placeable = measurable.measure(constraints.copy(minHeight = 0, maxHeight = targetH.coerceAtLeast(0)))
                layout(constraints.maxWidth, targetH) {
                    placeable.placeRelative(
                        (constraints.maxWidth - placeable.width) / 2,
                        (targetH - placeable.height) / 2,
                    )
                }
            }
            .graphicsLayer {
                val p = (collapse.dampedPullDp / PullToSearchTriggerDp).coerceIn(0f, 1.15f)
                alpha = ((p - 0.10f) / 0.50f).coerceIn(0f, 1f)
            },
        contentAlignment = Alignment.Center,
    ) {
        Row(
            Modifier
                .clip(CircleShape)
                .background(pillBg)
                .padding(horizontal = 14.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(Icons.Outlined.Search, null, Modifier.size(14.dp), tint = accentColor)
            Say(
                pullSearchLabel(ready),
                13f,
                color = accentColor,
                strong = ready,
                lines = 1,
                line = 18f / 13f,
            )
        }
    }
}

/**
 * 收起态悬浮输入条（docs/android-fubiao.md「输入条、写字和录音」）：
 * 高 58，左右 14，raised 底、stroke 描边、淡投影。左 +，中「记一句，或贴链接」，右 60×46 fill 声波键（空白首页加「按住说话」）。
 */
@Composable
private fun HomeCollapsedInputBar(
    app: AppState,
    sun: VoiceKeyState,
    blankHome: Boolean,
    onOpenWriting: (openAttachments: Boolean) -> Unit,
    onVoiceRecorded: suspend (audioId: String, durationMs: Long) -> Boolean,
    onVoiceCancelled: () -> Unit,
    onVoiceKeyCenter: (Offset) -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = tones
    val draft = app.quick.draft
    val hasDraft = draft.text.isNotBlank() || draft.attachments.isNotEmpty()
    val (draftText, _) = remember(draft) { homeSlipDisplay(draft) }
    val displayText = if (hasDraft) draftText else "记一句，或贴链接"
    val voiceAvailable = remember(app.context) {
        app.context.packageManager.hasSystemFeature(PackageManager.FEATURE_MICROPHONE)
    }

    val requestMicPermission = rememberMicrophonePermission(
        recorder = app.recorder,
        onTyping = { onOpenWriting(false) },
        onGranted = { sun.wake = true },
    )

    Box(
        modifier
            .fillMaxWidth()
            .background(
                Brush.verticalGradient(
                    0.0f to c.paper.copy(alpha = 0f),
                    0.32f to c.paper.copy(alpha = 0.88f),
                    0.65f to c.paper,
                    1.0f to c.paper,
                )
            )
            .navigationBarsPadding()
            .padding(start = 14.dp, end = 14.dp, top = 6.dp, bottom = 6.dp)
    ) {
        ComposerCard(open = false) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(start = 5.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .tideClick(action = { onOpenWriting(true) })
                        .semantics { contentDescription = "添加照片、拍照或文件" },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.Outlined.Add, null, Modifier.size(22.dp), tint = c.teal)
                }

                val hasMicPermission = app.recorder.hasPermission()
                val inputGestureMod = if (voiceAvailable && !app.quick.busy) {
                    if (hasMicPermission) {
                        Modifier.holdToRecord(
                            enabled = true,
                            controller = app.recorder,
                            holdDelayMs = INPUT_HOLD_DELAY_MS,
                            choice = app.data.everPaired,
                            onShortTap = { onOpenWriting(false) },
                            onBeforeStart = {},
                            onRecorded = { audioId, duration ->
                                app.scope.launch { onVoiceRecorded(audioId, duration) }
                            },
                        )
                    } else {
                        Modifier.explainMicrophoneOnHold(
                            enabled = true,
                            onTap = { onOpenWriting(false) },
                            onHold = requestMicPermission,
                        )
                    }
                } else {
                    Modifier.tideClick(action = { onOpenWriting(false) })
                }

                Box(
                    Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .then(inputGestureMod)
                        .semantics {
                            contentDescription = if (hasDraft) "没写完：$draftText。点一下接着写" else "记一句，或贴链接。点一下开始写，按住说话"
                            if (voiceAvailable) {
                                customActions = listOf(
                                    CustomAccessibilityAction("开始语音录音") {
                                        if (!app.recorder.hasPermission()) requestMicPermission()
                                        else sun.wake = true
                                        true
                                    }
                                )
                            }
                        }
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    Say(
                        text = displayText,
                        size = 15.5f,
                        color = if (hasDraft) c.ink else c.hint,
                        lines = if (hasDraft) 1 else 2,
                        line = 22f / 15.5f,
                    )
                }

                if (voiceAvailable) {
                    if (blankHome) {
                        Box(
                            Modifier
                                .onGloballyPositioned { coords -> onVoiceKeyCenter(coords.boundsInRoot().center) },
                            contentAlignment = Alignment.Center,
                        ) {
                            VoiceKey(
                                role = VoiceRole.Speak("按住说话") { audioId, duration ->
                                    onVoiceRecorded(audioId, duration)
                                },
                                state = sun,
                                recorder = app.recorder,
                                recordingScope = app.scope,
                                width = 114.dp,
                                height = 46.dp,
                                onTyping = { onOpenWriting(false) },
                                onCancelled = onVoiceCancelled,
                                choice = app.data.everPaired,
                            )
                            if (!app.recorder.recording) {
                                Row(
                                    Modifier
                                        .width(114.dp)
                                        .height(46.dp)
                                        .clip(CircleShape)
                                        .background(c.fill)
                                        .padding(horizontal = 12.dp)
                                        .clearAndSetSemantics {},
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                                ) {
                                    VoiceBars(c.onFill, Modifier.size(20.dp))
                                    Say("按住说话", 13.5f, color = c.onFill, strong = true, lines = 1, line = 18f / 13.5f)
                                }
                            }
                        }
                    } else {
                        VoiceKey(
                            role = VoiceRole.Speak("按住说话") { audioId, duration ->
                                onVoiceRecorded(audioId, duration)
                            },
                            state = sun,
                            recorder = app.recorder,
                            recordingScope = app.scope,
                            modifier = Modifier.onGloballyPositioned { coords ->
                                onVoiceKeyCenter(coords.boundsInRoot().center)
                            },
                            width = 60.dp,
                            height = 46.dp,
                            onTyping = { onOpenWriting(false) },
                            onCancelled = onVoiceCancelled,
                            choice = app.data.everPaired,
                        )
                    }
                }
            }
        }
    }
}

/**
 * 展开态写字面板（贴着键盘，上圆角 26 dp，最高不超过剩余屏高 85%）：
 * 复用第一包 ComposerCard / ComposerPanel / ComposerText / ComposerAttachmentStrip /
 * ComposerAttachmentActions / rememberDraftCamera / ThinkChip / ComposerSendButton。
 */
@Composable
private fun HomeWritingSheet(
    app: AppState,
    session: WriteSession,
    now: Instant,
    drawerOpen: Boolean,
    setDrawerOpen: (Boolean) -> Unit,
    onClose: () -> Unit,
    onSaved: (SunsetCaptureResult, Kind, Offset) -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = tones
    val quick = app.quick
    val draft = quick.draft
    val field = session.field
    val zone = ZoneId.systemDefault()
    val focusRequester = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val scope = rememberCoroutineScope()

    var saving by remember { mutableStateOf(false) }
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    var submitCenter by remember { mutableStateOf(Offset.Zero) }

    val busy = saving || session.importing || quick.busy
    val kind = writeKind(draft)
    val offerThink = app.data.everPaired
    val think = !draft.thinkOff
    val at = writeTime(draft, now)
    val suggested = if (kind == Kind.task && at == null && !draft.remindOff) draft.reminderCandidate() else null
    val hasLink = remember(draft.text) { Capture.link(draft.text).isNotEmpty() }

    val pickAttachment = rememberDraftAttachments(app, session)
    val launchCamera = rememberDraftCamera(app, session)

    LaunchedEffect(draft.text) {
        if (draft.text != session.field.text) session.field = TextFieldValue(draft.text, TextRange(draft.text.length))
    }
    LaunchedEffect(drawerOpen) {
        if (!drawerOpen) {
            withFrameNanos {}
            focusRequester.requestFocus()
            keyboard?.show()
        } else {
            focusManager.clearFocus()
            keyboard?.hide()
        }
    }

    fun write(next: TextFieldValue) {
        if (!busy && session.edit(quick) { it.copy(text = next.text) }) {
            if (next.text != field.text) session.message = ""
            session.field = next
        }
    }

    fun submitCard() {
        if (busy || !draft.canSubmit) return
        val submitKind = writeKind(app.quick.draft.copy(text = session.field.text))
        saving = true
        scope.launch {
            try {
                when (val result = session.submit(app, writeTime(app.quick.draft, now))) {
                    null -> Unit
                    is SunsetCaptureResult.Failed -> Unit
                    else -> {
                        val actualKind = if (result is SunsetCaptureResult.Created) {
                            app.store.record(result.id)?.str("type")?.let(Kind::from) ?: submitKind
                        } else submitKind
                        onSaved(result, actualKind, submitCenter)
                    }
                }
            } finally {
                saving = false
            }
        }
    }

    val errorMsg = if (session.importing) "正在复制附件" else quick.error.ifBlank { session.message }
    val imeVisible = rememberImeVisible()
    val navBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()

    Box(
        modifier
            .fillMaxWidth()
            .imePadding()
            .clickable(remember { MutableInteractionSource() }, null) {},
    ) {
        ComposerCard(open = true, error = errorMsg.isNotBlank() && !session.importing) {
            ComposerPanel(
                modifier = Modifier.padding(bottom = if (imeVisible) 0.dp else navBottom),
                open = true,
                kindRow = {
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Box(
                            Modifier
                                .align(Alignment.CenterHorizontally)
                                .padding(top = 2.dp, bottom = 2.dp)
                                .size(40.dp, 4.dp)
                                .clip(CircleShape)
                                .background(c.grab)
                        )
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .padding(start = 10.dp, end = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            TideChips(
                                options = ComposerOrderedKinds,
                                selected = kind,
                                label = { it.label },
                                modifier = Modifier.weight(1f),
                                enabled = !busy,
                            ) { chosen ->
                                if (chosen != kind) session.edit(quick) {
                                    if (chosen == Kind.task) it.copy(chosen = chosen)
                                    else it.copy(chosen = chosen, remindAt = "", remindOff = false)
                                }
                            }
                            Box(
                                Modifier
                                    .size(48.dp)
                                    .clip(CircleShape)
                                    .tideClick(action = onClose)
                                    .semantics { contentDescription = "收起写字面板" },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(painterResource(R.drawable.fubiao_down), null, Modifier.size(18.dp), tint = c.sub)
                            }
                        }
                    }
                },
                field = {
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        ComposerText(
                            value = field,
                            onValueChange = ::write,
                            hint = composerHint(voiceAvailable = false, writing = true, chosen = draft.chosen),
                            open = true,
                            maxLines = 6,
                            readOnly = busy,
                            focus = focusRequester,
                            start = 14.dp,
                            end = 14.dp,
                            onLayout = { layout = it },
                            modifier = Modifier
                                .heightIn(min = 60.dp)
                                .onFocusChanged { if (it.isFocused) setDrawerOpen(false) }
                                .semantics { contentDescription = "记下一件事" }
                                .onPreviewKeyEvent { event ->
                                    if ((event.key == Key.Enter || event.key == Key.NumPadEnter) && event.isCtrlPressed) {
                                        if (event.type == KeyEventType.KeyDown && event.nativeKeyEvent.repeatCount == 0) submitCard()
                                        true
                                    } else false
                                },
                        )

                        if (hasLink && kind == Kind.article) {
                            Row(
                                Modifier.padding(horizontal = 16.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Icon(painterResource(R.drawable.fubiao_link), null, Modifier.size(14.dp), tint = c.teal)
                                Say("已识别为阅读", 12.5f, color = c.teal, strong = true, line = 18f / 12.5f)
                            }
                        }

                        AnimatedVisibility(
                            visible = kind == Kind.task,
                            enter = expandVertically(tween(180, easing = EaseOut)) + fadeIn(tween(140)),
                            exit = shrinkVertically(tween(140, easing = EaseOut)) + fadeOut(tween(100)),
                        ) {
                            val activeTime = at ?: suggested
                            Row(
                                Modifier.fillMaxWidth().padding(horizontal = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Row(
                                    Modifier
                                        .weight(1f, fill = false)
                                        .clip(RoundedCornerShape(14.dp))
                                        .tideClick(enabled = !busy) {
                                            focusManager.clearFocus()
                                            keyboard?.hide()
                                            setDrawerOpen(false)
                                            session.choosingTime = true
                                        }
                                        .heightIn(min = 48.dp)
                                        .padding(horizontal = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(7.dp),
                                ) {
                                    Icon(painterResource(R.drawable.fubiao_bell), null, Modifier.size(16.dp), tint = if (at != null) c.rust else c.teal)
                                    Say(
                                        when {
                                            at != null -> "${TodoTime.headline(at, now, zone)} 提醒"
                                            suggested != null -> "${TodoTime.headline(suggested, now, zone)} 提醒？"
                                            draft.remindOff -> "不提醒"
                                            else -> "定个提醒时间"
                                        },
                                        13.5f,
                                        color = if (at != null) c.rust else c.sub,
                                        strong = at != null,
                                        lines = 2,
                                        line = 19f / 13.5f,
                                    )
                                }
                                if (activeTime != null) {
                                    TideLink("不用提醒", color = c.sub, enabled = !busy) {
                                        session.edit(quick) { it.copy(remindOff = true, remindAt = "", chosen = Kind.task) }
                                    }
                                }
                            }
                        }
                    }
                },
                attachments = {
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        ComposerAttachmentStrip(app, draft.attachments, enabled = !busy) { file ->
                            session.edit(quick) { it.copy(attachments = it.attachments.filterNot { item -> item.id == file.id }) }
                        }

                        AnimatedVisibility(
                            visible = drawerOpen,
                            enter = expandVertically(tween(200, easing = EaseOut)) + fadeIn(tween(150)),
                            exit = shrinkVertically(tween(160, easing = EaseOut)) + fadeOut(tween(100)),
                        ) {
                            ComposerAttachmentActions(
                                photos = {
                                    setDrawerOpen(false)
                                    pickAttachment(true)
                                },
                                files = {
                                    setDrawerOpen(false)
                                    pickAttachment(false)
                                },
                                camera = {
                                    setDrawerOpen(false)
                                    launchCamera()
                                },
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 2.dp),
                                enabled = !busy,
                            )
                        }

                        if (errorMsg.isNotBlank()) {
                            Row(
                                Modifier.fillMaxWidth().padding(horizontal = 14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Say(
                                    errorMsg,
                                    13f,
                                    Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                                    color = if (session.importing) c.sub else c.rust,
                                    strong = !session.importing,
                                )
                                if (!session.importing && draft.canSubmit && !saving && !quick.busy) {
                                    TideLink("重试", color = c.rust) { submitCard() }
                                }
                            }
                        }
                    }
                },
                tools = {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(start = 2.dp, end = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        val turn by animateFloatAsState(if (drawerOpen) 45f else 0f, tween(180, easing = EaseOut), label = "plus-turn")
                        Box(
                            Modifier
                                .size(48.dp)
                                .clip(CircleShape)
                                .tideClick(enabled = !busy) { setDrawerOpen(!drawerOpen) }
                                .semantics { contentDescription = if (drawerOpen) "收起附件选项" else "添加照片、拍照或文件" },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(Icons.Outlined.Add, null, Modifier.size(22.dp).graphicsLayer { rotationZ = turn }, tint = c.teal)
                        }

                        if (offerThink) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(2.dp),
                            ) {
                                Icon(
                                    painterResource(R.drawable.fubiao_sparkle),
                                    null,
                                    Modifier.size(16.dp),
                                    tint = if (think) c.teal else c.sub,
                                )
                                ThinkChip(
                                    on = think,
                                    enabled = !busy,
                                    change = { on -> session.edit(quick) { it.copy(thinkOff = !on) } },
                                )
                            }
                        }

                        Spacer(Modifier.weight(1f))

                        Box(Modifier.onGloballyPositioned { coords -> submitCenter = coords.boundsInRoot().center }) {
                            ComposerSendButton(
                                enabled = draft.canSubmit && !busy,
                                busy = saving,
                                label = "收下",
                                onClick = ::submitCard,
                            )
                        }
                    }
                },
            )
        }
    }

    if (session.choosingTime) {
        TimeDialog(
            app,
            draft.text.ifBlank { "这件事" },
            zone,
            (at ?: suggested)?.toString().orEmpty(),
            close = { session.choosingTime = false },
        ) { value ->
            session.choosingTime = false
            session.message = ""
            session.edit(quick) { it.copy(chosen = Kind.task, remindAt = value, remindOff = false) }
        }
    }
}

private fun QuickDraft.reminderCandidate(): Instant? =
    copy(chosen = Kind.task).reminder(ZonedDateTime.now())

private fun readSeenRelations(store: Store): Set<String> {
    val raw = store.get(SeenRelationsKey)
    if (raw.isBlank()) return emptySet()
    val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return emptySet()
    return buildSet {
        for (i in 0 until arr.length()) {
            val s = arr.optString(i)
            if (s.isNotBlank()) add(s)
        }
    }
}

private fun writeSeenRelations(store: Store, keys: Set<String>) {
    val arr = JSONArray()
    keys.sorted().forEach { arr.put(it) }
    store.set(SeenRelationsKey, arr.toString())
}

/** 顶上的一句同步状态。一切正常时不出现。 */
internal fun syncLine(app: AppState): String? {
    val data = app.data
    val waiting = data.queue.map { it.target }.distinct().size
    return when {
        data.conflicts.isNotEmpty() -> conflictLine(data.conflicts.size, data.gone.size)
        data.queue.any { it.error.isNotBlank() } -> "有内容没传上去"
        !data.everPaired -> null
        !data.paired -> "要重新连接服务器"
        !app.online && waiting > 0 -> "离线，$waiting 页在等网络"
        !app.online -> "离线"
        data.syncFailed && waiting > 0 -> "连不上服务器，$waiting 页在等"
        else -> null
    }
}
