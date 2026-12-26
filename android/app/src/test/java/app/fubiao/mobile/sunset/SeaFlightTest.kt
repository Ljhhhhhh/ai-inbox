package app.fubiao.mobile.sunset

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.unit.Velocity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** 「海面待办落进列表」：两种停法、过线、折返、只有一份、几何不打架。 */
class SeaFlightTest {
    private val max = 203f
    private val line = max * SeaCommitFraction

    private fun sea(collapsed: Boolean = false, commits: IntArray = IntArray(1)) = SeaCollapseState(collapsed).apply {
        slopPx = 12f
        headlineFlies = true
        onCommit = { commits[0]++ }
        updateMaxCollapse(max)
    }

    private fun SeaCollapseState.run(ms: Float = 2000f, step: Float = 8f, each: () -> Unit = {}) {
        var t = 0f
        while (t < ms) {
            val moving = advance(step)
            each()
            if (!moving) break
            t += step
        }
    }

    /** 任一时刻恰好一处在露那条待办。 */
    private fun SeaCollapseState.assertOneCopy() {
        val copies = listOf(seaPlaced && seaWordsShown, active, rowWordsShown).count { it }
        assertEquals("collapsed=$collapsed mode=$mode leg=${leg != null}", 1, copies)
    }

    @Test fun restsOnlyExpandedOrCollapsed() {
        val expanded = sea()
        assertEquals(0f, expanded.collapsePx, 0f)
        assertFalse(expanded.rowPlaced)
        assertTrue(expanded.seaPlaced)
        expanded.assertOneCopy()
        val collapsed = sea(collapsed = true)
        assertEquals(max, collapsed.collapsePx, 0f)
        assertTrue(collapsed.rowPlaced)
        assertFalse(collapsed.seaPlaced)
        collapsed.assertOneCopy()
    }

    @Test fun releaseBeforeTheLineBouncesBack() {
        for (collapsed in listOf(false, true)) {
            val commits = IntArray(1)
            val s = sea(collapsed, commits)
            val sign = if (collapsed) -1f else 1f
            s.drag(sign * (line - 3f), 0f)
            s.assertOneCopy()
            assertEquals(SeaMode.Drag, s.mode)
            s.release(sign * 400f)
            s.run { s.assertOneCopy() }
            assertEquals(collapsed, s.collapsed)
            assertEquals(if (collapsed) max else 0f, s.collapsePx, 0f)
            assertTrue(s.idle)
            assertEquals(0, commits[0])
        }
    }

    @Test fun crossingTheLineFinishesWithoutReleaseAndBuzzesOnce() {
        for (collapsed in listOf(false, true)) {
            val commits = IntArray(1)
            val s = sea(collapsed, commits)
            val sign = if (collapsed) -1f else 1f
            repeat(5) { s.drag(sign * line / 5f, sign * 600f); s.assertOneCopy() }
            assertEquals(!collapsed, s.collapsed)
            assertEquals(SeaMode.Auto, s.mode)
            // 同一方向继续推不会再震，也不再过线。
            s.drag(sign * 10f, sign * 600f)
            s.run { s.assertOneCopy(); assertTrue(s.collapsePx in 0f..max) }
            assertTrue(s.idle)
            assertEquals(if (collapsed) 0f else max, s.collapsePx, 0f)
            assertEquals(1, commits[0])
        }
    }

    @Test fun reversingMidFlightTurnsBackFromWhereItIs() {
        val commits = IntArray(1)
        val s = sea(commits = commits)
        s.drag(line, 900f)
        repeat(5) { s.advance(8f) }
        val px = s.collapsePx
        val before = s.pose()
        assertTrue(px > line && px < max)
        // 反向拖：纸面从当前位置跟着手指走。
        s.drag(-4f, -300f)
        assertEquals(SeaMode.Drag, s.mode)
        assertEquals(px - 4f, s.collapsePx, 0.001f)
        assertTrue(s.collapsed)
        s.assertOneCopy()
        s.drag(-10f, -300f)
        assertFalse("离展开端已超过三分之一，反向拖够点按容差就折返", s.collapsed)
        assertEquals(2, commits[0])
        val after = s.pose()
        for (ch in intArrayOf(SeaCh.X, SeaCh.TITLE, SeaCh.TIME, SeaCh.Y, SeaCh.GAP)) {
            assertTrue("通道 $ch 折返时跳了 ${before[ch]} -> ${after[ch]}", abs(after[ch] - before[ch]) < 0.05f)
        }
        s.run { s.assertOneCopy() }
        assertEquals(0f, s.collapsePx, 0f)
    }

