package app.shiye.mobile

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.time.ZoneId
import java.time.ZonedDateTime

class ProtocolTest {
    private val fixtures = generateSequence(File(checkNotNull(System.getProperty("user.dir")))) { it.parentFile }
        .map { File(it, "contracts/fixtures") }.first { it.isDirectory }

    private fun fixture(prefix: String) = JSONObject(fixtures.listFiles()!!
        .single { it.name.startsWith(prefix + "_") }.readText()).objects("steps")

    private fun response(step: JSONObject) = step.getJSONObject("response").getJSONObject("body")
    private fun error(step: JSONObject) = ApiError(step.getJSONObject("response").getInt("status"), response(step))
    private fun request(step: JSONObject) = step.getJSONObject("request")

    @Test fun capturesOriginalTextAndRecognizesSources() {
        assertEquals("wechat", Capture.source("https://mp.weixin.qq.com/s/sample"))
        assertEquals("x", Capture.source("https://x.com/worker/status/101"))
        assertEquals("x", Capture.source("https://t.co/abc123"))
        assertEquals("github", Capture.source("https://github.com/example/repo"))
        assertEquals("xiaohongshu", Capture.source("https://www.xiaohongshu.com/explore/65abc"))
        assertEquals("xiaohongshu", Capture.source("https://xhslink.com/a/xyz"))
        assertEquals("douyin", Capture.source("https://v.douyin.com/iRNBho6/"))
        assertEquals("bilibili", Capture.source("https://www.bilibili.com/video/BV1xx411c7mD"))
        assertEquals("bilibili", Capture.source("https://b23.tv/abc123"))
        assertEquals("web", Capture.source("https://news.example.org/a"))
        assertEquals("小红书", Capture.sourceLabel("xiaohongshu"))
        assertEquals("抖音", Capture.sourceLabel("douyin"))
        assertEquals("B站", Capture.sourceLabel("bilibili"))
        assertEquals("文字", Capture.sourceLabel("future_platform"))
        assertEquals(Capture.dedupKey("https://example.org/a?ref=2&utm_source=chat#current"),
            Capture.dedupKey("https://example.org/a?ref=2"))
        val original = "补充一下 https://mp.weixin.qq.com/s/sample"
        val captured = Capture.record(original, "", "", false, null)
        val wire = Protocol.create(captured, null)
        assertEquals(original, wire.getString("text"))
        assertEquals("save_only", wire.getString("capture_mode"))
        assertTrue(wire.isNull("type"))
        assertTrue(captured.str("source_url").endsWith("/sample"))
        assertEquals("", recordState(Capture.record("一个想法", "", "", false, null)))
        assertEquals("think", Protocol.create(Capture.record("一个想法", "", "", true, null), null).str("capture_mode"))
    }

    @Test fun ambiguousTimeIsAProposalAndUsesDeviceTimezone() {
        val zone = ZoneId.of("Asia/Taipei")
        val base = ZonedDateTime.of(2026, 12, 19, 10, 36, 0, 0, zone)
        assertEquals("2026-12-20T07:00:00Z", Capture.suggested("明天下午提醒我核对试产清单", base)?.toInstant().toString())
        assertEquals(base.plusMinutes(2), Capture.suggested("2分钟后提醒我核对清单", base))
        assertNull(Capture.suggested("提醒我整理供应商报价", base))
        assertNull(Capture.suggested("明天 25:00 提醒我整理", base))
        val record = Capture.record("明天下午提醒我核对试产清单", "", "", false, null)
        assertEquals("proposed", record.str("reminder_state"))
        assertFalse(record.active())
    }

    @Test fun nullCharacterRemainsInLocalOriginalAndNoteAfterJsonRoundTrip() {
        val text = "前缀\u0000后缀"
        val note = "原始\u0000附言"
        val record = Capture.record(text, "合成验证", "", false, Kind.note).put("note", note)
        val disk = JSONObject(record.toString())
        assertEquals(text, disk.str("original_text"))
        assertEquals(note, disk.str("note"))
        assertTrue(containsNullCharacter(Protocol.create(disk, null)))
        assertFalse(containsNullCharacter(json("text" to "可安全发送", "note" to null)))
    }

    @Test fun voiceOnlyCaptureUsesEmptyStringAcceptedByItemContract() {
        val record = Capture.record("", "", uuid(), false, null)
        val body = Protocol.create(record, json("id" to record.str("audio_id")))
        assertFalse(body.isNull("text"))
        assertEquals("", body.getString("text"))
        assertTrue(body.isNull("title"))
        assertEquals(record.str("audio_id"), body.objects("attachments").single().str("id"))

        val titled = Capture.record("", "手设标题", uuid(), false, null)
        val titledBody = Protocol.create(titled, json("id" to titled.str("audio_id")))
        assertEquals("手设标题", titledBody.getString("title"))
    }

