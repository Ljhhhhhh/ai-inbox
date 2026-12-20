package app.shiye.mobile

import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.io.File

/** Setup and codec checks for the isolated voice149 emulator and synthetic audio only. */
class VoiceDraftValidationTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val arguments = InstrumentationRegistry.getArguments()
    private val store = Store.of(context)

    @Test fun pairIsolatedClient() = runBlocking {
        val base = checkNotNull(arguments.getString("base"))
        val code = checkNotNull(arguments.getString("pairing_code"))
        assertEquals("http://10.0.2.2:18763", base)
        Network(context).pair(base, code)
    }

    @Test fun stageAacInLocalDraftAndDecode() = runBlocking {
        val id = checkNotNull(arguments.getString("audio_id"))
        val title = checkNotNull(arguments.getString("title"))
        val fixture = File(context.filesDir, "voice149-qa.m4a")
        val file = store.audio(id)
        fixture.copyTo(file)
        val pcm = File.createTempFile("test-aac-", ".pcm", context.cacheDir)
        try {
            val format = decodeSpeechAudio(file, pcm)
            assertTrue(format.getInteger(android.media.MediaFormat.KEY_SAMPLE_RATE) > 0)
            assertTrue(pcm.length() > 0)
        } finally {
            pcm.delete()
        }
        val duration = checkNotNull(playableDuration(file))
        store.saveCaptureDraft(CaptureDraft(text = title, audio = id, duration = duration,
            edited = true, recognition = "unavailable"))
        assertNull(store.records().find { it.str("audio_id") == id })
        assertFalse(store.pending().any { it.payload.str("audio_id") == id })
    }
}
