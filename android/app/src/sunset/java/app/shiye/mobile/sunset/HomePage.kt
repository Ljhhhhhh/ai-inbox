package app.shiye.mobile.sunset

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.Crossfade
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.ui.layout.layout
import android.Manifest
import android.content.pm.PackageManager
import android.view.HapticFeedbackConstants
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.PagerState
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp as lerpColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import app.shiye.mobile.*
import app.shiye.mobile.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime

private val ComposerOrderedKinds = listOf(Kind.idea, Kind.article, Kind.task, Kind.note)

/**
 * 首屏即列表（画板 50—52）：
 * - 顶部固定五类标签 + 设置；任意标签页列表顶部下拉直接进入搜索与索问页。
 * - 列表采用素墨降噪骨架（方案二六维微尺 + 摘要，待办/想法/笔记各归其位）。
 * - 底部收敛为单层 24 dp 悬浮输入条：收起一行，展开后文字独占整行，类型、主动思考和发送在它下面一行。
 */
@Composable
internal fun HomePage(app: AppState, sun: SunState) {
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

    var composerFocused by remember { mutableStateOf(false) }
    var pickingKind by rememberSaveable { mutableStateOf(false) }
    var drawerOpen by rememberSaveable { mutableStateOf(false) }
    var composerHeightPx by remember { mutableIntStateOf(0) }

    // 正在提交的待办完成/重新打开/确认提醒 ID，防止连点或动画中重复提交。
    var inFlightTodos by remember { mutableStateOf(emptySet<String>()) }
    // 「待办」标签页中「做完的」分组是否折叠。
    var doneCollapsed by rememberSaveable { mutableStateOf(false) }
    // 刚在「今天要做」里完成、正在播圆圈填实+划掉动效的待办原快照。
    var pinnedToday by remember { mutableStateOf<Map<String, JSONObject>>(emptyMap()) }
    // 已本机保存成功、视觉上应展示填实圆圈与删除线的待办 ID。
    var visualDoneIds by remember { mutableStateOf(emptySet<String>()) }
    // 刚在应用内收下的记录 ID，切到目标分类后再放行入场，让下方行让位并原位淡入。
    var deferredLandId by remember { mutableStateOf("") }
    var landedId by remember { mutableStateOf("") }
    val tabCrossFade = remember { Animatable(1f) }
    var reduceMotion by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { reduceMotion = motionOff() }

    val messagesByItem by produceState(emptyMap(), data.revision) {
        value = withContext(Dispatchers.IO) { loadMessagesByItem(app.store, data.queue) }
    }
    val pendingByItem = remember(data.revision) { data.queue.groupBy { it.target } }
    val minuteBucket = now.epochSecond / 60L

    val pagerState = rememberPagerState(
        initialPage = LibraryTab.indexOf(app.libraryTab),
        pageCount = { LibraryTab.entries.size },
    )
    var preloadNeighbours by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        withFrameNanos {}
        withFrameNanos {}
        preloadNeighbours = true
    }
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

    val currentTab = LibraryTab.at(pagerState.settledPage)
    var precomputed by remember { mutableStateOf<Map<LibraryTab, List<LibraryEntry>>>(emptyMap()) }
    var precomputedKey by remember { mutableStateOf<List<Any?>>(emptyList()) }
    val computeKey = listOf(data.revision, minuteBucket, data.paired, messagesByItem, pinnedToday, visualDoneIds, deferredLandId, doneCollapsed)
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
                )
            }
        }
        precomputed = computed
        precomputedKey = computeKey
    }
    val initialCurrentEntries = remember(data.revision, minuteBucket, currentTab, pinnedToday, visualDoneIds, deferredLandId, doneCollapsed) {
        if (precomputedKey == computeKey) precomputed[currentTab].orEmpty()
        else buildPrecomputedEntries(
            records = data.records,
            tab = currentTab,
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
        )
    }
    fun entriesFor(tab: LibraryTab): List<LibraryEntry> =
        if (precomputedKey == computeKey) precomputed[tab].orEmpty()
        else if (tab == currentTab) initialCurrentEntries
        else precomputed[tab] ?: emptyList()

    // 第 52 页：列表顶部下拉进入搜索页（0..PullToSearchMaxDp 阻尼跟随，过 68 dp 轻震，松手进搜索）。
    val rawPullDp = remember { Animatable(0f) }
    var pullReadyHapticSent by remember { mutableStateOf(false) }
    val dampedPullDp by remember { derivedStateOf { pullSearchDampedDp(rawPullDp.value) } }
    val pullReady by remember { derivedStateOf { pullSearchReady(dampedPullDp) } }

    LaunchedEffect(pagerState.currentPage, listening, drawerOpen, pickingKind, imeVisible) {
        if (rawPullDp.value > 0f) {
            rawPullDp.snapTo(0f)
            pullReadyHapticSent = false
        }
    }

    val pullToSearchConnection = remember(app, pagerState, density) {
        object : NestedScrollConnection {
            private fun canPullNow(): Boolean {
                if (listening || drawerOpen || pickingKind || imeVisible || pagerState.isScrollInProgress) return false
                val tab = LibraryTab.at(pagerState.currentPage)
                val listState = app.libraryLists.getValue(tab)
                return listState.firstVisibleItemIndex == 0 && listState.firstVisibleItemScrollOffset == 0
            }

            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source != NestedScrollSource.UserInput || rawPullDp.value <= 0f || available.y >= 0f) {
                    return Offset.Zero
                }
                val deltaDp = available.y / density.density
                val next = (rawPullDp.value + deltaDp).coerceAtLeast(0f)
                val consumedDp = next - rawPullDp.value
                scope.launch { rawPullDp.snapTo(next) }
                if (!pullSearchReady(pullSearchDampedDp(next))) pullReadyHapticSent = false
                return Offset(0f, consumedDp * density.density)
            }

            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                if (source != NestedScrollSource.UserInput || available.y <= 0f || !canPullNow()) {
                    return Offset.Zero
                }
                val deltaDp = available.y / density.density
                val next = (rawPullDp.value + deltaDp).coerceAtMost(320f)
                val nextDamped = pullSearchDampedDp(next)
                val nowReady = pullSearchReady(nextDamped)
                if (nowReady && !pullReadyHapticSent) {
                    pullReadyHapticSent = true
                    view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                }
                scope.launch { rawPullDp.snapTo(next) }
                return Offset(0f, available.y)
            }

            override suspend fun onPreFling(available: Velocity): Velocity {
                if (rawPullDp.value <= 0f) return Velocity.Zero
                val triggered = pullSearchReady(pullSearchDampedDp(rawPullDp.value))
                pullReadyHapticSent = false
                if (triggered) {
                    rawPullDp.snapTo(0f)
                    view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
                    app.go("search")
                } else if (motionOff()) {
                    rawPullDp.snapTo(0f)
                } else {
                    rawPullDp.animateTo(0f, tween(200, easing = EaseOut))
                }
                return available
            }
        }
    }

    fun collapseComposerOverlays() {
        pickingKind = false
        drawerOpen = false
        focusManager.clearFocus()
        keyboard?.hide()
    }

    // 返回键优先级：先收附件抽屉或类型选择 → 其他标签页先回「全部」 → 再退出应用。
    BackHandler(drawerOpen) { drawerOpen = false }
    BackHandler(!drawerOpen && pickingKind) { pickingKind = false }
    BackHandler(!drawerOpen && !pickingKind && !listening && pagerState.currentPage != 0) {
        app.libraryTab = LibraryTab.All.key
        scope.launch {
            if (motionOff()) pagerState.scrollToPage(0)
            else pagerState.animateScrollToPage(0)
        }
    }

    fun undoTaskWithGuard(id: String, token: TaskUndo) {
        app.scope.launch {
            app.undoTask(id, token)
                .onSuccess {
                    pinnedToday = pinnedToday - id
                    visualDoneIds = visualDoneIds - id
                    app.say("已撤销", act = null)
                }
                .onFailure { err ->
                    app.warn(err.message.orEmpty().ifBlank { "没能撤销。" })
                }
        }
    }

    fun completeTodoFromCircle(record: JSONObject, section: LibrarySection) {
        val id = record.str("id")
        if (id in inFlightTodos || id in visualDoneIds || !record.openTask()) return
        inFlightTodos = inFlightTodos + id
        val holdInToday = section == LibrarySection.TodayTodo
        if (holdInToday) pinnedToday = pinnedToday + (id to record)
        app.scope.launch {
            val result = app.changeTask(id, TaskChange.Complete)
            result.onSuccess { token ->
                view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
                visualDoneIds = visualDoneIds + id
                app.say("做完了") { undoTaskWithGuard(id, token) }
                if (holdInToday) {
                    if (!motionOff()) delay(520)
                    pinnedToday = pinnedToday - id
                }
                visualDoneIds = visualDoneIds - id
                inFlightTodos = inFlightTodos - id
            }.onFailure { err ->
                pinnedToday = pinnedToday - id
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
                app.say("重新打开了") { undoTaskWithGuard(id, token) }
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

    fun landNewRecord(newId: String, kind: Kind) {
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
                    tabCrossFade.animateTo(0f, tween(110, easing = EaseOut))
                    pagerState.scrollToPage(targetIdx)
                    if (listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 0) {
                        listState.scrollToItem(0)
                    }
                    tabCrossFade.animateTo(1f, tween(150, easing = EaseOut))
                }
            } else if (listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 0) {
                if (motionOff()) {
                    listState.scrollToItem(0)
                } else {
                    if (listState.firstVisibleItemIndex > 20) listState.scrollToItem(15)
                    listState.animateScrollToItem(0)
                }
            }
            if (!motionOff()) delay(120)
            deferredLandId = ""
            delay(1200)
            if (landedId == newId) landedId = ""
        }
    }

    suspend fun keepVoice(audioId: String, duration: Long): Boolean {
        val saved = pending.keep(audioId, duration)
        if (saved) {
            val createdKind = Kind.from(app.store.record(audioId)?.str("type").orEmpty().ifBlank { Kind.idea.name })
            landNewRecord(audioId, createdKind)
        }
        return saved
    }

    val navBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val measuredComposerDp = with(density) { composerHeightPx.toDp() }
    val bottomClearance = maxOf(measuredComposerDp + 16.dp, 96.dp + navBottom)
    val tabsScroll = rememberScrollState()
    val composerExpanded = composerFocused || imeVisible || drawerOpen || pickingKind

    Box(Modifier.fillMaxSize().background(c.skyTop)) {
        // Layer 0：顶栏 + 下拉进搜索提示 + 状态行 + 列表主体。
        Column(Modifier.fillMaxSize().zIndex(0f)) {
            TopTabRow(
                pagerState = pagerState,
                tabsScroll = tabsScroll,
                enabled = !listening,
                onOpenSearch = { app.go("search") },
                onOpenSettings = { app.go("settings") },
            )

            Box(
                Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .nestedScroll(pullToSearchConnection)
            ) {
                // 下拉进搜索指示条：位于列表上方，随下拉距离自然淡入并在过阈值时切换「松手进入搜索」。
                if (dampedPullDp > 1f) {
                    PullToSearchHeader(
                        progress = (dampedPullDp / PullToSearchTriggerDp).coerceIn(0f, 1.15f),
                        ready = pullReady,
                        heightDp = dampedPullDp.dp,
                        modifier = Modifier.align(Alignment.TopCenter),
                    )
                }

                Column(
                    Modifier
                        .fillMaxSize()
                        .graphicsLayer {
                            translationY = dampedPullDp.dp.toPx()
                            alpha = if (listening) 0.18f else 1f
                        }
                ) {
                    val status = syncLine(app)
                    if (status != null) {
                        StatusLineBar(status = status, enabled = !listening) { app.go("pending") }
                    }
                    if (pending.items.isNotEmpty()) {
                        PendingVoiceRows(app, pending, retry = ::keepVoice)
                    }
                    HorizontalPager(
                        state = pagerState,
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .graphicsLayer { alpha = tabCrossFade.value },
                        beyondViewportPageCount = if (preloadNeighbours) 1 else 0,
                        userScrollEnabled = !listening,
                        key = { LibraryTab.at(it).key },
                    ) { page ->
                        val tab = LibraryTab.at(page)
                        val entries = entriesFor(tab)
                        val listState = app.libraryLists.getValue(tab)
                        if (entries.isEmpty()) {
                            FirstScreenEmpty(
                                hasAnyRecord = data.alive.isNotEmpty(),
                                tab = tab,
                                bottomClearance = bottomClearance,
                            )
                        } else {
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
                                                    0f to c.skyTop.copy(alpha = fadeAlpha),
                                                    1f to c.skyTop.copy(alpha = 0f),
                                                    startY = 0f,
                                                    endY = fadeH,
                                                ),
                                                topLeft = Offset.Zero,
                                                size = Size(size.width, fadeH),
                                            )
                                        }
                                    },
                                userScrollEnabled = !listening,
                                contentPadding = PaddingValues(top = 6.dp, bottom = bottomClearance),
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
                                                placementSpec = tween(260, delayMillis = 60, easing = EaseOut),
                                            )
                                            if (entry.collapsible) {
                                                Row(
                                                    headerMod
                                                        .fillMaxWidth()
                                                        .clickable(
                                                            enabled = !listening,
                                                            role = Role.Button,
                                                            onClickLabel = if (entry.collapsed) "展开已完成待办" else "收起已完成待办",
                                                        ) { doneCollapsed = !doneCollapsed }
                                                        .padding(
                                                            start = 22.dp,
                                                            end = Margin,
                                                            top = if (index > 0) 14.dp else 6.dp,
                                                            bottom = 4.dp,
                                                        )
                                                        .defaultMinSize(minHeight = 36.dp)
                                                        .semantics(mergeDescendants = true) { heading() },
                                                    verticalAlignment = Alignment.CenterVertically,
                                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                                ) {
                                                    Say(
                                                        "${entry.label} · ${entry.count}",
                                                        12.5f,
                                                        color = c.quiet,
                                                        strong = true,
                                                        line = 18f / 12.5f,
                                                    )
                                                    Icon(
                                                        painterResource(R.drawable.shiye_down),
                                                        null,
                                                        Modifier
                                                            .size(13.dp)
                                                            .graphicsLayer { rotationZ = if (entry.collapsed) -90f else 0f },
                                                        tint = c.quiet,
                                                    )
                                                }
                                            } else {
                                                Say(
                                                    entry.label,
                                                    12.5f,
                                                    headerMod
                                                        .padding(
                                                            start = 22.dp,
                                                            end = Margin,
                                                            top = if (index > 0) 14.dp else 6.dp,
                                                            bottom = 4.dp,
                                                        )
                                                        .semantics { heading() },
                                                    color = c.quiet,
                                                    strong = true,
                                                    line = 18f / 12.5f,
                                                )
                                            }
                                        }
                                        is LibraryEntry.Item -> {
                                            val record = entry.record
                                            val row = entry.row ?: return@itemsIndexed
                                            val id = row.id
                                            val busy = id in inFlightTodos
                                            val showDivider = entries.getOrNull(index + 1) is LibraryEntry.Item
                                            ListRecordRow(
                                                row = row,
                                                app = app,
                                                canComplete = row.canComplete && !busy,
                                                canReopen = row.canReopen && !busy,
                                                canConfirm = row.canConfirmTime && !busy,
                                                showDivider = showDivider,
                                                justLanded = id == landedId,
                                                modifier = if (reduceMotion) Modifier else Modifier.animateItem(
                                                    fadeInSpec = tween(220, delayMillis = 120, easing = EaseOut),
                                                    fadeOutSpec = tween(180, easing = EaseOut),
                                                    placementSpec = tween(260, delayMillis = 60, easing = EaseOut),
                                                ),
                                                onOpen = {
                                                    if (composerExpanded) collapseComposerOverlays()
                                                    else app.go("detail:$id")
                                                },
                                                onComplete = { completeTodoFromCircle(record, entry.section) },
                                                onReopen = { reopenTodoFromCircle(record) },
                                                onConfirmTime = { confirmProposedFromRow(record, row.proposedAt, row.proposedZone) },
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

        // Layer 1：展开类型行或附件抽屉时，轻点列表区即收起（不挡住滚动查看）。
        if ((pickingKind || drawerOpen) && !listening) {
            Box(
                Modifier
                    .fillMaxSize()
                    .zIndex(1f)
                    .clickable(remember { MutableInteractionSource() }, null, onClickLabel = "收起输入面板") {
                        collapseComposerOverlays()
                    }
            )
        }

        // Layer 2：底部浮层（回执条 + 单层悬浮输入条，贴着键盘或导航栏，无独立搜索钮与录音钮）。
        Column(
            Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .zIndex(2f)
                .graphicsLayer {
                    // 下拉进搜索时底栏柔和退淡，视觉聚焦到顶部搜索提示。
                    val pullFade = (1f - (dampedPullDp / PullToSearchTriggerDp) * 0.55f).coerceIn(0.38f, 1f)
                    alpha = if (listening) 0f else pullFade
                }
        ) {
            FloatingReceipt(
                app = app,
                hidden = listening || imeVisible || drawerOpen,
                modifier = Modifier.padding(bottom = 2.dp),
            )
            key(session.generation) {
                HomeUnifiedComposer(
                    app = app,
                    session = session,
                    now = now,
                    imeVisible = imeVisible,
                    picking = pickingKind,
                    setPicking = { pickingKind = it },
                    drawerOpen = drawerOpen,
                    setDrawerOpen = { drawerOpen = it },
                    onFocusChanged = { composerFocused = it },
                    onSaved = { result, kind ->
                        pickingKind = false
                        drawerOpen = false
                        focusManager.clearFocus()
                        keyboard?.hide()
                        if (result is SunsetCaptureResult.Created) {
                            landNewRecord(result.id, kind)
                        }
                    },
                    onVoiceRecorded = { audioId, duration ->
                        app.scope.launch { keepVoice(audioId, duration) }
                    },
                    modifier = Modifier.onSizeChanged { composerHeightPx = it.height },
                )
            }
        }

        // Layer 3：长按输入框录音全屏覆盖层（画板 52D）。
        val draft = app.quick.draft
        val voiceKind = writeKind(draft)
        val voiceThink = !draft.thinkOff && app.data.everPaired
        SunsetVoiceOverlay(
            controller = app.recorder,
            banner = voiceCaptureBannerText(voiceKind, voiceThink, app.recorder.cancelling),
            modifier = Modifier.zIndex(3f),
        )
    }
}

