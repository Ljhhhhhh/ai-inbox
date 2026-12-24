package app.shiye.mobile

import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

class TodoLogicTest {
    private val zone = ZoneId.of("Asia/Taipei")
    private fun at(day: Int, hour: Int, minute: Int = 0): Instant =
        LocalDate.of(2026, 12, day).atTime(hour, minute).atZone(zone).toInstant()

    // 2026-12-22 是星期二。
    private val now = at(22, 14, 13)

    private fun task(id: String, state: String, remindAt: Instant? = null, proposedAt: Instant? = null) = json(
        "id" to id, "type" to "task", "title" to id, "reminder_state" to state, "timezone" to zone.id,
        "remind_at" to remindAt?.toString().orEmpty(), "proposed_at" to proposedAt?.toString().orEmpty()
    )

    @Test
    fun headlineAndRelativeText() {
        assertEquals("今天 20:50", TodoTime.headline(at(22, 20, 50), now, zone))
        assertEquals("明天 15:00", TodoTime.headline(at(23, 15), now, zone))
        assertEquals("12 月 28 日 14:30", TodoTime.headline(at(28, 14, 30), now, zone))
        assertEquals("6 小时 37 分后", TodoTime.relative(at(22, 20, 50), now, zone))
        assertEquals("6 天后", TodoTime.relative(at(28, 14, 30), now, zone))
        assertEquals("已过 25 分钟", TodoTime.relative(at(22, 13, 48), now, zone))
        assertEquals("已过 3 小时", TodoTime.relative(at(22, 11, 0), now, zone))
        assertEquals("刚刚到期", TodoTime.relative(now, now, zone))
        assertEquals("台北时间", TodoTime.zoneName(zone))
        assertEquals("12 月 22 日 星期二 · 台北时间", TodoTime.dateLine(at(22, 20, 50), zone))
    }

    @Test
    fun pickedTimeStaysInFuture() {
        val current = now.atZone(zone)
        fun t(day: Int, hour: Int, minute: Int = 0) = at(day, hour, minute).atZone(zone)
        assertEquals(at(23, 15), TimePick.initial(at(23, 15), current).toInstant())
        assertEquals(at(22, 15, 13), TimePick.initial(at(22, 9), current).toInstant())
        assertEquals(t(22, 18), TimePick.bump(t(22, 9), current))
        assertEquals(t(22, 21), TimePick.bump(t(22, 9), t(22, 20, 30)))
        assertEquals(t(23, 9), TimePick.on(t(23, 0).toLocalDate(), null, current))
        assertEquals(t(22, 15), TimePick.on(current.toLocalDate(), t(23, 15), current))
        assertEquals(t(22, 15, 5), TimePick.nudge(t(22, 15, 2), 1, current))
        assertEquals(t(22, 15), TimePick.nudge(t(22, 15, 2), -1, current))
        assertEquals(t(23, 15), TimePick.ruler(0.5f, t(23, 8).toLocalDate(), current))
        assertEquals(t(23, 23, 45), TimePick.ruler(1f, t(23, 8).toLocalDate(), current))
    }

    @Test
    fun timeWrittenInChineseIsRecognised() {
        val current = at(22, 14, 13).atZone(zone)
        fun read(text: String) = Capture.suggested(text, current)?.toInstant()
        assertEquals(at(23, 15), read("明天下午三点交清单"))
        assertEquals(at(23, 17, 30), read("明天下午五点半开会"))
        assertEquals(at(22, 20), read("今晚8点打电话"))
        assertNull(read("还有三点要改"))
    }

    @Test
    fun draftTimeFollowsTextUntilPickedByHand() {
        val current = at(22, 14, 13).atZone(zone)
        val draft = QuickDraft(text = "明天下午三点交清单", chosen = Kind.task)
        assertEquals(at(23, 15), draft.reminder(current))
        assertEquals(at(24, 9), draft.copy(remindAt = at(24, 9).toString()).reminder(current))
        assertNull(draft.copy(remindOff = true).reminder(current))
        assertEquals(draft.copy(remindOff = true), QuickDraft.decode(draft.copy(remindOff = true).encode()))
    }

