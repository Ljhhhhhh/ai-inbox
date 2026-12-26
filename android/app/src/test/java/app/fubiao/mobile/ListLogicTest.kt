package app.fubiao.mobile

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
    fun yesterdayAndTomorrowFollowReminderTimezoneAcrossYearBoundary() {
        val start = LocalDate.of(2027, 1, 1).atTime(0, 30).atZone(zone).toInstant()
        val yesterday = LocalDate.of(2026, 12, 31).atTime(23, 55).atZone(zone).toInstant()
        val tomorrow = LocalDate.of(2027, 1, 2).atTime(10, 0).atZone(zone).toInstant()
        assertEquals("昨天 23:55", TodoTime.short(yesterday, start, zone))
        assertEquals("已过 1 天", TodoTime.relative(yesterday, start, zone))
        assertEquals("明天 10:00", TodoTime.short(tomorrow, start, zone))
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

    @Test
    fun partialCoverageNoticeSupportsLegacyCachedRecordsAndFallback() {
        val legacyRaw = json("coverage" to "partial", "extraction_state" to "partial",
            "extraction_error" to "没有识别到口播，以下依据画面提炼。",
            "extraction" to json("state" to "partial", "message" to "没有识别到口播，以下依据画面提炼。"))
        assertEquals("没有识别到口播，以下依据画面提炼。", legacyRaw.partialCoverageNotice())

        val legacyOnlyErrorKey = json("coverage" to "partial", "extraction_state" to "partial",
            "extraction_error" to "没有识别到口播，以下依据画面提炼。")
        assertEquals("没有识别到口播，以下依据画面提炼。", legacyOnlyErrorKey.partialCoverageNotice())

        val reasonOnly = json("coverage" to "partial", "reading_reason" to "未识别到有效人声，以下依据画面提炼。")
        assertEquals("未识别到有效人声，以下依据画面提炼。", reasonOnly.partialCoverageNotice())

        val missingReason = json("coverage" to "partial")
        assertEquals(DEFAULT_PARTIAL_NOTICE, missingReason.partialCoverageNotice())
    }
}
