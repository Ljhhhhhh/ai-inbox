package app.fubiao.mobile.sunset

import android.os.Looper
import app.fubiao.mobile.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.TextStyle
import java.util.Locale

/** 一条待办当前会不会响的真实状态。 */
internal enum class ReminderOutcome {
    /** 本机已向系统闹钟完成登记，到点会响。 */
    ThisPhoneWillRing,
    /** 已配对且本机非主提醒设备，变更已同步且主提醒设备已登记。 */
    OtherDeviceWillRing,
    /** 变更尚未同步，或正在等待另一台主提醒设备完成登记。 */
    PendingSync,
    /** 到点不会响（见 [ReminderFact.reason]）。 */
    WillNotRing,
    /** 另一台提醒设备没设上准点提醒：可能晚响，也可能不响。 */
    MayNotRing,
    /** 提醒时间已过（已送达或已逾期）。 */
    PastDue,
    /** 仅系统识别出的建议时间，未确认，不会安排闹钟。 */
    Proposed,
    /** 还没定提醒时间。 */
    Unscheduled,
    /** 已完成。 */
    Completed,
    /** 已取消。 */
    Cancelled,
}

/** 解释 [ReminderOutcome] 的具体原因，页面据此决定动作和提示。 */
internal enum class ReminderReason {
    None,
    ExactRegistered,
    InexactRegistered,
    NotificationDenied,
    RegistrationFailed,
    NotRegisteredYet,
    OtherDeviceRegistered,
    OtherDeviceAwaiting,
    OtherDevicePermissionDenied,
    OtherDeviceFailed,
    AwaitingSync,
    SyncFailed,
    Delivered,
    Overdue,
}

/**
 * 后台读取的本机提醒环境（切勿在主线程直接读库）。
 * [isPrimaryReminder] 取自 `device` 元数据的 `is_primary_reminder`；
 * [alarmRegistration] 取自 `Reminders.refresh` 写入的 `alarm:<id>` 元数据。
 */
internal data class ReminderEnv(
    val isPrimaryReminder: Boolean = true,
    val alarmRegistration: String = "",
    val locallyDelivered: Boolean = false,
)

/** 在 IO 线程一次性读取某条待办所需的本机提醒元数据。 */
internal suspend fun readReminderEnv(
    store: Store,
    recordId: String,
    currentPlan: String = "",
): ReminderEnv = withContext(Dispatchers.IO) {
    readReminderEnvBlocking(store, recordId, currentPlan)
}

/** 在 IO 线程批量读取多条待办所需的本机提醒元数据，适合首页或列表消费。 */
internal suspend fun readReminderEnvs(
    store: Store,
    records: List<JSONObject>,
): Map<String, ReminderEnv> = withContext(Dispatchers.IO) {
    check(Looper.myLooper() != Looper.getMainLooper()) { "请在后台读取提醒元数据。" }
    store.atomicRead {
        val primary = parsePrimaryReminder(store.get("device"))
        records.associate { record ->
            val id = record.str("id")
            val plan = record.str("remind_at")
            id to ReminderEnv(
                isPrimaryReminder = primary,
                alarmRegistration = if (id.isBlank()) "" else store.get("alarm:$id"),
                locallyDelivered = id.isNotBlank() && plan.isNotBlank() && store.delivered(id, plan),
            )
        }
    }
}

internal fun readReminderEnvBlocking(
    store: Store,
    recordId: String,
    currentPlan: String = "",
): ReminderEnv {
    check(Looper.myLooper() != Looper.getMainLooper()) { "请在后台读取提醒元数据。" }
    return store.atomicRead {
        val primary = parsePrimaryReminder(store.get("device"))
        val plan = currentPlan.ifBlank { store.record(recordId)?.str("remind_at").orEmpty() }
        ReminderEnv(
            isPrimaryReminder = primary,
            alarmRegistration = if (recordId.isBlank()) "" else store.get("alarm:$recordId"),
            locallyDelivered = recordId.isNotBlank() && plan.isNotBlank() && store.delivered(recordId, plan),
        )
    }
}

internal fun parsePrimaryReminder(deviceJson: String): Boolean =
    runCatching { JSONObject(deviceJson) }.getOrDefault(JSONObject())
        .optBoolean("is_primary_reminder", true)

