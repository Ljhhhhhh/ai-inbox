package app.fubiao.mobile.sunset

import app.fubiao.mobile.DraftAttachment
import app.fubiao.mobile.Kind
import app.fubiao.mobile.QuickDraft
import app.fubiao.mobile.json
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneId
import java.time.ZonedDateTime

class HomeLogicTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    private val noon = ZonedDateTime.of(2026, 12, 23, 12, 0, 0, 0, zone)
    private val now = noon.toInstant()

    @Test fun slipDisplayAndContentDescription() {
        assertEquals("写一句，或贴个链接" to false, homeSlipDisplay(QuickDraft()))
        assertEquals("第一行草稿" to true, homeSlipDisplay(QuickDraft("\n  第一行草稿 \n第二行")))
        val img = DraftAttachment("f1", "image", "a.jpg", "image/jpeg", 100L, "sha")
        assertEquals("1 个附件，还没收下" to false, homeSlipDisplay(QuickDraft("", attachments = listOf(img))))
        val aud = DraftAttachment("a1", "audio", "a.m4a", "audio/mp4", 100L, "sha", 3000L)
        assertEquals("1 段录音，还没收下" to false, homeSlipDisplay(QuickDraft("", attachments = listOf(aud))))

        assertEquals("写一句，或贴个链接。点一下开始写", homeSlipContentDescription(QuickDraft()))
        assertEquals("没写完：明天早会确认。点一下接着写", homeSlipContentDescription(QuickDraft("明天早会确认\n第二行")))
        assertEquals("没写完：1 个附件，还没收下。点一下接着写", homeSlipContentDescription(QuickDraft("", attachments = listOf(img))))
    }

    @Test fun spokenDaysFollowCalendarBoundaries() {
        fun day(back: Long) = spokenDay(noon.minusDays(back).toInstant().toString(), now, zone)
        assertEquals("今天", day(0))
        assertEquals("昨天", day(1))
        assertEquals("前天", day(2))
        assertEquals("上周六", day(4))
        assertEquals("上周一", day(9))
        assertEquals("12 月 13 日", day(10))
    }

    @Test fun onlyClearTimesBecomeTasks() {
        assertTrue(soundsLikeTask("明天下午三点，给夜班发交接清单", noon))
        assertTrue(soundsLikeTask("20分钟后关火", noon))
        assertTrue(soundsLikeTask("记得晚上给妈妈打电话", noon))
        assertFalse(soundsLikeTask("下午开会讨论了预算", noon))
        assertFalse(soundsLikeTask("晚上的风很舒服", noon))
        assertFalse(soundsLikeTask("看看 https://example.com/15:30", noon))
        assertFalse(soundsLikeTask("周报可以只写三行", noon))
    }

    @Test fun timeWordsAreFoundWhole() {
        fun span(text: String) = timeSpan(text)?.let(text::substring)
        assertEquals("明天下午三点", span("明天下午三点，给夜班发交接清单"))
        assertEquals("明天15:30", span("交清单，明天15:30"))
        assertEquals("下午3点半", span("下午3点半开会"))
        assertNull(span("周报可以只写三行"))
    }

    @Test fun titlesCarryTheirMarks() {
        assertEquals("《让交接班少漏一件事》", marked(json("type" to "article", "title" to "让交接班少漏一件事")))
        assertEquals("“周报只写三行”", marked(json("type" to "idea", "title" to "周报只写三行")))
        assertEquals("核对试产清单", marked(json("type" to "task", "title" to "核对试产清单")))
    }

    @Test fun oldRoutesStillLand() {
        assertEquals(AppState.Home, landing(""))
        assertEquals(AppState.Home, landing("home"))
        assertEquals(AppState.Home, landing("inbox"))
        assertEquals(AppState.Home, landing("review"))
        assertEquals(AppState.Library, landing("library"))
        assertEquals(AppState.Library, landing("archive"))
        assertEquals(AppState.Library, landing("bookmarks"))
        assertEquals("settings", landing("sync"))
        assertEquals("talk:x", landing("conversation:x"))
        assertEquals("detail:x", landing("detail:x"))
        assertEquals("invite:abc", landing("invite:abc"))
        assertEquals("time:t1", landing("time:t1"))
        assertEquals(AppState.Home, landing("unknown:x"))
    }

    @Test fun tabShowsKindMatchesEachTab() {
        for (kind in Kind.entries) assertTrue(tabShowsKind(LibraryTab.All, kind))
        assertTrue(tabShowsKind(LibraryTab.Article, Kind.article))
        assertFalse(tabShowsKind(LibraryTab.Article, Kind.note))
        assertTrue(tabShowsKind(LibraryTab.Idea, Kind.idea))
        assertFalse(tabShowsKind(LibraryTab.Idea, Kind.task))
        assertTrue(tabShowsKind(LibraryTab.Task, Kind.task))
        assertFalse(tabShowsKind(LibraryTab.Task, Kind.note))
        assertTrue(tabShowsKind(LibraryTab.Note, Kind.note))
        assertFalse(tabShowsKind(LibraryTab.Note, Kind.idea))
    }

    @Test fun pullToSearchDampingThresholdAndVoiceBanner() {
        assertEquals(0f, pullSearchDampedDp(0f), 0.001f)
        assertEquals(0f, pullSearchDampedDp(-20f), 0.001f)
        val gentle = pullSearchDampedDp(40f)
        assertTrue(gentle > 0f && gentle < PullToSearchTriggerDp)
        assertFalse(pullSearchReady(gentle))
        assertEquals("继续下拉，找一页或问一句", pullSearchLabel(false))

        val deep = pullSearchDampedDp(160f)
        assertTrue(deep >= PullToSearchTriggerDp && deep <= PullToSearchMaxDp)
        assertTrue(pullSearchReady(deep))
        assertEquals("松手进入搜索", pullSearchLabel(true))

        assertEquals("存为「想法」 · 松手收下", voiceCaptureBannerText(Kind.idea, thinkActive = false, cancelling = false))
        assertEquals("存为「想法」 · 松手收下并主动思考", voiceCaptureBannerText(Kind.idea, thinkActive = true, cancelling = false))
        assertEquals("松开手指，取消录音", voiceCaptureBannerText(Kind.task, thinkActive = true, cancelling = true))
        assertEquals("存为「想法」", voiceCaptureBannerText(Kind.idea, thinkActive = false, cancelling = false, tapped = true))
        assertEquals("存为「想法」 · 收下后主动思考", voiceCaptureBannerText(Kind.idea, thinkActive = true, cancelling = false, tapped = true))
        assertEquals("取消录音", voiceCaptureBannerText(Kind.task, thinkActive = true, cancelling = true, tapped = true))
    }

    private fun task(
        id: String,
        title: String,
        state: String = "scheduled",
        remindAt: String = "",
        proposedAt: String = "",
        tz: String = "Asia/Shanghai",
        archived: Boolean = false,
        deletedAt: String = "",
    ): JSONObject = json(
        "id" to id,
        "type" to "task",
        "title" to title,
        "reminder_state" to state,
        "remind_at" to remindAt,
        "proposed_at" to proposedAt,
        "timezone" to tz,
        "proposed_timezone" to tz,
        "archived" to archived,
        "deleted_at" to deletedAt,
        "captured_at" to now.toString(),
    )

    @Test fun headlineCoversFiveCasesInPriorityOrder() {
        val tToday = ZonedDateTime.of(2026, 12, 25, 10, 24, 0, 0, zone)
        val tNow = tToday.toInstant()

        // 1. 今天到点或将到点：取最早的一条，已过点标「已到期」且 due = true
        val dueToday = task("t1", "交样片", remindAt = tToday.withHour(9).withMinute(30).toInstant().toString())
        val laterToday = task("t2", "取胶卷", remindAt = tToday.withHour(16).withMinute(30).toInstant().toString())
        val yesterdayOverdue = task("t3", "还摄影集", remindAt = tToday.minusDays(1).withHour(17).withMinute(30).toInstant().toString())
        val proposedToday = task("t4", "给面包房打电话", state = "proposed", proposedAt = tToday.withHour(18).withMinute(0).toInstant().toString())

        val h1 = headline(listOf(laterToday, yesterdayOverdue, dueToday, proposedToday), tNow, zone, null)
        assertEquals(SeaHeadlineKind.TodayScheduled, h1.kind)
        assertEquals("已到期", h1.label)
        assertTrue(h1.due)
        assertEquals("09:30", h1.timeText)
        assertEquals("交样片", h1.title)
        assertEquals(3, h1.moreCount)
        assertEquals(listOf(SeaHeadlineAction.Complete, SeaHeadlineAction.Reschedule), h1.actions)
        assertFalse(h1.compact)

        // 今天未过点标「今天的提醒」且 due = false
        val h1b = headline(listOf(laterToday, yesterdayOverdue), tNow, zone, null)
        assertEquals(SeaHeadlineKind.TodayScheduled, h1b.kind)
        assertEquals("今天的提醒", h1b.label)
        assertFalse(h1b.due)
        assertEquals("16:30", h1b.timeText)
        assertEquals(1, h1b.moreCount)

        // 2. 前几天过期的：取最近的一条；昨天写「昨天到期」，更早写「M 月 d 日到期」
        val olderOverdue = task("t5", "旧待办", remindAt = tToday.minusDays(5).withHour(11).withMinute(0).toInstant().toString())
        val h2 = headline(listOf(olderOverdue, yesterdayOverdue, proposedToday), tNow, zone, null)
        assertEquals(SeaHeadlineKind.EarlierOverdue, h2.kind)
        assertEquals("昨天到期", h2.label)
        assertTrue(h2.due)
        assertEquals("17:30", h2.timeText)
        assertEquals("还摄影集", h2.title)
        assertEquals(2, h2.moreCount)

        val h2b = headline(listOf(olderOverdue), tNow, zone, null)
        assertEquals(SeaHeadlineKind.EarlierOverdue, h2b.kind)
        assertEquals("12 月 20 日到期", h2b.label)
        assertEquals("11:00", h2b.timeText)
        assertEquals(0, h2b.moreCount)

        // 3. 今天还没过的建议时间（已过的建议时间和明天的建议时间不算）
        val pastProposed = task("t6", "过期建议", state = "proposed", proposedAt = tToday.withHour(8).withMinute(0).toInstant().toString())
        val tomorrowProposed = task("t7", "明天建议", state = "proposed", proposedAt = tToday.plusDays(1).withHour(9).withMinute(0).toInstant().toString())
        val h3 = headline(listOf(pastProposed, tomorrowProposed, proposedToday), tNow, zone, null)
        assertEquals(SeaHeadlineKind.TodayProposed, h3.kind)
        assertEquals("建议时间", h3.label)
        assertEquals("18:00", h3.timeText)
        assertEquals("给面包房打电话", h3.title)
        assertEquals(listOf(SeaHeadlineAction.ConfirmProposed, SeaHeadlineAction.Reschedule), h3.actions)
        assertEquals(0, h3.moreCount)

        // 4. 刚做完且今天没有别的了；若还有要紧事则不显示 JustDone
        val jd = JustDoneReminder("t1", "交样片")
        val h4 = headline(listOf(pastProposed, tomorrowProposed), tNow, zone, jd)
        assertEquals(SeaHeadlineKind.JustDone, h4.kind)
        assertEquals("交样片", h4.label)
        assertEquals("今天的提醒都完成了", h4.title)
        assertEquals(listOf(SeaHeadlineAction.UndoComplete), h4.actions)
        assertFalse(h4.compact)

        val h4Blocked = headline(listOf(laterToday), tNow, zone, jd)
        assertEquals(SeaHeadlineKind.TodayScheduled, h4Blocked.kind)

        // 5. 都没有：日期 + 「今天没有要提醒的事」，海面缩矮
        val h5 = headline(listOf(tomorrowProposed), tNow, zone, null)
        assertEquals(SeaHeadlineKind.Quiet, h5.kind)
        assertEquals("12 月 25 日  周五", h5.label)
        assertEquals("今天没有要提醒的事", h5.title)
        assertTrue(h5.actions.isEmpty())
        assertTrue(h5.compact)
    }

    @Test fun headlineHandlesMidnightTimezoneArchivedAndDeleted() {
        // 跨零点：23:59 时 23:50 是今天已到期；过零点 00:01 后同一条变成「昨天到期」
        val t2350 = ZonedDateTime.of(2026, 12, 24, 23, 50, 0, 0, zone).toInstant()
        val lateTask = task("late", "发日报", remindAt = t2350.toString())

        val beforeMidnight = ZonedDateTime.of(2026, 12, 24, 23, 59, 0, 0, zone).toInstant()
        val hBefore = headline(listOf(lateTask), beforeMidnight, zone, null)
        assertEquals(SeaHeadlineKind.TodayScheduled, hBefore.kind)
        assertEquals("已到期", hBefore.label)
        assertEquals("23:50", hBefore.timeText)

        val afterMidnight = ZonedDateTime.of(2026, 12, 25, 0, 1, 0, 0, zone).toInstant()
        val hAfter = headline(listOf(lateTask), afterMidnight, zone, null)
        assertEquals(SeaHeadlineKind.EarlierOverdue, hAfter.kind)
        assertEquals("昨天到期", hAfter.label)
        assertEquals("23:50", hAfter.timeText)

        // 换时区：北京 2026-12-25 02:00 对应纽约 2026-12-24 13:00，纽约当天 15:00 的待办仍属今日待办
        val nyZone = ZoneId.of("America/New_York")
        val nyAt = ZonedDateTime.of(2026, 12, 24, 15, 0, 0, 0, nyZone).toInstant()
        val nyTask = task("ny", "纽约会议", remindAt = nyAt.toString(), tz = "America/New_York")
        val shanghai2am = ZonedDateTime.of(2026, 12, 25, 2, 0, 0, 0, zone).toInstant()
        val hNy = headline(listOf(nyTask), shanghai2am, zone, null)
        assertEquals(SeaHeadlineKind.TodayScheduled, hNy.kind)
        assertEquals("今天的提醒", hNy.label)
        assertEquals("15:00", hNy.timeText)

        // 已归档、已删除、已完成、已取消的不算
        val archived = task("a1", "已归档", remindAt = afterMidnight.toString(), archived = true)
        val deleted = task("d1", "已删除", remindAt = afterMidnight.toString(), deletedAt = afterMidnight.toString())
        val completed = task("c1", "已完成", state = "completed", remindAt = afterMidnight.toString())
        val cancelled = task("x1", "已取消", state = "cancelled", remindAt = afterMidnight.toString())
        val hClean = headline(listOf(archived, deleted, completed, cancelled), afterMidnight, zone, null)
        assertEquals(SeaHeadlineKind.Quiet, hClean.kind)
    }

    @Test fun pickHomeRelationSelectsLatestWithinThreeDaysAndRespectsDismissal() {
        val tNow = ZonedDateTime.of(2026, 12, 25, 10, 24, 0, 0, zone).toInstant()
        val oldNote = json(
            "id" to "n1",
            "type" to "note",
            "title" to "海边的慢门参数",
            "body_text" to "海边的慢门参数\n日落后用三脚架，快门调到 2 秒，海面就平静了。",
            "captured_at" to ZonedDateTime.of(2025, 8, 22, 20, 10, 0, 0, zone).toInstant().toString(),
        )
        val deletedNote = json(
            "id" to "n_del",
            "type" to "note",
            "title" to "已删笔记",
            "deleted_at" to tNow.toString(),
            "captured_at" to ZonedDateTime.of(2026, 1, 10, 9, 0, 0, 0, zone).toInstant().toString(),
        )
        fun articleWithRel(id: String, capturedAt: ZonedDateTime, targetId: String, archived: Boolean = false) = json(
            "id" to id,
            "type" to "article",
            "title" to "文章 $id",
            "archived" to archived,
            "captured_at" to capturedAt.toInstant().toString(),
            "analysis" to json(
                "relations" to JSONArray().put(
                    json("item_id" to targetId, "title" to "关联标题", "reason" to "两条都谈到慢门拍海。")
                )
            ),
        )

        val tooOldArt = articleWithRel("a_old", ZonedDateTime.of(2026, 12, 20, 9, 0, 0, 0, zone), "n1")
        val recentArt = articleWithRel("a_recent", ZonedDateTime.of(2026, 12, 25, 9, 52, 0, 0, zone), "n1")
        val deletedTargetArt = articleWithRel("a_bad", ZonedDateTime.of(2026, 12, 25, 10, 0, 0, 0, zone), "n_del")
        val archivedArt = articleWithRel("a_arch", ZonedDateTime.of(2026, 12, 25, 10, 10, 0, 0, zone), "n1", archived = true)

        // 超过 3 天的文章不挑
        assertNull(pickHomeRelation(listOf(tooOldArt, oldNote), tNow, zone))

        // 最新但对方已删、以及已归档的都跳过，落到最近 3 天内最新有效的一篇
        val picked = pickHomeRelation(listOf(tooOldArt, recentArt, deletedTargetArt, archivedArt, oldNote, deletedNote), tNow, zone)
        assertNotNull(picked)
        assertEquals("a_recent", picked!!.articleId)
        assertEquals("n1", picked.relatedId)
        assertEquals("接得上你去年 8 月记的", picked.lead)
        assertEquals("海边的慢门参数", picked.relatedTitle)
        assertEquals("两条都谈到慢门拍海。", picked.reason)
        assertEquals("日落后用三脚架，快门调到 2 秒，海面就平静了。", picked.quote)

        // 已看过或收起后不再出现
        assertNull(pickHomeRelation(listOf(recentArt, oldNote), tNow, zone, dismissedKeys = setOf(picked.key)))
    }

    @Test fun seaAlphasFollowSpec() {
        assertEquals(1f, seaHeadlineAlpha(0f), 0.001f)
        assertEquals(0.5f, seaHeadlineAlpha(0.30f), 0.001f)
        assertEquals(0f, seaHeadlineAlpha(0.60f), 0.001f)
        assertEquals(0f, seaHeadlineAlpha(1f), 0.001f)

        assertEquals(0f, seaTopBarPaperAlpha(0.5f), 0.001f)
        assertEquals(1f, seaTopBarPaperAlpha(1f), 0.001f)
    }

    @Test fun stripCaptureStampKeepsStatusAndTaskMeta() {
        assertEquals("", stripCaptureStampForRow(Kind.idea, "12月24日 16:10"))
        assertEquals("", stripCaptureStampForRow(Kind.note, "2025年8月22日 20:10"))
        assertEquals("没能读到正文", stripCaptureStampForRow(Kind.article, "12月24日 10:30 · 没能读到正文"))
        assertEquals("仅存本机，连接后可转写", stripCaptureStampForRow(Kind.idea, "12月25日 08:12 · 仅存本机，连接后可转写"))
        assertEquals("已过 1 天 · 12月24日 17:30", stripCaptureStampForRow(Kind.task, "已过 1 天 · 12月24日 17:30"))
    }
}
