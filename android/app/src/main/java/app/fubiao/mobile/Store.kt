package app.fubiao.mobile

import android.content.ContentValues
import android.content.Context
import android.content.SharedPreferences
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.os.Build
import app.fubiao.mobile.sunset.TalkDraft
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

data class Pending(val id: String, val target: String, val kind: String, val payload: JSONObject, val error: String)

internal fun recordConflictPatches(edits: List<Pending>, baseVersion: Long): Map<String, JSONObject> = buildMap {
    val covered = hashSetOf("base_version")
    // Keep each field at its last edit's queue position, around any independent operations.
    for (edit in edits.asReversed()) {
        val body = edit.payload.optJSONObject("body") ?: edit.payload
        val patch = json("base_version" to baseVersion)
        for (field in body.keys()) {
            if (covered.add(field)) patch.put(field, body.get(field))
        }
        if (patch.length() > 1) put(edit.id, patch)
    }
}

internal const val DATABASE = "fubiao.db"

/** 暂缓上传最多还能剩这么久。超过的只能是系统时钟被往回拨了，当作已到期。 */
internal const val MaxUploadHoldMillis = 130_000L

internal fun uploadHoldActive(until: String, now: Long): Boolean =
    (until.toLongOrNull() ?: 0L) - now in 1..MaxUploadHoldMillis

