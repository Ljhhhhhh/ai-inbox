package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import java.util.UUID

/** 页库顶部的分类标签。 */
internal enum class LibraryTab(val key: String, val label: String) {
    All("all", "全部"),
    Article("article", "阅读"),
    Idea("idea", "想法"),
    Task("task", "待办"),
    Note("note", "笔记");

    companion object {
        fun from(key: String): LibraryTab = entries.firstOrNull { it.key == key } ?: All
        fun indexOf(key: String): Int = entries.indexOf(from(key))
        fun at(index: Int): LibraryTab = entries[index.coerceIn(0, entries.lastIndex)]
    }
}

/** 文章单条维度判断：展示文字（短标签已拼上维度名）与正/中/负色调（+1 / 0 / -1）。 */
internal data class JudgementMark(val text: String, val tone: Int)

/** 待办在列表中的视觉状态，区分逾期、建议待确认、已生效、无日期与已结束。 */
internal enum class TaskVisualState { Overdue, Proposed, Scheduled, Undated, Done, Cancelled }

/** 预计算好的单行渲染模型（在后台线程随数据版本一次算好，行组合阶段零 JSON/正则/日期解析）。 */
internal data class ListRowModel(
    val id: String,
    val kind: Kind,
    val title: String,
    val excerpt: String,
    val meta: RowNote,
    val category: String,
    val judgements: List<JudgementMark>,
    val judgementSummary: List<JudgementMark> = emptyList(),
    val done: Boolean,
    val canComplete: Boolean,
    val canReopen: Boolean,
    val accessibility: String,
    val unread: Boolean = false,
    val isReadArticle: Boolean = false,
    val taskState: TaskVisualState? = null,
    val canConfirmTime: Boolean = false,
    val proposedAt: String = "",
    val proposedZone: String = "",
    val voiceDurationLabel: String = "",
    val discussionRounds: Int = 0,
    val ideaTrail: String = "",
    val isThinking: Boolean = false,
    val thumbAttachmentId: String = "",
    val imageCount: Int = 0,
    val firstFileName: String = "",
    val fileCount: Int = 0,
    val localOnly: Boolean = false,
    val pendingVoiceProposalCount: Int = 0,
) {
    val contentType: String
        get() = when {
            kind == Kind.article && judgements.isNotEmpty() -> "article_marks"
            kind == Kind.article -> "article"
            kind == Kind.task -> if (canConfirmTime) "todo_confirm" else "todo"
            thumbAttachmentId.isNotBlank() -> "note_thumb"
            firstFileName.isNotBlank() -> "note_file"
            ideaTrail.isNotBlank() -> "idea_trail"
            excerpt.isNotBlank() -> "row_excerpt"
            else -> "row_plain"
        }
}

/** 列表分组的语义区块，用于区分待办位置。 */
internal enum class LibrarySection {
    /** 海面上那条：「最近收下」「待办」里固定排第一，上面没有小标题。展开时不露面。 */
    SeaHeadline,
    TodayTodo, LaterTodo, UndatedTodo, DoneTodo, DayGroup,
}

/** 列表的扁平条目：分组标题或单条记录（可选携带后台预计算的 [row]）。 */
internal sealed interface LibraryEntry {
    val key: String
    val contentType: String
    class Header(
        val label: String,
        val count: Int = 0,
        val collapsible: Boolean = false,
        val collapsed: Boolean = false,
        val section: LibrarySection? = null,
    ) : LibraryEntry {
        override val key: String = "h:$label"
        override val contentType: String = if (collapsible) "header_collapsible" else "header"
    }
    class Item(
        val record: JSONObject,
        val section: LibrarySection = LibrarySection.DayGroup,
        val headingDay: String = "",
        val row: ListRowModel? = null,
    ) : LibraryEntry {
        // 含分组名：记录在不同区块间移动（如今天要做 ↔ 今天收的/做完的）时原位淡出并在新位置淡入，绝不跨行滑过其他记录。
        override val key: String = "i:${section.name}:${record.str("id")}"
        override val contentType: String get() = row?.contentType ?: "row"
    }
}

/** 某类型记录是否会出现在当前分类标签里。 */
internal fun tabShowsKind(tab: LibraryTab, kind: Kind): Boolean = when (tab) {
    LibraryTab.All -> true
    LibraryTab.Article -> kind == Kind.article
    LibraryTab.Idea -> kind == Kind.idea
    LibraryTab.Task -> kind == Kind.task
    LibraryTab.Note -> kind == Kind.note
}

/** 取记录的提醒时区；未写时区时回退到 [fallback]，便于跨时区与测试验证。 */
internal fun effectiveRecordZone(record: JSONObject, fallback: ZoneId): ZoneId {
    val raw = (if (record.str("reminder_state") == "proposed") record.str("proposed_timezone") else "")
        .ifBlank { record.str("timezone") }
        .trim()
    return if (raw.isEmpty()) fallback else runCatching { ZoneId.of(raw) }.getOrDefault(fallback)
}

/** 是否属于「今天要做」：未删、未归档、未完成、未取消、已确定提醒时间（不含 proposed），且已逾期或就在今天。 */
internal fun isTodayTodo(record: JSONObject, now: Instant, zone: ZoneId): Boolean {
    if (record.str("deleted_at").isNotBlank() || record.optBoolean("archived")) return false
    if (!record.openTask() || record.str("reminder_state") != "scheduled") return false
    val at = instantOf(record.str("remind_at")) ?: return false
    if (!at.isAfter(now)) return true
    val taskZone = effectiveRecordZone(record, zone)
    return !at.atZone(taskZone).toLocalDate().isAfter(now.atZone(taskZone).toLocalDate())
}

/** 待办明确的完成或取消时间（不含 captureTime 回退），用于判断是否显示「… 做完/取消」或回退到收录时间+「做完了」。 */
internal fun taskExplicitFinishedAt(record: JSONObject): Instant? {
    val state = record.str("reminder_state")
    val history = record.objects("reminder_history")
    val fromHistory = history.lastOrNull {
        val action = it.str("action")
        action == state || (state == "completed" && action == "done") || (state == "cancelled" && action == "dropped")
    }?.str("at")?.let(::instantOf)
    if (fromHistory != null) return fromHistory
    instantOf(record.str("completed_at"))?.let { return it }
    val updated = instantOf(record.str("updated_at"))
    val captured = instantOf(record.captureTime())
    return if (updated != null && (captured == null || updated != captured)) updated else null
}

/** 待办完成或取消的时间（用于排序，未知时回退到收录时间）。 */
internal fun taskFinishedAt(record: JSONObject): Instant? =
    taskExplicitFinishedAt(record) ?: instantOf(record.captureTime())

/** 列表日期与时间（24 小时制）：同年「12月24日 14:32」，跨年「2025年11月3日 09:05」。 */
internal fun formatListDateTime(at: Instant, now: Instant, zone: ZoneId): String {
    val target = at.atZone(zone)
    val current = now.atZone(zone)
    val pattern = if (target.year == current.year) "M月d日 HH:mm" else "yyyy年M月d日 HH:mm"
    return TodoTime.format(at, zone, pattern)
}

/** 文章分类（仅阅读类型，直接取服务端给出的 category，空白返回空字符串）。 */
internal fun articleCategory(record: JSONObject): String {
    if (Kind.from(record.str("type")) != Kind.article) return ""
    return record.str("category").trim()
        .ifBlank { record.optJSONObject("analysis")?.str("category").orEmpty().trim() }
}

