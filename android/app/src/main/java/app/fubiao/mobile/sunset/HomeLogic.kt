package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import kotlin.math.exp

/** 第 52 页：列表顶部下拉进入搜索的触发阈值与最大阻尼位移（dp）。 */
internal const val PullToSearchTriggerDp = 68f
internal const val PullToSearchMaxDp = 108f

/** 下拉搜索的弹性阻尼映射：原始下拉距离（dp）转为柔和的视觉位移（dp）。 */
internal fun pullSearchDampedDp(rawPullDp: Float): Float {
    if (rawPullDp <= 0f) return 0f
    return (PullToSearchMaxDp * (1f - exp(-rawPullDp / 120f))).coerceIn(0f, PullToSearchMaxDp)
}

/** 当前阻尼位移是否已跨过进入搜索页的触发线。 */
internal fun pullSearchReady(dampedDp: Float): Boolean = dampedDp >= PullToSearchTriggerDp

/** 下拉搜索指示胶囊文案。 */
internal fun pullSearchLabel(ready: Boolean): String = if (ready) "松手进入搜索" else "继续下拉，找一页或问一句"

/** 没连过服务器时录音面板里的说明：写清当前类型和怎么结束。连过的在面板里直接选要不要思考。 */
internal fun voiceCaptureBannerText(kind: Kind, cancelling: Boolean, tapped: Boolean = false): String = when {
    cancelling -> if (tapped) "取消录音" else "松开手指，取消录音"
    tapped -> "存为「${kind.label}」"
    else -> "存为「${kind.label}」 · 松手收下"
}

/** 手动选过类型或时间的，录音面板写「存为什么」；没选过类型要等转写后才知道。 */
internal fun voiceKindNote(draft: QuickDraft): String {
    val kind = draft.chosen ?: if (draft.remindAt.isNotEmpty() && !draft.remindOff) Kind.task else null
    return kind?.let { "存为${it.label}" }.orEmpty()
}

/** 输入框里的提示字：收起时说清能写能说，写字时按类型给个开头。 */
internal fun composerHint(voiceAvailable: Boolean, writing: Boolean, chosen: Kind?): String = when {
    !writing && voiceAvailable -> "写一句，或按住说话"
    chosen == Kind.idea -> "想到什么，写下来"
    chosen == Kind.article -> "贴个链接"
    chosen == Kind.task -> "要做什么，什么时候"
    chosen == Kind.note -> "记点什么"
    else -> "写一句，或贴个链接"
}

/** 底部输入纸条显示的文字以及是否使用楷体（有草稿时楷体显示首行）。 */
internal fun homeSlipDisplay(draft: QuickDraft): Pair<String, Boolean> {
    val firstLine = draft.text.lineSequence().firstOrNull { it.isNotBlank() }?.trim()
    if (firstLine != null) return firstLine to true
    if (draft.attachments.isNotEmpty()) {
        val n = draft.attachments.size
        val allAudio = draft.attachments.all { it.kind == "audio" }
        return (if (allAudio) "$n 段录音，还没收下" else "$n 个附件，还没收下") to false
    }
    return "写一句，或贴个链接" to false
}

/** 底部输入纸条的读屏描述：有草稿时明确提示未写完及点按动作。 */
internal fun homeSlipContentDescription(draft: QuickDraft): String {
    val (text, _) = homeSlipDisplay(draft)
    val hasDraft = draft.text.isNotBlank() || draft.attachments.isNotEmpty()
    return if (hasDraft) "没写完：$text。点一下接着写" else "$text。点一下开始写"
}

/** 给标题加上它是什么的记号：文章用书名号，想法用引号，待办和笔记不加。 */
internal fun marked(record: JSONObject): String {
    val title = record.str("title").trim().ifBlank { record.str("original_text").trim().ifBlank { "没有标题的一页" } }
    return when (Kind.from(record.str("type"))) {
        Kind.article -> if (title.startsWith("《")) title else "《$title》"
        Kind.idea -> if (title.startsWith("“")) title else "“$title”"
        else -> title
    }
}

/** 标题以外还写了什么。正文第一行就是标题时，从第二行说起。 */
internal fun remainder(record: JSONObject): String {
    val title = record.str("title").trim()
    val body = record.str("body_text").trim()
    val rest = if (title.isNotEmpty() && body.lineSequence().first().trim() == title) body.substringAfter('\n', "").trim() else body
    return if (repeats(title, rest)) "" else rest
}

/** 大字的字号：短的顶天立地，长的收一收。 */
internal fun headlineSize(text: String): Float = when {
    text.length <= 7 -> 44f
    text.length <= 13 -> 34f
    text.length <= 26 -> 28f
    else -> 24f
}

