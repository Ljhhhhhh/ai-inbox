package app.shiye.mobile

import org.junit.Assert.*
import org.junit.Test

class QuickDraftTest {
    @Test fun restorePreservesOriginalAndExplicitChoices() {
        val text = "  明天提醒我 核对 🌿\nhttps://example.org/  "
        Kind.entries.forEach { kind ->
            val draft = QuickDraft(text, kind, think = true)
            val restored = QuickDraft.decode(draft.encode())
            assertEquals(draft, restored)
            val record = restored.record()
            assertEquals(text, record.str("original_text"))
            assertEquals(kind.name, record.str("type"))
            assertEquals("user", record.str("type_source"))
            assertEquals(if (kind == Kind.article) "save" else "think", record.str("processing_mode"))
            assertEquals("", record.str("audio_id"))
        }
    }

    @Test fun freshDraftDefaultsToIdeaAndSaveOnly() {
        assertEquals(QuickDraft(), QuickDraft.decode(""))
        val empty = QuickDraft.decode(QuickDraft().encode())
        assertEquals(Kind.idea, empty.kind)
        val record = empty.copy(text = "提醒我取快递").record()
        assertEquals("idea", record.str("type"))
        assertEquals("user", record.str("type_source"))
        assertEquals("save", record.str("processing_mode"))
    }

    @Test fun defaultWithLinkIsReadingBeforeAndAfterSync() {
        val draft = QuickDraft("看看这个 https://example.org/a")
        assertEquals(Kind.article, draft.kind)
        val record = draft.record()
        assertEquals("article", record.str("type"))
        // 明确把类型发给服务器，同步后不会被改判。
        assertEquals("article", Protocol.create(record, null).str("type"))
        assertEquals("article", CaptureDraft(text = draft.text).kind.name)
    }

    @Test fun defaultPlainTextIsAlwaysIdeaEvenWhenItSoundsLikeATask() {
        for (text in listOf("一句话", "提醒我明天下午三点交清单", "记得取快递", "example.org 没有协议头")) {
            val draft = QuickDraft(text)
            assertEquals(Kind.idea, draft.kind)
            val record = draft.record()
            assertEquals("idea", record.str("type"))
            assertEquals("idea", Protocol.create(record, null).str("type"))
            assertEquals(Kind.idea, CaptureDraft(text = text).kind)
        }
    }

    @Test fun chosenIdeaSurvivesALinkAndRestore() {
        val draft = QuickDraft("https://example.org", chosen = Kind.idea)
        assertEquals(Kind.idea, draft.kind)
        assertEquals("idea", draft.record().str("type"))
        assertEquals(Kind.idea, QuickDraft.decode(draft.encode()).chosen)
        val capture = CaptureDraft(text = "https://example.org", chosen = Kind.idea)
        assertEquals(Kind.idea, CaptureDraft.decode(org.json.JSONObject(capture.encode())).kind)
    }

    @Test fun oldDraftsStillDecode() {
        fun old(kind: String, text: String) = QuickDraft.decode(json("text" to text, "kind" to kind, "think" to true).toString())
        // 旧版的「想法」只是默认值，其余类型是用户选的。
        assertNull(old("idea", "https://example.org").chosen)
        assertEquals(Kind.article, old("idea", "https://example.org").kind)
        assertEquals(Kind.idea, old("idea", "提醒我取快递").kind)
        assertEquals(Kind.note, old("note", "https://example.org").chosen)
        assertTrue(old("task", "取快递").think)
        assertNull(CaptureDraft.decode(json("text" to "https://example.org")).chosen)
    }

    @Test fun oneTapOnTheTypeLabelGoesBackToIdea() {
        val link = QuickDraft("https://example.org")
        assertEquals(Kind.idea, link.clearKind().kind)
        assertEquals(Kind.article, link.clearKind().clearKind().kind)
        assertNull(QuickDraft("交清单", chosen = Kind.task).clearKind().chosen)
    }

    @Test fun hiddenThinkingIsNeverSubmitted() {
        val draft = QuickDraft("一个想法", think = true)
        assertEquals("think", draft.record(canThink = true).str("processing_mode"))
        assertEquals("save", draft.record(canThink = false).str("processing_mode"))
        assertEquals("save", QuickDraft("https://example.org", think = true).record().str("processing_mode"))
    }

    @Test fun unpairedIsNormalWhileRealFailuresStillWarn() {
        fun badge(paired: Boolean = false, ever: Boolean = false, rejected: Boolean = false, error: Boolean = false,
                  waiting: Boolean = true, online: Boolean = true) = syncBadge(paired, ever, rejected, error, waiting, online)
        assertEquals(SyncBadge.Local, badge())
        assertEquals(SyncBadge.Local, badge(online = false))
        assertFalse(SyncBadge.Local.warning)
        assertEquals(SyncBadge.Invalid, badge(rejected = true))
        assertEquals(SyncBadge.Expired, badge(ever = true, error = true))
        assertEquals(SyncBadge.Failed, badge(paired = true, ever = true, error = true))
        assertEquals(SyncBadge.Offline, badge(paired = true, ever = true, online = false))
        assertEquals(SyncBadge.Syncing, badge(paired = true, ever = true))
        assertEquals(SyncBadge.None, badge(paired = true, ever = true, waiting = false))
        val reading = QuickDraft("https://example.org").record()
        assertEquals("连接后可提炼", recordState(reading, paired = false))
        assertEquals("", recordState(reading, paired = true))
    }

    @Test(expected = IllegalArgumentException::class)
    fun blankTextNeverCreatesAnItem() {
        val draft = QuickDraft(" \n　", Kind.task, true)
        assertFalse(draft.canSubmit)
        draft.record()
    }

    @Test fun syncBadgeRequiresAcknowledgementAndShowsAnyFailedOperation() {
        val record = QuickDraft("试产").record()
        val operation = Pending("request", record.str("id"), "record", record, "")
        assertEquals(RecordSync.Local, recordSync(record, emptyList()))
        record.put("version", 1)
        assertEquals(RecordSync.Synced, recordSync(record, emptyList()))
        assertEquals(RecordSync.Conflict, recordSync(record, emptyList(), conflict = true))
        assertEquals(RecordSync.Pending, recordSync(record, listOf(operation)))
        assertEquals(RecordSync.Failed, recordSync(record, listOf(operation, operation.copy(error = "冲突"))))
    }
}