/** 文章各维度判断：按存储顺序保留全部维度，不过滤不截断；1–2 字的 level_label 补上维度名。 */
internal fun articleJudgements(record: JSONObject): List<JudgementMark> {
    if (Kind.from(record.str("type")) != Kind.article) return emptyList()
    val raw = record.objects("assessments").ifEmpty {
        record.optJSONObject("analysis")?.objects("assessments").orEmpty()
    }
    if (raw.isEmpty()) return emptyList()
    return raw.mapNotNull { mark ->
        val levelLabel = mark.str("level_label").trim()
        if (levelLabel.isBlank()) return@mapNotNull null
        val dimLabel = mark.str("label").trim()
        val text = if (levelLabel.length <= 2 && dimLabel.isNotBlank() && !levelLabel.startsWith(dimLabel)) {
            "$dimLabel $levelLabel"
        } else levelLabel
        JudgementMark(text = text, tone = mark.assessmentTone())
    }
}

private val GoodBaselineLabels = setOf("标题相符", "无推广", "语气平实")
private val MidBaselineLabels = setOf("部分有据", "有些干货", "近期适用")

/**
 * 方案二（六维微尺 + 摘要）：从完整维度中挑出 1–2 个最影响阅读取舍的关键结论放在微尺右侧。
 * 优先级：风险警示（tone=-1） > 中度留意（非基线 tone=0） > 正向亮点（非基线 tone=+1）。
 * 若全部为常规达标项，则用「整体扎实」轻描收尾，不重复刷屏「标题相符」「无推广」。
 */
internal fun articleJudgementSummary(marks: List<JudgementMark>, limit: Int = 2): List<JudgementMark> {
    if (marks.isEmpty() || limit <= 0) return emptyList()
    val warnings = marks.filter { it.tone < 0 }
    val caveats = marks.filter { it.tone == 0 && it.text !in MidBaselineLabels }
    val highlights = marks.filter { it.tone > 0 && it.text !in GoodBaselineLabels }
    val picked = (warnings + caveats + highlights).take(limit)
    if (picked.isNotEmpty()) return picked
    if (marks.all { it.tone > 0 }) return listOf(JudgementMark("整体扎实", 1))
    return marks.filter { it.tone == 0 }.take(1)
}

private val UrlSpanRegex = Regex("""https?://[^\s\u3000]+|www\.[^\s\u3000]+""", RegexOption.IGNORE_CASE)
private val MdImageRegex = Regex("""!\[[^\]]*]\([^)]*\)""")
private val MdLinkRegex = Regex("""\[([^\]]+)]\([^)]*\)""")
private val MdFenceRegex = Regex("""^\s*```.*$""")
private val MdLeadRegex = Regex("""^\s*(?:>+\s*|#{1,6}\s+|[-*+•·]\s+(?:\[[ xX]\]\s+)?|\d+[.)、]\s+|[（(]\d+[）)]\s+)+""")
private val MdInlineEmphasisRegex = Regex("""(?<!\w)[*_]([^*_]+)[*_](?!\w)""")
private val NonCompareCharsRegex = Regex("""[\s\p{P}\p{S}]+""")
private val CollapseWsRegex = Regex("""\s+""")
private val KnownAbbreviations = setOf(
    "e.g", "i.e", "vs", "dr", "mr", "mrs", "ms", "prof", "sr", "jr", "st",
    "no", "fig", "vol", "ed", "al", "etc", "inc", "ltd", "co", "corp", "dept",
    "est", "approx", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
)

private fun normalizeForTitleCompare(text: String): String =
    NonCompareCharsRegex.replace(text, "").lowercase(Locale.ROOT)

private fun cleanMarkdownLine(rawLine: String): String {
    if (MdFenceRegex.matches(rawLine)) return ""
    var s = rawLine.trim()
    if (s.isEmpty()) return ""
    s = MdImageRegex.replace(s, "")
    s = MdLinkRegex.replace(s, "$1")
    s = MdLeadRegex.replace(s, "")
    s = s.replace("**", "").replace("__", "").replace("~~", "").replace("`", "")
    s = MdInlineEmphasisRegex.replace(s, "$1")
    return CollapseWsRegex.replace(s, " ").trim()
}

private fun isAbbreviationDot(line: String, dotIndex: Int): Boolean {
    if (dotIndex <= 0) return false
    var start = dotIndex - 1
    while (start > 0 && (line[start - 1].isLetter() || line[start - 1] == '.')) start--
    val token = line.substring(start, dotIndex).lowercase(Locale.ROOT)
    if (token in KnownAbbreviations) return true
    // 单字母缩写如 "U.S." 或 "A."
    if (token.length == 1 && token[0] in 'a'..'z') return true
    if (token.contains('.') && token.split('.').all { it.length == 1 && it[0] in 'a'..'z' }) return true
    return false
}

/** 把多行/Markdown 文本拆成干净的句子列表（保留小数、缩写、URL 完整，按中英文句末标点与换行切分）。 */
internal fun splitSentences(text: String): List<String> {
    if (text.isBlank()) return emptyList()
    val out = mutableListOf<String>()
    for (rawLine in text.split('\n', '\r')) {
        val line = cleanMarkdownLine(rawLine)
        if (line.isEmpty()) continue
        val urlRanges = UrlSpanRegex.findAll(line).map { m ->
            var end = m.range.last
            while (end > m.range.first && line[end] in charArrayOf('.', '!', '?', '。', '！', '？', '；', ',', '，', ')', '）', ']', '》', '”')) {
                end--
            }
            m.range.first..end
        }.toList()

        fun inUrl(pos: Int): Boolean = urlRanges.any { pos in it }

        var start = 0
        var i = 0
        while (i < line.length) {
            val ch = line[i]
            val isEnd = when {
                inUrl(i) -> false
                ch == '。' || ch == '！' || ch == '？' || ch == '!' || ch == '?' || ch == '；' -> true
                ch == '.' -> {
                    val prev = if (i > 0) line[i - 1] else ' '
                    val next = if (i + 1 < line.length) line[i + 1] else ' '
                    val isDecimal = prev.isDigit() && next.isDigit()
                    val isEllipsis = prev == '.' || next == '.'
                    val followedByBoundary = i + 1 == line.length || next.isWhitespace() || next in charArrayOf('"', '\'', '”', ')', '）', ']')
                    !isDecimal && !isEllipsis && followedByBoundary && !isAbbreviationDot(line, i)
                }
                else -> false
            }
            if (isEnd) {
                // 吞掉紧跟的闭合引号或括号
                var end = i + 1
                while (end < line.length && line[end] in charArrayOf('”', '"', '’', '\'', ')', '）', ']', '》')) {
                    end++
                }
                val piece = line.substring(start, end).trim().trimEnd('；')
                if (piece.isNotEmpty()) out.add(piece)
                start = end
                i = end
            } else {
                i++
            }
        }
        if (start < line.length) {
            val tail = line.substring(start).trim().trimEnd('；')
            if (tail.isNotEmpty()) out.add(tail)
        }
    }
    return out
}