/** 什么时候记的，用说话的口气：今天、昨天、周三、上周三、11 月 28 日。 */
internal fun spokenDay(value: String, now: Instant, zone: ZoneId): String {
    val at = instantOf(value)?.atZone(zone)?.toLocalDate() ?: return "更早"
    val today = now.atZone(zone).toLocalDate()
    val days = ChronoUnit.DAYS.between(at, today)
    val week = "周" + "一二三四五六日"[at.dayOfWeek.value - 1]
    val monday = today.minusDays(today.dayOfWeek.value - 1L)
    return when {
        days <= 0L -> "今天"
        days == 1L -> "昨天"
        days == 2L -> "前天"
        !at.isBefore(monday) -> week
        !at.isBefore(monday.minusDays(7)) -> "上$week"
        at.year == today.year -> "${at.monthValue} 月 ${at.dayOfMonth} 日"
        else -> "${at.year} 年 ${at.monthValue} 月 ${at.dayOfMonth} 日"
    }
}

/** 「在」后面接时间：汉字开头直接接，数字开头空一格。 */
internal fun joined(time: String): String = if (time.firstOrNull()?.isDigit() == true) "在 $time" else "在$time"

/** 提炼出的要点条数。 */
internal fun points(record: JSONObject): Int = record.optJSONArray("key_points")?.length() ?: 0

/** 文字里写着时间的那一段，用来画朱线。没有把握就返回空，不影响识别本身。 */
internal fun timeSpan(text: String): IntRange? = TimeWords.find(text)?.range

private val Clock = Regex("""[:：]\d{2}|点|(分钟|小时)后""")
internal fun hasExplicitTime(text: String): Boolean =
    timeSpan(text)?.let { Clock.containsMatchIn(text.substring(it)) } == true

private val Asked = Regex("提醒我|记得|别忘了")

/**
 * 没选类型时，这句话该不该当成要提醒的待办。
 * 要么写了钟点，要么明说了提醒；只说「下午开会讨论了预算」不算。
 */
internal fun soundsLikeTask(text: String, now: java.time.ZonedDateTime): Boolean {
    if (Capture.link(text).isNotEmpty() || Capture.suggested(text, now) == null) return false
    val span = timeSpan(text) ?: return Asked.containsMatchIn(text)
    return Clock.containsMatchIn(text.substring(span)) || Asked.containsMatchIn(text)
}

private val TimeWords = Regex("""(\d{1,4}\s*(分钟|小时)后)|((今天|明天|后天)\s*)?(今晚|明晚|明早|凌晨|早上|上午|中午|下午|傍晚|晚上)\s*((\d{1,2}|十二|十一|十|九|八|七|六|五|四|三|两|二|一)\s*([:：]\d{2}|点(半|\d{1,2}分?)?))?|(今天|明天|后天)\s*(\d{1,2}|十二|十一|十|九|八|七|六|五|四|三|两|二|一)\s*([:：]\d{2}|点(半|\d{1,2}分?)?)|\d{1,2}([:：]\d{2}|点(半|\d{1,2}分?)?)""")

/** 海面上显示的五种状态（按规范优先级）。 */
internal enum class SeaHeadlineKind {
    TodayScheduled,
    EarlierOverdue,
    TodayProposed,
    JustDone,
    Quiet,
}

/** 海面上提供的直接动作。 */
internal enum class SeaHeadlineAction {
    Complete,
    Reschedule,
    ConfirmProposed,
    UndoComplete,
}

/** 本次停留首页刚做完的最后一条提醒，离页后清除。 */
internal data class JustDoneReminder(
    val id: String,
    val title: String,
)

/** 海面文字区要展示的一件事。 */
internal data class SeaHeadline(
    val kind: SeaHeadlineKind,
    val label: String,
    val timeText: String = "",
    val title: String,
    val moreCount: Int = 0,
    val actions: List<SeaHeadlineAction> = emptyList(),
    val due: Boolean = false,
    val compact: Boolean = false,
    val recordId: String = "",
    val record: JSONObject? = null,
    val proposedAt: String = "",
    val proposedZone: String = "",
)

/** 海面上的日期小标签：「12 月 25 日  周五」（不用中点拼接）。 */
internal fun seaDateLabel(now: Instant, zone: ZoneId): String {
    val today = now.atZone(zone).toLocalDate()
    val week = "周" + "一二三四五六日"[today.dayOfWeek.value - 1]
    return "${today.monthValue} 月 ${today.dayOfMonth} 日  $week"
}

/**
 * 海面写哪一件事（docs/android-fubiao.md「首页 · 海面写哪一件事」），按五种情况依次取第一个：
 * 1. 今天到点或将到点、没做完的，最早的一条（已过点标「已到期」，due = true）。
 * 2. 前几天就过期的，最近的一条（「昨天到期」或「M 月 d 日到期」，due = true）。
 * 3. 今天还没过的建议时间（「建议时间」，按这个时间提醒 / 改时间）。
 * 4. 本次刚做完且今天没有别的了（「今天的提醒都完成了」和「撤销完成」）。
 * 5. 都没有：日期和「今天没有要提醒的事」，海面缩矮。
 */
