package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class P6ReadingTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    // 2026-12-23 是周三。
    private val now = Instant.parse("2026-12-23T06:20:00Z")
    private fun at(time: String, vararg more: Pair<String, Any?>) = json(*more).put("captured_at", time)

    @Test fun markedUnreadDuringTheVisitStaysUnread() {
        val gate = ReadVisitGate("a")
        val record = json("id" to "a", "type" to "article", "summary" to "提炼", "coverage" to "full", "read" to false,
            "key_points" to org.json.JSONArray().put("要点"))
        gate.observe(record)
        assertTrue(gate.shouldAutoMarkRead(record, true, true, true))
        gate.observe(record.copy().put("read", true))
        gate.observe(record)
        assertFalse(gate.shouldAutoMarkRead(record, true, true, true))
    }

    @Test fun relationLeadSaysWhichDayAndHow() {
        assertEquals("接得上你上周五说的", relationLead(at("2026-12-18T03:00:00Z", "audio_id" to "x"), now, zone))
        assertEquals("接得上你昨天记的", relationLead(at("2026-12-22T03:00:00Z", "type" to "idea"), now, zone))
        assertEquals("接得上你周一收的这篇", relationLead(at("2026-12-21T03:00:00Z", "type" to "article"), now, zone))
        assertEquals("接得上你 11 月 3 日记的待办", relationLead(at("2026-11-03T03:00:00Z", "type" to "task"), now, zone))
        assertEquals("接得上你 2025 年 8 月 22 日记的", relationLead(at("2025-08-22T03:00:00Z", "type" to "idea"), now, zone))
        assertEquals("接得上你记的这一页", relationLead(json("type" to "idea"), now, zone))
    }

    @Test fun relationQuotesTheUsersOwnWords() {
        assertEquals("“交班能不能直接口述”",
            relationWords(json("type" to "idea", "title" to "口述交班", "body_text" to "交班能不能直接口述。\n第二行"), "备用"))
        assertEquals("备用", relationWords(json("type" to "idea", "body_text" to "", "original_text" to "清掉了"), "备用"))
        assertEquals("《让交接班少漏一件事》", relationWords(json("type" to "article", "title" to "让交接班少漏一件事"), "备用"))
    }

    @Test fun captureTimeIsReportedFromTheRecord() {
        assertEquals("刚刚收下", capturedWords(at("2026-12-23T06:15:00Z"), now, zone))
        assertEquals("25 分钟前收下", capturedWords(at("2026-12-23T05:55:00Z"), now, zone))
        assertEquals("今天 09:05 收下", capturedWords(at("2026-12-23T01:05:00Z"), now, zone))
        assertEquals("12 月 1 日收下", capturedWords(at("2026-12-01T01:05:00Z"), now, zone))
        assertEquals("", capturedWords(json(), now, zone))
    }

    @Test fun originalInputIsListedOnlyWhenItDiffers() {
        val link = "https://example.test/a"
        assertTrue(originalInputs(json("source_url" to link, "original_text" to link, "body_text" to link)).isEmpty())
        assertEquals(listOf("原始输入" to "看看这个 $link"),
            originalInputs(json("source_url" to link, "original_text" to "看看这个 $link", "body_text" to "看看这个 $link")))
        assertEquals(listOf("记录文字" to "改过的", "原始输入" to "原来的"),
            originalInputs(json("original_text" to "原来的", "body_text" to "改过的")))
    }

    @Test fun rejectedCreateIsRepairedFromTheNewestLocalText() {
        val create = Pending("op", "a", "create", json("original_text" to "旧稿\u0000"), "拒收")
        assertEquals(create, rejectedInput(listOf(create)) { "unsupported_null_character" })
        assertNull(rejectedInput(listOf(create)) { "" })
        val edited = json("id" to "a", "type" to "idea", "body_text" to "后来改过\u0000", "note" to "备注")
        assertEquals("后来改过\uFFFD", repairFields(edited, create).getValue("body_text"))
        val duplicate = Pending("op2", "a", "duplicate", json("original_text" to "补的一句"), "拒收")
        assertEquals("补的一句", repairFields(edited, duplicate).getValue("body_text"))
        val noted = Pending("op3", "a", "duplicate", json("original_text" to "链接", "note" to "这次的备注"), "拒收")
        assertEquals("这次的备注", repairFields(edited, noted).getValue("note"))
    }
}
