package app.shiye.mobile

import android.content.Context
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.SystemClock
import java.io.File
import java.io.RandomAccessFile

class Voice(private val context: Context) {
    private var recorder: MediaRecorder? = null
    private var player: MediaPlayer? = null
    private var started = 0L
    private var elapsed = 0L
    private var paused = false
    private var output: File? = null

    fun milliseconds(): Long = elapsed + if (recorder != null && !paused) SystemClock.elapsedRealtime() - started else 0

    fun amplitude(): Float = (recorder?.maxAmplitude ?: 0) / 32767f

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
            elapsed = 0
            paused = false
        } catch (ex: Exception) {
            device.release()
            file.delete()
            throw ex
        }
    }

    fun pause() {
        recorder?.pause()
        elapsed = milliseconds()
        paused = true
    }

    fun resume() {
        recorder?.resume()
        started = SystemClock.elapsedRealtime()
        paused = false
    }

    fun finish(): Long {
        val device = recorder ?: return elapsed
        elapsed = milliseconds()
        try {
            device.stop()
            val file = checkNotNull(output)
            check(file.length() > 0)
            RandomAccessFile(file, "rw").use { it.fd.sync() }
            return elapsed
        } catch (ex: Exception) {
            output?.delete()
            throw ex
        } finally {
            device.release()
            recorder = null
            paused = false
        }
    }

    fun abort() {
        recorder?.release()
        recorder = null
        paused = false
        elapsed = 0L
        output = null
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
            device.release()
            throw ex
        }
    }

    fun closePlayback() {
        player?.release()
        player = null
    }

    fun close() {
        runCatching { finish() }
        closePlayback()
    }
}

/** A recording killed before the container is finalized may not have a playable track. */
internal fun playableDuration(file: File): Long? {
    if (!file.isFile || file.length() == 0L) return null
    val reader = MediaMetadataRetriever()
    return try {
        reader.setDataSource(file.absolutePath)
        reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()?.takeIf { it > 0 }
    } catch (_: RuntimeException) {
        null
    } finally {
        reader.release()
    }
}
