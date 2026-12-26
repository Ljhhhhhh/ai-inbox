package app.fubiao.mobile.sunset

import app.fubiao.mobile.Pending
import app.fubiao.mobile.json
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

class P4SettingsTest {
    private val id = "fixture"
    private val now = Instant.parse("2026-01-01T00:00:00Z")

    @Test fun mixedConflictReadsLastFieldValueAndRequiresAFreshServerSnapshot() {
        val before = json("id" to id, "version" to 3, "title" to "新版标题", "body_text" to "手机后稿")
        val stale = json("id" to id, "version" to 2, "title" to "旧版标题", "body_text" to "服务器旧稿")
        val edits = listOf(
            Pending("first", id, "record", json("base_version" to 1, "body_text" to "手机旧稿", "note" to "我的备注"), "冲突"),
            Pending("bookmark", id, "item_flag", json("bookmarked" to true), ""),
            Pending("later", id, "record", json("base_version" to 2, "body_text" to "手机后稿"), "")
        )
        val blocked = ConflictVersion(before, stale, edits)
        assertTrue(blocked.needsRefresh)
        assertFalse(blocked.canKeep(now))
        val fresh = json("id" to id, "version" to 3, "title" to "新版标题", "body_text" to "服务器新稿")
        val shown = ConflictVersion(before, fresh, edits)
        assertTrue(shown.canKeep(now))
        assertEquals(listOf("手机后稿", "我的备注"), shown.differences.map { it.mine })
        assertEquals("手机后稿\n服务器新稿", shown.differences.first().merged())
        assertTrue("正文、备注" in fate(false, shown.differences, fresh))
        assertTrue(shown.sameChoice(ConflictVersion(before, fresh, edits.filter { it.kind != "item_flag" })))
        assertFalse(shown.sameChoice(ConflictVersion(before, fresh, edits.dropLast(1))))
    }

    @Test fun completedDeletedAndExpiredRemindersCannotApplyTheOldDraft() {
        val draft = json("conflict_kind" to "reminder", "draft_action" to "rescheduled",
            "draft_remind_at" to now.plusSeconds(60).toString())
        val current = json("id" to id, "type" to "task", "reminder_state" to "scheduled")
        assertTrue(ConflictVersion(current, draft, emptyList()).canKeep(now))
        assertFalse(ConflictVersion(current, draft, emptyList()).canKeep(now.plusSeconds(60)))
        for (changed in listOf(
            json("id" to id, "type" to "task", "reminder_state" to "completed"),
            json("id" to id, "type" to "task", "deleted_at" to now.toString())
        )) assertFalse(ConflictVersion(changed, draft, emptyList()).canKeep(now))
    }

    @Test fun allFourRecordTypesReachRepairAndMessageReturnsToItsConversation() {
        for (kind in listOf("article", "task", "idea", "note")) {
            val record = json("id" to id, "type" to kind)
            for (operation in listOf("create", "duplicate")) {
                val op = Pending("op", id, operation, json(), "无法保存")
                for (error in RepairableInputErrors) assertEquals("edit:$id/repair", pendingRecovery(op, error, record))
                assertNull(pendingRecovery(op, "", record))
            }
        }
        val message = Pending("op", id, "message", json(), "无法保存")
        assertEquals("talk:$id", pendingRecovery(message, "validation_error", json("id" to id)))
    }

    @Test fun wholePendingRowNeedsConfirmationForEveryOperation() {
        val ops = listOf(Pending("a", id, "record", json(), ""), Pending("b", id, "item_flag", json(), ""))
        assertFalse(allPendingConfirmed(ops, listOf("a")))
        assertFalse(allPendingConfirmed(ops, emptyList()))
        assertTrue(allPendingConfirmed(ops, listOf("a", "b")))
    }

    @Test fun inviteLifetimeUsesReportedDeadline() {
        assertEquals(12_000L, inviteLifetime(now.plusSeconds(12), now))
        assertEquals(0L, inviteLifetime(now.minusSeconds(1), now))
        assertEquals(0L, inviteLifetime(null, now))
    }
}
