package app.fubiao.mobile

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.CompletableDeferred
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
    /** 新界面的「主动思考」默认打开，只记这一条关掉了；早先存下的草稿没有这一项，也算开着。旧界面仍用 [think]。 */
    val thinkOff: Boolean = false,
    val attachments: List<DraftAttachment> = emptyList(),
    /** 手动选的提醒时间（UTC 时间串），空表示按文字识别。 */
    val remindAt: String = "",
    /** 用户选了「不提醒」。 */
    val remindOff: Boolean = false,
    val generation: Long = 0
) {
    val canSubmit get() = text.isNotBlank() || attachments.isNotEmpty()
    /** 语音存下后，类型、提醒和「主动思考」不带到下一条；还有没写完的内容时原样保留。 */
    fun afterVoice() = if (canSubmit) this else copy(chosen = null, remindAt = "", remindOff = false, thinkOff = false)
    /** 现在发送会存成的类型。 */
    val kind: Kind get() = chosen ?: Capture.defaultKind(text)

    fun record(canThink: Boolean = true): JSONObject {
        require(canSubmit)
        // 首页对阅读不提供思考开关，看不到的选项不提交。
        return Capture.record(text, "", "", think && canThink && kind != Kind.article, kind, attachments)
    }

    /** 新界面收下的记录。四种类型都能主动思考，没连过服务器时不提交。纯语音未手选类型且未定时时保留 auto，交给服务端识别。 */
    fun sunsetRecord(canThink: Boolean, audioId: String = "", duration: Long = 0, contextItemId: String = "",
                     voiceThink: Boolean = true): JSONObject {
        // 录音在结束那一下选，不看草稿里写字用的开关。
        val think = canThink && if (audioId.isBlank()) !thinkOff else voiceThink
        return if (audioId.isBlank()) Capture.record(text, "", "", think, kind, attachments)
        else {
            val explicitKind = chosen ?: if (remindAt.isNotEmpty() && !remindOff) Kind.task else null
            Capture.record("", "", audioId, think, explicitKind)
                .put("id", audioId)
                .put("voice_duration", duration)
                .apply { if (contextItemId.isNotBlank()) put("capture_context_item_id", contextItemId) }
        }
    }

    fun encode() = json(
        "text" to text,
        "kind" to (chosen ?: Kind.idea).name,
        "chosen" to (chosen != null),
        "think" to think,
        "remind_at" to remindAt,
        "remind_off" to remindOff,
        "attachments" to JSONArray().apply { attachments.forEach { put(it.encode()) } }
    ).apply {
        if (thinkOff) put("think_off", true)
        if (generation != 0L) put("generation", generation)
    }.toString()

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
                data.optBoolean("think_off"),
                DraftAttachment.decodeList(data.optJSONArray("attachments")),
                data.str("remind_at"),
                data.optBoolean("remind_off"),
                data.optLong("generation")
            )
        }
    }
}

internal data class QuickReceipt(val id: String, val duplicate: Boolean, val needsRepair: Boolean, val remindAt: String = "",
                                val sunset: SunsetCaptureResult? = null)

/** 现在发送会定下的提醒时间：手动选的优先，其次是文字里写的。 */
internal fun QuickDraft.reminder(now: ZonedDateTime): Instant? = when {
    kind != Kind.task || remindOff -> null
    remindAt.isNotEmpty() -> instantOf(remindAt)
    else -> Capture.suggested(text, now)?.toInstant()?.truncatedTo(ChronoUnit.SECONDS)
}

// Scoped to the activity, so changing sections or rotating cannot cancel an in-flight creation.
internal class QuickCapture(application: Application) : AndroidViewModel(application) {
    private var sessionGeneration = 0L
    private var store = Store.of(application)
    private var network = Network(application)
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private val writes = Dispatchers.IO.limitedParallelism(1)
    private var pendingEdit: Job? = null
    private var sunset = false
    private var draftEdit = 0L

    internal fun enableSunset() { sunset = true }

