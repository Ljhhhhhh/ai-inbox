package app.shiye.mobile

import org.json.JSONObject
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle
import java.time.temporal.ChronoUnit
import java.util.Locale

/** 待办时间的展示文字。全部是纯函数。 */
internal object TodoTime {
    fun zone(value: String): ZoneId = runCatching { ZoneId.of(value) }.getOrDefault(ZoneId.systemDefault())

    fun format(at: Instant, zone: ZoneId, pattern: String): String =
        DateTimeFormatter.ofPattern(pattern, Locale.SIMPLIFIED_CHINESE).format(at.atZone(zone))

    private fun dayDistance(at: Instant, now: Instant, zone: ZoneId): Long =
        ChronoUnit.DAYS.between(now.atZone(zone).toLocalDate(), at.atZone(zone).toLocalDate())

    /** 今天 20:50、明天 15:00、12 月 28 日 14:30。 */
    fun headline(at: Instant, now: Instant, zone: ZoneId): String {
        val day = when (dayDistance(at, now, zone)) {
            0L -> "今天"
            1L -> "明天"
            -1L -> "昨天"
            else -> format(at, zone, if (at.atZone(zone).year == now.atZone(zone).year) "M 月 d 日" else "yyyy 年 M 月 d 日")
        }
        return "$day ${format(at, zone, "HH:mm")}"
    }

    /** 同月的其他日期只显示日，不重复月份。 */
    fun short(at: Instant, now: Instant, zone: ZoneId): String {
        val then = at.atZone(zone).toLocalDate()
        val today = now.atZone(zone).toLocalDate()
        val pattern = when (dayDistance(at, now, zone)) {
            -1L -> "'昨天' HH:mm"
            0L -> "'今天' HH:mm"
            1L -> "'明天' HH:mm"
            else -> when {
                then.year != today.year -> "yyyy 年 M 月 d 日 HH:mm"
                then.month != today.month -> "M 月 d 日 HH:mm"
                else -> "d 日 HH:mm"
            }
        }
        return format(at, zone, pattern)
    }

    fun zoneName(zone: ZoneId): String =
        zone.getDisplayName(TextStyle.FULL, Locale.SIMPLIFIED_CHINESE).replace("标准时间", "时间")

    fun dateLine(at: Instant, zone: ZoneId): String = "${format(at, zone, "M 月 d 日 EEEE")} · ${zoneName(zone)}"

    /** 6 小时 37 分后、已过 25 分钟。 */
    fun relative(at: Instant, now: Instant, zone: ZoneId): String {
        val millis = at.toEpochMilli() - now.toEpochMilli()
        if (millis > 0) {
            val minutes = (millis + 59_999) / 60_000
            return when {
                minutes < 60 -> "$minutes 分钟后"
                minutes < 24 * 60 -> if (minutes % 60 == 0L) "${minutes / 60} 小时后" else "${minutes / 60} 小时 ${minutes % 60} 分后"
                else -> "${maxOf(1, dayDistance(at, now, zone))} 天后"
            }
        }
        val minutes = -millis / 60_000
        return when {
            dayDistance(at, now, zone) == -1L -> "已过 1 天"
            minutes < 1 -> "刚刚到期"
            minutes < 60 -> "已过 $minutes 分钟"
            minutes < 24 * 60 -> "已过 ${minutes / 60} 小时"
            else -> "已过 ${maxOf(1, -dayDistance(at, now, zone))} 天"
        }
    }
}

internal fun instantOf(value: String): Instant? = epoch(value)?.let(Instant::ofEpochMilli)

/** 时盘的取值规则，和 macOS 端 `ReminderPick` 一致。 */
internal object TimePick {
    private fun ceilMinute(value: ZonedDateTime): ZonedDateTime {
        val floor = value.truncatedTo(ChronoUnit.MINUTES)
        return if (floor == value) floor else floor.plusMinutes(1)
    }

    fun initial(existing: Instant?, now: ZonedDateTime): ZonedDateTime {
        val known = existing?.atZone(now.zone)?.truncatedTo(ChronoUnit.MINUTES)
        return if (known != null && known.isAfter(now)) known else ceilMinute(now.plusHours(1))
    }