/** 单条待办的统一提醒事实与各处短文案。 */
internal data class ReminderFact(
    val outcome: ReminderOutcome,
    val reason: ReminderReason,
    val willRingOnThisPhone: Boolean,
    val exactOnThisPhone: Boolean,
    val needsNotificationPermission: Boolean,
    val needsExactAlarmPermission: Boolean,
    val hasPendingSync: Boolean,
    val oldPlanMayStillRing: Boolean,
    val recordZone: ZoneId,
    val phoneZone: ZoneId,
    val zoneDiffers: Boolean,
    val zoneLabel: String,
    val plannedAt: Instant?,
    val timeText: String,
    val phoneTimeText: String,
    /** 首页焦点/列表的短句。 */
    val homeLine: String,
    /** 待办详情标题下的状态句。 */
    val detailLine: String,
    /** 待办详情里的补充说明（权限、同步、设备角色或时区对照）。 */
    val detailNote: String,
    /** 定好或改完时间后的回执文案，按实际结果说真话。 */
    val receiptLine: String,
)

/** 通知栏展示的安全文案：绝不带出 note、capture_notes 或混入正文的私密备注。 */
internal data class ReminderNotification(
    val title: String,
    val body: String,
)

/**
 * 汇总记录、设备角色、当前计划、通知/准时权限、本机实际闹钟登记结果、待传操作和联网状态，
 * 生成首页、详情与设时回执共用的唯一提醒事实。纯函数，不访问数据库。
 *
 * 线程约定：`record`、`paired`、`pending` 取自 `app.data`；`online` 取自 `app.online`；
 * `isPrimaryReminder`、`alarmRegistration`、`locallyDelivered` 须通过 [readReminderEnv] / [readReminderEnvs] 在后台读取。
 */
