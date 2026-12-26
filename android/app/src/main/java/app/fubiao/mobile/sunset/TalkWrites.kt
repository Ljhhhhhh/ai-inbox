package app.fubiao.mobile.sunset

import android.content.ContentValues
import android.database.sqlite.SQLiteDatabase
import androidx.compose.runtime.*
import app.fubiao.mobile.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal class TalkDraftWriter(private val app: AppState, private val key: String) {
    private var writeJob: Job? = null
    var error by mutableStateOf("")
        private set

    fun edit(value: String, immediately: Boolean = false) {
        writeJob?.cancel()
        writeJob = app.scope.launch {
            if (!immediately) delay(230)
            save(value)
        }
    }

    suspend fun flush(value: String): Boolean {
        writeJob?.cancelAndJoin()
        return save(value)
    }

    private suspend fun save(value: String): Boolean = persistTalkDraft(app.store, key, value)
        .also { error = if (it) "" else "草稿暂未保存，请再试一次。" }
}

internal suspend fun persistTalkDraft(store: Store, key: String, value: String): Boolean = withContext(Dispatchers.IO) {
    sunsetStorageResult {
        store.sunsetTransaction({ coroutineContext.ensureActive() }) {
            if (store.get(key) != value) {
                // 草稿未进入记录列表。写入后不发布全库快照。
                val row = store.writableDatabase.insertWithOnConflict("metadata", null, ContentValues().apply {
                    put("key", key)
                    put("value", value)
                }, SQLiteDatabase.CONFLICT_REPLACE)
                check(row != -1L) { "草稿没能保存。" }
            }
        }
    }.isSuccess
}

/** 单条记录在内存中的唯一一份共用草稿状态（详情页与聊一聊读写同一实例）。 */
@Stable
internal class TalkDraftEntry(initial: TalkDraft) {
    var draft by mutableStateOf(initial)
        internal set
    var version by mutableLongStateOf(0L)
        internal set
    var sending by mutableStateOf(false)
        internal set
    var error by mutableStateOf("")
        internal set
    internal var dirty: Boolean = false
    internal var writeJob: Job? = null
}

/**
 * 每条记录一份内存草稿中心，由 [AppState] 持有。
 * 详情页与聊一聊共用同一 [TalkDraftEntry]：
 * - 页面只写自己编辑过的草稿，绝不拿旧副本覆盖新编辑；
 * - 进入新页立即看到最后一次输入（不依赖 230ms 防抖先落盘）；
 * - 发送中离页不会把已发送内容写回；发送失败保留原文与错误。
 */