/** 从文本中挑出第一句不重复标题的句子；若首句仅以未截断标题开头则继续取下一句。 */
internal fun firstNonRepeatingSentence(source: String, rawTitle: String): String {
    if (source.isBlank()) return ""
    val titleTrim = rawTitle.trim()
    val titleTruncated = titleTrim.endsWith("…") || titleTrim.endsWith("...")
    val normTitle = normalizeForTitleCompare(titleTrim)
    for (sentence in splitSentences(source)) {
        val normSentence = normalizeForTitleCompare(sentence)
        if (normSentence.isEmpty()) continue
        if (normTitle.isNotEmpty()) {
            if (normSentence == normTitle) continue
            if (normTitle.startsWith(normSentence)) continue
            if (!titleTruncated && normSentence.startsWith(normTitle)) continue
        }
        return sentence
    }
    return ""
}

/**
 * 列表行的提要第一句（49A / 49B / 49E / 49H）：
 * - 优先取 summary；无 summary 时，非文章依次取用户正文 / 转写 / 备注。
 * - 未提炼出 summary 的文章返回空字符串，绝不退回网页正文或 URL。
 */
internal fun extractExcerpt(record: JSONObject): String {
    val kind = Kind.from(record.str("type"))
    val rawTitle = record.str("title").trim()
    val summary = record.str("summary").trim()
    if (summary.isNotBlank()) {
        return firstNonRepeatingSentence(summary, rawTitle)
    }
    if (kind == Kind.article) return ""
    val body = recordWords(record).trim()
    val transcript = record.str("transcript").trim()
        .takeUnless { record.has("body_text") && body.isEmpty() }.orEmpty()
    val note = record.str("note").trim()
    for (candidate in listOf(body, transcript, note)) {
        if (candidate.isBlank()) continue
        val picked = firstNonRepeatingSentence(candidate, rawTitle)
        if (picked.isNotEmpty()) return picked
    }
    return ""
}

/** 按分类筛出要展示的记录，保持最新收录在前。 */
internal fun filterLibrary(records: List<JSONObject>, tabKey: String): List<JSONObject> {
    val alive = records.filter { it.str("deleted_at").isBlank() && !it.optBoolean("archived") }
    return when (LibraryTab.from(tabKey)) {
        LibraryTab.All -> alive
        LibraryTab.Article -> alive.filter { it.str("type") == Kind.article.name }
        LibraryTab.Idea -> alive.filter { it.str("type") == Kind.idea.name }
        LibraryTab.Task -> alive.filter { it.str("type") == Kind.task.name }
        LibraryTab.Note -> alive.filter { it.str("type") == Kind.note.name }
    }
}

/** 把筛好的记录按收录时间倒序、说话的日期分组，转成可直接给 LazyColumn 渲染的条目。 */
internal fun groupLibrary(
    records: List<JSONObject>,
    now: Instant,
    zone: ZoneId,
    todayLabel: String = "今天",
): List<LibraryEntry> {
    if (records.isEmpty()) return emptyList()
    val ordered = records.sortedByDescending { instantOf(it.captureTime())?.toEpochMilli() ?: Long.MIN_VALUE }
    val out = ArrayList<LibraryEntry>(ordered.size + 8)
    var lastDay = ""
    for (record in ordered) {
        val day = spokenDay(record.captureTime(), now, zone)
        val label = if (day == "今天") todayLabel else day
        if (day != lastDay) {
            out.add(LibraryEntry.Header(label))
            lastDay = day
        }
        out.add(LibraryEntry.Item(record, LibrarySection.DayGroup, headingDay = day))
    }
    return out
}

/**
 * 构建首屏某个分类标签下的完整分组条目（画板 49A / 49B）：
 * - 「全部」：今天要做（逾期最旧在前 -> 今日按时间）+ 其余按收录日期分组（有今天要做时今天叫「今天收的」，否则「今天」），每条只出现一次。
 * - 「待办」：今天要做 / 以后（按提醒时间）/ 没定时间（最新在前，含 proposed）/ 做完的（最新结束在前，含 cancelled）。空组不显示。
 * - 其他类型：按收录日期分组。
 * [pinnedToday] 暂留刚刚点圈完成、正在播离场动效的待办原快照，避免重复或跳位。
 */
internal fun buildLibraryEntries(
    records: List<JSONObject>,
    tab: LibraryTab,
    now: Instant,
    zone: ZoneId,
    pinnedToday: Map<String, JSONObject> = emptyMap(),
    excludeId: String = "",
    doneCollapsed: Boolean = false,
    headlineId: String = "",
): List<LibraryEntry> {
    val visible = records.filter {
        val id = it.str("id")
        it.str("deleted_at").isBlank() && !it.optBoolean("archived") &&
            (excludeId.isEmpty() || id != excludeId)
    }
    val headline = if ((tab == LibraryTab.All || tab == LibraryTab.Task) && headlineId.isNotEmpty()) {
        visible.firstOrNull { it.str("id") == headlineId }
    } else null
    // 海面那条单独放在最前，其余分组规则不变。
    val alive = if (headline == null) visible else visible.filter { it.str("id") != headlineId }
    val aliveIds = alive.mapTo(hashSetOf()) { it.str("id") }
    val scheduleOrder = compareBy<JSONObject>(
        { instantOf(it.str("remind_at"))?.toEpochMilli() ?: Long.MAX_VALUE },
        { it.str("id") },
    )
    fun todayGroup(source: List<JSONObject>): List<JSONObject> {
        val picked = LinkedHashMap<String, JSONObject>()
        for (r in source) {
            if (isTodayTodo(r, now, zone)) picked[r.str("id")] = r
        }
        for ((id, snapshot) in pinnedToday) {
            if (id in aliveIds && id !in picked && (tab != LibraryTab.Task || snapshot.str("type") == Kind.task.name)) {
                picked[id] = snapshot
            }
        }
        return picked.values.sortedWith(scheduleOrder)
    }

    val grouped = when (tab) {
        LibraryTab.All -> {
            val todayTodos = todayGroup(alive)
            val todayIds = todayTodos.mapTo(hashSetOf()) { it.str("id") }
            val out = ArrayList<LibraryEntry>(alive.size + 10)
            if (todayTodos.isNotEmpty()) {
                out.add(LibraryEntry.Header("今天要做"))
                todayTodos.forEach { out.add(LibraryEntry.Item(it, LibrarySection.TodayTodo, headingDay = "今天")) }
            }
            val rest = alive.filter { it.str("id") !in todayIds }
            out.addAll(groupLibrary(rest, now, zone, todayLabel = if (todayTodos.isNotEmpty()) "今天收的" else "今天"))
            out
        }
        LibraryTab.Task -> {
            val tasks = alive.filter { it.str("type") == Kind.task.name }
            val todayTodos = todayGroup(tasks)
            val todayIds = todayTodos.mapTo(hashSetOf()) { it.str("id") }
            val laterTodos = tasks.filter {
                it.str("id") !in todayIds && it.openTask() &&
                    it.str("reminder_state") == "scheduled" && instantOf(it.str("remind_at")) != null
            }.sortedWith(scheduleOrder)
            val laterIds = laterTodos.mapTo(hashSetOf()) { it.str("id") }
            val undatedTodos = tasks.filter {
                it.str("id") !in todayIds && it.str("id") !in laterIds && it.openTask()
            }.sortedWith(
                compareByDescending<JSONObject> { instantOf(it.captureTime())?.toEpochMilli() ?: Long.MIN_VALUE }
                    .thenBy { it.str("id") }
            )
            val doneTodos = tasks.filter {
                it.str("id") !in todayIds && !it.openTask()
            }.sortedWith(
                compareByDescending<JSONObject> { taskFinishedAt(it)?.toEpochMilli() ?: Long.MIN_VALUE }
                    .thenBy { it.str("id") }
            )
            val out = ArrayList<LibraryEntry>(tasks.size + 4)
            if (todayTodos.isNotEmpty()) {
                out.add(LibraryEntry.Header("今天要做"))
                todayTodos.forEach { out.add(LibraryEntry.Item(it, LibrarySection.TodayTodo, headingDay = "今天")) }
            }
            if (laterTodos.isNotEmpty()) {
                out.add(LibraryEntry.Header("以后"))
                laterTodos.forEach { out.add(LibraryEntry.Item(it, LibrarySection.LaterTodo)) }
            }
            if (undatedTodos.isNotEmpty()) {
                out.add(LibraryEntry.Header("没定时间"))
                undatedTodos.forEach { out.add(LibraryEntry.Item(it, LibrarySection.UndatedTodo)) }
            }
            if (doneTodos.isNotEmpty()) {
                out.add(
                    LibraryEntry.Header(
                        label = "做完的",
                        count = doneTodos.size,
                        collapsible = true,
                        collapsed = doneCollapsed,
                        section = LibrarySection.DoneTodo,
                    )
                )
                if (!doneCollapsed) {
                    doneTodos.forEach { out.add(LibraryEntry.Item(it, LibrarySection.DoneTodo)) }
                }
            }
            out
        }
        LibraryTab.Article -> groupLibrary(alive.filter { it.str("type") == Kind.article.name }, now, zone)
        LibraryTab.Idea -> groupLibrary(alive.filter { it.str("type") == Kind.idea.name }, now, zone)
        LibraryTab.Note -> groupLibrary(alive.filter { it.str("type") == Kind.note.name }, now, zone)
    }
    return if (headline == null) grouped
    else listOf(LibraryEntry.Item(headline, LibrarySection.SeaHeadline, headingDay = "今天")) + grouped
}

