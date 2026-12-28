package app.fubiao.mobile.sunset

import android.view.HapticFeedbackConstants
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.EaseIn
import androidx.compose.animation.core.EaseOut
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.ItemFlag
import app.fubiao.mobile.Kind
import app.fubiao.mobile.R
import app.fubiao.mobile.copy
import app.fubiao.mobile.json
import app.fubiao.mobile.openTask
import app.fubiao.mobile.str
import kotlinx.coroutines.launch
import org.json.JSONObject

internal enum class MoreActionId {
    Archive, Bookmark, Share, Edit,
    Memory, MarkUnread, MarkRead, ViewTalk, RetryTranscribe,
    CancelTask, MakeConclusion, ToggleHistory, ExitSkill,
    Delete,
}

internal data class MoreSpec(
    val topRow: List<MoreActionId>,
    val listItems: List<MoreActionId>,
    val destructive: MoreActionId = MoreActionId.Delete,
)

/** 根据记录类型、当前状态和所在页面生成更多面板动作（纯逻辑，供单测验证）。 */
internal fun buildMoreSpec(
    record: JSONObject,
    inTalk: Boolean,
    paired: Boolean,
    hasConversation: Boolean,
    transcribeQueued: Boolean,
    canShare: Boolean,
    talkBusy: Boolean = false,
    hasConclusion: Boolean = false,
    talkMessageCount: Int = 0,
    hasSkill: Boolean = false,
): MoreSpec {
    val topRow = buildList {
        add(MoreActionId.Archive)
        add(MoreActionId.Bookmark)
        if (canShare) add(MoreActionId.Share)
        add(MoreActionId.Edit)
    }
    val transcribeFailed = record.str("audio_id").isNotBlank() &&
        record.str("transcript_state") in setOf("failed", "unavailable", "cancelled")
    val listItems = buildList {
        add(MoreActionId.Memory)
        if (canMarkUnread(record)) add(MoreActionId.MarkUnread)
        else if (canToggleReadState(record)) add(MoreActionId.MarkRead)
        if (hasConversation && !inTalk) add(MoreActionId.ViewTalk)
        if (transcribeFailed && paired && !transcribeQueued) add(MoreActionId.RetryTranscribe)
        if (Kind.from(record.str("type")) == Kind.task && record.openTask()) add(MoreActionId.CancelTask)
        if (inTalk) {
            if (!talkBusy && !hasConclusion) add(MoreActionId.MakeConclusion)
            if (hasConclusion && talkMessageCount > 1) add(MoreActionId.ToggleHistory)
            if (hasSkill) add(MoreActionId.ExitSkill)
        }
    }
    return MoreSpec(topRow = topRow, listItems = listItems, destructive = MoreActionId.Delete)
}

@Composable
private fun Modifier.moreSpringPress(
    shape: Shape,
    base: Color,
    pressed: Color? = null,
    pressedScale: Float = 0.945f,
    reduceMotion: Boolean = false,
    onClick: () -> Unit,
): Modifier {
    val source = remember { MutableInteractionSource() }
    val down by source.collectIsPressedAsState()
    val inkOverlay = tones.ink.copy(alpha = 0.06f)
    val targetColor = if (down) pressed ?: inkOverlay.compositeOver(base) else base
    val bg by animateColorAsState(targetColor, tween(if (reduceMotion) 0 else 120, easing = LinearEasing), label = "more-bg")
    val scale by animateFloatAsState(
        targetValue = if (down && !reduceMotion) pressedScale else 1f,
        animationSpec = if (reduceMotion) tween(0) else spring(dampingRatio = 0.74f, stiffness = 650f),
        label = "more-scale",
    )
    return this
        .graphicsLayer {
            scaleX = scale
            scaleY = scale
        }
        .clip(shape)
        .clickable(source, indication = null, role = Role.Button, onClick = onClick)
        .drawBehind { drawRect(bg) }
}

