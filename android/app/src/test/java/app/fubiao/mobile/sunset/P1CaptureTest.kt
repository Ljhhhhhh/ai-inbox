package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.junit.Assert.*
import org.junit.Test

class P1CaptureTest {
    private val link = "https://example.test/article?utm_source=fixture"

    @Test fun onlyPlainAutomaticAndArticleLinksCanMerge() {
        assertTrue(sunsetMayMerge(Capture.record(link, "", "", false, null)))
        assertTrue(sunsetMayMerge(Capture.record(link, "", "", false, Kind.article)))
        for (kind in listOf(Kind.task, Kind.idea, Kind.note)) {
            assertFalse(sunsetMayMerge(Capture.record(link, "", "", false, kind)))
        }
        val file = DraftAttachment(uuid(), "file", "example.txt", "text/plain", 5, "a".repeat(64))
        assertFalse(sunsetMayMerge(Capture.record(link, "", "", false, Kind.article, listOf(file))))
        assertFalse(sunsetMayMerge(Capture.record(link, "", uuid(), false, Kind.article)))
        assertFalse(sunsetMayMerge(Capture.record("只有文字", "", "", false, Kind.article)))
    }

    @Test fun duplicateNoteFollowsTheWireFieldsInOrder() {
        val record = Capture.record("附言 $link", "", "", false, Kind.article).put("note", "备注")
        assertEquals("附言\n备注", sunsetCaptureNote(record))
        assertEquals("", sunsetCaptureNote(Capture.record(link, "", "", false, Kind.article)))
    }

    @Test fun legacyDraftStillDecodesAndNewGenerationSurvivesReopen() {
        val legacy = QuickDraft.decode("""{"text":"旧稿","kind":"note","chosen":true}""")
        assertEquals(Kind.note, legacy.chosen)
        assertEquals(0L, legacy.generation)
        val edited = legacy.copy(generation = 15L, remindOff = true)
        assertEquals(edited, QuickDraft.decode(edited.encode()))
    }
}