internal fun reminderFact(
    record: JSONObject,
    paired: Boolean,
    isPrimaryReminder: Boolean,
    canNotify: Boolean,
    canExactAlarm: Boolean,
    alarmRegistration: String,
    pending: List<Pending>,
    online: Boolean,
    now: Instant = Instant.now(),
    phoneZone: ZoneId = ZoneId.systemDefault(),
    currentPlan: String = record.str("remind_at"),
    locallyDelivered: Boolean = false,
): ReminderFact {
    val state = record.str("reminder_state")
    val zone = effectiveRecordZone(record, state, phoneZone)
    val zoneLabel = shortZoneName(zone)
    val reminderOps = pending.filter { it.kind in setOf("reminder", "task") }
    val hasPendingSync = paired && reminderOps.isNotEmpty()
    val syncFailed = paired && reminderOps.any { it.error.isNotBlank() }
    val hadServerPlan = record.optLong("reminder_version") > 0L

    fun makeTime(at: Instant?): Triple<Boolean, String, String> {
        if (at == null) return Triple(false, "", "")
        val differs = zone.rules.getOffset(at) != phoneZone.rules.getOffset(at)
        val main = TodoTime.headline(at, now, zone) + if (differs) "（$zoneLabel）" else ""
        val local = if (differs) TodoTime.headline(at, now, phoneZone) else ""
        return Triple(differs, main, local)
    }

    fun withZoneHint(base: String, differs: Boolean, phoneTime: String): String {
        if (!differs || phoneTime.isBlank()) return base
        val hint = "按$zoneLabel，对应本机 $phoneTime"
        return if (base.isBlank()) hint else "$base。$hint"
    }

    if (state == "completed") {
        val lastAt = instantOf(
            record.objects("reminder_history").lastOrNull { it.str("remind_at").isNotBlank() }?.str("remind_at").orEmpty()
        )
        val (differs, timeText, phoneTime) = makeTime(lastAt)
        val receipt = when {
            syncFailed -> "做完了，已存本机，但同步失败"
            hasPendingSync && !online -> "做完了，已存本机，连上网后同步"
            hasPendingSync -> "做完了，已存本机，等待同步"
            else -> "做完了"
        }
        return ReminderFact(
            outcome = ReminderOutcome.Completed,
            reason = if (syncFailed) ReminderReason.SyncFailed else if (hasPendingSync) ReminderReason.AwaitingSync else ReminderReason.None,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = hasPendingSync,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = lastAt,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = "做完了",
            detailLine = "做完了，后面不再提醒",
            detailNote = if (hasPendingSync) "已存本机，等待同步到其他设备" else "",
            receiptLine = receipt,
        )
    }

    if (state == "cancelled") {
        val receipt = when {
            syncFailed -> "这件事取消了，已存本机，但同步失败"
            hasPendingSync && !online -> "这件事取消了，已存本机，连上网后同步"
            hasPendingSync -> "这件事取消了，已存本机，等待同步"
            else -> "这件事取消了，不再提醒"
        }
        return ReminderFact(
            outcome = ReminderOutcome.Cancelled,
            reason = if (syncFailed) ReminderReason.SyncFailed else if (hasPendingSync) ReminderReason.AwaitingSync else ReminderReason.None,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = hasPendingSync,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = false,
            zoneLabel = zoneLabel,
            plannedAt = null,
            timeText = "",
            phoneTimeText = "",
            homeLine = "已取消",
            detailLine = "这件事取消了",
            detailNote = if (hasPendingSync) "已存本机，等待同步到其他设备" else "",
            receiptLine = receipt,
        )
    }

    if (state == "proposed") {
        val proposedAt = instantOf(record.str("proposed_at"))
        if (proposedAt == null) {
            return unscheduledFact(zone, phoneZone, zoneLabel, hasPendingSync, syncFailed, online)
        }
        val (differs, timeText, phoneTime) = makeTime(proposedAt)
        if (!proposedAt.isAfter(now)) {
            return ReminderFact(
                outcome = ReminderOutcome.Proposed,
                reason = ReminderReason.Overdue,
                willRingOnThisPhone = false,
                exactOnThisPhone = false,
                needsNotificationPermission = false,
                needsExactAlarmPermission = false,
                hasPendingSync = hasPendingSync,
                oldPlanMayStillRing = false,
                recordZone = zone,
                phoneZone = phoneZone,
                zoneDiffers = differs,
                zoneLabel = zoneLabel,
                plannedAt = proposedAt,
                timeText = timeText,
                phoneTimeText = phoneTime,
                homeLine = "建议时间 $timeText 已过，未安排提醒",
                detailLine = "建议时间 $timeText 已过，请重新选时间",
                detailNote = withZoneHint("只是识别出的建议，不会自动响", differs, phoneTime),
                receiptLine = "建议时间已过，未安排提醒",
            )
        }
        // 时间以数字结尾时，和后面的汉字之间留一个空格：「要在明天 09:00 提醒你吗？」
        val ask = "要${joined(timeText)}${if (timeText.lastOrNull()?.isDigit() == true) " " else ""}提醒你吗？"
        return ReminderFact(
            outcome = ReminderOutcome.Proposed,
            reason = ReminderReason.None,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = hasPendingSync,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = proposedAt,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = ask,
            detailLine = ask,
            detailNote = withZoneHint("还没确认，不会自动响", differs, phoneTime),
            receiptLine = "时间待确认，确认后才会安排提醒",
        )
    }

    if (state != "scheduled") {
        return unscheduledFact(zone, phoneZone, zoneLabel, hasPendingSync, syncFailed, online)
    }

    val plan = currentPlan.ifBlank { record.str("remind_at") }
    val at = instantOf(plan) ?: return unscheduledFact(zone, phoneZone, zoneLabel, hasPendingSync, syncFailed, online)
    val (differs, timeText, phoneTime) = makeTime(at)
    val effectivePrimary = !paired || isPrimaryReminder
    val setupState = record.str("setup_state").takeUnless { hasPendingSync }.orEmpty()

    if (!at.isAfter(now)) {
        val rel = TodoTime.relative(at, now, zone)
        val delivered = locallyDelivered || setupState == "delivered"
        // 近似提醒由系统择时送出，准点提醒也可能差几十秒。Reminders.fire 在一小时内仍会弹出，此时不能说「不会再响」。
        val late = java.time.Duration.between(at, now)
        val stillComing = effectivePrimary && canNotify && !delivered && when (parseAlarmState(alarmRegistration, plan)) {
            "inexact" -> late.toMinutes() < 60
            "registered" -> late.toMinutes() < 1
            else -> false
        }
        val note = when {
            delivered -> "已到点提醒过"
            stillComing -> "已到时间，提醒可能晚几分钟才响"
            effectivePrimary && !canNotify -> "时间已过，这台手机关了通知，不会响"
            !effectivePrimary && hasPendingSync -> "时间已过，尚未同步到提醒设备"
            else -> "时间已过，不会再响，可完成或换个时间"
        }
        return ReminderFact(
            outcome = ReminderOutcome.PastDue,
            reason = if (delivered) ReminderReason.Delivered else ReminderReason.Overdue,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = effectivePrimary && !canNotify,
            needsExactAlarmPermission = false,
            hasPendingSync = hasPendingSync,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = at,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = "$timeText，$rel",
            detailLine = "$timeText，$rel",
            detailNote = withZoneHint(note, differs, phoneTime),
            receiptLine = if (stillComing) "已到时间，提醒可能晚几分钟才响" else "时间已过，不会再响，请重新选时间",
        )
    }

    val rel = TodoTime.relative(at, now, zone).removeSuffix("后").trim()

    // 1. 本机是主提醒设备（含未配对的本机单用）。只看实际登记结果和当前权限，绝不把权限等同已登记。
    if (effectivePrimary) {
        val alarmState = parseAlarmState(alarmRegistration, plan)
        if (!canNotify || alarmState == "permission_denied") {
            return ReminderFact(
                outcome = ReminderOutcome.WillNotRing,
                reason = ReminderReason.NotificationDenied,
                willRingOnThisPhone = false,
                exactOnThisPhone = false,
                needsNotificationPermission = true,
                needsExactAlarmPermission = !canExactAlarm,
                hasPendingSync = hasPendingSync,
                oldPlanMayStillRing = false,
                recordZone = zone,
                phoneZone = phoneZone,
                zoneDiffers = differs,
                zoneLabel = zoneLabel,
                plannedAt = at,
                timeText = timeText,
                phoneTimeText = phoneTime,
                homeLine = "$timeText，通知已关，到点不会响",
                detailLine = "$timeText，到点不会响",
                detailNote = withZoneHint("这台手机关掉了浮标的通知，时间还留着，打开就能响", differs, phoneTime),
                receiptLine = "时间已记下，但这台手机关了通知，到点不会响",
            )
        }

        if (alarmState == "failed") {
            return ReminderFact(
                outcome = ReminderOutcome.WillNotRing,
                reason = ReminderReason.RegistrationFailed,
                willRingOnThisPhone = false,
                exactOnThisPhone = false,
                needsNotificationPermission = false,
                needsExactAlarmPermission = !canExactAlarm,
                hasPendingSync = hasPendingSync,
                oldPlanMayStillRing = false,
                recordZone = zone,
                phoneZone = phoneZone,
                zoneDiffers = differs,
                zoneLabel = zoneLabel,
                plannedAt = at,
                timeText = timeText,
                phoneTimeText = phoneTime,
                homeLine = "$timeText，本机没设上，到点不会响",
                detailLine = "$timeText，本机没设上，到点不会响",
                detailNote = withZoneHint("本机没能登记上闹钟，到点不会响，请重试或检查系统权限", differs, phoneTime),
                receiptLine = "时间已记下，但本机没能设上闹钟，到点不会响",
            )
        }

        if (alarmState == "registered" && canExactAlarm) {
            val syncSuffix = when {
                syncFailed -> "；同步失败，其他设备还没更新"
                hasPendingSync && !online -> "；离线待同步"
                hasPendingSync -> "；等待同步"
                else -> ""
            }
            val receipt = when {
                syncFailed -> "定好了，$timeText 这台手机会响，但同步失败"
                hasPendingSync && !online -> "定好了，$timeText 这台手机会响，连上网后同步"
                else -> "定好了，$timeText 这台手机会响"
            }
            return ReminderFact(
                outcome = ReminderOutcome.ThisPhoneWillRing,
                reason = ReminderReason.ExactRegistered,
                willRingOnThisPhone = true,
                exactOnThisPhone = true,
                needsNotificationPermission = false,
                needsExactAlarmPermission = false,
                hasPendingSync = hasPendingSync,
                oldPlanMayStillRing = false,
                recordZone = zone,
                phoneZone = phoneZone,
                zoneDiffers = differs,
                zoneLabel = zoneLabel,
                plannedAt = at,
                timeText = timeText,
                phoneTimeText = phoneTime,
                homeLine = "$timeText 提醒你，还有 $rel",
                detailLine = "$timeText 提醒你，还有 $rel",
                detailNote = withZoneHint("这台手机已设好，断网也会响$syncSuffix", differs, phoneTime),
                receiptLine = receipt,
            )
        }

        if (alarmState == "inexact" || (alarmState == "registered" && !canExactAlarm)) {
            val syncSuffix = when {
                syncFailed -> "；同步失败"
                hasPendingSync && !online -> "；离线待同步"
                hasPendingSync -> "；等待同步"
                else -> ""
            }
            return ReminderFact(
                outcome = ReminderOutcome.ThisPhoneWillRing,
                reason = ReminderReason.InexactRegistered,
                willRingOnThisPhone = true,
                exactOnThisPhone = false,
                needsNotificationPermission = false,
                needsExactAlarmPermission = true,
                hasPendingSync = hasPendingSync,
                oldPlanMayStillRing = false,
                recordZone = zone,
                phoneZone = phoneZone,
                zoneDiffers = differs,
                zoneLabel = zoneLabel,
                plannedAt = at,
                timeText = timeText,
                phoneTimeText = phoneTime,
                homeLine = "$timeText 本机提醒（可能晚几分钟）",
                detailLine = "$timeText 提醒你，还有 $rel（可能晚几分钟）",
                detailNote = withZoneHint("这台手机已设好近似提醒，可能晚几分钟$syncSuffix", differs, phoneTime),
                receiptLine = "定好了，$timeText 这台手机会响，可能晚几分钟",
            )
        }

        // 即使有权限，只要 Reminders.refresh 尚未把当前计划写入 alarm:<id>，就不能声称本机会响。
        return ReminderFact(
            outcome = ReminderOutcome.WillNotRing,
            reason = ReminderReason.NotRegisteredYet,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = !canExactAlarm,
            hasPendingSync = hasPendingSync,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = at,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = "$timeText，本机还没设上，到点不会响",
            detailLine = "$timeText，本机还没设上，到点不会响",
            detailNote = withZoneHint("时间已记下，但还没登记到本机闹钟，目前到点不会响", differs, phoneTime),
            receiptLine = "时间已存本机，但还没登记上闹钟，目前到点不会响",
        )
    }

    // 2. 已配对且本机不是主提醒设备：本机一定不会响。
    if (syncFailed) {
        val oldRisk = hadServerPlan
        val note = if (oldRisk) "改期同步失败，另一台设备上的旧提醒仍可能响起"
        else "同步失败，另一台提醒设备还没收到"
        return ReminderFact(
            outcome = ReminderOutcome.WillNotRing,
            reason = ReminderReason.SyncFailed,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = true,
            oldPlanMayStillRing = oldRisk,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = at,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = "$timeText，同步失败，提醒未生效",
            detailLine = "$timeText，同步失败，这台手机不会响",
            detailNote = withZoneHint(note, differs, phoneTime),
            receiptLine = if (oldRisk) "时间已存本机，但同步失败，旧提醒仍可能响起" else "时间已存本机，但同步失败，另一台设备还没收到",
        )
    }

    if (hasPendingSync) {
        val oldRisk = hadServerPlan
        val note = when {
            oldRisk && !online -> "目前离线，改期还没同步，另一台设备上的旧提醒仍可能响起"
            oldRisk -> "正在同步给另一台提醒设备，同步前旧提醒仍可能响起"
            !online -> "这台手机不会响，连上网后同步给另一台提醒设备"
            else -> "这台手机不会响，等待同步给另一台提醒设备"
        }
        val receipt = when {
            oldRisk && !online -> "已存本机，离线待同步，同步前旧提醒仍可能响起"
            oldRisk -> "已存本机，待同步到另一台提醒设备，同步前旧提醒仍可能响起"
            !online -> "已存本机，离线待同步，连上网后由另一台设备提醒"
            else -> "已存本机，待同步到另一台提醒设备"
        }
        return ReminderFact(
            outcome = ReminderOutcome.PendingSync,
            reason = ReminderReason.AwaitingSync,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = true,
            oldPlanMayStillRing = oldRisk,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = at,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = if (online) "$timeText，待同步到另一台设备" else "$timeText，离线待同步，这台手机不会响",
            detailLine = if (online) "$timeText，待同步，这台手机不会响" else "$timeText，离线待同步，这台手机不会响",
            detailNote = withZoneHint(note, differs, phoneTime),
            receiptLine = receipt,
        )
    }

    return when (setupState) {
        "registered" -> ReminderFact(
            outcome = ReminderOutcome.OtherDeviceWillRing,
            reason = ReminderReason.OtherDeviceRegistered,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = false,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = at,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = "$timeText，由另一台设备提醒",
            detailLine = "$timeText，由另一台设备提醒",
            detailNote = withZoneHint("这台手机不会响，已在你的另一台提醒设备上设好", differs, phoneTime),
            receiptLine = "定好了，$timeText 由另一台设备提醒，这台手机不会响",
        )
        "delivered" -> ReminderFact(
            outcome = ReminderOutcome.PastDue,
            reason = ReminderReason.Delivered,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = false,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = at,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = "$timeText，另一台设备已提醒",
            detailLine = "$timeText，另一台设备已提醒",
            detailNote = withZoneHint("提醒设备已回报送达", differs, phoneTime),
            receiptLine = "另一台设备已提醒过",
        )
        "permission_denied" -> ReminderFact(
            outcome = ReminderOutcome.WillNotRing,
            reason = ReminderReason.OtherDevicePermissionDenied,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = false,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = at,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = "$timeText，另一台设备关了通知，不会响",
            detailLine = "$timeText，另一台设备关了通知，不会响",
            detailNote = withZoneHint("提醒设备关掉了通知，这台手机也不会响", differs, phoneTime),
            receiptLine = "时间已同步，但另一台提醒设备关了通知，到点不会响",
        )
        // 近似提醒在协议里也报 failed（见 Reminders.refresh），所以只能说「可能不响」。
        "failed" -> ReminderFact(
            outcome = ReminderOutcome.MayNotRing,
            reason = ReminderReason.OtherDeviceFailed,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = false,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = at,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = "$timeText，另一台设备没设好，可能不响",
            detailLine = "$timeText，另一台设备没设好，可能不响",
            detailNote = withZoneHint("提醒设备没设上准点提醒，可能晚响或不响，请到那台设备上看看", differs, phoneTime),
            receiptLine = "时间已同步，但另一台提醒设备没设好，可能晚响或不响",
        )
        else -> ReminderFact(
            outcome = ReminderOutcome.PendingSync,
            reason = ReminderReason.OtherDeviceAwaiting,
            willRingOnThisPhone = false,
            exactOnThisPhone = false,
            needsNotificationPermission = false,
            needsExactAlarmPermission = false,
            hasPendingSync = false,
            oldPlanMayStillRing = false,
            recordZone = zone,
            phoneZone = phoneZone,
            zoneDiffers = differs,
            zoneLabel = zoneLabel,
            plannedAt = at,
            timeText = timeText,
            phoneTimeText = phoneTime,
            homeLine = "$timeText，等另一台设备设好",
            detailLine = "$timeText，将由另一台设备提醒，尚未设好",
            detailNote = withZoneHint("这台手机不会响，正等待提醒设备登记闹钟", differs, phoneTime),
            receiptLine = "时间已同步，等另一台提醒设备设好，这台手机不会响",
        )
    }
}