/**
 * 「收下飞进第一行」时新记录还没进列表：找出它插进去后占的是现在哪一条的位置。
 * [next] 是加上新记录后的条目，[currentKeys] 是屏幕上现有条目的键；找不到返回 null。
 */
internal fun landingSlotKey(next: List<LibraryEntry>, currentKeys: Set<String>, newId: String): String? {
    val index = next.indexOfFirst { it is LibraryEntry.Item && it.record.str("id") == newId }
    if (index < 0) return null
    val above = next.getOrNull(index - 1)
    // 新记录带来了自己的小标题时，它落在原来下一条记录的位置；否则顶掉紧跟着的那个条目。
    val newHeader = above is LibraryEntry.Header && above.key !in currentKeys
    return next.drop(index + 1).firstOrNull { it.key in currentKeys && (!newHeader || it is LibraryEntry.Item) }?.key
}

/** 在后台线程一次性把分组条目与每行的提要、日期时间、分类、判断维度和读屏文案全部算好。 */
internal fun buildPrecomputedEntries(
    records: List<JSONObject>,
    tab: LibraryTab,
    now: Instant,
    zone: ZoneId,
    paired: Boolean,
    pendingByItem: Map<String, List<Pending>>,
    conflicts: Set<String>,
    messagesByItem: Map<String, List<JSONObject>>,
    pinnedToday: Map<String, JSONObject> = emptyMap(),
    visualDoneIds: Set<String> = emptySet(),
    excludeId: String = "",
    doneCollapsed: Boolean = false,
    headlineId: String = "",
): List<LibraryEntry> {
    val raw = buildLibraryEntries(records, tab, now, zone, pinnedToday, excludeId, doneCollapsed, headlineId)
    return raw.map { entry ->
        when (entry) {
            is LibraryEntry.Header -> entry
            is LibraryEntry.Item -> {
                val r = entry.record
                val id = r.str("id")
                val sync = recordSync(r, pendingByItem[id].orEmpty(), id in conflicts)
                val msgs = messagesByItem[id].orEmpty()
                val rounds = roundsCount(r, msgs)
                val row = buildRowModel(
                    record = r,
                    now = now,
                    zone = zone,
                    paired = paired,
                    sync = sync,
                    rounds = rounds,
                    messages = msgs,
                    completing = id in visualDoneIds,
                    section = entry.section,
                    headingDay = entry.headingDay,
                )
                LibraryEntry.Item(r, entry.section, entry.headingDay, row)
            }
        }
    }
}

/** 页库与搜索行的展示标题（第 50—51 页）：不强加书名号或引号；无文字标题的纯语音显示时长。 */
internal fun rowTitle(record: JSONObject): String {
    val title = record.str("title").trim()
    val duration = record.optLong("voice_duration")
    if (record.str("audio_id").isNotBlank() && duration > 0L &&
        (title.isBlank() || title == "语音记录") && record.str("transcript").isBlank()
    ) {
        return "一段 ${formatVoiceDuration(duration)} 的语音"
    }
    return title.ifBlank { record.str("original_text").trim().ifBlank { "没有标题的一页" } }
}

/** 标题以书名号或中文左引号开头时，向左微探让首字对齐。 */
internal fun hangsLeft(title: String): Boolean = title.startsWith("《") || title.startsWith("“")

/** 行副标题和是否需要强调色提醒（逾期、失败、冲突）。 */
internal data class RowNote(val text: String, val attention: Boolean = false)

/** 从想法对话或已提炼摘要里抽一行简短续想线索（没有真实内容时返回空字符串，绝不编造）。 */
internal fun extractIdeaTrail(record: JSONObject, messages: List<JSONObject>, rawTitle: String, excerpt: String): String {
    if (Kind.from(record.str("type")) != Kind.idea) return ""
    val latestAssistant = messages.lastOrNull { it.str("role") == "assistant" && it.str("text").isNotBlank() }?.str("text").orEmpty()
    val latestUser = messages.lastOrNull { it.str("role") == "user" && it.str("text").isNotBlank() }?.str("text").orEmpty()
    val source = latestAssistant.ifBlank { latestUser }
    if (source.isBlank()) return ""
    val picked = firstNonRepeatingSentence(source, rawTitle)
    if (picked.isBlank() || repeats(excerpt, picked)) return ""
    return "续：$picked"
}

