package app.shiye.mobile

import org.json.JSONObject
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit

/** 列表、回顾与扫码用到的纯函数。 */

/** 收录日期的分组标题：今天、昨天、12 月 19 日、2025 年 3 月 2 日。 */
internal fun dayLabel(created: String, now: Instant, zone: ZoneId): String {
    val at = instantOf(created) ?: return "更早"
    val day = at.atZone(zone).toLocalDate()
    val today = now.atZone(zone).toLocalDate()
    return when (ChronoUnit.DAYS.between(day, today)) {
        0L -> "今天"
        1L -> "昨天"
        else -> TodoTime.format(at, zone, if (day.year == today.year) "M 月 d 日" else "yyyy 年 M 月 d 日")
    }
}

/** 保持传入顺序（最新收录在前），按收录日期切段。 */
internal fun groupByDay(records: List<JSONObject>, now: Instant, zone: ZoneId): List<Pair<String, List<JSONObject>>> {
    val groups = LinkedHashMap<String, MutableList<JSONObject>>()
    records.forEach { groups.getOrPut(dayLabel(it.captureTime(), now, zone)) { mutableListOf() }.add(it) }
    return groups.map { it.key to it.value }
}

/** 收件箱（未归档、未删除）的条数：键 "" 是全部，其余是类型名。口径与收件箱列表一致。 */
internal fun inboxCounts(records: List<JSONObject>): Map<String, Int> {
    val inbox = records.filter { it.str("deleted_at").isBlank() && !it.optBoolean("archived") }
    val byType = inbox.groupingBy { it.str("type") }.eachCount()
    return mapOf("" to inbox.size) + Kind.entries.associate { it.name to (byType[it.name] ?: 0) }
}

internal fun countLabel(count: Int): String = if (count > 999) "999+" else count.toString()

internal data class InboxAttention(val rows: List<JSONObject>, val overflow: Int, val dated: List<JSONObject>)

internal fun inboxAttention(records: List<JSONObject>, now: Instant, completing: String = ""): InboxAttention {
    val needsAction = todoSections(records.filter {
        it.openTask() && !it.optBoolean("archived") && it.str("id") != completing
    }, now)
        .filter { (group, _) -> group == TodoGroup.Overdue || group == TodoGroup.Proposed }
        .flatMap { it.second }
    val ids = needsAction.mapTo(hashSetOf()) { it.str("id") }
    return InboxAttention(needsAction.take(3), (needsAction.size - 3).coerceAtLeast(0),
        records.filterNot { it.str("id") in ids })
}

internal const val DEFAULT_PARTIAL_NOTICE = "仅读到部分正文，以下基于已取得的片段。"

/** 非失败状态下的提取说明（含 succeeded 的说明与 partial 的实际原因），兼容旧本地记录。 */
internal fun JSONObject.extractionMessage(): String {
    if (str("extraction_state") == "failed") return ""
    return str("extraction_message").trim()
        .ifEmpty { optJSONObject("extraction")?.str("message").orEmpty().trim() }
        .ifEmpty { str("extraction_error").trim() }
}

/** coverage == "partial" 时的展示原因；优先用服务端实际原因，缺失时回退默认文案。 */
internal fun JSONObject.partialCoverageNotice(): String =
    extractionMessage()
        .ifEmpty { str("reading_reason").trim() }
        .ifEmpty { optJSONObject("analysis")?.str("reason").orEmpty().trim() }
        .ifEmpty { DEFAULT_PARTIAL_NOTICE }

internal fun JSONObject.hasReadingAnalysis(): Boolean =
    str("type") == Kind.article.name && str("summary").isNotBlank() && str("coverage") != "none" &&
        str("extraction_state") != "failed" && str("processing_state") !in listOf("queued", "running", "retrying", "failed")

internal fun JSONObject.unread(): Boolean =
    canMarkReading() && opt("read") == false

internal fun JSONObject.canMarkReading(): Boolean =
    hasReadingAnalysis() && !optBoolean("archived") && str("deleted_at").isBlank() && ItemFlag.Read.supported(this)

internal enum class RecordRowAction(val label: String) {
    AddBookmark("加书签"), RemoveBookmark("取消书签"),
    MarkRead("标为已读"), MarkUnread("标为未读"),
    Archive("归档"), Restore("移回收件箱")
}

internal fun JSONObject.rowActions(): List<RecordRowAction> = buildList {
    add(if (optBoolean("bookmarked")) RecordRowAction.RemoveBookmark else RecordRowAction.AddBookmark)
    if (canMarkReading()) add(if (unread()) RecordRowAction.MarkRead else RecordRowAction.MarkUnread)
    add(if (optBoolean("archived")) RecordRowAction.Restore else RecordRowAction.Archive)
}

