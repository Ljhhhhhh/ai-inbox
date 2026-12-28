package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONObject
import java.io.IOException
import java.time.Duration
import java.time.Instant
import java.time.ZoneId

// 设置、待传、冲突、连接的状态判断与写入。

/** 中文和数字之间空一格。 */
private fun then(time: String, rest: String): String = if (time.lastOrNull()?.isDigit() == true) "$time $rest" else "$time$rest"

internal fun syncedAgo(at: Instant, now: Instant, zone: ZoneId): String {
    val minutes = Duration.between(at, now).toMinutes()
    return when {
        minutes < 1 -> "刚刚"
        minutes < 60 -> "$minutes 分钟前"
        else -> TodoTime.headline(at, now, zone)
    }
}

internal data class SyncStatus(val title: String, val detail: String, val warn: Boolean = false)

/** 有几页等用户选。[gone] 是其中别处删掉的。 */
internal fun conflictLine(conflicts: Int, gone: Int): String = when (gone) {
    0 -> "有 $conflicts 页两边改得不一样"
    conflicts -> "有 $conflicts 页在别处删掉了"
    else -> "有 $conflicts 页要你选一下"
}

/** 设置页顶上那两行。[waiting] 是还有改动没传上去的记录数，[synced] 是上次同步离现在多久，没同步过为空。 */
internal fun syncStatus(paired: Boolean, everPaired: Boolean, recovery: Boolean, online: Boolean, error: String,
                        conflicts: Int, waiting: Int, synced: String, gone: Int = 0): SyncStatus {
    val before = if (synced.isBlank()) "" else then(synced, "同步过")
    return when {
        !paired && everPaired -> SyncStatus("需要重新连接", error.ifBlank { "登录已失效，记录都在这台手机里。" }, true)
        !paired -> SyncStatus("只在这台手机上", "还没连服务器，别的设备看不到这些记录。")
        recovery -> SyncStatus("服务器地址没恢复", "记录都在。填回原来的服务器地址，就能接着同步。", true)
        !online -> SyncStatus("手机没有网络", (if (before.isBlank()) "" else "$before，") + "新记的先存在手机里")
        conflicts > 0 && gone > 0 -> SyncStatus(conflictLine(conflicts, gone), "选好之前，手机上的内容都留着。", true)
        conflicts > 0 -> SyncStatus(conflictLine(conflicts, gone), "选好之前，两版都留着。", true)
        // 「部分操作未同步」只是说队列里有东西没过去，按条数说就行。
        error.isNotBlank() && "部分操作未同步" !in error -> SyncStatus("同步遇到问题", error, true)
        waiting > 0 -> SyncStatus("还有 $waiting 条没传完", before.ifBlank { "还没同步成功过" })
        before.isBlank() -> SyncStatus("还没同步过", "连着你自己的服务器")
        else -> SyncStatus("都传完了", "$before，连着你自己的服务器")
    }
}

/** 待传页标题下的一句：为什么还在手机里。 */
internal fun pendingWhy(paired: Boolean, everPaired: Boolean, recovery: Boolean, online: Boolean, error: String,
                        conflicts: Int, rejected: Boolean, gone: Int = 0): String {
    val kept = "都存在这台手机里。"
    return when {
        !paired && everPaired -> "要重新连接服务器。$kept"
        !paired -> "还没连服务器。$kept"
        recovery -> "服务器地址没恢复。$kept"
        !online -> "手机没有网络。$kept"
        "连接中断" in error -> "连不上服务器。$kept"
        rejected -> "有些改动还没传上去，原因写在下面。$kept"
        conflicts > 0 && gone == conflicts -> "有别处删掉的，选好之前不会传。$kept"
        conflicts > 0 && gone > 0 -> "有要你选的，选好才能传。$kept"
        conflicts > 0 -> "有两边改得不一样的，选好才能传。$kept"
        // 「部分操作未同步」只是在说下面这张表，不用重复。
        error.isNotBlank() && "部分操作未同步" !in error -> {
            val trimmed = error.trim()
            val sep = if (trimmed.last() in "。！？.!?") "" else "。"
            "$trimmed$sep$kept"
        }
        else -> "在排队，会自动传。$kept"
    }
}

internal fun pendingRequest(op: Pending): JSONObject = op.payload.optJSONObject("body") ?: op.payload

