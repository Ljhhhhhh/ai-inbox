package app.shiye.mobile

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.annotation.RequiresApi
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.util.Locale
import kotlin.coroutines.coroutineContext
import kotlin.coroutines.resume

internal suspend fun transcribeLocally(context: Context, recording: File): LocalTranscript {
    if (Build.VERSION.SDK_INT < 33) return LocalTranscript.Unavailable
    return withContext(Dispatchers.Main.immediate) {
        if (!SpeechRecognizer.isOnDeviceRecognitionAvailable(context)) return@withContext LocalTranscript.Unavailable
        try {
            withTimeoutOrNull(45_000) { recognizeAudio(context, recording) } ?: LocalTranscript.Failed
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            LocalTranscript.Failed
        }
    }
}

@RequiresApi(33)
private suspend fun recognizeAudio(context: Context, recording: File): LocalTranscript {
    val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
    var pcm: File? = null
    try {
        val command = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
        val listener = SegmentListener()
        recognizer.setRecognitionListener(listener)
        val language = suspendCancellableCoroutine<String?> { result ->
            recognizer.checkRecognitionSupport(command, context.mainExecutor, object : RecognitionSupportCallback {
                override fun onSupportResult(support: RecognitionSupport) {
                    val chinese = support.installedOnDeviceLanguages.filter { tag ->
                        Locale.forLanguageTag(tag).language in listOf("zh", "cmn")
                    }
                    if (result.isActive) result.resume(chinese.firstOrNull { it == Locale.getDefault().toLanguageTag() }
                        ?: chinese.firstOrNull { it == "zh-CN" } ?: chinese.firstOrNull())
                }

                override fun onError(error: Int) {
                    if (result.isActive) result.resume(null)
                }
            })
        } ?: return LocalTranscript.Unavailable

        val rawAudio = File.createTempFile("voice-local-", ".pcm", context.cacheDir).also { pcm = it }
        val format = withContext(Dispatchers.IO) { decodeSpeechAudio(recording, rawAudio) }
        ParcelFileDescriptor.open(rawAudio, ParcelFileDescriptor.MODE_READ_ONLY).use { audio ->
            rawAudio.delete()
            command.putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, audio)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, format.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, format.getInteger(MediaFormat.KEY_SAMPLE_RATE))
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                .putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_AUDIO_SOURCE)
            return suspendCancellableCoroutine { result ->
                listener.complete = { transcript -> if (result.isActive) result.resume(transcript) }
                recognizer.startListening(command)
            }
        }
    } finally {
        try {
            recognizer.destroy()
        } finally {
            pcm?.delete()
        }
    }
}

private class SegmentListener : RecognitionListener {
    private val segments = mutableListOf<String>()
    var complete: (LocalTranscript) -> Unit = {}

    override fun onSegmentResults(results: Bundle) {
        results.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
            ?.trim()?.takeIf(String::isNotEmpty)?.let(segments::add)
    }

    override fun onEndOfSegmentedSession() {
        val text = segments.joinToString(" ")
        complete(if (text.isBlank()) LocalTranscript.Failed else LocalTranscript.Text(text))
    }

    override fun onResults(results: Bundle?) {
        // An implementation that ignored the supplied audio might return a microphone result here.
        if (segments.isEmpty()) complete(LocalTranscript.Failed)
    }

    override fun onError(error: Int) = complete(LocalTranscript.Failed)
    override fun onReadyForSpeech(params: Bundle?) = Unit
    override fun onBeginningOfSpeech() = Unit
    override fun onRmsChanged(rmsdB: Float) = Unit
    override fun onBufferReceived(buffer: ByteArray?) = Unit
    override fun onEndOfSpeech() = Unit
    override fun onPartialResults(partialResults: Bundle?) = Unit
    override fun onEvent(eventType: Int, params: Bundle?) = Unit
}

internal suspend fun decodeSpeechAudio(source: File, target: File): MediaFormat {
    val extractor = MediaExtractor()
    try {
        extractor.setDataSource(source.absolutePath)
        val track = (0 until extractor.trackCount).first {
            extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
        }
        extractor.selectTrack(track)
        val inputFormat = extractor.getTrackFormat(track)
        val decoder = MediaCodec.createDecoderByType(checkNotNull(inputFormat.getString(MediaFormat.KEY_MIME)))
        try {
            decoder.configure(inputFormat, null, null, 0)
            decoder.start()
            var inputEnded = false
            var outputEnded = false
            val info = MediaCodec.BufferInfo()
            target.outputStream().use { output ->
                val bytes = ByteArray(65536)
                while (!outputEnded) {
                    coroutineContext.ensureActive()
                    if (!inputEnded) {
                        val inputIndex = decoder.dequeueInputBuffer(10_000)
                        if (inputIndex >= 0) {
                            val input = checkNotNull(decoder.getInputBuffer(inputIndex))
                            val length = extractor.readSampleData(input, 0)
                            inputEnded = length < 0
                            decoder.queueInputBuffer(inputIndex, 0, length.coerceAtLeast(0),
                                if (inputEnded) 0 else extractor.sampleTime,
                                if (inputEnded) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                            if (!inputEnded) extractor.advance()
                        }
                    }
                    val index = decoder.dequeueOutputBuffer(info, 10_000)
                    if (index >= 0) {
                        val buffer = checkNotNull(decoder.getOutputBuffer(index))
                        buffer.position(info.offset).limit(info.offset + info.size)
                        while (buffer.hasRemaining()) {
                            val count = minOf(buffer.remaining(), bytes.size)
                            buffer.get(bytes, 0, count)
                            output.write(bytes, 0, count)
                        }
                        outputEnded = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        decoder.releaseOutputBuffer(index, false)
                    }
                }
            }
            val format = decoder.outputFormat
            check(target.length() > 0 && (!format.containsKey(MediaFormat.KEY_PCM_ENCODING) ||
                format.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_16BIT))
            return format
        } finally {
            decoder.release()
        }
    } finally {
        extractor.release()
    }
}