internal fun headline(
    records: List<JSONObject>,
    now: Instant,
    zone: ZoneId,
    justDone: JustDoneReminder? = null,
): SeaHeadline {
    val openTasks = records.filter {
        it.str("deleted_at").isBlank() && !it.optBoolean("archived") && it.openTask()
    }

    data class TaskSlot(val record: JSONObject, val at: Instant, val taskZone: ZoneId)

    val todayScheduled = mutableListOf<TaskSlot>()
    val earlierOverdue = mutableListOf<TaskSlot>()
    val todayProposed = mutableListOf<TaskSlot>()

    for (r in openTasks) {
        val state = r.str("reminder_state")
        val taskZone = effectiveRecordZone(r, zone)
        val today = now.atZone(taskZone).toLocalDate()
        when (state) {
            "scheduled" -> {
                val at = instantOf(r.str("remind_at")) ?: continue
                val atDate = at.atZone(taskZone).toLocalDate()
                when {
                    atDate == today -> todayScheduled += TaskSlot(r, at, taskZone)
                    atDate.isBefore(today) -> earlierOverdue += TaskSlot(r, at, taskZone)
                }
            }
            "proposed" -> {
                val at = instantOf(r.str("proposed_at")) ?: continue
                if (at.isAfter(now) && at.atZone(taskZone).toLocalDate() == today) {
                    todayProposed += TaskSlot(r, at, taskZone)
                }
            }
        }
    }

    val urgentTotal = todayScheduled.size + earlierOverdue.size + todayProposed.size

    if (todayScheduled.isNotEmpty()) {
        val picked = todayScheduled.minWith(compareBy<TaskSlot> { it.at.toEpochMilli() }.thenBy { it.record.str("id") })
        val overdue = !picked.at.isAfter(now)
        return SeaHeadline(
            kind = SeaHeadlineKind.TodayScheduled,
            label = if (overdue) "已到期" else "今天的提醒",
            timeText = TodoTime.format(picked.at, picked.taskZone, "HH:mm"),
            title = rowTitle(picked.record),
            moreCount = (urgentTotal - 1).coerceAtLeast(0),
            actions = listOf(SeaHeadlineAction.Complete, SeaHeadlineAction.Reschedule),
            due = overdue,
            compact = false,
            recordId = picked.record.str("id"),
            record = picked.record,
        )
    }

    if (earlierOverdue.isNotEmpty()) {
        val picked = earlierOverdue.minWith(
            compareByDescending<TaskSlot> { it.at.toEpochMilli() }.thenBy { it.record.str("id") }
        )
        val today = now.atZone(picked.taskZone).toLocalDate()
        val atDate = picked.at.atZone(picked.taskZone).toLocalDate()
        val days = ChronoUnit.DAYS.between(atDate, today)
        val label = when {
            days == 1L -> "昨天到期"
            atDate.year == today.year -> "${atDate.monthValue} 月 ${atDate.dayOfMonth} 日到期"
            else -> "${atDate.year} 年 ${atDate.monthValue} 月 ${atDate.dayOfMonth} 日到期"
        }
        return SeaHeadline(
            kind = SeaHeadlineKind.EarlierOverdue,
            label = label,
            timeText = TodoTime.format(picked.at, picked.taskZone, "HH:mm"),
            title = rowTitle(picked.record),
            moreCount = (urgentTotal - 1).coerceAtLeast(0),
            actions = listOf(SeaHeadlineAction.Complete, SeaHeadlineAction.Reschedule),
            due = true,
            compact = false,
            recordId = picked.record.str("id"),
            record = picked.record,
        )
    }

    if (todayProposed.isNotEmpty()) {
        val picked = todayProposed.minWith(compareBy<TaskSlot> { it.at.toEpochMilli() }.thenBy { it.record.str("id") })
        return SeaHeadline(
            kind = SeaHeadlineKind.TodayProposed,
            label = "建议时间",
            timeText = TodoTime.format(picked.at, picked.taskZone, "HH:mm"),
            title = rowTitle(picked.record),
            moreCount = (urgentTotal - 1).coerceAtLeast(0),
            actions = listOf(SeaHeadlineAction.ConfirmProposed, SeaHeadlineAction.Reschedule),
            due = false,
            compact = false,
            recordId = picked.record.str("id"),
            record = picked.record,
            proposedAt = picked.record.str("proposed_at"),
            proposedZone = picked.taskZone.id,
        )
    }

    if (justDone != null) {
        return SeaHeadline(
            kind = SeaHeadlineKind.JustDone,
            label = justDone.title,
            title = "今天的提醒都完成了",
            actions = listOf(SeaHeadlineAction.UndoComplete),
            compact = false,
            recordId = justDone.id,
        )
    }

    return SeaHeadline(
        kind = SeaHeadlineKind.Quiet,
        label = seaDateLabel(now, zone),
        title = "今天没有要提醒的事",
        compact = true,
    )
}