/** 详情页与聊一聊共用的锚定「更多」气泡菜单：从左下「···」钮向上弹性展开，与列表长按方案 B 视觉与手感统一。 */
@Composable
internal fun RecordMoreSheet(
    app: AppState,
    record: JSONObject,
    close: () -> Unit,
    onDelete: () -> Unit,
    anchor: Rect? = null,
    inTalk: Boolean = false,
    hasConversation: Boolean = false,
    talkBusy: Boolean = false,
    hasConclusion: Boolean = false,
    talkMessageCount: Int = 0,
    showHistory: Boolean = false,
    memoryRoute: String = "memory:${record.str("id")}",
    onToggleHistory: () -> Unit = {},
    onMakeConclusion: () -> Unit = {},
    onExitSkill: () -> Unit = {},
    onCancelTask: (() -> Unit)? = null,
) {
    val c = tones
    val id = record.str("id")
    val archived = record.optBoolean("archived")
    val bookmarked = record.optBoolean("bookmarked")
    val isArticle = Kind.from(record.str("type")) == Kind.article
    val canShare = remember(record) { canShareSunsetRecord(record) }
    val transcribeQueued = app.data.pendingOf(id).any {
        it.kind == "processing" && it.payload.optJSONObject("body")?.str("stage") == "transcribe"
    }
    val spec = remember(
        record, inTalk, app.data.paired, hasConversation, transcribeQueued,
        canShare, talkBusy, hasConclusion, talkMessageCount,
    ) {
        buildMoreSpec(
            record = record,
            inTalk = inTalk,
            paired = app.data.paired,
            hasConversation = hasConversation,
            transcribeQueued = transcribeQueued,
            canShare = canShare,
            talkBusy = talkBusy,
            hasConclusion = hasConclusion,
            talkMessageCount = talkMessageCount,
            hasSkill = record.str("skill").isNotBlank(),
        )
    }

    val view = LocalView.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val reduceMotion by produceState(false) { value = motionOff() }
    val largeFont = density.fontScale > 1.25f

    val backdropAlpha = remember { Animatable(if (reduceMotion) 1f else 0f) }
    val menuProgress = remember { Animatable(if (reduceMotion) 1f else 0f) }
    val dragOffsetPx = remember { Animatable(0f) }
    var closing by remember { mutableStateOf(false) }

    LaunchedEffect(reduceMotion) {
        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        if (reduceMotion) {
            backdropAlpha.snapTo(1f)
            menuProgress.snapTo(1f)
        } else {
            launch { backdropAlpha.animateTo(1f, tween(200, easing = EaseOut)) }
            launch { menuProgress.animateTo(1f, spring(dampingRatio = 0.74f, stiffness = 480f)) }
        }
    }

    fun dismiss(then: (() -> Unit)? = null) {
        if (closing) return
        closing = true
        if (reduceMotion) {
            close()
            then?.invoke()
            return
        }
        scope.launch {
            launch { menuProgress.animateTo(0f, tween(145, easing = EaseIn)) }
            launch { dragOffsetPx.animateTo(0f, tween(150, easing = EaseOut)) }
            backdropAlpha.animateTo(0f, tween(155, easing = EaseOut))
            close()
            then?.invoke()
        }
    }

    fun runAfterClose(danger: Boolean = false, action: () -> Unit) {
        view.performHapticFeedback(if (danger) HapticFeedbackConstants.LONG_PRESS else HapticFeedbackConstants.CLOCK_TICK)
        dismiss(action)
    }

    fun toggleBookmark() = runAfterClose {
        val target = !bookmarked
        app.scope.launch {
            app.write { setItemFlag(id, ItemFlag.Bookmark, target) }
                .onSuccess { changed ->
                    if (changed) app.say(if (target) "加了书签" else "取消了书签", act = null)
                }
                .onFailure { app.warn("没能保存书签。") }
        }
    }

    fun toggleArchive() = runAfterClose {
        val target = !archived
        val fromJudge = app.route == "judge:$id"
        app.scope.launch {
            app.write {
                val current = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@write false
                if (current.optBoolean("archived") == target) return@write false
                save(current.copy().put("archived", target))
                true
            }.onSuccess { changed ->
                if (!changed) return@onSuccess
                if (target) {
                    app.back()
                    if (fromJudge && app.route == "detail:$id") app.back()
                    app.say("归档了，搜索里还能找到") {
                        app.scope.launch {
                            app.write {
                                val cur = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@write false
                                if (!cur.optBoolean("archived")) return@write false
                                save(cur.copy().put("archived", false))
                                true
                            }.onFailure { app.warn("没能移回来，请再试一次。") }
                        }
                    }
                } else {
                    app.say("移回来了") {
                        app.scope.launch {
                            app.write {
                                val cur = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@write false
                                if (cur.optBoolean("archived")) return@write false
                                save(cur.copy().put("archived", true))
                                true
                            }.onFailure { app.warn("没能归档，请再试一次。") }
                        }
                    }
                }
            }.onFailure {
                app.warn(if (target) "没能归档，请再试一次。" else "没能移回来，请再试一次。")
            }
        }
    }

    fun shareRecord() = runAfterClose {
        if (isArticle) app.go("share:$id") else openSunsetShare(app, record)
    }

    fun toggleRead(read: Boolean) = runAfterClose {
        app.scope.launch {
            setReadState(app, id, read = read)
                .onSuccess { changed -> if (changed) app.say(if (read) "标为已读了" else "标为未读了", act = null) }
                .onFailure { app.warn(if (read) "没能标为已读。" else "没能标为未读。") }
        }
    }

    fun retryTranscribe() = runAfterClose {
        app.scope.launch {
            app.write {
                app.network.queue("POST", "/items/$id/reprocess", json("stage" to "transcribe"), id, "processing")
            }.onSuccess {
                app.say("已安排重新转写", act = null)
            }.onFailure {
                app.warn("没能安排重试转写。")
            }
        }
    }

    fun cancelTask() = runAfterClose {
        if (onCancelTask != null) {
            onCancelTask()
        } else {
            app.scope.launch {
                app.changeTask(id, TaskChange.Drop)
                    .onSuccess { token ->
                        app.say("这件事取消了") {
                            app.scope.launch {
                                app.undoTask(id, token)
                                    .onSuccess { app.say("已撤销", act = null) }
                                    .onFailure { app.warn(it.message ?: "没能撤销。") }
                            }
                        }
                    }
                    .onFailure { app.warn(it.message ?: "没能保存，请再试一次。") }
            }
        }
    }

    BackHandler(enabled = !closing) { dismiss() }

    val safeTopDp = with(density) { WindowInsets.statusBars.getTop(this).toDp() }
    val safeBottomDp = with(density) { WindowInsets.navigationBars.getBottom(this).toDp() }
    val menuShiftPx = with(density) { 12.dp.toPx() }
    val dragThresholdPx = with(density) { 44.dp.toPx() }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val fullWidth = (maxWidth - 28.dp).coerceAtLeast(220.dp)
        val menuWidth = if (largeFont) fullWidth else 286.dp.coerceAtMost(fullWidth)
        val anchorBottomPadding = if (anchor != null && constraints.maxHeight > 0) {
            with(density) { (constraints.maxHeight - anchor.bottom).coerceAtLeast(0f).toDp() }
        } else {
            safeBottomDp + 12.dp
        }
        val anchorHeightDp = if (anchor != null && anchor.height > 0f) {
            with(density) { anchor.height.toDp() }
        } else 48.dp
        val menuBottomGap = anchorBottomPadding + anchorHeightDp + 10.dp
        val maxMenuHeight = (maxHeight - safeTopDp - menuBottomGap - 18.dp).coerceAtLeast(180.dp)
        val popoverShape = RoundedCornerShape(22.dp)

        // 海岸暗幕：点击空白弹性收起。
        Box(
            Modifier
                .fillMaxSize()
                .graphicsLayer { alpha = backdropAlpha.value }
                .background(c.scrim)
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClickLabel = "关闭菜单",
                ) { dismiss() }
        )

        // 左下悬浮锚定气泡：从「···」按钮向上弹性展开，支持轻拖收起。
        Box(
            Modifier
                .align(Alignment.BottomStart)
                .padding(start = 14.dp, bottom = menuBottomGap)
                .width(menuWidth)
                .heightIn(max = maxMenuHeight)
                .graphicsLayer {
                    val p = menuProgress.value
                    val s = if (reduceMotion) 1f else 0.84f + 0.16f * p
                    scaleX = s
                    scaleY = s
                    transformOrigin = TransformOrigin(0.10f, 1f)
                    translationY = (if (reduceMotion) 0f else menuShiftPx * (1f - p)) + dragOffsetPx.value
                    alpha = (p * 1.4f).coerceIn(0f, 1f)
                }
                .pointerInput(Unit) {
                    detectVerticalDragGestures(
                        onDragEnd = {
                            if (dragOffsetPx.value > dragThresholdPx) {
                                dismiss()
                            } else {
                                scope.launch {
                                    dragOffsetPx.animateTo(0f, spring(dampingRatio = 0.78f, stiffness = 520f))
                                }
                            }
                        },
                        onDragCancel = {
                            scope.launch {
                                dragOffsetPx.animateTo(0f, spring(dampingRatio = 0.78f, stiffness = 520f))
                            }
                        },
                        onVerticalDrag = { _, delta ->
                            if (!closing) {
                                val next = dragOffsetPx.value + if (delta > 0f) delta * 0.55f else delta * 0.2f
                                scope.launch { dragOffsetPx.snapTo(next.coerceAtLeast(-20f)) }
                            }
                        },
                    )
                }
                .shadow(elevation = (18f * menuProgress.value.coerceIn(0f, 1f)).dp, shape = popoverShape, clip = false)
                .clip(popoverShape)
                .background(c.raised)
                .border(BorderStroke(1.dp, c.stroke), popoverShape)
        ) {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
                // 顶部动作砖：常规 1×4（无分享时 1×3），大字号自动 2×2。
                val tileRows = if (largeFont) spec.topRow.chunked(2) else listOf(spec.topRow)
                Column(
                    Modifier.fillMaxWidth().padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    tileRows.forEach { rowItems ->
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            rowItems.forEach { item ->
                                when (item) {
                                    MoreActionId.Archive -> MoreTopTile(
                                        icon = R.drawable.fubiao_archive,
                                        label = if (archived) "移回来" else "归档",
                                        tint = c.ink,
                                        bg = c.field,
                                        reduceMotion = reduceMotion,
                                        modifier = Modifier.weight(1f),
                                        onClick = ::toggleArchive,
                                    )
                                    MoreActionId.Bookmark -> MoreTopTile(
                                        icon = if (bookmarked) R.drawable.fubiao_bookmark_filled else R.drawable.fubiao_bookmark,
                                        label = if (bookmarked) "取消书签" else "书签",
                                        tint = if (bookmarked) c.rust else c.ink,
                                        bg = if (bookmarked) c.due.bg else c.field,
                                        reduceMotion = reduceMotion,
                                        modifier = Modifier.weight(1f),
                                        onClick = ::toggleBookmark,
                                    )
                                    MoreActionId.Share -> MoreTopTile(
                                        icon = R.drawable.fubiao_share,
                                        label = "分享",
                                        tint = c.ink,
                                        bg = c.field,
                                        reduceMotion = reduceMotion,
                                        modifier = Modifier.weight(1f),
                                        onClick = ::shareRecord,
                                    )
                                    MoreActionId.Edit -> MoreTopTile(
                                        icon = R.drawable.sunset_pen,
                                        label = "改几个字",
                                        tint = c.ink,
                                        bg = c.field,
                                        reduceMotion = reduceMotion,
                                        modifier = Modifier.weight(1f),
                                        onClick = { runAfterClose { app.go("edit:$id") } },
                                    )
                                    else -> Unit
                                }
                            }
                            if (largeFont && rowItems.size == 1) Spacer(Modifier.weight(1f))
                        }
                    }
                }

                // 中段紧凑操作行：跳转子页才带浅色右箭头，即时动作不带箭头。
                if (spec.listItems.isNotEmpty()) {
                    Spacer(Modifier.fillMaxWidth().height(1.dp).background(c.line))
                    spec.listItems.forEachIndexed { index, item ->
                        if (index > 0) {
                            Spacer(Modifier.fillMaxWidth().padding(start = 14.dp).height(1.dp).background(c.line))
                        }
                        when (item) {
                            MoreActionId.Memory -> MorePopoverRow(
                                icon = R.drawable.fubiao_book,
                                label = "放进知识库",
                                navigates = true,
                                reduceMotion = reduceMotion,
                            ) { runAfterClose { app.go(memoryRoute) } }
                            MoreActionId.MarkUnread -> MorePopoverRow(
                                icon = R.drawable.sunset_read,
                                label = "标为未读",
                                reduceMotion = reduceMotion,
                            ) { toggleRead(false) }
                            MoreActionId.MarkRead -> MorePopoverRow(
                                icon = R.drawable.sunset_read,
                                label = "标为已读",
                                reduceMotion = reduceMotion,
                            ) { toggleRead(true) }
                            MoreActionId.ViewTalk -> MorePopoverRow(
                                icon = R.drawable.sunset_chat,
                                label = "看聊过的",
                                navigates = true,
                                reduceMotion = reduceMotion,
                            ) { runAfterClose { app.go("talk:$id") } }
                            MoreActionId.RetryTranscribe -> MorePopoverRow(
                                icon = R.drawable.sunset_retry,
                                label = "重试转写",
                                textColor = c.rust,
                                iconColor = c.rust,
                                strong = true,
                                pressedColor = c.err,
                                reduceMotion = reduceMotion,
                            ) { retryTranscribe() }
                            MoreActionId.CancelTask -> MorePopoverRow(
                                icon = R.drawable.sunset_cancel,
                                label = "取消这件事",
                                reduceMotion = reduceMotion,
                            ) { cancelTask() }
                            MoreActionId.MakeConclusion -> MorePopoverRow(
                                icon = R.drawable.fubiao_sparkle,
                                label = "整理成结论",
                                iconColor = c.teal,
                                reduceMotion = reduceMotion,
                            ) { runAfterClose(action = onMakeConclusion) }
                            MoreActionId.ToggleHistory -> MorePopoverRow(
                                icon = R.drawable.fubiao_history,
                                label = if (showHistory) "收起聊过的话" else "看聊过的话",
                                reduceMotion = reduceMotion,
                            ) { runAfterClose(action = onToggleHistory) }
                            MoreActionId.ExitSkill -> MorePopoverRow(
                                icon = R.drawable.sunset_exit,
                                label = "结束这次聊法",
                                reduceMotion = reduceMotion,
                            ) { runAfterClose(action = onExitSkill) }
                            else -> Unit
                        }
                    }
                }

                // 底部独立「删掉」：不带误导箭头，详情页仍走确认删除弹窗。
                Spacer(Modifier.fillMaxWidth().height(1.dp).background(c.line))
                MorePopoverRow(
                    icon = R.drawable.sunset_delete,
                    label = "删掉",
                    textColor = c.rust,
                    iconColor = c.rust,
                    strong = true,
                    pressedColor = c.err,
                    reduceMotion = reduceMotion,
                ) { runAfterClose(danger = true, action = onDelete) }
            }
        }

        // 左下角浮起关闭锚点钮：在「···」原位变形为「×」，强化起手与收起的空间关联。
        val closeAnchorSize = 48.dp
        val closeStartDp = if (anchor != null) with(density) { anchor.left.toDp() } else 14.dp
        Box(
            Modifier
                .align(Alignment.BottomStart)
                .padding(start = closeStartDp, bottom = anchorBottomPadding)
                .size(closeAnchorSize)
                .graphicsLayer {
                    val p = menuProgress.value
                    val s = if (reduceMotion) 1f else 0.90f + 0.10f * p
                    scaleX = s
                    scaleY = s
                    rotationZ = if (reduceMotion) 0f else 90f * p
                    alpha = (p * 1.6f).coerceIn(0f, 1f)
                }
                .shadow(elevation = (10f * menuProgress.value.coerceIn(0f, 1f)).dp, shape = CircleShape, clip = false)
                .moreSpringPress(CircleShape, c.raised, pressedScale = 0.92f, reduceMotion = reduceMotion) { dismiss() }
                .border(BorderStroke(1.dp, c.stroke), CircleShape)
                .semantics { contentDescription = "关闭菜单" },
            contentAlignment = Alignment.Center,
        ) {
            Canvas(Modifier.size(15.dp)) {
                val stroke = 1.9.dp.toPx()
                val pad = 1.dp.toPx()
                drawLine(c.ink, Offset(pad, pad), Offset(size.width - pad, size.height - pad), strokeWidth = stroke, cap = StrokeCap.Round)
                drawLine(c.ink, Offset(size.width - pad, pad), Offset(pad, size.height - pad), strokeWidth = stroke, cap = StrokeCap.Round)
            }
        }
    }
}

