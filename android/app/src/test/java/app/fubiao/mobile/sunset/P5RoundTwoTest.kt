package app.fubiao.mobile.sunset

import androidx.compose.animation.core.FloatTweenSpec
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.LinearEasing
import app.fubiao.mobile.json
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class P5RoundTwoTest {
    @Test fun clockSamplesMatchBoardCurvesAndEndpoints() {
        fun sample(duration: Int, delay: Int, easing: Easing, target: List<Float>) {
            val clock = FloatTweenSpec(duration, delay, easing)
            val at = listOf(0, 25, 50, 75, 100).map {
                clock.getValueFromNanos((delay * 100L + duration * it) * 10_000L, 0f, 1f, 0f)
            }
            target.zip(at).forEach { (expected, actual) -> assertEquals(expected, actual, .025f) }
            println("$delay..${delay + duration} ms $at")
        }
        val io = listOf(0f, .188f, .762f, .959f, 1f)
        val out = listOf(0f, .607f, .878f, .975f, 1f)
        val linear = listOf(0f, .25f, .5f, .75f, 1f)
        sample(AskTiming.Tab, 0, EaseIO, io)
        sample(AskTiming.CitationDuration, AskTiming.CitationStart, EaseIO, io)
        sample(AskTiming.CitationFade, AskTiming.CitationStart, LinearEasing, linear)
        sample(AskTiming.PriorTurn, 0, EaseOut, out)
        sample(AskTiming.Section, AskTiming.NextTurnStart, EaseOut, out)
        sample(AskTiming.Section, AskTiming.SectionStagger, EaseOut, out)
        sample(AskTiming.ResultFade, 0, LinearEasing, linear)
        assertEquals(50, AskTiming.Stagger)
    }

    @Test fun exactPreviewEvidenceAndStaleRejection() {
        val targets = listOf("obsidian", "basic_memory")
        val previews = JSONArray(targets.map { json("target" to it, "content_hash" to "hash-$it") })
        val request = json("base_version" to 2, "content_hashes" to
            json("obsidian" to "hash-obsidian", "basic_memory" to "hash-basic_memory"))
        val latest = json("version" to 2, "status" to "draft", "text" to "试写", "previews" to previews)
        assertSame(request, validatedMemoryConfirmation(request, latest, targets, "试写", ""))
        previews.getJSONObject(0).put("content_hash", "changed")
        assertTrue(runCatching { validatedMemoryConfirmation(request, latest, targets, "试写", "") }.isFailure)
    }
}