/** 后台预计算单条记录的完整行渲染模型。 */
internal fun buildRowModel(
    record: JSONObject,
    now: Instant,
    zone: ZoneId,
    paired: Boolean,
    sync: RecordSync,
    rounds: Int = 0,
    messages: List<JSONObject> = emptyList(),
    completing: Boolean = false,
    section: LibrarySection = LibrarySection.DayGroup,
    headingDay: String = "",
): ListRowModel {
    val id = record.str("id")
    val kind = Kind.from(record.str("type"))
    val title = rowTitle(record)
    val done = completing || record.done()
    val cancelled = record.str("reminder_state") == "cancelled"
    // 已完成/取消的待办收起提要，保持单行收尾感；其余正常提炼。
    val excerpt = if (kind == Kind.task && (done || cancelled)) "" else extractExcerpt(record)

    val hasDigest = kind == Kind.article && (
        record.hasReadingAnalysis() ||
            record.str("summary").isNotBlank() ||
            record.objects("assessments").isNotEmpty() ||
            points(record) > 0
        )
    val unread = hasDigest && !record.optBoolean("archived") && record.unread()
    val isReadArticle = hasDigest && !unread

    val taskState: TaskVisualState? = if (kind == Kind.task) {
        val eff = if (completing) "completed" else record.str("reminder_state")
        when (eff) {
            "completed" -> TaskVisualState.Done
            "cancelled" -> TaskVisualState.Cancelled
            "proposed" -> TaskVisualState.Proposed
            "scheduled" -> {
                val at = instantOf(record.str("remind_at"))
                when {
                    at == null -> TaskVisualState.Undated
                    !at.isAfter(now) -> TaskVisualState.Overdue
                    else -> TaskVisualState.Scheduled
                }
            }
            else -> TaskVisualState.Undated
        }
    } else null

    val proposedInstant = if (taskState == TaskVisualState.Proposed) instantOf(record.str("proposed_at")) else null
    val canConfirmTime = taskState == TaskVisualState.Proposed && proposedInstant != null && proposedInstant.isAfter(now)
    val proposedAt = if (canConfirmTime) record.str("proposed_at") else ""
    val proposedZone = if (canConfirmTime) effectiveRecordZone(record, zone).id else ""

    val voiceDuration = record.optLong("voice_duration")
    val voiceDurationLabel = if (record.str("audio_id").isNotBlank() && voiceDuration > 0L) {
        formatVoiceDuration(voiceDuration)
    } else ""

    val nonAudioAtts = record.objects("attachments").filter { it.str("kind") != "audio" }
    val imageAtts = nonAudioAtts.filter { it.str("kind") == "image" }
    val fileAtts = nonAudioAtts.filter { it.str("kind") == "file" }
    val thumbAttachmentId = imageAtts.firstOrNull()?.str("id").orEmpty()
    val firstFileName = fileAtts.firstOrNull()?.str("filename")?.trim().orEmpty()
        .ifBlank { if (fileAtts.isNotEmpty()) "附件" else "" }

    // 传到服务器之后才真的在想，没传上去时不说「思考中」。
    val isThinking = kind == Kind.idea && paired && sync == RecordSync.Synced &&
        record.str("processing_mode") == "think" &&
        record.str("processing_state") in listOf("queued", "running", "retrying") &&
        !(record.str("audio_id").isNotBlank() && record.str("transcript").isBlank())

    val ideaTrail = if (kind == Kind.idea && rounds > 0) extractIdeaTrail(record, messages, record.str("title"), excerpt) else ""
    val localOnly = !paired && sync == RecordSync.Local && !(record.str("audio_id").isNotBlank() && record.str("transcript").isBlank())
    val pendingVoiceProposalCount = record.objects("voice_proposals").count { it.str("status") == "pending" }

    val meta = libraryNote(
        record = record,
        now = now,
        zone = zone,
        paired = paired,
        sync = sync,
        rounds = rounds,
        completing = completing,
        section = section,
        headingDay = headingDay,
    )
    val category = articleCategory(record)
    val judgements = articleJudgements(record)
    val judgementSummary = articleJudgementSummary(judgements)
    val a11y = rowAccessibilityText(
        kind = kind,
        title = title,
        note = meta.text,
        done = done,
        excerpt = excerpt,
        category = category,
        judgements = judgements,
        unread = unread,
        rounds = rounds,
        ideaTrail = ideaTrail,
        imageCount = imageAtts.size,
        firstFileName = firstFileName,
        fileCount = fileAtts.size,
        pendingVoiceProposalCount = pendingVoiceProposalCount,
    )
    return ListRowModel(
        id = id,
        kind = kind,
        title = title,
        excerpt = excerpt,
        meta = meta,
        category = category,
        judgements = judgements,
        judgementSummary = judgementSummary,
        done = done,
        canComplete = kind == Kind.task && record.openTask() && !completing,
        canReopen = kind == Kind.task && record.done() && !completing,
        accessibility = a11y,
        unread = unread,
        isReadArticle = isReadArticle,
        taskState = taskState,
        canConfirmTime = canConfirmTime,
        proposedAt = proposedAt,
        proposedZone = proposedZone,
        voiceDurationLabel = voiceDurationLabel,
        discussionRounds = rounds,
        ideaTrail = ideaTrail,
        isThinking = isThinking,
        thumbAttachmentId = thumbAttachmentId,
        imageCount = imageAtts.size,
        firstFileName = firstFileName,
        fileCount = fileAtts.size,
        localOnly = localOnly,
        pendingVoiceProposalCount = pendingVoiceProposalCount,
    )
}

/** 列表与搜索行的读屏文案：类型、未读状态、标题、提要、日期时间与状态、文章分类、判断维度、附件与续想线索。 */
internal fun rowAccessibilityText(
    kind: Kind,
    title: String,
    note: String,
    done: Boolean,
    excerpt: String = "",
    category: String = "",
    judgements: List<JudgementMark> = emptyList(),
    unread: Boolean = false,
    rounds: Int = 0,
    ideaTrail: String = "",
    imageCount: Int = 0,
    firstFileName: String = "",
    fileCount: Int = 0,
    pendingVoiceProposalCount: Int = 0,
): String {
    val prefix = when (kind) {
        Kind.task -> if (done) "待办，已完成" else "待办，未完成"
        Kind.article -> if (unread) "阅读，未读" else "阅读"
        else -> kindWord(kind)
    }
    return buildList {
        add(prefix)
        if (title.isNotBlank()) add(title)
        if (excerpt.isNotBlank()) add(excerpt)
        if (category.isNotBlank()) add("分类：$category")
        if (note.isNotBlank()) add(note)
        if (pendingVoiceProposalCount > 0) {
            add(if (pendingVoiceProposalCount > 1) "有 $pendingVoiceProposalCount 处改动待确认" else "有一处改动待确认")
        }
        if (rounds > 0 && "聊过" !in note) add("聊过 $rounds 轮")
        if (ideaTrail.isNotBlank()) add(ideaTrail)
        if (imageCount > 0 && "张图" !in note && "照片" !in note) add("带 $imageCount 张图片")
        if (fileCount > 0 && firstFileName.isNotBlank() && firstFileName !in note) {
            add(if (fileCount == 1) "附件：$firstFileName" else "附件：$firstFileName 等 $fileCount 个文件")
        }
        if (judgements.isNotEmpty()) add("判断：${judgements.joinToString("，") { it.text }}")
    }.joinToString("，")
}

/**
 * 列表每行的日期时间与状态说明（49A / 49B / 49E / 49H）：
 * - 始终带日期与 24 小时时间（同年「12月24日 14:32」，跨年带年份）；
 * - 待办按状态显示提醒时间 / 逾期还没做（锈红）/ 待确认询问语 / 收下时间 / 做完或取消时间；
 * - 去掉「N 条要点」，状态接在「，」后，故障/冲突/逾期保持锈红。
 */
