package app.fubiao.mobile

import app.fubiao.mobile.sunset.PassAsk
import app.fubiao.mobile.sunset.RephraseAsk
import app.fubiao.mobile.sunset.TalkDraft
import app.fubiao.mobile.sunset.talkDraftKey
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** 别处删掉了这一页，本机还有没传的话，等用户选。存在 conflicts 表里。 */
internal const val DeletedConflict = "deleted"

/** 只有附件或只剩标题、备注时，保留本机版本用的正文。和 iOS 同一句。 */
internal const val DeletedFallbackBody = "别处删掉的记录"

internal val JSONObject?.heldDeletion: Boolean get() = this?.str("conflict_kind") == DeletedConflict

/** 编辑页里还没按保存的字。 */
internal data class EditDraft(val key: String, val field: String, val value: String)

/** 从编辑页的草稿存储里挑出用户改过、还没保存的正文、标题和备注。 */
internal fun unsavedEdits(id: String, stored: Map<String, *>): List<EditDraft> =
    stored.entries.mapNotNull { (key, value) ->
        if (value !is String || !(key.startsWith("edit:$id:") || key.startsWith("manual:$id:"))) return@mapNotNull null
        val field = key.substringAfterLast(':')
        val scope = key.removeSuffix(field)
        if (scope.endsWith(":base:") || field !in listOf("title", "body_text", "note", "text")) return@mapNotNull null
        if (stored["${scope}base:$field"] == value) null else EditDraft(key, field, value)
    }

/** 「放进知识库」页改过、服务器上还没有的话。没动过原文的、服务器草稿里已经一样的不算。 */
internal fun Store.unsentKnowledge(id: String): List<String> =
    readableDatabase.query("metadata", arrayOf("value"), "key LIKE ?", arrayOf("memory_editor:$id:%"), null, null, "key")
        .use { cursor -> buildList { while (cursor.moveToNext()) add(cursor.getString(0)) } }
        .mapNotNull { value ->
            val saved = runCatching { JSONObject(value) }.getOrNull() ?: return@mapNotNull null
            val text = saved.str("text").trim()
            text.takeIf {
                it.isNotEmpty() && saved.optBoolean("edited", true) &&
                    cached(this, "knowledge_draft:${saved.str("id")}").str("text").trim() != it
            }
        }.distinct()

/**
 * 本机还有没有只在这台手机上的话。只为收下、整理类操作（收藏、归档、完成、重新处理……）不算。
 * 本机自己也删了的，没什么可选。[merged] 是并进了另一页：收下那一步服务器早已有了。
 */
internal fun holdsUnsentContent(ops: List<Pending>, drafted: Boolean, merged: Boolean = false): Boolean {
    if (ops.any { it.kind == "delete" }) return false
    return drafted || ops.any { op ->
        val body = op.payload.optJSONObject("body") ?: op.payload
        when (op.kind) {
            "create", "duplicate" -> !merged
            "message" -> body.str("text") !in Asks || !body.optJSONArray("attachments").isEmptyOrNull()
            "manual" -> true
            "record" -> listOf("title", "body_text", "note").any(body::has)
            "reminder" -> body.str("remind_at").isNotBlank()
            else -> false
        }
    }
}

/** 「先不答」「换个问法」是按钮发的，不是用户打的话。 */
private val Asks = setOf(PassAsk, RephraseAsk)

private fun JSONArray?.isEmptyOrNull() = this == null || length() == 0

/** 保留本机版本时，旧编号的附件换成由新编号推出来的新编号；重做一次得到同一个。 */
internal fun keptFileId(copyId: String, oldId: String): String =
    UUID.nameUUIDFromBytes("$copyId:$oldId".toByteArray()).toString()

/** 冲突页要摆出来给用户看的内容。 */
internal data class HeldContent(
    val words: String,
    /** 记录上的附件里，这台手机有原件、保留时能带过去的。 */
    val files: List<String>,
    /** 这台手机上没有原件，保留后带不过去的。 */
    val missing: List<String>,
    val unsent: String,
    val knowledge: String,
    val unsentFiles: List<String>,
    val editing: Boolean,
)

/** 保留本机版本的结果。[missing] 是没带过去的附件名。 */
data class KeptCopy(val id: String, val missing: List<String>)

/** 旧编号上只在这台手机的全部内容。冲突页和两个选择读的是同一份。 */
private class Held(
    val record: JSONObject,
    /** 带到新记录上的标题：用户自己起的，或同步过、用户一直看着的那个。 */
    val title: String,
    /** 改了还没传的标题，冲突页要摆出来。 */
    val editedTitle: String,
    val body: String,
    val notes: List<String>,
    /** 记录上的附件（含录音），带这台手机上的原件。 */
    val files: List<Pair<JSONObject, File?>>,
    val unsent: List<String>,
    val knowledge: List<String>,
    val sentFiles: List<DraftAttachment>,
    val typedFiles: List<DraftAttachment>,
    val edits: List<EditDraft>,
)