/** 第 52B/52G 页：下拉进入搜索提示头。 */
@Composable
private fun PullToSearchHeader(
    progress: Float,
    ready: Boolean,
    heightDp: Dp,
    modifier: Modifier = Modifier,
) {
    val c = tones
    val pillBg by animateColorAsState(
        if (ready) c.soft else c.chipBg,
        tween(140),
        label = "pull-search-bg",
    )
    val accentColor = if (ready) c.act else c.quiet
    val alpha = ((progress - 0.12f) / 0.55f).coerceIn(0f, 1f)
    Column(
        modifier
            .fillMaxWidth()
            .height(heightDp)
            .graphicsLayer { this.alpha = alpha },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
    ) {
        Row(
            Modifier
                .clip(RoundedCornerShape(18.dp))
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
        if (ready) {
            Say("找一页，或问一句", 11.5f, color = c.quiet, lines = 1, line = 16f / 11.5f)
        }
    }
}

/** 顶部固定一行：五类标签（大字横向滚动）+ 右端固定设置图标；无障碍提供直达搜索动作。 */
@Composable
private fun TopTabRow(
    pagerState: PagerState,
    tabsScroll: ScrollState,
    enabled: Boolean,
    onOpenSearch: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    val c = tones
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val tabs = LibraryTab.entries
    val tabColors = remember(c) { tabs.map { c.tabColor(it) } }
    val step = maxOf(54f, 32f * density.fontScale + 22f).dp
    val stepPx = with(density) { step.roundToPx() }

    LaunchedEffect(pagerState.settledPage) {
        val shown = snapshotFlow { tabsScroll.viewportSize }.first { it > 0 }
        val from = stepPx * pagerState.settledPage
        if (from < tabsScroll.value) tabsScroll.animateScrollTo(from)
        else if (from + stepPx > tabsScroll.value + shown) tabsScroll.animateScrollTo(from + stepPx - shown)
    }

    val topSafe = WindowInsets.statusBars.union(WindowInsets.displayCutout)
        .only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)

    Row(
        Modifier
            .fillMaxWidth()
            .windowInsetsPadding(topSafe)
            .padding(top = 2.dp, start = 12.dp, end = 6.dp)
            .heightIn(min = 48.dp)
            .semantics {
                customActions = listOf(CustomAccessibilityAction("找一页，或问一句") { onOpenSearch(); true })
            },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier
                .weight(1f)
                .drawWithContent {
                    drawContent()
                    if (tabsScroll.canScrollForward) {
                        val fadeW = 18.dp.toPx()
                        drawRect(
                            Brush.horizontalGradient(
                                0f to c.skyTop.copy(alpha = 0f),
                                1f to c.skyTop,
                                startX = size.width - fadeW,
                                endX = size.width,
                            ),
                            topLeft = Offset(size.width - fadeW, 0f),
                            size = Size(fadeW, size.height),
                        )
                    }
                }
        ) {
            Box(Modifier.fillMaxWidth().horizontalScroll(tabsScroll)) {
                Row(Modifier.selectableGroup()) {
                    tabs.forEachIndexed { index, tab ->
                        val selected = pagerState.settledPage == index
                        Box(
                            Modifier
                                .width(step)
                                .heightIn(min = 48.dp)
                                .selectable(selected, enabled = enabled, role = Role.Tab) {
                                    scope.launch {
                                        if (motionOff()) pagerState.scrollToPage(index)
                                        else pagerState.animateScrollToPage(index)
                                    }
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = tab.label,
                                style = sayStyle(
                                    size = 16f,
                                    color = if (selected) c.ink else c.quiet,
                                    line = 24f / 16f,
                                ).copy(fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium),
                                maxLines = 1,
                            )
                        }
                    }
                }
                Box(
                    Modifier
                        .align(Alignment.BottomStart)
                        .width(step * tabs.size)
                        .height(8.dp)
                        .drawBehind {
                            val pos = (pagerState.currentPage + pagerState.currentPageOffsetFraction)
                                .coerceIn(0f, (tabs.size - 1).toFloat())
                            val leftIdx = pos.toInt().coerceIn(0, tabs.lastIndex)
                            val rightIdx = (leftIdx + 1).coerceIn(0, tabs.lastIndex)
                            val frac = pos - leftIdx
                            val strokeColor = lerpColor(tabColors[leftIdx], tabColors[rightIdx], frac)
                            val stepW = step.toPx()
                            val strokeW = (32f * density.fontScale.coerceAtMost(1.4f)).dp.toPx()
                            val startX = pos * stepW + (stepW - strokeW) / 2f
                            brushStroke(strokeColor, Offset(startX, size.height - 7.dp.toPx()), strokeW, 3.5f, 1f)
                        }
                )
            }
        }
        IconAct(
            icon = Icons.Outlined.Settings,
            label = "设置",
            modifier = Modifier.size(48.dp),
            tint = c.quiet,
        ) { if (enabled) onOpenSettings() }
    }
}

