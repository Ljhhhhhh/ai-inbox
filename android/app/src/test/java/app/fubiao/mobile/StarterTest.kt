package app.fubiao.mobile

import org.junit.Assert.*
import org.junit.Test

class StarterTest {
    @Test fun newInstallSeesTheCardOnlyAfterTheFirstCapture() {
        val opened = Starter.opened("", freshInstall = true, hasRecords = false, everPaired = false)
        assertEquals(Starter.Welcomed, opened)
        assertFalse(Starter.visible(opened, shared = false, paired = false))
        val captured = Starter.captured(opened, others = false)
        assertTrue(Starter.visible(captured, shared = false, paired = false))
        // 之后再收、再打开都不改变结论。
        assertEquals(captured, Starter.captured(captured, others = true))
        assertEquals(captured, Starter.opened(captured, freshInstall = false, hasRecords = true, everPaired = true))
    }

    @Test fun upgradedOrUsedInstallsNeverSeeIt() {
        val used = listOf(
            Starter.opened("", freshInstall = false, hasRecords = false, everPaired = false),
            Starter.opened("", freshInstall = false, hasRecords = true, everPaired = false),
            Starter.opened("", freshInstall = true, hasRecords = true, everPaired = false),
            Starter.opened("", freshInstall = true, hasRecords = false, everPaired = true)
        )
        used.forEach { state ->
            assertEquals(Starter.Closed, state)
            assertFalse(Starter.visible(Starter.captured(state, others = false), shared = false, paired = false))
        }
        // 没看到欢迎页就先收了一条，也不算。
        assertEquals("", Starter.captured("", others = false))
    }

    @Test fun recordsSyncedFromTheServerMeanTheUserIsNotNew() {
        assertEquals(Starter.Closed, Starter.captured(Starter.Welcomed, others = true))
    }

    @Test fun closedStaysClosed() {
        assertEquals(Starter.Closed, Starter.opened(Starter.Closed, freshInstall = true, hasRecords = false, everPaired = false))
        assertEquals(Starter.Closed, Starter.captured(Starter.Closed, others = false))
        assertFalse(Starter.visible(Starter.Closed, shared = false, paired = false))
    }

    @Test fun cardLeavesOnceAllStepsAreDone() {
        assertTrue(Starter.visible(Starter.Active, shared = true, paired = false))
        assertTrue(Starter.visible(Starter.Active, shared = false, paired = true))
        assertFalse(Starter.visible(Starter.Active, shared = true, paired = true))
    }
}
