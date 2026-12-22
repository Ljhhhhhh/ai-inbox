package app.shiye.mobile

import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class ReturningUserTest {
    @Test
    fun replayRepairsCachedDateAndLegacyOutboxKeepsOfflineCaptureTime() {
        val offline = "2026-12-20T02:00:00Z"
        val uploaded = "2026-12-22T03:00:00Z"
        val cached = json("id" to "cached", "created_at" to uploaded, "version" to 3)
        val legacyCreate = json("id" to "queued", "created_at" to offline)
        val now = Instant.parse(uploaded)
        val zone = ZoneId.of("Asia/Taipei")
        assertEquals("今天", groupByDay(listOf(cached), now, zone).single().first)

        val replayed = Protocol.item(cached.copy().put("captured_at", offline))
        assertEquals("12 月 20 日", groupByDay(listOf(replayed), now, zone).single().first)
        assertEquals(uploaded, replayed.str("created_at"))
        assertEquals(offline, Protocol.create(legacyCreate, null).str("captured_at"))
        assertEquals(offline, Protocol.create(replayed, null).str("captured_at"))
        assertEquals(offline, legacyCreate.str("created_at"))
        val local = Capture.record("一个想法", "", "", false, Kind.idea)
        assertEquals(local.str("created_at"), local.getString("captured_at"))
    }

    @Test
    fun highlightsPutNegativesFirstAndExcludeRoutineLowScores() {
        fun mark(dimension: String, value: String, caption: String, higherIsBetter: Boolean) = json(
            "dimension" to dimension, "label" to dimension, "level" to value,
            "level_label" to caption, "higher_is_better" to higherIsBetter)
        val article = json("type" to "article", "summary" to "正文提炼", "assessments" to JSONArray(listOf(
            mark("knowledge", "high", "干货密集", true),
            mark("clickbait", "low", "标题相符", false),
            mark("credibility", "low", "缺少依据", true),
            mark("advertorial", "low", "无推广", false),
            mark("emotion", "high", "情绪煽动", false),
            mark("timeliness", "medium", "近期适用", true),
            mark("custom", "high", "容易核实", true)
        )))
        assertEquals(listOf("缺少依据", "情绪煽动"), article.readingHighlights(2).map { it.str("level_label") })
        assertEquals(listOf("缺少依据", "情绪煽动", "干货密集"),
            article.readingHighlights(3).map { it.str("level_label") })
        assertEquals(7, article.assessmentMarks().size)
        assertTrue(article.copy().put("processing_state", "failed").readingHighlights(3).isEmpty())
    }

    @Test
    fun unreadRequiresSupportAndCompletedReadingAnalysis() {
        val item = Protocol.item(json("type" to "article", "analysis" to json("summary" to "正文提炼")))
        assertFalse(item.unread())
        assertFalse(ItemFlag.Read.supported(item))
        assertNull(itemFlagPatch(json("read" to false), item))

        val unread = item.copy().put("read", false)
        assertTrue(unread.unread())
        assertFalse(unread.copy().put("archived", true).unread())
        assertFalse(unread.copy().put("type", "idea").unread())
        assertFalse(unread.copy().put("summary", "").unread())
        assertFalse(unread.copy().put("extraction_state", "failed").unread())
        assertFalse(unread.copy().put("processing_state", "retrying").unread())
        assertTrue(itemFlagPatch(json("read" to true), unread)!!.getBoolean("read"))
        assertFalse(Protocol.create(unread, null).has("read"))
    }

    @Test
    fun bookmarkAndReadMergePendingWritesOverRemoteAndUseLatestVersion() {
        val server = json("id" to "record", "version" to 12, "bookmarked" to false, "read" to true)
        val bookmark = Pending("1", "record", "item_flag", json("bookmarked" to true), "")
        val read = Pending("2", "record", "item_flag", json("read" to false), "")
        val unbookmark = Pending("3", "record", "item_flag",
            json("method" to "PATCH", "body" to json("bookmarked" to false)), "")
        val local = applyPendingItemFlags(server.copy(), listOf(bookmark, read))
        assertTrue(local.getBoolean("bookmarked"))
        assertFalse(local.getBoolean("read"))
        assertFalse(applyPendingItemFlags(server.copy(), listOf(bookmark, unbookmark)).getBoolean("bookmarked"))
        assertEquals(12L, itemFlagPatch(bookmark.payload, local)!!.getLong("base_version"))

        val oldServer = server.copy().apply { remove("read") }
        val oldLocal = applyPendingItemFlags(oldServer.copy(), listOf(bookmark, read))
        assertTrue(oldLocal.getBoolean("bookmarked"))
        assertFalse(oldLocal.has("read"))
        assertFalse(Protocol.create(oldLocal, null).has("bookmarked"))
        assertFalse(applyPendingItemFlags(server.copy(), emptyList()).getBoolean("bookmarked"))
    }

    @Test
    fun discussionCountsOnlyUserMessagesAndDoesNotGuessServerRounds() {
        val item = json("conversation" to json("message_count" to 3))
        val messages = listOf(
            json("role" to "user"), json("role" to "assistant"), json("role" to "user")
        )
        assertEquals("聊过 2 轮", item.discussionLabel(messages))
        assertEquals("聊过", item.discussionLabel(messages.take(1)))
        assertEquals("聊过", item.discussionLabel(emptyList()))
        assertEquals("", json().discussionLabel(emptyList()))
    }

    @Test
    fun rowActionsReflectBookmarkReadAndArchiveAvailability() {
        val item = json("type" to "article", "summary" to "正文提炼", "read" to false)
        assertEquals(listOf(RecordRowAction.AddBookmark, RecordRowAction.MarkRead, RecordRowAction.Archive), item.rowActions())
        val saved = item.copy().put("bookmarked", true).put("read", true)
        assertEquals(listOf(RecordRowAction.RemoveBookmark, RecordRowAction.MarkUnread, RecordRowAction.Archive), saved.rowActions())
        assertEquals(listOf(RecordRowAction.RemoveBookmark, RecordRowAction.Restore),
            saved.copy().put("archived", true).rowActions())
        val basicActions = listOf(RecordRowAction.AddBookmark, RecordRowAction.Archive)
        assertEquals(basicActions, item.copy().apply { remove("read") }.rowActions())
        assertEquals(basicActions, item.copy().put("processing_state", "failed").rowActions())
        assertEquals(basicActions, item.copy().put("type", "task").rowActions())
    }

    @Test
    fun readingRetryUsesAnalysisOnlyWhenServerHasBodySnapshot() {
        val failed = json("type" to "article", "source_url" to "https://example.org", "processing_state" to "failed")
        assertEquals("extract", readingRetryStage(failed))
        assertEquals("analyze", readingRetryStage(failed.copy().put("snapshot_id", "body")))
        assertEquals("analyze", readingRetryStage(failed.copy().put("snapshot_id", "body").put("source_url", "")))
        assertEquals("analyze", readingRetryStage(failed.copy().put("snapshot_id", "body").put("processing_state", "cancelled")))
        assertNull(readingRetryStage(failed.copy().put("source_url", "")))
        val completed = failed.copy().put("snapshot_id", "body").put("processing_state", "idle")
        assertNull(readingRetryStage(completed))
        assertEquals("analyze", readingRetryStage(completed, legacyAnalysis = true))
    }
}
