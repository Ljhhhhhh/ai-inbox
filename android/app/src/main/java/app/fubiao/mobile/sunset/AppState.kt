package app.fubiao.mobile.sunset

import android.view.accessibility.AccessibilityManager
import android.os.Build
import android.app.NotificationManager
import android.content.Context
import android.os.Looper
import android.util.Log
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import app.fubiao.mobile.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** 近山上的一句回执。[act] 不为空时后面跟一个可点的词，默认「撤销」。 */
internal class Receipt(val text: String, val label: String = "撤销", val good: Boolean = true, val act: (() -> Unit)? = null) {
    /** 有值时画成录音提示。 */
    var voice: VoiceSaved? = null
        private set

    constructor(voice: VoiceSaved, act: (() -> Unit)?) : this("", act = act) { this.voice = voice }
}

/** 录音收下后的提示：还停着的时候这条暂缓上传，可以改要不要思考。 */
@Stable
internal class VoiceSaved(val id: String, think: Boolean, val timeLine: String, val stayMillis: Long, val route: String) {
    var think by mutableStateOf(think)
    /** 改过几次，改一次重新计时。 */
    var changes by mutableIntStateOf(0)
    var changing = false
    /** 撤销自己会放行，不能在删掉之前先传上去。 */
    var undoing = false
}

/** 提示停多久：开着辅助功能时按系统建议延长。 */
internal fun voiceToastMillis(context: Context): Long {
    val manager = context.getSystemService(AccessibilityManager::class.java)
    val wanted = when {
        Build.VERSION.SDK_INT >= 29 -> manager.getRecommendedTimeoutMillis(VoiceToastMillis.toInt(),
            AccessibilityManager.FLAG_CONTENT_ICONS or AccessibilityManager.FLAG_CONTENT_TEXT or
                AccessibilityManager.FLAG_CONTENT_CONTROLS).toLong()
        manager.isTouchExplorationEnabled -> 10_000L
        else -> VoiceToastMillis
    }
    return wanted.coerceIn(VoiceToastMillis, MaxUploadHoldMillis - HoldMarginMillis)
}

private const val VoiceToastMillis = 4000L
/** 暂缓比提示多留一点，后台补跑再晚一点。 */
private const val HoldMarginMillis = 2000L
private const val ReleaseSlackMillis = 1000L