@Stable
internal class TalkDraftHub(
    private val load: (String) -> TalkDraft,
    private val persist: suspend (String, String) -> Boolean,
    private val scope: CoroutineScope,
    private val debounceMs: Long = 230L,
) {
    private val entries = HashMap<String, TalkDraftEntry>()

    fun entry(itemId: String): TalkDraftEntry =
        entries.getOrPut(itemId) { TalkDraftEntry(load(itemId)) }

    /** 编辑草稿：立刻更新内存供同记录所有页面立即可见，并按防抖或立即落盘。 */
    fun edit(itemId: String, next: TalkDraft, immediately: Boolean = false) {
        val e = entry(itemId)
        if (e.sending) return
        e.draft = next
        e.version++
        e.error = ""
        e.dirty = true
        scheduleWrite(itemId, e, immediately)
    }

    /** 仅当当前页编辑过且尚未发送/落盘时，离页前立即把最新草稿落盘。 */
    fun flushIfDirty(itemId: String, pageEdited: Boolean) {
        if (!pageEdited) return
        val e = entries[itemId] ?: return
        if (!e.dirty || e.sending) return
        scheduleWrite(itemId, e, immediately = true)
    }

    /** 外部（如撤回被拒消息）直接改了本机库时，同步刷新内存草稿且不反向覆写。 */
    fun syncFromStore(itemId: String, next: TalkDraft) {
        val e = entry(itemId)
        if (e.sending) return
        e.writeJob?.cancel()
        e.writeJob = null
        e.draft = next
        e.version++
        e.error = ""
        e.dirty = false
    }

    /** 发送草稿：先锁定发送态并把当前草稿落盘，再调用 [deliver]；成功清空、失败保留原草稿。 */
    suspend fun send(itemId: String, deliver: suspend (TalkDraft) -> Result<Unit>): Result<Unit> {
        val e = entry(itemId)
        if (e.sending) return Result.failure(IllegalStateException("正在发送中。"))
        val current = e.draft
        if (current.text.isBlank() && current.files.isEmpty()) {
            return Result.failure(IllegalArgumentException("先写一句或加个附件。"))
        }
        e.sending = true
        e.error = ""
        e.writeJob?.cancelAndJoin()
        e.writeJob = null
        val saved = persist(itemId, current.encode())
        if (!saved) {
            e.sending = false
            e.error = "草稿暂未保存，请再试一次。"
            return Result.failure(IllegalStateException(e.error))
        }
        e.dirty = false
        val result = deliver(current)
        result.onSuccess {
            e.writeJob?.cancel()
            e.writeJob = null
            e.draft = TalkDraft()
            e.version++
            e.dirty = false
            e.error = ""
            e.sending = false
        }.onFailure { err ->
            e.error = err.message?.takeIf(String::isNotBlank) ?: "没能发送，这句话还在。请再试一次。"
            e.sending = false
        }
        return result
    }

    private fun scheduleWrite(itemId: String, e: TalkDraftEntry, immediately: Boolean) {
        e.writeJob?.cancel()
        val targetVersion = e.version
        val encoded = e.draft.encode()
        e.writeJob = scope.launch {
            if (!immediately && debounceMs > 0L) delay(debounceMs)
            if (e.sending || e.version != targetVersion) return@launch
            val ok = persist(itemId, encoded)
            if (e.version == targetVersion && !e.sending) {
                if (ok) {
                    e.dirty = false
                    e.error = ""
                } else {
                    e.error = "草稿暂未保存，请再试一次。"
                }
            }
        }
    }
}

internal data class TalkDraft(
    val text: String = "",
    val files: List<DraftAttachment> = emptyList(),
    val messageId: String = uuid(),
    val replyId: String = uuid(),
) {
    fun encode() = json("text" to text, "attachments" to JSONArray(files.map { it.encode() }),
        "id" to messageId, "reply_id" to replyId).toString()

    fun revised(text: String = this.text, files: List<DraftAttachment> = this.files) = TalkDraft(text, files)

    companion object {
        fun read(store: Store, id: String): TalkDraft {
            val data = cached(store, talkDraftKey(id))
            return TalkDraft(
                data.str("text").takeIf { data.has("text") } ?: store.get("reply_draft:$id"),
                DraftAttachment.decodeList(data.optJSONArray("attachments")),
                data.str("id").ifBlank(::uuid),
                data.str("reply_id").ifBlank(::uuid)
            )
        }
    }
}

internal fun talkDraftKey(item: String) = "sunset_talk_draft:$item"
internal fun JSONObject.withdrawnTalk() = optBoolean("sunset_withdrawn")

internal fun Pending.rejectedTalk(store: Store): Boolean = kind in talkOps &&
    store.get("pending_error:$id") in setOf("validation_error", "unsupported_null_character", "idempotency_key_reused")

internal suspend fun AppState.withdrawTalk(item: String, operation: String, recover: Boolean): Result<TalkDraft?> = write {
    val op = pending().firstOrNull { it.id == operation && it.target == item && it.rejectedTalk(this) }
        ?: error("这条待发送操作已经变动，请刷新后再试。")
    val body = op.payload.optJSONObject("body") ?: JSONObject()
    val isMessage = op.kind == "message"
    val messageId = body.str("id").takeIf { isMessage }.orEmpty()
    val replyId = body.str("reply_id")
    var restored: TalkDraft? = null
    if (recover) {
        check(isMessage && get("message:$item:$messageId").isBlank()) { "服务器已收到这句话，可以保留原记录。" }
        val current = TalkDraft.read(this, item)
        check(current.text.isBlank() && current.files.isEmpty()) { "请先处理现在的草稿，再找回这句话。" }
        restored = TalkDraft(body.str("text"), DraftAttachment.decodeList(body.optJSONArray("attachments")))
        set(talkDraftKey(item), restored.encode())
    }
    if (op.kind == "skill") {
        val oldSkill = cached(this, "local_message:$item:$replyId").str("sunset_previous_skill")
        record(item)?.let { local(it.copy().put("skill", oldSkill)) }
    }
    for (id in listOf(messageId, replyId).filter(String::isNotBlank)) {
        val key = "local_message:$item:$id"
        set(key, cached(this, key).put("id", id).put("sunset_withdrawn", true).put("status", "cancelled").toString())
    }
    acknowledge(op)
    set("pending_error:$operation", "")
    restored
}.onSuccess { restored ->
    if (restored != null) talkDrafts.syncFromStore(item, restored)
}

