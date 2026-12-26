package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.temporal.ChronoUnit

internal enum class TaskChange(val state: String) {
    Complete("completed"), Drop("cancelled"), Reopen("unscheduled"), NoReminder("unscheduled"),
    Confirm("scheduled"), Reschedule("scheduled")
}

internal data class TaskUndo(val id: String, val plan: String)

private val taskFields = listOf("reminder_state", "remind_at", "timezone", "proposed_at",
    "proposed_timezone", "proposed_note", "review_after")

internal data class TaskMutation(
    val next: JSONObject,
    val opKind: String,
    val opBody: JSONObject,
    val undoPayload: String?,
    val undo: TaskUndo,
)

internal data class TaskRestorePlan(
    val restored: JSONObject,
    val operations: List<Pair<String, JSONObject>>,
)

/** 纯函数计算待办状态变更后的记录、待传操作与撤销快照，供 [Store.persistTask] 与单测共用。 */
internal fun buildTaskChange(
    current: JSONObject,
    change: TaskChange,
    time: String = "",
    zone: String = "",
    allowUndo: Boolean = true,
    now: Instant = Instant.now(),
): TaskMutation {
    val id = current.str("id")
    check(current.str("type") == "task" && current.str("deleted_at").isBlank()) { "这件事已经不在了。" }
    check(current.openTask() == (change != TaskChange.Reopen)) { "这件事的状态已经变了。" }
    val at = if (change.state == "scheduled") futureTime(time, now) else ""
    val plan = uuid()
    val history = current.copy().optJSONArray("reminder_history") ?: JSONArray()
    val historyAction = when (change) {
        TaskChange.Confirm -> "confirmed"
        TaskChange.Reschedule -> "rescheduled"
        else -> change.state
    }
    history.put(json("action" to historyAction, "remind_at" to at.ifBlank { current.str("remind_at") }, "at" to now.toString()))
    val next = current.copy().put("local_plan", plan).put("reminder_state", change.state)
        .put("reminder_history", history).put("remind_at", at)
        .put("proposed_at", "").put("proposed_timezone", "").put("proposed_note", "")
        .put("review_after", if (change.state == "unscheduled") "no-date" else "")
    val (opKind, opBody) = when (change) {
        TaskChange.Confirm, TaskChange.Reschedule -> {
            next.put("timezone", zone.ifBlank { recordZone(current).id })
            "reminder" to json(
                "base_version" to current.optLong("reminder_version"),
                "remind_at" to at,
                "timezone" to next.str("timezone"),
            )
        }
        TaskChange.NoReminder -> "reminder" to json("base_version" to current.optLong("reminder_version"))
        TaskChange.Reopen -> "task" to json("status" to "open")
        TaskChange.Complete, TaskChange.Drop ->
            "task" to json("status" to if (change == TaskChange.Complete) "done" else "dropped")
    }
    val undoPayload = if (allowUndo) {
        val before = JSONObject().apply {
            taskFields.forEach { put(it, current.opt(it)) }
            if (current.has("reminder_history")) put("reminder_history", current.opt("reminder_history"))
        }
        json("before" to before, "plan" to plan, "state" to change.state, "time" to at).toString()
    } else null
    return TaskMutation(next, opKind, opBody, undoPayload, TaskUndo(id, plan))
}