/** 首页关联卡的持久忽略键。 */
internal fun relationDismissKey(articleId: String, relatedId: String): String = "$articleId:$relatedId"

/** 首页关联卡的数据模型（最多一张，挂在对应文章行下方）。 */
internal data class HomeRelationCard(
    val key: String,
    val articleId: String,
    val relatedId: String,
    val article: JSONObject,
    val related: JSONObject,
    val lead: String,
    val relatedTitle: String,
    val reason: String,
    val quote: String,
)

/** 关联卡第一行文案，如「接得上你去年 8 月记的」。 */
internal fun homeRelationLead(related: JSONObject, now: Instant, zone: ZoneId): String {
    val at = instantOf(related.captureTime()) ?: return "接得上你以前记的"
    val day = at.atZone(zone).toLocalDate()
    val today = now.atZone(zone).toLocalDate()
    val timeWord = when {
        day == today -> "今天"
        day == today.minusDays(1) -> "昨天"
        day.year == today.year && day.monthValue == today.monthValue -> "${day.monthValue} 月 ${day.dayOfMonth} 日"
        day.year == today.year -> "${day.monthValue} 月"
        day.year == today.year - 1 -> "去年 ${day.monthValue} 月"
        else -> "${day.year} 年 ${day.monthValue} 月"
    }
    val verb = when {
        related.str("audio_id").isNotBlank() -> "说的"
        Kind.from(related.str("type")) == Kind.article -> "收的"
        else -> "记的"
    }
    return "接得上你$timeWord$verb"
}

/**
 * 挑出首页唯一一张关联卡（docs/android-fubiao.md「首页 · 关联卡」）：
 * 最近三天收下的未归档文章里，最新一篇带关联且对方未删除的；看过或收起后记在本机不再出现。
 */
internal fun pickHomeRelation(
    records: List<JSONObject>,
    now: Instant,
    zone: ZoneId,
    dismissedKeys: Set<String> = emptySet(),
): HomeRelationCard? {
    val aliveById = records.filter { it.str("deleted_at").isBlank() }.associateBy { it.str("id") }
    val cutoff = now.minusSeconds(3L * 24L * 3600L)
    val recentArticles = records
        .filter { r ->
            r.str("deleted_at").isBlank() &&
                !r.optBoolean("archived") &&
                Kind.from(r.str("type")) == Kind.article &&
                instantOf(r.captureTime())?.let { !it.isBefore(cutoff) } == true
        }
        .sortedWith(
            compareByDescending<JSONObject> { instantOf(it.captureTime())?.toEpochMilli() ?: Long.MIN_VALUE }
                .thenBy { it.str("id") }
        )

    for (article in recentArticles) {
        val articleId = article.str("id")
        val relations = article.optJSONObject("analysis")?.objects("relations").orEmpty()
        val match = relations.firstOrNull { rel ->
            val targetId = rel.str("item_id")
            targetId.isNotBlank() && targetId != articleId && aliveById[targetId] != null
        } ?: continue
        val relatedId = match.str("item_id")
        val key = relationDismissKey(articleId, relatedId)
        if (key in dismissedKeys) return null
        val related = aliveById.getValue(relatedId)
        val relatedTitle = related.str("title").trim()
            .ifBlank { match.str("title").trim() }
            .ifBlank { rowTitle(related) }
        val quote = remainder(related)
            .ifBlank { related.str("note").trim() }
            .ifBlank { related.str("transcript").trim() }
            .ifBlank { related.str("body_text").trim() }
        return HomeRelationCard(
            key = key,
            articleId = articleId,
            relatedId = relatedId,
            article = article,
            related = related,
            lead = homeRelationLead(related, now, zone),
            relatedTitle = relatedTitle,
            reason = match.str("reason").trim(),
            quote = quote,
        )
    }
    return null
}

/** 不落进列表时（阅读、想法、笔记，或海面没有待办），海面文字在前 60% 收起行程淡完。 */
internal fun seaHeadlineAlpha(progress: Float): Float =
    (1f - progress.coerceIn(0f, 1f) / 0.60f).coerceIn(0f, 1f)

/** 顶栏底色在接近完全收起时变为纸面。 */
internal fun seaTopBarPaperAlpha(progress: Float): Float =
    ((progress.coerceIn(0f, 1f) - 0.72f) / 0.28f).coerceIn(0f, 1f)