/** 仅在有待处理同步/配对异常时显示的单行状态条。 */
@Composable
private fun StatusLineBar(status: String, enabled: Boolean, onClick: () -> Unit) = Row(
    Modifier
        .fillMaxWidth()
        .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
        .heightIn(min = 48.dp)
        .padding(horizontal = Margin),
    verticalAlignment = Alignment.CenterVertically,
    horizontalArrangement = Arrangement.spacedBy(8.dp),
) {
    Icon(painterResource(R.drawable.shiye_cloud_alert), null, Modifier.size(18.dp), tint = tones.offline)
    Say(status, 14f, Modifier.weight(1f), color = tones.offline, strong = true, lines = 1, line = 22f / 14f)
}

/** 列表单行（画板 50—51 降噪重设计）：18 dp 矿物色图标（x=22 dp，垂直居中于首行标题）；x=52 dp 起排主文、提要、安静元信息与类型专属决策行，底部左齐 1 px 细线。 */
@Composable
private fun ListRecordRow(
    row: ListRowModel,
    app: AppState,
    canComplete: Boolean,
    canReopen: Boolean,
    canConfirm: Boolean,
    showDivider: Boolean,
    justLanded: Boolean,
    modifier: Modifier = Modifier,
    onOpen: () -> Unit,
    onComplete: () -> Unit,
    onReopen: () -> Unit,
    onConfirmTime: () -> Unit,
) {
    val c = tones
    val fontScale = LocalDensity.current.fontScale
    val id = row.id
    val kind = row.kind
    val done = row.done
    val hang = if (hangsLeft(row.title)) RowHang else 0.dp
    val iconTop = 12.dp + ((24.5f * fontScale - 18f) / 2f).coerceAtLeast(0f).dp
    val entrance = remember(id) { Animatable(if (justLanded) 0f else 1f) }
    LaunchedEffect(id, justLanded) {
        if (justLanded && entrance.value < 1f) {
            if (motionOff()) {
                entrance.snapTo(1f)
            } else {
                delay(120)
                entrance.animateTo(1f, tween(240, easing = EaseOut))
            }
        }
    }

    val iconColor = when (kind) {
        Kind.article -> if (row.isReadArticle) c.readIcon else c.kindArticle
        Kind.task -> when (row.taskState) {
            TaskVisualState.Overdue -> c.rust
            TaskVisualState.Undated -> c.undatedTaskRing
            TaskVisualState.Done, TaskVisualState.Cancelled -> c.doneTaskFill
            else -> c.kindTask
        }
        Kind.idea -> c.kindIdea
        Kind.note -> c.kindNote
    }
    val titleColor = when {
        done -> c.quiet
        row.isReadArticle -> c.readInk
        else -> c.ink
    }
    val excerptColor = if (row.isReadArticle) c.readExcerpt else c.excerpt

    Column(
        modifier
            .fillMaxWidth()
            .graphicsLayer {
                if (entrance.value < 1f) alpha = entrance.value
            }
    ) {
        Box(
            Modifier
                .fillMaxWidth()
                .clickable(role = Role.Button, onClick = onOpen)
                .defaultMinSize(minHeight = 48.dp)
                .semantics(mergeDescendants = true) {
                    contentDescription = row.accessibility
                    val actions = buildList {
                        if (canComplete) add(CustomAccessibilityAction("做完了") { onComplete(); true })
                        if (canReopen) add(CustomAccessibilityAction("重新打开") { onReopen(); true })
                        if (canConfirm) add(CustomAccessibilityAction("确认提醒时间") { onConfirmTime(); true })
                    }
                    if (actions.isNotEmpty()) customActions = actions
                }
        ) {
            if (canComplete || canReopen) {
                val boxTop = (iconTop - 15.dp).coerceAtLeast(0.dp)
                val iconInBoxTop = (iconTop - boxTop).coerceAtLeast(0.dp)
                Box(
                    Modifier
                        .padding(start = 7.dp, top = boxTop)
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(role = Role.Button) { if (canComplete) onComplete() else onReopen() }
                        .clearAndSetSemantics {},
                    contentAlignment = Alignment.TopStart,
                ) {
                    KindIcon(
                        kind = kind,
                        done = done,
                        tint = iconColor,
                        knockout = c.skyTop,
                        modifier = Modifier.padding(start = 15.dp, top = iconInBoxTop),
                    )
                }
            } else {
                KindIcon(
                    kind = kind,
                    done = done,
                    tint = iconColor,
                    knockout = c.skyTop,
                    modifier = Modifier.padding(start = 22.dp, top = iconTop),
                )
            }

            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(top = 12.dp, bottom = 12.dp, end = 22.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Column(Modifier.weight(1f)) {
                    Kai(
                        text = row.title,
                        size = if (done) 16.5f else 17.5f,
                        modifier = Modifier.fillMaxWidth().padding(start = 52.dp - hang),
                        color = titleColor,
                        lines = 2,
                        line = 24.5f / 17.5f,
                        struck = done,
                        hang = hang,
                    )
                    if (row.excerpt.isNotBlank()) {
                        Say(
                            text = row.excerpt,
                            size = 13.5f,
                            modifier = Modifier.fillMaxWidth().padding(start = 52.dp, top = 3.dp),
                            color = excerptColor,
                            lines = if (kind == Kind.note) 2 else 1,
                            line = 19.5f / 13.5f,
                        )
                    }
                    val hasMeta = row.unread || row.category.isNotBlank() || row.meta.text.isNotBlank() ||
                        row.voiceDurationLabel.isNotBlank() || row.discussionRounds > 0 ||
                        row.isThinking || row.imageCount > 0 || row.localOnly
                    if (hasMeta) {
                        if (canConfirm) {
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(start = 52.dp, top = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                QuietMetaRow(
                                    meta = row.meta,
                                    category = row.category,
                                    dateColor = c.quiet,
                                    attentionColor = c.rust,
                                    fairColor = c.fair,
                                    goodColor = c.goodOnPaper,
                                    dotColor = c.metaDot,
                                    unread = row.unread,
                                    taskState = row.taskState,
                                    voiceDurationLabel = row.voiceDurationLabel,
                                    discussionRounds = row.discussionRounds,
                                    isThinking = row.isThinking,
                                    imageCount = row.imageCount,
                                    localOnly = row.localOnly,
                                    modifier = Modifier.weight(1f),
                                )
                                InlineConfirmChip(
                                    enabled = canConfirm,
                                    bgColor = c.chipBg,
                                    inkColor = c.chipInk,
                                    onClick = onConfirmTime,
                                    modifier = Modifier.clearAndSetSemantics {},
                                )
                            }
                        } else {
                            QuietMetaRow(
                                meta = row.meta,
                                category = row.category,
                                dateColor = c.quiet,
                                attentionColor = c.rust,
                                fairColor = c.fair,
                                goodColor = c.goodOnPaper,
                                dotColor = c.metaDot,
                                unread = row.unread,
                                taskState = row.taskState,
                                voiceDurationLabel = row.voiceDurationLabel,
                                discussionRounds = row.discussionRounds,
                                isThinking = row.isThinking,
                                imageCount = row.imageCount,
                                localOnly = row.localOnly,
                                modifier = Modifier.padding(start = 52.dp, top = 4.dp),
                            )
                        }
                    }
                    if (row.firstFileName.isNotBlank()) {
                        FileAttachmentChip(
                            filename = row.firstFileName,
                            fileCount = row.fileCount,
                            bgColor = c.chipBg,
                            inkColor = c.chipInk,
                            modifier = Modifier.padding(start = 52.dp, top = 5.dp),
                        )
                    }
                    if (row.ideaTrail.isNotBlank()) {
                        Say(
                            text = row.ideaTrail,
                            size = 12f,
                            modifier = Modifier.fillMaxWidth().padding(start = 52.dp, top = 3.dp),
                            color = c.quiet,
                            lines = 1,
                            line = 18f / 12f,
                        )
                    }
                    if (row.judgements.isNotEmpty()) {
                        JudgementMeterRow(
                            marks = row.judgements,
                            summary = row.judgementSummary,
                            goodBarColor = c.meterGood,
                            fairBarColor = c.meterFair,
                            warnBarColor = c.meterWarn,
                            positiveTextColor = c.quiet,
                            fairTextColor = c.fair,
                            warnTextColor = c.rust,
                            dotColor = c.metaDot,
                            dimmed = row.isReadArticle,
                            modifier = Modifier.padding(start = 52.dp, top = 5.dp),
                        )
                    }
                }
                if (row.thumbAttachmentId.isNotBlank()) {
                    NoteThumbBox(
                        attachmentId = row.thumbAttachmentId,
                        imageCount = row.imageCount,
                        store = app.store,
                        network = app.network,
                        canFetchRemote = app.data.paired && app.online,
                        bgColor = c.thumbBg,
                        strokeColor = c.thumbStroke,
                        iconTint = c.quiet,
                        badgeBg = if (c.dark) Color(0xCC101A17) else Color(0xBF14261F),
                        badgeInk = Color(0xFFF3F7F3),
                        modifier = Modifier.padding(start = 12.dp, top = 2.dp),
                    )
                }
            }
        }
        if (showDivider) {
            ListRowDivider(color = c.divider, startIndent = 52.dp, endIndent = 22.dp)
        }
    }
}