    /** 切换账号空间时重新绑定草稿、存储与网络，不让旧空间的内存草稿与回执残留到新空间。 */
    internal fun rebind(session: SpaceSession) {
        if (sessionGeneration == session.generation && store === session.store) return
        pendingEdit?.cancel()
        pendingEdit = null
        sessionGeneration = session.generation
        store = session.store
        network = session.network
        busy = false
        error = ""
        receipt = null
        focusRequested = false
        draftEdit++
        val capturedGeneration = sessionGeneration
        val targetStore = store
        draft = targetStore.quickDraft()
        viewModelScope.launch {
            val saved = withContext(writes) { targetStore.quickDraft() }
            if (sessionGeneration == capturedGeneration && !busy) draft = saved
        }
    }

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
        val edit = draftEdit
        val capturedGeneration = sessionGeneration
        val targetStore = store
        viewModelScope.launch {
            val saved = withContext(writes) { targetStore.quickDraft() }
            if (sessionGeneration == capturedGeneration && !busy && (!sunset || edit == draftEdit)) draft = saved
        }
    }

    /** 选好类型并打开输入。已有草稿时只换类型，不改内容。 */
    fun begin(kind: Kind, link: String = "") {
        val empty = !draft.canSubmit
        edit(draft.copy(chosen = kind, text = if (empty && link.isNotEmpty()) link else draft.text))
        focusRequested = true
    }

    fun edit(next: QuickDraft) {
        if (sunset) {
            editDraft(next.generation, next)
            return
        }
        if (busy || next == draft) return
        draft = next
        error = ""
        val capturedGeneration = sessionGeneration
        val targetStore = store
        pendingEdit?.cancel()
        pendingEdit = viewModelScope.launch {
            try {
                withContext(writes) { targetStore.saveQuickDraft(next) }
            } catch (ex: CancellationException) {
                throw ex
            } catch (_: Exception) {
                if (sessionGeneration == capturedGeneration && draft == next && !busy) error = "草稿暂未保存"
            }
        }
    }

    /** 回调传入创建编辑器时看到的代次。旧编辑器迟到的回写直接丢弃。 */
    internal fun editDraft(generation: Long, next: QuickDraft): Boolean {
        if (busy || generation != draft.generation) return false
        val edit = next.copy(generation = generation)
        if (draft == edit) return true
        draft = edit
        draftEdit++
        error = ""
        val capturedGeneration = sessionGeneration
        val targetStore = store
        pendingEdit?.cancel()
        pendingEdit = viewModelScope.launch {
            val result = withContext(writes) { sunsetStorageResult { targetStore.saveSunsetDraft(edit, generation) } }
            if (sessionGeneration == capturedGeneration && result.getOrNull() == false && draft == edit) reload()
            if (sessionGeneration == capturedGeneration && result.isFailure && draft == edit && !busy) error = "草稿暂未保存"
        }
        return true
    }

    /** 使用 Activity 的生命周期完成写入，等待动画或页面的协程取消不会打断收录。 */
    internal suspend fun submitSunset(generation: Long = draft.generation, audioId: String = "", duration: Long = 0,
                                      voiceThink: Boolean = true,
                                      persist: (JSONObject, QuickDraft, String, Boolean, () -> Unit) -> SunsetCaptureResult): SunsetCaptureResult {
        if (busy || generation != draft.generation) return SunsetCaptureResult.Failed("草稿已经换过了，或正在保存。")
        val original = draft
        if (audioId.isBlank() && !original.canSubmit) return SunsetCaptureResult.Failed("先写一句或加个附件。")
        val now = ZonedDateTime.now()
        val at = original.reminder(now)
        if (at != null && !at.isAfter(now.toInstant())) {
            editDraft(generation, original.copy(remindAt = TimePick.bump(at.atZone(now.zone), now).toInstant().toString()))
            error = "提醒时间已过，已挪到之后，请确认"
            return SunsetCaptureResult.Failed(error)
        }
        val remindAt = at?.toString().orEmpty()
        val capturedGeneration = sessionGeneration
        val targetNetwork = network
        val result = CompletableDeferred<SunsetCaptureResult>()
        busy = true
        error = ""
        val job = viewModelScope.launch {
            try {
                val saved = withContext(writes) {
                    sunsetStorageResult {
                        val record = original.sunsetRecord(targetNetwork.everPaired, audioId, duration, voiceThink = voiceThink)
                        persist(record, original, remindAt, audioId.isBlank()) { coroutineContext.ensureActive() }
                    }.getOrElse { SunsetCaptureResult.Failed("保存失败，内容已保留") }
                }
                if (sessionGeneration == capturedGeneration) {
                    when (saved) {
                        is SunsetCaptureResult.Failed -> error = saved.reason
                        is SunsetCaptureResult.Created -> {
                            if (audioId.isBlank()) {
                                draft = QuickDraft(generation = generation + 1)
                                draftEdit++
                            }
                            receipt = QuickReceipt(saved.id, false, saved.needsRepair, saved.remindAt, saved)
                        }
                        is SunsetCaptureResult.Merged -> {
                            draft = QuickDraft(generation = generation + 1)
                            draftEdit++
                            receipt = QuickReceipt(saved.id, true, saved.needsRepair, sunset = saved)
                        }
                    }
                    // 等待方可能就地续跑并接着改草稿，先放开。
                    busy = false
                }
                result.complete(saved)
            } finally {
                if (sessionGeneration == capturedGeneration) busy = false
            }
        }
        job.invokeOnCompletion { cause -> if (cause != null) result.completeExceptionally(cause) }
        return result.await()
    }

    internal suspend fun restoreSunset(work: (QuickDraft, () -> Unit) -> CaptureRestored): Result<CaptureRestored> {
        if (busy) return Result.failure(IllegalStateException("正在保存，请稍后再试。"))
        val before = draft
        val capturedGeneration = sessionGeneration
        val targetStore = store
        busy = true
        return try {
            val (result, restored) = withContext(writes) {
                val result = sunsetStorageResult { work(before) { coroutineContext.ensureActive() } }
                result to (if (result.getOrNull() == CaptureRestored.Draft) targetStore.quickDraft() else null)
            }
            if (sessionGeneration == capturedGeneration && restored != null) {
                draft = restored
                draftEdit++
            }
            result
        } finally {
            if (sessionGeneration == capturedGeneration) busy = false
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
        val capturedGeneration = sessionGeneration
        val targetStore = store
        val targetNetwork = network
        busy = true
        error = ""
        viewModelScope.launch {
            try {
                var remindAt = ""
                val (id, duplicate) = withContext(writes) {
                    targetStore.submitQuickDraft(input, targetNetwork.everPaired).also { (id, duplicate) ->
                        if (!duplicate && SpaceManager.activeSpace(getApplication()) == targetStore.space) {
                            remindAt = Reminders.applyDraft(getApplication(), id, input)
                        }
                    }
                }
                if (sessionGeneration == capturedGeneration) {
                    draft = QuickDraft()
                    receipt = QuickReceipt(id, duplicate, containsNullCharacter(input.text), remindAt)
                }
            } catch (ex: CancellationException) {
                throw ex
            } catch (_: Exception) {
                if (sessionGeneration == capturedGeneration) error = "保存失败，内容已保留"
                return@launch
            } finally {
                if (sessionGeneration == capturedGeneration) busy = false
            }
            SyncWorker.enqueue(getApplication(), targetStore.space)
        }
    }

    fun submitVoice(audioId: String, duration: Long) {
        if (busy || audioId.isBlank()) return
        val input = draft
        val capturedGeneration = sessionGeneration
        val targetStore = store
        val targetNetwork = network
        busy = true
        error = ""
        viewModelScope.launch {
            try {
                var remindAt = ""
                val explicitKind = input.chosen ?: if (input.remindAt.isNotEmpty() && !input.remindOff) Kind.task else null
                val (id, duplicate) = withContext(writes) {
                    targetStore.captureVoice(audioId, duration, explicitKind, input.think && targetNetwork.everPaired)
                        .also { (id, duplicate) ->
                            if (!duplicate && explicitKind == Kind.task &&
                                SpaceManager.activeSpace(getApplication()) == targetStore.space) {
                                remindAt = Reminders.applyDraft(getApplication(), id, input)
                            }
                        }
                }
                val nextDraft = input.copy(chosen = null, think = false, remindAt = "", remindOff = false)
                withContext(writes) { targetStore.saveQuickDraft(nextDraft) }
                if (sessionGeneration == capturedGeneration) {
                    draft = nextDraft
                    receipt = QuickReceipt(id, duplicate, false, remindAt)
                }
            } catch (ex: CancellationException) {
                throw ex
            } catch (_: Exception) {
                if (sessionGeneration == capturedGeneration) error = "语音保存失败，请重试"
                return@launch
            } finally {
                if (sessionGeneration == capturedGeneration) busy = false
            }
            SyncWorker.enqueue(getApplication(), targetStore.space)
        }
    }

    fun acknowledge() { receipt = null }
}