/** 纯函数计算待办撤销后的恢复记录与待传操作，供 [Store.restoreTask] 与单测共用。撤销不是重新选时间，原提醒时间已过也原样恢复。 */
internal fun buildTaskRestore(
    current: JSONObject,
    undoRaw: String,
    expected: TaskUndo? = null,
): TaskRestorePlan {
    val id = current.str("id")
    check(current.str("type") == "task" && current.str("deleted_at").isBlank())
    val undo = undoRaw.takeIf(String::isNotBlank)?.let(::JSONObject)
    check(undo != null && undo.str("plan") == current.str("local_plan") &&
        (expected == null || expected == TaskUndo(id, undo.str("plan"))) &&
        undo.str("state") == current.str("reminder_state") &&
        instantOf(undo.str("time")) == instantOf(current.str("remind_at"))) { "这件事已经改过了。" }
    val before = undo.getJSONObject("before")
    val at = if (before.str("reminder_state") == "scheduled") restoreTime(before.str("remind_at")) else ""
    val restored = current.copy().put("local_plan", uuid())
    taskFields.forEach { field -> if (before.has(field)) restored.put(field, before.opt(field)) else restored.remove(field) }
    if (before.has("reminder_history")) restored.put("reminder_history", before.opt("reminder_history"))
    else restored.remove("reminder_history")

    val ops = mutableListOf<Pair<String, JSONObject>>()
    // 服务端重新打开只恢复待办；原来的安排需要另排一条，等重新打开返回后取新版本。
    if (!current.openTask() && restored.openTask()) {
        ops += "task" to json("status" to "open")
    }
    when (before.str("reminder_state")) {
        "scheduled" -> ops += "reminder" to json(
            "base_version" to 0,
            "remind_at" to at,
            "timezone" to recordZone(restored).id,
        )
        "completed", "cancelled" -> ops += "task" to json(
            "status" to if (before.str("reminder_state") == "completed") "done" else "dropped",
        )
        else -> if (current.active()) ops += "reminder" to json("base_version" to 0)
    }
    return TaskRestorePlan(restored, ops)
}

/** 可放入收录事务。此处只写本机记录和待传项。 */
internal fun Store.persistTask(id: String, change: TaskChange, time: String = "", zone: String = "",
                               allowUndo: Boolean = true): TaskUndo {
    val current = checkNotNull(record(id)?.takeIf { it.str("type") == "task" && it.str("deleted_at").isBlank() }) {
        "这件事已经不在了。"
    }
    val mutation = buildTaskChange(current, change, time, zone, allowUndo)
    sunsetTaskOperation(mutation.opKind, id, mutation.opBody, mutation.next)
    if (mutation.undoPayload != null) set("sunset_task_undo:$id", mutation.undoPayload)
    return mutation.undo
}

internal fun Store.restoreTask(id: String, expected: TaskUndo? = null) {
    val current = checkNotNull(record(id)?.takeIf { it.str("type") == "task" && it.str("deleted_at").isBlank() })
    val key = "sunset_task_undo:$id"
    val plan = buildTaskRestore(current, get(key), expected)
    if (plan.operations.isEmpty()) {
        local(plan.restored)
    } else {
        plan.operations.forEach { (kind, body) -> sunsetTaskOperation(kind, id, body, plan.restored) }
    }
    set(key, "")
}

private fun futureTime(value: String, now: Instant = Instant.now()): String {
    val at = instantOf(value)?.truncatedTo(ChronoUnit.SECONDS)
    require(at != null && at.isAfter(now)) { "这个时间已经过去了，请重新选一个时间。" }
    return at.toString()
}

private fun restoreTime(value: String): String {
    val at = instantOf(value)?.truncatedTo(ChronoUnit.SECONDS)
    require(at != null) { "原来的提醒时间读不出来。" }
    return at.toString()
}

internal data class KeptRecording(val id: String, val durationMs: Long, val route: String) {
    fun encode() = json("audio" to id, "duration" to durationMs, "route" to route)
}

/** 只登记已经封装完成的文件。数据库写失败时仍能找回。 */
internal class SunsetRecordings(context: android.content.Context, private val store: Store) {
    private val prefs = context.getSharedPreferences("sunset", android.content.Context.MODE_PRIVATE)

    fun remember(id: String, duration: Long, route: String) {
        require(store.audio(id).let { it.isFile && it.length() > 0 })
        val entry = KeptRecording(id, duration, route)
        val key = "voice:$id"
        if (!prefs.contains(key)) check(prefs.edit().putString(key, entry.encode().toString()).commit())
    }

