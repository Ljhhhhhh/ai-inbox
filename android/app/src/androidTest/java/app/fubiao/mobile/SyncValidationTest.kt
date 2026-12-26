package app.fubiao.mobile

import android.content.Intent
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

/** Uses the already paired Android emulator against the isolated synthetic V1 service. */
class SyncValidationTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val store = Store.of(context)

    @Test fun phaseOneCaptureAndSync() {
        val network = Network(context)
        assertTrue("Pair the isolated Android emulator before running this test.", network.paired)
        val suffix = uuid().take(12)
        val original = "前缀\u0000后缀 $suffix"
        val title = "Android SYNC-01 $suffix"
        val share = Intent(Intent.ACTION_SEND).apply {
            setClass(context, MainActivity::class.java)
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, original)
            putExtra(Intent.EXTRA_SUBJECT, title)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val activity = instrumentation.startActivitySync(share)
        val nul = awaitRecord(title)
        assertEquals(original, nul.str("original_text"))
        store.set("qa_sync01_nul_id", nul.str("id"))

        val tooLongTitle = "X".repeat(501)
        val invalid = Capture.record("Valid original text $suffix", tooLongTitle, "", false, Kind.note)
        val good = Capture.record("Valid next queued item $suffix", "Android SYNC-01 next $suffix", "", false, Kind.note)
        store.capture(invalid)
        store.capture(good)
        store.set("qa_sync01_invalid_id", invalid.str("id"))
        store.set("qa_sync01_good_id", good.str("id"))
        runBlocking { assertTrue(network.sync(manual = true)) }
        val pending = store.pending()
        val rejectedLocally = pending.single { it.target == nul.str("id") }
        val rejectedByServer = pending.single { it.target == invalid.str("id") }
        assertTrue(rejectedLocally.error.contains("U+0000"))
        assertTrue(rejectedByServer.error.contains("title"))
        assertEquals("validation_error", store.get("pending_error:${rejectedByServer.id}"))
        assertEquals(tooLongTitle, store.record(invalid.str("id"))?.str("title"))
        assertFalse(pending.any { it.target == good.str("id") })
        assertTrue((store.record(good.str("id"))?.optLong("version") ?: 0) >= 1)
        assertTrue(store.get("cursor").isNotBlank())
        assertTrue(store.get("sync_error").contains("未同步"))
        instrumentation.runOnMainSync { activity.finish() }
    }

    @Test fun phaseTwoCheckRestartAndRepair() {
        val network = Network(context)
        val id = store.get("qa_sync01_nul_id")
        assertTrue(id.isNotBlank())
        val before = checkNotNull(store.record(id))
        val original = before.str("original_text")
        assertTrue(original.startsWith("前缀\u0000后缀"))
        val pending = store.pending().single { it.target == id }
        val other = store.pending().single { it.target == store.get("qa_sync01_invalid_id") }
        runBlocking { assertTrue(network.sync()) }
        assertEquals(other.id, store.pending().single { it.target == other.target }.id)
        assertEquals("validation_error", store.get("pending_error:${other.id}"))
        val corrected = original.replace('\u0000', '�')
        store.repairCreate(id, pending.id, corrected, before.str("title"), "")
        val replacement = store.pending().single { it.target == id }
        assertNotEquals(pending.id, replacement.id)
        runBlocking { assertTrue(network.sync(manual = true)) }
        val repaired = checkNotNull(store.record(id))
        assertEquals(original, repaired.str("local_original_text"))
        assertEquals(corrected, repaired.str("original_text"))
        assertFalse(store.pending().any { it.target == id })
        assertTrue(store.pending().any { it.target == other.target })
    }

    @Test fun consecutiveOfflineReminderEditsSyncInOneBatch() = runBlocking {
        val network = Network(context)
        assertTrue("Pair the isolated Android emulator before running this test.", network.paired)
        val task = Capture.record("合成待办", "Android reminder queue", "", false, Kind.task)
        val id = task.str("id")
        store.capture(task)
        assertTrue(network.sync())

        fun plan(version: Long, offset: Long): String {
            val date = Instant.ofEpochSecond(Instant.now().epochSecond + offset).toString()
            store.action("reminder", id, json("base_version" to version, "remind_at" to date,
                "timezone" to task.str("timezone")), checkNotNull(store.record(id))
                .put("reminder_state", "scheduled").put("remind_at", date))
            return date
        }
        plan(0L, 3600)
        assertTrue(network.sync())
        val confirmed = network.get("/items/$id").getJSONObject("task").getJSONObject("reminder")
        val version = confirmed.getLong("version")
        assertTrue(version > 0)
        plan(version, 7200)
        val finalTime = plan(version, 10800)

        assertTrue(network.sync(manual = true))
        assertNull(store.conflict(id))
        assertFalse(store.pending().any { it.target == id && it.kind == "reminder" })
        val remote = network.get("/items/$id").getJSONObject("task").getJSONObject("reminder")
        assertEquals(Instant.parse(finalTime), Instant.parse(remote.getString("remind_at")))
        assertEquals(confirmed.getLong("plan_version") + 2, remote.getLong("plan_version"))
        store.action("task", id, json("status" to "done"))
        assertTrue(network.sync(manual = true))
    }

    private fun awaitRecord(title: String): org.json.JSONObject {
        repeat(100) {
            store.records().firstOrNull { it.str("title") == title }?.let { return it }
            Thread.sleep(50)
        }
        error("System share did not save a local record")
    }
}
