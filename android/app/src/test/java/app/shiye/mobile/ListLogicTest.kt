package app.shiye.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId

class ListLogicTest {
    private val zone = ZoneId.of("Asia/Taipei")
    private fun at(month: Int, day: Int, hour: Int) = LocalDate.of(2026, month, day).atTime(hour, 0).atZone(zone).toInstant()
    private val now = at(12, 22, 14)

    @Test
    fun recordsAreGroupedByCaptureDay() {
        val records = listOf(at(12, 22, 9), at(12, 21, 23), at(12, 21, 1), at(12, 1, 8))
            .mapIndexed { index, time -> json("id" to "$index", "created_at" to time.toString()) }
        val groups = groupByDay(records, now, zone)
        assertEquals(listOf("今天", "昨天", "12 月 1 日"), groups.map { it.first })
        assertEquals(listOf("1", "2"), groups[1].second.map { it.str("id") })
    }

    @Test
    fun dueTextFollowsReminderState() {
        fun task(state: String, remind: String = "", proposed: String = "") = json(
            "type" to "task", "reminder_state" to state, "timezone" to zone.id, "remind_at" to remind, "proposed_at" to proposed)
        assertEquals("明天 14:00", dueOf(task("scheduled", at(12, 23, 14).toString()), now).text)
        val late = dueOf(task("scheduled", at(12, 22, 9).toString()), now)
        assertEquals("已到期 · 今天 09:00", late.text)
        assertTrue(late.warn)
        assertEquals("建议 25 日 09:00 · 待确认", dueOf(task("proposed", proposed = at(12, 25, 9).toString()), now).text)
        assertFalse(dueOf(task("completed"), now).warn)
        assertEquals("无日期", dueOf(task("unscheduled"), now).text)
    }

    @Test
    fun repeatedTitleIsDetected() {
        assertTrue(repeats("用语音做夜班交接，先试一周…", "用语音做夜班交接，先试一周，班长口述。"))
        assertTrue(repeats("核对清单", "核对清单。"))
        assertFalse(repeats("核对清单", "重点确认外壳尺寸"))
        assertFalse(repeats("", "正文"))
    }

    @Test
    fun pairingLinkIsStrict() {
        val link = parsePairingLink("shiye://pair?base_url=https%3A%2F%2Fexample.com%2F&code=K7QF-9M2X")
        assertEquals(PairingLink("https://example.com", "K7QF-9M2X"), link)
        assertNull(parsePairingLink("https://example.com/pair?code=1"))
        assertNull(parsePairingLink("shiye://pair?base_url=ftp%3A%2F%2Fx&code=1"))
        assertNull(parsePairingLink("shiye://pair?base_url=https%3A%2F%2Fa%40b.com&code=1"))
        assertNull(parsePairingLink("shiye://pair?base_url=https%3A%2F%2Fexample.com"))
        assertNull(parsePairingLink("随便一段文字"))
    }

    @Test
    fun invitePayloadAvoidsLoopbackAddresses() {
        val public = "shiye://pair?base_url=https%3A%2F%2Fexample.com&code=A"
        assertEquals(public, pairingPayload(public, "A", "https://other.example"))
        val local = "shiye://pair?base_url=http%3A%2F%2F127.0.0.1%3A8000&code=A"
        assertEquals("shiye://pair?base_url=https%3A%2F%2Fphone.example&code=A", pairingPayload(local, "A", "https://phone.example/"))
        assertNull(pairingPayload(local, "A", "http://localhost:8000"))
    }
}
