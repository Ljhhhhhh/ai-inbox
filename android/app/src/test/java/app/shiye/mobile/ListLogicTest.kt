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
    fun inboxCountsFollowTheInboxList() {
        val records = listOf("article", "article", "idea", "task", "note", "future").map { json("type" to it) } +
            json("type" to "idea", "archived" to true) +
            json("type" to "task", "deleted_at" to now.toString())
        assertEquals(mapOf("" to 6, "article" to 2, "idea" to 1, "task" to 1, "note" to 1), inboxCounts(records))
        assertEquals(0, inboxCounts(emptyList())[""])
    }

    @Test
    fun countsAboveThreeDigitsAreCapped() {
        assertEquals("0", countLabel(0))
        assertEquals("999", countLabel(999))
        assertEquals("999+", countLabel(1000))
    }

    @Test
    fun dueTextFollowsReminderState() {
        fun task(state: String, remind: String = "", proposed: String = "") = json(
            "type" to "task", "reminder_state" to state, "timezone" to zone.id, "remind_at" to remind, "proposed_at" to proposed)
        assertEquals("明天 14:00", dueOf(task("scheduled", at(12, 23, 14).toString()), now).text)
        val late = dueOf(task("scheduled", at(12, 22, 9).toString()), now)
        assertEquals("已过 5 小时 · 今天 09:00", late.text)
        assertEquals("已过 2 天 · 20 日 10:00", dueOf(task("scheduled", at(12, 20, 10).toString()), now).text)
        val yesterday = LocalDate.of(2026, 12, 21).atTime(20, 57).atZone(zone).toInstant()
        assertEquals("已过 1 天 · 昨天 20:57", dueOf(task("scheduled", yesterday.toString()), now).text)
        assertEquals("明天 10:00", dueOf(task("scheduled", at(12, 23, 10).toString()), now).text)
        assertTrue(late.warn)
        assertEquals("按 25 日 09:00 提醒？", dueOf(task("proposed", proposed = at(12, 25, 9).toString()), now).text)
        assertFalse(dueOf(task("completed"), now).warn)
        assertEquals("无日期", dueOf(task("unscheduled"), now).text)
    }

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
    fun attentionShowsThreeAndExcludesAllActionableTasksFromDatedRows() {
        fun task(id: String, state: String, time: String = "", archived: Boolean = false) = json(
            "id" to id, "type" to "task", "reminder_state" to state, "archived" to archived,
            "timezone" to zone.id, "remind_at" to time, "proposed_at" to time)
        val records = listOf(
            task("proposed-later", "proposed", at(12, 25, 15).toString()),
            task("next", "scheduled", at(12, 26, 10).toString()),
            task("overdue-recent", "scheduled", at(12, 21, 10).toString()),
            task("done", "completed"),
            task("proposed-soon", "proposed", at(12, 24, 15).toString()),
            task("overdue-first", "scheduled", at(12, 20, 10).toString()),
            task("archived", "scheduled", at(12, 18, 10).toString(), archived = true)
        )
        val split = inboxAttention(records, now)
        assertEquals(listOf("overdue-first", "overdue-recent", "proposed-soon"), split.rows.map { it.str("id") })
        assertEquals(1, split.overflow)
        assertEquals(listOf("next", "done", "archived"), split.dated.map { it.str("id") })
        val completing = inboxAttention(records, now, "overdue-first")
        assertEquals(0, completing.overflow)
        assertTrue(completing.dated.any { it.str("id") == "overdue-first" })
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