/**
 * 为系统提醒通知生成安全标题与正文。
 * 绝不回退到 `note` / `capture_notes`，也不从混入备注的旧正文或已清空正文里泄漏私密串。
 */
internal fun safeReminderNotification(
    record: JSONObject,
    at: Instant? = instantOf(record.str("remind_at")),
    phoneZone: ZoneId = ZoneId.systemDefault(),
): ReminderNotification {
    val privateNotes = collectPrivateNotes(record)
    val cleared = record.has("body_text") && record.str("body_text").isBlank()
    val rawTitle = record.str("title").trim()
    val safeTitle = cleanShareTitle(record, rawTitle, privateNotes, cleared).ifBlank { "有件事到时间了" }

    val safeBody = extractSafePublicBody(record, privateNotes, cleared).text
    val bodyRemainder = if (safeBody.isBlank()) "" else {
        val stripped = if (safeTitle != "有件事到时间了" && safeBody.lineSequence().first().trim() == safeTitle) {
            safeBody.substringAfter('\n', "").trim()
        } else safeBody
        if (repeats(safeTitle, stripped)) "" else stripped
    }

    val zone = effectiveRecordZone(record, record.str("reminder_state"), phoneZone)
    val zoneSuffix = if (at != null && zone.rules.getOffset(at) != phoneZone.rules.getOffset(at)) {
        "（${shortZoneName(zone)}）"
    } else ""
    val body = bodyRemainder.ifBlank { "到时间了$zoneSuffix" }
    return ReminderNotification(title = safeTitle, body = body)
}