    @Test fun caughtNearTheEndStillNeedsAThirdToTurnBack() {
        val s = sea()
        s.drag(line, 900f)
        while (s.collapsePx < max - 5f) s.advance(4f)
        s.drag(-30f, -300f)
        assertTrue(s.collapsed)
        s.release(0f)
        s.run { s.assertOneCopy() }
        assertEquals(max, s.collapsePx, 0f)
    }

    @Test fun extraTravelWhileFinishingGoesToTheListAfterTheRest() {
        val s = sea()
        assertEquals(line, s.drag(line, 900f), 0.001f)
        val left = max - s.collapsePx
        assertEquals(100f, s.drag(100f, 900f), 0.001f)
        assertEquals(left - 100f, s.drag(100f, 900f), 0.001f)
        assertEquals(0f, s.drag(50f, 900f), 0.001f)
        s.run()
        assertEquals(0f, s.drag(50f, 900f), 0.001f)
    }

    @Test fun heightChangeAndSnapKeepTheRestingSide() {
        val s = sea(collapsed = true)
        s.updateMaxCollapse(118f)
        assertEquals(118f, s.collapsePx, 0f)
        s.updateMaxCollapse(203f)
        assertEquals(203f, s.collapsePx, 0f)
        s.drag(-line, -900f)
        s.advance(8f)
        s.snap()
        assertFalse(s.collapsed)
        assertTrue(s.idle)
        assertEquals(0f, s.collapsePx, 0f)
        s.assertOneCopy()
    }

    @Test fun withoutAnimationsItJumpsAndStillShowsOneCopy() {
        for (collapsed in listOf(false, true)) {
            val s = sea(collapsed).apply { reducedMotion = true }
            val sign = if (collapsed) -1f else 1f
            s.drag(sign * 20f, 0f)
            s.assertOneCopy()
            s.drag(sign * line, 0f)
            assertEquals(!collapsed, s.collapsed)
            assertTrue(s.idle)
            assertEquals(if (collapsed) 0f else max, s.collapsePx, 0f)
            s.assertOneCopy()
        }
    }

    @Test fun withoutAnimationsTheRestOfTheSwipeDoesNotScrollTheList() {
        val s = sea().apply { reducedMotion = true }
        s.gestureStart()
        s.drag(line, 0f)
        val left = max - line
        assertEquals(100f, s.drag(100f, 0f), 0.001f)
        assertEquals(left - 100f, s.drag(100f, 0f), 0.001f)
        assertEquals(0f, s.drag(100f, 0f), 0.001f)
        // 新的一次手势从头算。
        val next = sea().apply { reducedMotion = true }
        next.drag(line, 0f)
        next.gestureStart()
        assertEquals(0f, next.drag(50f, 0f), 0.001f)
    }

    @Test fun otherTabsKeepTheSeaTextAndJustFadeIt() {
        val s = sea().apply { tabFlies = false }
        s.drag(line, 900f)
        assertFalse(s.active)
        assertTrue(s.seaWordsShown)
    }

    @Test fun pullingFurtherAfterAutoExpandDoesNotOpenSearch() = runBlocking {
        val s = sea(collapsed = true)
        val nested = s.nestedScrollConnection(CoroutineScope(Dispatchers.Unconfined), 1f, { true }, { true }, {}, {})
        fun pull(dy: Float) = nested.onPostScroll(Offset.Zero, Offset(0f, dy), NestedScrollSource.UserInput)
        s.gestureStart()
        repeat(8) { pull(10f) }
        assertFalse(s.collapsed)
        repeat(100) { s.advance(8f); nested.onPreScroll(Offset(0f, 8f), NestedScrollSource.UserInput); pull(8f) }
        assertTrue(s.idle)
        pull(200f)
        assertEquals(0f, s.rawPullDp, 0f)
        // 松手再拉一次才进搜索。
        s.gestureStart()
        pull(200f)
        assertEquals(200f, s.rawPullDp, 0f)
    }

    @Test fun releaseBeforeTheLineSwallowsTheFling() = runBlocking {
        val s = sea()
        val nested = s.nestedScrollConnection(CoroutineScope(Dispatchers.Unconfined), 1f, { true }, { true }, {}, {})
        s.gestureStart()
        nested.onPreScroll(Offset(0f, -30f), NestedScrollSource.UserInput)
        val fling = Velocity(0f, -3000f)
        assertEquals(fling, nested.onPreFling(fling))
        s.run()
        assertEquals(0f, s.collapsePx, 0f)
        // 过了线的惯性留给列表。
        s.gestureStart()
        nested.onPreScroll(Offset(0f, -line), NestedScrollSource.UserInput)
        assertEquals(Velocity.Zero, nested.onPreFling(fling))
    }

