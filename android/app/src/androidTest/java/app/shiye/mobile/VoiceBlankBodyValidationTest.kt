package app.shiye.mobile

import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.io.File

/**
 * Isolated real-server regression tests for voice blank-body PATCH ordering,
 * persistence across reopen, idempotent replay, and auto-transcription behavior.
 */
class VoiceBlankBodyValidationTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val arguments = InstrumentationRegistry.getArguments()
    private val store = Store.of(context)

    @Test fun pairIsolatedServer() = runBlocking {
        val base = checkNotNull(arguments.getString("base"))
        val code = checkNotNull(arguments.getString("pairing_code"))
        Network(context).pair(base, code)
        assertTrue(Network(context).paired)
    }

    @Test fun clearedVoiceQueuePersistsAndAutoFillContrast() = runBlocking {
        val network = Network(context)
        assertTrue("Pair the isolated Android emulator before running this test.", network.paired)
        val fixture = File(context.filesDir, "voice-blank-qa.m4a")
        assertTrue("Stage synthetic audio at ${fixture.absolutePath}", fixture.isFile && fixture.length() > 0)
        val expectedTranscript = arguments.getString("expected_transcript") ?: "夜班交接，请核对负责人和复查时间。"

        // 1. Cleared voice draft enqueues [create, PATCH body_text:""] atomically in durable outbox.
        val clearedAudio = uuid()
        fixture.copyTo(store.audio(clearedAudio), overwrite = true)
        val clearedDraft = CaptureDraft().completed(clearedAudio, 3000L)
            .recognized(clearedAudio, LocalTranscript.Text("误识别文字"))
            .editText("")
        assertTrue(clearedDraft.shouldKeepBlank)
        val clearedRecord = Capture.record("", "", clearedAudio, false, null)
        val (clearedId, _) = store.submitCaptureDraft(clearedRecord, keepBlankBody = clearedDraft.shouldKeepBlank)

        // 2. Uncleared / failed / unedited voice draft enqueues ONLY [create], no PATCH.
        val plainAudio = uuid()
        fixture.copyTo(store.audio(plainAudio), overwrite = true)
        val plainDraft = CaptureDraft().completed(plainAudio, 3000L)
            .recognized(plainAudio, LocalTranscript.Failed)
        assertFalse(plainDraft.shouldKeepBlank)
        val plainRecord = Capture.record("", "", plainAudio, false, null)
        val (plainId, _) = store.submitCaptureDraft(plainRecord, keepBlankBody = plainDraft.shouldKeepBlank)

        val clearedOps = store.pending().filter { it.target == clearedId }
        val plainOps = store.pending().filter { it.target == plainId }
        assertEquals(listOf("create", "record"), clearedOps.map { it.kind })
        assertEquals(listOf("create"), plainOps.map { it.kind })
        val patchPayload = clearedOps[1].payload
        assertEquals("PATCH", patchPayload.str("method"))
        assertEquals("/items/$clearedId", patchPayload.str("path"))
        assertEquals(1L, patchPayload.getJSONObject("body").getLong("base_version"))
        assertEquals("", patchPayload.getJSONObject("body").getString("body_text"))

        // Verify exact order and operation IDs persist in SQLite across fresh query (process restart state).
        val persistedClearedOps = store.pending().filter { it.target == clearedId }
        assertEquals(clearedOps.map { it.id }, persistedClearedOps.map { it.id })
        assertEquals(clearedOps.map { it.kind }, persistedClearedOps.map { it.kind })

        // Sync both items to the isolated real server.
        assertTrue(network.sync(manual = true))
        assertTrue(store.pending().none { it.target in setOf(clearedId, plainId) })

        // Poll server until transcription finishes for both items (no fixed blind sleep).
        val clearedRemote = awaitTranscribed(network, clearedId)
        val plainRemote = awaitTranscribed(network, plainId)
        assertEquals(expectedTranscript, clearedRemote.getJSONObject("transcription").str("text"))
        assertEquals("", clearedRemote.str("body_text"))
        assertEquals(expectedTranscript, plainRemote.getJSONObject("transcription").str("text"))
        assertEquals(expectedTranscript, plainRemote.str("body_text"))

        // Pull changes back into local Store and verify local copies match.
        assertTrue(network.sync(manual = true))
        val localCleared = checkNotNull(store.record(clearedId))
        val localPlain = checkNotNull(store.record(plainId))
        assertEquals("", localCleared.str("body_text"))
        assertEquals(expectedTranscript, localCleared.str("transcript"))
        assertEquals(expectedTranscript, localPlain.str("body_text"))
        assertEquals(expectedTranscript, localPlain.str("transcript"))
    }

    @Test fun phaseOneStageOfflineClearedDraft() {
        val fixture = File(context.filesDir, "voice-blank-qa.m4a")
        assertTrue("Stage synthetic audio at ${fixture.absolutePath}", fixture.isFile && fixture.length() > 0)
        val audioId = uuid()
        fixture.copyTo(store.audio(audioId), overwrite = true)
        val record = Capture.record("", "", audioId, false, null)
        val (id, _) = store.submitCaptureDraft(record, keepBlankBody = true)
        val ops = store.pending().filter { it.target == id }
        assertEquals(listOf("create", "record"), ops.map { it.kind })
        store.set("qa_blank_item_id", id)
        store.set("qa_blank_create_op", ops[0].id)
        store.set("qa_blank_patch_op", ops[1].id)
    }

    @Test fun phaseTwoVerifyOrderAndIdAfterKillAndReplay() = runBlocking {
        val network = Network(context)
        val id = store.get("qa_blank_item_id")
        val createOpId = store.get("qa_blank_create_op")
        val patchOpId = store.get("qa_blank_patch_op")
        assertTrue(id.isNotBlank() && createOpId.isNotBlank() && patchOpId.isNotBlank())
        val ops = store.pending().filter { it.target == id }
        assertEquals(listOf("create", "record"), ops.map { it.kind })
        assertEquals(listOf(createOpId, patchOpId), ops.map { it.id })

        // First sync may fail if a fault proxy drops the create or patch response; retry cleanly.
        repeat(4) {
            if (store.pending().none { it.target == id }) return@repeat
            network.sync(manual = true)
        }
        assertTrue("Expected outbox for $id to drain after retries", store.pending().none { it.target == id })
        val expectedTranscript = arguments.getString("expected_transcript") ?: "夜班交接，请核对负责人和复查时间。"
        val remote = awaitTranscribed(network, id)
        assertEquals(expectedTranscript, remote.getJSONObject("transcription").str("text"))
        assertEquals("", remote.str("body_text"))
        assertTrue(network.sync(manual = true))
        assertEquals("", checkNotNull(store.record(id)).str("body_text"))
        assertEquals(expectedTranscript, checkNotNull(store.record(id)).str("transcript"))
    }

    private suspend fun awaitTranscribed(network: Network, id: String): org.json.JSONObject {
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
}