/**
 * 为「一小时后」推迟完成后的无声结果通知生成真实文案：
 * 按实际登记结果与设备角色说真话，绝不把权限不足或登记失败说成准时提醒，也不泄漏备注。
 */
internal fun snoozeReceiptNotification(
    record: JSONObject,
    fact: ReminderFact,
    newAt: Instant,
    now: Instant = Instant.now(),
    phoneZone: ZoneId = ZoneId.systemDefault(),
): ReminderNotification {
    val safe = safeReminderNotification(record, newAt, phoneZone)
    val zone = fact.recordZone
    val sameDay = newAt.atZone(zone).toLocalDate() == now.atZone(zone).toLocalDate()
    val clock = if (sameDay) TodoTime.format(newAt, zone, "HH:mm") else TodoTime.headline(newAt, now, zone)
    val timeLabel = if (fact.zoneDiffers) "$clock（${fact.zoneLabel}）" else clock
    val title = when (fact.outcome) {
        ReminderOutcome.ThisPhoneWillRing -> when (fact.reason) {
            ReminderReason.InexactRegistered -> "$timeLabel 再提醒（可能晚几分钟）"
            else -> "$timeLabel 再提醒你"
        }
        ReminderOutcome.OtherDeviceWillRing -> "已改到 $timeLabel，由另一台设备提醒"
        ReminderOutcome.PendingSync -> if (fact.oldPlanMayStillRing) "已改到 $timeLabel，待同步" else "已改到 $timeLabel，待同步"
        ReminderOutcome.MayNotRing -> "已改到 $timeLabel，可能晚响或不响"
        else -> "已改到 $timeLabel，但目前不会响"
    }
    return ReminderNotification(title = title, body = safe.title)
}