    @Test
    fun groupsFollowTimeAndState() {
        val records = listOf(
            task("done", "completed"),
            task("later", "scheduled", at(28, 14, 30)),
            task("next", "scheduled", at(23, 15)),
            task("tonight", "scheduled", at(22, 20, 50)),
            task("soon", "scheduled", at(22, 15)),
            task("late", "scheduled", at(22, 11)),
            task("maybe", "proposed", proposedAt = at(23, 15)),
            task("none", "unscheduled"),
            json("id" to "note", "type" to "note")
        )
        val sections = todoSections(records, now)
        assertEquals(
            listOf(TodoGroup.Overdue, TodoGroup.Proposed, TodoGroup.Today, TodoGroup.Tomorrow, TodoGroup.Later,
                TodoGroup.Undated, TodoGroup.Done),
            sections.map { it.first }
        )
        assertEquals(listOf("soon", "tonight"), sections[2].second.map { it.str("id") })
        assertTrue(TodoGroup.Done.collapsed)
    }

    @Test
    fun shortTimeForButtonsAndRows() {
        assertEquals("今天 20:50", TodoTime.short(at(22, 20, 50), now, zone))
        assertEquals("明天 15:00", TodoTime.short(at(23, 15), now, zone))
        assertEquals("25 日 09:00", TodoTime.short(at(25, 9), now, zone))
        val january = LocalDate.of(2027, 1, 3).atTime(9, 0).atZone(zone).toInstant()
        assertEquals("2027 年 1 月 3 日 09:00", TodoTime.short(january, now, zone))
    }

    @Test
    fun cardReflectsRegistrationAndExpiry() {
        val record = task("a", "scheduled", at(22, 20, 50))
        val registered = reminderCardModel(record, now, canNotify = true, alarm = "x:registered", setup = "", delivered = false)
        assertEquals("本机已设提醒", registered.status)
        assertEquals("今天 20:50", registered.headline)
        assertEquals("6 小时 37 分后", registered.relative)

        val silent = reminderCardModel(record, now, canNotify = false, alarm = "", setup = "registered", delivered = false)
        assertEquals("目前只在应用内提醒", silent.status)
        assertTrue(silent.offerNotifications)

        val expired = reminderCardModel(record, at(22, 21, 15), canNotify = true, alarm = "", setup = "", delivered = true)
        assertEquals("提醒时间到了", expired.status)
        assertEquals("已过 25 分钟", expired.relative)
        assertEquals("已送达", expired.note)
        assertTrue(expired.warm)
    }

    @Test
    fun cardForProposedEmptyAndFinished() {
        val proposed = reminderCardModel(task("p", "proposed", proposedAt = at(23, 15)), now, true, "", "", false)
        assertEquals("待确认", proposed.status)
        assertEquals("明天 15:00", proposed.headline)

        val empty = reminderCardModel(task("u", "unscheduled"), now, true, "", "", false)
        assertEquals("还没有提醒时间", empty.title)
        assertNull(empty.headline)

        val done = task("d", "completed").put("reminder_history", JSONArray()
            .put(json("action" to "confirmed", "remind_at" to at(22, 20, 50).toString()))
            .put(json("action" to "completed", "remind_at" to "")))
        val card = reminderCardModel(done, now, true, "", "", false)
        assertEquals("已完成", card.status)
        assertEquals("今天 20:50", card.headline)
        assertTrue(card.done)
    }

    @Test
    fun historyNamesServerActions() {
        assertEquals("提醒时间到了", historyLabel("due", "", false))
        assertEquals("取消提醒", historyLabel("cancelled", "", false))
        assertEquals("取消事项", historyLabel("cancelled", "", true))
        assertEquals("提醒已更新", historyLabel("something_new", "", false))
    }

    @Test
    fun listGroupsByReminderTimezone() {
        // 台北 12-23 00:30 对纽约仍是 12-22。
        val record = task("ny", "scheduled", at(23, 0, 30)).put("timezone", "America/New_York")
        assertEquals(TodoGroup.Today, todoSections(listOf(record), at(22, 23, 0)).single().first)
    }
}