internal fun libraryNote(
    record: JSONObject,
    now: Instant,
    zone: ZoneId,
    paired: Boolean,
    sync: RecordSync,
    rounds: Int = 0,
    completing: Boolean = false,
    section: LibrarySection = LibrarySection.DayGroup,
    headingDay: String = "",
): RowNote {
    val parts = mutableListOf<String>()
    var attention = false
    val kind = Kind.from(record.str("type"))
    val state = recordState(record, paired)
    val effectiveState = if (completing) "completed" else record.str("reminder_state")
    val captureInstant = instantOf(record.captureTime())
    val captureStamp = captureInstant?.let { formatListDateTime(it, now, zone) }.orEmpty()

    // 1. 主日期时间片段
    if (kind == Kind.task) {
        val taskZone = effectiveRecordZone(record, zone)
        when (effectiveState) {
            "completed" -> {
                val finished = if (completing) now else taskExplicitFinishedAt(record)
                when {
                    finished != null -> parts += "${formatListDateTime(finished, now, zone)} 做完"
                    captureStamp.isNotBlank() -> {
                        parts += captureStamp
                        parts += "做完了"
                    }
                    else -> parts += "做完了"
                }
            }
            "cancelled" -> {
                val finished = taskExplicitFinishedAt(record)
                when {
                    finished != null -> parts += "${formatListDateTime(finished, now, zone)} 取消"
                    captureStamp.isNotBlank() -> {
                        parts += captureStamp
                        parts += "取消了"
                    }
                    else -> parts += "取消了"
                }
            }
            "scheduled" -> {
                val at = instantOf(record.str("remind_at"))
                when {
                    at == null -> if (captureStamp.isNotBlank()) parts += "$captureStamp 收下"
                    !at.isAfter(now) -> {
                        parts += "${TodoTime.relative(at, now, taskZone)} · ${formatListDateTime(at, now, taskZone)}"
                        attention = true
                    }
                    else -> parts += "${formatListDateTime(at, now, taskZone)} 提醒"
                }
            }
            "proposed" -> {
                val proposed = instantOf(record.str("proposed_at"))
                parts += when {
                    proposed == null -> "时间待确认"
                    !proposed.isAfter(now) -> "建议时间已过，换个时间"
                    else -> "按 ${formatListDateTime(proposed, now, taskZone)} 提醒？"
                }
            }
            else -> {
                if ((record.optJSONArray("ambiguous_times")?.length() ?: 0) > 0) {
                    parts += "待确认时段"
                } else if (captureStamp.isNotBlank()) {
                    parts += "$captureStamp 收下"
                }
            }
        }
    } else if (captureStamp.isNotBlank()) {
        parts += captureStamp
    }

    // 2. 状态片段（跟在日期时间之后，以「 · 」或「，」分隔）
    if (record.str("audio_id").isNotBlank() && record.str("transcript").isBlank()) {
        when {
            record.str("transcript_state") == "failed" -> {
                parts += "转写没成功"
                attention = true
            }
            !paired -> parts += "仅存本机，连接后可转写"
            sync == RecordSync.Synced -> parts += "正在转写…"
            sync == RecordSync.Pending -> parts += "等上传，上传后转写"
            else -> parts += "正在转写…"
        }
    } else {
        when (kind) {
            Kind.article -> {
                val hasDigest = record.hasReadingAnalysis() ||
                    record.str("summary").isNotBlank() ||
                    record.objects("assessments").isNotEmpty() ||
                    points(record) > 0
                when {
                    record.str("extraction_state") == "failed" -> {
                        parts += "正文没读到"
                        attention = true
                    }
                    record.str("processing_state") == "failed" -> {
                        parts += "提炼没成功"
                        attention = true
                    }
                    hasDigest -> Unit // 未读由行内「未读」标识与亮墨呈现，已读省略冗余「看过了」
                    state.isNotBlank() -> parts += state
                }
            }
            Kind.task -> {
                // 聊过 N 轮由行内专属结构（row.discussionRounds）呈现，避免与 meta 重复渲染
                Unit
            }
            Kind.idea -> {
                // 聊过 N 轮与「思考中…」由行内专属结构呈现，仅在非思考态异常时补充
                if (record.str("processing_state") == "failed") {
                    parts += "思考没成功"
                    attention = true
                } else if (!paired && state == "连接后可思考") parts += state
            }
            Kind.note -> {
                if (record.str("processing_state") == "failed") {
                    parts += "处理没成功"
                    attention = true
                } else if (state.isNotBlank() && !state.startsWith("转写") && (state != "思考中…" || sync == RecordSync.Synced)) {
                    parts += state
                }
            }
        }
    }

    if (record.optBoolean("archived")) parts += "已归档"
    if (record.optBoolean("bookmarked")) parts += "已加书签"
    when (sync) {
        RecordSync.Conflict -> {
            parts += "两边改得不一样"
            attention = true
        }
        RecordSync.Failed -> {
            parts += "没传上去"
            attention = true
        }
        RecordSync.Pending -> if (paired && parts.none { "上传" in it }) parts += "等上传"
        else -> Unit
    }
    return RowNote(parts.distinct().joinToString(" · "), attention)
}

private fun attachmentSummary(record: JSONObject): String? {
    val nonAudio = record.objects("attachments").filter { it.str("kind") != "audio" }
    val images = nonAudio.count { it.str("kind") == "image" }
    val files = nonAudio.count { it.str("kind") == "file" }
    return when {
        images > 0 && files > 0 -> "带 $images 张照片和 $files 个文件"
        images > 0 -> "带 $images 张照片"
        files > 0 -> "带 $files 个文件"
        else -> null
    }
}

/** 空白切分关键词，保留原词序并去重。 */
internal fun queryTokens(query: String): List<String> =
    query.trim().split(Regex("\\s+")).filter { it.isNotBlank() }.distinct()

/** 找出正文里命中查询词的所有区间（忽略大小写，合并重叠区间）。 */
internal fun matchRanges(text: String, query: String): List<IntRange> {
    if (text.isEmpty()) return emptyList()
    val tokens = queryTokens(query).sortedByDescending { it.length }
    if (tokens.isEmpty()) return emptyList()
    val raw = mutableListOf<IntRange>()
    for (token in tokens) {
        var index = text.indexOf(token, startIndex = 0, ignoreCase = true)
        while (index >= 0) {
            raw.add(index until (index + token.length))
            index = text.indexOf(token, startIndex = index + token.length, ignoreCase = true)
        }
    }
    if (raw.isEmpty()) return emptyList()
    raw.sortWith(compareBy<IntRange> { it.first }.thenBy { it.last })
    val merged = mutableListOf<IntRange>()
    for (range in raw) {
        val last = merged.lastOrNull()
        if (last != null && range.first <= last.last + 1) {
            merged[merged.lastIndex] = last.first..maxOf(last.last, range.last)
        } else {
            merged.add(range)
        }
    }
    return merged
}

/** 搜索结果里的一条。本机命中与服务器命中统一成这一种结构，复用四段式行展示。 */
internal data class SearchHit(
    val key: String,
    val itemId: String,
    val title: String,
    val subtitle: String,
    val kind: Kind = Kind.note,
    val done: Boolean = false,
    val snapshotId: String = "",
    val paragraphId: String = "",
    val messageId: String = "",
    val externalRef: String = "",
    val fromServer: Boolean = false,
    val excerpt: String = "",
    val meta: RowNote = RowNote(""),
    val category: String = "",
    val judgements: List<JudgementMark> = emptyList(),
)

/** 在本机记录与缓存消息里即时搜索（含已归档，排除已删除）。 */
/** 已清空的正文保留为空。仅在旧缓存缺字段时回到最初记下的文字。 */
internal fun recordWords(record: JSONObject): String =
    if (record.has("body_text")) record.str("body_text")
    else record.str("original_text")