internal fun JSONObject.assessmentMarks(): List<JSONObject> =
    objects("assessments").filter { it.str("label").isNotBlank() && it.str("level_label").isNotBlank() }

internal fun JSONObject.assessmentTone(): Int = assessmentTone(str("dimension"), str("level"),
    opt("higher_is_better") as? Boolean)

internal fun JSONObject.readingHighlights(limit: Int): List<JSONObject> {
    if (!hasReadingAnalysis()) return emptyList()
    val marks = assessmentMarks().filter { it.str("level_label") !in setOf("标题相符", "无推广") }
    return (marks.filter { it.assessmentTone() == -1 } +
        marks.filter { it.assessmentTone() == 1 && it.str("level") == "high" }).take(limit)
}

internal fun JSONObject.discussionLabel(messages: List<JSONObject>): String {
    val rounds = messages.count { it.str("role") == "user" }
    val total = optJSONObject("conversation")?.optInt("message_count") ?: 0
    return when {
        total > messages.size -> "聊过"
        rounds > 0 -> "聊过 $rounds 轮"
        else -> ""
    }
}

internal fun JSONObject.done(): Boolean = str("type") == "task" && str("reminder_state") == "completed"

/** 列表行里待办的时间说明。[warn] 表示需要用户处理。 */
internal data class Due(val text: String, val warn: Boolean = false, val bell: Boolean = false)

internal fun dueOf(record: JSONObject, now: Instant): Due {
    val zone = recordZone(record)
    return when (record.str("reminder_state")) {
        "completed" -> Due("已完成")
        "cancelled" -> Due("已取消")
        "proposed" -> instantOf(record.str("proposed_at"))
            ?.let { Due("按 ${TodoTime.short(it, now, zone)} 提醒？", warn = true, bell = true) }
            ?: Due("时间待确认", warn = true)
        "scheduled" -> instantOf(record.str("remind_at"))?.let {
            if (it.isAfter(now)) Due(TodoTime.short(it, now, zone), bell = true)
            else Due("${TodoTime.relative(it, now, zone)} · ${TodoTime.short(it, now, zone)}", warn = true, bell = true)
        } ?: Due("无日期")
        else -> Due("无日期")
    }
}

private fun plain(value: String): String = value.trim().trimEnd('…', '。', '.', '！', '!', '？', '?').trim()

/** 标题只是正文开头（或相反）时，两处不必都显示。 */
internal fun repeats(title: String, body: String): Boolean {
    val head = plain(title)
    val text = plain(body)
    if (head.isEmpty() || text.isEmpty()) return false
    return text.startsWith(head) || head.startsWith(text)
}

/** 配对二维码的内容：shiye://pair?base_url=…&code=…。不是这种内容时返回 null。 */
internal data class PairingLink(val baseUrl: String, val code: String)

internal fun parsePairingLink(value: String): PairingLink? = runCatching {
    val uri = URI(value.trim())
    require(uri.scheme == "shiye" && uri.host == "pair")
    val query = uri.rawQuery.orEmpty().split('&').associate {
        it.substringBefore('=') to URLDecoder.decode(it.substringAfter('=', ""), "UTF-8")
    }
    val base = query["base_url"].orEmpty().trim().trimEnd('/')
    val code = query["code"].orEmpty().trim()
    val target = URI(base)
    require(code.isNotEmpty() && target.scheme in listOf("http", "https") && target.host != null && target.userInfo == null)
    PairingLink(base, code)
}.getOrNull()

private fun loopback(address: String): Boolean =
    runCatching { URI(address).host }.getOrNull().orEmpty().let { it == "localhost" || it == "127.0.0.1" || it == "::1" || it == "[::1]" }

/**
 * 「添加设备」要展示的二维码内容。服务端给的地址只在服务器本机可用时，换成本机正在用的地址；
 * 两者都是本机地址时返回 null，别的设备连不上。
 */
internal fun pairingPayload(serverUri: String, code: String, ownBase: String): String? {
    val link = parsePairingLink(serverUri)
    if (link != null && !loopback(link.baseUrl)) return serverUri
    val own = ownBase.trim().trimEnd('/')
    if (own.isEmpty() || loopback(own)) return null
    return "shiye://pair?base_url=${URLEncoder.encode(own, "UTF-8")}&code=${URLEncoder.encode(link?.code ?: code, "UTF-8")}"
}