/** 无记录空态 & 其他分类空态（支持垂直滚动以响应顶部下拉进入搜索）。 */
@Composable
private fun FirstScreenEmpty(hasAnyRecord: Boolean, tab: LibraryTab, bottomClearance: Dp) {
    val c = tones
    if (!hasAnyRecord && tab == LibraryTab.All) {
        Column(
            Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = Margin)
                .padding(top = 28.dp, bottom = bottomClearance),
        ) {
            Kai("先记一句", 30f, Modifier.semantics { heading() }, color = c.ink, line = 44f / 30f)
            Say(
                "写一句，按住输入框说一句，或贴个链接。\n收下的都排在这里。",
                16f,
                Modifier.padding(top = 8.dp),
                color = c.quiet,
                line = 28f / 16f,
            )
        }
        return
    }
    val (title, body) = when {
        !hasAnyRecord -> "先记一句" to "写一句，按住输入框说一句，或贴个链接。\n收下的都排在这里。"
        tab == LibraryTab.All -> "这里没有没归档的记录" to "下拉页面可以搜到归档内容。"
        tab == LibraryTab.Article -> "还没有收过文章" to "贴个链接，或从别的应用分享进来，都会排在这里。"
        tab == LibraryTab.Idea -> "还没有记过想法" to "按住底部输入框说一句，或直接写一句，先安静存着。"
        tab == LibraryTab.Task -> "没有待办" to "说到时间或提醒的事，会归到待办里。"
        else -> "还没有记过笔记" to "随手记下的备忘和语音，都会排在这里。"
    }
    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = Margin)
            .padding(top = 28.dp, bottom = bottomClearance),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (!hasAnyRecord) {
            Kai(title, 30f, Modifier.semantics { heading() }, color = c.ink, line = 44f / 30f)
        } else {
            Say(title, 20f, Modifier.semantics { heading() }, color = c.ink, strong = true)
        }
        Say(body, 15.5f, color = c.quiet, line = 26f / 15.5f)
    }
}

