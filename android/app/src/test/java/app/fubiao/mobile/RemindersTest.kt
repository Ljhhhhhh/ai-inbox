package app.fubiao.mobile

import org.json.JSONObject
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RemindersTest {
    private val at = "2040-01-01T07:00:00Z"
    private fun record(state: String, time: String = at) =
        JSONObject().put("type", "task").put("reminder_state", state).put("remind_at", time)

    @Test fun shownNotificationStaysWhilePlanIsUnchanged() {
        assertFalse(Reminders.outdated(at, record("scheduled")))
    }

    @Test fun shownNotificationIsWithdrawnOnceHandledElsewhere() {
        assertTrue(Reminders.outdated(at, record("completed", "")))
        assertTrue(Reminders.outdated(at, record("cancelled", "")))
        assertTrue(Reminders.outdated(at, record("scheduled", "2040-01-01T08:00:00Z")))
        assertTrue(Reminders.outdated(at, null))
    }
}