private val Fields = listOf("title" to "标题", "body_text" to "正文", "note" to "备注", "type" to "分类", "archived" to "归档", "read_paragraph_id" to "阅读位置")

/** 一种待传操作的白话说法。 */
internal fun pendingLine(op: Pending, now: Instant, zone: ZoneId): String {
    val body = pendingRequest(op)
    val unseen = "别的设备还不知道"
    return when (op.kind) {
        "create" -> "新记的一页，还没传上去"
        "duplicate" -> "补的备注还没传上去"
        "record" -> {
            val words = Fields.filter { body.has(it.first) && it.first != "archived" }.map { it.second }
            when {
                words.isNotEmpty() -> "改过的${words.joinToString("、")}还没传上去"
                body.has("archived") -> if (body.optBoolean("archived")) "归档了，$unseen" else "从归档移回来了，$unseen"
                else -> "改过的内容还没传上去"
            }
        }
        "item_flag" -> "书签或已读状态还没传上去"
        "delete" -> "删掉了，$unseen"
        "reminder" -> instantOf(body.str("remind_at"))?.let { "改到${joined(TodoTime.headline(it, now, zone)).removePrefix("在")}，$unseen" }
            ?: if (body.has("remind_at")) "改期时间需要核对" else "取消了提醒，$unseen"
        "task" -> when (body.str("status")) {
            "done" -> "划掉了，$unseen"
            "dropped" -> "取消了这件事，$unseen"
            else -> "重新打开了，$unseen"
        }
        "candidate_dismiss" -> "拒绝了一条提醒建议，$unseen"
        "proposal_select" -> "选定了要改的待办，等服务器预览"
        "proposal_apply" -> "确认了一处语音改动，还没传上去"
        "proposal_reject" -> "拒绝了一处语音改动，$unseen"
        "delivery" -> "这台手机的提醒状态还没报上去"
        "manual" -> "补的正文还没传上去"
        "processing" -> "请服务器重新处理，还没发出去"
        "message" -> "说给浮标的话，连上后自动发"
        "message_retry" -> "重试或停止回话，还没发出去"
        "skill", "skill_exit" -> "换聊法，还没发出去"
        "question" -> "问浮标的，连上后自动去查"
        "review" -> "回顾里的选择还没传上去"
        "memory" -> "放进知识库的操作还没传上去"
        else -> "还有一处改动没传上去"
    }
}

/** 一页的几项待传操作合成几句话。新记的一页整页都没传，不再逐项列。 */
internal fun pendingLines(ops: List<Pending>, now: Instant, zone: ZoneId): List<String> {
    ops.firstOrNull { it.kind == "create" }?.let { return listOf(pendingLine(it, now, zone)) }
    val shown = ops.filter { it.kind != "delivery" }.ifEmpty { ops }
    return shown.map { pendingLine(it, now, zone) }.distinct()
}

/** 别的设备上可能还挂着的旧提醒。服务器上从来没有过提醒时不说。 */
internal fun staleAlarm(ops: List<Pending>, record: JSONObject?, now: Instant, zone: ZoneId): String? {
    if (record == null || record.optLong("reminder_version") <= 0L) return null
    val changes = ops.filter { it.kind in listOf("reminder", "task", "delete") }
    val last = changes.lastOrNull() ?: return null
    if (last.kind == "task" && pendingRequest(last).str("status") == "open") return null
    // 只有一次改动时，记录里的历史能说清服务器上原来是几点；改过几次就说不准了。
    val history = record.objects("reminder_history")
    val old = if (changes.size != 1) null else when {
        last.kind == "delete" -> record.str("remind_at").takeIf { record.str("reminder_state") == "scheduled" }
        last.kind == "reminder" && pendingRequest(last).str("remind_at").isNotBlank() ->
            history.getOrNull(history.size - 2)?.takeIf { it.str("action") in listOf("confirmed", "rescheduled") }?.str("remind_at")
        else -> history.lastOrNull()?.str("remind_at")
    }?.let(::instantOf)
    return when {
        old == null -> "别的设备上原来的提醒仍可能响"
        old.isAfter(now) -> "那边 ${TodoTime.short(old, now, zone).removePrefix("今天 ")} 仍可能响"
        else -> null
    }
}