/** 浮在底部悬浮输入条之上的回执条，带撤销动作。 */
@Composable
private fun FloatingReceipt(
    app: AppState,
    hidden: Boolean,
    modifier: Modifier = Modifier,
) {
    val live = app.receipt
    val show = !hidden && live != null
    AnimatedVisibility(
        visible = show,
        modifier = modifier.padding(horizontal = 14.dp),
        enter = fadeIn(tween(180)) + slideInVertically(tween(220, easing = EaseOut)) { it / 4 },
        exit = fadeOut(tween(120)),
    ) {
        live?.let { receipt ->
            Box(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(18.dp))
                    .background(tones.near)
                    .heightIn(min = 50.dp)
            ) {
                ReceiptLine(receipt, tones.onNear) { app.receipt = null; receipt.act?.invoke() }
            }
        }
    }
}

/**
 * 底部单层悬浮输入条。收起时一行：加附件、按住说话的输入区、当前类型、主动思考。
 * 展开后文字独占整行，附件和提醒时间跟在文字下面，工具收成最后一行；点类型时这一行原地换成四个选项。
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HomeUnifiedComposer(
    app: AppState,
    session: WriteSession,
    now: Instant,
    imeVisible: Boolean,
    picking: Boolean,
    setPicking: (Boolean) -> Unit,
    drawerOpen: Boolean,
    setDrawerOpen: (Boolean) -> Unit,
    onFocusChanged: (Boolean) -> Unit,
    onSaved: (SunsetCaptureResult, Kind) -> Unit,
    onVoiceRecorded: (audioId: String, durationMs: Long) -> Unit,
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

    var focused by remember { mutableStateOf(false) }
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    var saving by remember { mutableStateOf(false) }

    val voiceAvailable = remember(app.context) {
        app.context.packageManager.hasSystemFeature(PackageManager.FEATURE_MICROPHONE)
    }
    val recordingVoice = app.recorder.recording
    val busy = saving || session.importing || quick.busy
    val kind = writeKind(draft)
    val offerThink = app.data.everPaired
    val think = !draft.thinkOff
    val at = writeTime(draft, now)
    val suggested = if (kind == Kind.task && at == null && !draft.remindOff) draft.reminderCandidate() else null
    val span = remember(draft.text, at, draft.remindAt) { if (at != null && draft.remindAt.isEmpty()) timeSpan(draft.text) else null }
    val hasContent = draft.text.isNotEmpty() || draft.attachments.isNotEmpty()
    val expanded = showKindRow(focused, imeVisible, hasContent, drawerOpen, picking)
    val canHoldVoice = canHoldToRecord(
        voiceAvailable = voiceAvailable,
        busy = busy,
        textEmpty = draft.text.isEmpty(),
        imeVisible = imeVisible,
    )
    val showSend = shouldShowHomeSendButton(canSubmit = draft.canSubmit, busy = busy)
    val hint = composerHint(voiceAvailable, writing = focused || imeVisible, chosen = draft.chosen)

    val pickAttachment = rememberDraftAttachments(app, session)
    val voicePermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        app.recorder.show(if (granted) "已开启麦克风权限，按住输入框即可说话" else "需要麦克风权限才能录语音")
    }

    LaunchedEffect(draft.text) {
        if (draft.text != session.field.text) session.field = TextFieldValue(draft.text, TextRange(draft.text.length))
    }
    BlurWithKeyboard()
    LaunchedEffect(app.quick.focusRequested) {
        if (app.quick.focusRequested) {
            app.quick.focusHandled()
            setDrawerOpen(false)
            focusRequester.requestFocus()
            keyboard?.show()
        }
    }

    fun write(next: TextFieldValue) {
        if (!busy && !recordingVoice && session.edit(quick) { it.copy(text = next.text) }) {
            if (next.text != field.text) { session.message = ""; setPicking(false) }
            session.field = next
        }
    }

    fun toggleDrawer() {
        val next = !drawerOpen
        setPicking(false)
        setDrawerOpen(next)
        if (next) {
            focusManager.clearFocus()
            keyboard?.hide()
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
                        onSaved(result, actualKind)
                    }
                }
            } finally {
                saving = false
            }
        }
    }

    val errorMsg = if (session.importing) "正在复制附件" else quick.error.ifBlank { session.message }
    Column(
        modifier
            .fillMaxWidth()
            .background(
                Brush.verticalGradient(
                    0.0f to c.skyTop.copy(alpha = 0f),
                    0.34f to c.skyTop.copy(alpha = 0.88f),
                    0.62f to c.skyTop,
                    1.0f to c.skyTop,
                )
            )
            .navigationBarsPadding()
            .imePadding()
            .padding(start = 12.dp, end = 12.dp, top = 16.dp, bottom = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        // 单层 24 dp 悬浮输入卡片，四边描边一致。
        val locked = busy || recordingVoice
        ComposerCard(open = expanded, error = errorMsg.isNotBlank() && !session.importing) {
            Column(Modifier.fillMaxWidth()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    AnimatedVisibility(!expanded, enter = SideIn, exit = SideOut) {
                        ComposerPlusButton(open = false, enabled = !locked, modifier = Modifier.padding(start = 4.dp), toggle = ::toggleDrawer)
                    }
                    // 空框没有键盘时，整段输入区按住就说；短按聚焦，弹出键盘。
                    Box(
                        Modifier
                            .weight(1f)
                            .holdToRecord(
                                enabled = canHoldVoice,
                                controller = app.recorder,
                                holdDelayMs = INPUT_HOLD_DELAY_MS,
                                onShortTap = {
                                    setDrawerOpen(false)
                                    focusRequester.requestFocus()
                                    keyboard?.show()
                                },
                                onBeforeStart = {
                                    setPicking(false)
                                    setDrawerOpen(false)
                                    focusManager.clearFocus()
                                    keyboard?.hide()
                                },
                                onRecorded = onVoiceRecorded,
                            ),
                    ) {
                        ComposerText(
                            value = field,
                            onValueChange = ::write,
                            hint = hint,
                            open = expanded,
                            // 写着的时候多给几行；放下没写完的，留两行，不挡列表。
                            maxLines = if (focused) 6 else 2,
                            readOnly = locked,
                            focus = focusRequester,
                            start = 6.dp,
                            end = 6.dp,
                            onLayout = { layout = it },
                            underline = Modifier.drawBehind {
                                val range = span ?: return@drawBehind
                                val measured = layout?.takeIf { it.layoutInput.text.length > range.last } ?: return@drawBehind
                                for (line in measured.getLineForOffset(range.first)..measured.getLineForOffset(range.last)) {
                                    val from = if (line == measured.getLineForOffset(range.first)) measured.getHorizontalPosition(range.first, true) else measured.getLineLeft(line)
                                    val to = if (line == measured.getLineForOffset(range.last)) measured.getHorizontalPosition(range.last + 1, true).takeIf { it > from } ?: measured.getLineRight(line) else measured.getLineRight(line)
                                    brushStroke(c.editCursor, Offset(from, measured.getLineBottom(line) - 3.dp.toPx()), to - from, 2.2f)
                                }
                            },
                            modifier = Modifier
                                .onFocusChanged {
                                    focused = it.isFocused
                                    onFocusChanged(it.isFocused)
                                    if (it.isFocused) setDrawerOpen(false)
                                }
                                .semantics {
                                    contentDescription = "记下一件事"
                                    if (canHoldVoice) {
                                        customActions = listOf(
                                            CustomAccessibilityAction("开始语音录音") {
                                                if (!app.recorder.hasPermission()) {
                                                    voicePermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                                                } else {
                                                    setPicking(false)
                                                    setDrawerOpen(false)
                                                    focusManager.clearFocus()
                                                    keyboard?.hide()
                                                    app.recorder.start(onVoiceRecorded)
                                                }
                                                true
                                            }
                                        )
                                    }
                                }
                                .onPreviewKeyEvent { event ->
                                    if ((event.key == Key.Enter || event.key == Key.NumPadEnter) && event.isCtrlPressed) {
                                        if (event.type == KeyEventType.KeyDown && event.nativeKeyEvent.repeatCount == 0) submitCard()
                                        true
                                    } else false
                                },
                        )
                    }
                    AnimatedVisibility(!expanded, enter = SideIn, exit = SideOut) {
                        Row(Modifier.padding(end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                            ComposerKindButton(kind, enabled = !locked, caret = false) { setPicking(true) }
                            if (offerThink) ThinkChip(think, label = false, enabled = !locked) { on -> session.edit(quick) { it.copy(thinkOff = !on) } }
                        }
                    }
                }

                if (draft.attachments.isNotEmpty()) Row(
                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(start = 14.dp, end = 14.dp, bottom = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    draft.attachments.forEach { file ->
                        key(file.id) {
                            ComposerAttachment(app, file, enabled = !locked) {
                                session.edit(quick) { it.copy(attachments = it.attachments.filterNot { item -> item.id == file.id }) }
                            }
                        }
                    }
                }

                // 待办的提醒时间：选了待办或认出是待办时，跟在文字下面。
                AnimatedVisibility(
                    visible = kind == Kind.task && expanded,
                    enter = expandVertically(tween(200, easing = EaseOut)) + fadeIn(tween(150)),
                    exit = shrinkVertically(tween(160, easing = EaseOut)) + fadeOut(tween(100)),
                ) {
                    val activeTime = at ?: suggested
                    Row(Modifier.fillMaxWidth().padding(start = 7.dp, end = 7.dp), verticalAlignment = Alignment.CenterVertically) {
                        Row(
                            Modifier
                                .weight(1f, fill = false)
                                .clip(RoundedCornerShape(14.dp))
                                .clickable(enabled = !locked, role = Role.Button, onClickLabel = "设置提醒时间") {
                                    focusManager.clearFocus()
                                    keyboard?.hide()
                                    setDrawerOpen(false)
                                    session.choosingTime = true
                                }
                                .heightIn(min = 48.dp)
                                .padding(horizontal = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(7.dp),
                        ) {
                            Icon(painterResource(R.drawable.shiye_bell), null, Modifier.size(16.dp), tint = if (at != null) c.rust else c.quiet)
                            Say(
                                when {
                                    at != null -> "${TodoTime.headline(at, now, zone)} 提醒"
                                    // 只是推测出来的时间，还没生效，收下时会先问。
                                    suggested != null -> "${TodoTime.headline(suggested, now, zone)} 提醒？"
                                    draft.remindOff -> "不提醒"
                                    else -> "定个提醒时间"
                                },
                                13.5f,
                                Modifier.weight(1f, fill = false),
                                color = if (at != null) c.rust else c.quiet,
                                strong = at != null,
                                lines = 2,
                                line = 19f / 13.5f,
                            )
                        }
                        if (activeTime != null) {
                            Quiet("不用提醒", size = 13f, color = c.quiet, enabled = !locked) {
                                session.edit(quick) { it.copy(remindOff = true, remindAt = "", chosen = Kind.task) }
                            }
                        }
                    }
                }

                AnimatedVisibility(
                    visible = expanded,
                    enter = expandVertically(tween(200, easing = EaseOut)) + fadeIn(tween(150)),
                    exit = shrinkVertically(tween(160, easing = EaseOut)) + fadeOut(tween(100)),
                ) {
                    AnimatedContent(
                        picking,
                        transitionSpec = { fadeIn(tween(140, delayMillis = 40)) togetherWith fadeOut(tween(80)) },
                        label = "composer-tools",
                    ) { choosing ->
                        if (choosing) ComposerKindRow(selected = kind, enabled = !locked) { chosen ->
                            if (chosen != kind) session.edit(quick) {
                                if (chosen == Kind.task) it.copy(chosen = chosen)
                                else it.copy(chosen = chosen, remindAt = "", remindOff = false)
                            }
                            setPicking(false)
                        } else BoxWithConstraints(Modifier.fillMaxWidth().padding(start = 4.dp, end = 6.dp, bottom = 5.dp)) {
                            // 屏幕窄或字号放大时，「主动思考」收成星芒，给发送留出位置。
                            // 大字号的缩放不是线性的，要按单个字算。
                            val roomy = maxWidth >= 200.dp + with(LocalDensity.current) { 13.5f.sp.toDp() } * 6
                            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                ComposerPlusButton(open = drawerOpen, enabled = !locked, toggle = ::toggleDrawer)
                                ComposerKindButton(kind, enabled = !locked, caret = true) {
                                    setDrawerOpen(false)
                                    setPicking(true)
                                }
                                if (offerThink) ThinkChip(think, Modifier.padding(start = 2.dp), label = roomy, enabled = !locked) { on ->
                                    session.edit(quick) { it.copy(thinkOff = !on) }
                                }
                                Spacer(Modifier.weight(1f))
                                AnimatedVisibility(
                                    showSend,
                                    enter = fadeIn(tween(120)) + scaleIn(tween(180, easing = EaseOut), initialScale = .7f),
                                    exit = fadeOut(tween(100)) + scaleOut(tween(120), targetScale = .7f),
                                ) {
                                    ComposerSendButton(enabled = draft.canSubmit && !busy, busy = busy, onClick = ::submitCard)
                                }
                            }
                        }
                    }
                }

                // 点「+」后在同一张卡里展开。
                AnimatedVisibility(
                    visible = drawerOpen,
                    enter = expandVertically(tween(200, easing = EaseOut)) + fadeIn(tween(150)),
                    exit = shrinkVertically(tween(160, easing = EaseOut)) + fadeOut(tween(100)),
                ) {
                    Row(
                        Modifier.fillMaxWidth().padding(start = 10.dp, end = 10.dp, top = 2.dp, bottom = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        ComposerAttachmentTile("添加图片", R.drawable.shiye_image, enabled = !busy, modifier = Modifier.weight(1f)) {
                            setDrawerOpen(false)
                            pickAttachment(true)
                        }
                        ComposerAttachmentTile("添加文件", R.drawable.shiye_attach, enabled = !busy, modifier = Modifier.weight(1f)) {
                            setDrawerOpen(false)
                            pickAttachment(false)
                        }
                    }
                }
            }
        }

        if (errorMsg.isNotBlank()) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Say(
                    errorMsg,
                    13f,
                    Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                    color = if (session.importing) c.quiet else c.rust,
                    strong = !session.importing,
                )
                if (!session.importing && draft.canSubmit && !busy) {
                    Quiet("重试", size = 13f, color = c.rust) { submitCard() }
                }
            }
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

/** 加附件。打开抽屉后加号转成叉。 */
@Composable
private fun ComposerPlusButton(open: Boolean, enabled: Boolean, modifier: Modifier = Modifier, toggle: () -> Unit) {
    val c = tones
    val turn by animateFloatAsState(if (open) 45f else 0f, tween(180, easing = EaseOut), label = "plus-turn")
    Box(
        modifier.size(48.dp).clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = toggle)
            .semantics { contentDescription = if (open) "收起更多选项" else "添加图片或文件" },
        contentAlignment = Alignment.Center,
    ) {
        Icon(Icons.Outlined.Add, null, Modifier.size(23.dp).graphicsLayer { rotationZ = turn }, tint = if (enabled) c.act else c.act.copy(alpha = .45f))
    }
}

