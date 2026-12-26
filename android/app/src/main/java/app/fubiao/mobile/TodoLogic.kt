package app.fubiao.mobile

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

internal fun JSONObject.openTask(): Boolean = str("type") == "task" && str("deleted_at").isEmpty() &&
    str("reminder_state") !in listOf("completed", "cancelled")
