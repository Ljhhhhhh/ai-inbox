package app.fubiao.mobile.sunset

import app.fubiao.mobile.json
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneOffset

class P5DataTest {
    @Test fun scopeFreezesOnlyVisibleAndReferenceableIds() {
        val hits = mutableListOf(
            SearchHit("a", "a", "A", "", fromServer = true),
            SearchHit("a-copy", "a", "A", ""),
            SearchHit("b", "b", "B", ""),
            SearchHit("local", "unuploaded", "未同步", ""),
            SearchHit("external", "", "外部", "")
        )
        val scope = freezeAskScope(hits, setOf("a", "b", "c"))
        hits.clear()
        assertEquals(2, scope.excluded)
        val body = scopedQuestion("q", "也想知道 C", scope, false, "Asia/Taipei")
        assertEquals("""["a","b"]""", body.getJSONArray("item_ids").toString())
        assertFalse(body.getBoolean("include_knowledge"))
        assertTrue(scopedQuestion("q", "单独问", null, false, "Asia/Taipei").isNull("item_ids"))
    }

    @Test fun invalidSearchScopeCannotBecomeGlobalOrSilentlyTruncate() {
        val noIds = AskScope(emptyList(), 4)
        val tooMany = AskScope(List(101) { it.toString() }, 0)
        for (scope in listOf(noIds, tooMany)) {
            assertFalse(scope.usable)
            assertThrows(IllegalStateException::class.java) {
                scopedQuestion("q", "问题", scope, false, "Asia/Taipei")
            }
        }
    }

    @Test fun explicitBlankBodyStopsLegacyAndTranscriptFallback() {
        val record = json("id" to "a", "title" to "尺寸", "original_text" to "旧稿", "transcript" to "机器转字",
            "body_text" to "")
        assertEquals("", recordWords(record))
        assertEquals(emptyList<SearchHit>(), localSearch(listOf(record), emptyMap(), "机器转字",
            Instant.EPOCH, ZoneOffset.UTC))
        assertEquals(emptyList<SearchHit>(), localSearch(listOf(record), emptyMap(), "旧稿",
            Instant.EPOCH, ZoneOffset.UTC))
        record.remove("body_text")
        assertEquals("旧稿", recordWords(record))
    }

    @Test fun confirmRequiresEverySelectedPreviewHash() {
        val a = json("target" to "obsidian", "content_hash" to "a")
        val b = json("target" to "basic_memory", "content_hash" to "b")
        val targets = listOf("obsidian", "basic_memory")
        assertNull(memoryHashes(targets, listOf(a)))
        assertEquals("a", memoryHashes(targets, listOf(a, b))?.getString("obsidian"))
        assertEquals("b", memoryHashes(targets, listOf(a, b))?.getString("basic_memory"))
        b.put("error", json("message" to "不可写"))
        assertNull(memoryHashes(targets, listOf(a, b)))
        assertEquals("a", memoryHashes(listOf("obsidian"), listOf(a, b))?.getString("obsidian"))
    }

    @Test fun withdrawnPlaceholderDoesNotKeepConversationBusy() {
        val row = json("role" to "assistant", "status" to "queued")
        assertTrue(talkBusy(listOf(row), emptyList()))
        row.put("sunset_withdrawn", true)
        assertFalse(talkBusy(listOf(row), emptyList()))
    }
}
