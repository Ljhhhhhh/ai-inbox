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
import java.time.Instant
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit

internal data class QuickDraft(
    val text: String = "",
    /** 用户亲自选的类型；没选过是 null，由内容决定。 */
    val chosen: Kind? = null,
    val think: Boolean = false,
    val attachments: List<DraftAttachment> = emptyList(),
    /** 手动选的提醒时间（UTC 时间串），空表示按文字识别。 */
    val remindAt: String = "",
    /** 用户选了「不提醒」。 */
    val remindOff: Boolean = false
) {
    val canSubmit get() = text.isNotBlank() || attachments.isNotEmpty()
    /** 现在发送会存成的类型。 */
    val kind: Kind get() = chosen ?: Capture.defaultKind(text)

    fun record(canThink: Boolean = true): JSONObject {
        require(canSubmit)
        // 首页对阅读不提供思考开关，看不到的选项不提交。
        return Capture.record(text, "", "", think && canThink && kind != Kind.article, kind, attachments)
    }

    fun encode() = json(
        "text" to text,
        "kind" to (chosen ?: Kind.idea).name,
        "chosen" to (chosen != null),
        "think" to think,
        "remind_at" to remindAt,
        "remind_off" to remindOff,
        "attachments" to JSONArray().apply { attachments.forEach { put(it.encode()) } }
    ).toString()

    companion object {
        fun decode(saved: String): QuickDraft {
            if (saved.isBlank()) return QuickDraft()
            val data = JSONObject(saved)
            val kind = Kind.entries.find { it.name == data.str("kind") }
            // 旧草稿没有 chosen：默认值就是「想法」，其余只可能是用户选的。
            val chosen = if (data.has("chosen")) data.optBoolean("chosen") else kind != Kind.idea
            return QuickDraft(
                data.str("text"),
                kind.takeIf { chosen },
                data.optBoolean("think"),
                DraftAttachment.decodeList(data.optJSONArray("attachments")),
                data.str("remind_at"),
                data.optBoolean("remind_off")
            )
        }
    }
}

internal data class QuickReceipt(val id: String, val duplicate: Boolean, val needsRepair: Boolean, val remindAt: String = "")

/** 现在发送会定下的提醒时间：手动选的优先，其次是文字里写的。 */
internal fun QuickDraft.reminder(now: ZonedDateTime): Instant? = when {
    kind != Kind.task || remindOff -> null
    remindAt.isNotEmpty() -> instantOf(remindAt)
    else -> Capture.suggested(text, now)?.toInstant()?.truncatedTo(ChronoUnit.SECONDS)
}

// Scoped to the activity, so changing sections or rotating cannot cancel an in-flight creation.
internal class QuickCapture(application: Application) : AndroidViewModel(application) {
    private val store = Store.of(application)
    private val network = Network(application)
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

    /** 页面上的入口请求打开输入框，输入框拿到焦点后清掉。 */
    var focusRequested by mutableStateOf(false)
        private set

    fun focusHandled() { focusRequested = false }

    /** 回到应用时重读草稿：桌面小组件可能改过或发出去了。 */
    fun reload() {
        if (busy) return
        viewModelScope.launch {
            val saved = withContext(writes) { store.quickDraft() }
            if (!busy) draft = saved
        }
    }

    /** 选好类型并打开输入。已有草稿时只换类型，不改内容。 */
    fun begin(kind: Kind, link: String = "") {
        val empty = !draft.canSubmit
        edit(draft.copy(chosen = kind, text = if (empty && link.isNotEmpty()) link else draft.text))
        focusRequested = true
    }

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
        var input = draft
        if (busy || !input.canSubmit) return
        if (input.kind == Kind.task) {
            val now = ZonedDateTime.now()
            val at = input.reminder(now)
            // 手动选的时间在停留期间过去了：挪到之后让用户看一眼，这次先不记。
            if (at != null && !at.isAfter(now.toInstant())) {
                edit(input.copy(remindAt = TimePick.bump(at.atZone(now.zone), now).toInstant().toString()))
                error = "提醒时间已过，已挪到之后，请确认"
                return
            }
            // 首页看得见时间，记下即按它提醒。
            input = input.copy(remindAt = at?.toString().orEmpty())
        }
        busy = true
        error = ""
        viewModelScope.launch {
            try {
                var remindAt = ""
                val (id, duplicate) = withContext(writes) {
                    store.submitQuickDraft(input, network.everPaired).also { (id, duplicate) ->
                        if (!duplicate) remindAt = Reminders.applyDraft(getApplication(), id, input)
                    }
                }
                draft = QuickDraft()
                receipt = QuickReceipt(id, duplicate, containsNullCharacter(input.text), remindAt)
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
                var remindAt = ""
                val (id, duplicate) = withContext(writes) {
                    store.captureVoice(audioId, duration, input.chosen ?: Kind.idea, input.think && network.everPaired)
                        .also { (id, duplicate) ->
                            if (!duplicate && input.chosen == Kind.task) remindAt = Reminders.applyDraft(getApplication(), id, input)
                        }
                }
                val nextDraft = input.copy(chosen = null, think = false, remindAt = "", remindOff = false)
                draft = nextDraft
                withContext(writes) { store.saveQuickDraft(nextDraft) }
                receipt = QuickReceipt(id, duplicate, false, remindAt)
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
