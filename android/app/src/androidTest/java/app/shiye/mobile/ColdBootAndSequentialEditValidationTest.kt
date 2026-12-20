package app.shiye.mobile

import android.content.Context
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.FixMethodOrder
import org.junit.Test
import org.junit.runners.MethodSorters
import java.io.File

/**
 * Isolated real-server regression tests for:
 * 1) Custom base_url persistence (PRAGMA synchronous=FULL + paired_device backup),
 *    automatic self-healing, recovery-failure prompt without default-port fallback,
 *    and address recovery / same-server re-pair preserving offline outbox.
 * 2) Same-device offline sequential edits (coalescing, frozen+rebased ops,
 *    transcribed voice double-edit clear + search cleanup, and cross-device 409 preservation).
 */
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class ColdBootAndSequentialEditValidationTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val arguments = InstrumentationRegistry.getArguments()
    private val store = Store.of(context)
    private val http = OkHttpClient()
    private val jsonType = "application/json; charset=utf-8".toMediaType()

    private fun baseUrl(): String = checkNotNull(arguments.getString("base")) { "Missing base arg" }
    private fun pairCode(): String = checkNotNull(arguments.getString("pairing_code")) { "Missing pairing_code arg" }
    private fun repairCode(): String = checkNotNull(arguments.getString("repair_code")) { "Missing repair_code arg" }
    private fun macToken(): String = checkNotNull(arguments.getString("mac_token")) { "Missing mac_token arg" }
    private fun expectedTranscript(): String =
        arguments.getString("expected_transcript") ?: "夜班交接，请核对负责人和复查时间。"
    private fun searchToken(): String = arguments.getString("search_token") ?: "夜班交接"
    private fun audioFixture(): File = File(context.filesDir, "repro-voice-qa.m4a").also {
        assertTrue("Stage synthetic audio at ${it.absolutePath}", it.isFile && it.length() > 0)
    }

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

    @Test fun test01PairDurabilityAndSelfHealFromBackup() = runBlocking {
        val network = Network(context)
        network.pair(baseUrl(), pairCode())
        assertTrue(network.paired)
        assertFalse(network.needsServerRecovery)
        assertEquals(baseUrl(), network.configuredBase())

        // Verify SQLite WAL + synchronous=FULL (2).
        val syncMode = store.readableDatabase.rawQuery("PRAGMA synchronous", null).use {
            assertTrue(it.moveToFirst()); it.getInt(0)
        }
        val journalMode = store.readableDatabase.rawQuery("PRAGMA journal_mode", null).use {
            assertTrue(it.moveToFirst()); it.getString(0).lowercase()
        }
        assertEquals(2, syncMode)
        assertEquals("wal", journalMode)

        // Verify paired_device backup stores base_url, server_id, device_id alongside sealed token.
        val prefs = context.getSharedPreferences("paired_device", Context.MODE_PRIVATE)
        assertEquals(baseUrl(), prefs.getString("base_url", ""))
        assertTrue(prefs.getString("server_id", "").orEmpty().isNotBlank())
        assertTrue(prefs.getString("device_id", "").orEmpty().isNotBlank())

        // Simulate metadata loss in SQLite while paired_device backup remains -> auto self-heals.
        store.setAll(mapOf("base_url" to "", "server_id" to "", "device_id" to ""))
        assertFalse(network.needsServerRecovery)
        assertEquals(baseUrl(), network.configuredBase())
        assertEquals(baseUrl(), store.get("base_url"))
        assertTrue(store.get("server_id").isNotBlank())
        assertTrue(store.get("device_id").isNotBlank())
    }

    @Test fun test02MissingServerConfigPromptsRecoveryAndPreservesQueue() = runBlocking {
        val network = Network(context)
        assertTrue(network.paired)

        // Queue an offline capture first.
        val rec = Capture.record("Recovery queue test ${uuid().take(8)}", "", "", false, Kind.idea)
        val (itemId, _) = store.capture(rec)
        val originalOpId = store.pending().single { it.target == itemId }.id

        // Simulate legacy split-brain loss: token exists, both DB and backup lack base_url/server_id/device_id.
        store.setAll(mapOf("base_url" to "", "server_id" to "", "device_id" to ""))
        val prefs = context.getSharedPreferences("paired_device", Context.MODE_PRIVATE)
        check(prefs.edit().remove("base_url").remove("server_id").remove("device_id").commit())

        assertTrue(network.paired)
        assertTrue(network.needsServerRecovery)
        assertEquals("", network.configuredBase())

        // Sync must NOT fall back to default 18741; it must report recovery failure and keep queue intact.
        assertFalse(network.sync(manual = true))
        assertEquals(Network.RECOVERY_REQUIRED_MESSAGE, store.get("sync_error"))
        assertEquals(originalOpId, store.pending().single { it.target == itemId }.id)

        // Recovery with invalid/unreachable address fails cleanly without losing queue.
        assertTrue(runCatching { network.recoverServer("http://10.0.2.2:19999") }.isFailure)
        assertTrue(network.needsServerRecovery)
        assertEquals(originalOpId, store.pending().single { it.target == itemId }.id)

        // Recovering with original custom base URL restores metadata and uploads preserved queue.
        network.recoverServer(baseUrl())
        assertFalse(network.needsServerRecovery)
        assertEquals(baseUrl(), network.configuredBase())
        assertEquals("", store.get("sync_error"))
        assertTrue(network.sync(manual = true))
        assertTrue(store.pending().none { it.target == itemId })
        val remote = network.get("/items/$itemId")
        assertEquals(rec.str("original_text"), remote.str("raw_text"))
    }

    @Test fun test03RePairSameServerWhenConfigMissingPreservesQueue() = runBlocking {
        val network = Network(context)
        assertTrue(network.paired)

        val rec = Capture.record("Repair queue test ${uuid().take(8)}", "", "", false, Kind.idea)
        val (itemId, _) = store.capture(rec)
        val originalOpId = store.pending().single { it.target == itemId }.id

        // Wipe metadata + backup leaving only sealed token.
        store.setAll(mapOf("base_url" to "", "server_id" to "", "device_id" to ""))
        val prefs = context.getSharedPreferences("paired_device", Context.MODE_PRIVATE)
        check(prefs.edit().remove("base_url").remove("server_id").remove("device_id").commit())
        assertTrue(network.needsServerRecovery)

        // Re-pair against the same server with a new pairing code -> keeps local record & outbox.
        network.pair(baseUrl(), repairCode())
        assertFalse(network.needsServerRecovery)
        assertEquals(baseUrl(), network.configuredBase())
        assertEquals(originalOpId, store.pending().single { it.target == itemId }.id)

        assertTrue(network.sync(manual = true))
        assertTrue(store.pending().none { it.target == itemId })
        assertEquals(rec.str("original_text"), network.get("/items/$itemId").str("raw_text"))
    }

    @Test fun test04ConsecutiveOfflineEditsCoalesceAndSyncCleanly() = runBlocking {
        val network = Network(context)
        val rec = Capture.record("Initial text ${uuid().take(6)}", "", "", false, Kind.idea)
        val id = rec.str("id")
        store.capture(rec)
        assertTrue(network.sync(manual = true))
        val synced = checkNotNull(store.record(id))
        assertEquals(1L, synced.optLong("version"))

        // Three consecutive offline edits on the same record -> coalesced into one unfrozen PATCH.
        store.save(synced.copy().put("body_text", "Edit one"))
        store.save(checkNotNull(store.record(id)).copy().put("body_text", "Edit two"))
        store.save(checkNotNull(store.record(id)).copy().put("note", "Offline note"))

        val ops = store.pending().filter { it.target == id && it.kind == "record" }
        assertEquals(1, ops.size)
        assertEquals(1L, ops.single().payload.optLong("base_version"))
        assertEquals("Edit two", ops.single().payload.str("body_text"))
        assertEquals("Offline note", ops.single().payload.str("note"))

        assertTrue(network.sync(manual = true))
        assertNull(store.conflict(id))
        assertTrue(store.pending().none { it.target == id })
        val remote = network.get("/items/$id")
        assertEquals(2L, remote.optLong("version"))
        assertEquals("Edit two", remote.str("body_text"))
        assertEquals("Offline note", remote.str("note"))
        assertTrue(remote.objects("conflicts").isEmpty())
    }

    @Test fun test05TranscribedVoiceDoubleOfflineEditThenClearRetractsAndClearsSearch() = runBlocking {
        val network = Network(context)
        val audioId = uuid()
        audioFixture().copyTo(store.audio(audioId), overwrite = true)
        val record = Capture.record("", "", audioId, false, null)
        val (id, _) = store.submitCaptureDraft(record, keepBlankBody = false)
        assertTrue(network.sync(manual = true))
        awaitTranscribed(network, id)
        assertTrue(network.sync(manual = true))

        val filled = checkNotNull(store.record(id))
        val transcript = expectedTranscript()
        assertEquals(transcript, filled.str("body_text"))
        assertEquals(transcript, filled.str("transcript"))
        assertTrue(id in serverSearchIds(network, searchToken()))

        // Offline Edit #1: trim last char (17 -> 16), Offline Edit #2: clear completely (16 -> 0).
        val trimmed = transcript.dropLast(1)
        store.save(filled.copy().put("body_text", trimmed))
        store.save(checkNotNull(store.record(id)).copy().put("body_text", ""))

        val offlineCleared = checkNotNull(store.record(id))
        assertEquals("", offlineCleared.str("body_text"))
        assertEquals("语音记录", offlineCleared.str("title"))
        assertEquals(transcript, offlineCleared.str("transcript"))
        assertFalse(offlineCleared.searchBody().contains(searchToken()))

        // Reconnect and sync -> zero 409, server retracts auto title/type & removes transcript from search.
        assertTrue(network.sync(manual = true))
        assertNull(store.conflict(id))
        assertTrue(store.pending().none { it.target == id })
        val remote = network.get("/items/$id")
        assertEquals("", remote.str("body_text"))
        assertEquals("语音记录", remote.str("title"))
        assertEquals("idea", remote.str("type"))
        assertTrue(remote.isNull("task"))
        assertEquals(transcript, remote.getJSONObject("transcription").str("text"))
        assertTrue(remote.objects("conflicts").isEmpty())
        assertFalse("Old transcript token must not match server search after clear",
            id in serverSearchIds(network, searchToken()))
    }

    @Test fun test06FrozenFirstEditAndSecondOfflineEditRebaseWithout409() = runBlocking {
        val network = Network(context)
        val rec = Capture.record("Frozen rebase base ${uuid().take(6)}", "", "", false, Kind.idea)
        val id = rec.str("id")
        store.capture(rec)
        assertTrue(network.sync(manual = true))

        // Offline Edit #1, then freeze it as if a network attempt began and dropped before Edit #2.
        store.save(checkNotNull(store.record(id)).copy().put("body_text", "First frozen edit"))
        val op1 = store.pending().single { it.target == id && it.kind == "record" }
        store.freeze(op1, json(
            "method" to "PATCH",
            "path" to "/items/$id",
            "body" to json("base_version" to 1L, "body_text" to "First frozen edit")
        ))

        // Offline Edit #2 MUST NOT mutate frozen op1's body or reuse op1's Idempotency-Key.
        store.save(checkNotNull(store.record(id)).copy().put("body_text", "Second rebased edit"))
        val ops = store.pending().filter { it.target == id && it.kind == "record" }
        assertEquals(2, ops.size)
        assertEquals(op1.id, ops[0].id)
        assertEquals("First frozen edit", ops[0].payload.getJSONObject("body").str("body_text"))
        assertNotEquals(op1.id, ops[1].id)
        assertFalse(ops[1].payload.has("method"))
        assertEquals(1L, ops[1].payload.optLong("base_version"))
        assertEquals("Second rebased edit", ops[1].payload.str("body_text"))

        // Single sync drains both ops cleanly without 409 or idempotency_key_reused.
        assertTrue(network.sync(manual = true))
        assertNull(store.conflict(id))
        assertTrue(store.pending().none { it.target == id })
        val remote = network.get("/items/$id")
        assertEquals(3L, remote.optLong("version"))
        assertEquals("Second rebased edit", remote.str("body_text"))
        assertTrue(remote.objects("conflicts").isEmpty())
    }

    @Test fun test07GenuineCrossDeviceConflictsStillProduce409() = runBlocking {
        val network = Network(context)

        // Case A: Mac edits body_text while Android edits body_text twice offline -> 409 conflict preserved.
        val recA = Capture.record("Conflict A ${uuid().take(6)}", "", "", false, Kind.idea)
        val idA = recA.str("id")
        store.capture(recA)
        assertTrue(network.sync(manual = true))

        macCall("PATCH", "/items/$idA", json("base_version" to 1L, "body_text" to "Mac body edit"))
        store.save(checkNotNull(store.record(idA)).copy().put("body_text", "Phone body 1"))
        store.save(checkNotNull(store.record(idA)).copy().put("body_text", "Phone body 2"))

        assertTrue(network.sync(manual = true))
        val conflictA = checkNotNull(store.conflict(idA))
        assertEquals("Mac body edit", conflictA.str("body_text"))
        val remoteA = network.get("/items/$idA")
        assertEquals("Mac body edit", remoteA.str("body_text"))
        assertTrue(remoteA.objects("conflicts").any { it.str("text") == "Phone body 2" })

        // Case B: Mac edits note; Android has frozen body_text op1 + unfrozen note op2 ->
        // op1 auto-merges (v1 -> v3), op2 is NOT falsely rebased so Mac's note is protected by 409.
        val recB = Capture.record("Conflict B ${uuid().take(6)}", "", "", false, Kind.idea)
        val idB = recB.str("id")
        store.capture(recB)
        assertTrue(network.sync(manual = true))

        macCall("PATCH", "/items/$idB", json("base_version" to 1L, "note" to "Mac note"))
        store.save(checkNotNull(store.record(idB)).copy().put("body_text", "Phone body auto-merge"))
        val op1 = store.pending().single { it.target == idB && it.kind == "record" }
        store.freeze(op1, json(
            "method" to "PATCH",
            "path" to "/items/$idB",
            "body" to json("base_version" to 1L, "body_text" to "Phone body auto-merge")
        ))
        store.save(checkNotNull(store.record(idB)).copy().put("note", "Phone note conflict"))

        assertTrue(network.sync(manual = true))
        val remoteB = network.get("/items/$idB")
        assertEquals("Phone body auto-merge", remoteB.str("body_text"))
        assertEquals("Mac note", remoteB.str("note"))
        assertNotNull(store.conflict(idB))
        assertTrue(remoteB.objects("conflicts").any { it.str("field") == "note" && it.str("text") == "Phone note conflict" })
    }
}
