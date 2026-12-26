package app.fubiao.mobile.sunset

import app.fubiao.mobile.json
import app.fubiao.mobile.str
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class ReadPagesTest {
    @Test fun workingRetryTakesPriorityOverTheOldFailure() {
        val item = json("extraction_state" to "failed", "processing_state" to "retrying",
            "processing" to json("stage" to "extract"), "snapshot_id" to "historic")
        assertEquals(ReadingState.Fetching, readingState(item, true, false))
        item.put("processing_state", "failed")
        assertEquals(ReadingState.NoBody, readingState(item, true, false))
        assertEquals(ReadingState.Fetching, readingState(item, true, true))
    }

    @Test fun changedSnapshotMakesAnalysisStaleAndManualSourceNeedsNewBody() {
        val item = json("type" to "article", "summary" to "旧正文的提炼", "coverage" to "full",
            "snapshot_id" to "replacement", "analysis" to json("snapshot_id" to "historic"),
            "extraction" to json("manual" to true))
        assertEquals(ReadingState.Stale, readingState(item, true, false))
        assertNull(retryReadingStage(item, ReadingState.Stale))
        item.put("snapshot_id", "historic")
        assertEquals(ReadingState.Ready, readingState(item, false, false))
    }

    @Test fun onlyTheRequestedVersionCanSupplyQuotedParagraphs() {
        val item = json("snapshot_id" to "new", "snapshot_id_cached" to "previous",
            "paragraphs" to JSONArray().put(json("id" to "p2", "text" to "上一版的正文")))
        val previous = readingLocation("previous|p2", item.str("snapshot_id"))
        assertEquals("p2", previous.paragraphId)
        assertEquals("上一版的正文", readingParagraphs(item, previous.snapshotId).single().str("text"))
        assertTrue(readingParagraphs(item, readingLocation("", "new").snapshotId).isEmpty())
    }

    @Test fun manualOverlayRetainsTheItemAndClearsTheOldAnalysis() {
        val item = json("original_text" to "链接", "body_text" to "记录", "note" to "我的备注", "snapshot_id" to "old",
            "key_points" to JSONArray().put("旧要点"), "analysis" to json("snapshot_id" to "old"))
        val updated = localManualRecord(item, "第一段\n\n第二段", "partial")
        assertEquals("old", item.str("snapshot_id"))
        assertEquals("链接", updated.str("original_text"))
        assertEquals("记录", updated.str("body_text"))
        assertEquals("我的备注", updated.str("note"))
        assertFalse(updated.has("analysis"))
        assertEquals(listOf("第一段", "第二段"), readingParagraphs(updated, "").map { it.str("text") })
        assertTrue(readingParagraphs(updated.put("snapshot_id", "server"), "server").isEmpty())
        assertEquals(ReadingState.Analyzing, readingState(updated, false, true))
    }

    @Test fun intentionallyEmptyTranscriptEditDoesNotUseTheOriginalTranscript() {
        val voice = json("type" to "note", "transcript" to "初稿", "body_text" to "")
        assertEquals("", readEditFields(voice).getValue("body_text"))
        voice.remove("body_text")
        assertEquals("初稿", readEditFields(voice).getValue("body_text"))
    }
}
