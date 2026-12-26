package app.fubiao.mobile.sunset

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class RescheduleChoicesTest {
    private val shanghai = ZoneId.of("Asia/Shanghai")

    @Test fun tonightIsOfferingOnlyWhileItIsFuture() {
        val before = Instant.parse("2026-12-25T11:59:59Z")
        assertEquals(Instant.parse("2026-12-25T12:00:00Z"), rescheduleChoices(before, shanghai).single { it.label == "今晚" }.time)
        val at = Instant.parse("2026-12-25T12:00:00Z")
        assertEquals(listOf("一小时后", "明早"), rescheduleChoices(at, shanghai).map { it.label })
        assertTrue(rescheduleChoices(at.plusSeconds(1), shanghai).all { it.time.isAfter(at.plusSeconds(1)) })
    }

    @Test fun nextMorningAndOneHourCrossMidnightInTheReminderZone() {
        val now = Instant.parse("2026-12-25T15:30:18Z")
        val choices = rescheduleChoices(now, shanghai)
        assertEquals(listOf("一小时后", "明早"), choices.map { it.label })
        assertEquals(Instant.parse("2026-12-25T16:30:00Z"), choices[0].time)
        assertEquals(Instant.parse("2026-12-26T01:00:00Z"), choices[1].time)
    }

    @Test fun changingZonesUsesTheNewLocalDayAndEvening() {
        val now = Instant.parse("2026-12-25T17:20:00Z")
        val newYork = ZoneId.of("America/New_York")
        val chineseChoices = rescheduleChoices(now, shanghai).associate { it.label to it.time }
        val americanChoices = rescheduleChoices(now, newYork).associate { it.label to it.time }
        assertEquals(Instant.parse("2026-12-26T12:00:00Z"), chineseChoices["今晚"])
        assertEquals(Instant.parse("2026-12-26T01:00:00Z"), americanChoices["今晚"])
        assertEquals(Instant.parse("2026-12-27T01:00:00Z"), chineseChoices["明早"])
        assertEquals(Instant.parse("2026-12-26T14:00:00Z"), americanChoices["明早"])
        assertEquals(chineseChoices["一小时后"], americanChoices["一小时后"])
    }

    @Test fun oneHourIsAnElapsedHourAcrossDaylightSavingChange() {
        val ny = ZoneId.of("America/New_York")
        val now = Instant.parse("2026-03-08T06:30:00Z")
        val oneHour = rescheduleChoices(now, ny).first().time
        assertEquals(Instant.parse("2026-03-08T07:30:00Z"), oneHour)
        assertEquals(3, oneHour.atZone(ny).hour)
    }
}