private fun Store.original(id: String): File? =
    runCatching { attachmentFile(id) }.getOrNull()?.takeIf { it.isFile && it.length() > 0L }

private fun recordFiles(record: JSONObject): List<JSONObject> {
    val audio = record.str("audio_id")
    val listed = record.objects("attachments").filter { it.str("id").isNotBlank() }
    return if (audio.isBlank() || listed.any { it.str("id") == audio }) listed
    else listOf(json("id" to audio, "kind" to "audio", "filename" to "录音", "mime_type" to "audio/mp4")) + listed
}

private fun Store.held(id: String): Held? {
    val record = record(id) ?: return null
    val ops = pending().filter { it.target == id }
    fun bodies(vararg kinds: String) = ops.filter { it.kind in kinds }.map { it.payload.optJSONObject("body") ?: it.payload }
    val patches = bodies("record")

    var body = if (patches.any { it.has("body_text") }) record.str("body_text")
        else record.str("body_text").ifBlank { record.str("original_text") }.ifBlank { record.str("transcript") }
    val supplement = bodies("manual").lastOrNull()?.str("text").orEmpty()
    if (supplement.isNotBlank() && supplement !in body) {
        body = listOf(body, supplement).filter(String::isNotBlank).joinToString("\n\n")
    }
    val notes = (record.objects("capture_notes").map { it.str("text") } +
        record.objects("local_capture_notes").map { it.str("text") } +
        ops.filter { it.kind == "duplicate" }.map {
            it.payload.optJSONObject("body")?.str("text") ?: it.payload.str("original_text")
        }).distinct().filter { it.isNotBlank() && it != body }

    val messages = bodies("message")
    val draft = TalkDraft.read(this, id)
    return Held(
        record = record,
        title = record.str("title").takeIf { record.str("title_source") == "user" || record.optLong("version") > 0 }.orEmpty(),
        editedTitle = if (patches.any { it.has("title") }) record.str("title") else "",
        body = body,
        notes = (listOf(record.str("note")) + notes).filter(String::isNotBlank),
        files = recordFiles(record).map { it to original(it.str("id")) },
        unsent = (messages.map { it.str("text") } + draft.text).filter { it.isNotBlank() && it !in Asks },
        knowledge = unsentKnowledge(id),
        sentFiles = messages.flatMap { DraftAttachment.decodeList(it.optJSONArray("attachments")) },
        typedFiles = draft.files,
        edits = unsavedEdits(id, editDrafts().all),
    )
}

/** 冲突页的内容；不是「别处删掉」的冲突返回空。 */
internal fun Store.heldContent(id: String): HeldContent? = atomicRead {
    if (!conflict(id).heldDeletion) return@atomicRead null
    val held = held(id) ?: return@atomicRead null
    val talk = held.sentFiles + held.typedFiles
    HeldContent(
        words = (listOf(held.editedTitle, held.body) + held.notes + held.edits.map { it.value })
            .filter(String::isNotBlank).distinct().joinToString("\n\n"),
        files = held.files.filter { it.second != null }.map { it.first.name() },
        missing = held.files.filter { it.second == null }.map { it.first.name() } +
            talk.filter { original(it.id) == null }.map { it.filename },
        unsent = held.unsent.joinToString("\n\n"),
        knowledge = held.knowledge.joinToString("\n\n"),
        unsentFiles = talk.filter { original(it.id) != null }.map { it.filename },
        editing = held.edits.isNotEmpty(),
    )
}

private fun JSONObject.name() = str("filename").ifBlank { str("kind") }

/**
 * 处理「别处删掉了这一页」。[keep] 为真时用新编号另建一条记录，只传一次；旧编号不再写入。
 * 处理过了再调用什么也不做，返回空。
 */
internal fun Store.resolveDeletion(id: String, keep: Boolean): KeptCopy? {
    synchronized(this) {
        return resolveHeld(id, keep)
    }
}

