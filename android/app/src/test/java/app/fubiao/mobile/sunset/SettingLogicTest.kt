package app.fubiao.mobile.sunset

import java.io.File
import app.fubiao.mobile.ApiError
import app.fubiao.mobile.Pending
import app.fubiao.mobile.decodeLuminance
import app.fubiao.mobile.json
import app.fubiao.mobile.parsePairingLink
import app.fubiao.mobile.str
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.URI
import java.time.ZoneId
import java.time.ZonedDateTime

class SettingLogicTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    private val now = ZonedDateTime.of(2026, 12, 23, 12, 0, 0, 0, zone).toInstant()
    private fun at(hours: Long) = now.plusSeconds(hours * 3600).toString()

    private fun op(kind: String, payload: JSONObject = JSONObject(), error: String = "") =
        Pending("op-$kind-${payload.length()}", "item", kind, payload, error)

    @Test fun aNewPageIsOneSentence() {
        val ops = listOf(op("create"), op("reminder", json("remind_at" to at(3))), op("delivery"))
        assertEquals(listOf("新记的一页，还没传上去"), pendingLines(ops, now, zone))
    }

    @Test fun queuedRequestsAreReadInBothShapes() {
        val frozen = op("reminder", json("method" to "PUT", "body" to json("remind_at" to at(8))))
        assertEquals("改到今天 20:00，别的设备还不知道", pendingLine(frozen, now, zone))
        assertEquals("取消了提醒，别的设备还不知道", pendingLine(op("reminder", json("base_version" to 1)), now, zone))
        assertEquals("改过的正文、备注还没传上去", pendingLine(op("record", json("body_text" to "a", "note" to "b")), now, zone))
    }

    @Test fun oldAlarmIsMentionedOnlyWhenTheServerHadOne() {
        val history = JSONArray().put(json("action" to "confirmed", "remind_at" to at(3))).put(json("action" to "rescheduled", "remind_at" to at(8)))
        val record = json("reminder_version" to 1, "reminder_history" to history)
        val change = op("reminder", json("remind_at" to at(8)))
        assertEquals("那边 15:00 仍可能响", staleAlarm(listOf(change), record, now, zone))
        // 改过两次就说不准原来几点了。
        assertEquals("别的设备上原来的提醒仍可能响", staleAlarm(listOf(change, change), record, now, zone))
        assertNull(staleAlarm(listOf(change), json("reminder_version" to 0), now, zone))
        assertNull(staleAlarm(listOf(op("record")), record, now, zone))
        // 原来的时间已经过了，就不会再响。
        assertNull(staleAlarm(listOf(change), record, now.plusSeconds(5 * 3600), zone))
    }

    @Test fun interruptedConnectionsAreNotReportedAsRefusals() {
        assertNull(failureLine("连接中断，本机副本已保留。", false))
        assertEquals("服务器没收：标题太长", failureLine("标题太长", true))
    }

    @Test fun pendingWhySeparatesErrorAndKeptSentence() {
        assertEquals(
            "服务端返回 HTTP 503。都存在这台手机里。",
            pendingWhy(paired = true, everPaired = true, recovery = false, online = true, error = "服务端返回 HTTP 503", conflicts = 0, rejected = false)
        )
        assertEquals(
            "请求超时。都存在这台手机里。",
            pendingWhy(paired = true, everPaired = true, recovery = false, online = true, error = "请求超时。", conflicts = 0, rejected = false)
        )
        assertEquals(
            "服务端返回 HTTP 503！都存在这台手机里。",
            pendingWhy(paired = true, everPaired = true, recovery = false, online = true, error = "服务端返回 HTTP 503！", conflicts = 0, rejected = false)
        )
        assertEquals(
            "在排队，会自动传。都存在这台手机里。",
            pendingWhy(paired = true, everPaired = true, recovery = false, online = true, error = "部分操作未同步", conflicts = 0, rejected = false)
        )
    }

    @Test fun settingsStatusNeverClaimsDoneWhileSomethingIsLeft() {
        fun status(paired: Boolean = true, online: Boolean = true, error: String = "", waiting: Int = 0, synced: String = "3 分钟前") =
            syncStatus(paired, paired, false, online, error, 0, waiting, synced)
        assertEquals(SyncStatus("都传完了", "3 分钟前同步过，连着你自己的服务器"), status())
        assertEquals("还有 2 条没传完", status(waiting = 2).title)
        assertEquals("同步遇到问题", status(error = "出错了").title)
        assertEquals("手机没有网络", status(online = false).title)
        assertEquals("只在这台手机上", status(paired = false).title)
        assertEquals("还没同步过", status(synced = "").title)
    }

    @Test fun conflictShowsOnlyWhatDiffersAndSaysWhatIsKept() {
        val mine = pendingPatch(listOf(
            op("record", json("method" to "PATCH", "body" to json("base_version" to 1, "body_text" to "手机一", "title" to "手机标题"))),
            op("record", json("base_version" to 2, "body_text" to "手机二"))))
        assertEquals("手机二", mine.str("body_text"))
        val server = json("body_text" to "服务器", "title" to "手机标题", "archived" to false,
            "conflicts" to JSONArray().put(json("field" to "body_text", "text" to "手机二")))
        val changed = differences(mine, server)
        assertEquals(listOf("body_text"), changed.map { it.key })
        assertEquals("手机二\n服务器", changed.single().merged())
        assertTrue(keptOnServer(changed.single(), server))
        assertEquals("服务器上那版会被手机上的换掉，不另存。", fate(true, changed, server))
        assertTrue("另存了一份" in fate(false, changed, server))
        // 冲突之后才写的内容服务器上没有副本，要说会丢。
        assertTrue("会丢掉" in fate(false, changed, json("body_text" to "服务器")))
    }

    @Test fun archivedOnlyDifferenceIsInWords() {
        val changed = differences(json("archived" to true), json("archived" to false)).single()
        assertEquals("归档了", changed.show(changed.mine))
        assertEquals("没归档", changed.show(changed.theirs))
        assertFalse(changed.editable)
    }

    @Test fun aPastReschedulingCannotBeKept() {
        assertFalse(draftStillPossible(json("draft_action" to "rescheduled", "draft_remind_at" to at(-1)), now))
        assertTrue(draftStillPossible(json("draft_action" to "rescheduled", "draft_remind_at" to at(1)), now))
        assertTrue(draftStillPossible(json("draft_action" to "unscheduled"), now))
    }

    @Test fun connectFailuresSayWhatToDo() {
        fun api(status: Int, code: String) = ApiError(status, json("error" to json("code" to code, "message" to "原话")))
        assertTrue("配对码" in connectFailure(api(403, "pairing_code_invalid")))
        assertEquals("原话", connectFailure(api(429, "rate_limited")))
        assertTrue("没有浮标服务" in connectFailure(api(404, "not_found")))
        assertTrue("HTTP 501" in connectFailure(ApiError(501, json())))
        assertTrue("连不上" in connectFailure(IOException("Connection refused")))
        assertEquals("此安装已绑定另一台服务器。", connectFailure(IllegalArgumentException("此安装已绑定另一台服务器。")))
        val syntax = runCatching { URI("https://a b") }.exceptionOrNull()!!
        assertTrue("地址的写法不对" in connectFailure(syntax))
    }

    @Test fun pairingQrCodesSurviveTheCameraPath() {
        val content = "shiye://pair?base_url=https%3A%2F%2Fexample.com&code=K7QF-9M2X"
        val matrix = QRCodeWriter().encode(content, BarcodeFormat.QR_CODE, 320, 320)
        val frame = ByteArray(320 * 320) { if (matrix[it % 320, it / 320]) 0 else -1 }
        val link = parsePairingLink(decodeLuminance(frame, 320, 320)!!)!!
        assertEquals("https://example.com", link.baseUrl)
        assertEquals("K7QF-9M2X", link.code)
        assertEquals("example.com", shownAddress(link.baseUrl))
        assertEquals("http://10.0.2.2:1", shownAddress("http://10.0.2.2:1/"))
    }

    @Test fun countdownRoundsUpAndNewDevicesAreNoticed() {
        assertEquals("10:00", countdown(CodeLife))
        assertEquals("9:59", countdown(CodeLife - 1000))
        assertEquals("0:00", countdown(-5))
        fun device(id: String, paired: String, current: Boolean = false) = json("id" to id, "paired_at" to paired, "is_current" to current)
        val before = deviceStamps(listOf(device("self", "1", true), device("mac", "1")))
        assertNull(newcomer(before, listOf(device("self", "1", true), device("mac", "1"))))
        assertEquals("new", newcomer(before, listOf(device("mac", "1"), device("new", "2")))!!.str("id"))
        // 同一台设备重新配对也算连上。
        assertEquals("mac", newcomer(before, listOf(device("mac", "3")))!!.str("id"))
    }

    /** 从 [start]（左括号的位置）取出这次调用的顶层参数。 */
    private fun arguments(source: String, start: Int): List<String> {
        val out = mutableListOf<String>()
        val current = StringBuilder()
        var depth = 0
        var quoted = false
        for (index in start until source.length) {
            val c = source[index]
            if (c == '"' && source[index - 1] != '\\') quoted = !quoted
            if (!quoted) {
                if (c in "([{" && depth++ == 0) continue
                if (c in ")]}" && --depth == 0) return out + current.toString().trim()
                if (c == ',' && depth == 1) {
                    out += current.toString().trim()
                    current.clear()
                    continue
                }
            }
            current.append(c)
        }
        return out
    }

    private fun queuedKinds(): Set<String> {
        // 每种入队写法里，操作种类是第几个参数。
        val calls = mapOf("network.queue(" to 4, "store.action(" to 0, "db.enqueue(" to 0)
        val dir = File("src/main/java/app/fubiao/mobile")
        return dir.walk().filter { it.extension == "kt" }.toList().flatMap { file ->
            val source = file.readText()
            calls.flatMap { (call, position) ->
                Regex(Regex.escape(call)).findAll(source).map { match ->
                    val args = arguments(source, match.range.last)
                    args.getOrNull(position).orEmpty().also { assertTrue("${file.name}: $args", it.isNotBlank()) }
                }.toList()
            }
        }.filter { it.startsWith('"') }.map { it.trim('"') }.toSet()
    }

    /** 新增入队种类时必须在 pendingLine 里补一句，待传页才说得清是什么没传上去。 */
    @Test fun everyQueuedKindHasItsOwnPlainSentence() {
        val scanned = queuedKinds()
        assertTrue("没有扫到入队代码：$scanned", scanned.containsAll(listOf("create", "record", "duplicate", "task", "reminder",
            "processing", "message", "question", "memory", "delivery", "skill", "skill_exit")))
        // 扫描认不出的写法：种类放在变量里，或经接收者调用；review 可能还留在旧版本的待传队列里。
        val kinds = scanned + setOf("manual", "delete", "message_retry", "review")
        val generic = pendingLine(op("从没见过的种类"), now, zone)
        kinds.forEach { assertNotEquals(it, generic, pendingLine(op(it), now, zone)) }
    }
}