    @Test fun localSearchExcludesTranscriptOnlyWhenBodyTextIsBlank() {
        val cleared = json("title" to "语音记录", "body_text" to "", "original_text" to "",
            "transcript" to "明天下午三点提醒我核对琥珀检尺七九")
        assertFalse(cleared.searchBody().contains("琥珀检尺七九"))

        val normal = cleared.copy().put("body_text", "明天下午三点提醒我核对琥珀检尺七九")
        assertTrue(normal.searchBody().contains("琥珀检尺七九"))

        val rewritten = cleared.copy().put("body_text", "改成别的话")
        assertTrue(rewritten.searchBody().contains("琥珀检尺七九"))
    }

    @Test fun pairingAndRevocationUseContractErrors() {
        val pair = fixture("01")
        assertTrue(response(pair[0]).getJSONObject("device").optBoolean("is_primary_reminder"))
        assertFalse(error(pair[3]).retryable)
        assertEquals("unauthorized", error(pair[4]).code)
        assertEquals("device_revoked", error(fixture("11").last()).code)
    }

    @Test fun replayAndDuplicateHaveStableIdsAndConflictCodes() {
        val steps = fixture("02")
        assertEquals(request(steps[0]).getJSONObject("headers").toString(), request(steps[1]).getJSONObject("headers").toString())
        assertEquals(request(steps[0]).getJSONObject("body").toString(), request(steps[1]).getJSONObject("body").toString())
        assertEquals(Protocol.item(response(steps[0]).getJSONObject("item")).str("id"),
            Protocol.item(response(steps[1]).getJSONObject("item")).str("id"))
        assertEquals("idempotency_key_reused", error(steps.last()).code)
        val duplicate = fixture("03")
        val created = Protocol.item(response(duplicate.first()).getJSONObject("item"))
        val merged = response(duplicate.last())
        assertNotEquals(created.str("id"), merged.str("merged_from"))
        assertEquals(created.str("id"), merged.getJSONObject("item").str("id"))
        assertTrue(Protocol.item(merged.getJSONObject("item")).objects("capture_notes").isNotEmpty())
    }

    @Test fun postponementAndCompletionFollowServerPlan() {
        val reminders = fixture("04")
        val scheduled = response(reminders[1])
        val postponed = response(reminders[3])
        assertEquals(scheduled.str("id"), postponed.str("id"))
        assertTrue(postponed.optLong("plan_version") > scheduled.optLong("plan_version"))
        val local = Protocol.reminderFields(json("id" to postponed.str("item_id"), "type" to "task",
            "reminder_state" to "scheduled"), postponed)
        assertTrue(local.active())
        assertFalse(local.copy().put("type", "note").active())
        assertNotNull(epoch(local.str("remind_at")))
        assertEquals("version_conflict", error(reminders[4]).code)
        assertEquals("stale_plan", error(reminders[5]).code)
        val done = fixture("05")
        val completedItem = Protocol.item(response(done.last()))
        assertEquals("completed", completedItem.str("reminder_state"))
        assertEquals("", completedItem.str("remind_at"))
        assertFalse(completedItem.active())

        val activeTask = json("id" to uuid(), "type" to "task", "reminder_state" to "scheduled",
            "remind_at" to "2026-12-20T08:00:00Z", "timezone" to "Asia/Taipei")
        val afterComplete = Protocol.applyReminder(activeTask.copy(),
            json("id" to uuid(), "version" to 2, "plan_version" to 1, "status" to "completed",
                "remind_at" to "2026-12-20T08:00:00Z", "timezone" to "Asia/Taipei"))
        assertEquals("completed", afterComplete.str("reminder_state"))
        assertEquals("", afterComplete.str("remind_at"))
        assertFalse(afterComplete.active())

        val afterCancel = Protocol.applyReminder(activeTask.copy(),
            json("id" to uuid(), "version" to 2, "plan_version" to 1, "status" to "cancelled",
                "remind_at" to "2026-12-20T08:00:00Z", "timezone" to "Asia/Taipei"))
        assertEquals("unscheduled", afterCancel.str("reminder_state"))
        assertEquals("", afterCancel.str("remind_at"))
        assertFalse(afterCancel.active())

        val afterReschedule = Protocol.applyReminder(activeTask.copy(),
            json("id" to uuid(), "version" to 2, "plan_version" to 2, "status" to "scheduled",
                "remind_at" to "2026-12-20T09:00:00Z", "timezone" to "Asia/Taipei"))
        assertEquals("scheduled", afterReschedule.str("reminder_state"))
        assertEquals("2026-12-20T09:00:00Z", afterReschedule.str("remind_at"))
        assertTrue(afterReschedule.active())
    }

    @Test fun editConflictKeepsCopyAndAudioUploadResumesAtReportedOffset() {
        val edit = fixture("06")
        val conflict = error(edit[2])
        assertEquals("version_conflict", conflict.code)
        assertTrue(Protocol.item(conflict.details.getJSONObject("current")).objects("conflicts").isNotEmpty())
        assertTrue(Protocol.item(response(edit.last())).objects("conflicts").isEmpty())
        val upload = fixture("07")
        val saved = response(upload[1]).optLong("uploaded_bytes")
        assertTrue(saved > 0)
        assertEquals("offset_mismatch", error(upload[2]).code)
        assertEquals(saved, response(upload[3]).optLong("uploaded_bytes"))
        assertEquals("ready", response(upload.last()).str("state"))
    }

