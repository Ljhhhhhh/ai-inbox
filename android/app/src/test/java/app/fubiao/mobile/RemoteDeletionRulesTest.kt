package app.fubiao.mobile

import app.fubiao.mobile.sunset.conflictLine
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 别处删掉时，什么算「只在这台手机上的话」。 */
class RemoteDeletionRulesTest {
    private fun op(kind: String, vararg body: Pair<String, Any?>) = Pending("1", "item", kind, json(*body), "")

    private fun holds(vararg ops: Pending) = holdsUnsentContent(ops.toList(), drafted = false)

    @Test fun wordsNotYetUploadedAreHeld() {
        for (field in listOf("title", "body_text", "note")) {
            assertTrue(field, holds(op("record", "base_version" to 1, field to "改过")))
        }
        // 清空也是用户做的修改。
        assertTrue(holds(op("record", "base_version" to 1, "body_text" to "")))
        assertTrue(holds(op("create", "original_text" to "新的")))
        assertTrue(holds(op("duplicate", "original_text" to "又记了一次")))
        assertTrue(holds(op("manual", "text" to "补的正文")))
        assertTrue(holds(op("message", "text" to "还没发的话")))
        assertTrue(holds(op("reminder", "base_version" to 0, "remind_at" to "2027-01-01T00:00:00Z")))
    }

    @Test fun frozenRequestsAreReadThroughTheirBody() {
        val frozen = json("method" to "PATCH", "path" to "/items/x", "body" to json("base_version" to 1, "note" to "备注"))
        assertTrue(holds(Pending("1", "item", "record", frozen, "")))
    }

    @Test fun organisingAloneIsDropped() {
        assertFalse(holds())
        assertFalse(holds(op("record", "base_version" to 1, "archived" to true)))
        assertFalse(holds(op("record", "base_version" to 1, "type" to "task")))
        assertFalse(holds(op("item_flag", "bookmarked" to true)))
        assertFalse(holds(op("task", "status" to "done")))
        assertFalse(holds(op("reminder", "base_version" to 2)))
        assertFalse(holds(op("processing", "stage" to "transcribe")))
        assertFalse(holds(op("skill", "skill_id" to "s")))
    }

    @Test fun askButtonsAreNotTheUsersWordsButTheirFilesAre() {
        assertFalse(holds(op("message", "text" to "先跳过这个问题，请问下一个。", "attachments" to JSONArray())))
        assertFalse(holds(op("message", "text" to "请换个问法，还是问这个问题。")))
        assertTrue(holds(op("message", "text" to "请换个问法，还是问这个问题。",
            "attachments" to JSONArray().put(json("id" to "a")))))
    }

    @Test fun deletingHereTooLeavesNothingToDecide() {
        assertFalse(holdsUnsentContent(listOf(op("record", "body_text" to "改过"), op("delete")), drafted = true))
    }

    @Test fun draftsAloneAreHeld() {
        assertTrue(holdsUnsentContent(emptyList(), drafted = true))
    }

    @Test fun mergedRecordsDoNotNeedTheirCreateAgain() {
        assertFalse(holdsUnsentContent(listOf(op("create", "original_text" to "新的")), drafted = false, merged = true))
        assertTrue(holdsUnsentContent(listOf(op("record", "note" to "备注")), drafted = false, merged = true))
    }

    @Test fun onlyChangedEditorFieldsOfThisRecordCount() {
        val stored = mapOf(
            "edit:a:body_text" to "改到一半", "edit:a:base:body_text" to "原文",
            "edit:a:title" to "没动", "edit:a:base:title" to "没动",
            "edit:a:type" to "task", "edit:a:base:type" to "idea",
            "edit:a:op-1:note" to "修同步稿时写的", "edit:a:op-1:base:note" to "",
            "manual:a:text" to "补到一半", "manual:a:base:text" to "",
            "edit:ab:body_text" to "别的记录", "edit:ab:base:body_text" to "",
        )
        assertEquals(listOf("改到一半", "修同步稿时写的", "补到一半").sorted(), unsavedEdits("a", stored).map { it.value }.sorted())
    }

    @Test fun keptAttachmentIdsAreStableAndNew() {
        val first = keptFileId("copy", "old")
        assertEquals(first, keptFileId("copy", "old"))
        assertFalse(first == keptFileId("other", "old"))
        assertEquals(first, java.util.UUID.fromString(first).toString())
    }

    @Test fun statusLinesSayWhatIsWaiting() {
        assertEquals("有 2 页两边改得不一样", conflictLine(2, 0))
        assertEquals("有 2 页在别处删掉了", conflictLine(2, 2))
        assertEquals("有 2 页要你选一下", conflictLine(2, 1))
    }
}
