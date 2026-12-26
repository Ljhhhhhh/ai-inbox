package app.fubiao.mobile.sunset

import app.fubiao.mobile.DraftAttachment
import app.fubiao.mobile.Kind
import app.fubiao.mobile.Protocol
import app.fubiao.mobile.str
import app.fubiao.mobile.sunsetCaptureNote
import app.fubiao.mobile.sunsetMayMerge
import org.junit.Assert.*
import org.junit.Test

class P7ShareImportTest {
    private val id = "00000000-0000-4000-8000-000000000001"
    private val secret = "PRIVATE-NOTE"

    private fun record(text: String, kind: Kind, note: String = secret, title: String = "",
                       attachments: List<DraftAttachment> = emptyList()) =
        shareRecord(id, text, title, note, "", false, kind, attachments)

    @Test
    fun timeInNoteOnlyProposes() {
        val task = record("看样件", Kind.task, note = "3小时后")
        assertEquals("proposed", task.str("reminder_state"))
        assertEquals("", task.str("remind_at"))
        assertEquals("unscheduled", record("看样件", Kind.idea, note = "3小时后").str("reminder_state"))
    }

    @Test
    fun onlyArticleShareMergesAndKeepsBothRemarks() {
        val link = record("看这个 https://example.com/a", Kind.article, note = "给老周")
        assertTrue(sunsetMayMerge(link))
        assertEquals("看这个\n给老周", sunsetCaptureNote(link))
        for (kind in listOf(Kind.task, Kind.idea, Kind.note)) {
            assertFalse(sunsetMayMerge(record("https://example.com/a", kind)))
        }
    }

    @Test
    fun onlyOtherAppsContentAddressesAreRead() {
        val own = "app.fubiao.mobile"
        assertTrue(shareSourceAllowed("content", "media", "com.android.providers.media", own))
        // 别的应用自己的文件地址照常读。
        assertTrue(shareSourceAllowed("content", "com.example.notes.fileprovider", "com.example.notes", own))
        assertFalse(shareSourceAllowed("file", "", null, own))
        assertFalse(shareSourceAllowed("android.resource", own, null, own))
        assertFalse(shareSourceAllowed("content", "$own.fileprovider", own, own))
        assertFalse(shareSourceAllowed("content", "$own.fileprovider", null, own))
        assertFalse(shareSourceAllowed("content", "other.alias", own, own))
    }

    @Test
    fun oversizedTextAndEmptyShareAreBlocked() {
        fun draft(text: String, skipped: List<ShareIssue> = emptyList()) = ShareDraft(text, "", "text/plain", emptyList(), skipped)
        assertNull(draft("a".repeat(ShareImport.MaxText)).blocked)
        assertEquals(ShareProblem.TextTooLong, draft("a".repeat(ShareImport.MaxText + 1)).blocked)
        assertEquals(ShareProblem.NoContent, draft(" ").blocked)
        assertEquals(ShareProblem.Source, draft("", listOf(ShareIssue("fubiao.db", ShareProblem.Source))).blocked)
    }

    @Test
    fun urlAndAttachmentOnlyKeepNotePrivate() {
        val link = record("https://example.com/a", Kind.article)
        assertEquals("example.com", link.str("title"))
        assertEquals("https://example.com/a", link.str("source_url"))
        val image = DraftAttachment("a", "image", "p.jpg", "image/jpeg", 1, "x")
        val photo = record("", Kind.idea, attachments = listOf(image))
        assertEquals("", photo.str("original_text"))
        assertEquals("", photo.str("body_text"))
        assertEquals("图片记录", photo.str("title"))
        assertFalse(secret in shared(photo))
    }

    @Test
    fun noteStaysOutOfTextAndTitle() {
        for (kind in Kind.entries) {
            val record = record("PublicText", kind)
            assertEquals("PublicText", record.str("original_text"))
            assertEquals("PublicText", record.str("body_text"))
            assertEquals(secret, record.str("note"))
            assertEquals(id, record.str("id"))
            assertFalse(secret in record.str("title"))
            assertFalse(secret in shared(record))
        }
        val wire = Protocol.create(record("PublicText", Kind.idea), emptyList())
        assertEquals("PublicText", wire.str("text"))
        assertEquals(secret, wire.str("note"))
    }

    private fun shared(record: org.json.JSONObject): String =
        (buildReadShare(record) as? ReadShareResult.Ready)?.content?.let { it.select(it.defaultMask).toPlainText() }.orEmpty()
}
