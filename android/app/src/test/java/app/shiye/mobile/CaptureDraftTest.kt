package app.shiye.mobile

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class CaptureDraftTest {
    @Test fun machineResultFillsUntouchedTextAndSurvivesRestore() {
        val draft = CaptureDraft().completed("finished-aac", 1500L)
        val result = draft.recognized("finished-aac", LocalTranscript.Text("本人核对"))
        assertEquals("本人核对", result.text)
        assertEquals("ready", result.recognition)
        assertFalse(result.shouldKeepBlank)
        assertEquals(result, CaptureDraft.decode(JSONObject(result.encode())))
    }

    @Test fun lateResultLeavesManualTextAndIntentionalClearingAlone() {
        val draft = CaptureDraft().completed("new", 1500L)
        val manual = draft.editText("Manual corrections")
        val finishedManual = manual.recognized("new", LocalTranscript.Text("Machine guess"))
        assertEquals("Manual corrections", finishedManual.text)
        assertEquals("Machine guess", finishedManual.suggestion)
        assertFalse(finishedManual.shouldKeepBlank)

        val cleared = manual.editText("")
        assertTrue(cleared.shouldKeepBlank)
        val finishedCleared = cleared.recognized("new", LocalTranscript.Text("Machine guess"))
        assertEquals("", finishedCleared.text)
        assertEquals("Machine guess", finishedCleared.suggestion)
        assertTrue(finishedCleared.shouldKeepBlank)

        assertEquals(draft, draft.recognized("replaced", LocalTranscript.Text("Old result")))
        val discarded = CaptureDraft()
        assertEquals(discarded, discarded.recognized("new", LocalTranscript.Text("Cancelled result")))
    }

    @Test fun onlyIntentionalClearingKeepsBlankBodyAndSurvivesRestore() {
        val pending = CaptureDraft().completed("audio-1", 1500L)
        assertFalse(pending.shouldKeepBlank)
        assertFalse(pending.editText("").shouldKeepBlank)
        assertFalse(pending.editText("   ").editText("").shouldKeepBlank)
        assertFalse(pending.recognized("audio-1", LocalTranscript.Failed).shouldKeepBlank)
        assertFalse(pending.recognized("audio-1", LocalTranscript.Unavailable).shouldKeepBlank)

        val ready = pending.recognized("audio-1", LocalTranscript.Text("本机转写文字"))
        assertFalse(ready.shouldKeepBlank)

        val cleared = ready.editText("")
        assertTrue(cleared.clearedBlank)
        assertTrue(cleared.shouldKeepBlank)
        assertEquals(cleared, CaptureDraft.decode(JSONObject(cleared.encode())))

        val clearedSpaces = ready.editText("  ")
        assertTrue(clearedSpaces.shouldKeepBlank)

        val restoredText = cleared.editText("重新输入")
        assertFalse(restoredText.clearedBlank)
        assertFalse(restoredText.shouldKeepBlank)

        val adopted = cleared.editText(cleared.suggestion)
        assertFalse(adopted.clearedBlank)
        assertFalse(adopted.shouldKeepBlank)

        val rerecorded = cleared.completed("audio-2", 2000L)
        assertFalse(rerecorded.edited)
        assertFalse(rerecorded.clearedBlank)
        assertFalse(rerecorded.shouldKeepBlank)
    }
}