/** 点类型后，工具行原地换成的四个选项。 */
@Composable
private fun ComposerKindRow(selected: Kind, enabled: Boolean, choose: (Kind) -> Unit) {
    val c = tones
    BoxWithConstraints(Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, bottom = 5.dp)) {
        val showIcons = maxWidth / 4 >= with(LocalDensity.current) { 13.5f.sp.toDp() } * 2 + 32.dp
        Row(Modifier.fillMaxWidth().selectableGroup()) {
            ComposerOrderedKinds.forEach { option ->
                val chosen = option == selected
                Box(
                    Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp)
                        .clip(RoundedCornerShape(24.dp))
                        .selectable(chosen, enabled = enabled, role = Role.RadioButton) { choose(option) },
                    contentAlignment = Alignment.Center,
                ) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 2.dp)
                            .heightIn(min = 38.dp)
                            .clip(CircleShape)
                            .background(if (chosen) c.thinkOn else Color.Transparent),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
                    ) {
                        if (showIcons) KindIcon(kind = option, done = false, tint = c.kindColor(option),
                            knockout = if (chosen) c.thinkOn else c.writeCardBg, size = 15.dp)
                        Say(option.label, 13.5f, color = if (chosen) c.act else c.ink, strong = chosen, lines = 1, line = 19f / 13.5f)
                    }
                }
            }
        }
    }
}