    @Test fun legsEndOnTheRestingPoseAndKeepVelocity() {
        val zero = FloatArray(SeaCh.COUNT)
        for (collapsing in listOf(true, false)) {
            val from = seaRestPose(!collapsing)
            val leg = SeaLeg(from, zero, collapsing)
            val rest = seaRestPose(collapsing)
            val end = leg.pose(leg.endMs + 1f)
            for (ch in 0 until SeaCh.COUNT) assertEquals("通道 $ch", rest[ch], end[ch], 0.002f)
        }
        val velocity = FloatArray(SeaCh.COUNT).also { it[SeaCh.X] = 4f }
        val leg = SeaLeg(seaRestPose(false).also { it[SeaCh.X] = 0.4f }, velocity, true)
        assertEquals(0.4f, leg.value(SeaCh.X, 0f), 0.001f)
        assertEquals(4f, leg.velocity(SeaCh.X, 0f), 0.05f)
    }

    @Test fun landingSquashesTheCardAndDipsThreeRows() {
        val leg = SeaLeg(seaRestPose(false), FloatArray(SeaCh.COUNT), true)
        assertTrue("落定时刻 ${leg.landMs}", leg.landMs in 120f..400f)
        var squash = 1f
        val dips = FloatArray(4)
        var ms = 0f
        while (ms < leg.endMs) {
            squash = min(squash, leg.squash(ms))
            for (i in dips.indices) dips[i] = max(dips[i], leg.rowDip(i, ms))
            ms += 2f
        }
        assertEquals(0.985f, squash, 0.001f)
        assertEquals(3.6f, dips[0], 0.05f)
        assertEquals(2.8f, dips[1], 0.05f)
        assertEquals(2.0f, dips[2], 0.05f)
        assertEquals(0f, dips[3], 0f)
        // 逐行晚一点让位。
        assertTrue(leg.value(SeaCh.GAP + 4, 90f) < leg.value(SeaCh.GAP, 90f))
    }

    // ---- 几何：按 347×754 dp 的实际排版给框，整条时间线逐帧检查。dp = 1。 ----

    private fun input(collapsePx: Float, seaLines: Int, rowTitleWidth: Float, seaTitleWidth: Float): SeaFlightInput {
        val parallax = -collapsePx * 0.16f
        return SeaFlightInput(
            screenWidth = 347f,
            dp = 1f,
            seaTime = SeaBox(20f, 112f + parallax, 116f, 48f, 41f),
            seaTitle = SeaBox(20f, 160f + parallax, seaTitleWidth, 24f * seaLines, 18f),
            rowTop = 291f - collapsePx + 50f + 2f,
            rowHeight = 68f,
            rowTitle = SeaBox(76f, 11f, rowTitleWidth, 23f, 17f),
            rowTime = SeaBox(294f, 13f, 33f, 18f, 13f),
            rowTileCenterX = 42f,
            rowTileCenterY = 33f,
        )
    }

    private data class Ink(val left: Float, val top: Float, val right: Float, val bottom: Float) {
        fun overlaps(other: Ink) = left < other.right && other.left < right && top < other.bottom && other.top < bottom
        fun inside(f: SeaFlightFrame) = left >= f.cardLeft && right <= f.cardRight && top >= f.cardTop && bottom <= f.cardBottom
    }

