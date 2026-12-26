package app.fubiao.mobile

import android.app.NotificationManager
import android.content.Intent
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.temporal.ChronoUnit

/**
 * Isolated real-server regression tests for reminder 409 conflicts,
 * alarm cancellation/rescheduling, draft preservation, offline ringing,
 * process kill / BOOT_COMPLETED, and server delete / invalid_state.
 */
class ReminderConflictValidationTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val arguments = InstrumentationRegistry.getArguments()
    private val store = Store.of(context)
    private val http = OkHttpClient()
    private val jsonType = "application/json; charset=utf-8".toMediaType()

    private fun macToken(): String = checkNotNull(arguments.getString("mac_token")) { "Missing mac_token arg" }
    private fun baseUrl(): String = checkNotNull(arguments.getString("base")) { "Missing base arg" }

    private fun macCall(method: String, path: String, body: JSONObject? = null): JSONObject {
        val builder = Request.Builder()
            .url("${baseUrl()}/v1$path")
            .header("Authorization", "Bearer ${macToken()}")
        if (method in listOf("POST", "PUT", "PATCH", "DELETE")) {
            builder.header("Idempotency-Key", uuid())
        }
        val reqBody = body?.toString()?.toRequestBody(jsonType)
            ?: if (method in listOf("POST", "PUT", "PATCH")) "{}".toRequestBody(jsonType) else null
        http.newCall(builder.method(method, reqBody).build()).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            check(resp.isSuccessful) { "Mac $method $path failed HTTP ${resp.code}: $raw" }
            return runCatching { JSONObject(raw) }.getOrDefault(JSONObject())
        }
    }

    private fun futureIso(seconds: Long): String =
        Instant.now().plusSeconds(seconds).truncatedTo(ChronoUnit.SECONDS).toString()

    private fun createConfirmedTask(title: String, initialOffsetSec: Long = 600): String = runBlocking {
        val network = Network(context)
        val record = Capture.record(title, title, "", false, Kind.task)
        val id = record.str("id")
        store.capture(record)
        assertTrue(network.sync(manual = true))
        val synced = checkNotNull(store.record(id))
        Reminders.update(context, synced, "confirmed", futureIso(initialOffsetSec))
        assertTrue(network.sync(manual = true))
        assertTrue(checkNotNull(store.record(id)).active())
        id
    }

    @Test fun pairIsolatedServer() = runBlocking {
        Network(context).pair(baseUrl(), checkNotNull(arguments.getString("pairing_code")))
        assertTrue(Network(context).paired)
    }

    @Test fun offlineRescheduleRejectedByServerCompletedCancelsAlarmAndKeepsDraft() = runBlocking {
        val network = Network(context)
        val id = createConfirmedTask("冲突测试-完成", 600)
        val offlineTime = futureIso(4200)
        Reminders.update(context, checkNotNull(store.record(id)), "rescheduled", offlineTime)
        assertTrue(store.get("alarm:$id").startsWith("$offlineTime:"))
        assertTrue(id in store.get("alarms").split(':'))

        // Mac marks task completed while phone is offline.
        macCall("POST", "/items/$id/task-status", json("status" to "done"))

        // Phone reconnects and syncs once.
        assertTrue(network.sync(manual = true))
        val after = checkNotNull(store.record(id))
        assertEquals("completed", after.str("reminder_state"))
        assertFalse(after.active())
        assertEquals("", store.get("alarm:$id"))
        assertFalse(id in store.get("alarms").split(':'))
        assertTrue(store.pending().none { it.target == id && it.kind in listOf("reminder", "task") })

        // Offline reschedule draft is preserved in conflict without resurrecting task.
        val conflict = checkNotNull(store.conflict(id))
        assertEquals("reminder", conflict.str("conflict_kind"))
        assertEquals("rescheduled", conflict.str("draft_action"))
        assertEquals(offlineTime, conflict.str("draft_remind_at"))

        // Repeat sync & BOOT_COMPLETED must keep alarm cancelled and task completed.
        assertTrue(network.sync(manual = true))
        ReminderReceiver().onReceive(context, Intent(Intent.ACTION_BOOT_COMPLETED))
        assertEquals("", store.get("alarm:$id"))
        assertEquals("done", macCall("GET", "/items/$id").getJSONObject("task").str("status"))

        // Stale fire broadcast for offlineTime must NOT post a notification.
        Reminders.fire(context, id, offlineTime)
        assertFalse(store.delivered(id, offlineTime))

        // User explicitly chooses to reopen and adopt local draft -> uses new op ID & current version.
        store.resolveConflict(id, keepLocal = true)
        Reminders.refresh(context)
        assertTrue(network.sync(manual = true))
        assertNull(store.conflict(id))
        val reopened = checkNotNull(store.record(id))
        assertEquals("scheduled", reopened.str("reminder_state"))
        assertEquals(offlineTime, reopened.str("remind_at"))
        val remote = macCall("GET", "/items/$id")
        assertEquals("open", remote.getJSONObject("task").str("status"))
        assertEquals(offlineTime, remote.getJSONObject("task").getJSONObject("reminder").str("remind_at"))

        // Cleanup so subsequent tests see clean dumpsys alarm.
        macCall("POST", "/items/$id/task-status", json("status" to "done"))
        assertTrue(network.sync(manual = true))
    }

    @Test fun offlineRescheduleRejectedByServerCancelledCancelsAlarmAndAdoptsDraft() = runBlocking {
        val network = Network(context)
        val id = createConfirmedTask("冲突测试-取消提醒", 600)
        val offlineTime = futureIso(4200)
        Reminders.update(context, checkNotNull(store.record(id)), "rescheduled", offlineTime)
        val serverVersion = macCall("GET", "/items/$id").getJSONObject("task").getJSONObject("reminder").getLong("version")

        // Mac cancels reminder while phone is offline.
        macCall("DELETE", "/items/$id/reminder?base_version=$serverVersion")

        assertTrue(network.sync(manual = true))
        val after = checkNotNull(store.record(id))
        assertEquals("unscheduled", after.str("reminder_state"))
        assertFalse(after.active())
        assertEquals("", store.get("alarm:$id"))
        assertFalse(id in store.get("alarms").split(':'))
        val conflict = checkNotNull(store.conflict(id))
        assertEquals("reminder", conflict.str("conflict_kind"))
        assertEquals(offlineTime, conflict.str("draft_remind_at"))

        // User chooses to adopt local draft -> submits with new op ID & bumped base_version.
        store.resolveConflict(id, keepLocal = true)
        Reminders.refresh(context)
        assertTrue(network.sync(manual = true))
        assertNull(store.conflict(id))
        assertEquals(offlineTime, macCall("GET", "/items/$id").getJSONObject("task").getJSONObject("reminder").str("remind_at"))

        // Cleanup alarm.
        macCall("POST", "/items/$id/task-status", json("status" to "done"))
        assertTrue(network.sync(manual = true))
    }

    @Test fun offlineRescheduleRejectedByServerRescheduleSwitchesAlarmAndDeliversNotification() = runBlocking {
        val network = Network(context)
        val id = createConfirmedTask("冲突测试-改期到另一时间", 600)
        val offlineTime = futureIso(4200)
        Reminders.update(context, checkNotNull(store.record(id)), "rescheduled", offlineTime)

        val serverVersion = macCall("GET", "/items/$id").getJSONObject("task").getJSONObject("reminder").getLong("version")
        val macTime = futureIso(6)
        macCall("PUT", "/items/$id/reminder", json(
            "base_version" to serverVersion,
            "remind_at" to macTime,
            "timezone" to checkNotNull(store.record(id)).str("timezone")
        ))

        assertTrue(network.sync(manual = true))
        val after = checkNotNull(store.record(id))
        assertEquals("scheduled", after.str("reminder_state"))
        assertEquals(macTime, after.str("remind_at"))
        assertTrue("Expected alarm switched to $macTime, got ${store.get("alarm:$id")}",
            store.get("alarm:$id").startsWith("$macTime:"))
        val conflict = checkNotNull(store.conflict(id))
        assertEquals(offlineTime, conflict.str("draft_remind_at"))

        // BOOT_COMPLETED keeps server time.
        ReminderReceiver().onReceive(context, Intent(Intent.ACTION_BOOT_COMPLETED))
        assertTrue(store.get("alarm:$id").startsWith("$macTime:"))

        // Wait for macTime to arrive and verify notification fires for macTime (not offlineTime).
        val nm = context.getSystemService(NotificationManager::class.java)
        val deadline = System.currentTimeMillis() + 25_000
        while (System.currentTimeMillis() < deadline) {
            val active = nm.activeNotifications.any { it.tag == id && it.id == 10 }
            if (active && store.delivered(id, macTime)) break
            delay(250)
        }
        assertTrue("Expected real notification delivered for server time $macTime",
            store.delivered(id, macTime) && nm.activeNotifications.any { it.tag == id && it.id == 10 })

        // User chooses server version -> conflict cleared.
        store.resolveConflict(id, keepLocal = false)
        assertNull(store.conflict(id))
        nm.cancel(id, 10)
        macCall("POST", "/items/$id/task-status", json("status" to "done"))
        assertTrue(network.sync(manual = true))
    }

    @Test fun offlinePendingRescheduleStillRingsOffline() = runBlocking {
        val id = createConfirmedTask("离线未拒绝照常响", 600)
        val offlineTime = futureIso(6)
        Reminders.update(context, checkNotNull(store.record(id)), "rescheduled", offlineTime)
        assertTrue(store.get("alarm:$id").startsWith("$offlineTime:"))
        assertTrue(id in store.get("alarms").split(':'))

        // BOOT_COMPLETED while still offline preserves offlineTime alarm.
        ReminderReceiver().onReceive(context, Intent(Intent.ACTION_BOOT_COMPLETED))
        assertTrue(store.get("alarm:$id").startsWith("$offlineTime:"))

        // Wait for AlarmManager to fire offlineTime and post notification while still unsynced!
        val nm = context.getSystemService(NotificationManager::class.java)
        val deadline = System.currentTimeMillis() + 25_000
        while (System.currentTimeMillis() < deadline) {
            if (store.delivered(id, offlineTime) && nm.activeNotifications.any { it.tag == id && it.id == 10 }) break
            delay(250)
        }
        assertTrue("Offline unrejected reschedule must still fire notification",
            store.delivered(id, offlineTime) && nm.activeNotifications.any { it.tag == id && it.id == 10 })
        nm.cancel(id, 10)
        macCall("POST", "/items/$id/task-status", json("status" to "done"))
        assertTrue(Network(context).sync(manual = true))
    }

    @Test fun relatedCasesOfflineCancelTypeChangeAndDelete() = runBlocking {
        val network = Network(context)

        // 1. Offline cancel reminder rejected by Mac reschedule -> alarm switches to Mac time.
        val cancelId = createConfirmedTask("同类-离线取消被改期拒绝", 600)
        Reminders.update(context, checkNotNull(store.record(cancelId)), "unscheduled")
        assertEquals("", store.get("alarm:$cancelId"))
        val v1 = macCall("GET", "/items/$cancelId").getJSONObject("task").getJSONObject("reminder").getLong("version")
        val macTime = futureIso(3600)
        macCall("PUT", "/items/$cancelId/reminder", json(
            "base_version" to v1, "remind_at" to macTime, "timezone" to checkNotNull(store.record(cancelId)).str("timezone")
        ))
        assertTrue(network.sync(manual = true))
        assertEquals("scheduled", checkNotNull(store.record(cancelId)).str("reminder_state"))
        assertEquals(macTime, checkNotNull(store.record(cancelId)).str("remind_at"))
        assertTrue(store.get("alarm:$cancelId").startsWith("$macTime:"))
        assertEquals("unscheduled", checkNotNull(store.conflict(cancelId)).str("draft_action"))
        store.resolveConflict(cancelId, keepLocal = true)
        Reminders.refresh(context)
        assertTrue(network.sync(manual = true))
        assertEquals("cancelled", macCall("GET", "/items/$cancelId").getJSONObject("task").getJSONObject("reminder").str("status"))
        assertEquals("", store.get("alarm:$cancelId"))

        // 2. Offline complete rejected with 409 invalid_state because Mac changed type to note.
        val typeId = createConfirmedTask("同类-离线完成被改类型拒绝", 600)
        val itemVer = macCall("GET", "/items/$typeId").getLong("version")
        Reminders.update(context, checkNotNull(store.record(typeId)), "completed")
        macCall("PATCH", "/items/$typeId", json("base_version" to itemVer, "type" to "note"))
        assertTrue(network.sync(manual = true))
        assertEquals("note", checkNotNull(store.record(typeId)).str("type"))
        assertEquals("", store.get("alarm:$typeId"))
        assertTrue(store.pending().none { it.target == typeId && it.kind == "task" })
        store.resolveConflict(typeId, keepLocal = false)

        // 3. Offline reschedule while Mac deletes item -> 410 item_deleted immediately cancels alarm.
        val delId = createConfirmedTask("同类-条目在Mac被删除", 600)
        Reminders.update(context, checkNotNull(store.record(delId)), "rescheduled", futureIso(3600))
        assertTrue(idInAlarms(delId))
        macCall("DELETE", "/items/$delId?remove_external_copies=false")
        assertTrue(network.sync(manual = true))
        assertNull(store.record(delId))
        assertFalse(idInAlarms(delId))
        assertEquals("", store.get("alarm:$delId"))
    }

    @Test fun phaseOneStageCompletedConflictForKillCheck() = runBlocking {
        val network = Network(context)
        val id = createConfirmedTask("杀进程重启后校验", 600)
        val offlineTime = futureIso(4200)
        Reminders.update(context, checkNotNull(store.record(id)), "rescheduled", offlineTime)
        macCall("POST", "/items/$id/task-status", json("status" to "done"))
        assertTrue(network.sync(manual = true))
        assertEquals("completed", checkNotNull(store.record(id)).str("reminder_state"))
        assertEquals("", store.get("alarm:$id"))
        store.set("qa_conflict_kill_id", id)
        store.set("qa_conflict_kill_time", offlineTime)
    }

    @Test fun phaseTwoVerifyAfterKillAndReboot() = runBlocking {
        val network = Network(context)
        val id = store.get("qa_conflict_kill_id")
        val offlineTime = store.get("qa_conflict_kill_time")
        assertTrue(id.isNotBlank() && offlineTime.isNotBlank())
        assertEquals("completed", checkNotNull(store.record(id)).str("reminder_state"))
        assertEquals(offlineTime, checkNotNull(store.conflict(id)).str("draft_remind_at"))
        ReminderReceiver().onReceive(context, Intent(Intent.ACTION_BOOT_COMPLETED))
        assertTrue(network.sync(manual = true))
        assertEquals("", store.get("alarm:$id"))
        assertFalse(idInAlarms(id))
        assertEquals("done", macCall("GET", "/items/$id").getJSONObject("task").str("status"))
    }

    private fun idInAlarms(id: String): Boolean = id in store.get("alarms").split(':')
}