    /** 已经过去的时间挪到下一个合理的钟点：9、14、18、20 点，再晚取下一个整点。 */
    fun bump(value: ZonedDateTime, now: ZonedDateTime): ZonedDateTime {
        if (value.isAfter(now)) return value
        return listOf(9, 14, 18, 20, 21, 22, 23).map { now.toLocalDate().atTime(it, 0).atZone(now.zone) }
            .firstOrNull { it.isAfter(now) } ?: ceilMinute(now.plusMinutes(10))
    }

    /** 换日期时沿用钟点；还没定过时间就从上午九点起。 */
    fun on(day: LocalDate, keeping: ZonedDateTime?, now: ZonedDateTime): ZonedDateTime =
        bump(day.atTime(keeping?.toLocalTime() ?: LocalTime.of(9, 0)).atZone(now.zone), now)

    private fun soonest(now: ZonedDateTime): ZonedDateTime {
        val floor = now.truncatedTo(ChronoUnit.MINUTES)
        return floor.plusMinutes(5L - floor.minute % 5)
    }

    /** 按五分钟对齐前后挪动，不早于现在。 */
    fun nudge(value: ZonedDateTime, direction: Int, now: ZonedDateTime): ZonedDateTime {
        val minute = value.truncatedTo(ChronoUnit.MINUTES)
        val rest = minute.minute % 5
        val next = if (direction > 0) minute.plusMinutes(5L - rest)
        else minute.minusMinutes(if (rest == 0) 5L else rest.toLong())
        return maxOf(next, soonest(now))
    }

    /** 时刻尺覆盖 06:00 到 24:00，按一刻钟对齐。 */
    fun ruler(fraction: Float, day: LocalDate, now: ZonedDateTime): ZonedDateTime {
        val minutes = (360 + Math.round(fraction * 1080 / 15) * 15).coerceIn(360, 1425)
        return maxOf(day.atTime(minutes / 60, minutes % 60).atZone(now.zone), soonest(now))
    }

    fun fraction(value: ZonedDateTime): Float =
        ((value.hour * 60 + value.minute - 360) / 1080f).coerceIn(0f, 1f)
}

/** 这条待办的提醒时区；待确认的建议时间可能带自己的时区。 */
internal fun recordZone(record: JSONObject): ZoneId = TodoTime.zone(
    (if (record.str("reminder_state") == "proposed") record.str("proposed_timezone") else "")
        .ifBlank { record.str("timezone") }
)

internal enum class TodoGroup(val label: String, val collapsed: Boolean = false) {
    Overdue("已到期"), Proposed("待确认"), Today("今天"), Tomorrow("明天"), Later("以后"), Undated("无日期"),
    Done("已完成", true), Cancelled("已取消", true)
}

internal fun todoGroup(record: JSONObject, now: Instant, zone: ZoneId): TodoGroup =
    when (record.str("reminder_state")) {
        "completed" -> TodoGroup.Done
        "cancelled" -> TodoGroup.Cancelled
        "proposed" -> TodoGroup.Proposed
        "scheduled" -> {
            val at = instantOf(record.str("remind_at"))
            when {
                at == null -> TodoGroup.Undated
                !at.isAfter(now) -> TodoGroup.Overdue
                at.atZone(zone).toLocalDate() == now.atZone(zone).toLocalDate() -> TodoGroup.Today
                at.atZone(zone).toLocalDate() == now.atZone(zone).toLocalDate().plusDays(1) -> TodoGroup.Tomorrow
                else -> TodoGroup.Later
            }
        }
        else -> TodoGroup.Undated
    }

/** 按时间分组；空组不返回。有时间的按时间先后，其余保持传入顺序（最新收录在前）。 */
internal fun todoSections(records: List<JSONObject>, now: Instant): List<Pair<TodoGroup, List<JSONObject>>> {
    val groups = records.filter { it.str("type") == "task" }.groupBy { todoGroup(it, now, recordZone(it)) }
    return TodoGroup.entries.mapNotNull { group ->
        val rows = groups[group] ?: return@mapNotNull null
        group to when (group) {
            TodoGroup.Overdue, TodoGroup.Today, TodoGroup.Tomorrow, TodoGroup.Later -> rows.sortedBy { epoch(it.str("remind_at")) }
            TodoGroup.Proposed -> rows.sortedBy { epoch(it.str("proposed_at")) ?: Long.MAX_VALUE }
            else -> rows
        }
    }
}

internal fun JSONObject.openTask(): Boolean = str("type") == "task" && str("deleted_at").isEmpty() &&
    str("reminder_state") !in listOf("completed", "cancelled")

