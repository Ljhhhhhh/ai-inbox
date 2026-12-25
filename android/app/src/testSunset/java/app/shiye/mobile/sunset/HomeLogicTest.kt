package app.shiye.mobile.sunset

import app.shiye.mobile.DraftAttachment
import app.shiye.mobile.Kind
import app.shiye.mobile.QuickDraft
import app.shiye.mobile.json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
    }
}