/** 本机资料的一份快照，读取和解析在后台完成。 */
internal class Data private constructor(
    val revision: Long = -1,
    val records: List<JSONObject> = emptyList(),
    val queue: List<Pending> = emptyList(),
    val conflicts: Set<String> = emptySet(),
    /** [conflicts] 里别处删掉、等用户选的那些。 */
    val gone: Set<String> = emptySet(),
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
            val conflicts = store.conflictIds()
            val gone = conflicts.filter { store.conflict(it).heldDeletion }.toSet()
            val snapshot = Data(revision, store.records(), store.pending(), conflicts, gone, paired,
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
    /** 详情页等特殊录音入口可覆写未存成录音的归属路由（如待办补充录音 followup:<taskId>）。 */
    var recordingRouteOverride: String? = null
    val recorder = VoiceCaptureController(context.applicationContext, Voice(context.applicationContext), store, recordingScope,
        show = ::warn, destination = { recordingRouteOverride ?: route }, keepFinalized = { id, duration, target, think ->
            recordings.remember(id, duration, target, think)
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
    private var shownReceipt by mutableStateOf<Receipt?>(null)
    /** 录音提示一离开（到时、被顶掉、离开页面）就放行上传。 */
    var receipt: Receipt?
        get() = shownReceipt
        set(value) {
            val old = shownReceipt?.voice
            shownReceipt = value
            if (old != null && !old.undoing && value?.voice !== old) release(old.id)
        }
    /** 首页的圆点还在飞，录音提示等它落定再升起。 */
    var landing by mutableStateOf(false)
    /** 旧页面仍在读这个字段。完成状态现在一律来自提交后的记录。 */
    val completing: String get() = ""
    /** 定好时间但手机还不会弹通知时，要解释一次的那个时间。 */
    var primer by mutableStateOf("")
    /** 选时页眼下是不是夜空。系统栏统一由 Bars 按当前页设置，这里只报事实。 */
    var timeSky by mutableStateOf<Boolean?>(null)
    /** 列表每个标签各自的滚动位置和当前选中标签，打开详情回来或切换标签时各自保持。 */
    val libraryLists: Map<LibraryTab, LazyListState> = LibraryTab.entries.associateWith { LazyListState() }
    /** 每个列表上次排在最前的条目，用来发现海面那条插到了最前面。 */
    val libraryFirstKeys = HashMap<LibraryTab, String>()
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
    fun sync() = SyncWorker.enqueue(context, store.space)

    fun dismissVoiceReceipt() { if (receipt?.voice != null) receipt = null }

    // 这两个写入不能跟着页面取消。
    private fun release(id: String) {
        val targetStore = store
        recordingScope.launch(Dispatchers.IO) {
            runCatching {
                targetStore.releaseUpload(id)
                SyncWorker.releaseLater(context.applicationContext, id, 0, targetStore.space)
            }
        }
    }

    /** 提示真正露面时，暂缓从这一刻重新算。 */
    fun holdWhileShown(voice: VoiceSaved) {
        val targetStore = store
        recordingScope.launch(Dispatchers.IO) {
            runCatching {
                if (targetStore.extendUpload(voice.id, voice.stayMillis + HoldMarginMillis)) {
                    scheduleRelease(voice.id, voice.stayMillis)
                }
            }
        }
    }

    private fun scheduleRelease(id: String, stayMillis: Long) =
        SyncWorker.releaseLater(context.applicationContext, id, stayMillis + HoldMarginMillis + ReleaseSlackMillis, store.space)

    /** 写进本机后才换样子；没改成要说实话。 */
    fun rethink(voice: VoiceSaved) {
        if (voice.changing) return
        voice.changing = true
        val next = !voice.think
        recordingScope.launch {
            val changed = withContext(Dispatchers.IO) {
                store.changeHeldThink(voice.id, next, voice.stayMillis + HoldMarginMillis)
                    .also { if (it) runCatching { scheduleRelease(voice.id, voice.stayMillis) } }
            }
            if (changed) {
                voice.think = next
                voice.changes++
            } else if (!voice.undoing && receipt?.good != false) {
                // 提示已经走了也要说，不然会以为改好了；更新的出错提示不盖。
                warn(if (voice.think) "没改成，这条还是会主动思考" else "没改成，这条还是只存着")
            }
            voice.changing = false
        }
    }
    fun record(id: String): JSONObject? = data.record(id)

    private fun afterCommit(reminders: Boolean = false, cancelId: String = "") {
        if (SpaceManager.activeSpace(context) != store.space) return
        if (cancelId.isNotBlank()) runCatching {
            context.getSystemService(NotificationManager::class.java).cancel(cancelId, 10)
        }
        if (reminders) runCatching { Reminders.refresh(context, store.space) }
        runCatching { sync() }
    }

    /** 「别处删掉了」的二选一。它自己管事务和文件，不能套在 [write] 里。 */
    suspend fun resolveHeld(id: String, keep: Boolean): Result<KeptCopy?> = withContext(Dispatchers.IO) {
        sunsetStorageResult { store.resolveDeletion(id, keep) }.onSuccess { afterCommit(reminders = true) }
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

    /** 持久拒绝第一期提醒建议，复用 main Store.dismissTaskCandidate，不调用取消已生效提醒。 */
    suspend fun dismissTaskCandidate(id: String): Result<Boolean> =
        commit(reminders = true, cancelId = id) { dismissTaskCandidate(id) }

    /** 自动识别的待办误识别时改回想法，保留音频和正文并锁定用户类型。 */
    suspend fun revertTaskToIdea(id: String): Result<Boolean> = commit(reminders = true, cancelId = id) {
        val current = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@commit false
        val base = current.copy().apply {
            put("type", Kind.idea.name)
            put("type_source", "user")
            put("reminder_state", "unscheduled")
            put("proposed_at", "")
            put("proposed_note", "")
        }
        action("record", id, json("base_version" to current.optLong("version"), "type" to Kind.idea.name), base)
        true
    }

    /** 第二期语音建议：选定目标待办，复用 main Store.queueVoiceProposal。 */
    suspend fun selectVoiceProposalTarget(
        sourceItemId: String,
        proposalId: String,
        targetItemId: String,
        expectedRevision: Long,
    ): Result<String> = commit(reminders = false, cancelId = "") {
        queueVoiceProposal(
            "proposal_select",
            sourceItemId,
            proposalId,
            voiceProposalSelectBody(targetItemId, expectedRevision),
            pendingAction = "select",
        )
    }

    /** 第二期语音建议：确认应用变更，复用 main Store.queueVoiceProposal。 */
    suspend fun applyVoiceProposal(
        sourceItemId: String,
        proposalId: String,
        targetItemId: String,
        proposal: JSONObject,
        zoneId: String,
    ): Result<String> = commit(reminders = true, cancelId = targetItemId) {
        queueVoiceProposal(
            "proposal_apply",
            sourceItemId,
            proposalId,
            voiceProposalApplyBody(proposal, targetItemId, zoneId),
            pendingAction = "apply",
        )
    }

    /** 第二期语音建议：拒绝建议，复用 main Store.queueVoiceProposal。 */
    suspend fun rejectVoiceProposal(
        sourceItemId: String,
        proposalId: String,
        reason: String,
    ): Result<String> = commit(reminders = false, cancelId = "") {
        queueVoiceProposal(
            "proposal_reject",
            sourceItemId,
            proposalId,
            voiceProposalRejectBody(reason),
            pendingAction = "reject",
        )
    }

    /** 待办详情补充录音：先持久化音频登记，再以 capture_context_item_id 幂等写入，失败不丢可重试。 */
    suspend fun keepFollowupVoice(taskId: String, audioId: String, duration: Long): Result<String> {
        val remembered = withContext(Dispatchers.IO) {
            sunsetStorageResult { recordings.remember(audioId, duration, followupVoiceRoute(taskId)) }
        }
        if (remembered.isFailure) return Result.failure(IllegalStateException("录音暂未保存，请重试。"))
        val input = Capture.record("", "", audioId, think = false, chosen = null)
            .put("id", audioId)
            .put("voice_duration", duration)
            .put("capture_context_item_id", taskId)
        return when (val saved = capture(input)) {
            is SunsetCaptureResult.Created -> Result.success(saved.id)
            is SunsetCaptureResult.Merged -> Result.success(saved.id)
            is SunsetCaptureResult.Failed -> Result.failure(IllegalStateException(saved.reason))
        }
    }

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

    /** 长按菜单打开着的记录。 */
    var rowMenu by mutableStateOf<RowMenuTarget?>(null)

    fun cancelReminder(id: String) {
        scope.launch {
            changeTask(id, TaskChange.NoReminder)
                .onSuccess { token -> say("已在本机取消提醒") { scope.launch { undoOrWarn(id, token) } } }
                .onFailure { warn(it.message ?: "没能取消提醒，请再试一次。") }
        }
    }

    /** 想法、笔记和没定提醒的待办之间改类型。 */
    fun changeKind(id: String, kind: Kind, undoable: Boolean = true) {
        scope.launch {
            var before: Kind? = null
            commit(reminders = true, cancelId = id) {
                val current = record(id)?.takeIf { it.str("deleted_at").isBlank() && !it.active() } ?: return@commit
                before = Kind.from(current.str("type"))
                save(current.copy().put("type", kind.name).put("type_source", "user")
                    .put("reminder_state", "unscheduled").put("proposed_at", "").put("proposed_note", ""))
            }.onSuccess {
                val old = before ?: return@onSuccess warn("没能改类型，这条已经变了。")
                val done = if (undoable) "改成${kind.label}了" else "已撤销"
                say(done, act = if (undoable) ({ changeKind(id, old, undoable = false) }) else null)
            }.onFailure { warn("没能改类型，请再试一次。") }
        }
    }

    /** 列表里直接删：不再问一遍，先扣住不上传，提示还在时能撤销。 */
    fun deleteWithUndo(id: String) {
        val stay = voiceToastMillis(context)
        scope.launch {
            var operation: String? = null
            commit(reminders = true, cancelId = id) { operation = deleteSunsetItemHeld(id, stay + HoldMarginMillis) }
                .onSuccess {
                    val token = operation ?: return@onSuccess
                    runCatching { scheduleRelease(id, stay) }
                    say("删掉了") {
                        scope.launch {
                            var restored = false
                            commit(reminders = true, cancelId = id) { restored = undoDelete(id, token) }
                                .onSuccess { if (restored) say("已撤销", act = null) else warn("删除已经发出，撤销不了了。") }
                                .onFailure { warn("没能撤销，请再试一次。") }
                        }
                    }
                }
                .onFailure { warn("没能删掉，请再试一次。") }
        }
    }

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
        // 选择在封存录音时已经记下，重试时照用。
        val remembered = withContext(Dispatchers.IO) {
            sunsetStorageResult { recordings.remember(audioId, duration, target); recordings.think(audioId) }
        }
        val think = remembered.getOrElse {
            warn("录音暂未保存，请重试。")
            return false
        }
        val saved = quick.submitSunset(audioId = audioId, duration = duration, voiceThink = think, persist = ::persistQuick)
        if (saved is SunsetCaptureResult.Failed) warn(saved.reason)
        else quick.draft.let { quick.editDraft(it.generation, it.afterVoice()) }
        return saved is SunsetCaptureResult.Created
    }

    private fun persistQuick(input: JSONObject, draft: QuickDraft, remindAt: String, clear: Boolean,
                             checkActive: () -> Unit): SunsetCaptureResult {
        // 连过服务器的录音收下后先扣住，提示还在时能改要不要思考。
        val stay = voiceToastMillis(context)
        val hold = if (input.str("audio_id").isNotBlank() && network.everPaired) stay + HoldMarginMillis else 0
        val result = store.captureSunset(input, draft = draft, clearDraft = clear, checkActive = checkActive,
            holdMillis = hold) { id ->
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
        if (result is SunsetCaptureResult.Created && result.held) runCatching { scheduleRelease(result.id, stay) }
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

    /** 在一条记录里说一句或写一句，浮标会回话。没连上服务器时先存在本机，连上后自动发送。 */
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
                    "浮标还在回上一句。"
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
