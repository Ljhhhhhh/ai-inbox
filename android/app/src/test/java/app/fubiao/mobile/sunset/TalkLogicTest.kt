package app.fubiao.mobile.sunset

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TalkLogicTest {
    private fun row(role: String, text: String, kind: String = "text") =
        JSONObject().put("role", role).put("text", text).put("kind", kind)

    @Test fun buttonWordsBecomeNoteOnThatQuestion() {
        val lines = talkLines(listOf(
            row("assistant", "第一问？", "question"), row("user", PassAsk),
            row("assistant", "第二问？", "question"), row("user", RephraseAsk),
            row("assistant", "第三问？", "question"), row("user", "写在白板上"),
        ))
        assertEquals(listOf("第一问？", "第二问？", "第三问？", "写在白板上"), lines.map { it.row.getString("text") })
        assertEquals(listOf("这题没答，换了一题", "这题没答，换了个问法", "", ""), lines.map { it.note })
    }

    @Test fun buttonWordsNeverDisappear() {
        // 没有可以挂的一问、连着两次、或带着附件时，都要留在对话里。
        assertEquals(1, talkLines(listOf(row("user", PassAsk))).size)
        assertEquals(2, talkLines(listOf(row("assistant", "问？"), row("user", PassAsk), row("user", PassAsk))).size)
        val withFile = row("user", PassAsk).put("attachments", JSONArray().put(JSONObject().put("kind", "image")))
        assertEquals(2, talkLines(listOf(row("assistant", "问？"), withFile)).size)
    }

    @Test fun questionSplitsFromLead() {
        assertEquals("你说漏掉的多半是换模。" to "最近一次是哪件事？", splitAsk("你说漏掉的多半是换模。\n最近一次是哪件事？"))
        assertEquals("" to "最近一次是哪件事？", splitAsk("最近一次是哪件事？"))
        // 最后一行不是问句就不拆，免得突出错的一句。
        assertEquals("" to "先记一周。\n再看漏了几件。", splitAsk("先记一周。\n再看漏了几件。"))
        assertEquals("" to "", splitAsk(""))
    }

    @Test fun thinkPartsNeedBothSections() {
        val full = JSONObject().put("hypothesis", "少漏一件").put("constraint", "标准要说清").put("question", "先试哪条线？")
        assertEquals(listOf("价值假设", "可行性约束", "想问你"), thinkParts(JSONObject().put("structured", full)).map { it.first })
        full.put("question", JSONObject.NULL)
        assertEquals(2, thinkParts(JSONObject().put("structured", full)).size)
        assertTrue(thinkParts(JSONObject().put("structured", JSONObject().put("value", "x"))).isEmpty())
        assertTrue(thinkParts(JSONObject()).isEmpty())
    }
}