/** 一项操作卡住的原因。[rejected] 为服务器明确没收。连接中断在页首说过，这里不重复。 */
internal fun failureLine(error: String, rejected: Boolean): String? = when {
    error.isBlank() -> null
    rejected -> "服务器没收：$error"
    "连接中断" in error -> null
    else -> error
}

// 冲突

/** 手机上改出来、还没传上去的值。冲突之后拉取会把本机记录换成服务器的值，手机这版只在待传操作里。 */
internal fun pendingPatch(ops: List<Pending>): JSONObject = JSONObject().apply {
    ops.filter { it.kind == "record" }.forEach { op ->
        val patch = pendingRequest(op)
        patch.keys().forEach { if (it != "base_version") put(it, patch.get(it)) }
    }
}

internal data class Difference(val key: String, val label: String, val mine: String, val theirs: String) {
    /** 能在这一页合在一起改的只有文字。 */
    val editable: Boolean get() = key in listOf("title", "body_text", "note")

    fun show(value: String): String = when {
        key == "type" -> Kind.from(value).label
        key == "archived" -> if (value == "true") "归档了" else "没归档"
        value.isBlank() -> "（空着）"
        else -> value
    }

    /** 合在一起改时先填上的内容：两版不同的正文和备注都放进去，标题只能留一个。 */
    fun merged(): String = if (key == "title") mine.ifBlank { theirs }
        else listOf(mine, theirs).filter { it.isNotBlank() }.distinct().joinToString("\n")
}

internal fun differences(mine: JSONObject, theirs: JSONObject): List<Difference> = Fields.mapNotNull { (field, label) ->
    if (!mine.has(field)) return@mapNotNull null
    val here = mine.str(field)
    val there = theirs.str(field).ifBlank { if (field == "archived") "false" else "" }
    if (here == there) null else Difference(field, label, here, there)
}

/** 服务器只给没收下的正文和备注另存副本。 */
internal fun keptOnServer(difference: Difference, theirs: JSONObject): Boolean =
    theirs.objects("conflicts").any { it.str("field") == difference.key && it.str("text").trim() == difference.mine.trim() }

/** 选定之后，没选的那一版会怎样。照实说。 */
internal fun fate(keepMine: Boolean, differences: List<Difference>, theirs: JSONObject): String {
    if (keepMine) return "服务器上那版会被手机上的换掉，不另存。"
    val (kept, lost) = differences.partition { keptOnServer(it, theirs) }
    fun names(list: List<Difference>) = list.joinToString("、") { it.label }
    return listOfNotNull(
        lost.takeIf { it.isNotEmpty() }?.let { "手机上改的${names(it)}会丢掉，包括冲突后还没上传的改动。" },
        kept.takeIf { it.isNotEmpty() }?.let { "手机上这版${names(it)}会移出待传。服务器另存了一份这版文字。" }
    ).joinToString("\n")
}

/** 提醒冲突里，手机上原本想做的事。 */
internal fun draftLabel(conflict: JSONObject, now: Instant, zone: ZoneId): String = when (conflict.str("draft_action")) {
    "rescheduled" -> instantOf(conflict.str("draft_remind_at"))?.let { "改到 ${TodoTime.headline(it, now, zone)}" } ?: "改个时间"
    "unscheduled" -> "不提醒了"
    "completed" -> "划掉，做完了"
    "cancelled" -> "取消这件事"
    else -> "改提醒"
}

/** 提醒冲突里，现在生效的安排。 */
internal fun settledLabel(record: JSONObject, now: Instant, zone: ZoneId): String = when {
    record.str("type") != Kind.task.name -> "已经不是待办，改成了${Kind.from(record.str("type")).label}"
    record.str("reminder_state") == "completed" -> "做完了"
    record.str("reminder_state") == "cancelled" -> "这件事取消了"
    else -> instantOf(record.str("remind_at"))?.let { "${TodoTime.headline(it, now, zone)} 提醒" } ?: "没有提醒"
}

/** 想改到的时间已经过去时，「用手机上的」做不成。 */
internal fun draftStillPossible(conflict: JSONObject, now: Instant): Boolean =
    conflict.str("draft_action") != "rescheduled" || instantOf(conflict.str("draft_remind_at"))?.isAfter(now) == true

internal fun allPendingConfirmed(ops: List<Pending>, confirmed: Collection<String>): Boolean =
    ops.isNotEmpty() && ops.all { it.id in confirmed }

