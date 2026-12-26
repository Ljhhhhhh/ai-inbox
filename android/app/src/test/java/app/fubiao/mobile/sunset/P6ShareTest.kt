package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** R3：海报、导出图和纯文本读同一份内容，这里逐个样本查私密串。 */
class P6ShareTest {
    private val secret = "PRIVATE-NOTE"

    /** 三个出口能看到的全部文字。导出图画的就是 toShareParts 的字段。 */
    private fun outputs(record: JSONObject): String {
        val content = (buildReadShare(record) as? ReadShareResult.Ready)?.content ?: return ""
        val chosen = content.select(content.availableFields.sumOf { it.bit })
        val parts = chosen.toShareParts()
        return listOf(chosen.toPlainText(), parts.title, parts.body, parts.summary, parts.source,
            parts.points.joinToString(), parts.partialNotice).joinToString("\n")
    }

    private fun legacy(text: String, note: String, kind: Kind, files: List<DraftAttachment> = emptyList()) =
        ShareIntake.buildRecord(text, "", note, "", false, kind, files)

    private val photo = DraftAttachment(id = "00000000-0000-4000-8000-000000000001", kind = "image",
        filename = "p.jpg", mimeType = "image/jpeg", byteSize = 10, sha256 = "0")

    @Test fun attachmentsWithLongRemarkDoNotLeakThroughTruncatedTitle() {
        val note = "PRIVATE-NOTE 这句备注很长很长很长很长很长很长很长很长很长很长很长很长很长很长，截断后不再包含全文"
        val record = legacy("", note, Kind.note, listOf(photo))
        assertFalse(outputs(record).contains("PRIVATE"))
    }

    @Test fun multiLineRemarkDoesNotLeakThroughFirstLineTitle() {
        val record = legacy("", "PRIVATE-NOTE\n第二行也是私下的", Kind.idea, listOf(photo))
        assertFalse(outputs(record).contains("PRIVATE"))
    }

    @Test fun reminderWordingDoesNotLeakThroughDerivedTaskTitle() {
        val record = legacy("", "提醒我给 PRIVATE-NOTE 打电话", Kind.task, listOf(photo))
        assertFalse(outputs(record).contains("PRIVATE"))
    }

    @Test fun linkWrittenOnlyInTheRemarkIsNotSharedAsSource() {
        val record = legacy("", "PRIVATE-NOTE https://private.example.test/token", Kind.note, listOf(photo))
        assertFalse(outputs(record).contains("private.example.test"))
    }

    @Test fun sharedLinkSurvivesEvenWhenTheRemarkRepeatsIt() {
        val record = legacy("https://example.test/post", "看这个 https://example.test/post", Kind.article)
        assertTrue(outputs(record).contains("https://example.test/post"))
        assertFalse(outputs(record).contains("看这个"))
    }

    @Test fun fetchedPublicTitleSurvivesARemarkThatQuotesIt() {
        val record = json("type" to "article", "title" to "让交接班少漏一件事", "source_url" to "https://example.test/a",
            "note" to "给老周看：让交接班少漏一件事")
        assertTrue(outputs(record).contains("让交接班少漏一件事"))
        assertFalse(outputs(record).contains("给老周看"))
    }

    @Test fun separatedRemarkKeepsThePublicTextForEveryKind() {
        for (kind in listOf("idea", "task", "note")) {
            val record = json("type" to kind, "title" to "公开正文第一行", "body_text" to "公开正文第一行",
                "original_text" to "公开正文第一行", "note" to secret)
            val seen = outputs(record)
            assertTrue(kind, seen.contains("公开正文第一行"))
            assertFalse(kind, seen.contains(secret))
        }
    }

    @Test fun clearedBodyWithHistoricTranscriptSharesNeitherTranscriptNorItsSummary() {
        val record = json("type" to "note", "title" to "语音记录", "body_text" to "", "transcript" to "PRIVATE-NOTE 旧转写",
            "audio_id" to "a", "summary" to "PRIVATE-NOTE 的提炼", "coverage" to "full",
            "key_points" to JSONArray().put("PRIVATE-NOTE 要点"))
        assertFalse(outputs(record).contains("PRIVATE"))
        assertTrue(buildReadShare(record) is ReadShareResult.Unavailable)
    }

    @Test fun attachmentOnlyRecordIsNotCalledCleared() {
        fun reason(record: JSONObject) = (buildReadShare(record) as ReadShareResult.Unavailable).reason
        assertFalse(reason(legacy("", secret, Kind.note, listOf(photo))).contains("清空"))
        assertTrue(reason(json("type" to "note", "body_text" to "", "original_text" to "原来写过的字")).contains("清空"))
    }

    @Test fun notesKeptOnThisPhoneAfterARepairedDuplicateStayPrivate() {
        val record = json("type" to "idea", "body_text" to "公开一句\n\n$secret",
            "local_capture_notes" to JSONArray().put(json("text" to secret)))
        assertTrue(outputs(record).contains("公开一句"))
        assertFalse(outputs(record).contains(secret))
    }

    @Test fun oneLineOfALaterMultiLineRemarkInTheBodyIsNotTrusted() {
        val record = json("type" to "idea", "body_text" to "公开一句\nPRIVATE-NOTE 第一行",
            "note" to "PRIVATE-NOTE 第一行\n又补了一句")
        assertFalse(outputs(record).contains("PRIVATE"))
    }

    @Test fun selectionDrivesEveryOutput() {
        val record = json("type" to "article", "title" to "标题", "summary" to "提炼", "coverage" to "partial",
            "source_url" to "https://example.com/article", "note" to "私密备注",
            "key_points" to JSONArray().put("一条要点"))
        val content = (buildReadShare(record) as ReadShareResult.Ready).content
        val text = content.select(ShareField.Points.bit).toPlainText()
        assertTrue(text.contains("一条要点") && text.contains("部分正文"))
        assertFalse(text.contains("标题") || text.contains("example.com") || text.contains("私密备注"))
        assertEquals("", content.select(0).toPlainText())
    }
}
