package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class I1ReadShareTest {
    @Test fun articleExcludesNoteJudgementAndConversationAcrossAllOutputs() {
        val record = json(
            "id" to "art-1",
            "type" to "article",
            "title" to "让交接班少漏一件事",
            "summary" to "交接单只写没办完的事。",
            "coverage" to "partial",
            "extraction_message" to "对方要求登录，只读到前半段",
            "key_points" to JSONArray().put("只写未闭环事项").put("写清负责人"),
            "source_url" to "https://example.test/handover",
            "note" to "PRIVATE-NOTE",
            "capture_notes" to JSONArray().put(json("text" to "PRIVATE-CAPTURE-NOTE")),
            "assessments" to JSONArray().put(json("label" to "软广", "level_label" to "有推广", "reason" to "PRIVATE-JUDGE")),
            "verdict" to "skip",
            "messages" to JSONArray().put(json("role" to "user", "text" to "PRIVATE-CHAT")),
            "snapshot_id" to "snap-1",
            "analysis" to json("snapshot_id" to "snap-1"),
        )
        val result = buildReadShare(record)
        assertTrue(result is ReadShareResult.Ready)
        val content = (result as ReadShareResult.Ready).content
        val selected = content.select(content.defaultMask)
        val plain = selected.toPlainText()
        val poster = selected.toShareParts()

        assertTrue(plain.contains("让交接班少漏一件事"))
        assertTrue(plain.contains("只写未闭环事项"))
        assertTrue(plain.contains("对方要求登录"))
        assertTrue(plain.contains("https://example.test/handover"))
        assertEquals("《让交接班少漏一件事》", poster.title)
        assertEquals(listOf("只写未闭环事项", "写清负责人"), poster.points)

        for (secret in listOf("PRIVATE-NOTE", "PRIVATE-CAPTURE-NOTE", "PRIVATE-JUDGE", "PRIVATE-CHAT", "有推广")) {
            assertFalse("plain leaked $secret", plain.contains(secret))
            assertFalse("poster title leaked $secret", poster.title.contains(secret))
            assertFalse("poster body leaked $secret", poster.body.contains(secret))
            assertFalse("poster summary leaked $secret", poster.summary.contains(secret))
        }
    }

    @Test fun legacyShareActivityTextPlusPrivateNoteStripsNoteAndDiscloses() {
        // R3 实测例：旧 ShareIntake.buildRecord 把 PublicText 和 PRIVATE-NOTE 用两个换行拼进 body_text。
        val record = ShareIntake.buildRecord(
            sharedText = "PublicText",
            suppliedTitle = "",
            remark = "PRIVATE-NOTE",
            audioId = "",
            think = false,
            kind = Kind.idea,
            attachments = emptyList(),
        )
        val result = buildReadShare(record)
        assertTrue(result is ReadShareResult.Ready)
        val content = (result as ReadShareResult.Ready).content
        val plain = content.toPlainText()
        val poster = content.toShareParts()

        assertTrue(plain.contains("PublicText"))
        assertFalse(plain.contains("PRIVATE-NOTE"))
        assertFalse(poster.title.contains("PRIVATE-NOTE"))
        assertFalse(poster.body.contains("PRIVATE-NOTE"))
        assertTrue(content.omittedNotice.isNotBlank())
    }

    @Test fun legacyShareActivityUrlPlusPrivateNoteNeverLeaksNoteIntoAutoTitle() {
        val record = ShareIntake.buildRecord(
            sharedText = "https://example.test/post",
            suppliedTitle = "",
            remark = "PRIVATE-NOTE",
            audioId = "",
            think = false,
            kind = Kind.article,
            attachments = emptyList(),
        )
        // 核对旧 ShareIntake 确实把 PRIVATE-NOTE 写进了自动标题。
        assertEquals("PRIVATE-NOTE", record.str("title"))

        val result = buildReadShare(record)
        assertTrue(result is ReadShareResult.Ready)
        val content = (result as ReadShareResult.Ready).content
        val plain = content.toPlainText()
        val poster = content.toShareParts()

        assertEquals("", content.title)
        assertEquals("https://example.test/post", content.source)
        assertFalse(plain.contains("PRIVATE-NOTE"))
        assertFalse(poster.title.contains("PRIVATE-NOTE"))
        assertTrue(content.omittedNotice.contains("标题"))
    }

    @Test fun legacyShareActivityAttachmentOnlyWithPrivateNoteReturnsUnavailable() {
        val img = DraftAttachment(uuid(), "image", "photo.jpg", "image/jpeg", 128L, "a".repeat(64))
        val record = ShareIntake.buildRecord(
            sharedText = "",
            suppliedTitle = "",
            remark = "PRIVATE-NOTE",
            audioId = "",
            think = false,
            kind = Kind.note,
            attachments = listOf(img),
        )
        val result = buildReadShare(record)
        assertTrue(result is ReadShareResult.Unavailable)
        val unavailable = result as ReadShareResult.Unavailable
        assertTrue(unavailable.omittedMixedNote)
        assertTrue(unavailable.reason.isNotBlank())
        assertFalse(unavailable.reason.contains("PRIVATE-NOTE"))
        assertFalse(canShareSunsetRecord(record))
    }

    @Test fun inlineMixedBodyAndNoteOmitsUncertainBodyAndExplains() {
        val record = json(
            "id" to "mixed-1",
            "type" to "idea",
            "title" to "公开标题",
            "title_source" to "user",
            "body_text" to "前半句 PRIVATE-NOTE 后半句",
            "note" to "PRIVATE-NOTE",
        )
        val result = buildReadShare(record)
        assertTrue(result is ReadShareResult.Ready)
        val content = (result as ReadShareResult.Ready).content
        assertEquals("公开标题", content.title)
        assertEquals("", content.body)
        assertTrue(content.omittedNotice.contains("无法可靠分开"))
        assertFalse(content.toPlainText().contains("PRIVATE-NOTE"))
    }

    @Test fun explicitlyClearedBodyNeverFallsBackToTranscriptOrOriginalText() {
        val voice = json(
            "id" to "voice-cleared",
            "type" to "note",
            "title" to "旧的语音转写原文",
            "title_source" to "auto",
            "audio_id" to uuid(),
            "body_text" to "",
            "original_text" to "旧的原始输入",
            "transcript" to "旧的语音转写原文",
        )
        val result = buildReadShare(voice)
        assertTrue(result is ReadShareResult.Unavailable)
        val unavailable = result as ReadShareResult.Unavailable
        assertTrue(unavailable.reason.contains("清空"))
        assertFalse(unavailable.reason.contains("旧的语音转写原文"))

        // 用户手写标题仍可分享，但已清空的正文绝不复活。
        val withUserTitle = voice.copy().put("title", "可分享的标题").put("title_source", "user")
        val ready = buildReadShare(withUserTitle) as ReadShareResult.Ready
        assertEquals("可分享的标题", ready.content.title)
        assertEquals("", ready.content.body)
        assertFalse(ready.content.toPlainText().contains("旧的语音转写原文"))
    }

    @Test fun taskAndVoiceNoteBuildSafeShareableContentWithoutAudioOrPrivateNotes() {
        val task = json(
            "id" to "task-share",
            "type" to "task",
            "title" to "核对试产清单",
            "body_text" to "核对试产清单\n先看外壳尺寸，再看螺丝规格",
            "note" to "PRIVATE-NOTE",
        )
        val taskContent = (buildReadShare(task) as ReadShareResult.Ready).content
        assertTrue(taskContent.toPlainText().contains("核对试产清单"))
        assertTrue(taskContent.toPlainText().contains("先看外壳尺寸"))
        assertFalse(taskContent.toPlainText().contains("PRIVATE-NOTE"))

        val voiceWithText = json(
            "id" to "voice-ok",
            "type" to "note",
            "title" to "语音记录",
            "audio_id" to uuid(),
            "body_text" to "A 版外壳卡扣偏紧，放宽 0.2 毫米。",
            "note" to "PRIVATE-NOTE",
        )
        val voiceContent = (buildReadShare(voiceWithText) as ReadShareResult.Ready).content
        assertEquals("", voiceContent.title)
        assertEquals("A 版外壳卡扣偏紧，放宽 0.2 毫米。", voiceContent.body)
        assertFalse(voiceContent.toPlainText().contains("PRIVATE-NOTE"))

        val voiceWithoutText = json(
            "id" to "voice-empty",
            "type" to "note",
            "title" to "语音记录",
            "audio_id" to uuid(),
        )
        val voiceUnavailable = buildReadShare(voiceWithoutText) as ReadShareResult.Unavailable
        assertTrue(voiceUnavailable.reason.contains("原始录音"))
    }

    @Test fun analysisQuotingPrivateNoteIsLeftOut() {
        val content = (buildReadShare(json(
            "id" to "art-q", "type" to "article", "title" to "公开标题", "coverage" to "full",
            "note" to "PRIVATE-NOTE", "summary" to "附言说 PRIVATE-NOTE，文章讲交接。",
            "key_points" to JSONArray().put("公开要点").put("呼应附言 PRIVATE-NOTE"),
        )) as ReadShareResult.Ready).content
        assertFalse(content.select(content.defaultMask).toPlainText().contains("PRIVATE-NOTE"))
        assertEquals(listOf("公开要点"), content.points)
        assertTrue(content.omittedNotice.contains("备注"))
    }

    @Test fun staleOrFailedAnalysisIsNotSharedAndSelectionMaskFiltersAllFields() {
        val stale = json(
            "id" to "art-stale",
            "type" to "article",
            "title" to "旧文标题",
            "summary" to "旧提炼",
            "coverage" to "full",
            "key_points" to JSONArray().put("旧要点"),
            "snapshot_id" to "new-snap",
            "analysis" to json("snapshot_id" to "old-snap"),
        )
        val staleContent = (buildReadShare(stale) as ReadShareResult.Ready).content
        assertEquals("", staleContent.summary)
        assertTrue(staleContent.points.isEmpty())
        assertEquals("旧文标题", staleContent.title)

        val normal = stale.copy().put("snapshot_id", "old-snap").put("coverage", "partial")
        val full = (buildReadShare(normal) as ReadShareResult.Ready).content
        val onlyTitle = full.select(ShareField.Title.bit)
        assertEquals("旧文标题", onlyTitle.toPlainText())
        assertEquals("", onlyTitle.partialNotice)

        val onlyPoints = full.select(ShareField.Points.bit)
        assertTrue(onlyPoints.toPlainText().contains("旧要点"))
        assertTrue(onlyPoints.partialNotice.isNotBlank())
        assertFalse(onlyPoints.toPlainText().contains("旧文标题"))
    }
}