internal fun sunsetMayMerge(input: JSONObject): Boolean =
    (input.str("type") in listOf("", Kind.article.name) || input.str("type_source") == "auto") &&
        input.str("source_url").isNotBlank() && input.str("audio_id").isBlank() &&
        input.objects("attachments").isEmpty()

internal fun sunsetCaptureNote(input: JSONObject): String = listOf(
    input.str("original_text").replace(input.str("source_url"), "").trim(), input.str("note").trim()
).filter(String::isNotEmpty).joinToString("\n")

internal sealed interface SunsetCaptureResult {
    /** [held]：这条暂缓上传，收下后的提示还能改要不要思考。 */
    data class Created(val id: String, val undo: CaptureUndo?, val remindAt: String, val needsRepair: Boolean,
                       val held: Boolean = false) : SunsetCaptureResult
    data class Merged(val id: String, val addedNote: Boolean, val needsRepair: Boolean) : SunsetCaptureResult
    data class Failed(val reason: String) : SunsetCaptureResult
}

internal class CaptureUndo internal constructor(val id: String, internal val operation: String)
internal enum class CaptureRestored { Deleted, Draft, SavedForLater }

internal inline fun <T> sunsetStorageResult(block: () -> T): Result<T> = try {
    Result.success(block())
} catch (cancelled: CancellationException) {
    throw cancelled
} catch (failure: Exception) {
    Result.failure(failure)
}

