package app.fubiao.mobile.sunset

import app.fubiao.mobile.json
import app.fubiao.mobile.str
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import java.time.Instant

class SunsetTaskRestoreTest {
    private val now = Instant.parse("2026-12-25T02:24:00Z")
    private val at = "2026-12-25T08:30:00Z"
    private fun task() = json("id" to "task-history", "type" to "task", "reminder_state" to "unscheduled")
    private fun schedule(task: org.json.JSONObject) =
        buildTaskChange(task, TaskChange.Confirm, time = at, zone = "Asia/Shanghai", now = now)

    @Test fun undoFirstScheduleRemovesHistoryThatWasAbsent() {
        val changed = schedule(task())
        assertEquals(1, changed.next.getJSONArray("reminder_history").length())
        val restored = buildTaskRestore(changed.next, requireNotNull(changed.undoPayload), changed.undo).restored
        assertEquals("unscheduled", restored.str("reminder_state"))
        assertFalse(restored.has("reminder_history"))
    }

    @Test fun undoKeepsPreviousHistoryIncludingAnEarlierSchedule() {
        val prior = JSONArray()
            .put(json("action" to "confirmed", "remind_at" to "2026-12-24T08:30:00Z"))
            .put(json("action" to "unscheduled", "at" to "2026-12-24T02:30:00Z"))
        val scheduled = schedule(task().put("reminder_history", prior))
        val restored = buildTaskRestore(scheduled.next, requireNotNull(scheduled.undoPayload), scheduled.undo).restored
        val history = restored.getJSONArray("reminder_history")
        assertEquals(prior.length(), history.length())
        for (i in 0 until prior.length()) assertEquals(prior.getJSONObject(i).toString(), history.getJSONObject(i).toString())

        val completed = buildTaskChange(scheduled.next, TaskChange.Complete, now = now.plusSeconds(60))
        val undoComplete = buildTaskRestore(completed.next, requireNotNull(completed.undoPayload), completed.undo).restored
        val retained = undoComplete.getJSONArray("reminder_history")
        assertEquals("scheduled", undoComplete.str("reminder_state"))
        assertEquals(at, undoComplete.str("remind_at"))
        assertEquals(prior.length() + 1, retained.length())
        for (i in 0 until retained.length()) {
            assertEquals(scheduled.next.getJSONArray("reminder_history").getJSONObject(i).toString(), retained.getJSONObject(i).toString())
        }
    }
}