/** 当前类型，点一下换。认出链接或待办时，图标和字会跟着换。 */
@Composable
private fun ComposerKindButton(kind: Kind, enabled: Boolean, caret: Boolean, open: () -> Unit) {
    val c = tones
    Box(
        Modifier
            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
            .clip(RoundedCornerShape(24.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = open)
            .semantics { contentDescription = "当前类型：${kind.label}，点按更换" },
        contentAlignment = Alignment.Center,
    ) {
        Crossfade(kind, Modifier.clearAndSetSemantics {}, tween(160), label = "composer-kind") { shown ->
            Row(
                Modifier.padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                KindIcon(kind = shown, done = false, tint = c.kindColor(shown), knockout = c.writeCardBg, size = 15.dp)
                Say(shown.label, 13.5f, color = c.ink, strong = true, lines = 1, line = 19f / 13.5f)
                if (caret) Icon(painterResource(R.drawable.shiye_down), null, Modifier.size(12.dp), tint = c.quiet)
            }
        }
    }
}

@Composable
private fun ComposerAttachmentTile(
    label: String,
    iconRes: Int,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val c = tones
    Row(
        modifier
            .height(48.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(c.chipBg)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
    ) {
        Icon(painterResource(iconRes), null, Modifier.size(17.dp), tint = c.act)
        Say(label, 13.5f, color = c.ink, strong = true, lines = 1, line = 19f / 13.5f)
    }
}

private fun QuickDraft.reminderCandidate(): Instant? =
    copy(chosen = Kind.task).reminder(ZonedDateTime.now())

/** 顶上的一句同步状态。一切正常时不出现。 */
internal fun syncLine(app: AppState): String? {
    val data = app.data
    val waiting = data.queue.map { it.target }.distinct().size
    return when {
        data.conflicts.isNotEmpty() -> "有 ${data.conflicts.size} 页两边改得不一样"
        data.queue.any { it.error.isNotBlank() } -> "有内容没传上去"
        !data.everPaired -> null
        !data.paired -> "要重新连接服务器"
        !app.online && waiting > 0 -> "离线，$waiting 页在等网络"
        !app.online -> "离线"
        data.syncFailed && waiting > 0 -> "连不上服务器，$waiting 页在等"
        else -> null
    }
}