internal enum class Tone { Green, Orange, Muted }

/**
 * 提醒记录里一条的文字。服务端会写 confirmed、rescheduled、due、completed、cancelled；
 * cancelled 在取消提醒和放弃事项时都会出现，只有事项本身已取消时的最后一条才算「取消事项」。
 */
internal fun historyLabel(action: String, planned: String, dropped: Boolean): String = when (action) {
    "confirmed" -> "确认提醒 · $planned"
    "rescheduled" -> "延期 · $planned"
    "due" -> "提醒时间到了"
    "completed" -> "标为完成"
    "unscheduled" -> "取消提醒"
    "cancelled" -> if (dropped) "取消事项" else "取消提醒"
    else -> "提醒已更新"
}

internal data class ReminderCardModel(
    val status: String,
    val tone: Tone,
    val relative: String? = null,
    val headline: String? = null,
    val dateLine: String? = null,
    val title: String? = null,
    val hint: String? = null,
    val note: String? = null,
    val warm: Boolean = false,
    val done: Boolean = false,
    val offerNotifications: Boolean = false
)

/**
 * 详情页提醒卡片的内容。
 * @param alarm 本机闹钟登记结果（`时间:状态`）。
 * @param setup 提醒设备登记结果；本机修改未同步时传空。
 */
internal fun reminderCardModel(record: JSONObject, now: Instant, canNotify: Boolean, alarm: String, setup: String,
                               delivered: Boolean): ReminderCardModel {
    val state = record.str("reminder_state")
    val proposedZone = record.str("proposed_timezone").ifBlank { record.str("timezone") }
    val zone = TodoTime.zone(if (state == "proposed") proposedZone else record.str("timezone"))
    fun timed(value: String, base: ReminderCardModel): ReminderCardModel {
        val at = instantOf(value) ?: return base
        return base.copy(headline = TodoTime.headline(at, now, zone), dateLine = TodoTime.dateLine(at, zone))
    }
    val empty = "还没有提醒时间" to "补一个时间，到点时提醒你。"
    if (state == "completed" || state == "cancelled") {
        // 结束时提醒时间已清空，从提醒记录里取结束前的那个时间。
        val last = record.objects("reminder_history").lastOrNull { it.str("remind_at").isNotBlank() }?.str("remind_at").orEmpty()
        return timed(last, ReminderCardModel(
            if (state == "completed") "已完成" else "事项已取消",
            if (state == "completed") Tone.Green else Tone.Muted,
            relative = "后续提醒已取消", done = true))
    }
    if (state == "proposed") {
        val card = timed(record.str("proposed_at"),
            ReminderCardModel("待确认", Tone.Orange, relative = "尚未安排", note = "确认后才会安排提醒。"))
        return if (card.headline != null) card
        else card.copy(relative = null, note = null, title = empty.first, hint = empty.second)
    }
    if (state != "scheduled") return ReminderCardModel("无日期", Tone.Muted, title = empty.first, hint = empty.second)

    val at = instantOf(record.str("remind_at"))
    val relative = at?.let { TodoTime.relative(it, now, zone) }
    if (at != null && !at.isAfter(now)) {
        val arrived = delivered || setup == "delivered"
        return timed(record.str("remind_at"), ReminderCardModel(
            "提醒时间到了", Tone.Orange, relative = relative, warm = true,
            note = when {
                arrived -> "已送达"
                !canNotify -> "系统通知关闭，仅在应用内显示。"
                else -> "已逾期，尚无送达回报。"
            },
            offerNotifications = !canNotify))
    }
    val card = when {
        !canNotify -> ReminderCardModel("目前只在应用内提醒", Tone.Muted, note = "系统通知已关闭，手机不会弹出提醒。",
            offerNotifications = true)
        alarm.endsWith(":registered") -> ReminderCardModel("本机已设提醒", Tone.Green)
        alarm.endsWith(":inexact") -> ReminderCardModel("本机已设近似提醒", Tone.Green)
        setup == "registered" -> ReminderCardModel("主提醒设备已登记", Tone.Green)
        setup == "delivered" -> ReminderCardModel("已送达", Tone.Green)
        else -> ReminderCardModel("已保存时间，等待登记", Tone.Muted)
    }
    return timed(record.str("remind_at"), card.copy(relative = relative))
}
