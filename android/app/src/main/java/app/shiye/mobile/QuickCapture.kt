package app.shiye.mobile

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal data class QuickDraft(
    val text: String = "",
    val kind: Kind = Kind.idea,
    val think: Boolean = false,
    val attachments: List<DraftAttachment> = emptyList()
) {
    val canSubmit get() = text.isNotBlank() || attachments.isNotEmpty()

    fun record(): JSONObject {
        require(canSubmit)
        return Capture.record(text, "", "", think, kind, attachments)
    }

    fun encode() = json(
        "text" to text,
        "kind" to kind.name,
        "think" to think,
        "attachments" to JSONArray().apply { attachments.forEach { put(it.encode()) } }
    ).toString()

    companion object {
        fun decode(saved: String): QuickDraft {
            if (saved.isBlank()) return QuickDraft()
            val data = JSONObject(saved)
            return QuickDraft(
                data.str("text"),
                Kind.entries.find { it.name == data.str("kind") } ?: Kind.idea,
                data.optBoolean("think"),
                DraftAttachment.decodeList(data.optJSONArray("attachments"))
            )
        }
    }
}

internal data class QuickReceipt(val id: String, val duplicate: Boolean, val needsRepair: Boolean)

// Scoped to the activity, so changing sections or rotating cannot cancel an in-flight creation.
internal class QuickCapture(application: Application) : AndroidViewModel(application) {
    private val store = Store.of(application)
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private val writes = Dispatchers.IO.limitedParallelism(1)
    private var pendingEdit: Job? = null
    var draft by mutableStateOf(store.quickDraft())
        private set
    var busy by mutableStateOf(false)
        private set
    var error by mutableStateOf("")
        private set
    var receipt by mutableStateOf<QuickReceipt?>(null)
        private set

    fun edit(next: QuickDraft) {
        if (busy || next == draft) return
        draft = next
        error = ""
        pendingEdit?.cancel()
        pendingEdit = viewModelScope.launch {
            try {
                withContext(writes) { store.saveQuickDraft(next) }
            } catch (ex: CancellationException) {
                throw ex
            } catch (_: Exception) {
                if (draft == next && !busy) error = "草稿暂未保存"
            }
        }
    }

    fun submit() {
        val input = draft
        if (busy || !input.canSubmit) return
        busy = true
        error = ""
        viewModelScope.launch {
            try {
                val (id, duplicate) = withContext(writes) { store.submitQuickDraft(input) }
                draft = QuickDraft()
                receipt = QuickReceipt(id, duplicate, containsNullCharacter(input.text))
            } catch (ex: CancellationException) {
                throw ex
            } catch (_: Exception) {
                error = "保存失败，内容已保留"
                return@launch
            } finally {
                busy = false
            }
            SyncWorker.enqueue(getApplication())
        }
    }

    fun submitVoice(audioId: String, duration: Long) {
        if (busy || audioId.isBlank()) return
        val input = draft
        busy = true
        error = ""
        viewModelScope.launch {
            try {
                val record = Capture.record("", "", audioId, input.think, input.kind)
                    .put("voice_duration", duration)
                val (id, duplicate) = withContext(writes) { store.capture(record) }
                val nextDraft = input.copy(kind = Kind.idea, think = false)
                draft = nextDraft
                withContext(writes) { store.saveQuickDraft(nextDraft) }
                receipt = QuickReceipt(id, duplicate, false)
            } catch (ex: CancellationException) {
                throw ex
            } catch (_: Exception) {
                error = "语音保存失败，请重试"
                return@launch
            } finally {
                busy = false
            }
            SyncWorker.enqueue(getApplication())
        }
    }

    fun acknowledge() { receipt = null }
}
