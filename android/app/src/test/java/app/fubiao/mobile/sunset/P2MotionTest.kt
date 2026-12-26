package app.fubiao.mobile.sunset

import androidx.compose.ui.geometry.Offset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class P2MotionTest {
    @Test fun tideMotionTimingsMatchSpec() {
        assertEquals(1400, TideMotion.BoatEnterMs)
        assertEquals(-14f, TideMotion.BoatStartOffsetDp, 0.001f)
        assertEquals(120, TideMotion.PressTintMs)
        assertEquals(320, TideMotion.VoicePanelInMs)
        assertEquals(280, TideMotion.VoicePanelOutMs)
        assertEquals(620, TideMotion.FlyTotalMs)
        assertEquals(230, TideMotion.FlyLiftEndMs)
        assertEquals(530, TideMotion.FlyGlideEndMs)
        assertEquals(300, TideMotion.FlyRowsShiftStartMs)
        assertEquals(260, TideMotion.FlyRowsShiftDurationMs)
        assertEquals(560, TideMotion.CompleteTotalMs)
        assertEquals(230, TideMotion.CompleteOldOutMs)
        assertEquals(220, TideMotion.CompleteNewInDelayMs)
        assertEquals(340, TideMotion.CompleteNewInDurationMs)
        assertEquals(240, TideMotion.CompleteCheckStrokeMs)
        assertEquals(900, TideMotion.SunSetMs)
        assertEquals(26f, TideMotion.SunDropMaxDp, 0.001f)
        assertEquals(460, TideMotion.UndoSunRiseMs)
        assertEquals(320, TideMotion.SeaHeightMs)
        assertEquals(320, TideMotion.SheetInMs)
        assertEquals(260, TideMotion.SheetOutMs)
        assertEquals(210, TideMotion.ReceiptInMs)
        assertEquals(260, TideMotion.ReceiptOutMs)
    }

    @Test fun flyDotFollowsLiftGlideAndSettlePhases() {
        val start = Offset(300f, 680f)
        val target = Offset(42f, 340f)
        val lift = 48f

        val at0 = flyDotFrameAt(0f, start, target, lift)
        assertEquals(start.x, at0.center.x, 0.1f)
        assertEquals(start.y, at0.center.y, 0.1f)
        assertEquals(1f, at0.scale, 0.001f)
        assertEquals(1f, at0.alpha, 0.001f)

        val at230 = flyDotFrameAt(230f, start, target, lift)
        assertTrue("前 230 ms 应向上抬升", at230.center.y < start.y)
        assertEquals(0.82f, at230.scale, 0.01f)
        assertEquals(1f, at230.alpha, 0.001f)

        val at530 = flyDotFrameAt(530f, start, target, lift)
        assertEquals(target.x, at530.center.x, 0.5f)
        assertEquals(target.y, at530.center.y, 0.5f)
        assertEquals(1.05f, at530.scale, 0.01f)
        assertEquals(1f, at530.alpha, 0.001f)

        val at620 = flyDotFrameAt(620f, start, target, lift)
        assertEquals(target.x, at620.center.x, 0.5f)
        assertEquals(target.y, at620.center.y, 0.5f)
        assertEquals(1.0f, at620.scale, 0.01f)
        assertEquals(0f, at620.alpha, 0.001f)
    }
}