internal fun localSearch(
    records: List<JSONObject>,
    messagesByItem: Map<String, List<JSONObject>>,
    query: String,
    now: Instant,
    zone: ZoneId,
    checkActive: () -> Unit = {}
): List<SearchHit> {
    val trimmed = query.trim()
    if (trimmed.isEmpty()) return emptyList()
    val tokens = queryTokens(trimmed)
    val scored = mutableListOf<Pair<Int, SearchHit>>()
    for (record in records) {
        checkActive()
        if (record.str("deleted_at").isNotBlank()) continue
        val id = record.str("id")
        val title = rowTitle(record)
        val note = record.str("note")
        val body = recordWords(record)
        val summary = record.str("summary")
        val transcript = record.str("transcript").takeUnless { record.has("body_text") && recordWords(record).isBlank() }.orEmpty()
        val url = record.str("source_url")
        val keyPoints = record.optJSONArray("key_points")?.let { arr ->
            (0 until arr.length()).mapNotNull { arr.optString(it).takeIf(String::isNotBlank) }
        }.orEmpty()
        val paragraphs = record.objects("paragraphs")
        val messages = messagesByItem[id].orEmpty()

        val corpus = buildString {
            append(record.str("title")).append(' ')
            append(note).append(' ')
            append(body).append(' ')
            append(summary).append(' ')
            append(transcript).append(' ')
            append(url).append(' ')
            keyPoints.forEach { append(it).append(' ') }
            paragraphs.forEach { append(it.str("text")).append(' ') }
            messages.forEach { append(it.str("text")).append(' ') }
        }
        if (!tokens.all { corpus.contains(it, ignoreCase = true) }) continue

        val hitTitle = tokens.any { record.str("title").contains(it, ignoreCase = true) }
        val hitNote = note.isNotBlank() && tokens.any { note.contains(it, ignoreCase = true) }
        val hitPoint = keyPoints.firstOrNull { kp -> tokens.any { kp.contains(it, ignoreCase = true) } }
        val hitParagraph = paragraphs.firstOrNull { p -> tokens.any { p.str("text").contains(it, ignoreCase = true) } }
        val hitMessage = messages.firstOrNull { m -> tokens.any { m.str("text").contains(it, ignoreCase = true) } }
        val hitBody = listOf(body, summary, transcript).firstOrNull { field ->
            field.isNotBlank() && !repeats(record.str("title"), field) && tokens.any { field.contains(it, ignoreCase = true) }
        }

        val score = when {
            record.str("title").contains(trimmed, ignoreCase = true) -> 100
            hitTitle -> 85
            hitNote -> 70
            hitPoint != null -> 65
            hitBody != null -> 60
            hitParagraph != null -> 50
            hitMessage != null -> 45
            else -> 30
        }

        val matchedPassage = when {
            hitNote -> "补充里写着：${excerpt(note, tokens)}"
            hitPoint != null && !hitTitle -> "要点：${excerpt(hitPoint, tokens)}"
            hitParagraph != null && !hitTitle -> excerpt(hitParagraph.str("text"), tokens)
            hitMessage != null && !hitTitle -> "聊过的内容：${excerpt(hitMessage.str("text"), tokens)}"
            hitBody != null && !hitTitle -> excerpt(hitBody, tokens)
            else -> ""
        }
        val baseSubtitle = matchedPassage.ifBlank {
            searchMetaLine(record, now, zone, messages.count { it.str("role") == "user" })
        }
        val subtitle = if (record.optBoolean("archived") && "已归档" !in baseSubtitle) {
            "已归档，$baseSubtitle"
        } else baseSubtitle
        val rowExcerpt = matchedPassage.ifBlank { extractExcerpt(record) }
        val rowMeta = libraryNote(
            record = record,
            now = now,
            zone = zone,
            paired = true,
            sync = RecordSync.Local,
            rounds = roundsCount(record, messages),
        )

        scored += score to SearchHit(
            key = "local:$id",
            itemId = id,
            title = title,
            subtitle = subtitle,
            kind = Kind.from(record.str("type")),
            done = record.done(),
            snapshotId = if (hitParagraph != null && !hitTitle) record.str("snapshot_id_cached").ifBlank { record.str("snapshot_id") } else "",
            paragraphId = if (hitParagraph != null && !hitTitle) hitParagraph.str("id") else "",
            messageId = if (hitMessage != null && !hitTitle && hitParagraph == null) hitMessage.str("id") else "",
            excerpt = rowExcerpt,
            meta = rowMeta,
            category = articleCategory(record),
            judgements = articleJudgements(record),
        )
    }
    return scored.sortedByDescending { it.first }.map { it.second }
}

private fun excerpt(text: String, tokens: List<String>, maxLen: Int = 56): String {
    val clean = text.replace(Regex("\\s+"), " ").trim()
    if (clean.length <= maxLen) return clean
    val pos = tokens.mapNotNull { clean.indexOf(it, ignoreCase = true).takeIf { i -> i >= 0 } }.minOrNull() ?: 0
    val start = (pos - 12).coerceAtLeast(0)
    val end = (start + maxLen).coerceAtMost(clean.length)
    val prefix = if (start > 0) "…" else ""
    val suffix = if (end < clean.length) "…" else ""
    return prefix + clean.substring(start, end) + suffix
}

private fun searchMetaLine(record: JSONObject, now: Instant, zone: ZoneId, rounds: Int): String {
    val day = spokenDay(record.captureTime(), now, zone)
    val parts = mutableListOf<String>()
    when (Kind.from(record.str("type"))) {
        Kind.article -> {
            parts += if (record.unread()) "${day}收的" else "${day}看过"
            if (record.optBoolean("archived")) parts += "已归档"
        }
        Kind.idea -> {
            parts += day
            if (rounds > 0) parts += "聊过 $rounds 轮"
            if (record.optBoolean("archived")) parts += "已归档"
        }
        Kind.task -> {
            parts += day
            when (record.str("reminder_state")) {
                "completed" -> parts += "做完了"
                "cancelled" -> parts += "取消了"
                "scheduled" -> instantOf(record.str("remind_at"))?.let { parts += "${TodoTime.headline(it, now, recordZone(record))} 提醒" }
            }
            if (record.optBoolean("archived")) parts += "已归档"
        }
        Kind.note -> {
            parts += if (record.str("audio_id").isNotBlank()) "${day}说的" else day
            attachmentSummary(record)?.let { parts += it }
            if (record.optBoolean("archived")) parts += "已归档"
        }
    }
    return parts.distinct().joinToString("，")
}

