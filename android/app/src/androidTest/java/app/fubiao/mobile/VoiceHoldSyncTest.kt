package app.fubiao.mobile

import androidx.test.platform.app.InstrumentationRegistry
import app.fubiao.mobile.sunset.TaskChange
import app.fubiao.mobile.sunset.changeHeldThink
import app.fubiao.mobile.sunset.persistTask
import app.fubiao.mobile.sunset.sunsetRecoveredDrafts
import app.fubiao.mobile.sunset.undoSunsetCapture
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.AfterClass
import org.junit.Assert.*
import org.junit.BeforeClass
import org.junit.Test
import java.net.ServerSocket
import java.util.Collections
import kotlin.concurrent.thread

/**
 * 录音收下后暂缓上传：真实的库和同步循环，对着进程内的假服务器。
 * 会配对本机，只在没配对过的一次性模拟器上跑。
 */
class VoiceHoldSyncTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val store = Store.of(context)
    private val network = Network(context)

    private fun capture(think: Boolean = true, kind: Kind? = null, hold: Long = 60_000): Pair<String, SunsetCaptureResult.Created> {
        val id = uuid()
        store.audio(id).writeBytes(ByteArray(64) { 1 })
        val input = Capture.record("", "", id, think, kind).put("id", id).put("voice_duration", 900)
        return id to (store.captureSunset(input, holdMillis = hold) as SunsetCaptureResult.Created)
    }

    private fun sync() = runBlocking { assertTrue(network.sync(manual = true)) }
    private fun sent(id: String) = requests.filter { id in it }
    private fun created(id: String) = sent(id).filter { it.startsWith("POST /v1/items ") }
    private fun kinds(id: String) = store.pending().filter { it.target == id }.map { it.kind }

    @Test fun heldRecordWaitsWithItsLaterOperationsWhileOthersUpload() {
        val (id, saved) = capture(kind = Kind.task)
        assertTrue(saved.held)
        store.sunsetTransaction { store.persistTask(id, TaskChange.Confirm, "2035-01-01T00:00:00Z", allowUndo = false) }
        store.save(checkNotNull(store.record(id)).put("title", "改过的标题"))
        // 做完是越过阻塞的那类操作，也不能抢在新建前面。
        store.sunsetTransaction { store.persistTask(id, TaskChange.Complete) }
        val other = Capture.record("另一条照常上传", "", "", false, Kind.note)
        store.capture(other)

        sync()

        assertEquals(emptyList<String>(), sent(id))
        assertTrue(kinds(id).containsAll(listOf("create", "record", "task")))
        assertEquals(1, created(other.str("id")).size)
        assertEquals(emptyList<String>(), kinds(other.str("id")))

        store.releaseUpload(id)
        sync()
        assertEquals(1, created(id).size)
        assertTrue(sent(id).first().startsWith("POST /v1/items "))
        assertEquals(emptyList<String>(), kinds(id))
    }

    @Test fun changingMindRewritesRecordAndUploadTogether() {
        val (id) = capture()
        assertTrue(store.changeHeldThink(id, false, 60_000))
        assertEquals("save", store.record(id)?.str("processing_mode"))
        assertEquals("idle", store.record(id)?.str("processing_state"))
        assertTrue(store.changeHeldThink(id, true, 60_000))
        assertTrue(store.changeHeldThink(id, false, 60_000))
        sync()
        assertEquals(emptyList<String>(), sent(id))

        store.releaseUpload(id)
        // 已经放行：改不动，也不能把记录改得和将要发出的内容不一样。
        assertFalse(store.changeHeldThink(id, true, 60_000))
        assertEquals("save", store.record(id)?.str("processing_mode"))
        sync()
        assertTrue(created(id).single().contains("\"capture_mode\":\"save_only\""))
        assertFalse(store.changeHeldThink(id, true, 60_000))
        assertEquals("", store.get("upload_hold:$id"))
    }

    @Test fun holdRunsOutByItselfAndAfterTheClockIsSetBack() {
        val (short) = capture(hold = 300)
        val (rewound) = capture()
        store.set("upload_hold:$rewound", (System.currentTimeMillis() + 3_600_000).toString())
        Thread.sleep(400)
        assertFalse(store.changeHeldThink(short, false, 60_000))
        sync()
        assertTrue(created(short).single().contains("\"capture_mode\":\"think\""))
        assertEquals(1, created(rewound).size)
        assertEquals("", store.get("upload_hold:$short"))
        assertEquals("", store.get("upload_hold:$rewound"))
    }

    @Test fun undoAndDeleteDropTheHold() {
        val (undone, saved) = capture()
        store.undoSunsetCapture(checkNotNull(saved.undo), QuickDraft(generation = store.quickDraft().generation))
        assertEquals("", store.get("upload_hold:$undone"))
        assertTrue(checkNotNull(store.record(undone)).str("deleted_at").isNotBlank())
        val (deleted) = capture()
        store.sunsetTransaction { store.deleteSunsetItem(deleted) }
        assertEquals("", store.get("upload_hold:$deleted"))
        assertFalse(store.changeHeldThink(deleted, false, 60_000))
        sync()
        assertEquals(emptyList<String>(), kinds(undone) + kinds(deleted))
    }

    @Test fun undoBringsTheLastChoiceBackToTheDraft() {
        fun emptyDraft(): QuickDraft {
            val old = store.quickDraft()
            val next = QuickDraft(generation = old.generation + 1)
            assertTrue(store.saveSunsetDraft(next, old.generation))
            return next
        }
        fun undo(saved: SunsetCaptureResult.Created, live: QuickDraft) =
            store.undoSunsetCapture(checkNotNull(saved.undo), live)

        // 录完就选了只存着，撤回到草稿。
        val (_, kept) = capture(think = false)
        assertEquals(CaptureRestored.Draft, undo(kept, emptyDraft()))
        assertTrue(store.quickDraft().thinkOff)

        // 手里有草稿时另存待找回；提示里改过主意的以改过的为准。
        val (changed, saved) = capture()
        assertTrue(store.changeHeldThink(changed, false, 60_000))
        assertEquals(CaptureRestored.SavedForLater, undo(saved, store.quickDraft()))
        assertTrue(checkNotNull(store.sunsetRecoveredDrafts()[changed]).thinkOff)

        val (back, again) = capture(think = false)
        assertTrue(store.changeHeldThink(back, true, 60_000))
        assertEquals(CaptureRestored.Draft, undo(again, emptyDraft()))
        assertFalse(store.quickDraft().thinkOff)

        // 没连过服务器时没得选，只存着不是用户的意思，开关不动。
        val (_, offline) = capture(think = false, hold = 0)
        assertEquals(CaptureRestored.Draft, undo(offline, emptyDraft()))
        assertFalse(store.quickDraft().thinkOff)
        emptyDraft()
    }

    companion object {
        private val requests = Collections.synchronizedList(mutableListOf<String>())
        private lateinit var server: ServerSocket

        @BeforeClass @JvmStatic fun start() {
            server = ServerSocket(0)
            thread(isDaemon = true) {
                while (!server.isClosed) runCatching {
                    val socket = server.accept()
                    thread(isDaemon = true) {
                        socket.use {
                            val input = it.getInputStream().buffered()
                            fun line(): String {
                                val bytes = java.io.ByteArrayOutputStream()
                                while (true) {
                                    val next = input.read()
                                    if (next < 0 || next == '\n'.code) break
                                    if (next != '\r'.code) bytes.write(next)
                                }
                                return bytes.toString("UTF-8")
                            }
                            val (method, path) = line().split(" ")
                            var length = 0
                            while (true) {
                                val header = line()
                                if (header.isEmpty()) break
                                if (header.startsWith("content-length:", true)) length = header.substringAfter(':').trim().toInt()
                            }
                            val body = ByteArray(length)
                            var read = 0
                            while (read < length) read += input.read(body, read, length - read)
                            requests.add("$method $path ${body.decodeToString()}")
                            val reply = when {
                                path == "/v1/health" -> json("server_id" to "hold-test")
                                path == "/v1/pairing/claim" -> json("token" to "test", "server_id" to "hold-test")
                                path == "/v1/items" -> json("result" to "created")
                                path.startsWith("/v1/attachments/") -> json("state" to "ready")
                                path.startsWith("/v1/sync/changes") -> json("changes" to org.json.JSONArray(), "next_cursor" to "1")
                                else -> JSONObject()
                            }.toString().encodeToByteArray()
                            it.getOutputStream().write(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n" +
                                "Content-Length: ${reply.size}\r\nConnection: close\r\n\r\n").encodeToByteArray() + reply)
                        }
                    }
                }
            }
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            runBlocking { Network(context).pair("http://127.0.0.1:${server.localPort}", "000000") }
        }

        @AfterClass @JvmStatic fun stop() = server.close()
    }
}
