package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class I1ReminderFactsTest {
    private val now = Instant.parse("2026-12-24T06:00:00Z") // 上海 14:00
    private val future = "2026-12-24T07:00:00Z" // 上海 15:00，东京 16:00
    private val past = "2026-12-24T05:00:00Z" // 上海 13:00
    private val shanghai = ZoneId.of("Asia/Shanghai")
    private val tokyo = ZoneId.of("Asia/Tokyo")

    private fun scheduledTask(
        remindAt: String = future,
        zone: String = "Asia/Shanghai",
        setupState: String = "",
        reminderVersion: Long = 0L,
        note: String = "",
    ): JSONObject = json(
        "id" to "task-1",
        "type" to "task",
        "title" to "核对试产清单",
        "body_text" to "核对试产清单",
        "note" to note,
        "reminder_state" to "scheduled",
        "remind_at" to remindAt,
        "timezone" to zone,
        "setup_state" to setupState,
        "reminder_version" to reminderVersion,
    )

    private fun pendingReminder(error: String = ""): Pending =
        Pending("op-1", "task-1", "reminder", json("remind_at" to future), error)

    @Test fun primaryExactRegisteredWillRingOnThisPhone() {
        val fact = reminderFact(
            record = scheduledTask(),
            paired = false,
            isPrimaryReminder = false, // 未配对时本机一律按主设备处理
            canNotify = true,
            canExactAlarm = true,
            alarmRegistration = "$future:registered",
            pending = emptyList(),
            online = false,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.ThisPhoneWillRing, fact.outcome)
        assertEquals(ReminderReason.ExactRegistered, fact.reason)
        assertTrue(fact.willRingOnThisPhone)
        assertTrue(fact.exactOnThisPhone)
        assertFalse(fact.needsNotificationPermission)
        assertFalse(fact.needsExactAlarmPermission)
        assertFalse(fact.zoneDiffers)
        assertTrue(fact.homeLine.contains("15:00"))
        assertTrue(fact.detailNote.contains("断网也会响"))
        assertTrue(fact.receiptLine.contains("这台手机会响"))
    }

    @Test fun primaryInexactRegisteredWarnsAboutDelay() {
        val fact = reminderFact(
            record = scheduledTask(),
            paired = true,
            isPrimaryReminder = true,
            canNotify = true,
            canExactAlarm = false,
            alarmRegistration = "$future:inexact",
            pending = emptyList(),
            online = true,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.ThisPhoneWillRing, fact.outcome)
        assertEquals(ReminderReason.InexactRegistered, fact.reason)
        assertTrue(fact.willRingOnThisPhone)
        assertFalse(fact.exactOnThisPhone)
        assertTrue(fact.needsExactAlarmPermission)
        assertTrue(fact.homeLine.contains("可能晚几分钟"))
        assertTrue(fact.detailNote.contains("近似提醒"))
        assertTrue(fact.receiptLine.contains("可能晚几分钟"))
    }

    @Test fun permissionAloneIsNeverTreatedAsRegistered() {
        val fact = reminderFact(
            record = scheduledTask(),
            paired = false,
            isPrimaryReminder = true,
            canNotify = true,
            canExactAlarm = true,
            alarmRegistration = "",
            pending = emptyList(),
            online = true,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.WillNotRing, fact.outcome)
        assertEquals(ReminderReason.NotRegisteredYet, fact.reason)
        assertFalse(fact.willRingOnThisPhone)
        assertTrue(fact.homeLine.contains("不会响"))
        assertTrue(fact.detailLine.contains("不会响"))
        assertTrue(fact.receiptLine.contains("不会响"))
    }

    @Test fun staleAlarmRegistrationFromOldPlanIsNotValid() {
        val oldPlan = "2026-12-24T06:30:00Z"
        val fact = reminderFact(
            record = scheduledTask(remindAt = future),
            paired = false,
            isPrimaryReminder = true,
            canNotify = true,
            canExactAlarm = true,
            alarmRegistration = "$oldPlan:registered",
            pending = emptyList(),
            online = true,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.WillNotRing, fact.outcome)
        assertEquals(ReminderReason.NotRegisteredYet, fact.reason)
        assertFalse(fact.willRingOnThisPhone)
    }

    @Test fun notificationDeniedNeverClaimsPhoneWillRing() {
        val fact = reminderFact(
            record = scheduledTask(),
            paired = false,
            isPrimaryReminder = true,
            canNotify = false,
            canExactAlarm = true,
            alarmRegistration = "$future:permission_denied",
            pending = emptyList(),
            online = true,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.WillNotRing, fact.outcome)
        assertEquals(ReminderReason.NotificationDenied, fact.reason)
        assertFalse(fact.willRingOnThisPhone)
        assertTrue(fact.needsNotificationPermission)
        assertTrue(fact.homeLine.contains("不会响"))
        assertTrue(fact.detailLine.contains("不会响"))
        assertTrue(fact.receiptLine.contains("不会响"))
        assertFalse(fact.receiptLine.contains("到时候提醒你"))
    }

    @Test fun notificationRevokedAfterRegistrationOverridesAlarmMetadata() {
        val fact = reminderFact(
            record = scheduledTask(),
            paired = true,
            isPrimaryReminder = true,
            canNotify = false,
            canExactAlarm = true,
            alarmRegistration = "$future:registered",
            pending = emptyList(),
            online = true,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.WillNotRing, fact.outcome)
        assertEquals(ReminderReason.NotificationDenied, fact.reason)
        assertFalse(fact.willRingOnThisPhone)
    }

    @Test fun registrationFailedReportsWillNotRing() {
        val fact = reminderFact(
            record = scheduledTask(),
            paired = false,
            isPrimaryReminder = true,
            canNotify = true,
            canExactAlarm = true,
            alarmRegistration = "$future:failed",
            pending = emptyList(),
            online = true,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.WillNotRing, fact.outcome)
        assertEquals(ReminderReason.RegistrationFailed, fact.reason)
        assertFalse(fact.willRingOnThisPhone)
        assertTrue(fact.homeLine.contains("不会响"))
        assertTrue(fact.detailNote.contains("没能登记上闹钟"))
        assertTrue(fact.receiptLine.contains("不会响"))
    }

    @Test fun secondaryDeviceWhenOtherDeviceRegisteredReportsOtherDeviceWillRing() {
        val fact = reminderFact(
            record = scheduledTask(setupState = "registered"),
            paired = true,
            isPrimaryReminder = false,
            canNotify = true,
            canExactAlarm = true,
            alarmRegistration = "",
            pending = emptyList(),
            online = true,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.OtherDeviceWillRing, fact.outcome)
        assertEquals(ReminderReason.OtherDeviceRegistered, fact.reason)
        assertFalse(fact.willRingOnThisPhone)
        assertTrue(fact.homeLine.contains("另一台设备"))
        assertTrue(fact.detailNote.contains("这台手机不会响"))
        assertTrue(fact.receiptLine.contains("另一台设备"))
    }

    @Test fun secondaryDeviceWithPendingOfflineRescheduleWarnsOldPlanMayStillRing() {
        val fact = reminderFact(
            record = scheduledTask(setupState = "registered", reminderVersion = 2L),
            paired = true,
            isPrimaryReminder = false,
            canNotify = true,
            canExactAlarm = true,
            alarmRegistration = "",
            pending = listOf(pendingReminder()),
            online = false,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.PendingSync, fact.outcome)
        assertEquals(ReminderReason.AwaitingSync, fact.reason)
        assertFalse(fact.willRingOnThisPhone)
        assertTrue(fact.hasPendingSync)
        assertTrue(fact.oldPlanMayStillRing)
        assertTrue(fact.homeLine.contains("离线待同步"))
        assertTrue(fact.detailNote.contains("旧提醒仍可能响起"))
        assertTrue(fact.receiptLine.contains("旧提醒仍可能响起"))
    }

    @Test fun secondaryDeviceWithSyncFailureReportsWillNotRing() {
        val fact = reminderFact(
            record = scheduledTask(reminderVersion = 1L),
            paired = true,
            isPrimaryReminder = false,
            canNotify = true,
            canExactAlarm = true,
            alarmRegistration = "",
            pending = listOf(pendingReminder(error = "网络超时")),
            online = true,
            now = now,
            phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.WillNotRing, fact.outcome)
        assertEquals(ReminderReason.SyncFailed, fact.reason)
        assertTrue(fact.oldPlanMayStillRing)
        assertTrue(fact.homeLine.contains("同步失败"))
        assertTrue(fact.receiptLine.contains("同步失败"))
    }

    @Test fun secondaryDeviceAwaitingOtherDeviceOrOtherDeviceErrors() {
        val awaiting = reminderFact(
            record = scheduledTask(setupState = "awaiting_device"),
            paired = true, isPrimaryReminder = false, canNotify = true, canExactAlarm = true,
            alarmRegistration = "", pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.PendingSync, awaiting.outcome)
        assertEquals(ReminderReason.OtherDeviceAwaiting, awaiting.reason)

        val denied = reminderFact(
            record = scheduledTask(setupState = "permission_denied"),
            paired = true, isPrimaryReminder = false, canNotify = true, canExactAlarm = true,
            alarmRegistration = "", pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.WillNotRing, denied.outcome)
        assertEquals(ReminderReason.OtherDevicePermissionDenied, denied.reason)
        assertTrue(denied.homeLine.contains("不会响"))

        val failed = reminderFact(
            record = scheduledTask(setupState = "failed"),
            paired = true, isPrimaryReminder = false, canNotify = true, canExactAlarm = true,
            alarmRegistration = "", pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.MayNotRing, failed.outcome)
        assertEquals(ReminderReason.OtherDeviceFailed, failed.reason)
        assertTrue(failed.homeLine.contains("可能不响"))
    }

    @Test fun pastDueDistinguishesDeliveredAndOverdue() {
        val overdue = reminderFact(
            record = scheduledTask(remindAt = past),
            paired = false, isPrimaryReminder = true, canNotify = true, canExactAlarm = true,
            alarmRegistration = "$past:registered", pending = emptyList(), online = true,
            now = now, phoneZone = shanghai, locallyDelivered = false,
        )
        assertEquals(ReminderOutcome.PastDue, overdue.outcome)
        assertEquals(ReminderReason.Overdue, overdue.reason)
        assertFalse(overdue.willRingOnThisPhone)
        assertTrue(overdue.homeLine.contains("已过"))
        assertTrue(overdue.receiptLine.contains("时间已过"))

        val delivered = reminderFact(
            record = scheduledTask(remindAt = past),
            paired = false, isPrimaryReminder = true, canNotify = true, canExactAlarm = true,
            alarmRegistration = "$past:registered", pending = emptyList(), online = true,
            now = now, phoneZone = shanghai, locallyDelivered = true,
        )
        assertEquals(ReminderOutcome.PastDue, delivered.outcome)
        assertEquals(ReminderReason.Delivered, delivered.reason)
        assertTrue(delivered.detailNote.contains("提醒过"))
    }

    @Test fun lateInexactAlarmIsNotDeclaredDead() {
        fun at(state: String, minutes: Long) = reminderFact(
            record = scheduledTask(remindAt = now.minusSeconds(minutes * 60).toString()),
            paired = false, isPrimaryReminder = true, canNotify = true, canExactAlarm = state == "registered",
            alarmRegistration = "${now.minusSeconds(minutes * 60)}:$state", pending = emptyList(), online = true,
            now = now, phoneZone = shanghai,
        )
        assertTrue(at("inexact", 5).detailNote.contains("可能晚几分钟"))
        assertFalse(at("inexact", 5).receiptLine.contains("不会再响"))
        assertTrue(at("inexact", 61).detailNote.contains("不会再响"))
        assertTrue(at("registered", 5).detailNote.contains("不会再响"))
    }

    @Test fun proposedUnscheduledCompletedAndCancelledBranches() {
        val proposedFuture = reminderFact(
            record = json("id" to "t1", "type" to "task", "reminder_state" to "proposed",
                "proposed_at" to future, "proposed_timezone" to "Asia/Shanghai"),
            paired = false, isPrimaryReminder = true, canNotify = true, canExactAlarm = true,
            alarmRegistration = "", pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.Proposed, proposedFuture.outcome)
        // 时间以数字结尾，和后面的汉字之间留一个空格。
        assertEquals("要在今天 15:00 提醒你吗？", proposedFuture.detailLine)
        assertEquals(proposedFuture.detailLine, proposedFuture.homeLine)
        assertFalse(proposedFuture.willRingOnThisPhone)
        assertTrue(proposedFuture.detailNote.contains("不会自动响"))

        val proposedPast = reminderFact(
            record = json("id" to "t2", "type" to "task", "reminder_state" to "proposed",
                "proposed_at" to past, "proposed_timezone" to "Asia/Shanghai"),
            paired = false, isPrimaryReminder = true, canNotify = true, canExactAlarm = true,
            alarmRegistration = "", pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.Proposed, proposedPast.outcome)
        assertEquals(ReminderReason.Overdue, proposedPast.reason)
        assertTrue(proposedPast.homeLine.contains("已过"))

        val unscheduled = reminderFact(
            record = json("id" to "t3", "type" to "task", "reminder_state" to "unscheduled"),
            paired = false, isPrimaryReminder = true, canNotify = true, canExactAlarm = true,
            alarmRegistration = "", pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.Unscheduled, unscheduled.outcome)
        assertEquals("还没定时间", unscheduled.homeLine)

        val completed = reminderFact(
            record = json("id" to "t4", "type" to "task", "reminder_state" to "completed",
                "reminder_history" to JSONArray().put(json("action" to "completed", "remind_at" to future))),
            paired = true, isPrimaryReminder = true, canNotify = true, canExactAlarm = true,
            alarmRegistration = "", pending = listOf(pendingReminder()), online = false, now = now, phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.Completed, completed.outcome)
        assertTrue(completed.receiptLine.contains("连上网后同步"))

        val cancelled = reminderFact(
            record = json("id" to "t5", "type" to "task", "reminder_state" to "cancelled"),
            paired = false, isPrimaryReminder = true, canNotify = true, canExactAlarm = true,
            alarmRegistration = "", pending = emptyList(), online = true, now = now, phoneZone = shanghai,
        )
        assertEquals(ReminderOutcome.Cancelled, cancelled.outcome)
        assertEquals("已取消", cancelled.homeLine)
    }

    @Test fun differentRecordTimezoneIsShownAcrossAllWordings() {
        val fact = reminderFact(
            record = scheduledTask(remindAt = future, zone = "Asia/Tokyo"),
            paired = false,
            isPrimaryReminder = true,
            canNotify = true,
            canExactAlarm = true,
            alarmRegistration = "$future:registered",
            pending = emptyList(),
            online = true,
            now = now,
            phoneZone = shanghai,
        )
        assertTrue(fact.zoneDiffers)
        assertEquals(tokyo, fact.recordZone)
        assertTrue(fact.timeText.contains("16:00"))
        assertTrue(fact.timeText.contains(fact.zoneLabel))
        assertTrue(fact.phoneTimeText.contains("15:00"))
        assertTrue(fact.homeLine.contains(fact.zoneLabel))
        assertTrue(fact.detailLine.contains(fact.zoneLabel))
        assertTrue(fact.receiptLine.contains(fact.zoneLabel))
        assertTrue(fact.detailNote.contains("15:00"))
    }

    @Test fun privateAlarmNoteNeverLeaksIntoNotification() {
        // R3 复现例：余文为空时旧逻辑回退到 note，导致 PRIVATE-ALARM 出现在系统通知。
        val noteFallback = json(
            "id" to "t-alarm-1", "type" to "task", "title" to "核对试产清单",
            "body_text" to "核对试产清单", "note" to "PRIVATE-ALARM",
            "remind_at" to future, "timezone" to "Asia/Shanghai",
        )
        val n1 = safeReminderNotification(noteFallback, Instant.parse(future), shanghai)
        assertEquals("核对试产清单", n1.title)
        assertFalse(n1.title.contains("PRIVATE-ALARM"))
        assertFalse(n1.body.contains("PRIVATE-ALARM"))
        assertEquals("到时间了", n1.body)

        // 旧版分享拼接 body_text = Public + "\n\n" + PRIVATE-ALARM
        val legacyMixed = json(
            "id" to "t-alarm-2", "type" to "task", "title" to "核对试产清单",
            "body_text" to "核对试产清单\n\nPRIVATE-ALARM", "note" to "PRIVATE-ALARM",
            "remind_at" to future, "timezone" to "Asia/Shanghai",
        )
        val n2 = safeReminderNotification(legacyMixed, Instant.parse(future), shanghai)
        assertFalse(n2.title.contains("PRIVATE-ALARM"))
        assertFalse(n2.body.contains("PRIVATE-ALARM"))

        // 仅备注导入导致自动标题成了 PRIVATE-ALARM
        val remarkOnly = json(
            "id" to "t-alarm-3", "type" to "task", "title" to "PRIVATE-ALARM", "title_source" to "auto",
            "body_text" to "PRIVATE-ALARM", "note" to "PRIVATE-ALARM",
            "remind_at" to future, "timezone" to "Asia/Shanghai",
        )
        val n3 = safeReminderNotification(remarkOnly, Instant.parse(future), shanghai)
        assertEquals("有件事到时间了", n3.title)
        assertFalse(n3.title.contains("PRIVATE-ALARM"))
        assertFalse(n3.body.contains("PRIVATE-ALARM"))

        // 显式清空正文时，不回退到旧 original_text
        val cleared = json(
            "id" to "t-alarm-4", "type" to "task", "title" to "回电话", "title_source" to "user",
            "body_text" to "", "original_text" to "PRIVATE-ALARM", "note" to "",
            "remind_at" to future, "timezone" to "Asia/Shanghai",
        )
        val n4 = safeReminderNotification(cleared, Instant.parse(future), shanghai)
        assertEquals("回电话", n4.title)
        assertFalse(n4.body.contains("PRIVATE-ALARM"))

        // 正常公开补充说明保留，备注不带出
        val publicWithNote = json(
            "id" to "t-alarm-5", "type" to "task", "title" to "核对试产清单",
            "body_text" to "核对试产清单\n先看外壳尺寸，再看螺丝规格", "note" to "PRIVATE-ALARM",
            "remind_at" to future, "timezone" to "Asia/Shanghai",
        )
        val n5 = safeReminderNotification(publicWithNote, Instant.parse(future), shanghai)
        assertEquals("核对试产清单", n5.title)
        assertEquals("先看外壳尺寸，再看螺丝规格", n5.body)
        assertFalse(n5.body.contains("PRIVATE-ALARM"))
    }

    @Test fun parsePrimaryReminderAndAlarmStateHandleEdgeInputs() {
        assertTrue(parsePrimaryReminder(""))
        assertTrue(parsePrimaryReminder("not-json"))
        assertTrue(parsePrimaryReminder("""{"is_primary_reminder":true}"""))
        assertFalse(parsePrimaryReminder("""{"is_primary_reminder":false}"""))

        assertEquals("registered", parseAlarmState("$future:registered", future))
        assertEquals("inexact", parseAlarmState("$future:inexact", future))
        assertEquals("", parseAlarmState("$past:registered", future))
        assertEquals("", parseAlarmState("", future))
        assertEquals("", parseAlarmState("broken", future))
    }
}
