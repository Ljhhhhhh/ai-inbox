package app.fubiao.mobile.sunset

import androidx.compose.ui.geometry.Offset
import app.fubiao.mobile.*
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

    @Test fun timeSeaTransitionsAtDuskAndDawn() {
        assertEquals(0f, timeNightMix(9f), .001f)
        // 18:45 处于暖暮色中段，大气已有暮意但仍是落日而非满夜
        assertTrue(timeNightMix(18.75f) in 0.4f..0.65f)
        assertEquals(1f, timeNightMix(22f), .001f)
        assertEquals(0f, timeNightMix(5.5f), .001f)
        assertEquals(1f, timeNightMix(0f), .001f)
    }

    @Test fun timeSkyTitleContrastMeets45AcrossAllMinutesAndShowsSingleOrb() {
        for (minute in 0 until 24 * 60) {
            val hour = minute / 60f
            val look = timeSkyLook(hour)
            val top = look.stops.first().second
            val upperMid = androidx.compose.ui.graphics.lerp(look.stops[0].second, look.stops[1].second, 0.55f)
            val dark = isDarkSkyColor(top)
            val titleColor = if (dark) Night.onSky else Day.onSky
            val topContrast = contrastRatio(titleColor, top)
            val bandContrast = contrastRatio(titleColor, upperMid)
            assertTrue("hour=$hour topContrast=$topContrast", topContrast >= 4.5f)
            assertTrue("hour=$hour bandContrast=$bandContrast", bandContrast >= 4.5f)
            assertTrue("hour=$hour celestialAlpha=${look.celestialAlpha}", look.celestialAlpha > 0f)
        }
        // 傍晚 18:45：暖暮色（顶紫底橙粉，非灰蓝），日头先落变淡橙、尚未出月，标题与状态栏取浅色
        val dusk = timeSkyLook(18.75f)
        assertFalse("18:45 should still show setting sun before moon", dusk.isMoon)
        assertTrue("18:45 top sky should be dark enough for light title", isDarkSkyColor(dusk.stops.first().second))
        assertTrue("18:45 horizon should be warm orange-pink (R > B)", dusk.stops.last().second.red > dusk.stops.last().second.blue + 0.25f)
        assertTrue("18:45 top should lean twilight purple (B > G)", dusk.stops.first().second.blue > dusk.stops.first().second.green)
        // 19:00 起日头落下后才出月亮
        assertTrue("19:00 should switch to moon", timeSkyLook(19.0f).isMoon)
        assertTrue("23:45 should show moon", timeSkyLook(23.75f).isMoon)
        // 05:30 起月亮退去，日头升起
        assertTrue("05:25 should still show moon", timeSkyLook(5f + 25f / 60f).isMoon)
        assertFalse("05:30 should switch to sun", timeSkyLook(5.5f).isMoon)
    }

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

    @Test fun timeArcStaysLeftOfLighthouseAndKeeps2345MoonVisibleAndReachable() {
        val width = 1216f // 347 dp @ 3.5x
        val scale = width / SeaPaths.Width
        val seaHeight = 1666f // ~476 dp
        val originY = seaHeight - SeaPaths.Height * scale
        val arc = timeArcForScene(width, seaHeight, topClearancePx = 420f)
        val moonRadius = 28f * TimeArcCelestialScale * scale

        val lateNight = ZonedDateTime.of(2026, 12, 24, 23, 45, 0, 0, shanghai)
        val moonCenter = arc.sunCenter(TimePick.fraction(lateNight))
        val moonDesignRight = (moonCenter.x + moonRadius) / scale
        val moonDesignBottom = (moonCenter.y + moonRadius - originY) / scale

        // 右端收在灯塔与小屋（x=303）左侧，底缘高于远岬（y≈256），23:45 月亮完整可见
        assertTrue("moon right $moonDesignRight must stay left of lighthouse cottage (303)", moonDesignRight < 303f)
        assertTrue("moon bottom $moonDesignBottom must stay above far hills (256)", moonDesignBottom < 256f)
        assertTrue("moon left must stay inside screen", moonCenter.x - moonRadius > 0f)

        // 拖到弧线右端或灯塔附近都能选到最晚 23:45
        val today = ZonedDateTime.of(2026, 12, 24, 14, 0, 0, 0, shanghai)
        val dragged = TimePick.ruler(arc.fractionFor(Offset(width * 0.85f, arc.baseY)), today.toLocalDate(), today)
        assertEquals(23, dragged.hour)
        assertEquals(45, dragged.minute)

        // 过去时间依然不可选（被钳制到 soonest）
        val pastDragged = TimePick.ruler(arc.fractionFor(Offset(0f, arc.baseY)), today.toLocalDate(), today)
        assertTrue(pastDragged.isAfter(today))
    }

    @Test fun completedTaskOpensWithSunDownAndLampLitAndHomeKeepsTerns() {
        assertEquals(1f, taskSeaSettledLevel(ReminderOutcome.Completed), 0f)
        assertEquals(0f, taskSeaSettledLevel(ReminderOutcome.ThisPhoneWillRing), 0f)
        assertEquals(0f, taskSeaSettledLevel(ReminderOutcome.Unscheduled), 0f)
        assertEquals(0f, taskSeaSettledLevel(ReminderOutcome.Cancelled), 0f)
        assertTrue(SeaLook().showTerns)
    }

    @Test fun nightSkyStartsAtDuskAndEndsAtDawn() {
        assertFalse(isTimeNightSky(12f))
        assertFalse(isTimeNightSky(18.0f))
        assertTrue(isTimeNightSky(18.25f)) // 18:15 暮色顶紫，浅色标题
        assertTrue(isTimeNightSky(18.75f)) // 18:45 暖暮色
        assertTrue(isTimeNightSky(20.5f))
        assertTrue(isTimeNightSky(0.5f)) // 00:30
        assertTrue(isTimeNightSky(5.4f))
        assertFalse(isTimeNightSky(5.5f)) // 05:30 日出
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
        val capture = VoiceRole.Speak("按住说话") { _, _ -> true }
        assertEquals("按住说话", capture.label)
        assertEquals("松手收下", capture.releaseLabel)
        assertEquals("点一下收下", capture.tapFinishLabel)
        assertEquals("不收了", capture.cancelLabel)

        val talk = VoiceRole.Speak(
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
