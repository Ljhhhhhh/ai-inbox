package app.fubiao.mobile.sunset

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.unit.Velocity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** 停稳、跟手、过线后自动走完、没过线弹回。 */
internal enum class SeaMode { Rest, Drag, Auto, Bounce }

private const val MaxPaperVelocity = 6000f
private const val MaxFollowRate = 15f

/**
 * 首页海景的收起状态与下拉搜索。停靠只有展开、收起两种；过行程三分之一就自动走完。
 * 连续数值只在绘制、图层或摆放阶段读，滑动和飞行途中不重组。
 */
@Stable
internal class SeaCollapseState(
    initialCollapsed: Boolean = false,
) {
    /** 当前停靠端（过线那一刻就改）。 */
    var collapsed by mutableStateOf(initialCollapsed)
        private set

    /** 当前收起位移（像素，0 = 全开，maxCollapsePx = 全收）。 */
    var collapsePx by mutableFloatStateOf(0f)
        private set

    /** 允许收起的最大像素距离。 */
    var maxCollapsePx by mutableFloatStateOf(0f)
        private set

    /** 全开后继续下拉的原始距离（dp），用于接续下拉搜索。 */
    var rawPullDp by mutableFloatStateOf(0f)
        private set

    var mode by mutableStateOf(SeaMode.Rest)
        private set

    var leg by mutableStateOf<SeaLeg?>(null)
        private set
    var legMs by mutableFloatStateOf(0f)
        private set

    /** 系统关了动画：过线直接到位，不做变形和飞行。 */
    var reducedMotion by mutableStateOf(false)

    /** 海面上有一条能落进列表的待办，且当前停在「最近收下」或「待办」。 */
    var headlineFlies by mutableStateOf(false)
    var tabFlies by mutableStateOf(true)

    var scope: CoroutineScope? = null
    var onCommit: () -> Unit = {}
    /** 手指纵向速度（像素每秒，向下为正）。 */
    var fingerVelocityY: () -> Float = { 0f }
    var slopPx = 24f

    private var paperRaw by mutableFloatStateOf(0f)
    private var dragFrom by mutableFloatStateOf(0f)
    private var paper: SeaTrack? = null
    private var paperMs = 0f
    /** 过线时还差的路程：同方向的位移先记在这里，多出来的交给列表。 */
    private var room = 0f
    private var driver: Job? = null
    private var pullJob: Job? = null
    private var pullReadyHapticSent = false
    private var searchLocked = false
    private var swallowFling = false

    /** 海面和列表第一行是同一份：任一时刻只露一处。 */
    val shared: Boolean
        get() = headlineFlies && tabFlies

    val flies: Boolean
        get() = shared && !reducedMotion

    /** 正在路上：飞行层画，两处原件藏起来。 */
    val active: Boolean
        get() = flies && !idle

    val idle: Boolean
        get() = mode == SeaMode.Rest && leg == null

    // 同一条待办任一时刻只在一处露字：海面、飞行层或列表第一行。下面几个判断供绘制和摆放阶段读。

    /** 海面那份摆不摆：收起停稳后不画、点不到、读屏读不到。 */
    val seaPlaced: Boolean
        get() = !(collapsed && idle)

    /** 列表第一行摆不摆：展开停稳后不画、点不到、读屏读不到。 */
    val rowPlaced: Boolean
        get() = collapsed || !idle

    /** 海面的时间和标题露不露。不能落进列表时整块照旧按行程淡出，这里恒为露。 */
    val seaWordsShown: Boolean
        get() = !shared || (!active && !collapsed)

    /** 列表第一行里除底板、标题、时间外的内容的不透明度。 */
    val rowAlpha: Float
        get() = pose()[SeaCh.REST].coerceIn(0f, 1f)

    /** 列表第一行自己的底板、标题、时间露不露。 */
    val rowWordsShown: Boolean
        get() = !active && rowPlaced && rowAlpha > 0f

    val progress: Float
        get() = if (maxCollapsePx > 0.5f) (collapsePx / maxCollapsePx).coerceIn(0f, 1f) else 0f

    val dampedPullDp: Float
        get() = pullSearchDampedDp(rawPullDp)

    val pullReady: Boolean
        get() = pullSearchReady(dampedPullDp)

    private val end: Float
        get() = if (collapsed) maxCollapsePx else 0f

    private val lineSpan: Float
        get() = maxCollapsePx * SeaCommitFraction

    /** 离开停靠端的距离，越过停靠端为负。 */
    private fun distance(): Float = if (collapsed) maxCollapsePx - paperRaw else paperRaw

    private fun dragAmount(): Float =
        if (lineSpan <= 0f) 0f else ((distance() - dragFrom) / lineSpan).coerceIn(-0.06f, 1f)

    private fun basePose(): FloatArray = leg?.pose(legMs) ?: seaRestPose(collapsed)

    /** 这一帧的姿态：停稳或正在走的一程，叠上手指带出的变形。 */
    fun pose(): FloatArray {
        val pose = basePose()
        if (!reducedMotion && (mode == SeaMode.Drag || mode == SeaMode.Bounce)) seaApplyDrag(pose, collapsed, dragAmount())
        return pose
    }

    fun updateMaxCollapse(newMaxPx: Float) {
        val clean = newMaxPx.coerceAtLeast(0f)
        if (clean == maxCollapsePx) return
        val first = maxCollapsePx <= 0.5f
        maxCollapsePx = clean
        when {
            first || mode == SeaMode.Rest -> place(end)
            mode == SeaMode.Drag -> place(collapsePx.coerceIn(0f, clean))
            else -> paper?.let {
                paper = SeaTrack(collapsePx, end, it.velocity(paperMs), paperSpring(), threshold = 0.5f)
                paperMs = 0f
            }
        }
    }

    private fun place(px: Float) {
        collapsePx = px.coerceIn(0f, maxCollapsePx)
        paperRaw = collapsePx
    }

    private fun paperSpring() = if (mode == SeaMode.Bounce) SeaSprings.Bounce else SeaSprings.Paper

    /** 立即停到当前停靠端，不留飞行残影。 */
    fun snap() {
        driver?.cancel()
        driver = null
        paper = null
        leg = null
        mode = SeaMode.Rest
        room = 0f
        dragFrom = 0f
        place(end)
    }

    fun resetPull() {
        pullJob?.cancel()
        rawPullDp = 0f
        pullReadyHapticSent = false
    }

    fun gestureStart() {
        searchLocked = false
        swallowFling = false
        room = 0f
    }

    /**
     * 手指（或惯性）推动 [delta] 像素，正数是收起方向。返回吃掉的量。
     * [velocity] 是同一方向约定下的速度。
     */
    fun drag(delta: Float, velocity: Float): Float {
        if (maxCollapsePx <= 0f || delta == 0f) return 0f
        val towardCollapsed = delta > 0f
        when (mode) {
            SeaMode.Auto -> {
                if (towardCollapsed == collapsed) {
                    // 展开途中继续下拉整段吃掉；收起途中继续上推，走完剩下的路程后交给列表。
                    if (!collapsed) return delta
                    val used = min(delta, room)
                    room -= used
                    return used
                }
                // 反向拖：接住纸面，正在走的那一程照常走，过线再折返。
                paper = null
                room = 0f
                mode = SeaMode.Drag
                paperRaw = collapsePx
                dragFrom = max(0f, distance())
            }
            SeaMode.Bounce -> {
                paper = null
                mode = SeaMode.Drag
            }
            SeaMode.Rest -> {
                if (towardCollapsed == collapsed) {
                    // 关了动画时过线即到位，这一下手势里还差的路程照样吃掉，列表不跟着窜。
                    val used = if (towardCollapsed) min(delta, room) else 0f
                    room -= used
                    return used
                }
                room = 0f
                dragFrom = 0f
                mode = SeaMode.Drag
            }
            SeaMode.Drag -> Unit
        }
        val next = (collapsePx + delta).coerceIn(0f, maxCollapsePx)
        val used = next - collapsePx
        place(next)
        val distance = distance()
        dragFrom = min(dragFrom, max(0f, distance))
        if (distance >= lineSpan - 0.5f && distance - dragFrom >= min(slopPx, lineSpan - 0.5f)) commit(velocity)
        return used
    }

    /** 过线：改停靠端，带着当前速度走完。 */
    private fun commit(velocity: Float) {
        val speed = velocity.coerceIn(-MaxPaperVelocity, MaxPaperVelocity)
        val t = dragAmount()
        val away = if (collapsed) -speed else speed
        val tDot = (if (lineSpan > 0f) away / lineSpan else 0f).coerceIn(-MaxFollowRate, MaxFollowRate)
        val base = basePose()
        val current = leg
        val baseVelocity = FloatArray(SeaCh.COUNT) { current?.velocity(it, legMs) ?: 0f }
        val from = base.copyOf().also { seaApplyDrag(it, collapsed, t) }
        val fromVelocity = seaDragVelocity(base, baseVelocity, collapsed, t, tDot)

        collapsed = !collapsed
        if (!collapsed) searchLocked = true
        onCommit()
        if (reducedMotion) {
            val left = abs(end - collapsePx)
            snap()
            room = left
            return
        }
        leg = SeaLeg(from, fromVelocity, collapsed)
        legMs = 0f
        mode = SeaMode.Auto
        room = abs(end - collapsePx)
        dragFrom = 0f
        paper = SeaTrack(collapsePx, end, speed, SeaSprings.Paper, threshold = 0.5f)
        paperMs = 0f
        drive()
    }

    /** 松手：没过线就带着手指速度弹回停靠端。 */
    fun release(velocity: Float) {
        if (mode != SeaMode.Drag) return
        swallowFling = true
        if (reducedMotion || (abs(collapsePx - end) < 0.5f && leg == null)) {
            snap()
            return
        }
        mode = SeaMode.Bounce
        paper = SeaTrack(collapsePx, end, velocity.coerceIn(-MaxPaperVelocity, MaxPaperVelocity), SeaSprings.Bounce, threshold = 0.5f)
        paperMs = 0f
        drive()
    }

    /** 走一帧。返回是否还有东西在动。 */
    fun advance(dtMs: Float): Boolean {
        leg?.let {
            legMs += dtMs
            if (legMs >= it.endMs) leg = null
        }
        val track = paper
        if (track != null && (mode == SeaMode.Auto || mode == SeaMode.Bounce)) {
            paperMs += dtMs
            val value = track.value(paperMs)
            paperRaw = value
            collapsePx = value.coerceIn(0f, maxCollapsePx)
            if (paperMs >= track.endMs) {
                paper = null
                mode = SeaMode.Rest
                room = 0f
                dragFrom = 0f
                place(end)
            }
        }
        return paper != null || leg != null
    }

    private fun drive() {
        if (driver?.isActive == true) return
        driver = scope?.launch {
            val scale = coroutineContext[MotionDurationScale]?.scaleFactor ?: 1f
            if (scale == 0f) {
                snap()
                return@launch
            }
            var last = 0L
            var running = true
            while (running) {
                withFrameNanos { now ->
                    // 第一帧就推进一步，过线那一刻不停顿。
                    val dt = if (last == 0L) 16f else ((now - last) / 1_000_000f).coerceIn(0f, 64f)
                    last = now
                    running = advance(dt / scale)
                }
            }
        }
    }

    fun nestedScrollConnection(
        scope: CoroutineScope,
        density: Float,
        canPullToSearch: () -> Boolean,
        isListAtTop: () -> Boolean,
        onPullReadyHaptic: () -> Unit,
        onOpenSearch: () -> Unit,
    ): NestedScrollConnection = object : NestedScrollConnection {
        /** 手指事件用实测速度；惯性用这一帧的位移估。 */
        private fun velocityOf(delta: Float, source: NestedScrollSource) =
            if (source == NestedScrollSource.UserInput) -fingerVelocityY() else delta * 60f

        private fun push(delta: Float, source: NestedScrollSource) = drag(delta, velocityOf(delta, source))

        override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
            var remainingY = available.y
            var consumedY = 0f

            // 1. 先收回已经拉出的下拉搜索距离
            if (remainingY < 0f && source == NestedScrollSource.UserInput && rawPullDp > 0f) {
                pullJob?.cancel()
                val deltaDp = remainingY / density
                val nextPull = (rawPullDp + deltaDp).coerceAtLeast(0f)
                val usedPx = (nextPull - rawPullDp) * density
                rawPullDp = nextPull
                if (!pullSearchReady(pullSearchDampedDp(nextPull))) pullReadyHapticSent = false
                consumedY += usedPx
                remainingY -= usedPx
            }

            // 2. 上滑先给海景；下滑时只有海景正在跟手或正在展开，才抢在列表前面
            val seaFirst = remainingY < 0f ||
                (remainingY > 0f && (mode == SeaMode.Drag || (mode == SeaMode.Auto && !collapsed)))
            if (seaFirst) consumedY -= push(-remainingY, source)
            return Offset(0f, consumedY)
        }

        override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
            if (available.y <= 0f) return Offset.Zero
            var remainingY = available.y
            var consumedY = 0f

            // 1. 列表已滚到顶后，下滑放出海景
            if ((collapsed || collapsePx > 0f) && isListAtTop()) {
                val used = -push(-remainingY, source)
                consumedY += used
                remainingY -= used
            }

            // 2. 这次手势自动展开过海景：剩下的位移丢掉，松手再拉才进搜索
            if (searchLocked) return Offset(0f, available.y)

            // 3. 海景全开后继续手势下拉才接续进搜索（惯性不误触搜索）
            if (source == NestedScrollSource.UserInput && remainingY > 0f && !collapsed && collapsePx <= 0.5f && canPullToSearch()) {
                pullJob?.cancel()
                val deltaDp = remainingY / density
                val next = (rawPullDp + deltaDp).coerceAtMost(320f)
                rawPullDp = next
                if (pullSearchReady(pullSearchDampedDp(next)) && !pullReadyHapticSent) {
                    pullReadyHapticSent = true
                    onPullReadyHaptic()
                }
                consumedY += remainingY
            }
            return Offset(0f, consumedY)
        }

        override suspend fun onPreFling(available: Velocity): Velocity {
            if (rawPullDp > 0f) {
                val triggered = pullSearchReady(pullSearchDampedDp(rawPullDp))
                pullReadyHapticSent = false
                if (triggered) {
                    rawPullDp = 0f
                    onOpenSearch()
                } else {
                    val start = rawPullDp
                    if (motionOff()) {
                        rawPullDp = 0f
                    } else {
                        pullJob?.cancel()
                        pullJob = scope.launch {
                            androidx.compose.animation.core.animate(
                                start,
                                0f,
                                animationSpec = androidx.compose.animation.core.tween(200, easing = EaseOut),
                            ) { v, _ -> rawPullDp = v }
                        }
                    }
                }
                return available
            }
            release(-available.y)
            // 没过线就弹回，这次的惯性不再推列表和海景。
            return if (swallowFling) available else Velocity.Zero
        }

        override suspend fun onPostFling(consumed: Velocity, available: Velocity): Velocity {
            release(-available.y)
            return Velocity.Zero
        }
    }
}
