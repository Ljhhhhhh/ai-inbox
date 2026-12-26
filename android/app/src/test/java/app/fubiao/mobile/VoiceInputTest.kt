package app.fubiao.mobile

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

    @Test fun durationFormattingSupportsUnlimitedRecordings() {
        assertEquals("0:00", formatVoiceDuration(0L))
        assertEquals("0:05", formatVoiceDuration(5_200L))
        assertEquals("12:34", formatVoiceDuration((12 * 60 + 34) * 1000L))
        assertEquals("1:02:05", formatVoiceDuration((3600 + 2 * 60 + 5) * 1000L))
    }
}
