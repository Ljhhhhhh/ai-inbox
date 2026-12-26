package app.fubiao.mobile.sunset

import org.junit.Assert.*
import org.junit.Test

class P5DictationTest {
    @Test fun onlyInstalledChineseCounts() {
        assertNull(chineseDictationLanguage(listOf("en-US", "fr-FR"), "zh-CN"))
        assertEquals("zh-TW", chineseDictationLanguage(listOf("zh-CN", "zh-TW"), "zh-TW"))
        assertEquals("zh-Hans-CN", chineseDictationLanguage(listOf("zh-Hans-CN"), "zh-TW"))
    }

    @Test fun resultFillsOnceAndNeverAfterCancel() {
        val updates = mutableListOf<String>()
        val turn = AskVoiceDraft(updates::add)
        turn.result("  ")
        turn.result("交接班")
        turn.result("第二次")
        assertEquals(listOf("交接班"), updates)
        val aborted = AskVoiceDraft(updates::add)
        aborted.cancel()
        aborted.result("晚到的字")
        assertEquals(listOf("交接班"), updates)
    }

    @Test fun citationStaysWithLeadWithoutBreakingDecimal() {
        assertEquals("放宽 0.2 毫米。 [1]" to "先试装配。[2]", answerLead("放宽 0.2 毫米。 [1] 先试装配。[2]"))
    }
}
