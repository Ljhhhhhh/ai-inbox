package app.fubiao.mobile.sunset

import app.fubiao.mobile.json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.json.JSONObject

class RowMenuTest {
    private fun actions(record: JSONObject, paired: Boolean = true, queued: Boolean = false) =
        rowActions(record, paired, queued, canShare = true)

    private fun item(type: String, state: String = "unscheduled") =
        json("id" to "a", "type" to type, "reminder_state" to state)

    @Test fun todoWithAndWithoutReminder() {
        assertEquals(listOf(RowAction.Done, RowAction.Time, RowAction.CancelReminder, RowAction.Archive,
            RowAction.Share, RowAction.Delete), actions(item("task", "scheduled")))
        assertEquals(listOf(RowAction.Done, RowAction.Time, RowAction.ToIdea, RowAction.Archive,
            RowAction.Share, RowAction.Delete), actions(item("task")))
    }

    @Test fun ideaArticleAndFinishedTodo() {
        assertEquals(listOf(RowAction.ToTask, RowAction.Archive, RowAction.Share, RowAction.Delete), actions(item("idea")))
        val plain = listOf(RowAction.Archive, RowAction.Share, RowAction.Delete)
        assertEquals(plain, actions(item("article")))
        assertEquals(plain, actions(item("task", "completed")))
    }

    @Test fun retryOnlyAfterFailureAndWhenConnected() {
        val failed = item("article").put("processing_state", "failed").put("processing", json("stage" to "analyze"))
        assertEquals("analyze", retryStage(failed))
        assertEquals(RowAction.Retry, actions(failed).first())
        assertEquals(RowAction.Archive, actions(failed, paired = false).first())
        assertEquals(RowAction.Archive, actions(failed, queued = true).first())
        assertEquals("transcribe", retryStage(item("idea").put("audio_id", "v").put("transcript_state", "failed")))
    }

    @Test fun placementBelowAndAutoFlipAbove() {
        val below = computeRowMenuPlacement(
            anchorTopPx = 300f, anchorHeightPx = 74f,
            viewportWidthPx = 347f, viewportHeightPx = 754f,
            safeTopPx = 36f, safeBottomPx = 24f,
            cardHeightPx = 74f, menuHeightPx = 230f, menuWidthPx = 276f,
            gapPx = 10f, edgeInsetPx = 14f,
        )
        assertFalse(below.flipped)
        assertEquals(300f, below.cardY, 0.5f)
        assertEquals(384f, below.menuY, 0.5f)

        val flipped = computeRowMenuPlacement(
            anchorTopPx = 620f, anchorHeightPx = 74f,
            viewportWidthPx = 347f, viewportHeightPx = 754f,
            safeTopPx = 36f, safeBottomPx = 24f,
            cardHeightPx = 74f, menuHeightPx = 230f, menuWidthPx = 276f,
            gapPx = 10f, edgeInsetPx = 14f,
        )
        assertTrue(flipped.flipped)
        assertTrue(flipped.menuY < flipped.cardY)
        assertTrue(flipped.cardY + 74f <= 754f - 24f - 14f + 0.5f)

        val centered = computeRowMenuPlacement(
            anchorTopPx = null, anchorHeightPx = 0f,
            viewportWidthPx = 347f, viewportHeightPx = 754f,
            safeTopPx = 36f, safeBottomPx = 24f,
            cardHeightPx = 74f, menuHeightPx = 230f, menuWidthPx = 276f,
            gapPx = 10f, edgeInsetPx = 14f,
        )
        assertFalse(centered.flipped)
        assertEquals(centered.cardY, centered.startCardY, 0.5f)
    }
}
