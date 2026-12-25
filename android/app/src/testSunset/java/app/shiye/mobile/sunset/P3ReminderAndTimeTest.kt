package app.shiye.mobile.sunset

import androidx.compose.ui.geometry.Offset
import app.shiye.mobile.*
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime

class P3ReminderAndTimeTest {
    private val shanghai = ZoneId.of("Asia/Shanghai")
    private val tokyo = ZoneId.of("Asia/Tokyo")
    private val now = Instant.parse("2026-12-24T06:00:00Z") // 上海 14:00
    private val snoozed = Instant.parse("2026-12-24T08:00:00Z") // 上海 16:00，东京 17:00

    @Test fun arcGeometryMatchesBoard43IAndInverseRoundTrips() {
        val g = TimeArcGeometry(cx = 206f, baseY = 620f, rx = 158f, ry = 226f)
        // 画板 43I：18:00 对应 fraction = 2/3，日心应为 (285, 424)
        val at18 = g.sunCenter(12f / 18f)
        assertEquals(285f, at18.x, 0.5f)
        assertEquals(424.3f, at18.y, 0.5f)

        // 全弧 0..1 绘制与命中逆变换完全闭合
        for (step in 0..72) {
            val f = step / 72f
            val pt = g.sunCenter(f)
            assertEquals("step=$step", f, g.fractionFor(pt), 0.0005f)
        }

        // 拖到地平线以下按最近一端计算
        assertEquals(0f, g.fractionFor(Offset(40f, 680f)), 0.001f)
        assertEquals(1f, g.fractionFor(Offset(380f, 680f)), 0.001f)
    }

    @Test fun horizonLabelAvoidanceFollowsActualSunPositionForMidnightAndEnds() {
        val g = TimeArcGeometry(cx = 206f, baseY = 620f, rx = 158f, ry = 226f)
        val radius = 50f // SunRadius(42) + 8
        val earlyRect = floatArrayOf(26f, 636f, 56f, 656f)
        val noonRect = floatArrayOf(192f, 636f, 222f, 656f)
        val lateRect = floatArrayOf(358f, 636f, 388f, 656f)

        fun hits(center: Offset, r: FloatArray) =
            circleOverlapsRect(center, radius, r[0], r[1], r[2], r[3])

        // R15：00:30 在时刻尺上归到左端 (fraction=0)，压到的是「清早」，「深夜」不得被误藏
        val midnight = ZonedDateTime.of(2026, 12, 24, 0, 30, 0, 0, shanghai)
        val center0030 = g.sunCenter(TimePick.fraction(midnight))
        assertTrue(hits(center0030, earlyRect))
        assertFalse(hits(center0030, noonRect))
        assertFalse(hits(center0030, lateRect))

        // 15:00 在弧顶，三个标签均可见
        val afternoon = ZonedDateTime.of(2026, 12, 24, 15, 0, 0, 0, shanghai)
        val center1500 = g.sunCenter(TimePick.fraction(afternoon))
        assertFalse(hits(center1500, earlyRect))
        assertFalse(hits(center1500, noonRect))
        assertFalse(hits(center1500, lateRect))

        // 23:30 在右端，压到「深夜」，「清早」可见
        val lateNight = ZonedDateTime.of(2026, 12, 24, 23, 30, 0, 0, shanghai)
        val center2330 = g.sunCenter(TimePick.fraction(lateNight))
        assertFalse(hits(center2330, earlyRect))
        assertFalse(hits(center2330, noonRect))
        assertTrue(hits(center2330, lateRect))
    }

    @Test fun nightSkyStartsAt1845AndEndsAt0530() {
        assertFalse(isTimeNightSky(18.5f))
        assertFalse(isTimeNightSky(18f + 44f / 60f))
        assertTrue(isTimeNightSky(18.75f)) // 18:45
        assertTrue(isTimeNightSky(20.5f))
        assertTrue(isTimeNightSky(0.5f)) // 00:30
        assertTrue(isTimeNightSky(5.4f))
        assertFalse(isTimeNightSky(5.5f)) // 05:30
        assertFalse(isTimeNightSky(12f))
    }

