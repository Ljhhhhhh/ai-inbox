package app.shiye.mobile.sunset

import app.shiye.mobile.*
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

/** 底部悬浮输入条中录音态的诚实提示：写清当前类型与是否主动思考。 */
internal fun voiceCaptureBannerText(kind: Kind, thinkActive: Boolean, cancelling: Boolean): String =
    if (cancelling) "松开手指，取消录音"
    else if (thinkActive) "存为「${kind.label}」 · 松手收下并主动思考"
    else "存为「${kind.label}」 · 松手收下"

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