/** 收录、提醒和草稿清空在调用方的同一个事务中。 */
internal fun Store.captureSunset(
    input: JSONObject, keepBlankBody: Boolean = false,
    draft: QuickDraft? = null, clearDraft: Boolean = false, checkActive: () -> Unit = {},
    holdMillis: Long = 0,
    afterCreate: (String) -> String = { "" }
): SunsetCaptureResult = sunsetStorageResult {
    sunsetTransaction(checkActive) {
        val id = input.str("id")
        require(id.isNotBlank()) { "缺少收录编号。" }
        val key = "sunset_capture:$id"
        val earlier = get(key)
        if (earlier.isNotBlank()) {
            val saved = JSONObject(earlier)
            val target = saved.str("target")
            if (saved.optBoolean("merged")) return@sunsetTransaction SunsetCaptureResult.Merged(
                target, saved.optBoolean("added_note"), saved.optBoolean("repair"))
            val existing = checkNotNull(record(id)?.takeIf { it.str("deleted_at").isBlank() }) {
                "这次收录已经处理过了。"
            }
            return@sunsetTransaction SunsetCaptureResult.Created(
                id, null, existing.str("remind_at"), saved.optBoolean("repair"))
        }
        check(record(id) == null && get("redirect:$id").isBlank()) { "这次收录已经处理过了。" }
        if (clearDraft) check(draft != null && quickDraft().generation == draft.generation) { "草稿已经换过了。" }

        val repair = containsNullCharacter(input)
        val (target, merged) = sunsetCaptureRecord(input, keepBlankBody)
        val addedNote = merged && sunsetCaptureNote(input).isNotBlank()
        val time = if (merged) "" else afterCreate(target)
        // 和记录、待传操作同一个事务，同步插不进来。
        val held = holdMillis > 0 && !merged && !repair
        if (held) holdUpload(target, holdMillis)
        val next = if (clearDraft) QuickDraft(generation = checkNotNull(draft).generation + 1) else null
        if (next != null) check(saveSunsetDraft(next, next.generation - 1))
        val undo = if (merged) null else CaptureUndo(id, uuid())
        set(key, json("target" to target, "merged" to merged, "added_note" to addedNote, "repair" to repair,
            "undo" to undo?.operation, "draft" to draft?.encode(), "next_generation" to next?.generation,
            "audio" to input.str("audio_id"), "duration" to input.optLong("voice_duration"),
            // 只有录音且连过服务器时要暂缓，这时的要不要思考才是用户选的。
            "choice" to (holdMillis > 0)).toString())
        if (merged) SunsetCaptureResult.Merged(target, addedNote, repair)
        else SunsetCaptureResult.Created(target, undo, time, repair, held)
    }
}.getOrElse { failure ->
    SunsetCaptureResult.Failed(if (failure is IllegalStateException || failure is IllegalArgumentException)
        failure.message ?: "保存失败，内容已保留" else "保存失败，内容已保留")
}

/** 删除先在本机扣住 [holdMillis]，期间可用返回的操作编号撤回。 */
internal fun Store.deleteSunsetItemHeld(id: String, holdMillis: Long): String? {
    val current = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return null
    holdUpload(id, holdMillis)
    return action("delete", id, json("method" to "DELETE", "path" to "/items/$id?remove_external_copies=false"),
        current.copy().put("deleted_at", now()))
}

internal fun Store.deleteSunsetItem(id: String): Boolean {
    val current = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return false
    releaseUpload(id)
    action("delete", id, json("method" to "DELETE", "path" to "/items/$id?remove_external_copies=false"),
        current.copy().put("deleted_at", now()))
    return true
}