/** 合并服务器返回和本机搜索结果：同一条记录保留最先命中的那一条，不重复显示。 */
internal fun mergeSearchHits(
    remote: List<JSONObject>,
    local: List<SearchHit>,
    recordsById: Map<String, JSONObject>,
    now: Instant,
    zone: ZoneId
): List<SearchHit> {
    val seen = hashSetOf<String>()
    val out = mutableListOf<SearchHit>()
    remote.forEachIndexed { idx, hit ->
        val id = hit.str("item_id")
        val record = recordsById[id]
        if (record != null && record.has("body_text") && recordWords(record).isBlank() &&
            hit.str("field") in setOf("body", "transcript")) return@forEachIndexed
        if (id.isNotBlank() && !seen.add(id)) return@forEachIndexed
        val rawTitle = hit.str("title").ifBlank { record?.str("title").orEmpty() }
        val displayTitle = if (record != null) rowTitle(record) else rawTitle.ifBlank { "没有标题的一页" }
        val snippet = hit.str("snippet").replace(Regex("\\s+"), " ").trim()
        val archived = hit.optBoolean("archived") || (record?.optBoolean("archived") == true)
        val matchedPassage = if (snippet.isNotBlank() && !repeats(rawTitle, snippet)) when (hit.str("field")) {
            "note" -> "补充里写着：$snippet"
            "message" -> "聊过的内容：$snippet"
            "analysis" -> "提炼：$snippet"
            else -> snippet
        } else ""
        val baseSubtitle = when {
            matchedPassage.isNotBlank() -> matchedPassage
            record != null -> searchMetaLine(record, now, zone, 0)
            else -> buildList {
                if (hit.str("captured_at").isNotBlank()) add(spokenDay(hit.str("captured_at"), now, zone))
                if (archived) add("已归档")
            }.joinToString("，")
        }
        val subtitle = if (archived && "已归档" !in baseSubtitle) {
            if (baseSubtitle.isBlank()) "已归档" else "已归档，$baseSubtitle"
        } else baseSubtitle
        val hitKind = Kind.from(record?.str("type")?.ifBlank { hit.str("item_type") } ?: hit.str("item_type"))
        val rowExcerpt = matchedPassage.ifBlank { record?.let(::extractExcerpt).orEmpty() }
        val rowMeta = if (record != null) {
            libraryNote(record, now, zone, paired = true, sync = RecordSync.Synced)
        } else {
            val stamp = instantOf(hit.str("captured_at"))?.let { formatListDateTime(it, now, zone) }.orEmpty()
            RowNote(listOfNotNull(stamp.takeIf(String::isNotBlank), if (archived) "已归档" else null).joinToString("，"))
        }
        out += SearchHit(
            key = "remote:${id.ifBlank { idx.toString() }}",
            itemId = id,
            title = displayTitle,
            subtitle = subtitle,
            kind = hitKind,
            done = record?.done() == true,
            snapshotId = hit.str("snapshot_id"),
            paragraphId = hit.str("paragraph_id"),
            messageId = hit.str("message_id"),
            externalRef = hit.str("external_ref"),
            fromServer = true,
            excerpt = rowExcerpt,
            meta = rowMeta,
            category = record?.let(::articleCategory).orEmpty(),
            judgements = record?.let(::articleJudgements).orEmpty(),
        )
    }
    for (hit in local) {
        if (hit.itemId.isBlank() || seen.add(hit.itemId)) out += hit
    }
    return out
}

/** 读写最近搜索记录，与旧界面共用 `recent_searches` 元数据键。 */
internal fun decodeRecentSearches(raw: String): List<String> = runCatching {
    val array = JSONArray(raw)
    (0 until array.length()).mapNotNull { array.optString(it).trim().takeIf(String::isNotBlank) }.distinct().take(5)
}.getOrDefault(emptyList())

internal fun prependRecentSearch(existing: List<String>, term: String): List<String> {
    val clean = term.trim()
    if (clean.isEmpty()) return existing
    return (listOf(clean) + existing.filter { it != clean }).take(5)
}

/** 从路由参数判断是已存的问题 ID，还是带过来的预填问题文字。 */
internal fun isQuestionId(param: String, hasStored: Boolean): Boolean {
    if (param.isBlank()) return false
    if (hasStored) return true
    return runCatching { UUID.fromString(param).toString().equals(param, ignoreCase = true) }.getOrDefault(false)
}

/** 根据引用字段决定要跳去哪一页：段落快照、对话还是记录详情。 */
internal fun citationRoute(citation: JSONObject): String? {
    val itemId = citation.str("item_id")
    if (itemId.isBlank()) return null
    val paragraphId = citation.str("paragraph_id")
    if (paragraphId.isNotBlank()) return "snapshot:$itemId/${citation.str("snapshot_id")}|$paragraphId"
    if (citation.str("message_id").isNotBlank()) return "talk:$itemId"
    return "detail:$itemId"
}

/** 索问结果顶部的一句阅读范围说明，照实说翻了多少页、有没有查知识库。 */
internal fun askScopeLine(question: JSONObject): String {
    val scope = question.optJSONObject("read_scope") ?: return ""
    val items = scope.optInt("items_read", 0)
    val knowledge = scope.optInt("knowledge_read", 0)
    val note = scope.str("note").trim()
    return when {
        items > 0 -> buildString {
            append("翻了 $items 页记录")
            append(if (knowledge > 0) "，也查了 $knowledge 份知识库" else "，没查知识库")
        }
        note.isNotBlank() -> note
        else -> ""
    }
}

/** 索问答案里的文字和内嵌引用编号 [1] [2] 拆成段落片段。 */
internal sealed interface AnswerSegment {
    class Text(val value: String) : AnswerSegment
    class Cite(val number: Int) : AnswerSegment
}

private val CiteRegex = Regex("""\[(\d+)]""")

internal fun parseAnswerSegments(answer: String): List<AnswerSegment> {
    if (answer.isBlank()) return emptyList()
    val out = mutableListOf<AnswerSegment>()
    var cursor = 0
    for (match in CiteRegex.findAll(answer)) {
        if (match.range.first > cursor) {
            out += AnswerSegment.Text(answer.substring(cursor, match.range.first))
        }
        val num = match.groupValues[1].toIntOrNull()
        if (num != null && num > 0) out += AnswerSegment.Cite(num)
        else out += AnswerSegment.Text(match.value)
        cursor = match.range.last + 1
    }
    if (cursor < answer.length) out += AnswerSegment.Text(answer.substring(cursor))
    return out
}

/** 44E 答不上来时，点「记成待办」后生成的待办标题。只从问题本身提炼，不编造事实。 */
/** 可靠的首句标点后断行，紧邻的出处留在这一句。 */
internal fun answerLead(text: String): Pair<String, String> {
    val end = Regex("""[。！？]+(?:\s*\[\d+])*""").find(text)?.range?.last?.plus(1)
        ?: return text to ""
    return text.substring(0, end).trim() to text.substring(end).trim()
}

internal fun gapTodoTitle(question: String): String {
    val clean = question.trim().trimEnd('？', '?', '。', '.')
    if (clean.isBlank()) return "补记一条缺少依据的事"
    return if (clean.length <= 24) "确认：$clean" else "确认：${clean.take(24)}…"
}

/** 批量读取全部已同步消息及未上传的本机消息，避免列表滚动时逐行查库。 */
internal fun loadMessagesByItem(store: Store, queue: List<Pending>): Map<String, List<JSONObject>> {
    val grouped = HashMap<String, MutableList<JSONObject>>()
    val seen = HashSet<String>()
    for (msg in store.readPrefix("message:")) {
        val itemId = msg.str("item_id")
        if (itemId.isBlank()) continue
        seen.add(msg.str("id"))
        grouped.getOrPut(itemId) { mutableListOf() }.add(msg)
    }
    val pendingTargets = queue.filter { it.kind == "message" }.map { it.target }.distinct()
    for (target in pendingTargets) {
        for (msg in store.readPrefix("local_message:$target:")) {
            if (!msg.withdrawnTalk() && seen.add(msg.str("id"))) {
                grouped.getOrPut(target) { mutableListOf() }.add(msg)
            }
        }
    }
    return grouped
}

internal fun roundsCount(record: JSONObject, messages: List<JSONObject>): Int {
    val localRounds = messages.count { it.str("role") == "user" }
    if (localRounds > 0) return localRounds
    val total = record.optJSONObject("conversation")?.optInt("message_count") ?: 0
    return if (total > 0) (total + 1) / 2 else 0
}