internal suspend fun AppState.startTalkSkill(item: String, skill: String, reply: String): Result<Unit> = write {
    if (get("local_message:$item:$reply").isNotBlank() || get("message:$item:$reply").isNotBlank()) return@write
    val current = record(item)?.takeIf { it.str("deleted_at").isBlank() } ?: error("这页已经不在了。")
    val queued = pending().filter { it.target == item }
    if (queued.any { it.kind == "skill" && it.payload.optJSONObject("body")?.str("skill_id") == skill }) return@write
    check(!talkBusy(conversationMessages(item), queued)) { "浮标还在回上一句。" }
    network.queue("POST", "/items/$item/skill", json("skill_id" to skill, "reply_id" to reply),
        item, "skill", current.copy().put("skill", skill))
    set("local_message:$item:$reply", message("assistant", "").put("id", reply).put("skill_id", skill)
        .put("status", "queued").put("sunset_previous_skill", current.str("skill")).toString())
}

internal suspend fun AppState.talkReplyAction(item: String, reply: String, cancel: Boolean): Result<Unit> = write {
    val kind = if (cancel) "message_cancel" else "message_retry"
    if (pending().any { it.target == item && it.kind in talkOps }) return@write
    val row = cached(this, "message:$item:$reply")
    val allowed = if (cancel) setOf("running", "queued") else setOf("failed", "cancelled")
    check(row.str("status") in allowed) { "这条回复的状态已变。" }
    network.queue("POST", "/messages/$reply/" + if (cancel) "cancel" else "retry", json(), item, kind)
}

internal suspend fun AppState.sendTalkDraft(item: String, draft: TalkDraft, clear: Boolean): Result<Unit> = write {
    val id = draft.messageId
    if (get("local_message:$item:$id").isNotBlank() || get("message:$item:$id").isNotBlank()) return@write
    val text = draft.text.trim()
    require(text.length <= 20_000 && !containsNullCharacter(text)) { "请改一下文字，最多 20000 字，不能含空字符。" }
    require(text.isNotBlank() || draft.files.isNotEmpty()) { "先写一句或加个附件。" }
    require(draft.files.size <= MediaImport.MAX_ATTACHMENTS) { "附件最多 20 件。" }
    val current = record(item)?.takeIf { it.str("deleted_at").isBlank() } ?: error("这页已经不在了。")
    check(!talkBusy(conversationMessages(item), pending().filter { it.target == item })) { "浮标还在回上一句。" }

    val paragraph = current.str("read_paragraph_id")
    val snapshot = current.str("snapshot_id")
    val selection = if (paragraph.isNotBlank() && snapshot.isNotBlank())
        json("snapshot_id" to snapshot, "paragraph_ids" to JSONArray().put(paragraph)) else null
    network.queue("POST", "/items/$item/messages", json("id" to id, "text" to text, "reply_id" to draft.replyId,
        "skill_id" to current.str("skill").ifBlank { null }, "selection" to selection,
        "attachments" to JSONArray(draft.files.map { it.toWireJson() })), item, "message")
    val own = message("user", text).put("id", id).put("attachments", JSONArray(draft.files.map { it.encode() }))
    val reply = message("assistant", "").put("id", draft.replyId).put("status", "queued")
    setAll(mapOf("local_message:$item:$id" to own.toString(), "local_message:$item:${draft.replyId}" to reply.toString()))
    if (clear && get(talkDraftKey(item)) == draft.encode()) {
        setAll(mapOf(talkDraftKey(item) to "", "reply_draft:$item" to ""))
    }
}
