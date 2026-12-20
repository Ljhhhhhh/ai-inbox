package app.shiye.mobile

import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.time.Instant
import java.time.temporal.ChronoUnit

/**
 * Isolated real-server regression tests for Item 164:
 * blank-voice retraction, user-set title/type/date preservation,
 * un-cleared normal transcription, and pre/post-clear & offline-restart search behavior.
 */
class VoiceBlankRetractionValidationTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val arguments = InstrumentationRegistry.getArguments()
    private val store = Store.of(context)

    private fun word(): String = arguments.getString("unique_word") ?: "琥珀检尺七九"
    private fun transcript(): String = arguments.getString("expected_transcript") ?: "明天下午三点提醒我核对${word()}"
    private fun audioFixture(): File = File(context.filesDir, "item164-qa.m4a").also {
        assertTrue("Stage synthetic audio at ${it.absolutePath}", it.isFile && it.length() > 0)
    }

    private fun futureIso(seconds: Long): String =
        Instant.now().plusSeconds(seconds).truncatedTo(ChronoUnit.SECONDS).toString()

    private suspend fun awaitTranscribed(network: Network, id: String): JSONObject {
        repeat(60) {
            val item = network.get("/items/$id")
            val state = item.optJSONObject("transcription")?.str("state").orEmpty()
            if (state in listOf("succeeded", "failed", "unavailable")) {
                assertEquals("succeeded", state)
                return item
            }
            delay(150)
        }
        error("Timed out waiting for transcription on $id")
    }

    private suspend fun serverSearchIds(network: Network, q: String): Set<String> =
        network.get("/search?q=${Network.encode(q)}&mode=hybrid&archived=all&limit=50")
            .objects("hits").mapTo(hashSetOf()) { it.str("item_id") }

    private fun localSearchMatch(id: String, q: String): Boolean {
        val record = store.record(id) ?: return false
        if (record.str("deleted_at").isNotBlank()) return false
        return record.searchBody().contains(q, ignoreCase = true) ||
            store.readPrefix("message:$id:").any { it.str("text").contains(q, ignoreCase = true) } ||
            store.readPrefix("local_message:$id:").any { it.str("text").contains(q, ignoreCase = true) }
    }

    private suspend fun captureTranscribedVoice(network: Network): String {
        val audioId = uuid()
        audioFixture().copyTo(store.audio(audioId), overwrite = true)
        val record = Capture.record("", "", audioId, false, null)
        val (id, _) = store.submitCaptureDraft(record, keepBlankBody = false)
        assertTrue(network.sync(manual = true))
        awaitTranscribed(network, id)
        assertTrue(network.sync(manual = true))
        return id
    }

    @Test fun pairIsolatedServer() = runBlocking {
        val base = checkNotNull(arguments.getString("base"))
        val code = checkNotNull(arguments.getString("pairing_code"))
        Network(context).pair(base, code)
        assertTrue(Network(context).paired)
    }

    @Test fun unClearedVoiceAndClearAfterTranscriptionRetractsAndStopsSearch() = runBlocking {
        val network = Network(context)
        val token = word()
        val said = transcript()

        // 1. Un-cleared normal voice transcription fills body, auto title, task, proposed candidate, and is searchable.
        val id = captureTranscribedVoice(network)
        val filled = checkNotNull(store.record(id))
        assertEquals(said, filled.str("body_text"))
        assertEquals(said, filled.str("transcript"))
        assertTrue("Expected auto-generated title containing '$token', got '${filled.str("title")}'",
            filled.str("title").contains(token))
        assertEquals("task", filled.str("type"))
        assertEquals("proposed", filled.str("reminder_state"))
        assertTrue(filled.str("proposed_at").isNotBlank())
        assertTrue("Expected server search hit before clear", id in serverSearchIds(network, token))
        assertTrue("Expected local search hit before clear", localSearchMatch(id, token))

        // 2. Clear body_text locally (without editing title/type) -> offline local retraction + search stops immediately.
        store.save(filled.copy().put("body_text", ""))
        val offlineCleared = checkNotNull(store.record(id))
        assertEquals("", offlineCleared.str("body_text"))
        assertEquals("语音记录", offlineCleared.str("title"))
        assertEquals("idea", offlineCleared.str("type"))
        assertEquals("unscheduled", offlineCleared.str("reminder_state"))
        assertEquals("", offlineCleared.str("proposed_at"))
        assertFalse("Offline local search must not match cleared transcript", localSearchMatch(id, token))
        val queuedPatch = store.pending().single { it.target == id && it.kind == "record" }.payload
        assertEquals("", queuedPatch.str("body_text"))
        assertFalse("PATCH must not send title when user did not edit title", queuedPatch.has("title"))
        assertFalse("PATCH must not send type when user did not edit type", queuedPatch.has("type"))

        // 3. Sync clear to server -> server retracts auto title/type/task, keeps machine transcript, excludes from search.
        assertTrue(network.sync(manual = true))
        val remote = network.get("/items/$id")
        assertEquals("语音记录", remote.str("title"))
        assertEquals("idea", remote.str("type"))
        assertEquals("auto", remote.str("type_source"))
        assertTrue(remote.isNull("task"))
        assertEquals("", remote.str("body_text"))
        assertEquals(said, remote.getJSONObject("transcription").str("text"))
        assertFalse("Server search must not hit cleared voice item", id in serverSearchIds(network, token))

        val synced = checkNotNull(store.record(id))
        assertEquals("语音记录", synced.str("title"))
        assertEquals("idea", synced.str("type"))
        assertEquals("unscheduled", synced.str("reminder_state"))
        assertEquals("", synced.str("body_text"))
        assertEquals(said, synced.str("transcript"))
        assertFalse("Android local search must not hit cleared transcript", localSearchMatch(id, token))

        // 4. Re-entering other non-blank text restores transcript searchability (matches server contract).
        store.save(synced.copy().put("body_text", "改成别的话"))
        assertTrue(network.sync(manual = true))
        assertTrue("Server search should restore transcript hit once body is non-blank", id in serverSearchIds(network, token))
        assertTrue("Local search should restore transcript hit once body is non-blank", localSearchMatch(id, token))
    }

    @Test fun clearedBeforeSendStaysRetractedAndUnsearchable() = runBlocking {
        val network = Network(context)
        val token = word()
        val said = transcript()
        val audioId = uuid()
        audioFixture().copyTo(store.audio(audioId), overwrite = true)

        val draft = CaptureDraft().completed(audioId, 3000L)
            .recognized(audioId, LocalTranscript.Text(said))
            .editText("")
        assertTrue(draft.shouldKeepBlank)
        val record = Capture.record("", "", audioId, false, null).put("local_transcript", draft.suggestion)
        val (id, _) = store.submitCaptureDraft(record, keepBlankBody = true)
        assertFalse("Local search must not hit local_transcript before sync", localSearchMatch(id, token))

        assertTrue(network.sync(manual = true))
        awaitTranscribed(network, id)
        assertTrue(network.sync(manual = true))

        val remote = network.get("/items/$id")
        assertEquals("语音记录", remote.str("title"))
        assertEquals("idea", remote.str("type"))
        assertTrue(remote.isNull("task"))
        assertEquals("", remote.str("body_text"))
        assertEquals(said, remote.getJSONObject("transcription").str("text"))
        assertFalse(id in serverSearchIds(network, token))

        val local = checkNotNull(store.record(id))
        assertEquals("语音记录", local.str("title"))
        assertEquals("idea", local.str("type"))
        assertEquals("", local.str("body_text"))
        assertEquals(said, local.str("transcript"))
        assertFalse("Android local search must not hit cleared-before-send transcript", localSearchMatch(id, token))
    }

    @Test fun userSetTitleTypeAndConfirmedDatePreservedOnClear() = runBlocking {
        val network = Network(context)
        val token = word()

        // 1. User-set title and type preserved after clearing body_text.
        val id1 = captureTranscribedVoice(network)
        val r1 = checkNotNull(store.record(id1))
        store.save(r1.copy().put("title", "我的手设标题").put("type", "note").put("type_source", "user"))
        assertTrue(network.sync(manual = true))
        store.save(checkNotNull(store.record(id1)).copy().put("body_text", ""))
        assertEquals("我的手设标题", checkNotNull(store.record(id1)).str("title"))
        assertEquals("note", checkNotNull(store.record(id1)).str("type"))
        assertTrue(network.sync(manual = true))
        val remote1 = network.get("/items/$id1")
        assertEquals("我的手设标题", remote1.str("title"))
        assertEquals("note", remote1.str("type"))
        assertEquals("user", remote1.str("type_source"))
        assertEquals("", remote1.str("body_text"))
        assertFalse(id1 in serverSearchIds(network, token))
        assertFalse(localSearchMatch(id1, token))
        assertTrue(localSearchMatch(id1, "我的手设标题"))

        // 2. Confirmed reminder date + task preserved after clearing body_text.
        val id2 = captureTranscribedVoice(network)
        val r2 = checkNotNull(store.record(id2))
        val confirmedTime = futureIso(3600)
        Reminders.update(context, r2, "confirmed", confirmedTime)
        assertTrue(network.sync(manual = true))
        val beforeClear2 = checkNotNull(store.record(id2))
        val keptTitle = beforeClear2.str("title")
        store.save(beforeClear2.copy().put("body_text", ""))
        assertEquals("task", checkNotNull(store.record(id2)).str("type"))
        assertEquals("scheduled", checkNotNull(store.record(id2)).str("reminder_state"))
        assertEquals(confirmedTime, checkNotNull(store.record(id2)).str("remind_at"))
        assertTrue(network.sync(manual = true))
        val remote2 = network.get("/items/$id2")
        assertEquals("task", remote2.str("type"))
        assertEquals(keptTitle, remote2.str("title"))
        assertEquals("", remote2.str("body_text"))
        assertEquals(confirmedTime, remote2.getJSONObject("task").getJSONObject("reminder").str("remind_at"))
        val local2 = checkNotNull(store.record(id2))
        assertEquals("scheduled", local2.str("reminder_state"))
        assertEquals(confirmedTime, local2.str("remind_at"))

        // Cleanup alarm.
        Reminders.update(context, local2, "completed")
        assertTrue(network.sync(manual = true))
    }

    @Test fun phaseOneStageSyncedAndOfflineClearedForRestart() = runBlocking {
        val network = Network(context)
        val syncedId = captureTranscribedVoice(network)
        store.save(checkNotNull(store.record(syncedId)).copy().put("body_text", ""))
        assertTrue(network.sync(manual = true))

        val offlineId = captureTranscribedVoice(network)
        store.save(checkNotNull(store.record(offlineId)).copy().put("body_text", ""))

        store.set("qa_item164_synced_id", syncedId)
        store.set("qa_item164_offline_id", offlineId)
    }

    @Test fun phaseTwoVerifySearchAfterOfflineRestart() = runBlocking {
        val network = Network(context)
        val token = word()
        val syncedId = store.get("qa_item164_synced_id")
        val offlineId = store.get("qa_item164_offline_id")
        assertTrue(syncedId.isNotBlank() && offlineId.isNotBlank())

        // Before syncing (simulating offline restart): neither item matches unique word locally.
        val syncedRec = checkNotNull(store.record(syncedId))
        val offlineRec = checkNotNull(store.record(offlineId))
        assertEquals("语音记录", syncedRec.str("title"))
        assertEquals("", syncedRec.str("body_text"))
        assertEquals("语音记录", offlineRec.str("title"))
        assertEquals("idea", offlineRec.str("type"))
        assertEquals("", offlineRec.str("body_text"))
        assertFalse("Synced cleared item must stay unsearchable after restart", localSearchMatch(syncedId, token))
        assertFalse("Offline cleared item must stay unsearchable after offline restart", localSearchMatch(offlineId, token))
        assertTrue(store.pending().any { it.target == offlineId && it.kind == "record" })

        // Reconnect and sync offline clear -> server retracts and excludes from search too.
        assertTrue(network.sync(manual = true))
        assertTrue(store.pending().none { it.target == offlineId })
        val remoteOffline = network.get("/items/$offlineId")
        assertEquals("语音记录", remoteOffline.str("title"))
        assertEquals("idea", remoteOffline.str("type"))
        assertTrue(remoteOffline.isNull("task"))
        assertEquals("", remoteOffline.str("body_text"))
        val hits = serverSearchIds(network, token)
        assertFalse(syncedId in hits)
        assertFalse(offlineId in hits)
        assertFalse(localSearchMatch(offlineId, token))
    }
}
