package app.shiye.mobile.sunset

import android.app.NotificationManager
import android.content.Context
import android.os.Looper
import android.util.Log
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.shiye.mobile.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** 近山上的一句回执。[act] 不为空时后面跟一个可点的词，默认「撤销」。 */
internal class Receipt(val text: String, val label: String = "撤销", val good: Boolean = true, val act: (() -> Unit)? = null)

/** 本机资料的一份快照，读取和解析在后台完成。 */
internal class Data private constructor(
    val revision: Long = -1,
    val records: List<JSONObject> = emptyList(),
    val queue: List<Pending> = emptyList(),
    val conflicts: Set<String> = emptySet(),
    val paired: Boolean = false,
    val everPaired: Boolean = false,
    val canTranscribe: Boolean = false,
    val syncFailed: Boolean = false
) {
    val ready get() = revision >= 0
    val alive = records.filter { it.str("deleted_at").isBlank() }
    private val byId = records.associateBy { it.str("id") }
    private val pendingById = queue.groupBy { it.target }
    fun record(id: String): JSONObject? = byId[id]
    fun pendingOf(id: String): List<Pending> = pendingById[id].orEmpty()

    companion object {
        val Empty = Data()

        fun read(store: Store, network: Network): Data = store.atomicRead {
            check(Looper.myLooper() != Looper.getMainLooper()) { "请在后台读取全量快照。" }
            val revision = store.changes.value
            val paired = network.paired
            val snapshot = Data(revision, store.records(), store.pending(), store.conflictIds(), paired,
                network.everPaired, voiceTranscriptionAvailable(store, paired), store.get("sync_error").isNotBlank())
            Log.d("SunsetSnapshot", "revision=$revision records=${snapshot.records.size} thread=${Thread.currentThread().name}")
            snapshot
        }
    }
}

private val recordingScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

