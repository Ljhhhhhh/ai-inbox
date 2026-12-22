package app.shiye.mobile

import android.content.Context
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.SystemClock
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import kotlin.math.max

class Voice(private val context: Context) {
    private var recorder: MediaRecorder? = null
    private var player: MediaPlayer? = null
    private var started = 0L
    private var elapsed = 0L
    private var output: File? = null

    val isRecording: Boolean get() = recorder != null

    fun milliseconds(): Long = if (recorder != null) SystemClock.elapsedRealtime() - started else elapsed

    fun amplitude(): Float = runCatching { (recorder?.maxAmplitude ?: 0) / 32767f }.getOrDefault(0f)

    fun start(file: File) {
        closePlayback()
        check(recorder == null)
        @Suppress("DEPRECATION")
        val device = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(context) else MediaRecorder()
        try {
            device.setAudioSource(MediaRecorder.AudioSource.MIC)
            device.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            device.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            device.setAudioEncodingBitRate(64000)
            device.setAudioSamplingRate(44100)
            device.setAudioChannels(1)
            device.setOutputFile(file.absolutePath)
            device.prepare()
            device.start()
            output = file
            recorder = device
            started = SystemClock.elapsedRealtime()
            elapsed = 0L
        } catch (ex: Exception) {
            runCatching { device.release() }
            file.delete()
            throw ex
        }
    }

    fun finish(): Long {
        val device = recorder ?: return elapsed
        elapsed = milliseconds()
        val file = output
        try {
            device.stop()
            checkNotNull(file)
            check(file.length() > 0L)
            RandomAccessFile(file, "rw").use { it.fd.sync() }
            return elapsed
        } catch (ex: Exception) {
            file?.delete()
            throw ex
        } finally {
            runCatching { device.release() }
            recorder = null
            output = null
        }
    }

    fun abort() {
        val device = recorder
        val file = output
        recorder = null
        output = null
        elapsed = 0L
        runCatching { device?.release() }
        file?.delete()
    }

    fun play(file: File, onDone: () -> Unit) {
        closePlayback()
        val device = MediaPlayer()
        try {
            device.setDataSource(file.absolutePath)
            device.setOnCompletionListener { closePlayback(); onDone() }
            device.setOnErrorListener { _, _, _ -> closePlayback(); onDone(); true }
            device.prepare()
            player = device
            device.start()
        } catch (ex: Exception) {
            runCatching { device.release() }
            throw ex
        }
    }

    fun closePlayback() {
        runCatching { player?.release() }
        player = null
    }

    fun close() {
        abort()
        closePlayback()
    }
}

internal fun isVoiceAvailable(paired: Boolean, capabilities: JSONObject?): Boolean =
    paired && capabilities?.optJSONObject("transcription")?.optBoolean("available") == true

internal fun voiceTranscriptionAvailable(store: Store, paired: Boolean): Boolean =
    isVoiceAvailable(paired, cached(store, "capabilities"))

internal fun formatVoiceDuration(ms: Long): String {
    val totalSeconds = max(0L, ms / 1000L)
    val hours = totalSeconds / 3600L
    val minutes = (totalSeconds % 3600L) / 60L
    val seconds = totalSeconds % 60L
    return if (hours > 0L) "%d:%02d:%02d".format(hours, minutes, seconds)
    else "%d:%02d".format(minutes, seconds)
}

internal fun formatVoiceShort(ms: Long): String {
    val totalSeconds = max(1L, (ms + 500L) / 1000L)
    return if (totalSeconds < 60L) "${totalSeconds}\"" else formatVoiceDuration(totalSeconds * 1000L)
}