@Composable
private fun MoreTopTile(
    icon: Int,
    label: String,
    tint: Color,
    bg: Color,
    reduceMotion: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Column(
        modifier
            .moreSpringPress(RoundedCornerShape(14.dp), bg, pressedScale = 0.94f, reduceMotion = reduceMotion, onClick = onClick)
            .heightIn(min = 56.dp)
            .padding(horizontal = 2.dp, vertical = 7.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
    ) {
        Icon(painterResource(icon), null, Modifier.size(19.dp), tint = tint)
        Say(label, 12f, color = tint, strong = true, lines = 2, line = 16f / 12f, align = TextAlign.Center)
    }
}

@Composable
private fun MorePopoverRow(
    icon: Int,
    label: String,
    textColor: Color = tones.ink,
    iconColor: Color = tones.sub,
    strong: Boolean = false,
    navigates: Boolean = false,
    pressedColor: Color? = null,
    reduceMotion: Boolean = false,
    onClick: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .moreSpringPress(RoundedCornerShape(0.dp), Color.Transparent, pressedColor, 0.985f, reduceMotion, onClick = onClick)
            .heightIn(min = 48.dp)
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(painterResource(icon), null, Modifier.size(18.dp), tint = iconColor)
        Say(label, 14.5f, Modifier.weight(1f), color = textColor, strong = strong, line = 20f / 14.5f)
        if (navigates) {
            Icon(
                painterResource(R.drawable.sunset_arrow_right),
                null,
                Modifier.size(14.dp),
                tint = tones.sub.copy(alpha = 0.55f),
            )
        }
    }
}
