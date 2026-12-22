package app.shiye.mobile

import org.json.JSONObject

internal data class CaptureDraft(
    val text: String = "",
    val audio: String = "",
    val duration: Long = 0L,
    val recording: String = "",
    val interrupted: Boolean = false,
    val edited: Boolean = false,
    val recognition: String = "",
    val suggestion: String = "",
    val clearedBlank: Boolean = false,
    /** 用户亲自选的类型；没选过是 null，由内容决定。 */
    val chosen: Kind? = null
) {
    val kind: Kind get() = chosen ?: Capture.defaultKind(text)
    val hasVoice: Boolean get() = audio.isNotBlank() || recording.isNotBlank() || interrupted
    val shouldKeepBlank: Boolean get() = audio.isNotBlank() && text.isBlank() && clearedBlank

    fun encode(): String = json(
        "text" to text, "audio" to audio, "duration" to duration, "recording" to recording,
        "interrupted" to interrupted, "edited" to edited, "recognition" to recognition, "suggestion" to suggestion,
        "cleared_blank" to clearedBlank, "chosen" to chosen?.name
    ).toString()

    fun editText(next: String): CaptureDraft {
        if (next == text) return this
        val nextBlank = next.isBlank()
        val nextCleared = when {
            !nextBlank -> false
            text.isNotBlank() -> true
            else -> clearedBlank
        }
        return copy(text = next, edited = true, clearedBlank = nextCleared)
    }

    fun completed(id: String, milliseconds: Long): CaptureDraft {
        val keepManual = edited && text.isNotBlank()
        return copy(
            text = if (keepManual) text else "", audio = id, duration = milliseconds, recording = "",
            interrupted = false, edited = keepManual, recognition = "pending", suggestion = "",
            clearedBlank = false
        )
    }

    fun recognized(id: String, result: LocalTranscript): CaptureDraft {
        if (id != audio || recording.isNotBlank() || recognition != "pending") return this
        return when (result) {
            is LocalTranscript.Text -> copy(recognition = "ready", suggestion = result.value,
                text = if (edited) text else result.value,
                clearedBlank = if (edited) clearedBlank else false)
            LocalTranscript.Unavailable -> copy(recognition = "unavailable")
            LocalTranscript.Failed -> copy(recognition = "failed")
        }
    }

    companion object {
        fun decode(data: JSONObject): CaptureDraft = CaptureDraft(
            data.str("text"), data.str("audio"), data.optLong("duration"), data.str("recording"),
            data.optBoolean("interrupted"), data.optBoolean("edited"), data.str("recognition"), data.str("suggestion"),
            data.optBoolean("cleared_blank"), Kind.entries.find { it.name == data.str("chosen") }
        )
    }
}

internal sealed interface LocalTranscript {
    data class Text(val value: String) : LocalTranscript
    data object Unavailable : LocalTranscript
    data object Failed : LocalTranscript
}