    @Test fun snoozeReceiptNotificationIsTruthfulAndExcludesPrivateNotes() {
        val task = json(
            "id" to "task-snooze-1",
            "type" to "task",
            "title" to "核对试产清单",
            "body_text" to "核对试产清单\n\nPRIVATE-ALARM",
            "note" to "PRIVATE-ALARM",
            "reminder_state" to "scheduled",
            "remind_at" to snoozed.toString(),
            "timezone" to "Asia/Shanghai",
        )

        val exactFact = reminderFact(
            record = task, paired = false, isPrimaryReminder = true,
            canNotify = true, canExactAlarm = true,
            alarmRegistration = "${snoozed}:registered",
            pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        val exactCopy = snoozeReceiptNotification(task, exactFact, snoozed, now, shanghai)
        assertEquals("16:00 再提醒你", exactCopy.title)
        assertEquals("核对试产清单", exactCopy.body)
        assertFalse(exactCopy.title.contains("PRIVATE-ALARM"))
        assertFalse(exactCopy.body.contains("PRIVATE-ALARM"))

        val inexactFact = reminderFact(
            record = task, paired = false, isPrimaryReminder = true,
            canNotify = true, canExactAlarm = false,
            alarmRegistration = "${snoozed}:inexact",
            pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        val inexactCopy = snoozeReceiptNotification(task, inexactFact, snoozed, now, shanghai)
        assertTrue(inexactCopy.title.contains("16:00"))
        assertTrue(inexactCopy.title.contains("可能晚几分钟"))

        val deniedFact = reminderFact(
            record = task, paired = false, isPrimaryReminder = true,
            canNotify = false, canExactAlarm = true,
            alarmRegistration = "${snoozed}:permission_denied",
            pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        val deniedCopy = snoozeReceiptNotification(task, deniedFact, snoozed, now, shanghai)
        assertTrue(deniedCopy.title.contains("不会响"))
        assertFalse(deniedCopy.title.contains("再提醒你"))

        val failedFact = reminderFact(
            record = task, paired = false, isPrimaryReminder = true,
            canNotify = true, canExactAlarm = true,
            alarmRegistration = "${snoozed}:failed",
            pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        val failedCopy = snoozeReceiptNotification(task, failedFact, snoozed, now, shanghai)
        assertTrue(failedCopy.title.contains("不会响"))

        // 跨时区标出时区名
        val tokyoTask = task.copy().put("timezone", "Asia/Tokyo")
        val tokyoFact = reminderFact(
            record = tokyoTask, paired = false, isPrimaryReminder = true,
            canNotify = true, canExactAlarm = true,
            alarmRegistration = "${snoozed}:registered",
            pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        val tokyoCopy = snoozeReceiptNotification(tokyoTask, tokyoFact, snoozed, now, shanghai)
        assertTrue(tokyoCopy.title.contains("17:00"))
        assertTrue(tokyoCopy.title.contains(tokyoFact.zoneLabel))
    }

    @Test fun playbackTextsAvoidMiddleDotAndKeepHonestState() {
        val paused = PlaybackState("a1", PlaybackStatus.Paused, 3_000L, 12_000L)
        assertEquals("已暂停，0:03 / 0:12", fullPlaybackTimeText(paused))
        assertEquals("已暂停，0:03 / 0:12", compactPlaybackText(paused, "昨天"))
        assertFalse(fullPlaybackTimeText(paused).contains("·"))

        val finished = PlaybackState("a1", PlaybackStatus.Finished, 12_000L, 12_000L)
        assertEquals("已播完，0:12", fullPlaybackTimeText(finished))
        assertEquals("已播完，0:12", compactPlaybackText(finished, "昨天"))
    }

    @Test fun keptRecordingRouteMatchesTargetRecordOnly() {
        val voice = KeptRecording("aud-1", 3_000L, "detail:rec-42")
        assertTrue(voice.targetsRecord("rec-42"))
        assertFalse(voice.targetsRecord("rec-99"))
        assertFalse(KeptRecording("aud-2", 2_000L, "home").targetsRecord("rec-42"))
        assertTrue(KeptRecording("aud-3", 2_000L, "judge:rec-42/extra").targetsRecord("rec-42"))
    }

    @Test fun speakRoleDefaultsToCaptureAndSupportsConversationDestination() {
        val capture = SunRole.Speak("按住说话") { _, _ -> true }
        assertEquals("按住说话", capture.label)
        assertEquals("松手收下", capture.releaseLabel)
        assertEquals("点一下收下", capture.tapFinishLabel)
        assertEquals("不收了", capture.cancelLabel)

        val talk = SunRole.Speak(
            label = "按住补一句",
            releaseLabel = "松手发到对话",
            tapFinishLabel = "点一下发到对话",
            cancelLabel = "不发了",
        ) { _, _ -> true }
        assertEquals("按住补一句", talk.label)
        assertEquals("松手发到对话", talk.releaseLabel)
        assertEquals("点一下发到对话", talk.tapFinishLabel)
        assertEquals("不发了", talk.cancelLabel)
    }

    @Test fun broadcastDispatcherAlwaysFinishesOffCallerThreadOnSuccessFailureAndRejection() {
        val callerThread = Thread.currentThread().id
        val executedOn = java.util.concurrent.atomic.AtomicLong(-1L)
        val finishCount = java.util.concurrent.atomic.AtomicInteger(0)
        val latch = java.util.concurrent.CountDownLatch(1)
        val exec = java.util.concurrent.Executors.newSingleThreadExecutor()
        try {
            assertTrue(
                SunsetBroadcastDispatcher.dispatchWith(
                    finish = {
                        finishCount.incrementAndGet()
                        latch.countDown()
                    },
                    submit = { exec.execute(it) },
                    work = { executedOn.set(Thread.currentThread().id) },
                )
            )
            assertTrue(latch.await(3, java.util.concurrent.TimeUnit.SECONDS))
            assertNotEquals(callerThread, executedOn.get())
            assertEquals(1, finishCount.get())

            // 工作块抛异常时仍只调用一次 finish
            val errFinishes = java.util.concurrent.atomic.AtomicInteger(0)
            val errLatch = java.util.concurrent.CountDownLatch(1)
            SunsetBroadcastDispatcher.dispatchWith(
                finish = {
                    errFinishes.incrementAndGet()
                    errLatch.countDown()
                },
                submit = { exec.execute(it) },
                work = { error("boom") },
            )
            assertTrue(errLatch.await(3, java.util.concurrent.TimeUnit.SECONDS))
            assertEquals(1, errFinishes.get())

            // 调度器拒绝提交时立即调用一次 finish
            val rejFinishes = java.util.concurrent.atomic.AtomicInteger(0)
            SunsetBroadcastDispatcher.dispatchWith(
                finish = { rejFinishes.incrementAndGet() },
                submit = { throw java.util.concurrent.RejectedExecutionException("full") },
                work = { fail("must not run") },
            )
            assertEquals(1, rejFinishes.get())
        } finally {
            exec.shutdownNow()
        }
    }
}
