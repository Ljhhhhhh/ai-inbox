package app.fubiao.mobile.sunset

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.accessibility.AccessibilityNodeInfo
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.lifecycle.LifecycleCamera
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.test.platform.app.InstrumentationRegistry
import app.fubiao.mobile.*
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.FixMethodOrder
import org.junit.Test
import org.junit.runners.MethodSorters
import java.io.File
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.time.Instant
import java.util.concurrent.TimeUnit

@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class P4DeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val context = inst.targetContext
    private val ui = inst.uiAutomation
    private val store = Store.of(context)
    private val network = Network(context)
    private val results = File(context.filesDir, "p4-evidence").apply { mkdirs() }

    private fun open(route: String) {
        val intent = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(MainActivity.EXTRA_OPEN_ROUTE, route)
        if (!launched) {
            inst.startActivitySync(intent)
            launched = true
        } else inst.runOnMainSync { context.startActivity(intent) }
        inst.waitForIdleSync()
    }

    companion object {
        private var launched = false
    }

    private fun node(label: String, contains: Boolean = false): AccessibilityNodeInfo? {
        val root = ui.rootInActiveWindow ?: return null
        fun matches(text: CharSequence?) = if (contains) text?.contains(label) == true else text?.toString() == label
        fun find(current: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (current.isVisibleToUser && (matches(current.text) || matches(current.contentDescription))) return current
            for (i in 0 until current.childCount) current.getChild(i)?.let { find(it)?.let { n -> return n } }
            return null
        }
        return root.findAccessibilityNodeInfosByText(label).firstOrNull {
            it.isVisibleToUser && (matches(it.text) || matches(it.contentDescription))
        } ?: find(root)
    }

    private fun waitFor(label: String, contains: Boolean = false): AccessibilityNodeInfo {
        repeat(160) {
            node(label, contains)?.let { return it }
            SystemClock.sleep(35)
        }
        val failure = "missing-${label.hashCode()}"
        shot(failure, redactQr = true)
        fun labels(n: AccessibilityNodeInfo): List<String> = listOfNotNull(n.text?.toString(), n.contentDescription?.toString()) +
            (0 until n.childCount).flatMap { i -> n.getChild(i)?.let(::labels).orEmpty() }
        evidence(failure, ui.rootInActiveWindow?.let(::labels)?.joinToString("\n")?.replace(Regex("[A-Z0-9]{4}-[A-Z0-9]{4}"), "[masked]").orEmpty())
        throw AssertionError("Missing label: $label")
    }

    private fun bounds(n: AccessibilityNodeInfo) = Rect().apply { n.getBoundsInScreen(this) }
    private fun tap(label: String, contains: Boolean = false) {
        waitFor(label, contains)
        SystemClock.sleep(340)
        val p = bounds(waitFor(label, contains))
        val time = SystemClock.uptimeMillis()
        for (action in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
            val event = MotionEvent.obtain(time, SystemClock.uptimeMillis(), action, p.exactCenterX(), p.exactCenterY(), 0)
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            assertTrue(ui.injectInputEvent(event, true))
            event.recycle()
            SystemClock.sleep(35)
        }
    }

    private fun tapScanAction(label: String) {
        val target = waitFor(label)
        var action: AccessibilityNodeInfo? = target
        while (action != null && !action.isClickable) action = action.parent
        if (action?.isEnabled == true && action.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return
        val area = bounds(target)
        shell("input tap ${area.centerX()} ${area.centerY()}")
    }

    private fun connectScan(expected: String) {
        repeat(4) {
            if (node(expected) != null) return
            if (node("正在连…") == null) tapScanAction("连上")
            repeat(12) {
                if (node(expected) != null) return
                SystemClock.sleep(60)
            }
        }
        waitFor(expected)
    }

    private fun noSheet() {
        repeat(40) {
            if (node("连到这台服务器？") == null) return
            SystemClock.sleep(35)
        }
        shot("scan-unexpected-sheet")
        throw AssertionError("Connection sheet stayed open")
    }

    private fun shot(name: String, redactQr: Boolean = false) {
        val raw = ui.takeScreenshot() ?: error("Screenshot unavailable")
        val bitmap = if (redactQr) raw.copy(Bitmap.Config.ARGB_8888, true) else raw
        if (redactQr) {
            val area = node("配对二维码")?.let(::bounds)
            if (area != null) {
                area.inset(-96, -96)
                Canvas(bitmap).drawRect(area, Paint().apply { color = Color.DKGRAY })
            }
        }
        File(results, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        if (raw !== bitmap) raw.recycle()
        bitmap.recycle()
    }

    private fun shell(command: String) = ui.executeShellCommand(command).use { descriptor ->
        android.os.ParcelFileDescriptor.AutoCloseInputStream(descriptor).bufferedReader().use { it.readText() }
    }

    private fun pauseSync() = store.set("retry_at", (System.currentTimeMillis() + 120_000).toString())
    private fun resumeSync() = store.set("retry_at", "")
    private fun offline() { shell("svc wifi disable"); shell("svc data disable") }
    private fun online() { shell("svc wifi enable"); shell("svc data enable") }

    private fun swipe(up: Boolean) {
        val d = context.resources.displayMetrics
        val from = d.heightPixels * if (up) .83f else .32f
        val to = d.heightPixels * if (up) .32f else .83f
        val x = d.widthPixels / 2f
        val time = SystemClock.uptimeMillis()
        for (i in 0..12) {
            val action = when (i) { 0 -> MotionEvent.ACTION_DOWN; 12 -> MotionEvent.ACTION_UP; else -> MotionEvent.ACTION_MOVE }
            val event = MotionEvent.obtain(time, SystemClock.uptimeMillis(), action, x, from + (to - from) * i / 12, 0)
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            ui.injectInputEvent(event, true)
            event.recycle()
            SystemClock.sleep(15)
        }
    }

    private fun reveal(label: String, contains: Boolean = false) {
        repeat(6) {
            if (node(label, contains) != null) return
            swipe(up = true)
            SystemClock.sleep(260)
        }
        waitFor(label, contains)
    }

    private fun back() { shell("input keyevent KEYCODE_BACK") }

    private fun evidence(name: String, value: String) = File(results, "$name.txt").writeText(value)

    // 只在测试 APK 中找到 CameraX 当前安装的 analyzer，使用和摄像头相同的回调。
    private fun analyzer(): ImageAnalysis.Analyzer {
        val provider = ProcessCameraProvider.getInstance(context).get(8, TimeUnit.SECONDS)
        fun field(value: Any, name: String) = value.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(value)
        repeat(150) {
            var active: ImageAnalysis.Analyzer? = null
            inst.runOnMainSync {
                val repository = field(provider, "mLifecycleCameraRepository")
                val cameras = field(repository, "mCameraMap") as Map<*, *>
                active = cameras.values.filterIsInstance<LifecycleCamera>().filter { it.isActive }
                    .flatMap { it.useCases }.filterIsInstance<ImageAnalysis>()
                    .firstNotNullOfOrNull { field(it, "mSubscribedAnalyzer") as? ImageAnalysis.Analyzer }
            }
            active?.let { return it }
            SystemClock.sleep(40)
        }
        throw AssertionError("CameraX analyzer was not registered")
    }

    private fun feed(payload: String) {
        val size = 288
        val stride = size + 16
        val matrix = QRCodeWriter().encode(payload, BarcodeFormat.QR_CODE, size, size)
        val luminance = ByteBuffer.wrap(ByteArray(stride * size) {
            if (it % stride < size && matrix[it % stride, it / stride]) 0 else -1
        })
        var closed = false
        val plane = Proxy.newProxyInstance(ImageProxy.PlaneProxy::class.java.classLoader,
            arrayOf(ImageProxy.PlaneProxy::class.java)) { _, method, _ ->
            when (method.name) {
                "getRowStride" -> stride
                "getPixelStride" -> 1
                "getBuffer" -> luminance
                else -> error(method.name)
            }
        } as ImageProxy.PlaneProxy
        val image = Proxy.newProxyInstance(ImageProxy::class.java.classLoader,
            arrayOf(ImageProxy::class.java)) { _, method, _ ->
            when (method.name) {
                "getWidth", "getHeight" -> size
                "getPlanes" -> arrayOf(plane)
                "close" -> { closed = true; null }
                else -> error(method.name)
            }
        } as ImageProxy
        analyzer().analyze(image)
        assertTrue(closed)
    }

    @Test fun aScanDeclinesRejectsAndAccepts() {
        assertFalse(network.paired)
        val codeFile = File(context.cacheDir, "p4-qr")
        val valid = codeFile.readText().trim()
        check(codeFile.delete())
        open("scan")
        waitFor("对准 Mac 上的二维码")
        shot("scan-idle")
        feed(valid)
        waitFor("连到这台服务器？")
        SystemClock.sleep(700)
        shot("scan-decline")
        repeat(3) {
            if (node("不是这台") != null) {
                tapScanAction("不是这台")
                SystemClock.sleep(330)
            }
        }
        noSheet()
        assertFalse(network.paired)
        feed(valid.substringBefore("&code=") + "&code=ZZZZ-ZZZZ")
        waitFor("连到这台服务器？")
        SystemClock.sleep(550)
        val refused = "配对码不对，或者过期、用过了。到 Mac 或服务器上重新生成一个。"
        connectScan(refused)
        assertFalse(network.paired)
        SystemClock.sleep(500)
        shot("scan-rejected")
        back()
        noSheet()
        waitFor("对准 Mac 上的二维码")
        SystemClock.sleep(250)
        feed(valid)
        waitFor("连到这台服务器？")
        SystemClock.sleep(550)
        connectScan("连上了")
        shot("scan-accepted")
        assertTrue(network.paired)
        evidence("scan-verdict", "CameraX analyzer closed each frame. Decline, refusal and isolated claim passed.")
    }

    @Test fun bStaleConflictRefreshesAndSelects() = runBlocking {
        assertTrue(network.paired)
        val record = Capture.record("P4 旧记录", "P4 刷新", "", false, Kind.note)
        val id = record.str("id")
        store.capture(record)
        assertTrue(network.sync(manual = true))
        fun edit(version: Long, patch: org.json.JSONObject) {
            network.queue("PATCH", "/items/$id", patch.put("base_version", version), id, "record")
        }
        val v1 = network.get("/items/$id").optLong("version")
        edit(v1, json("body_text" to "P4 服务器旧稿"))
        assertTrue(network.sync(manual = true))
        val old = Protocol.item(network.get("/items/$id"))
        edit(old.optLong("version"), json("body_text" to "P4 服务器新稿", "title" to "P4 服务器新标题"))
        assertTrue(network.sync(manual = true))
        val fresh = Protocol.item(network.get("/items/$id"))
        assertTrue(fresh.optLong("version") > old.optLong("version"))
        store.set("retry_at", (System.currentTimeMillis() + 120_000).toString())
        try {
            store.local(fresh.copy().put("body_text", "P4 手机后稿"))
            val opId = store.action("record", id, json("base_version" to v1, "body_text" to "P4 手机后稿"))
            store.failure(store.pending().single { it.id == opId }, "P4 模拟陈旧冲突", old)
            open("conflict:$id")
            waitFor("刷新服务器版本")
            shot("stale-before")
            tap("刷新服务器版本")
            waitFor("P4 服务器新稿")
            shot("stale-after-refresh")
            tap("服务器上")
            tap("用服务器上的")
            repeat(80) {
                if (store.conflict(id) != null) SystemClock.sleep(35)
            }
            assertNull(store.conflict(id))
            assertFalse(store.pending().any { it.id == opId })
            val final = checkNotNull(store.record(id))
            assertEquals(fresh.optLong("version"), final.optLong("version"))
            assertEquals("P4 服务器新标题", final.str("title"))
            assertEquals("P4 服务器新稿", final.str("body_text"))
            evidence("stale-verdict", "$id ${old.optLong("version")} -> ${final.optLong("version")} real reachable GET and server choice.")
        } finally {
            store.set("retry_at", "")
        }
    }

    @Test fun cPendingUndoRefusalAndConfirmation() = runBlocking {
        assertTrue(network.paired)
        val item = Capture.record("P4 对话测试", "P4 对话撤回", "", false, Kind.idea)
        val id = item.str("id")
        store.capture(item)
        assertTrue(network.sync(manual = true))
        val messageId = uuid()
        val reply = uuid()
        val text = "P4 取回未发送的话"
        val rejected = network.queue("POST", "/items/$id/messages", json("id" to messageId, "reply_id" to reply,
            "text" to text, "skill_id" to "x".repeat(51)), id, "message")
        network.sync(manual = true)
        assertEquals("validation_error", store.get("pending_error:$rejected"))
        pauseSync()
        val accepted = Capture.record("P4 确收行的正文", "P4 确收行", "", false, Kind.note)
        val invalid = Capture.record("P4 服务端拒收行", "P4 服务端拒收行", "", false, Kind.note)
            .put("title", "P4 服务端拒收行").put("timezone", "Invalid/Test")
        store.capture(accepted)
        store.capture(invalid)
        val goodOp = store.pending().single { it.target == accepted.str("id") }.id
        val badOp = store.pending().single { it.target == invalid.str("id") }.id
        val events = java.util.concurrent.CopyOnWriteArrayList<String>()
        val collector = launch(Dispatchers.Default, start = CoroutineStart.UNDISPATCHED) { store.confirmed.collect { events.add(it) } }
        try {
            open("pending")
            waitFor("P4 确收行")
            tap("去对话处理")
            reveal("处理未发送的话")
            tap("处理未发送的话")
            tap("改好再发")
            waitFor("写一句")
            assertEquals(text, TalkDraft.read(store, id).text)
            assertFalse(store.pending().any { it.id == rejected })
            shot("talk-recovered")
            back()
            open("pending")
            waitFor("P4 确收行")
            assertNull(node("P4 对话撤回"))
            assertNull(node("服务器已收到"))
            shot("pending-after-undo")
            resumeSync()
            val push = async(Dispatchers.IO) { network.sync(manual = true) }
            val ticks = mutableListOf<Int>()
            val limit = SystemClock.elapsedRealtime() + 7_000
            while (SystemClock.elapsedRealtime() < limit && (push.isActive || ticks.isEmpty())) {
                node("服务器已收到")?.let {
                    if (ticks.isEmpty()) {
                        SystemClock.sleep(75)
                        shot("pending-confirmed-tick")
                    }
                    ticks += bounds(it).centerY()
                }
                if (!push.isActive && ticks.isNotEmpty()) break
                SystemClock.sleep(10)
            }
            push.await()
            assertTrue("The confirmed row must display a tick", ticks.isNotEmpty())
            assertTrue(events.contains(goodOp))
            assertFalse(events.contains(badOp) || events.contains(rejected))
            assertFalse(store.pending().any { it.id == goodOp })
            assertEquals("validation_error", store.get("pending_error:$badOp"))
            waitFor("P4 服务端拒收行")
            shot("pending-refused-only")
            evidence("pending-verdict", "Talk undo left the pending list, preserved the exact draft, and emitted no confirmation. " +
                "Real server refusal remained and emitted no confirmation. Accepted operation emitted confirmation and showed the tick.")
            store.acknowledge(store.pending().single { it.id == badOp })
            store.set("pending_error:$badOp", "")
        } finally {
            collector.cancelAndJoin()
            store.pending().filter { it.id in setOf(rejected, goodOp, badOp) }.forEach {
                store.acknowledge(it)
                store.set("pending_error:${it.id}", "")
            }
            resumeSync()
        }
    }

    @Test fun dReviewPausedAndOfflineEntry() {
        pauseSync()
        try {
            offline()
            store.sunsetTransaction {
                store.records().forEach { store.local(it.copy().put("archived", true)) }
                store.set("review_enabled", "true")
                store.set("review", json("enabled" to true).toString())
                val due = Capture.record("P4 到期仍在", "P4 到期仍在", "", false, Kind.task)
                    .put("reminder_state", "scheduled").put("remind_at", Instant.now().minusSeconds(600).toString())
                val review = Capture.record("P4 回顾测试", "P4 回顾测试", "", false, Kind.idea)
                    .put("captured_at", Instant.now().minusSeconds(172800).toString())
                store.local(due)
                store.local(review)
            }
            open("home")
            waitFor("P4 到期仍在")
            waitFor("“P4 回顾测试”")
            shot("review-before")
            tap("设置")
            reveal("本机回顾")
            tap("本机回顾")
            waitFor("已暂停，点此恢复")
            back()
            waitFor("P4 到期仍在")
            assertNull(node("“P4 回顾测试”"))
            shot("review-paused-due-stays")
            store.set("theme_mode", "dark")
            store.capture(Capture.record("P4 夜间等待甲", "P4 夜间等待甲", "", false, Kind.note))
            store.capture(Capture.record("P4 夜间等待乙", "P4 夜间等待乙", "", false, Kind.note))
            waitFor("离线，2 页在等网络")
            shot("b9-before-jump")
            tap("离线，2 页在等网络")
            waitFor("还有 2 条没传完")
            waitFor("P4 夜间等待甲")
            waitFor("P4 夜间等待乙")
            shot("b9-pending-exact-pair")
            evidence("home-verdict", "UI pause removed review while the due task stayed. b9 opened the same two pending records.")
        } finally {
            online()
            resumeSync()
        }
    }


    @Test fun eSmallLargeTypeAndThreeButtons() {
        assertTrue(network.paired)
        pauseSync()
        shell("wm size 945x2100")
        shell("settings put system font_scale 2.0")
        shell("cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.threebutton")
        try {
            SystemClock.sleep(600)
            open("scan")
            reveal("手动填地址和配对码")
            shot("small-45b-scanner-end")
            tap("手动填地址和配对码")
            reveal("连接")
            assertNotNull(waitFor("配对码"))
            shot("small-45b-manual-end")
            back()
            waitFor("对准 Mac 上的二维码")
            feed("shiye://pair?base_url=http%3A%2F%2F10.0.2.2%3A18761&code=ZZZZ-ZZZZ")
            reveal("连上")
            tap("连上")
            val refused = "配对码不对，或者过期、用过了。到 Mac 或服务器上重新生成一个。"
            reveal(refused)
            reveal("不是这台")
            swipe(up = true)
            shot("small-45b-confirm-end")
            tap("不是这台")

            open("invite")
            reveal("生成配对码")
            tap("生成配对码")
            reveal("查看手填配对码")
            swipe(up = true)
            shot("small-45c-end", redactQr = true)
            tap("查看手填配对码")
            back()

            val record = Capture.record("P4 小屏选稿", "P4 小屏选稿", "", false, Kind.note).put("version", 2)
            val id = record.str("id")
            val body = (1..7).joinToString("\n") { "手机第 $it 行，核对试产清单后再保存" }
            store.local(record.copy().put("body_text", body))
            val operation = store.action("record", id, json("base_version" to 1, "body_text" to body))
            store.failure(store.pending().single { it.id == operation }, "P4 大字版式",
                record.copy().put("body_text", (1..7).joinToString("\n") { "服务器第 $it 行，先把本次样件整理好" }))
            open("conflict:$id")
            waitFor("这台手机")
            reveal("服务器第 4 行，先把本次样件整理好", contains = true)
            tap("服务器第 4 行，先把本次样件整理好", contains = true)
            reveal("用服务器上的")
            reveal("合在一起改")
            swipe(up = true)
            shot("small-45e-conflict-end")
            tap("合在一起改")
            reveal("存这一版")
            reveal("先不合")
            swipe(up = true)
            shot("small-45e-merge-end")
            tap("先不合")
            reveal("用服务器上的")
            tap("用服务器上的")
            evidence("small-verdict", "360×800 dpi420, font 2.0 and three-button navigation. Scan, invite, choice and merge controls reached after scrolling.")
        } finally {
            shell("settings put system font_scale 1.0")
            shell("wm size reset")
            shell("cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural")
            resumeSync()
        }
    }

}