/** 各页共用的状态和动作。页面只管排版，写数据都走这里或已有的 [Store]、[Network]、[Reminders]。 */
@Stable
internal class AppState(val context: Context, val store: Store, val network: Network, val voice: Voice,
                        val quick: QuickCapture, val scope: CoroutineScope) {
    init { quick.enableSunset() }

    private val recordings = SunsetRecordings(context.applicationContext, store)
    val recorder = VoiceCaptureController(context.applicationContext, Voice(context.applicationContext), store, recordingScope,
        show = ::warn, destination = { route }, keepFinalized = { id, duration, target ->
            recordings.remember(id, duration, target)
        })
    var data by mutableStateOf(Data.Empty)
        private set

    fun publishData(next: Data) {
        if (next.revision > data.revision && next.revision == store.changes.value) data = next
    }
    var online by mutableStateOf(true)
    /** 回到前台的次数。桌面上可能刚记过东西，页面据此重新看一眼。 */
    var returned by mutableStateOf(0)
    var route by mutableStateOf(Home)
        private set
    var stack by mutableStateOf<List<String>>(emptyList())
        private set
    var returning by mutableStateOf(false)
        private set
    /** 返回手势的起始边缘（[androidx.activity.BackEventCompat.EDGE_LEFT] / `EDGE_RIGHT`），非边缘返回为空。 */
    var backEdge by mutableStateOf<Int?>(null)
        private set
    var receipt by mutableStateOf<Receipt?>(null)
    /** 旧页面仍在读这个字段。完成状态现在一律来自提交后的记录。 */
    val completing: String get() = ""
    /** 定好时间但手机还不会弹通知时，要解释一次的那个时间。 */
    var primer by mutableStateOf("")
    /** 选时页眼下是不是夜空。系统栏统一由 Bars 按当前页设置，这里只报事实。 */
    var timeSky by mutableStateOf<Boolean?>(null)
    /** 列表每个标签各自的滚动位置和当前选中标签，打开详情回来或切换标签时各自保持。 */
    val libraryLists: Map<LibraryTab, LazyListState> = LibraryTab.entries.associateWith { LazyListState() }
    var libraryTab by mutableStateOf("all")
    /** 每条记录一份内存共用草稿，供详情页与聊一聊共同读写。 */
    val talkDrafts = TalkDraftHub(
        load = { id -> TalkDraft.read(store, id) },
        persist = { id, encoded -> persistTalkDraft(store, talkDraftKey(id), encoded) },
        scope = scope,
    )

    fun restore(route: String, stack: List<String>) { this.route = route; this.stack = stack; backEdge = null }

    fun go(next: String) {
        if (next == route) return
        returning = false
        backEdge = null
        if (next == Home) stack = emptyList() else stack = stack + route
        route = next
    }

    /** 换掉当前页，不留在返回路径上。 */
    fun swap(next: String) {
        returning = false
        backEdge = null
        route = next
    }

    /** 预测返回手势开始时先记下方向，保证转场规格与跟手方向一致。 */
    fun prepareBack(edge: Int?) {
        returning = true
        backEdge = edge
    }

    fun back(edge: Int? = null) {
        returning = true
        backEdge = edge
        route = stack.lastOrNull() ?: Home
        stack = stack.dropLast(1)
    }

    fun home() {
        if (route == Home) return
        returning = true
        backEdge = null
        stack = emptyList()
        route = Home
    }

    fun say(text: String, label: String = "撤销", act: (() -> Unit)? = null) { receipt = Receipt(text, label, true, act) }
    fun warn(text: String) { receipt = Receipt(text, good = false) }
    fun sync() = SyncWorker.enqueue(context)
    fun record(id: String): JSONObject? = data.record(id)

    private fun afterCommit(reminders: Boolean = false, cancelId: String = "") {
        if (cancelId.isNotBlank()) runCatching {
            context.getSystemService(NotificationManager::class.java).cancel(cancelId, 10)
        }
        if (reminders) runCatching { Reminders.refresh(context) }
        runCatching { sync() }
    }

    /** 写入块可调用本地 Store 方法。只有提交完成后才刷新提醒或排同步。 */
    suspend fun <T> write(reminders: Boolean = false, block: Store.() -> T): Result<T> =
        commit(reminders, "", block)

    private suspend fun <T> commit(reminders: Boolean, cancelId: String, block: Store.() -> T): Result<T> =
        withContext(Dispatchers.IO) {
            sunsetStorageResult { store.sunsetTransaction({ coroutineContext.ensureActive() }) { store.block() } }
                .onSuccess { afterCommit(reminders, cancelId) }
        }

    fun complete(id: String) {
        scope.launch {
            changeTask(id, TaskChange.Complete)
                .onSuccess { token -> say("做完了") { scope.launch { undoOrWarn(id, token) } } }
                .onFailure { warn(it.message ?: "没能划掉，请再试一次。") }
        }
    }

    suspend fun changeTask(id: String, change: TaskChange, time: String = "", zone: String = ""): Result<TaskUndo> =
        commit(reminders = true, cancelId = id) { persistTask(id, change, time, zone) }

    suspend fun undoTask(id: String, expected: TaskUndo? = null): Result<Unit> =
        commit(reminders = true, cancelId = id) { restoreTask(id, expected) }

    private suspend fun undoOrWarn(id: String, expected: TaskUndo) {
        undoTask(id, expected).onSuccess { say("已撤销") }.onFailure { warn(it.message ?: "没能撤销。") }
    }

    /** 旧页面按布尔值离页，仍在返回前完成本机写入。 */
    fun schedule(id: String, time: String, action: String = "confirmed"): Boolean {
        val result = taskNow(id) {
            persistTask(id, if (action == "rescheduled") TaskChange.Reschedule else TaskChange.Confirm, time)
        }
        if (result) offerPrimer(time)
        return result
    }

    fun updateTask(id: String, action: String): Boolean = taskNow(id) {
        val change = when (action) {
            "completed" -> TaskChange.Complete
            "cancelled" -> TaskChange.Drop
            "unscheduled" -> if (record(id)?.openTask() == true) TaskChange.NoReminder else TaskChange.Reopen
            else -> error("不认识这个操作。")
        }
        persistTask(id, change)
    }

    private fun taskNow(id: String, block: Store.() -> Unit): Boolean =
        sunsetStorageResult { store.sunsetTransaction { store.block() } }
            .onSuccess { scope.launch(Dispatchers.IO) { afterCommit(reminders = true, cancelId = id) } }
            .onFailure { warn(it.message ?: "没能保存。") }.isSuccess

    fun offerPrimer(time: String) { if (time.isNotBlank() && needsNotifyPrimer(context, store)) primer = time }

    fun setArchived(id: String, value: Boolean): Boolean = sunsetStorageResult {
        store.sunsetTransaction {
            val current = store.record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@sunsetTransaction false
            if (current.optBoolean("archived") == value) return@sunsetTransaction false
            store.save(current.copy().put("archived", value))
            true
        }
    }.onFailure { warn("没能归档，请再试一次。") }.getOrDefault(false).also { if (it) sync() }

    fun archive(id: String) {
        if (setArchived(id, true)) say("归档了，搜索里还能找到") { setArchived(id, false) }
    }

    fun bookmark(id: String, value: Boolean): Boolean = sunsetStorageResult {
        store.sunsetTransaction { store.setItemFlag(id, ItemFlag.Bookmark, value) }
    }.onFailure { warn("没能保存书签。") }.getOrDefault(false).also { if (it) sync() }

    fun delete(id: String): Boolean = sunsetStorageResult {
        store.sunsetTransaction { store.deleteSunsetItem(id) }
    }.onFailure { warn("没能删掉，请再试一次。") }.getOrDefault(false).also { deleted ->
        if (deleted) scope.launch(Dispatchers.IO) { afterCommit(reminders = true, cancelId = id) }
    }

    suspend fun capture(input: JSONObject, keepBlankBody: Boolean = false, recovery: QuickDraft? = null): SunsetCaptureResult =
        withContext(Dispatchers.IO) {
            store.captureSunset(input, keepBlankBody, recovery, checkActive = { coroutineContext.ensureActive() })
                .also { if (it !is SunsetCaptureResult.Failed) afterCommit() }
        }

    suspend fun captureTextResult(generation: Long = quick.draft.generation): SunsetCaptureResult =
        quick.submitSunset(generation, persist = ::persistQuick)

    suspend fun captureText(): Boolean = captureTextResult() !is SunsetCaptureResult.Failed

    suspend fun captureVoice(audioId: String, duration: Long): Boolean = keepVoice(audioId, duration)

    suspend fun keepVoice(audioId: String, duration: Long): Boolean {
        val target = route
        val remembered = withContext(Dispatchers.IO) { sunsetStorageResult { recordings.remember(audioId, duration, target) } }
        if (remembered.isFailure) {
            warn("录音暂未保存，请重试。")
            return false
        }
        val saved = quick.submitSunset(audioId = audioId, duration = duration, persist = ::persistQuick)
        if (saved is SunsetCaptureResult.Failed) warn(saved.reason)
        // 「主动思考」只对这一条关掉，下一条照旧打开；还有没写完的字时不动它。
        else quick.draft.let { if (!it.canSubmit && it.thinkOff) quick.editDraft(it.generation, it.copy(thinkOff = false)) }
        return saved is SunsetCaptureResult.Created
    }

    private fun persistQuick(input: JSONObject, draft: QuickDraft, remindAt: String, clear: Boolean,
                             checkActive: () -> Unit): SunsetCaptureResult {
        val result = store.captureSunset(input, draft = draft, clearDraft = clear, checkActive = checkActive) { id ->
            if (input.str("type") != Kind.task.name) return@captureSunset ""
            if (remindAt.isNotBlank()) {
                store.persistTask(id, TaskChange.Confirm, remindAt, allowUndo = false)
                remindAt
            } else {
                if (draft.remindOff && input.str("reminder_state") == "proposed") {
                    store.persistTask(id, TaskChange.NoReminder, allowUndo = false)
                }
                ""
            }
        }
        if (result is SunsetCaptureResult.Created) afterCommit(reminders = result.remindAt.isNotBlank())
        if (result is SunsetCaptureResult.Merged) afterCommit()
        return result
    }

    suspend fun undoCapture(token: CaptureUndo): Result<CaptureRestored> =
        quick.restoreSunset { live, checkActive ->
            store.undoSunsetCapture(token, live, checkActive).also { afterCommit(reminders = true, cancelId = token.id) }
        }

    suspend fun recoverCaptureDraft(id: String): Result<CaptureRestored> =
        quick.restoreSunset { live, checkActive -> store.restoreSunsetRecovery(id, live, checkActive) }

    suspend fun recoveredDrafts(): Map<String, QuickDraft> = withContext(Dispatchers.IO) { store.sunsetRecoveredDrafts() }

    suspend fun pendingRecordings(): List<KeptRecording> = withContext(Dispatchers.IO) { recordings.pending() }

    suspend fun forgetRecording(id: String) = withContext(Dispatchers.IO) { recordings.forget(id) }

    /** 旧首页只展示最早的一条，后续页面可逐条处理。 */
    private var shownRecording: String? = null
    var lostVoice: JSONObject?
        get() {
            val kept = recordings.pending().firstOrNull()
            shownRecording = kept?.id
            return kept?.encode()
        }
        set(value) {
            if (value == null) {
                val id = shownRecording ?: return
                shownRecording = null
                scope.launch { forgetRecording(id) }
            } else scope.launch(Dispatchers.IO) { recordings.remember(value.str("audio"), value.optLong("duration"), "home") }
        }

    /** 在一条记录里说一句或写一句，拾页会回话。没连上服务器时先存在本机，连上后自动发送。 */
    suspend fun send(recordId: String, text: String = "", audioId: String = "", durationMs: Long = 0,
                     files: List<DraftAttachment> = emptyList(), draftText: String? = null,
                     messageId: String = audioId.ifBlank(::uuid), replyId: String = uuid()): Boolean = sunsetStorageResult {
        withContext(Dispatchers.IO) {
            val attachments = if (audioId.isBlank()) files else {
                val file = store.audio(audioId)
                require(file.isFile && file.length() > 0L) { "录音文件读不出来。" }
                listOf(DraftAttachment(id = audioId, kind = "audio", filename = "$audioId.m4a", mimeType = "audio/mp4",
                    byteSize = file.length(), sha256 = MediaImport.sha256(file), durationMs = durationMs))
            }
            require(text.isNotBlank() || attachments.isNotEmpty()) { "先写一句或加个附件。" }
            require(!containsNullCharacter(text)) { "这句话含有空字符，请改一下再发。" }
            val input = message("user", text.trim()).put("id", messageId).apply {
                if (attachments.isNotEmpty()) put("attachments", JSONArray().apply { attachments.forEach { put(it.encode()) } })
            }
            val reply = replyId
            store.sunsetTransaction({ coroutineContext.ensureActive() }) {
                if (store.get("local_message:$recordId:$messageId").isNotBlank() ||
                    store.get("message:$recordId:$messageId").isNotBlank()) return@sunsetTransaction
                val current = checkNotNull(store.record(recordId)?.takeIf { it.str("deleted_at").isBlank() }) {
                    "这条记录已经不在了。"
                }
                check(!talkBusy(store.conversationMessages(recordId), store.pending().filter { it.target == recordId })) {
                    "拾页还在回上一句。"
                }
                val selection = current.str("read_paragraph_id")
                val snapshot = current.str("snapshot_id")
                network.queue("POST", "/items/$recordId/messages", json(
                    "id" to input.str("id"), "text" to input.str("text"), "reply_id" to reply,
                    "skill_id" to current.str("skill").ifBlank { null },
                    "selection" to selection.takeIf { it.isNotBlank() && snapshot.isNotBlank() }?.let {
                        json("snapshot_id" to snapshot, "paragraph_ids" to JSONArray().put(it))
                    },
                    "attachments" to JSONArray().apply { attachments.forEach { put(it.toWireJson()) } }
                ), recordId, "message")
                store.setAll(mapOf(
                    "local_message:$recordId:${input.str("id")}" to input.toString(),
                    "local_message:$recordId:$reply" to message("assistant", "").put("id", reply).put("status", "queued").toString()
                ))
                val draftKey = "reply_draft:$recordId"
                if (draftText != null && store.get(draftKey) == draftText) store.set(draftKey, "")
                if (audioId.isNotBlank()) store.set("sunset_recorded:$audioId", recordId)
            }
            afterCommit()
        }
    }.onFailure { warn(it.message ?: "没发出去，请再试一次。") }.isSuccess

    companion object {
        const val Home = "home"
        const val Library = "library"
    }
}