private fun Store.resolveHeld(id: String, keep: Boolean): KeptCopy? {
    val conflict = conflict(id)?.takeIf { it.heldDeletion } ?: return null
    val held = held(id)
    if (held == null || !keep) {
        val leftovers = sunsetTransaction { forget(id, held) }
        leftovers()
        return null
    }
    val copy = conflict.str("copy_id")
    // 原件先复制到新编号名下。新编号是推出来的，中途被杀掉重做一遍不会多出文件。
    fun carry(old: String, audio: Boolean = false): String? {
        val source = original(old) ?: return null
        val kept = keptFileId(copy, old)
        val target = if (audio) audio(kept) else attachment(kept)
        if (!target.isFile || target.length() != source.length()) source.copyTo(target, overwrite = true)
        val thumbnail = thumbnail(old)
        if (thumbnail.isFile) thumbnail.copyTo(thumbnail(kept), overwrite = true)
        return kept
    }
    val record = held.record
    val audio = record.str("audio_id")
    val audioCopy = audio.takeIf(String::isNotBlank)?.let { carry(it, audio = true) }
    val missing = mutableListOf<String>()
    val attachments = JSONArray()
    held.files.forEach { (entry, _) ->
        val old = entry.str("id")
        val kept = if (old == audio) audioCopy else carry(old)
        if (kept == null) missing.add(entry.name())
        else if (record.objects("attachments").any { it.str("id") == old }) {
            attachments.put(entry.copy().put("id", kept).put("state", "pending"))
        }
    }
    val talk = (held.sentFiles + held.typedFiles).mapNotNull { file ->
        val kept = carry(file.id)
        if (kept == null) missing.add(file.filename)
        kept?.let { file.copy(id = it) }
    }

    val prefs = editDrafts()
    // 按键名排序：带修复编号的草稿排在后面，同一字段以它为准。
    val moved = held.edits.sortedBy { it.key.count { char -> char == ':' } }
    moved.forEach { edit ->
        val scope = "${edit.key.substringBefore(':')}:$copy:"
        check(prefs.edit().putString(scope + edit.field, edit.value)
            .putString("${scope}base:${edit.field}", "").commit()) { "编辑页的草稿没能带过去。" }
    }

    val leftovers = sunsetTransaction {
        val url = record.str("source_url")
        var body = held.body
        // 只剩附件、原件又不在本机时正文是空的，建不出记录，话也就留不下。
        if (body.isBlank() && attachments.length() == 0 && audioCopy == null && url.isBlank()) {
            body = held.unsent.firstOrNull() ?: held.knowledge.firstOrNull() ?: DeletedFallbackBody
        }
        val kind = Kind.from(record.str("type"))
        val fresh = Capture.record(body, held.title, audioCopy.orEmpty(), record.str("processing_mode") == "think", kind)
            .put("id", copy)
            .put("source_url", url)
            .put("source_type", record.str("source_type"))
            .put("attachments", attachments)
            .put("note", held.notes.joinToString("\n\n"))
            .put("transcript", record.str("transcript"))
            .put("captured_at", record.str("captured_at").ifBlank { now() })
        if (record.str("timezone").isNotBlank()) fresh.put("timezone", record.str("timezone"))
        if (record.optLong("voice_duration") > 0) fresh.put("voice_duration", record.optLong("voice_duration"))
        save(fresh)
        for (flag in ItemFlag.entries) if (record.optBoolean(flag.field)) setItemFlag(copy, flag, true)
        if (record.optBoolean("archived")) save(checkNotNull(record(copy)).put("archived", true))
        if (kind == Kind.task) keepSchedule(copy, record)
        val words = (held.unsent + held.knowledge).distinct()
        if (words.isNotEmpty() || talk.isNotEmpty()) {
            // 放进新记录的对话草稿，发不发由用户定。
            set(talkDraftKey(copy), TalkDraft(words.joinToString("\n\n"), talk).encode())
        }
        forget(id, held)
    }
    leftovers()
    return KeptCopy(copy, missing)
}

/** 做完、放下和将来的提醒跟到新记录上。过去的时间记不成新提醒。 */
private fun Store.keepSchedule(copy: String, old: JSONObject) {
    val fresh = checkNotNull(record(copy))
    when (val state = old.str("reminder_state")) {
        "completed", "cancelled" -> action("task", copy, json("status" to if (state == "completed") "done" else "dropped"),
            fresh.put("reminder_state", state).put("proposed_at", ""))
        "scheduled" -> {
            val at = old.str("remind_at")
            if ((epoch(at) ?: 0L) <= System.currentTimeMillis()) return
            val zone = old.str("timezone").ifBlank { fresh.str("timezone") }
            action("reminder", copy, json("base_version" to 0, "remind_at" to at, "timezone" to zone),
                fresh.put("reminder_state", "scheduled").put("remind_at", at).put("timezone", zone).put("proposed_at", ""))
        }
    }
}

/**
 * 在事务里清掉旧编号。返回的动作要等事务提交后再跑：它删原件和编辑页草稿，别的记录还在用的文件不动。
 */
private fun Store.forget(id: String, held: Held?): () -> Unit {
    val used = records().filter { it.str("id") != id }.flatMap { record -> recordFiles(record).map { it.str("id") } }.toSet()
    val files = held?.let { gone ->
        gone.files.map { it.first.str("id") } + (gone.sentFiles + gone.typedFiles).map { it.id }
    }.orEmpty()
    deleteMeta(talkDraftKey(id))
    discardTarget(id)
    return {
        val prefs = editDrafts()
        val editor = prefs.edit()
        prefs.all.keys.filter { it.startsWith("edit:$id:") || it.startsWith("manual:$id:") }.forEach { editor.remove(it) }
        editor.apply()
        for (file in files.distinct() - used) runCatching {
            attachment(file).delete()
            thumbnail(file).delete()
        }
    }
}
