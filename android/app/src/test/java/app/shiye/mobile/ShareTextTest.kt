package app.shiye.mobile

import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ShareTextTest {
    private fun article() = json("type" to "article", "title" to "标题", "summary" to "提炼。",
        "key_points" to JSONArray(listOf("一", "二")), "coverage" to "full", "source_url" to "https://x.com/a",
        "note" to "私人备注", "body_text" to "https://x.com/a")

    @Test fun articleCarriesSummaryPointsAndLink() {
        assertEquals("标题\n\n【内容提炼】\n提炼。\n\n【要点】\n1. 一\n2. 二\n\n原文：https://x.com/a", article().shareText())
    }

    @Test fun partialIsMarkedAndNoneDropsAnalysis() {
        assertTrue(article().put("coverage", "partial").shareText().contains("（仅读到部分正文，以下基于已取得的片段）"))
        val withReason = article().put("coverage", "partial")
            .put("reading_reason", "没有识别到口播，以下依据画面提炼。提炼只基于已取得的部分。")
        assertTrue(withReason.shareText().contains("（没有识别到口播，以下依据画面提炼。提炼只基于已取得的部分）"))
        assertFalse(withReason.shareText().contains("仅读到部分正文"))
        val withMessage = withReason.put("extraction_state", "partial")
            .put("extraction_message", "没有识别到口播，以下依据画面提炼。")
        assertTrue(withMessage.shareText().contains("（没有识别到口播，以下依据画面提炼）"))
        val silentFull = article().put("coverage", "full")
            .put("extraction_state", "succeeded")
            .put("extraction_message", "视频无音轨，以下依据画面提炼。")
        assertFalse(silentFull.shareText().contains("仅读到部分正文"))
        assertFalse(silentFull.shareText().contains("视频无音轨"))
        assertEquals("标题\n\n原文：https://x.com/a", article().put("coverage", "none").shareText())
    }

    @Test fun ideaCarriesBodyOnceWithoutNote() {
        val idea = json("type" to "idea", "title" to "周末做个…", "body_text" to "周末做个小工具", "note" to "私人备注")
        assertEquals("周末做个小工具", idea.shareText())
    }

    @Test fun onlyArticlesAndIdeasAreShareable() {
        assertTrue(article().shareable())
        assertFalse(json("type" to "task").shareable())
        assertFalse(json("type" to "note").shareable())
    }
}