internal val RepairableInputErrors = setOf("validation_error", "unsupported_null_character")
internal val PermanentPendingErrors = RepairableInputErrors + "idempotency_key_reused"

internal fun pendingRecovery(op: Pending, reason: String, record: JSONObject?): String? {
    if (reason !in PermanentPendingErrors && reason != "needs_action" && reason != "storage_full") return null
    val alive = record != null && record.str("deleted_at").isBlank()
    return when (op.kind) {
        "create", "duplicate" -> if (alive && reason in RepairableInputErrors) "edit:${op.target}/repair" else null
        "record" -> if (alive && reason in RepairableInputErrors) "edit:${op.target}" else null
        "message", "message_retry", "skill", "skill_exit" -> if (alive) "talk:${op.target}" else null
        "question" -> "ask:${op.target}"
        "manual" -> if (alive) "manual:${op.target}" else null
        "reminder", "task", "candidate_dismiss", "proposal_select", "proposal_apply", "proposal_reject",
        "processing", "item_flag" -> if (alive) "detail:${op.target}" else null
        else -> null
    }
}

internal class ConflictVersion(
    val record: JSONObject,
    val remote: JSONObject,
    val operations: List<Pending>,
) {
    val id = record.str("id")
    val reminder = remote.str("conflict_kind") == "reminder"
    val deleted = record.str("deleted_at").isNotBlank() || remote.str("deleted_at").isNotBlank()
    val edits = operations.dropWhile { it.kind != "record" || it.error.isBlank() }.filter { it.kind == "record" }
    val mine = pendingPatch(edits)
    val differences = if (reminder) emptyList() else differences(mine, remote)
    val needsRefresh = !deleted && !reminder && record.optLong("version") > remote.optLong("version")
    private val plan = listOf("type", "reminder_state", "reminder_version", "local_plan", "remind_at", "timezone")
    // 背景拉取可以更新无关信息。只核对用户选择时见到的版本、计划和待处理写入。
    fun sameChoice(other: ConflictVersion): Boolean =
        remote.toString() == other.remote.toString() &&
            record.optLong("version") == other.record.optLong("version") && deleted == other.deleted &&
            plan.all { record.opt(it) == other.record.opt(it) } &&
            edits.map { Triple(it.id, it.error, it.payload.toString()) } ==
            other.edits.map { Triple(it.id, it.error, it.payload.toString()) }

    fun canKeep(now: Instant): Boolean = !deleted && !needsRefresh && if (reminder) {
        record.str("reminder_state") !in setOf("completed", "cancelled") &&
            remote.str("draft_action") in setOf("rescheduled", "unscheduled", "completed", "cancelled") &&
            draftStillPossible(remote, now)
    } else !(remote.str("reminder_state") == "completed" && record.active())
}

internal fun Store.readConflictVersion(id: String): ConflictVersion? = atomicRead {
    val remote = conflict(id) ?: return@atomicRead null
    val record = record(id) ?: return@atomicRead null
    ConflictVersion(record, remote, pending().filter { it.target == id })
}