    @Test fun syncParsesTombstonesPagesAndFutureFieldsAcrossFixtures() {
        val tombstones = fixture("08")
        assertEquals("item_deleted", error(tombstones[2]).code)
        assertTrue(response(tombstones.last()).objects("changes").any {
            it.str("entity_type") == "item" && it.str("op") == "delete" && it.isNull("data")
        })
        val pages = fixture("09")
        assertTrue(response(pages[0]).optBoolean("has_more"))
        assertTrue(request(pages[1]).str("path").contains(response(pages[0]).str("next_cursor")))
        assertEquals("cursor_expired", error(pages.last()).code)
        val unknown = response(fixture("10").single()).objects("changes")
        assertTrue(unknown.isNotEmpty())
        val rows = unknown.filter { it.str("entity_type") == "item" && !it.isNull("data") }
            .map { Protocol.item(it.getJSONObject("data")) }
        assertTrue(rows.all { it.str("id").isNotBlank() })
        assertEquals(Kind.note, Kind.from("future_kind"))
    }

    @Test fun recordPatchRebaseAllowsSequentialSameDeviceWithoutMaskingCrossDeviceEdits() {
        // No concurrent edit by another device (version incremented by 1): safe to rebase any field.
        assertTrue(canRebaseRecordPatch(1L, 2L, setOf("body_text"), setOf("body_text")))
        assertTrue(canRebaseRecordPatch(1L, 2L, setOf("body_text"), setOf("note")))
        assertTrue(canRebaseRecordPatch(1L, 2L, setOf("type"), setOf("body_text", "title")))

        // Concurrent edit by another device bumped version by >1: only safe when guarded fields are a subset.
        assertTrue(canRebaseRecordPatch(1L, 3L, setOf("body_text"), setOf("body_text")))
        assertTrue(canRebaseRecordPatch(1L, 3L, setOf("body_text"), setOf("body_text", "read_paragraph_id")))
        assertFalse(canRebaseRecordPatch(1L, 3L, setOf("body_text"), setOf("note")))
        assertFalse(canRebaseRecordPatch(1L, 3L, setOf("body_text"), setOf("body_text", "note")))

        // Non-advancing or invalid versions never rebase.
        assertFalse(canRebaseRecordPatch(0L, 1L, setOf("body_text"), setOf("body_text")))
        assertFalse(canRebaseRecordPatch(2L, 2L, setOf("body_text"), setOf("body_text")))
    }

    @Test fun extractionMessageIsSeparatedFromFailureError() {
        val silent = Protocol.item(json(
            "id" to uuid(), "type" to "article", "title" to "演示视频", "read" to false,
            "source" to json("kind" to "x", "url" to "https://x.com/u/status/1"),
            "extraction" to json("state" to "succeeded", "coverage" to "full", "snapshot_id" to "s1",
                "message" to "视频无音轨，以下依据画面提炼。"),
            "processing" to json("state" to "idle"),
            "analysis" to json("summary" to "摘要", "reason" to "")
        ))
        assertEquals("视频无音轨，以下依据画面提炼。", silent.str("extraction_message"))
        assertEquals("", silent.str("extraction_error"))
        assertEquals("视频无音轨，以下依据画面提炼。", silent.extractionMessage())
        assertEquals("", recordState(silent))
        assertTrue(silent.hasReadingAnalysis())
        assertTrue(silent.unread())

        val partial = Protocol.item(json(
            "id" to uuid(), "type" to "article", "title" to "旧 X 视频", "read" to false,
            "source" to json("kind" to "x", "url" to "https://x.com/u/status/2"),
            "extraction" to json("state" to "partial", "coverage" to "partial", "snapshot_id" to "s2",
                "message" to "没有识别到口播，以下依据画面提炼。"),
            "processing" to json("state" to "idle"),
            "analysis" to json("summary" to "摘要", "reason" to "没有识别到口播，以下依据画面提炼。提炼只基于已取得的部分。")
        ))
        assertEquals("没有识别到口播，以下依据画面提炼。", partial.str("extraction_message"))
        assertEquals("", partial.str("extraction_error"))
        assertEquals("没有识别到口播，以下依据画面提炼。", partial.partialCoverageNotice())
        assertEquals("", recordState(partial))
        assertTrue(partial.unread())

        val failed = Protocol.item(json(
            "id" to uuid(), "type" to "article", "title" to "失败",
            "source" to json("kind" to "web", "url" to "https://example.com/404"),
            "extraction" to json("state" to "failed", "coverage" to "none", "message" to "页面不存在。"),
            "processing" to json("state" to "failed", "error" to json("message" to "页面不存在。"))
        ))
        assertEquals("页面不存在。", failed.str("extraction_error"))
        assertEquals("", failed.extractionMessage())
        assertEquals("提取失败", recordState(failed))
        assertFalse(failed.hasReadingAnalysis())
    }
}