class Store private constructor(
    private val context: Context,
    val space: AccountSpace,
    private val layout: SpaceLayout,
) : SQLiteOpenHelper(context, layout.databaseName, null, 2) {
    val changes = MutableStateFlow(0L)

    /**
     * 服务器确实收下的操作编号，本机确认落盘之后才发。撤销、修正、失败和本机直接作废的操作都不发。
     * 只在进程内有效，不补发；同一操作会先从待传里消失，紧接着才到这里。
     */
    internal val confirmed = MutableSharedFlow<String>(extraBufferCapacity = 256, onBufferOverflow = BufferOverflow.DROP_OLDEST)

    init {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            setOpenParams(SQLiteDatabase.OpenParams.Builder()
                .setJournalMode("WAL")
                .setSynchronousMode("FULL")
                .build())
        }
    }

    override fun onConfigure(db: SQLiteDatabase) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            db.enableWriteAheadLogging()
            db.execSQL("PRAGMA synchronous = FULL")
        }
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE records(id TEXT PRIMARY KEY, payload TEXT NOT NULL)")
        db.execSQL("CREATE TABLE outbox(seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT UNIQUE, target TEXT, kind TEXT, payload TEXT, error TEXT DEFAULT '')")
        db.execSQL("CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        db.execSQL("CREATE TABLE conflicts(id TEXT PRIMARY KEY, payload TEXT NOT NULL)")
        db.execSQL("CREATE TABLE delivered(id TEXT PRIMARY KEY, revision TEXT NOT NULL)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // 重新拉取收录时间，同时保留离线副本和待传队列。
        if (oldVersion < 2) db.meta("cursor", "")
    }

    private var sunsetWrite: SQLiteDatabase? = null
    private var sunsetChanged = false
    private var sunsetFailed = false

    /** 同步执行在同一线程上的短事务。网络、文件操作和协程挂起都在外面做。 */
    @Synchronized
    internal fun <T> sunsetTransaction(checkActive: () -> Unit = {}, block: () -> T): T {
        check(sunsetWrite == null) { "请复用当前事务。" }
        checkActive()
        val db = writableDatabase
        db.beginTransaction()
        sunsetWrite = db
        sunsetChanged = false
        sunsetFailed = false
        val result = try {
            val value = block()
            check(!sunsetFailed) { "事务中的写入失败。" }
            checkActive()
            db.setTransactionSuccessful()
            value
        } finally {
            sunsetWrite = null
            db.endTransaction()
        }
        if (sunsetChanged) changes.value += 1
        return result
    }

    @Synchronized
    private fun update(block: (SQLiteDatabase) -> Unit) {
        sunsetWrite?.let { db ->
            try {
                block(db)
                sunsetChanged = true
            } catch (failure: Throwable) {
                sunsetFailed = true
                throw failure
            }
            return
        }
        val db = writableDatabase
        db.beginTransaction()
        try {
            block(db)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        changes.value += 1
    }

    private fun SQLiteDatabase.store(record: JSONObject) {
        val row = insertWithOnConflict("records", null, ContentValues().apply {
            put("id", record.str("id"))
            put("payload", record.toString())
        }, SQLiteDatabase.CONFLICT_REPLACE)
        if (sunsetWrite != null) check(row != -1L) { "记录暂未保存。" }
    }

    private fun SQLiteDatabase.enqueue(kind: String, target: String, payload: JSONObject, id: String) {
        val invalid = containsNullCharacter(payload)
        insertOrThrow("outbox", null, ContentValues().apply {
            put("id", id)
            put("target", target)
            put("kind", kind)
            put("payload", payload.toString())
            if (invalid) put("error", "内容含空字符（U+0000），本机原文已保留，请修正后再上传。")
        })
        if (invalid) meta("pending_error:$id", "unsupported_null_character")
    }

    fun records(): List<JSONObject> = readableDatabase.rawQuery("SELECT payload FROM records ORDER BY rowid DESC", null).use { cursor ->
        buildList {
            while (cursor.moveToNext()) add(JSONObject(cursor.getString(0)))
        }
    }.sortedByDescending { epoch(it.captureTime()) }

    internal fun hasRecords(): Boolean = readableDatabase.rawQuery("SELECT 1 FROM records LIMIT 1", null).use { it.moveToFirst() }

    fun record(id: String): JSONObject? = readableDatabase.rawQuery(
        "SELECT payload FROM records WHERE id=?", arrayOf(id)
    ).use { if (it.moveToFirst()) JSONObject(it.getString(0)) else null }

    fun <T> atomicRead(block: () -> T): T = synchronized(this) { block() }

    /** 这条先不上传。只记在本机，同步循环和改主意都以它为准。 */
    internal fun holdUpload(id: String, millis: Long) =
        set("upload_hold:$id", (System.currentTimeMillis() + millis.coerceAtMost(MaxUploadHoldMillis)).toString())

    /** 到期的标记在这里顺手删掉：之后就算时钟回拨，也不能再改一条可能已经发出的记录。 */
    @Synchronized
    internal fun uploadHeld(id: String): Boolean {
        val until = get("upload_hold:$id")
        if (until.isEmpty()) return false
        if (uploadHoldActive(until, System.currentTimeMillis())) return true
        releaseUpload(id)
        return false
    }

    /** 只续还在暂缓的。检查和续期在一把锁里，放行之后不会又扣回去。 */
    @Synchronized
    internal fun extendUpload(id: String, millis: Long): Boolean = uploadHeld(id).also { if (it) holdUpload(id, millis) }

    @Synchronized
    internal fun releaseUpload(id: String) {
        if (get("upload_hold:$id").isNotEmpty()) update { it.delete("metadata", "key=?", arrayOf("upload_hold:$id")) }
    }

    /** 撤回还扣着没发出去的删除：拿掉待传项，记录原样放回。过了时限返回 false。 */
    @Synchronized
    internal fun undoDelete(id: String, operation: String): Boolean {
        if (!uploadHeld(id) || pending().none { it.id == operation && it.kind == "delete" }) return false
        val current = record(id) ?: return false
        update { db ->
            db.delete("outbox", "id=?", arrayOf(operation))
            db.store(current.put("deleted_at", ""))
        }
        releaseUpload(id)
        return true
    }

    @Synchronized
    internal fun sunsetCaptureRecord(input: JSONObject, keepBlankBody: Boolean): Pair<String, Boolean> {
        check(sunsetWrite != null)
        val url = input.str("source_url")
        val key = url.takeIf { sunsetMayMerge(input) }?.let(Capture::dedupKey)
        val previous = key?.let {
            readableDatabase.rawQuery(
                "SELECT payload FROM records WHERE instr(payload, ?) > 0 ORDER BY rowid ASC", arrayOf("\"article\"")
            ).use { cursor ->
                var match: JSONObject? = null
                while (match == null && cursor.moveToNext()) {
                    val item = JSONObject(cursor.getString(0))
                    if (item.str("type") == "article" && item.str("deleted_at").isBlank() &&
                        Capture.dedupKey(item.str("source_url")) == key) match = item
                }
                match
            }
        }
        if (previous != null) {
            val note = sunsetCaptureNote(input)
            if (note.isNotBlank()) update { db ->
                val notes = previous.optJSONArray("capture_notes") ?: JSONArray()
                notes.put(json("text" to note, "captured_at" to input.captureTime()))
                db.store(previous.put("capture_notes", notes))
                // 保留本次请求的 ID 和内容，不把旧文章的附件或备注带回服务器。
                db.enqueue("duplicate", previous.str("id"), input, uuid())
            }
            return previous.str("id") to true
        }
        val starter = get(Starter.Key)
        val next = if (starter == Starter.Welcomed) Starter.captured(starter, records().any {
            it.str("deleted_at").isBlank()
        }) else starter
        save(input, keepBlankBody)
        if (next != starter) set(Starter.Key, next)
        return input.str("id") to false
    }

    @Synchronized
    internal fun saveSunsetDraft(draft: QuickDraft, expectedGeneration: Long): Boolean {
        if (quickDraft().generation != expectedGeneration) return false
        if (sunsetWrite == null) saveQuickDraft(draft)
        else writableDatabase.meta("quick_draft", draft.encode())
        return true
    }

    @Synchronized
    fun capture(record: JSONObject, keepBlankBody: Boolean = false): Pair<String, Boolean> {
        val url = record.str("source_url")
        val hasAttachments = record.str("audio_id").isNotBlank() || record.objects("attachments").isNotEmpty()
        val previous = if (url.isEmpty() || hasAttachments) null else records().firstOrNull {
            it.str("deleted_at").isEmpty() && Capture.dedupKey(it.str("source_url")) == Capture.dedupKey(url)
        }
        if (previous != null) {
            val note = record.str("original_text").replace(url, "").trim()
            if (note.isNotBlank()) {
                val notes = previous.optJSONArray("capture_notes") ?: JSONArray()
                notes.put(json("text" to note, "captured_at" to record.captureTime()))
                save(previous.put("capture_notes", notes))
            }
            return previous.str("id") to true
        }
        val starter = get(Starter.Key)
        val next = if (starter != Starter.Welcomed) starter
            else Starter.captured(starter, others = records().any { it.str("deleted_at").isBlank() })
        save(record, keepBlankBody)
        if (next != starter) set(Starter.Key, next)
        return record.str("id") to false
    }

    @Synchronized
    fun save(record: JSONObject, keepBlankBody: Boolean = false) {
        val edited = record.copy().put("updated_at", now())
        update { db ->
            val id = edited.str("id")
            val previous = record(id)
            // 别处删掉、还在等用户选的一页：旧的页面快照存下来，也不能让它重新露面。
            if (previous != null && conflict(id).heldDeletion) edited.put("deleted_at", previous.str("deleted_at"))
            if (previous == null) {
                db.store(edited)
                db.enqueue("create", id, edited, uuid())
                if (keepBlankBody && edited.str("audio_id").isNotBlank() && edited.str("body_text").isBlank()) {
                    db.enqueue("record", id, json(
                        "method" to "PATCH",
                        "path" to "/items/$id",
                        "body" to json("base_version" to 1, "body_text" to "")
                    ), uuid())
                }
            } else {
                edited.retainItemFlags(previous)
                val patch = json("base_version" to previous.optLong("version"))
                for ((local, wire) in listOf("title" to "title", "body_text" to "body_text", "note" to "note",
                    "type" to "type", "archived" to "archived", "read_paragraph_id" to "read_paragraph_id")) {
                    if (previous.opt(local) != edited.opt(local)) patch.put(wire, edited.opt(local))
                }
                if (patch.has("title")) edited.put("title_source", "user")
                if (patch.has("body_text") && edited.str("body_text").isBlank() &&
                    previous.str("original_text").isBlank() && previous.str("transcript").isNotBlank()) {
                    val settled = previous.str("reminder_id").isNotBlank() ||
                        previous.str("reminder_state") in listOf("scheduled", "completed", "cancelled")
                    if (!settled) {
                        val priorTitle = previous.str("title").trimEnd('…')
                        if (!patch.has("title") && previous.str("title_source") != "user" &&
                            previous.str("source_url").isBlank() && previous.str("snapshot_id").isBlank() &&
                            priorTitle.isNotBlank() && previous.str("transcript").contains(priorTitle)) {
                            edited.put("title", "语音记录")
                        }
                        if (!patch.has("type") && previous.str("type_source") == "auto") {
                            edited.put("type", if (previous.str("source_url").isNotBlank()) "article" else "idea")
                                .put("reminder_state", "unscheduled").put("proposed_at", "").put("proposed_timezone", "")
                        } else if (!patch.has("type") && previous.str("type") == "task" &&
                            previous.str("reminder_state") == "proposed") {
                            edited.put("reminder_state", "unscheduled").put("proposed_at", "").put("proposed_timezone", "")
                        }
                    }
                }
                db.store(edited)
                if (patch.length() > 1) {
                    val targetOps = pending().filter { it.target == id }
                    val failedEdit = targetOps.firstOrNull {
                        it.kind == "record" &&
                            get("pending_error:${it.id}") in listOf("validation_error", "unsupported_null_character")
                    }
                    val mergeable = failedEdit ?: targetOps.lastOrNull()?.takeIf {
                        it.kind == "record" &&
                            !it.payload.has("method") &&
                            it.error.isBlank() &&
                            get("pending_error:${it.id}").isBlank() &&
                            it.payload.optLong("base_version") == patch.optLong("base_version")
                    }
                    if (mergeable == null) db.enqueue("record", id, patch, uuid())
                    else {
                        val prior = (mergeable.payload.optJSONObject("body") ?: mergeable.payload).copy()
                        patch.keys().forEach { key ->
                            if (key != "base_version") prior.put(key, patch.opt(key))
                        }
                        db.replaceRequest(mergeable, prior)
                    }
                }
                val notes = edited.objects("capture_notes")
                if (notes.size > previous.objects("capture_notes").size) {
                    db.enqueue("duplicate", id, edited.copy().put("id", uuid())
                        .put("original_text", notes.last().str("text"))
                        .put("captured_at", notes.last().str("captured_at").ifBlank { now() }), uuid())
                }
            }
        }
    }

    @Synchronized
    internal fun setItemFlag(id: String, flag: ItemFlag, value: Boolean): Boolean {
        val current = record(id) ?: return false
        if (!flag.supported(current) || current.str("deleted_at").isNotBlank() ||
            current.optBoolean(flag.field) == value) return false
        update { db ->
            db.store(current.put(flag.field, value))
            db.enqueue("item_flag", id, json(flag.field to value), uuid())
        }
        return true
    }

    private fun JSONObject.retainItemFlags(current: JSONObject) = apply {
        for (flag in ItemFlag.entries) put(flag.field, current.opt(flag.field))
    }

    @Synchronized
    fun action(kind: String, target: String, payload: JSONObject, local: JSONObject? = null): String =
        action(kind, target, payload, local, preserveContentConflict = false)

    internal fun sunsetTaskOperation(kind: String, target: String, payload: JSONObject, local: JSONObject): String =
        action(kind, target, payload, local, preserveContentConflict = true)

    @Synchronized
    private fun action(kind: String, target: String, payload: JSONObject, local: JSONObject?,
                       preserveContentConflict: Boolean): String {
        val id = uuid()
        update { db ->
            if (local != null) {
                val current = record(target)
                db.store(if (current == null) local else local.copy().retainItemFlags(current))
            }
            if (kind == "task" && payload.str("status") in listOf("done", "dropped")) {
                db.delete("outbox", "target=? AND kind IN ('reminder','delivery')", arrayOf(target))
                if (!conflict(target).heldDeletion &&
                    (!preserveContentConflict || conflict(target)?.str("conflict_kind") == "reminder")) {
                    db.delete("conflicts", "id=?", arrayOf(target))
                }
            } else if (kind in listOf("reminder", "task") && conflict(target)?.str("conflict_kind") == "reminder") {
                db.delete("conflicts", "id=?", arrayOf(target))
            }
            db.enqueue(kind, target, payload, id)
        }
        return id
    }

    fun pending(): List<Pending> = readableDatabase.rawQuery(
        "SELECT id,target,kind,payload,error FROM outbox ORDER BY seq", null
    ).use { cursor ->
        buildList {
            while (cursor.moveToNext()) {
                add(Pending(cursor.getString(0), cursor.getString(1), cursor.getString(2),
                    JSONObject(cursor.getString(3)), cursor.getString(4)))
            }
        }
    }

    fun activePending(): List<Pending> = pending().filter { get("pending_error:${it.id}").isBlank() }

    @Synchronized
    fun acknowledge(op: Pending, remote: JSONObject? = null, mergedFrom: String = "",
                    sentVersion: Long = 0L, patchedFields: Set<String> = emptySet()) = update { db ->
        db.delete("outbox", "id=?", arrayOf(op.id))
        if (mergedFrom.isNotEmpty() && mergedFrom == op.target && op.kind == "create") {
            if (remote != null) {
                pending().filter { it.target == mergedFrom && it.kind == "item_flag" }.forEach { change ->
                    val patch = itemFlagPatch(change.payload, remote)
                    if (patch != null) {
                        patch.remove("base_version")
                        db.enqueue("item_flag", remote.str("id"), patch, uuid())
                    }
                }
            }
            db.delete("records", "id=?", arrayOf(mergedFrom))
            db.delete("outbox", "target=?", arrayOf(mergedFrom))
            db.meta("redirect:$mergedFrom", remote?.str("id").orEmpty())
        }
        if (remote != null && remote.str("id").isNotEmpty()) {
            val id = remote.str("id")
            val remoteVersion = remote.optLong("version")
            val remaining = activePending().filter { it.target == id }
            if (remoteVersion > 0L && mergedFrom.isEmpty()) {
                val rebaseRecord = op.kind == "record" && sentVersion > 0L && remoteVersion > sentVersion
                val rebaseCreate = op.kind == "create"
                if (rebaseRecord || rebaseCreate) {
                    remaining.filter { it.kind == "record" && !it.payload.has("method") }.forEach { newer ->
                        val nextBase = newer.payload.optLong("base_version")
                        val fields = newer.payload.keys().asSequence().filter { it != "base_version" }.toSet()
                        val eligible = when {
                            rebaseCreate -> nextBase == 0L
                            else -> nextBase in listOf(0L, sentVersion) &&
                                canRebaseRecordPatch(sentVersion, remoteVersion, patchedFields, fields)
                        }
                        if (eligible) {
                            db.update("outbox", ContentValues().apply {
                                put("payload", newer.payload.copy().put("base_version", remoteVersion).toString())
                            }, "id=?", arrayOf(newer.id))
                        }
                    }
                }
            }
            val local = record(id)
            db.refreshRecordConflict(remote)
            db.store(mergeRemote(remote, local, remaining))
        }
    }

    private fun SQLiteDatabase.replaceRequest(op: Pending, payload: JSONObject) {
        update("outbox", ContentValues().apply {
            put("id", uuid())
            put("payload", payload.toString())
            put("error", "")
        }, "id=?", arrayOf(op.id))
        delete("metadata", "key=?", arrayOf("pending_error:${op.id}"))
    }

    @Synchronized
    fun repairCreate(id: String, operationId: String, text: String, title: String, note: String) {
        require(!listOf(text, title, note).any(::containsNullCharacter)) { "同步稿还含有 U+0000。" }
        val current = record(id) ?: return
        require(text.isNotBlank() || current.str("source_url").isNotBlank() || current.str("audio_id").isNotBlank() ||
            current.objects("attachments").isNotEmpty()) {
            "请填写同步稿文字。"
        }
        val previous = pending().firstOrNull {
            it.target == id && it.id == operationId && it.kind in listOf("create", "duplicate") &&
                get("pending_error:${it.id}") in listOf("validation_error", "unsupported_null_character")
        } ?: return
        if (previous.kind == "duplicate") {
            val previousBody = previous.payload.optJSONObject("body")
            val originalNote = previousBody?.str("text") ?: previous.payload.str("original_text")
            val notes = current.optJSONArray("local_capture_notes") ?: JSONArray()
            notes.put(json("text" to originalNote, "captured_at" to now()))
            val repaired = current.copy().put("local_capture_notes", notes)
            val wireInput = current.copy().put("id", previousBody?.str("id") ?: previous.payload.str("id"))
                .put("original_text", text).put("title", title).put("note", note)
                .put("captured_at", previousBody?.str("captured_at").orEmpty().ifBlank { previous.payload.captureTime() })
            update { db ->
                db.store(repaired)
                db.replaceRequest(previous, wireInput)
            }
        } else {
            val original = current.str("local_original_text").ifBlank { current.str("original_text") }
            val repaired = current.copy().put("local_original_text", original)
                .put("original_text", text).put("body_text", text).put("title", title).put("note", note)
                .apply { if (title != current.str("title")) put("title_source", "user") }
            update { db ->
                db.store(repaired)
                db.replaceRequest(previous, repaired)
            }
        }
    }

    @Synchronized
    fun acknowledgeReminder(op: Pending, remote: JSONObject, sentVersion: Long) = update { db ->
        db.delete("outbox", "id=?", arrayOf(op.id))
        val local = record(op.target)
        if (local != null) {
            val later = activePending().filter { it.target == op.target && it.kind in listOf("reminder", "task") }
            val updated = Protocol.applyReminder(local.copy(), remote)
            if (later.isNotEmpty()) {
                for (field in listOf("remind_at", "reminder_state", "timezone", "reminder_history")) {
                    if (local.has(field)) updated.put(field, local.opt(field))
                }
                later.filter { it.kind == "reminder" && !it.payload.has("method") &&
                    it.payload.optLong("base_version") in listOf(0L, sentVersion) }.forEach { newer ->
                    db.update("outbox", ContentValues().apply {
                        put("payload", newer.payload.copy().put("base_version", remote.optLong("version")).toString())
                    }, "id=?", arrayOf(newer.id))
                }
            }
            db.store(updated)
        }
    }

    fun freeze(op: Pending, request: JSONObject) = update { db ->
        db.update("outbox", ContentValues().apply { put("payload", request.toString()) },
            "id=?", arrayOf(op.id))
    }

    fun discardTarget(id: String) = update { db ->
        db.clearItem(id)
    }

    /** 别处删掉了这一页。本机还有没传的话就藏起来等用户选，否则照删。重复收到不改变结果。 */
    @Synchronized
    internal fun remoteDeleted(id: String, mergedInto: String = "") = update { db ->
        if (conflict(id).heldDeletion) return@update
        val local = record(id)
        if (local == null || !holdsUnsentContent(pending().filter { it.target == id }, hasDrafts(id),
                merged = mergedInto.isNotEmpty())) {
            db.clearItem(id)
            return@update
        }
        db.store(local.copy().put("deleted_at", now()))
        db.insertWithOnConflict("conflicts", null, ContentValues().apply {
            put("id", id)
            put("payload", json("conflict_kind" to DeletedConflict, "id" to id, "copy_id" to uuid(),
                "version" to local.optLong("version")).toString())
        }, SQLiteDatabase.CONFLICT_REPLACE)
    }

    internal fun editDrafts(): SharedPreferences =
        context.getSharedPreferences(layout.readingDraftsPrefsName, Context.MODE_PRIVATE)

    /** 打了还没发的话、附件，或编辑页里没保存的字。 */
    private fun hasDrafts(id: String): Boolean = TalkDraft.read(this, id).let { it.text.isNotBlank() || it.files.isNotEmpty() } ||
        unsavedEdits(id, editDrafts().all).isNotEmpty() || unsentKnowledge(id).isNotEmpty()

    private fun SQLiteDatabase.clearItem(id: String) {
        val local = record(id)
        val audioId = local?.str("audio_id").orEmpty()
        if (audioId.isNotBlank()) runCatching { audio(audioId).delete() }
        local?.let { item ->
            listOf(item.str("snapshot_id"), item.str("snapshot_id_cached")).filter(String::isNotBlank).forEach {
                delete("metadata", "key=?", arrayOf("snapshot:$it"))
            }
        }
        delete("metadata", "key LIKE ? OR key LIKE ? OR key LIKE ? OR key IN (?,?,?)",
            arrayOf("message:$id:%", "local_message:$id:%", "memory_editor:$id:%", "reply_draft:$id", "review_snooze:$id",
                "upload_hold:$id"))
        delete("outbox", "target=?", arrayOf(id))
        delete("conflicts", "id=?", arrayOf(id))
        delete("records", "id=?", arrayOf(id))
    }

    private fun mergeRemote(remote: JSONObject, local: JSONObject?, dirty: List<Pending> = emptyList()): JSONObject {
        val merged = remote.copy()
        if (local != null) {
            for (field in listOf("review_after", "local_audio_id", "messages", "snapshot_id_cached", "paragraphs",
                "memory_draft", "memory_target", "memory_preview_id", "voice_duration", "local_plan",
                "local_original_text", "input_warning", "local_capture_notes")) {
                if (local.has(field) && !merged.has(field)) merged.put(field, local.opt(field))
            }
            if (local.str("title_source") == "user" && local.str("title") == merged.str("title")) {
                merged.put("title_source", "user")
            }
            if (dirty.any { it.kind == "delete" }) merged.put("deleted_at", local.str("deleted_at"))
            if (dirty.any { it.kind == "skill_exit" || it.kind == "skill" }) merged.put("skill", local.str("skill"))
            if (dirty.any { it.kind in listOf("reminder", "task") } ||
                (remote.str("reminder_state") == "proposed" && local.str("review_after") == "no-date")) {
                for (field in listOf("remind_at", "reminder_state", "proposed_at", "reminder_history", "local_plan", "timezone")) {
                    if (local.has(field)) merged.put(field, local.opt(field))
                }
            }
            if (dirty.any { it.kind == "candidate_dismiss" }) {
                for (field in listOf("proposed_at", "proposed_note", "dismissed_candidate_key", "reminder_state")) {
                    if (local.has(field)) merged.put(field, local.opt(field))
                }
            }
            if (dirty.any { it.kind in listOf("proposal_select", "proposal_apply", "proposal_reject") }) {
                val localActions = local.objects("voice_proposals")
                    .mapNotNull { p -> p.str("local_pending_action").takeIf { it.isNotBlank() }?.let { p.str("id") to it } }
                    .toMap()
                if (localActions.isNotEmpty()) {
                    val arr = JSONArray()
                    merged.objects("voice_proposals").forEach { p ->
                        val np = p.copy()
                        localActions[np.str("id")]?.let { np.put("local_pending_action", it) }
                        arr.put(np)
                    }
                    merged.put("voice_proposals", arr)
                }
            }
            if (dirty.any { it.kind == "record" }) {
                dirty.filter { it.kind == "record" }.forEach { op ->
                    val patch = op.payload.optJSONObject("body") ?: op.payload
                    for (field in listOf("title", "body_text", "note", "type", "archived", "read_paragraph_id")) {
                        if (patch.has(field)) merged.put(field, local.opt(field))
                    }
                    if (patch.has("type") && remote.str("type") != local.str("type")) {
                        for (field in listOf("type_source", "remind_at", "reminder_state", "proposed_at")) {
                            merged.put(field, local.opt(field))
                        }
                    }
                }
            }
            if (dirty.any { it.kind == "manual" }) {
                for (field in listOf("paragraphs", "snapshot", "extraction_state", "extraction_message", "extraction_error", "coverage", "processing_state")) {
                    if (local.has(field)) merged.put(field, local.opt(field))
                }
            }
        }
        return applyPendingItemFlags(merged, dirty)
    }

    @Synchronized
    fun pull(changes: List<JSONObject>, cursor: String) = update { db ->
        val dirty = activePending().groupBy { it.target }
        for (change in changes) {
            val id = change.str("entity_id")
            val type = change.str("entity_type")
            val data = change.optJSONObject("data")
            if (type == "item" && (change.str("op") == "delete" || data?.str("deleted_at").orEmpty().isNotEmpty())) {
                remoteDeleted(id, change.str("merged_into"))
                if (change.str("merged_into").isNotEmpty()) db.meta("redirect:$id", change.str("merged_into"))
                continue
            }
            if (data == null) {
                if (type == "message") db.execSQL("DELETE FROM metadata WHERE key LIKE ?", arrayOf("message:%:$id"))
                if (type == "question" || type == "knowledge_draft") db.delete("metadata", "key=?", arrayOf("$type:$id"))
                continue
            }
            when (type) {
                "item" -> {
                    val held = conflict(id)?.takeIf { it.heldDeletion }
                    if (held != null) {
                        // 别处又恢复了这一页（版本比删掉前新）：撤掉这处冲突，没传的照常接着传。
                        if (data.optLong("version") <= held.optLong("version")) continue
                        db.delete("conflicts", "id=?", arrayOf(id))
                    }
                    val local = record(id)
                    if (id.isNotBlank() && (local == null || local.optLong("version") <= data.optLong("version"))) {
                        val remote = Protocol.item(data)
                        db.refreshRecordConflict(remote)
                        db.store(mergeRemote(remote, local, dirty[id].orEmpty()))
                    }
                }
                "message" -> {
                    val target = data.str("item_id")
                    db.meta("message:$target:$id", data.toString())
                }
                "question", "settings" -> db.meta("$type:$id", data.toString())
                "knowledge_draft" -> {
                    val cached = runCatching { JSONObject(get("$type:$id")) }.getOrDefault(JSONObject())
                    if (data.objects("previews").isEmpty() && cached.optLong("version") == data.optLong("version") &&
                        cached.objects("previews").isNotEmpty()) data.put("previews", cached.optJSONArray("previews"))
                    db.meta("$type:$id", data.toString())
                }
                "reminder" -> {
                    val item = data.str("item_id")
                    val local = record(item)
                    if (local != null && !conflict(item).heldDeletion && dirty[item].orEmpty().none { it.kind in listOf("reminder", "task") } &&
                        data.optLong("version") >= local.optLong("reminder_version")) {
                        db.store(Protocol.applyReminder(local.copy(), data))
                    }
                }
            }
        }
        db.meta("cursor", cursor)
    }

    fun readPrefix(prefix: String): List<JSONObject> = readableDatabase.rawQuery(
        "SELECT value FROM metadata WHERE key LIKE ?", arrayOf("$prefix%")
    ).use { cursor ->
        buildList { while (cursor.moveToNext()) add(JSONObject(cursor.getString(0))) }
    }

    fun resetCursor() = update { db ->
        val dirty = pending().map { it.target }.toSet() + conflictIds()
        // 只有草稿的页也留着：别处要是删了它，重新拉取时不会再带回来。
        records().filter { it.str("id") !in dirty && it.optLong("version") != 0L && !hasDrafts(it.str("id")) }.forEach {
            db.delete("records", "id=?", arrayOf(it.str("id")))
        }
        db.execSQL("DELETE FROM metadata WHERE key LIKE 'message:%' OR key LIKE 'question:%'")
        db.meta("cursor", "")
    }

    @Synchronized
    fun failure(op: Pending, message: String, conflict: JSONObject? = null) = update { db ->
        db.update("outbox", ContentValues().apply { put("error", message) }, "id=?", arrayOf(op.id))
        if (conflict != null) {
            db.insertWithOnConflict("conflicts", null, ContentValues().apply {
                put("id", op.target)
                put("payload", conflict.toString())
            }, SQLiteDatabase.CONFLICT_REPLACE)
        }
    }

    internal fun conflictIds(): Set<String> = readableDatabase.rawQuery("SELECT id FROM conflicts", null).use { cursor ->
        buildSet { while (cursor.moveToNext()) add(cursor.getString(0)) }
    }

    fun conflict(id: String): JSONObject? = readableDatabase.rawQuery(
        "SELECT payload FROM conflicts WHERE id=?", arrayOf(id)
    ).use { if (it.moveToFirst()) JSONObject(it.getString(0)) else null }

    /** 选稿已在外层事务内核对。只收掉这处冲突和本次取代的待传项。 */
    @Synchronized
    internal fun clearSunsetConflict(target: String, obsolete: List<Pending> = emptyList()) {
        check(sunsetWrite != null)
        require(obsolete.all { it.target == target && it.kind in listOf("record", "reminder", "task", "delivery") })
        update { db ->
            db.delete("conflicts", "id=?", arrayOf(target))
            obsolete.forEach { operation ->
                db.delete("outbox", "id=? AND target=?", arrayOf(operation.id, target))
                db.delete("metadata", "key=?", arrayOf("pending_error:${operation.id}"))
            }
        }
    }

    private fun SQLiteDatabase.refreshRecordConflict(remote: JSONObject) {
        val id = remote.str("id")
        val previous = conflict(id) ?: return
        if (previous.str("conflict_kind") == "reminder" || previous.heldDeletion ||
            previous.optLong("version") > remote.optLong("version")) return
        update("conflicts", ContentValues().apply { put("payload", remote.toString()) }, "id=?", arrayOf(id))
    }

    @Synchronized
    fun applyReminderConflict(target: String, remote: JSONObject, draft: JSONObject?) = update { db ->
        val obsolete = pending().filter { it.target == target && it.kind in listOf("reminder", "task", "delivery") }
        obsolete.forEach {
            db.delete("outbox", "id=?", arrayOf(it.id))
            db.delete("metadata", "key=?", arrayOf("pending_error:${it.id}"))
        }
        val remaining = activePending().filter { it.target == target }
        db.store(mergeRemote(remote, record(target), remaining))
        if (draft != null) {
            db.insertWithOnConflict("conflicts", null, ContentValues().apply {
                put("id", target)
                put("payload", draft.toString())
            }, SQLiteDatabase.CONFLICT_REPLACE)
        } else if (conflict(target)?.str("conflict_kind") == "reminder") {
            db.delete("conflicts", "id=?", arrayOf(target))
        }
    }

    fun resolveConflict(id: String, keepLocal: Boolean) {
        if (conflict(id).heldDeletion) resolveDeletion(id, keepLocal) else resolveEdit(id, keepLocal)
    }

    private fun resolveEdit(id: String, keepLocal: Boolean) = update { db ->
        val remote = conflict(id) ?: return@update
        val local = record(id) ?: return@update
        db.delete("conflicts", "id=?", arrayOf(id))
        if (remote.str("conflict_kind") == "reminder") {
            if (!keepLocal || local.str("deleted_at").isNotEmpty()) return@update
            val action = remote.str("draft_action")
            val updated = local.copy().put("local_plan", uuid())
            when (action) {
                "rescheduled" -> {
                    val draftTime = remote.str("draft_remind_at")
                    val draftZone = remote.str("draft_timezone").ifBlank { local.str("timezone") }
                    if (draftTime.isBlank()) return@update
                    if (local.str("type") == Kind.task.name &&
                        local.str("reminder_state") in listOf("completed", "cancelled")) {
                        db.enqueue("task", id, json("status" to "open"), uuid())
                    }
                    val base = local.optLong("reminder_version")
                    db.enqueue("reminder", id, json(
                        "base_version" to base, "remind_at" to draftTime, "timezone" to draftZone
                    ), uuid())
                    updated.put("type", Kind.task.name).put("type_source", "user")
                        .put("reminder_state", "scheduled").put("remind_at", draftTime)
                        .put("timezone", draftZone).put("review_after", "")
                    db.store(updated)
                }
                "unscheduled" -> {
                    val base = local.optLong("reminder_version")
                    if (base > 0) db.enqueue("reminder", id, json("base_version" to base), uuid())
                    updated.put("reminder_state", "unscheduled").put("remind_at", "").put("review_after", "no-date")
                    db.store(updated)
                }
                "completed", "cancelled" -> {
                    if (local.str("type") != Kind.task.name) {
                        db.enqueue("record", id, json(
                            "base_version" to local.optLong("version"), "type" to Kind.task.name
                        ), uuid())
                    }
                    db.enqueue("task", id, json("status" to if (action == "completed") "done" else "dropped"), uuid())
                    updated.put("type", Kind.task.name).put("type_source", "user")
                        .put("reminder_state", action).put("remind_at", "").put("proposed_at", "")
                    db.store(updated)
                }
            }
            return@update
        }

        val targetOps = pending().filter { it.target == id }
        val firstFailedEdit = targetOps.indexOfFirst { it.kind == "record" && it.error.isNotBlank() }
        val edits = if (firstFailedEdit < 0) emptyList()
            else targetOps.drop(firstFailedEdit).filter { it.kind == "record" }
        val keep = keepLocal && remote.str("deleted_at").isEmpty() &&
            !(remote.str("reminder_state") == "completed" && local.active())
        val baseVersion = remote.optLong("version")
        val patches = if (keep) recordConflictPatches(edits, baseVersion) else emptyMap()
        for (edit in edits) {
            val patch = patches[edit.id]
            if (patch == null) {
                db.delete("outbox", "id=?", arrayOf(edit.id))
                db.delete("metadata", "key=?", arrayOf("pending_error:${edit.id}"))
            } else {
                val body = edit.payload.optJSONObject("body") ?: edit.payload
                if (edit.error.isNotBlank() || body.optLong("base_version") != baseVersion ||
                    body.length() != patch.length()) {
                    db.replaceRequest(edit, patch)
                }
                // Pull may already have replaced the failed edit in the displayed record.
                for (field in patch.keys()) {
                    if (field != "base_version") local.put(field, patch.get(field))
                }
                if (patch.has("title")) local.put("title_source", "user")
                if (patch.has("type")) local.put("type_source", "user")
            }
        }

        val blockedReminders = targetOps.filter { it.kind == "reminder" && it.error.isNotBlank() }
        blockedReminders.forEach { db.delete("outbox", "id=?", arrayOf(it.id)) }
        val selected = if (keep) local.put("version", baseVersion)
            else mergeRemote(remote, local, activePending().filter { it.target == id && it.kind == "item_flag" })
        db.store(selected)
        if (keep) blockedReminders.forEach { old ->
            val base = remote.optLong("reminder_version")
            val request = if (selected.active()) (old.payload.optJSONObject("body") ?: old.payload).copy()
                else JSONObject()
            db.enqueue("reminder", id, request.put("base_version", base), uuid())
        }
    }

    @Synchronized
    fun local(record: JSONObject) = update { it.store(record) }

    private fun SQLiteDatabase.meta(key: String, value: String) {
        val row = insertWithOnConflict("metadata", null, ContentValues().apply {
            put("key", key)
            put("value", value)
        }, SQLiteDatabase.CONFLICT_REPLACE)
        if (sunsetWrite != null) check(row != -1L) { "本机状态暂未保存。" }
    }

    fun get(key: String): String = readableDatabase.rawQuery(
        "SELECT value FROM metadata WHERE key=?", arrayOf(key)
    ).use { if (it.moveToFirst()) it.getString(0) else "" }

    @Synchronized
    fun set(key: String, value: String) = update { it.meta(key, value) }

    @Synchronized
    fun setAll(entries: Map<String, String>) = update { db ->
        entries.forEach { (key, value) -> db.meta(key, value) }
    }

    @Synchronized
    internal fun deleteMeta(key: String) = update { db ->
        db.delete("metadata", "key=?", arrayOf(key))
    }

    internal fun allMetadata(): Map<String, String> = readableDatabase.rawQuery(
        "SELECT key, value FROM metadata", null
    ).use { cursor ->
        buildMap {
            while (cursor.moveToNext()) put(cursor.getString(0), cursor.getString(1))
        }
    }

    internal fun allDelivered(): List<Pair<String, String>> = readableDatabase.rawQuery(
        "SELECT id, revision FROM delivered", null
    ).use { cursor ->
        buildList {
            while (cursor.moveToNext()) add(cursor.getString(0) to cursor.getString(1))
        }
    }

    @Synchronized
    internal fun importUserData(
        records: List<JSONObject>,
        pending: List<Pending>,
        conflicts: Map<String, JSONObject>,
        delivered: List<Pair<String, String>>,
        metadata: Map<String, String>,
        sourceQuickDraft: QuickDraft?,
    ): ImportedCounts {
        var recordsImported = 0
        var pendingImported = 0
        var draftMigrated = false
        update { db ->
            for (item in records) {
                val id = item.str("id")
                if (id.isBlank() || record(id) != null) continue
                db.store(item)
                recordsImported++
            }
            val existingOutbox = pending().mapTo(hashSetOf()) { it.id }
            for (op in pending) {
                if (op.id in existingOutbox) continue
                val row = db.insertWithOnConflict("outbox", null, ContentValues().apply {
                    put("id", op.id)
                    put("target", op.target)
                    put("kind", op.kind)
                    put("payload", op.payload.toString())
                    put("error", op.error)
                }, SQLiteDatabase.CONFLICT_IGNORE)
                if (row != -1L) {
                    existingOutbox.add(op.id)
                    pendingImported++
                }
            }
            for ((id, payload) in conflicts) {
                if (conflict(id) != null) continue
                db.insertWithOnConflict("conflicts", null, ContentValues().apply {
                    put("id", id)
                    put("payload", payload.toString())
                }, SQLiteDatabase.CONFLICT_IGNORE)
            }
            for ((id, rev) in delivered) {
                db.insertWithOnConflict("delivered", null, ContentValues().apply {
                    put("id", id)
                    put("revision", rev)
                }, SQLiteDatabase.CONFLICT_IGNORE)
            }
            for ((key, value) in metadata) {
                if (get(key).isBlank() && value.isNotBlank()) db.meta(key, value)
            }
            if (sourceQuickDraft != null && sourceQuickDraft != QuickDraft(generation = sourceQuickDraft.generation)) {
                val currentDraft = quickDraft()
                val targetEmpty = currentDraft == QuickDraft(generation = currentDraft.generation)
                if (targetEmpty) {
                    db.meta("quick_draft", sourceQuickDraft.copy(generation = currentDraft.generation + 1).encode())
                    draftMigrated = true
                } else if (get("sunset_recovered:migrated_default").isBlank()) {
                    db.meta(
                        "sunset_recovered:migrated_default",
                        json("id" to "migrated_default", "draft" to sourceQuickDraft.encode()).toString(),
                    )
                    draftMigrated = true
                }
            }
            db.meta("migration_from_default", "committed")
        }
        return ImportedCounts(recordsImported, pendingImported, draftMigrated)
    }

    @Synchronized
    internal fun clearMigratedUserData() = update { db ->
        db.delete("records", null, null)
        db.delete("outbox", null, null)
        db.delete("conflicts", null, null)
        db.delete("delivered", null, null)
        db.execSQL(
            "DELETE FROM metadata WHERE key IN ('quick_draft','capture_draft','capture_text','capture_audio','recent_searches','tide_seen_relations','alarms','sync_error') " +
                "OR key LIKE 'reply_draft:%' OR key LIKE 'local_message:%' OR key LIKE 'message:%' " +
                "OR key LIKE 'memory_editor:%' OR key LIKE 'review_snooze:%' OR key LIKE 'upload_hold:%' " +
                "OR key LIKE 'sunset_capture:%' OR key LIKE 'sunset_recovered:%' OR key LIKE 'sunset_task_undo:%' " +
                "OR key LIKE 'sunset_recorded:%' OR key LIKE 'sunset_ask_draft:%' OR key LIKE 'sunset_ask_scope:%' " +
                "OR key LIKE 'sunset_ask_scope_of:%' OR key LIKE 'pending_error:%' OR key LIKE 'alarm:%' " +
                "OR key LIKE 'snapshot:%' OR key LIKE 'question:%' OR key LIKE 'knowledge_draft:%' OR key LIKE 'redirect:%'"
        )
    }

    @Synchronized
    internal fun quickDraft(): QuickDraft {
        val saved = get("quick_draft")
        if (saved.isNotBlank()) return QuickDraft.decode(saved)
        // 旧收录页的草稿存在 capture_draft，更早的版本存在 capture_text。带录音的草稿不动。
        val old = get("capture_draft").takeIf(String::isNotBlank)?.let(::JSONObject)
        val legacyText = old?.str("text") ?: get("capture_text")
        val hasVoice = get("capture_audio").isNotBlank() ||
            old != null && (old.str("audio") + old.str("recording")).isNotBlank()
        if (legacyText.isEmpty() || hasVoice) return QuickDraft()
        val draft = QuickDraft(text = legacyText)
        update { db ->
            db.meta("quick_draft", draft.encode())
            db.delete("metadata", "key IN (?,?)", arrayOf("capture_draft", "capture_text"))
        }
        return draft
    }

    // Draft edits must not invalidate all record lists on every keystroke.
    @Synchronized
    internal fun saveQuickDraft(draft: QuickDraft) {
        writableDatabase.meta("quick_draft", draft.encode())
    }

    @Synchronized
    internal fun submitQuickDraft(draft: QuickDraft, canThink: Boolean = true): Pair<String, Boolean> {
        lateinit var result: Pair<String, Boolean>
        update { db ->
            result = capture(draft.record(canThink))
            db.meta("quick_draft", QuickDraft().encode())
        }
        return result
    }

    /** 存一条只有录音的记录，首页和桌面小组件共用。未选类型时传 null，交给服务端转写识别。 */
    internal fun captureVoice(
        audioId: String,
        duration: Long,
        kind: Kind?,
        think: Boolean,
        contextItemId: String = ""
    ): Pair<String, Boolean> =
        capture(
            Capture.record("", "", audioId, think, kind)
                .put("voice_duration", duration)
                .apply { if (contextItemId.isNotBlank()) put("capture_context_item_id", contextItemId) }
        )

    /** 持久拒绝第一期提醒建议，不调用取消已生效提醒接口。 */
    @Synchronized
    internal fun dismissTaskCandidate(itemId: String): Boolean {
        val current = record(itemId) ?: return false
        val proposedAt = current.str("proposed_at")
        val transcript = current.str("body_text").ifBlank { current.str("transcript") }.trim().take(60)
        val key = if (proposedAt.isNotBlank()) "$transcript|$proposedAt" else current.str("dismissed_candidate_key")
        val updated = current.copy().apply {
            put("proposed_at", "")
            put("proposed_note", "")
            put("dismissed_candidate_key", key)
            if (str("reminder_state") == "proposed") put("reminder_state", "unscheduled")
        }
        action("candidate_dismiss", itemId, json("candidate_key" to key.ifBlank { null }), updated)
        return true
    }

    /** 排队执行第二期语音建议操作（选择目标 / 应用 / 拒绝）。绝不提前假装成功，等待服务器回执。 */
    @Synchronized
    internal fun queueVoiceProposal(
        kind: String,
        sourceItemId: String,
        proposalId: String,
        body: JSONObject,
        pendingAction: String
    ): String {
        val current = record(sourceItemId)
        val updated = current?.copy()?.apply {
            val arr = JSONArray()
            objects("voice_proposals").forEach { p ->
                if (p.str("id") == proposalId) {
                    val np = p.copy()
                    np.put("local_pending_action", pendingAction)
                    arr.put(np)
                } else arr.put(p)
            }
            put("voice_proposals", arr)
        }
        val payload = body.copy().apply { put("_proposal_id", proposalId) }
        return action(kind, sourceItemId, payload, updated)
    }

    /** 服务端返回 200 时用权威 proposal 与 target 覆盖本地状态。 */
    @Synchronized
    internal fun applyVoiceProposalResponse(
        op: Pending,
        proposal: JSONObject,
        target: JSONObject? = null
    ) = update { db ->
        db.delete("outbox", "id=?", arrayOf(op.id))
        val pid = proposal.str("id")
        val current = record(op.target)
        if (current != null) {
            val updated = current.copy().apply {
                val arr = JSONArray()
                var replaced = false
                objects("voice_proposals").forEach { p ->
                    if (p.str("id") == pid) {
                        arr.put(proposal.copy().apply { remove("local_pending_action") })
                        replaced = true
                    } else arr.put(p)
                }
                if (!replaced) arr.put(proposal.copy().apply { remove("local_pending_action") })
                put("voice_proposals", arr)
            }
            db.store(updated)
        }
        if (target != null) db.store(target)
    }

    /** 服务端返回 409 时清理过期意图，并恢复最新 proposal 与 target 供用户重新核对。 */
    @Synchronized
    internal fun applyVoiceProposalConflict(
        op: Pending,
        proposalId: String,
        refreshedProposal: JSONObject?,
        refreshedTarget: JSONObject?,
        message: String
    ) = update { db ->
        db.delete("outbox", "id=?", arrayOf(op.id))
        val current = record(op.target)
        if (current != null) {
            val updated = current.copy().apply {
                val arr = JSONArray()
                objects("voice_proposals").forEach { p ->
                    if (p.str("id") == proposalId) {
                        val np = (refreshedProposal ?: p).copy().apply {
                            remove("local_pending_action")
                            if (str("reason").isBlank() && message.isNotBlank()) put("reason", message)
                        }
                        arr.put(np)
                    } else arr.put(p)
                }
                put("voice_proposals", arr)
            }
            db.store(updated)
        }
        if (refreshedTarget != null) db.store(refreshedTarget)
    }

    @Synchronized
    fun delivered(id: String, revision: String): Boolean = readableDatabase.rawQuery(
        "SELECT 1 FROM delivered WHERE id=? AND revision=?", arrayOf(id, revision)
    ).use { it.moveToFirst() }

    @Synchronized
    fun markDelivered(id: String, revision: String) = update { db ->
        db.insertWithOnConflict("delivered", null, ContentValues().apply {
            put("id", id)
            put("revision", revision)
        }, SQLiteDatabase.CONFLICT_REPLACE)
    }

    fun audio(id: String): File {
        require(runCatching { java.util.UUID.fromString(id).toString() == id }.getOrDefault(false))
        val dir = layout.audioDir.apply { mkdirs() }
        return File(dir, "$id.m4a")
    }

    fun attachment(id: String): File {
        require(runCatching { java.util.UUID.fromString(id).toString() == id }.getOrDefault(false))
        val dir = layout.attachmentsDir.apply { mkdirs() }
        return File(dir, id)
    }

    fun thumbnail(id: String): File {
        require(runCatching { java.util.UUID.fromString(id).toString() == id }.getOrDefault(false))
        val dir = layout.thumbnailsDir.apply { mkdirs() }
        return File(dir, "$id.jpg")
    }

    fun attachmentFile(id: String): File {
        val general = attachment(id)
        if (general.isFile) return general
        return audio(id)
    }

    internal fun asSpaceData(): SpaceData = object : SpaceData {
        override val space: AccountSpace get() = this@Store.space
        override fun records(): List<JSONObject> = this@Store.records()
        override fun record(id: String): JSONObject? = this@Store.record(id)
        override fun pending(): List<Pending> = this@Store.pending()
        override fun activePending(): List<Pending> = this@Store.activePending()
        override fun conflict(id: String): JSONObject? = this@Store.conflict(id)
        override fun conflictIds(): Set<String> = this@Store.conflictIds()
        override fun get(key: String): String = this@Store.get(key)
        override fun set(key: String, value: String) = this@Store.set(key, value)
        override fun setAll(entries: Map<String, String>) = this@Store.setAll(entries)
        override fun deleteMeta(key: String) = this@Store.deleteMeta(key)
        override fun allMetadata(): Map<String, String> = this@Store.allMetadata()
        override fun allDelivered(): List<Pair<String, String>> = this@Store.allDelivered()
        override fun <T> atomicRead(block: () -> T): T = this@Store.atomicRead(block)
        override fun uploadHeld(id: String): Boolean = this@Store.uploadHeld(id)
        override fun local(record: JSONObject) = this@Store.local(record)
        override fun action(kind: String, target: String, payload: JSONObject, local: JSONObject?): String =
            this@Store.action(kind, target, payload, local)
        override fun freeze(op: Pending, request: JSONObject) = this@Store.freeze(op, request)
        override fun failure(op: Pending, message: String, conflict: JSONObject?) =
            this@Store.failure(op, message, conflict)
        override fun acknowledge(
            op: Pending,
            remote: JSONObject?,
            mergedFrom: String,
            sentVersion: Long,
            patchedFields: Set<String>,
        ) = this@Store.acknowledge(op, remote, mergedFrom, sentVersion, patchedFields)
        override fun acknowledgeReminder(op: Pending, remote: JSONObject, sentVersion: Long) =
            this@Store.acknowledgeReminder(op, remote, sentVersion)
        override fun remoteDeleted(id: String) = this@Store.remoteDeleted(id)
        override fun pull(changes: List<JSONObject>, cursor: String) = this@Store.pull(changes, cursor)
        override fun resetCursor() = this@Store.resetCursor()
        override fun applyReminderConflict(target: String, remote: JSONObject, draft: JSONObject?) =
            this@Store.applyReminderConflict(target, remote, draft)
        override fun applyVoiceProposalResponse(op: Pending, proposal: JSONObject, target: JSONObject?) =
            this@Store.applyVoiceProposalResponse(op, proposal, target)
        override fun applyVoiceProposalConflict(
            op: Pending,
            proposalId: String,
            refreshedProposal: JSONObject?,
            refreshedTarget: JSONObject?,
            message: String,
        ) = this@Store.applyVoiceProposalConflict(op, proposalId, refreshedProposal, refreshedTarget, message)
        override fun delivered(id: String, revision: String): Boolean = this@Store.delivered(id, revision)
        override fun markDelivered(id: String, revision: String) = this@Store.markDelivered(id, revision)
        override fun notifyConfirmed(operationId: String) { this@Store.confirmed.tryEmit(operationId) }
        override fun quickDraft(): QuickDraft = this@Store.quickDraft()
        override fun saveQuickDraft(draft: QuickDraft) = this@Store.saveQuickDraft(draft)
        override fun audio(id: String): File = this@Store.audio(id)
        override fun attachment(id: String): File = this@Store.attachment(id)
        override fun thumbnail(id: String): File = this@Store.thumbnail(id)
        override fun attachmentFile(id: String): File = this@Store.attachmentFile(id)
        override fun importUserData(
            records: List<JSONObject>,
            pending: List<Pending>,
            conflicts: Map<String, JSONObject>,
            delivered: List<Pair<String, String>>,
            metadata: Map<String, String>,
            sourceQuickDraft: QuickDraft?,
        ): ImportedCounts = this@Store.importUserData(records, pending, conflicts, delivered, metadata, sourceQuickDraft)
        override fun clearMigratedUserData() = this@Store.clearMigratedUserData()
    }

    companion object {
        private val instances = HashMap<AccountSpace, Store>()

        @Volatile
        internal var activeSpaceResolver: (Context) -> AccountSpace = { context ->
            ActiveSpacePointer.of(context).read()
        }

        fun of(context: Context): Store = of(context, activeSpaceResolver(context))

        fun of(context: Context, space: AccountSpace): Store = synchronized(this) {
            instances[space] ?: run {
                val app = context.applicationContext ?: context
                if (space == AccountSpace.Default) OldNames.moveDatabase(app)
                Store(app, space, SpaceLayout.of(app, space)).also { instances[space] = it }
            }
        }

        internal fun closeAndRemove(space: AccountSpace) = synchronized(this) {
            instances.remove(space)?.runCatching { close() }
        }
    }
}