internal fun Store.chooseConflict(shown: ConflictVersion, keepMine: Boolean, merged: Map<String, String>): Boolean {
    val id = shown.id
    val current = checkNotNull(readConflictVersion(id)) { "这处冲突已经处理过了。" }
    check(shown.sameChoice(current)) { "版本有变化，请重新核对两版。" }
    check(!current.needsRefresh) { "服务器上的版本有更新，请先刷新。" }
    check(!keepMine || current.canKeep(Instant.now())) { "现在用不了手机这版，请重新核对。" }

    if (current.deleted) {
        clearSunsetConflict(id, current.edits)
        return pending().any { it.target == id }
    }
    if (!current.reminder && current.remote.optLong("version") > current.record.optLong("version")) {
        check(current.remote.has("raw_text")) { "服务器版本还没收全，请先刷新。" }
        pull(listOf(json("entity_id" to id, "entity_type" to "item", "op" to "upsert", "data" to current.remote)), get("cursor"))
    }

    val previous = checkNotNull(record(id))
    if (merged.isEmpty()) resolveConflict(id, keepMine) else {
        require(keepMine && merged.keys.all { field -> current.differences.any { it.key == field && it.editable } })
        require(merged.values.none { '\u0000' in it }) { "合稿里还有空字符，请删掉后再存。" }
        // 合稿只替代冲突编辑。先还原这些字段的服务器值，再让现成的编辑入口生成一笔改动。
        val base = previous.copy().put("version", current.remote.optLong("version"))
        current.mine.keys().forEach { field ->
            base.put(field, current.remote.opt(field))
            if (field == "title" || field == "type") base.put("${field}_source", current.remote.opt("${field}_source"))
        }
        val chosen = previous.copy().put("version", base.optLong("version"))
        current.mine.keys().forEach { field -> chosen.put(field, current.mine.get(field)) }
        merged.forEach { (field, value) -> chosen.put(field, value) }
        clearSunsetConflict(id, current.edits)
        local(base)
        save(chosen)
    }
    if (!current.reminder && !keepMine) {
        // 选服务器稿只放弃记录编辑。独立的待传改期、任务状态和删除仍要在本机可见。
        val restored = checkNotNull(record(id))
        val remaining = activePending().filter { it.target == id }
        if (remaining.any { it.kind in setOf("reminder", "task") }) {
            for (field in listOf("remind_at", "reminder_state", "proposed_at", "reminder_history", "local_plan", "timezone")) {
                if (previous.has(field)) restored.put(field, previous.get(field))
            }
        }
        if (remaining.any { it.kind == "delete" }) restored.put("deleted_at", previous.str("deleted_at"))
        if (remaining.any { it.kind in setOf("reminder", "task", "delete") }) local(restored)
    }
    return pending().any { it.target == id }
}

/** 用服务器给定的到期时间算剩余时长，倒数过程使用开机时钟。 */
internal fun inviteLifetime(expires: Instant?, now: Instant): Long =
    expires?.let { Duration.between(now, it).toMillis().coerceAtLeast(0) } ?: 0

// 连接

internal fun connectFailure(error: Throwable): String = Protocol.redactSensitive(when {
    error is ApiError && error.code == "pairing_code_invalid" -> "配对码不对，或者过期、用过了。到 Mac 或服务器上重新生成一个。"
    error is ApiError && error.code == "login_failed" -> "验证码不对或已过期，请重新获取。"
    error is ApiError && error.code == "client_upgrade_required" -> "请先更新应用再登录。"
    error is ApiError && error.code == "storage_full" -> Protocol.describeError(error.code, error.message.orEmpty())
    error is ApiError && Protocol.isQuotaError(error.code) -> Protocol.describeError(error.code, error.message.orEmpty())
    error is ApiError && error.code == "output_truncated" -> Protocol.describeError(error.code, error.message.orEmpty())
    error is ApiError && error.status == 404 -> "这个地址上没有浮标服务，检查一下地址。"
    // 没带错误码的回应不是浮标服务端给的。
    error is ApiError && error.code.isBlank() -> "这个地址没有按浮标的方式回应（HTTP ${error.status}）。检查地址和服务器。"
    error is ApiError -> error.message.orEmpty()
    error is IOException -> "连不上这台服务器。检查地址，还有手机和服务器的网络。"
    // 自己写的校验都是中文；地址解析库抛的是英文。
    error.message.orEmpty().any { it in '一'..'鿿' } -> error.message.orEmpty()
    else -> "地址的写法不对，应该像 https://example.com。"
})

/** 确认时给人看的地址。https 是默认的，省掉；http 要让人看见。 */
internal fun shownAddress(base: String): String = base.trim().trimEnd('/').removePrefix("https://")

/** 契约的默认有效期。界面用服务器返回的到期时间倒数。 */
internal const val CodeLife = 600_000L

internal fun countdown(left: Long): String {
    val seconds = (left.coerceAtLeast(0) + 999) / 1000
    return "%d:%02d".format(seconds / 60, seconds % 60)
}

private fun stamp(device: JSONObject): String = device.str("id") + "|" + device.str("paired_at")

internal fun deviceStamps(devices: List<JSONObject>): Set<String> = devices.map(::stamp).toSet()

/** 出示二维码之后新连上（或重新连上）的设备。 */
internal fun newcomer(before: Set<String>, devices: List<JSONObject>): JSONObject? =
    devices.firstOrNull { stamp(it) !in before && it.str("revoked_at").isBlank() && !it.optBoolean("is_current") }