    private fun check(where: String, input: SeaFlightInput, pose: FloatArray, shrink: Float, seaLines: Int) {
        val f = seaFlightFrame(input, pose, shrink)
        // 数字 48 sp 的墨迹约在基线上方 35；中文 17 sp 约上 14、下 2，多行按行距往下加。
        val time = Ink(f.timeX, f.timeBaseline - 35f * f.timeScale, f.timeX + 116f * f.timeScale, f.timeBaseline)
        val lines = if (f.titleBlend >= 1f) 1 else seaLines
        val width = if (f.titleBlend <= 0f) input.seaTitle.width * f.titleScale
        else max(input.rowTitle.width * f.titleScale / SeaTitleRatio, if (f.titleBlend < 1f) input.seaTitle.width * f.titleScale else 0f)
        val title = Ink(f.titleX, f.titleBaseline - 14f * f.titleScale, f.titleX + width, f.titleBaseline + (2f + 24f * (lines - 1)) * f.titleScale)
        assertFalse("$where 时间压住标题 $time $title", time.overlaps(title))
        assertTrue("$where 时间探出行卡 $time $f", time.inside(f))
        assertTrue("$where 标题探出行卡 $title $f", title.inside(f))
        val alpha = (pose[SeaCh.BADGE] * 1.5f).coerceIn(0f, 1f) * f.tileGate
        if (alpha > 0.05f) {
            val half = 22f * (0.7f + 0.3f * pose[SeaCh.BADGE])
            val tile = Ink(f.tileCenterX - half, f.tileCenterY - half, f.tileCenterX + half, f.tileCenterY + half)
            assertFalse("$where 底板压住标题 $tile $title", tile.overlaps(title))
            assertFalse("$where 底板压住时间 $tile $time", tile.overlaps(time))
        }
    }

    @Test fun framesStartOnTheSeaAndEndOnTheRow() {
        val start = seaFlightFrame(input(0f, 1, 190f, 150f), seaRestPose(false))
        assertEquals(20f, start.timeX, 0.001f)
        assertEquals(112f + 41f, start.timeBaseline, 0.001f)
        assertEquals(160f + 18f, start.titleBaseline, 0.001f)
        assertEquals(1f, start.timeScale, 0.001f)
        assertEquals(0f, start.titleBlend, 0f)
        val end = seaFlightFrame(input(max, 1, 190f, 150f), seaRestPose(true))
        val rowTop = 291f - max + 52f
        assertEquals(rowTop, end.cardTop, 0.001f)
        assertEquals(rowTop + 68f, end.cardBottom, 0.001f)
        assertEquals(294f, end.timeX, 0.001f)
        assertEquals(rowTop + 26f, end.timeBaseline, 0.001f)
        assertEquals(76f, end.titleX, 0.001f)
        assertEquals(rowTop + 28f, end.titleBaseline, 0.001f)
        assertEquals(1f, end.titleBlend, 0f)
        assertEquals(1f, end.tileGate, 0f)
    }

    @Test fun nothingOverlapsOrLeavesTheCardOnTheWay() {
        for (seaLines in 1..2) for (rowWidth in listOf(128f, 208f)) for (speed in listOf(0f, 900f, 4000f)) {
            val seaWidth = 170f
            for (collapsed in listOf(false, true)) {
                val s = sea(collapsed)
                val sign = if (collapsed) -1f else 1f
                var where = "lines=$seaLines row=$rowWidth v=$speed from=$collapsed"
                fun frame(label: String) {
                    val pose = s.pose()
                    val shrink = s.leg?.shrink(s.legMs) ?: 0f
                    check("$where $label px=${s.collapsePx}", input(s.collapsePx, seaLines, rowWidth, seaWidth), pose, shrink, seaLines)
                }
                // 跟手
                var moved = 0f
                while (moved < line - 1f) {
                    s.drag(sign * 4f, sign * speed)
                    moved += 4f
                    if (!collapsed) frame("跟手")
                }
                s.drag(sign * 4f, sign * speed)
                assertEquals(!collapsed, s.collapsed)
                var ms = 0
                s.run(step = 4f) {
                    ms += 4
                    // 回海面时卡会提前淡掉，淡掉后文字直接画在海面上，不再要求在卡内。
                    val gone = collapsed && s.pose()[SeaCh.CARD] < 0.5f
                    if (!collapsed) frame("飞行 $ms") else if (!gone && ms < 80) frame("回程 $ms")
                }
            }
        }
    }

    @Test fun rowsMakeRoomWithoutChangingHeights() {
        assertEquals(68f, seaRowShift(68f, 0f, 0f), 0f)
        assertEquals(0f, seaRowShift(68f, 1f, 0f), 0f)
        assertEquals(34f, seaRowShift(68f, 0.5f, 0f), 0f)
        // 列表自己滚过的量不重复扣，滚过一整行后不再平移。
        assertEquals(48f, seaRowShift(68f, 0f, 20f), 0f)
        assertEquals(0f, seaRowShift(68f, 0f, 90f), 0f)
        assertEquals(0f, seaClipTop(188f, 0f, 68f), 0f)
        assertEquals(188f, seaClipTop(188f, 34f, 68f), 0f)
        assertEquals(188f, seaClipTop(188f, 500f, 68f), 0f)
    }
}
