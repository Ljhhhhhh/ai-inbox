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
            assertEquals("think", record.str("processing_mode"))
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
        assertEquals("idea", empty.copy(text = "https://example.org").record().str("type"))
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
