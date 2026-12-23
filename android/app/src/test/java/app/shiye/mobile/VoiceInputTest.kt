package app.shiye.mobile

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class VoiceInputTest {
    @Test fun voiceAvailabilityRequiresPairedAndServerTranscription() {
        val enabled = json("transcription" to json("available" to true, "provider" to "openai_compatible"))
        val disabled = json("transcription" to json("available" to false, "provider" to "none"))
        assertFalse(isVoiceAvailable(paired = false, capabilities = enabled))
        assertFalse(isVoiceAvailable(paired = true, capabilities = null))
        assertFalse(isVoiceAvailable(paired = true, capabilities = JSONObject()))
        assertFalse(isVoiceAvailable(paired = true, capabilities = disabled))
        assertTrue(isVoiceAvailable(paired = true, capabilities = enabled))
    }

    @Test fun durationFormattingSupportsUnlimitedRecordings() {
        assertEquals("0:00", formatVoiceDuration(0L))
        assertEquals("0:05", formatVoiceDuration(5_200L))
        assertEquals("12:34", formatVoiceDuration((12 * 60 + 34) * 1000L))
        assertEquals("1:02:05", formatVoiceDuration((3600 + 2 * 60 + 5) * 1000L))

        assertEquals("1\"", formatVoiceShort(400L))
        assertEquals("12\"", formatVoiceShort(12_100L))
        assertEquals("1:15", formatVoiceShort(75_000L))
        assertEquals("1:02:05", formatVoiceShort((3600 + 2 * 60 + 5) * 1000L))
    }

    @Test fun audioDraftAttachmentRoundTripsDurationMs() {
        val att = DraftAttachment(
            id = "00000000-0000-4000-8000-000000000001",
            kind = "audio",
            filename = "voice.m4a",
            mimeType = "audio/mp4",
            byteSize = 12345L,
            sha256 = "abc123",
            durationMs = 8400L
        )
        assertEquals(8400L, att.toWireJson().optLong("duration_ms"))
        val decoded = DraftAttachment.decode(att.encode())
        assertEquals(att, decoded)
    }

    @Test fun protocolAndRecordStateTrackVoiceTranscription() {
        val remote = json(
            "id" to "item-1",
            "type" to "idea",
            "title" to "语音记录",
            "raw_text" to "",
            "body_text" to "",
            "source" to json("kind" to "voice"),
            "transcription" to json("state" to "queued", "text" to ""),
            "attachments" to JSONArray().put(json(
                "id" to "att-1",
                "kind" to "audio",
                "state" to "ready",
                "duration_ms" to 14500L
            ))
        )
        val local = Protocol.item(remote)
        assertEquals("att-1", local.str("audio_id"))
        assertEquals(14500L, local.optLong("voice_duration"))
        assertEquals("转写中…", recordState(local))
        // 没连接服务器时不能说正在转写。
        assertEquals("连接后可转写", recordState(local, paired = false))

        local.put("transcript_state", "failed")
        assertEquals("转写失败", recordState(local))

        local.put("transcript_state", "succeeded").put("transcript", "明天复盘")
        assertEquals("", recordState(local))
    }

    @Test fun holdToRecordRequiresVoiceIdleEmptyAndHiddenKeyboard() {
        assertTrue(canHoldToRecord(voiceAvailable = true, busy = false, textEmpty = true, imeVisible = false))
        assertFalse(canHoldToRecord(voiceAvailable = false, busy = false, textEmpty = true, imeVisible = false))
        assertFalse(canHoldToRecord(voiceAvailable = true, busy = true, textEmpty = true, imeVisible = false))
        assertFalse(canHoldToRecord(voiceAvailable = true, busy = false, textEmpty = false, imeVisible = false))
        assertFalse(canHoldToRecord(voiceAvailable = true, busy = false, textEmpty = true, imeVisible = true))
    }

    @Test fun homeSendButtonOnlyAppearsWhenSubmittableOrBusy() {
        assertFalse(shouldShowHomeSendButton(canSubmit = false, busy = false))
        assertTrue(shouldShowHomeSendButton(canSubmit = true, busy = false))
        assertTrue(shouldShowHomeSendButton(canSubmit = false, busy = true))
        assertTrue(shouldShowHomeSendButton(canSubmit = true, busy = true))
    }

    @Test fun homeComposerHintFollowsVoiceKeyboardThinkAndKind() {
        // 语音可用且键盘未弹出：统一展示按住说话提示，选了类型也由标签表达
        assertEquals(
            "打字，或按住说话",
            homeComposerHint(voiceAvailable = true, imeVisible = false, thinkActive = false, chosen = null)
        )
        Kind.entries.forEach { kind ->
            assertEquals(
                "打字，或按住说话",
                homeComposerHint(voiceAvailable = true, imeVisible = false, thinkActive = false, chosen = kind)
            )
        }
        assertEquals(
            "按住说话，并思考",
            homeComposerHint(voiceAvailable = true, imeVisible = false, thinkActive = true, chosen = null)
        )
        assertEquals(
            "按住说话，并思考",
            homeComposerHint(voiceAvailable = true, imeVisible = false, thinkActive = true, chosen = Kind.idea)
        )

        // 键盘弹出或语音不可用：不提按住说话，按思考与类型沿用原有提示
        for ((voice, ime) in listOf(true to true, false to false, false to true)) {
            assertEquals(
                "写下来，保存后自动思考…",
                homeComposerHint(voiceAvailable = voice, imeVisible = ime, thinkActive = true, chosen = null)
            )
            assertEquals(
                "粘贴一个链接…",
                homeComposerHint(voiceAvailable = voice, imeVisible = ime, thinkActive = false, chosen = Kind.article)
            )
            assertEquals(
                "写下想法，一句话就够…",
                homeComposerHint(voiceAvailable = voice, imeVisible = ime, thinkActive = false, chosen = Kind.idea)
            )
            assertEquals(
                "要做什么？例如明天下午三点交清单",
                homeComposerHint(voiceAvailable = voice, imeVisible = ime, thinkActive = false, chosen = Kind.task)
            )
            assertEquals(
                "写一条笔记…",
                homeComposerHint(voiceAvailable = voice, imeVisible = ime, thinkActive = false, chosen = Kind.note)
            )
            assertEquals(
                "记下想法或粘贴链接…",
                homeComposerHint(voiceAvailable = voice, imeVisible = ime, thinkActive = false, chosen = null)
            )
        }
    }

    @Test fun kindRowShowsOnlyWhenTheComposerIsInUse() {
        assertFalse(showKindRow(focused = false, imeVisible = false, hasContent = false, drawerOpen = false, picking = false))
        assertTrue(showKindRow(focused = true, imeVisible = false, hasContent = false, drawerOpen = false, picking = false))
        assertTrue(showKindRow(focused = false, imeVisible = true, hasContent = false, drawerOpen = false, picking = false))
        assertTrue(showKindRow(focused = false, imeVisible = false, hasContent = true, drawerOpen = false, picking = false))
        assertTrue(showKindRow(focused = false, imeVisible = false, hasContent = false, drawerOpen = true, picking = false))
        assertTrue(showKindRow(focused = false, imeVisible = false, hasContent = false, drawerOpen = false, picking = true))
    }

    @Test fun conversationComposerHintSwitchesBetweenHoldAndKeyboard() {
        assertEquals(
            "回答这个问题，按住说话",
            conversationComposerHint("grill_me", hasAssistantQuestion = true, isEmptyConversation = false, voiceAvailable = true, imeVisible = false)
        )
        assertEquals(
            "回答这个问题…",
            conversationComposerHint("grill_me", hasAssistantQuestion = true, isEmptyConversation = false, voiceAvailable = true, imeVisible = true)
        )
        assertEquals(
            "补充背景，按住说话",
            conversationComposerHint("grill_me", hasAssistantQuestion = false, isEmptyConversation = true, voiceAvailable = true, imeVisible = false)
        )
        assertEquals(
            "补充背景，或等待第一个问题…",
            conversationComposerHint("grill_me", hasAssistantQuestion = false, isEmptyConversation = true, voiceAvailable = false, imeVisible = false)
        )
        assertEquals(
            "问点什么，按住说话",
            conversationComposerHint("", hasAssistantQuestion = false, isEmptyConversation = true, voiceAvailable = true, imeVisible = false)
        )
        assertEquals(
            "问点什么…",
            conversationComposerHint("", hasAssistantQuestion = false, isEmptyConversation = true, voiceAvailable = true, imeVisible = true)
        )
        assertEquals(
            "继续这条对话，按住说话",
            conversationComposerHint("", hasAssistantQuestion = false, isEmptyConversation = false, voiceAvailable = true, imeVisible = false)
        )
        assertEquals(
            "继续这条对话…",
            conversationComposerHint("", hasAssistantQuestion = false, isEmptyConversation = false, voiceAvailable = false, imeVisible = false)
        )
    }
}