    fun pending(): List<KeptRecording> {
        return prefs.all.asSequence().filter { (key, _) -> key.startsWith("voice:") || key == "lost_voice" }
            .mapNotNull { (key, value) ->
                val item = runCatching { JSONObject(value as String) }.getOrNull() ?: return@mapNotNull null
                val id = item.str("audio")
                val file = runCatching { store.audio(id) }.getOrNull()
                if (file == null || !file.isFile || file.length() == 0L ||
                    store.get("sunset_recorded:$id").isNotEmpty() || store.get("sunset_capture:$id").isNotEmpty()) {
                    prefs.edit().remove(key).apply()
                    null
                } else KeptRecording(id, item.optLong("duration"), item.str("route"))
            }.distinctBy { it.id }.sortedBy { store.audio(it.id).lastModified() }.toList()
    }

    fun forget(id: String) {
        val edit = prefs.edit().remove("voice:$id")
        val old = runCatching { JSONObject(prefs.getString("lost_voice", "").orEmpty()) }.getOrNull()
        if (old?.str("audio") == id) edit.remove("lost_voice")
        edit.apply()
    }
}

internal fun Store.undoSunsetCapture(
    token: CaptureUndo, live: QuickDraft, checkActive: () -> Unit = {}
): CaptureRestored {
    val key = "sunset_capture:${token.id}"
    val raw = get(key)
    val saved = raw.takeIf(String::isNotBlank)?.let(::JSONObject)
    check(saved != null && !saved.optBoolean("merged") && !saved.optBoolean("undone") &&
        saved.str("target") == token.id && saved.str("undo") == token.operation) { "这次收录已经处理过了。" }
    val audio = saved.str("audio")
    var copied: java.io.File? = null
    try {
        val audioAttachment = if (audio.isBlank()) null else {
            val id = uuid()
            val file = attachment(id).also { copied = it }
            audio(audio).copyTo(file)
            java.io.RandomAccessFile(file, "rw").use { it.fd.sync() }
            DraftAttachment(id = id, kind = "audio", filename = "$id.m4a", mimeType = "audio/mp4",
                byteSize = file.length(), sha256 = MediaImport.sha256(file), durationMs = saved.optLong("duration"))
        }
        return sunsetTransaction(checkActive) {
            check(get(key) == raw && deleteSunsetItem(token.id)) { "这次收录已经处理过了。" }
            val original = saved.str("draft").takeIf(String::isNotEmpty)?.let(QuickDraft::decode)
            val recovered = when {
                audioAttachment == null -> original
                original == null -> QuickDraft(attachments = listOf(audioAttachment))
                else -> original.copy(text = "", attachments = listOf(audioAttachment))
            }
            val previous = quickDraft()
            val empty = live == QuickDraft(generation = live.generation) && live == previous
            val wasCleared = !saved.isNull("next_generation")
            val restored = when {
                recovered == null -> CaptureRestored.Deleted
                empty && (!wasCleared || previous.generation == saved.optLong("next_generation")) -> {
                    check(saveSunsetDraft(recovered.copy(generation = previous.generation + 1), previous.generation))
                    CaptureRestored.Draft
                }
                else -> {
                    set("sunset_recovered:${token.id}", json("id" to token.id, "draft" to recovered.encode()).toString())
                    CaptureRestored.SavedForLater
                }
            }
            set(key, saved.put("undone", true).toString())
            restored
        }
    } catch (failure: Exception) {
        copied?.delete()
        throw failure
    }
}

internal fun Store.restoreSunsetRecovery(
    id: String, live: QuickDraft, checkActive: () -> Unit = {}
): CaptureRestored = sunsetTransaction(checkActive) {
    val key = "sunset_recovered:$id"
    val input = get(key).takeIf(String::isNotBlank)?.let(::JSONObject)
        ?.str("draft")?.takeIf(String::isNotBlank)?.let(QuickDraft::decode)
    check(input != null && live == QuickDraft(generation = live.generation) && live == quickDraft()) { "请先收下手里的草稿。" }
    check(saveSunsetDraft(input.copy(generation = live.generation + 1), live.generation))
    set(key, json("id" to id).toString())
    CaptureRestored.Draft
}

internal fun Store.sunsetRecoveredDrafts(): Map<String, QuickDraft> =
    readPrefix("sunset_recovered:").filter { it.str("draft").isNotEmpty() }
        .associate { it.str("id") to QuickDraft.decode(it.str("draft")) }
