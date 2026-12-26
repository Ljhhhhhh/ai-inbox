package app.fubiao.mobile.sunset

import app.fubiao.mobile.RecordSync
import app.fubiao.mobile.json
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.ZoneId
import java.time.ZonedDateTime

class FindLogicTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    private val noon = ZonedDateTime.of(2026, 12, 23, 14, 20, 0, 0, zone)
    private val now = noon.toInstant()

    private fun rec(id: String, type: String, title: String, hoursAgo: Long = 1, vararg extra: Pair<String, Any?>): JSONObject =
        json(
            "id" to id,
            "type" to type,
            "title" to title,
            "original_text" to title,
            "body_text" to title,
            "timezone" to zone.id,
            "reminder_state" to "unscheduled",
            "captured_at" to noon.minusHours(hoursAgo).toInstant().toString(),
            "archived" to false,
            "bookmarked" to false,
            "read" to true
        ).apply { extra.forEach { (k, v) -> put(k, v) } }

    @Test
    fun libraryTabsFilterCorrectly() {
        val list = listOf(
            rec("a1", "article", "文章一", 1),
            rec("i1", "idea", "想法一", 2, "bookmarked" to true),
            rec("t1", "task", "待办一", 3),
            rec("n1", "note", "笔记一", 4),
            rec("ar1", "article", "已归档文章", 5, "archived" to true, "bookmarked" to true),
            rec("d1", "note", "已删除", 6, "deleted_at" to "2026-12-23T00:00:00Z")
        )
        assertEquals(listOf("全部", "阅读", "想法", "待办", "笔记"), LibraryTab.entries.map { it.label })
        assertEquals(0, LibraryTab.indexOf("all"))
        assertEquals(1, LibraryTab.indexOf("article"))
        assertEquals(4, LibraryTab.indexOf("note"))
        assertEquals(0, LibraryTab.indexOf("bookmark"))
        assertEquals(LibraryTab.All, LibraryTab.at(-1))
        assertEquals(LibraryTab.Task, LibraryTab.at(3))
        assertEquals(LibraryTab.Note, LibraryTab.at(99))
        assertEquals(listOf("a1", "i1", "t1", "n1"), filterLibrary(list, "all").map { it.optString("id") })
        assertEquals(listOf("a1"), filterLibrary(list, "article").map { it.optString("id") })
        assertEquals(listOf("i1"), filterLibrary(list, "idea").map { it.optString("id") })
        assertEquals(listOf("t1"), filterLibrary(list, "task").map { it.optString("id") })
        assertEquals(listOf("n1"), filterLibrary(list, "note").map { it.optString("id") })
        // 去掉的旧标签值自动回退到「全部」（不含已归档）
        assertEquals(LibraryTab.All, LibraryTab.from("bookmark"))
        assertEquals(LibraryTab.All, LibraryTab.from("archived"))
        assertEquals(listOf("a1", "i1", "t1", "n1"), filterLibrary(list, "bookmark").map { it.optString("id") })
        assertEquals(listOf("a1", "i1", "t1", "n1"), filterLibrary(list, "archived").map { it.optString("id") })
    }

    @Test
    fun libraryGroupsBySpokenDay() {
        val list = listOf(
            rec("1", "note", "今天一条", 1),
            rec("2", "note", "今天二条", 2),
            rec("3", "note", "昨天一条", 26),
            rec("4", "note", "更早一条", 24 * 12)
        )
        val entries = groupLibrary(list, now, zone)
        val labels = entries.map {
            when (it) {
                is LibraryEntry.Header -> "H:${it.label}"
                is LibraryEntry.Item -> "I:${it.record.optString("id")}"
            }
        }
        assertEquals(listOf("H:今天", "I:1", "I:2", "H:昨天", "I:3", "H:12 月 11 日", "I:4"), labels)
    }

    @Test
    fun rowTitlesFormatVoiceAndMarks() {
        val voice = rec("v1", "note", "语音记录", 1, "audio_id" to "a1", "voice_duration" to 3000L, "transcript" to "")
        assertEquals("一段 0:03 的语音", rowTitle(voice))
        // 第 50—51 页：列表不强加书名号或引号；用户自带书名号或引号时仍支持左悬
        assertEquals("交接班", rowTitle(rec("a1", "article", "交接班")))
        assertEquals("只写三行", rowTitle(rec("i1", "idea", "只写三行")))
        assertTrue(hangsLeft("《交接班》"))
        assertTrue(hangsLeft("“只写三行”"))
        assertFalse(hangsLeft("核对试产清单"))
    }

    @Test
    fun libraryNoteReflectsTruthWithDateTimeAndWithoutKeyPoints() {
        val article = rec("a1", "article", "交接班", 1,
            "summary" to "摘要", "coverage" to "full", "extraction_state" to "succeeded", "read" to false,
            "key_points" to JSONArray(listOf("一", "二", "三", "四")))
        // 未读状态由 ListRowModel.unread 承接，日期行干净只保留日期时间，不再重复「看过了」
        assertEquals(RowNote("12月23日 13:20", false), libraryNote(article, now, zone, true, RecordSync.Synced))
        assertEquals(RowNote("12月23日 13:20", false), libraryNote(article, now, zone, false, RecordSync.Local))

        val failedArticle = rec("a2", "article", "失败文", 1, "extraction_state" to "failed")
        val failedNote = libraryNote(failedArticle, now, zone, true, RecordSync.Synced)
        assertTrue(failedNote.attention)
        assertEquals("12月23日 13:20 · 正文没读到", failedNote.text)

        val task = rec("t1", "task", "发清单", 1,
            "reminder_state" to "scheduled", "remind_at" to noon.plusDays(1).withHour(15).withMinute(0).toInstant().toString())
        assertEquals(RowNote("12月24日 15:00 提醒", false), libraryNote(task, now, zone, true, RecordSync.Synced))

        val undatedTask = rec("t3", "task", "未定时间", 1)
        assertEquals(RowNote("12月23日 13:20 收下", false), libraryNote(undatedTask, now, zone, true, RecordSync.Synced))

        val overdue = rec("t2", "task", "逾期", 5,
            "reminder_state" to "scheduled", "remind_at" to noon.minusMinutes(20).toInstant().toString())
        val overdueNote = libraryNote(overdue, now, zone, true, RecordSync.Synced)
        assertTrue(overdueNote.attention)
        assertEquals("已过 20 分钟 · 12月23日 14:00", overdueNote.text)

        val voice = rec("v1", "note", "语音记录", 1, "audio_id" to "aud1", "transcript" to "")
        assertEquals(RowNote("12月23日 13:20 · 正在转写…", false), libraryNote(voice, now, zone, true, RecordSync.Synced))
        assertEquals(RowNote("12月23日 13:20 · 仅存本机，连接后可转写", false), libraryNote(voice, now, zone, false, RecordSync.Local))

        // 无其他状态的想法只带日期时间
        val plainIdea = rec("i0", "idea", "纯想法", 2)
        assertEquals(RowNote("12月23日 12:20", false), libraryNote(plainIdea, now, zone, true, RecordSync.Synced))

        val bookmarkedIdea = rec("i1", "idea", "点子", 2, "bookmarked" to true)
        assertEquals(RowNote("12月23日 12:20 · 已加书签", false), libraryNote(bookmarkedIdea, now, zone, true, RecordSync.Synced))

        val conflict = rec("n1", "note", "外壳", 2, "attachments" to JSONArray(listOf(json("kind" to "image"))))
        val conflictNote = libraryNote(conflict, now, zone, true, RecordSync.Conflict)
        assertTrue(conflictNote.attention)
        assertEquals("12月23日 12:20 · 两边改得不一样", conflictNote.text)

        // 读屏依次念：类型、未读、标题、提要、分类、日期时间与状态、判断
        val marks = listOf(JudgementMark("标题相符", 1), JudgementMark("无推广", 1))
        assertEquals(
            "阅读，未读，交接班，交接单只留没办完的事。，分类：效率工具，12月23日 13:20，判断：标题相符，无推广",
            rowAccessibilityText(
                app.fubiao.mobile.Kind.article,
                "交接班",
                "12月23日 13:20",
                false,
                excerpt = "交接单只留没办完的事。",
                category = "效率工具",
                judgements = marks,
                unread = true,
            ),
        )
        assertEquals("想法，纯想法，12月23日 12:20", rowAccessibilityText(app.fubiao.mobile.Kind.idea, "纯想法", "12月23日 12:20", false))
        assertEquals("待办，未完成，发清单，12月24日 15:00 提醒", rowAccessibilityText(app.fubiao.mobile.Kind.task, "发清单", "12月24日 15:00 提醒", false))
        assertEquals("待办，已完成，交季度数据，12月23日 15:20 做完", rowAccessibilityText(app.fubiao.mobile.Kind.task, "交季度数据", "12月23日 15:20 做完", true))
        assertEquals("笔记，未知", rowAccessibilityText(app.fubiao.mobile.Kind.from("mystery_kind"), "未知", "", false))
    }

    @Test
    fun matchRangesFindsAndMergesMatches() {
        val ranges = matchRanges("A 版外壳卡扣偏紧，卡扣放宽", "卡扣")
        assertEquals(listOf(5..6, 10..11), ranges)
        assertEquals(listOf(0..4), matchRanges("hello world", "hel llo"))
        assertTrue(matchRanges("没有匹配", "卡扣").isEmpty())
    }

    @Test
    fun localSearchMatchesTitleNoteArchivedAndMessages() {
        val records = listOf(
            rec("1", "note", "A 版外壳卡扣偏紧", 26),
            rec("2", "task", "核对试产清单", 2, "note" to "卡扣先量三个"),
            rec("3", "idea", "卡扣能不能只留一种尺寸", 24 * 10, "archived" to true),
            rec("4", "idea", "周报三行", 20),
            rec("5", "note", "已删卡扣", 1, "deleted_at" to "2026-12-23T00:00:00Z")
        )
        val messages = mapOf(
            "4" to listOf(json("id" to "m1", "role" to "user", "text" to "这里提到了卡扣公差"))
        )
        val hits = localSearch(records, messages, "卡扣", now, zone)
        assertEquals(listOf("1", "3", "2", "4"), hits.map { it.itemId })
        assertTrue(hits.first { it.itemId == "2" }.subtitle.startsWith("补充里写着："))
        assertTrue(hits.first { it.itemId == "3" }.subtitle.contains("已归档"))
        assertEquals("m1", hits.first { it.itemId == "4" }.messageId)

        // 即使归档记录命中的是备注或正文摘录，结果副行也必须明确标出「已归档」
        val archivedNoteMatch = rec("6", "note", "某次巡检", 10, "archived" to true, "note" to "卡扣需要复测")
        val hits2 = localSearch(listOf(archivedNoteMatch), emptyMap(), "卡扣", now, zone)
        assertEquals(1, hits2.size)
        assertTrue(hits2[0].subtitle.contains("已归档"))
        assertTrue(hits2[0].subtitle.contains("补充里写着："))
    }

    @Test
    fun mergeSearchHitsDeduplicatesByItemId() {
        val r1 = rec("1", "note", "A 版外壳卡扣偏紧", 26)
        val r2 = rec("2", "task", "核对试产清单", 2, "note" to "卡扣先量三个")
        val remote = listOf(
            json("item_id" to "1", "item_type" to "note", "title" to "A 版外壳卡扣偏紧", "snippet" to "卡扣偏紧，放宽 0.2 毫米", "field" to "body"),
            json("item_id" to "1", "item_type" to "note", "title" to "A 版外壳卡扣偏紧", "snippet" to "第二条同记录命中", "field" to "title")
        )
        val local = localSearch(listOf(r1, r2), emptyMap(), "卡扣", now, zone)
        val merged = mergeSearchHits(remote, local, mapOf("1" to r1, "2" to r2), now, zone)
        assertEquals(listOf("1", "2"), merged.map { it.itemId })
        assertTrue(merged[0].fromServer)
        assertFalse(merged[1].fromServer)
    }

    @Test
    fun recentSearchesKeepOrderAndCapAtFive() {
        val start = decodeRecentSearches("""["卡扣","交接"]""")
        assertEquals(listOf("卡扣", "交接"), start)
        val next = prependRecentSearch(start, "交接")
        assertEquals(listOf("交接", "卡扣"), next)
        val capped = listOf("一", "二", "三", "四", "五", "六").fold(emptyList<String>(), ::prependRecentSearch)
        assertEquals(listOf("六", "五", "四", "三", "二"), capped)
        assertTrue(decodeRecentSearches("{坏的").isEmpty())
    }

    @Test
    fun askHelpersParseCitationsRoutesAndScope() {
        assertTrue(isQuestionId("00000000-0000-4000-8000-000000000700", false))
        assertTrue(isQuestionId("custom-id", true))
        assertFalse(isQuestionId("卡扣最后放宽多少？", false))

        assertEquals("snapshot:i1/s1|p3", citationRoute(json("item_id" to "i1", "snapshot_id" to "s1", "paragraph_id" to "p3")))
        assertEquals("talk:i1", citationRoute(json("item_id" to "i1", "message_id" to "m1")))
        assertEquals("detail:i1", citationRoute(json("item_id" to "i1")))
        assertNull(citationRoute(json("origin" to "knowledge", "external_ref" to "obsidian://note")))

        assertEquals("翻了 4 页记录，没查知识库", askScopeLine(json("read_scope" to json("items_read" to 4, "knowledge_read" to 0))))
        assertEquals("翻了 2 页记录，也查了 1 份知识库", askScopeLine(json("read_scope" to json("items_read" to 2, "knowledge_read" to 1))))
        assertEquals("查了 4 条记录", askScopeLine(json("read_scope" to json("note" to "查了 4 条记录"))))

        val segs = parseAnswerSegments("放宽 0.2 毫米。[1] 先改 A 版。[2]")
        assertEquals(4, segs.size)
        assertEquals(1, (segs[1] as AnswerSegment.Cite).number)
        assertEquals(2, (segs[3] as AnswerSegment.Cite).number)

        assertEquals("确认：B 版要不要一起改", gapTodoTitle("B 版要不要一起改？"))
    }

    @Test
    fun allTabTodayTodosSelectionOrderNoDuplicatesAndHeadings() {
        val overdueOld = rec("o1", "task", "回质检科的邮件", hoursAgo = 30,
            "reminder_state" to "scheduled", "remind_at" to noon.minusDays(1).withHour(17).withMinute(30).toInstant().toString())
        val overdueRecent = rec("o2", "task", "发日报", hoursAgo = 5,
            "reminder_state" to "scheduled", "remind_at" to noon.minusMinutes(30).toInstant().toString())
        val dueTodayEarly = rec("t1", "task", "核对试产清单", hoursAgo = 2,
            "reminder_state" to "scheduled", "remind_at" to noon.withHour(15).withMinute(0).toInstant().toString())
        val dueTodayLate = rec("t2", "task", "晚间复查", hoursAgo = 26,
            "reminder_state" to "scheduled", "remind_at" to noon.withHour(21).withMinute(0).toInstant().toString())
        val dueTomorrow = rec("f1", "task", "明日交接", hoursAgo = 1,
            "reminder_state" to "scheduled", "remind_at" to noon.plusDays(1).withHour(9).withMinute(30).toInstant().toString())
        val proposedToday = rec("p1", "task", "待确认待办", hoursAgo = 1,
            "reminder_state" to "proposed", "proposed_at" to noon.withHour(16).withMinute(0).toInstant().toString(),
            "proposed_timezone" to zone.id)
        val undated = rec("u1", "task", "买标签纸", hoursAgo = 2)
        val completed = rec("c1", "task", "交季度数据", hoursAgo = 26, "reminder_state" to "completed")
        val cancelled = rec("x1", "task", "已取消待办", hoursAgo = 26, "reminder_state" to "cancelled")
        val archivedDue = rec("ar1", "task", "归档逾期", hoursAgo = 30, "archived" to true,
            "reminder_state" to "scheduled", "remind_at" to noon.minusHours(2).toInstant().toString())
        val noteToday = rec("n1", "note", "今天笔记", hoursAgo = 1)
        val ideaYesterday = rec("i1", "idea", "昨天想法", hoursAgo = 26)

        val records = listOf(dueTomorrow, proposedToday, noteToday, dueTodayEarly, undated, overdueRecent,
            dueTodayLate, completed, cancelled, ideaYesterday, overdueOld, archivedDue)

        val entries = buildLibraryEntries(records, LibraryTab.All, now, zone)
        val flat = entries.map {
            when (it) {
                is LibraryEntry.Header -> "H:${it.label}"
                is LibraryEntry.Item -> "${it.section.name}:${it.record.optString("id")}"
            }
        }
        // 今天要做：逾期最旧在前 -> 今日按时间；不含 proposed/undated/tomorrow/completed/cancelled/archived
        assertEquals(
            listOf(
                "H:今天要做",
                "TodayTodo:o1",
                "TodayTodo:o2",
                "TodayTodo:t1",
                "TodayTodo:t2",
                "H:今天收的",
                "DayGroup:f1",
                "DayGroup:p1",
                "DayGroup:n1",
                "DayGroup:u1",
                "H:昨天",
                "DayGroup:c1",
                "DayGroup:x1",
                "DayGroup:i1",
            ),
            flat,
        )
        // 每条记录只出现一次，绝无重复
        val itemIds = entries.filterIsInstance<LibraryEntry.Item>().map { it.record.optString("id") }
        assertEquals(itemIds.size, itemIds.toSet().size)

        // 无「今天要做」时，该组不出现，且今天标题为「今天」而非「今天收的」
        val noTodayEntries = buildLibraryEntries(listOf(noteToday, proposedToday, dueTomorrow, ideaYesterday), LibraryTab.All, now, zone)
        val headers = noTodayEntries.filterIsInstance<LibraryEntry.Header>().map { it.label }
        assertEquals(listOf("今天", "昨天"), headers)
        assertFalse("今天要做" in headers)
        assertFalse("今天收的" in headers)
    }

    @Test
    fun todayTodoMidnightRolloverAndTimezone() {
        val shanghai = ZoneId.of("Asia/Shanghai")
        val tokyo = ZoneId.of("Asia/Tokyo")
        val newYork = ZoneId.of("America/New_York")

        // 2026-12-23 23:59 上海 = 2026-12-24 00:59 东京 = 2026-12-23 10:59 纽约
        val beforeMidnight = ZonedDateTime.of(2026, 12, 23, 23, 59, 0, 0, shanghai).toInstant()
        val afterMidnight = ZonedDateTime.of(2026, 12, 24, 0, 1, 0, 0, shanghai).toInstant()

        val shanghaiDec24 = rec("sh24", "task", "次日早会", 1,
            "timezone" to shanghai.id,
            "reminder_state" to "scheduled",
            "remind_at" to ZonedDateTime.of(2026, 12, 24, 9, 0, 0, 0, shanghai).toInstant().toString())
        // 午夜前不算今天要做，过了午夜立即进入今天要做
        assertFalse(isTodayTodo(shanghaiDec24, beforeMidnight, shanghai))
        assertTrue(isTodayTodo(shanghaiDec24, afterMidnight, shanghai))

        // 东京时间 2026-12-24 08:00：在上海 23:59 时，东京已经跨入 12 月 24 日，因此按任务时区已是今天要做
        val tokyoDec24 = rec("tk24", "task", "东京晨会", 1,
            "timezone" to tokyo.id,
            "reminder_state" to "scheduled",
            "remind_at" to ZonedDateTime.of(2026, 12, 24, 8, 0, 0, 0, tokyo).toInstant().toString())
        assertTrue(isTodayTodo(tokyoDec24, beforeMidnight, shanghai))

        // 纽约时间 2026-12-24 09:00：在上海 12 月 24 日 00:01 时，纽约还是 12 月 23 日 11:01，因此纽约次日任务尚未到今天
        val nyDec24 = rec("ny24", "task", "纽约早会", 1,
            "timezone" to newYork.id,
            "reminder_state" to "scheduled",
            "remind_at" to ZonedDateTime.of(2026, 12, 24, 9, 0, 0, 0, newYork).toInstant().toString())
        assertFalse(isTodayTodo(nyDec24, afterMidnight, shanghai))

        // 待确认建议（proposed）无论时间是否在今天或已过，都绝不算作已生效的「今天要做」
        val proposedOverdue = rec("p_past", "task", "建议待办", 1,
            "reminder_state" to "proposed",
            "proposed_at" to beforeMidnight.minusSeconds(3600).toString(),
            "proposed_timezone" to shanghai.id)
        assertFalse(isTodayTodo(proposedOverdue, beforeMidnight, shanghai))
    }

    @Test
    fun taskTabGroupsOrderAndEmptyOmission() {
        val tOverdue = rec("o1", "task", "逾期", hoursAgo = 30,
            "reminder_state" to "scheduled", "remind_at" to noon.minusHours(2).toInstant().toString())
        val tToday = rec("t1", "task", "今天", hoursAgo = 2,
            "reminder_state" to "scheduled", "remind_at" to noon.plusHours(2).toInstant().toString())
        val tLater2 = rec("l2", "task", "下周", hoursAgo = 1,
            "reminder_state" to "scheduled", "remind_at" to noon.plusDays(4).toInstant().toString())
        val tLater1 = rec("l1", "task", "明天", hoursAgo = 5,
            "reminder_state" to "scheduled", "remind_at" to noon.plusDays(1).toInstant().toString())
        val tUndatedOld = rec("u1", "task", "旧无期", hoursAgo = 40)
        val tUndatedNew = rec("u2", "task", "新无期", hoursAgo = 3)
        val tProposed = rec("p1", "task", "待确认", hoursAgo = 1,
            "reminder_state" to "proposed", "proposed_at" to noon.plusHours(3).toInstant().toString(),
            "proposed_timezone" to zone.id)
        val tDoneOld = rec("d1", "task", "早做完", hoursAgo = 50,
            "reminder_state" to "completed",
            "reminder_history" to JSONArray(listOf(json("action" to "completed", "at" to noon.minusDays(2).toInstant().toString()))))
        val tCancelledNew = rec("x1", "task", "刚取消", hoursAgo = 40,
            "reminder_state" to "cancelled",
            "reminder_history" to JSONArray(listOf(json("action" to "cancelled", "at" to noon.minusHours(1).toInstant().toString()))))
        val tDoneMid = rec("d2", "task", "昨天做完", hoursAgo = 30,
            "reminder_state" to "completed",
            "reminder_history" to JSONArray(listOf(json("action" to "completed", "at" to noon.minusDays(1).toInstant().toString()))))

        val entries = buildLibraryEntries(
            listOf(tLater2, tDoneOld, tUndatedOld, tToday, tCancelledNew, tProposed, tOverdue, tUndatedNew, tDoneMid, tLater1),
            LibraryTab.Task,
            now,
            zone,
        )
        val flat = entries.map {
            when (it) {
                is LibraryEntry.Header -> "H:${it.label}"
                is LibraryEntry.Item -> "${it.section.name}:${it.record.optString("id")}"
            }
        }
        assertEquals(
            listOf(
                "H:今天要做",
                "TodayTodo:o1",
                "TodayTodo:t1",
                "H:以后",
                "LaterTodo:l1",
                "LaterTodo:l2",
                "H:没定时间",
                "UndatedTodo:p1",
                "UndatedTodo:u2",
                "UndatedTodo:u1",
                "H:做完的",
                "DoneTodo:x1",
                "DoneTodo:d2",
                "DoneTodo:d1",
            ),
            flat,
        )
        // 空组不显示，标题不带计数
        val onlyUndated = buildLibraryEntries(listOf(tUndatedNew), LibraryTab.Task, now, zone)
        assertEquals(listOf("没定时间"), onlyUndated.filterIsInstance<LibraryEntry.Header>().map { it.label })
    }

    @Test
    fun dateTimeAndTodoStateNotesFormatAllStatesWithYearAndTimezone() {
        val overdueYesterday = rec("o1", "task", "回质检科的邮件", hoursAgo = 30,
            "reminder_state" to "scheduled", "remind_at" to noon.minusDays(1).withHour(17).withMinute(30).toInstant().toString())
        assertEquals(
            RowNote("已过 1 天 · 12月22日 17:30", true),
            libraryNote(overdueYesterday, now, zone, true, RecordSync.Synced, section = LibrarySection.TodayTodo),
        )

        val overdueEarlierToday = rec("o2", "task", "晨会纪要", hoursAgo = 5,
            "reminder_state" to "scheduled", "remind_at" to noon.withHour(10).withMinute(0).toInstant().toString())
        assertEquals(
            RowNote("已过 4 小时 · 12月23日 10:00", true),
            libraryNote(overdueEarlierToday, now, zone, true, RecordSync.Synced, section = LibrarySection.TodayTodo),
        )

        val dueLaterToday = rec("t1", "task", "核对试产清单", hoursAgo = 2,
            "reminder_state" to "scheduled", "remind_at" to noon.withHour(15).withMinute(0).toInstant().toString())
        assertEquals(
            RowNote("12月23日 15:00 提醒", false),
            libraryNote(dueLaterToday, now, zone, true, RecordSync.Synced, section = LibrarySection.TodayTodo),
        )

        // 跨年与跨时区
        val tokyoNextYear = rec("tk1", "task", "新年盘点", 1,
            "timezone" to "Asia/Tokyo",
            "reminder_state" to "scheduled",
            "remind_at" to ZonedDateTime.of(2027, 1, 2, 9, 5, 0, 0, ZoneId.of("Asia/Tokyo")).toInstant().toString())
        assertEquals(
            RowNote("2027年1月2日 09:05 提醒", false),
            libraryNote(tokyoNextYear, now, zone, true, RecordSync.Synced),
        )

        // 没定时间 -> 收下时间
        val undated = rec("u1", "task", "买标签纸", hoursAgo = 26)
        assertEquals(
            RowNote("12月22日 12:20 收下", false),
            libraryNote(undated, now, zone, true, RecordSync.Synced, section = LibrarySection.UndatedTodo),
        )

        // proposed -> 暖砂建议时间询问语（不再按逾期锈红标红）
        val proposed = rec("p1", "task", "确认排产", hoursAgo = 1,
            "reminder_state" to "proposed", "proposed_at" to noon.withHour(16).withMinute(0).toInstant().toString(),
            "proposed_timezone" to zone.id)
        val proposedNote = libraryNote(proposed, now, zone, true, RecordSync.Synced, section = LibrarySection.UndatedTodo)
        assertFalse(proposedNote.attention)
        assertEquals("按 12月23日 16:00 提醒？", proposedNote.text)

        // 做完 / 取消：有结束时间用「… 做完」「… 取消」，无结束时间回退收录时间 +「做完了」「取消了」
        val doneWithTime = rec("d1", "task", "交季度数据", hoursAgo = 30,
            "reminder_state" to "completed",
            "reminder_history" to JSONArray(listOf(json("action" to "completed", "at" to noon.minusDays(1).withHour(15).withMinute(20).toInstant().toString()))))
        assertEquals(
            RowNote("12月22日 15:20 做完", false),
            libraryNote(doneWithTime, now, zone, true, RecordSync.Synced, section = LibrarySection.DoneTodo),
        )
        val doneUnknown = rec("d2", "task", "旧完成项", hoursAgo = 26, "reminder_state" to "completed")
        assertEquals(
            RowNote("12月22日 12:20 · 做完了", false),
            libraryNote(doneUnknown, now, zone, true, RecordSync.Synced, section = LibrarySection.DoneTodo),
        )
        val cancelledWithTime = rec("x1", "task", "取消的事", hoursAgo = 30,
            "reminder_state" to "cancelled",
            "reminder_history" to JSONArray(listOf(json("action" to "cancelled", "at" to noon.minusDays(1).withHour(11).withMinute(5).toInstant().toString()))))
        assertEquals(
            RowNote("12月22日 11:05 取消", false),
            libraryNote(cancelledWithTime, now, zone, true, RecordSync.Synced, section = LibrarySection.DoneTodo),
        )
        val cancelledUnknown = rec("x2", "task", "旧取消项", hoursAgo = 26, "reminder_state" to "cancelled")
        assertEquals(
            RowNote("12月22日 12:20 · 取消了", false),
            libraryNote(cancelledUnknown, now, zone, true, RecordSync.Synced, section = LibrarySection.DoneTodo),
        )

        // 跨年收录的文章
        val oldYearNote = rec("old_y", "note", "去年笔记", 1,
            "captured_at" to ZonedDateTime.of(2025, 11, 3, 9, 5, 0, 0, zone).toInstant().toString())
        assertEquals(
            RowNote("2025年11月3日 09:05", false),
            libraryNote(oldYearNote, now, zone, true, RecordSync.Synced),
        )
    }

    @Test
    fun sentenceSplittingHandlesChineseEnglishDecimalsUrlsMarkdownAndNewlines() {
        assertEquals(
            listOf("附上上周的抽检表，问清复检日期。", "再带一份样件！", "需要复测吗？"),
            splitSentences("附上上周的抽检表，问清复检日期。再带一份样件！需要复测吗？"),
        )
        // 小数点不截断
        assertEquals(
            listOf("放宽 0.2 毫米再试一次。", "误差控制在 0.05 以内。"),
            splitSentences("放宽 0.2 毫米再试一次。误差控制在 0.05 以内。"),
        )
        // 英文缩写与小数不截断
        assertEquals(
            listOf("See e.g. Dr. Smith v2.1 notes.", "Second sentence follows."),
            splitSentences("See e.g. Dr. Smith v2.1 notes. Second sentence follows."),
        )
        // URL 内部点号/问号/叹号/分号不截断
        assertEquals(
            listOf("参考 https://example.com/a.html?x=1&y=2!ok;z=3 里的说明。", "然后复查。"),
            splitSentences("参考 https://example.com/a.html?x=1&y=2!ok;z=3 里的说明。然后复查。"),
        )
        // Markdown 标记与列表符号剥离、换行切分、空白折叠
        val md = "## **交接要点**\n- [ ] 先查 `A版`   [外壳尺寸](https://example.com)\n> 再核对 _螺丝规格_；第三步复查"
        assertEquals(
            listOf("交接要点", "先查 A版 外壳尺寸", "再核对 螺丝规格", "第三步复查"),
            splitSentences(md),
        )
    }

    @Test
    fun excerptDeduplicatesTitleRespectsNoDigestAndLongSentences() {
        // 标题完全重复（忽略标点、引号、空格）-> 跳过首句或整行省略
        val onlyRepeat = rec("i1", "idea", "试产排班表要不要按工序拆开", 1,
            "body_text" to "“试产排班表要不要按工序拆开”")
        assertEquals("", extractExcerpt(onlyRepeat))

        // 未截断标题作为首句前缀 -> 取下一句
        val prefixThenNext = rec("n1", "note", "A 版外壳卡扣偏紧", 1,
            "body_text" to "A版外壳卡扣偏紧，需要调整。放宽 0.2 毫米再试一次。")
        assertEquals("放宽 0.2 毫米再试一次。", extractExcerpt(prefixThenNext))

        // 截断标题（以…结尾）作为首句前缀 -> 保留完整首句
        val truncatedTitle = rec("i2", "idea", "试产排班表要不要按工序…", 1,
            "body_text" to "试产排班表要不要按工序拆开，让换线更顺。")
        assertEquals("试产排班表要不要按工序拆开，让换线更顺。", extractExcerpt(truncatedTitle))

        // 无提要的文章绝不回退网页正文或 URL
        val articleNoDigest = rec("a_nodigest", "article", "小工厂的排产笔记", 1,
            "summary" to "",
            "body_text" to "点击关注公众号获取更多干货 https://example.com/post",
            "source_url" to "https://example.com/post")
        assertEquals("", extractExcerpt(articleNoDigest))

        // 长句子完整返回（由 UI 单行省略）
        val longSent = "文章系统分析了中小制造企业在多品种小批量场景下如何把换模时间从四十分钟压缩到十分钟以内并减少首件报废率。"
        val articleLong = rec("a_long", "article", "换模指南", 1, "summary" to "${longSent}第二句不该出现。")
        assertEquals(longSent, extractExcerpt(articleLong))
    }

    @Test
    fun articleJudgementsKeepAllDimensionsInOrderAndExpandShortLabels() {
        fun mk(dim: String, label: String, level: String, levelLabel: String, higher: Boolean? = null): JSONObject =
            json("dimension" to dim, "label" to label, "level" to level, "level_label" to levelLabel).apply {
                if (higher != null) put("higher_is_better", higher)
            }

        // 1 个维度
        val one = rec("a1", "article", "单维文章", 1,
            "assessments" to JSONArray(listOf(mk("clickbait", "标题党", "low", "标题相符"))))
        assertEquals(listOf(JudgementMark("标题相符", 1)), articleJudgements(one))

        // 10 个自定义维度：全部保留、按原序、1-2 字短标签自动拼上维度名
        val tenArr = JSONArray().apply {
            put(mk("clickbait", "标题党", "low", "标题相符"))
            put(mk("advertorial", "推广", "low", "无推广"))
            put(mk("knowledge", "信息密度", "high", "干货密集"))
            put(mk("credibility", "依据", "low", "缺少依据"))
            put(mk("custom_1", "实用性", "high", "高", true))
            put(mk("custom_2", "原创度", "medium", "较强", true))
            put(mk("custom_3", "深度", "high", "极深", true))
            put(mk("custom_4", "风险", "high", "偏高", false))
            put(mk("custom_5", "复现难度", "low", "易", false))
            put(mk("custom_6", "结论清晰度", "high", "结构清晰", true))
        }
        val ten = rec("a10", "article", "十维文章", 1, "assessments" to tenArr)
        val marks = articleJudgements(ten)
        assertEquals(10, marks.size)
        assertEquals(
            listOf("标题相符", "无推广", "干货密集", "缺少依据", "实用性 高", "原创度 较强", "深度 极深", "风险 偏高", "复现难度 易", "结构清晰"),
            marks.map { it.text },
        )
        assertEquals(listOf(1, 1, 1, -1, 1, 0, 1, -1, 1, 1), marks.map { it.tone })

        // 缺 assessments 或非文章 -> 空列表
        assertTrue(articleJudgements(rec("a_none", "article", "无判断")).isEmpty())
        assertTrue(articleJudgements(rec("n_none", "note", "笔记", 1, "assessments" to tenArr)).isEmpty())
    }

    @Test
    fun articleCategoryHandlesPresentBlankSixteenCharsAndLongStatus() {
        val normal = rec("a1", "article", "交接班", 1, "category" to "效率工具", "summary" to "摘要。")
        assertEquals("效率工具", articleCategory(normal))

        val blank = rec("a2", "article", "无分类", 1, "category" to "   ")
        assertEquals("", articleCategory(blank))

        val missing = rec("a3", "article", "缺分类", 1)
        assertEquals("", articleCategory(missing))

        val sixteen = "人工智能与工业自动化工程实践指南"
        assertEquals(16, sixteen.length)
        val longCat = rec("a4", "article", "长分类文章", 1,
            "category" to sixteen,
            "summary" to "摘要。",
            "bookmarked" to true,
            "archived" to true)
        assertEquals(sixteen, articleCategory(longCat))
        val row = buildRowModel(longCat, now, zone, paired = true, sync = RecordSync.Conflict)
        assertEquals(sixteen, row.category)
        assertTrue(row.meta.attention)
        assertTrue(row.meta.text.contains("已归档"))
        assertTrue(row.meta.text.contains("已加书签"))
        assertTrue(row.meta.text.contains("两边改得不一样"))
        assertTrue(row.accessibility.contains("分类：$sixteen"))

        // 非文章绝不显示分类
        val nonArticle = rec("n1", "note", "笔记", 1, "category" to "效率工具")
        assertEquals("", articleCategory(nonArticle))
    }

    @Test
    fun completeAndUndoRestoresScheduledReminderExactly() {
        val futureRemindAt = noon.plusHours(2).toInstant().toString()
        val task = rec("t_undo", "task", "核对试产清单", hoursAgo = 1,
            "reminder_state" to "scheduled",
            "remind_at" to futureRemindAt,
            "timezone" to zone.id)

        val completed = buildTaskChange(task, TaskChange.Complete, now = now)
        assertEquals("completed", completed.next.optString("reminder_state"))
        assertEquals("", completed.next.optString("remind_at"))
        assertEquals("task", completed.opKind)
        assertEquals("done", completed.opBody.optString("status"))
        assertNotNull(completed.undoPayload)

        // 防止重复完成同一条已完成待办
        assertThrows(IllegalStateException::class.java) {
            buildTaskChange(completed.next, TaskChange.Complete, now = now)
        }

        // 撤销后精确恢复 scheduled 状态、原提醒时间与时区，并排入 open + reminder 两条同步操作
        val restored = buildTaskRestore(completed.next, completed.undoPayload!!, completed.undo)
        assertEquals("scheduled", restored.restored.optString("reminder_state"))
        assertEquals(futureRemindAt, restored.restored.optString("remind_at"))
        assertEquals(zone.id, restored.restored.optString("timezone"))
        assertEquals(2, restored.operations.size)
        assertEquals("task", restored.operations[0].first)
        assertEquals("open", restored.operations[0].second.optString("status"))
        assertEquals("reminder", restored.operations[1].first)
        assertEquals(0L, restored.operations[1].second.optLong("base_version", -1L))
        assertEquals(futureRemindAt, restored.operations[1].second.optString("remind_at"))
        assertEquals(zone.id, restored.operations[1].second.optString("timezone"))

        // 重新打开已完成待办，再撤销可回到 completed
        val reopened = buildTaskChange(completed.next, TaskChange.Reopen, now = now)
        assertEquals("unscheduled", reopened.next.optString("reminder_state"))
        val undoReopen = buildTaskRestore(reopened.next, reopened.undoPayload!!, reopened.undo)
        assertEquals("completed", undoReopen.restored.optString("reminder_state"))
    }

    @Test
    fun overdueTodoCompleteAndUndoRestoresToTodayInRust() {
        val overdueAt = noon.minusDays(1).withHour(17).withMinute(30).toInstant().toString()
        val task = rec("t_overdue_undo", "task", "回质检科的邮件", hoursAgo = 26,
            "reminder_state" to "scheduled",
            "remind_at" to overdueAt,
            "timezone" to zone.id,
            "reminder_version" to 3L)

        val completed = buildTaskChange(task, TaskChange.Complete, now = now)
        assertEquals("completed", completed.next.optString("reminder_state"))
        assertFalse(isTodayTodo(completed.next, now, zone))

        // 撤销已逾期待办：原样恢复 remind_at、timezone、scheduled，不留多余 completed 历史
        val restored = buildTaskRestore(completed.next, completed.undoPayload!!, completed.undo)
        assertEquals("scheduled", restored.restored.optString("reminder_state"))
        assertEquals(overdueAt, restored.restored.optString("remind_at"))
        assertEquals(zone.id, restored.restored.optString("timezone"))
        assertTrue(isTodayTodo(restored.restored, now, zone))
        val note = libraryNote(restored.restored, now, zone, paired = true, sync = RecordSync.Synced, section = LibrarySection.TodayTodo)
        assertEquals("已过 1 天 · 12月22日 17:30", note.text)
        assertTrue(note.attention)

        // 同步顺序必须是先 task open，再 reminder（base_version=0，等 open 返回后再读最新 reminder_version）
        assertEquals(2, restored.operations.size)
        assertEquals("task", restored.operations[0].first)
        assertEquals("open", restored.operations[0].second.optString("status"))
        assertEquals("reminder", restored.operations[1].first)
        assertEquals(0L, restored.operations[1].second.optLong("base_version", -1L))
        assertEquals(overdueAt, restored.operations[1].second.optString("remind_at"))
        assertEquals(zone.id, restored.operations[1].second.optString("timezone"))
    }

    @Test
    fun undoSucceedsWhenTimePassesBetweenCompleteAndUndo() {
        val remindAt = noon.plusMinutes(30).toInstant().toString()
        val task = rec("t_pass", "task", "两点前发确认函", hoursAgo = 2,
            "reminder_state" to "scheduled",
            "remind_at" to remindAt,
            "timezone" to zone.id)

        // 完成时仍在未来
        val completed = buildTaskChange(task, TaskChange.Complete, now = now)
        // 撤销时原定时间已经过去
        val later = noon.plusHours(2).toInstant()
        val restored = buildTaskRestore(completed.next, completed.undoPayload!!, completed.undo)
        assertEquals("scheduled", restored.restored.optString("reminder_state"))
        assertEquals(remindAt, restored.restored.optString("remind_at"))
        assertTrue(isTodayTodo(restored.restored, later, zone))
        val note = libraryNote(restored.restored, later, zone, paired = true, sync = RecordSync.Synced, section = LibrarySection.TodayTodo)
        assertTrue(note.attention)
        assertTrue(note.text.startsWith("已过 "))
    }

    @Test
    fun userChoosingPastTimeStillBlockedAndVersionMismatchGuardsUndo() {
        val pastAt = noon.minusMinutes(10).toInstant().toString()
        val openTask = rec("t_pick", "task", "选时间测试", hoursAgo = 1, "reminder_state" to "unscheduled")
        assertThrows(IllegalArgumentException::class.java) {
            buildTaskChange(openTask, TaskChange.Confirm, time = pastAt, zone = zone.id, now = now)
        }
        assertThrows(IllegalArgumentException::class.java) {
            buildTaskChange(openTask, TaskChange.Reschedule, time = pastAt, zone = zone.id, now = now)
        }

        // 409 / 远端同步或二次修改后，旧撤销令牌不再覆盖新状态
        val scheduled = rec("t_409", "task", "冲突测试", hoursAgo = 3,
            "reminder_state" to "scheduled",
            "remind_at" to pastAt,
            "timezone" to zone.id,
            "reminder_version" to 4L)
        val completed = buildTaskChange(scheduled, TaskChange.Complete, now = now)
        // 模拟同步拉回新版本（或 409 冲突后记录已被改回 scheduled 并带新 reminder_version）
        val driftedBySync = JSONObject(completed.next.toString())
            .put("reminder_state", "scheduled")
            .put("remind_at", noon.plusHours(5).toInstant().toString())
            .put("reminder_version", 5L)
        assertThrows(IllegalStateException::class.java) {
            buildTaskRestore(driftedBySync, completed.undoPayload!!, completed.undo)
        }
        // 模拟本地已产生新计划（local_plan 改变）
        val driftedPlan = JSONObject(completed.next.toString()).put("local_plan", "newer-plan")
        assertThrows(IllegalStateException::class.java) {
            buildTaskRestore(driftedPlan, completed.undoPayload!!, completed.undo)
        }
        // 正常撤销的 reminder 操作带 base_version=0，避免在 task open 返回前把旧版本号写死导致自造 409
        val restored = buildTaskRestore(completed.next, completed.undoPayload!!, completed.undo)
        assertEquals(0L, restored.operations[1].second.optLong("base_version", -1L))
    }

    @Test
    fun itemKeysDifferAcrossSectionsAndExcludeIdDefersLanding() {
        val remindAt = noon.plusHours(2).toInstant().toString()
        val open = rec("t_k", "task", "核对清单", hoursAgo = 2,
            "reminder_state" to "scheduled", "remind_at" to remindAt, "timezone" to zone.id)
        val done = rec("t_k", "task", "核对清单", hoursAgo = 2,
            "reminder_state" to "completed",
            "reminder_history" to JSONArray().put(JSONObject().put("action", "completed").put("at", now.toString())))

        val todayItem = buildLibraryEntries(listOf(open), LibraryTab.All, now, zone)
            .filterIsInstance<LibraryEntry.Item>().single()
        val dayItem = buildLibraryEntries(listOf(done), LibraryTab.All, now, zone)
            .filterIsInstance<LibraryEntry.Item>().single()
        val doneTabItem = buildLibraryEntries(listOf(done), LibraryTab.Task, now, zone)
            .filterIsInstance<LibraryEntry.Item>().single()

        assertTrue(todayItem.key != dayItem.key)
        assertTrue(todayItem.key != doneTabItem.key)

        // excludeId 在跨页淡入期间暂隐新条目
        val hidden = buildLibraryEntries(listOf(open), LibraryTab.All, now, zone, excludeId = "t_k")
        assertTrue(hidden.isEmpty())
    }

    @Test
    fun doneTodoInAllSitsByCaptureTimeEvenWhenUpdatedLastInDb() {
        val finishAt = noon.minusMinutes(1).toInstant().toString()
        // 模拟 SQLite INSERT OR REPLACE (rowid DESC) 把刚完成的旧待办排在 records 列表首位
        val doneEarlierToday = rec("t_early_today", "task", "早上收的待办", hoursAgo = 4,
            "reminder_state" to "completed",
            "reminder_history" to JSONArray().put(JSONObject().put("action", "completed").put("at", finishAt)))
        val doneYesterday = rec("t_yest", "task", "昨天收的待办", hoursAgo = 26,
            "reminder_state" to "completed",
            "reminder_history" to JSONArray().put(JSONObject().put("action", "completed").put("at", finishAt)))
        val newerNote = rec("n_new", "note", "刚收的一条笔记", hoursAgo = 1)
        val midIdea = rec("i_mid", "idea", "两小时前的想法", hoursAgo = 2)

        // 刻意把刚完成的两条待办放在输入列表最前面
        val entries = buildLibraryEntries(
            listOf(doneYesterday, doneEarlierToday, newerNote, midIdea),
            LibraryTab.All,
            now,
            zone,
        )
        val headersAndIds = entries.map {
            when (it) {
                is LibraryEntry.Header -> "H:${it.label}"
                is LibraryEntry.Item -> it.record.optString("id")
            }
        }
        // 严格按收录时间倒序排布，完成的待办绝不跳顶
        assertEquals(
            listOf("H:今天", "n_new", "i_mid", "t_early_today", "H:昨天", "t_yest"),
            headersAndIds,
        )
        // 同时仍保留其完成时间展示
        val note = libraryNote(doneEarlierToday, now, zone, paired = true, sync = RecordSync.Synced)
        assertEquals("12月23日 14:19 做完", note.text)
    }

    @Test
    fun articleJudgementSummaryPrioritizesRisksAndHighlights() {
        val mixed = listOf(
            JudgementMark("标题相符", 1),
            JudgementMark("疑似软广", 0),
            JudgementMark("干货密集", 1),
            JudgementMark("部分有据", 0),
            JudgementMark("语气平实", 1),
            JudgementMark("很快过时", -1),
        )
        assertEquals(
            listOf(JudgementMark("很快过时", -1), JudgementMark("疑似软广", 0)),
            articleJudgementSummary(mixed),
        )

        val good = listOf(
            JudgementMark("标题相符", 1),
            JudgementMark("无推广", 1),
            JudgementMark("干货密集", 1),
            JudgementMark("依据充分", 1),
            JudgementMark("语气平实", 1),
            JudgementMark("长期适用", 1),
        )
        assertEquals(
            listOf(JudgementMark("干货密集", 1), JudgementMark("依据充分", 1)),
            articleJudgementSummary(good),
        )

        val baselinesOnly = listOf(
            JudgementMark("标题相符", 1),
            JudgementMark("无推广", 1),
            JudgementMark("语气平实", 1),
        )
        assertEquals(listOf(JudgementMark("整体扎实", 1)), articleJudgementSummary(baselinesOnly))
    }

    @Test
    fun upgradedRowModelsForTaskIdeaNoteAndCollapsibleDone() {
        // 待办：未来 proposed 支持行内确认，过期 proposed 不允许直接确认，done 收起提要
        val futureProposed = rec("tp1", "task", "约老周看样件", 1,
            "reminder_state" to "proposed",
            "proposed_at" to noon.plusHours(3).toInstant().toString(),
            "proposed_timezone" to zone.id)
        val futureModel = buildRowModel(futureProposed, now, zone, paired = true, sync = RecordSync.Synced)
        assertEquals(TaskVisualState.Proposed, futureModel.taskState)
        assertTrue(futureModel.canConfirmTime)

        val pastProposed = rec("tp2", "task", "已过期的建议", 4,
            "reminder_state" to "proposed",
            "proposed_at" to noon.minusHours(1).toInstant().toString(),
            "proposed_timezone" to zone.id)
        val pastModel = buildRowModel(pastProposed, now, zone, paired = true, sync = RecordSync.Synced)
        assertEquals(TaskVisualState.Proposed, pastModel.taskState)
        assertFalse(pastModel.canConfirmTime)

        val doneWithBody = rec("td1", "task", "交季度数据", 5,
            "reminder_state" to "completed",
            "body_text" to "交季度数据\n附上汇总表。")
        val doneModel = buildRowModel(doneWithBody, now, zone, paired = true, sync = RecordSync.Synced)
        assertEquals(TaskVisualState.Done, doneModel.taskState)
        assertEquals("", doneModel.excerpt)

        // 待办分组支持折叠「做完的」
        val collapsedEntries = buildLibraryEntries(listOf(futureProposed, doneWithBody), LibraryTab.Task, now, zone, doneCollapsed = true)
        val doneHeader = collapsedEntries.filterIsInstance<LibraryEntry.Header>().single { it.label == "做完的" }
        assertTrue(doneHeader.collapsible)
        assertTrue(doneHeader.collapsed)
        assertEquals(1, doneHeader.count)
        assertTrue(collapsedEntries.filterIsInstance<LibraryEntry.Item>().none { it.section == LibrarySection.DoneTodo })

        // 想法：推敲续想线索 + 语音时长 + 思考中
        val idea = rec("id1", "idea", "试产排班表要不要按工序拆开", 1,
            "body_text" to "试产排班表要不要按工序拆开\n按人排，换线时总有人闲着。",
            "audio_id" to "aud_1",
            "voice_duration" to 24000L,
            "transcript" to "试产排班表要不要按工序拆开")
        val msgs = listOf(
            json("role" to "user", "text" to "按工序拆会不会太碎？"),
            json("role" to "assistant", "text" to "先在 B 线试一周，看换线空闲时间。"),
        )
        val ideaModel = buildRowModel(idea, now, zone, paired = true, sync = RecordSync.Synced, rounds = 1, messages = msgs)
        assertEquals("0:24", ideaModel.voiceDurationLabel)
        assertEquals(1, ideaModel.discussionRounds)
        assertEquals("续：先在 B 线试一周，看换线空闲时间。", ideaModel.ideaTrail)

        // 笔记：图片缩略图 + PDF 文件微囊
        val note = rec("nt1", "note", "A 版外壳卡扣偏紧", 1,
            "body_text" to "A 版外壳卡扣偏紧\n放宽 0.2 毫米再试一次。",
            "attachments" to JSONArray(listOf(
                json("id" to "img_1", "kind" to "image", "filename" to "a.jpg"),
                json("id" to "img_2", "kind" to "image", "filename" to "b.jpg"),
                json("id" to "doc_1", "kind" to "file", "filename" to "抽检标准_v2.pdf"),
            )))
        val noteModel = buildRowModel(note, now, zone, paired = true, sync = RecordSync.Synced)
        assertEquals("img_1", noteModel.thumbAttachmentId)
        assertEquals(2, noteModel.imageCount)
        assertEquals("抽检标准_v2.pdf", noteModel.firstFileName)
        assertEquals(1, noteModel.fileCount)
        assertTrue(noteModel.accessibility.contains("抽检标准_v2.pdf"))
        assertTrue(noteModel.accessibility.contains("带 2 张图片"))
    }

    private fun describe(entries: List<LibraryEntry>) = entries.map {
        when (it) {
            is LibraryEntry.Header -> "H:${it.label}"
            is LibraryEntry.Item -> it.record.optString("id")
        }
    }

    private fun todayTask(id: String, hours: Long) = rec(id, "task", id, hours,
        "reminder_state" to "scheduled", "remind_at" to noon.plusHours(hours).toInstant().toString())

    @Test fun headlineIsTheFirstRowOfAllAndTaskWithoutHeaderOrDuplicate() {
        val t1 = todayTask("t1", 2)
        val t2 = todayTask("t2", 4)
        val n1 = rec("n1", "note", "普通笔记", 0)

        val all = buildLibraryEntries(listOf(t1, t2, n1), LibraryTab.All, now, zone, headlineId = "t1")
        assertEquals(listOf("t1", "H:今天要做", "t2", "H:今天收的", "n1"), describe(all))
        assertEquals(LibrarySection.SeaHeadline, (all.first() as LibraryEntry.Item).section)

        val task = buildLibraryEntries(listOf(t1, t2, n1), LibraryTab.Task, now, zone, headlineId = "t1")
        assertEquals(listOf("t1", "H:今天要做", "t2"), describe(task))
        assertEquals(all.first().key, task.first().key)

        // 别的类型不受影响
        assertEquals(listOf("H:今天", "n1"), describe(buildLibraryEntries(listOf(t1, n1), LibraryTab.Note, now, zone, headlineId = "t1")))
        // 只有海面那条时，不再带空的小标题
        assertEquals(listOf("t1"), describe(buildLibraryEntries(listOf(t1), LibraryTab.All, now, zone, headlineId = "t1")))
    }

    @Test fun proposedHeadlineMovesToTheTopOfTaskTab() {
        val proposed = rec("p1", "task", "建议时间那条", 3,
            "reminder_state" to "proposed", "proposed_at" to noon.plusHours(3).toInstant().toString())
        val undated = rec("u1", "task", "没定时间", 1)
        val entries = buildLibraryEntries(listOf(undated, proposed), LibraryTab.Task, now, zone, headlineId = "p1")
        assertEquals(listOf("p1", "H:没定时间", "u1"), describe(entries))
    }

    @Test fun headlineRowShowsTheSameClockAsTheSea() {
        val t1 = todayTask("t1", 2)
        assertEquals(headline(listOf(t1), now, zone).timeText, homeSeaRowTime(t1, zone))
    }

    @Test fun landingTargetsTheNewRecordsOwnSlotNeverTheHeadlineRow() {
        val head = todayTask("t1", 2)
        val old = rec("n1", "note", "旧笔记", 3)
        val fresh = rec("n2", "note", "新笔记", 0)
        fun slot(before: List<org.json.JSONObject>, after: List<org.json.JSONObject>): String? {
            val current = buildLibraryEntries(before, LibraryTab.All, now, zone, headlineId = "t1").mapTo(HashSet()) { it.key }
            return landingSlotKey(buildLibraryEntries(after, LibraryTab.All, now, zone, headlineId = "t1"), current, "n2")
        }
        // 同组里排在最前：顶掉原来那条的位置。
        assertEquals("i:DayGroup:n1", slot(listOf(head, old), listOf(head, old, fresh)))
        // 新记录带来小标题：占原来下一条记录的位置。
        val yesterday = rec("y1", "note", "昨天的", 26)
        assertEquals("i:DayGroup:y1", slot(listOf(head, yesterday), listOf(head, yesterday, fresh)))
        // 列表里只有海面那条时，没有现成的位置可借。
        assertEquals(null, slot(listOf(head), listOf(head, fresh)))
    }

    @Test fun failedTranscriptVoiceRowShowsFailureOnce() {
        val failed = rec("v1", "idea", "雨夜录音笔记", 1,
            "original_text" to "",
            "body_text" to "",
            "source_type" to "voice",
            "audio_id" to "aud-1",
            "transcript" to "",
            "transcript_state" to "failed",
            "voice_duration" to 4000L)
        val model = buildRowModel(failed, now, zone, paired = true, sync = RecordSync.Synced)
        val displayMeta = stripCaptureStampForRow(model.kind, model.meta.text)
        assertTrue(model.meta.attention)
        assertEquals("转写没成功", displayMeta)
        assertEquals(1, Regex("转写没成功").findAll(model.accessibility).count())
        // 录音行无提要且无播放错误时，状态只在第二行显示，第三行不重复。
        assertTrue(voiceShowsMetaInSecondLine(hasVoice = true, hasPlaybackError = false, excerpt = model.excerpt, displayMeta = displayMeta))
        // 有播放错误或提要占了第二行时，第三行仍保留转写失败提醒。
        assertFalse(voiceShowsMetaInSecondLine(hasVoice = true, hasPlaybackError = true, excerpt = "", displayMeta = displayMeta))
        assertFalse(voiceShowsMetaInSecondLine(hasVoice = true, hasPlaybackError = false, excerpt = "有提要", displayMeta = displayMeta))
    }
}