private fun unscheduledFact(
    zone: ZoneId,
    phoneZone: ZoneId,
    zoneLabel: String,
    hasPendingSync: Boolean,
    syncFailed: Boolean,
    online: Boolean,
): ReminderFact = ReminderFact(
    outcome = ReminderOutcome.Unscheduled,
    reason = if (syncFailed) ReminderReason.SyncFailed else if (hasPendingSync) ReminderReason.AwaitingSync else ReminderReason.None,
    willRingOnThisPhone = false,
    exactOnThisPhone = false,
    needsNotificationPermission = false,
    needsExactAlarmPermission = false,
    hasPendingSync = hasPendingSync,
    oldPlanMayStillRing = false,
    recordZone = zone,
    phoneZone = phoneZone,
    zoneDiffers = false,
    zoneLabel = zoneLabel,
    plannedAt = null,
    timeText = "",
    phoneTimeText = "",
    homeLine = "还没定时间",
    detailLine = "还没定时间",
    detailNote = if (hasPendingSync) "已存本机，等待同步到其他设备" else "",
    receiptLine = when {
        syncFailed -> "不提醒了，已存本机，但同步失败"
        hasPendingSync && !online -> "不提醒了，已存本机，连上网后同步"
        hasPendingSync -> "不提醒了，已存本机，等待同步"
        else -> "不提醒了"
    },
)

internal fun parseAlarmState(alarmRegistration: String, currentPlan: String): String {
    if (alarmRegistration.isBlank() || currentPlan.isBlank()) return ""
    val sep = alarmRegistration.lastIndexOf(':')
    if (sep <= 0 || sep >= alarmRegistration.lastIndex) return ""
    val revision = alarmRegistration.substring(0, sep)
    val state = alarmRegistration.substring(sep + 1)
    val revInstant = instantOf(revision)
    val planInstant = instantOf(currentPlan)
    val matches = revision == currentPlan || (revInstant != null && revInstant == planInstant)
    return if (matches) state else ""
}

private fun effectiveRecordZone(record: JSONObject, state: String, phoneZone: ZoneId): ZoneId {
    val raw = (if (state == "proposed") record.str("proposed_timezone") else "")
        .ifBlank { record.str("timezone") }
    return if (raw.isBlank()) phoneZone else runCatching { ZoneId.of(raw) }.getOrDefault(phoneZone)
}

internal fun shortZoneName(zone: ZoneId): String {
    val full = zone.getDisplayName(TextStyle.FULL, Locale.SIMPLIFIED_CHINESE)
        .replace("标准时间", "时间")
        .trim()
    return full.ifBlank { zone.id }
}
