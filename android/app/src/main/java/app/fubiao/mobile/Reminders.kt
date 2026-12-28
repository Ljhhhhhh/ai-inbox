package app.fubiao.mobile

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import android.os.Bundle
import org.json.JSONArray
import org.json.JSONObject

object Reminders {
    internal const val CHANNEL = "confirmed_tasks"
    internal const val NOTIFICATION_ID = 10
    const val ACTION = "app.fubiao.mobile.REMIND"
    const val OPEN = "app.fubiao.mobile.OPEN"
    const val DONE = "app.fubiao.mobile.REMINDER_DONE"
    const val SNOOZE = "app.fubiao.mobile.REMINDER_SNOOZE"
    const val UNDO = "app.fubiao.mobile.REMINDER_UNDO"
    const val EXTRA_SPACE_ID = "space_id"

    internal interface Responder {
        fun respond(context: Context, event: String, id: String, revision: String, plan: String): Boolean
    }

    internal interface BroadcastDispatcher {
        fun dispatch(receiver: BroadcastReceiver, context: Context, intent: Intent): Boolean
    }

    @Volatile
    internal var sunsetResponder: Responder? = null

    @Volatile
    internal var sunsetBroadcastDispatcher: BroadcastDispatcher? = null

    /** 到点通知带上它对应的时间和空间；别处完成、取消、改期或切换账号后据此撤掉。 */
    private const val SHOWN_REVISION = "fubiao.revision"
    internal const val SHOWN_SPACE = "fubiao.space"

    internal fun shouldHandleSpace(intentSpaceId: String?, activeSpace: AccountSpace): Boolean {
        val target = runCatching { AccountSpace.fromId(intentSpaceId) }.getOrNull() ?: return false
        return target == activeSpace
    }

    internal fun shouldWithdrawNotification(
        shownSpaceId: String?,
        shownRevision: String,
        activeSpace: AccountSpace,
        record: JSONObject?,
    ): Boolean = !shouldHandleSpace(shownSpaceId, activeSpace) || outdated(shownRevision, record)

    internal fun outdated(shownRevision: String, record: JSONObject?): Boolean =
        record?.active() != true || revision(record) != shownRevision

    internal fun alarmUri(space: AccountSpace, id: String): Uri = when (space) {
        AccountSpace.Default -> Uri.parse("fubiao://reminder/$id")
        is AccountSpace.Account -> Uri.parse("fubiao://reminder/${space.spaceId}/$id")
    }

    private fun manager(context: Context) = context.getSystemService(NotificationManager::class.java)
    private fun alarms(context: Context) = context.getSystemService(AlarmManager::class.java)

    fun canNotify(context: Context): Boolean =
        (Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED) && manager(context).areNotificationsEnabled() &&
            manager(context).getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE

    fun canExact(context: Context): Boolean = Build.VERSION.SDK_INT < 31 || alarms(context).canScheduleExactAlarms()

    fun revision(record: JSONObject): String = record.str("remind_at")

    private fun alarm(
        context: Context,
        id: String,
        revision: String,
        event: String = ACTION,
        space: AccountSpace = SpaceManager.activeSpace(context),
    ): PendingIntent = actionIntent(context, id, revision, event, space = space)

    internal fun actionIntent(
        context: Context,
        id: String,
        revision: String,
        event: String = ACTION,
        plan: String = "",
        space: AccountSpace = SpaceManager.activeSpace(context),
    ): PendingIntent =
        PendingIntent.getBroadcast(context, 0, Intent(context, ReminderReceiver::class.java).apply {
            action = event
            data = alarmUri(space, id)
            putExtra("revision", revision)
            putExtra(EXTRA_SPACE_ID, space.spaceId)
            if (plan.isNotBlank()) putExtra("plan", plan)
        }, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    /** 按记录栏里选的时间定下或不设提醒，返回定下的时间。失败时记录保持「待确认」。 */
    internal fun applyDraft(context: Context, id: String, draft: QuickDraft): String {
        val record = Store.of(context).record(id)?.takeIf { it.str("type") == Kind.task.name } ?: return ""
        val zone = recordZone(record).id
        return runCatching {
            if (draft.remindAt.isNotEmpty()) {
                update(context, record, "confirmed", draft.remindAt, zone)
                draft.remindAt
            } else {
                if (draft.remindOff && record.str("reminder_state") == "proposed") update(context, record, "unscheduled")
                ""
            }
        }.getOrDefault("")
    }

    fun update(context: Context, record: JSONObject, action: String, date: String = "",
               timezone: String = record.str("timezone")) {
        val store = Store.of(context)
        val id = record.str("id")
        val updated = record.copy()
        val history = updated.optJSONArray("reminder_history") ?: JSONArray()
        val normalized = if (date.isBlank()) "" else java.time.Instant.parse(date)
            .truncatedTo(java.time.temporal.ChronoUnit.SECONDS).toString()
        val time = normalized.ifBlank { record.str("remind_at") }
        history.put(json("action" to action, "remind_at" to time, "at" to now()))
        updated.put("reminder_history", history)
        updated.put("local_plan", uuid())
        when (action) {
            "confirmed", "rescheduled" -> {
                require((epoch(date) ?: 0L) > System.currentTimeMillis()) { "请选择未来时间。" }
                updated.put("reminder_state", "scheduled").put("remind_at", normalized).put("timezone", timezone)
                    .put("review_after", "")
                store.action("reminder", id, json("base_version" to record.optLong("reminder_version"),
                    "remind_at" to normalized, "timezone" to timezone), updated)
                manager(context).cancel(id, 10)
            }
            "completed", "cancelled", "unscheduled" -> {
                val status = when (action) {
                    "completed" -> "done"
                    "cancelled" -> "dropped"
                    else -> "open"
                }
                updated.put("reminder_state", action).put("remind_at", "").put("proposed_at", "")
                if (action == "unscheduled") updated.put("review_after", "no-date")
                if (action == "unscheduled" && (record.active() || record.optLong("reminder_version") > 0)) {
                    store.action("reminder", id, json("base_version" to record.optLong("reminder_version")), updated)
                } else {
                    store.action("task", id, json("status" to status), updated)
                }
                manager(context).cancel(id, 10)
            }
        }
        refresh(context)
        SyncWorker.enqueue(context)
    }

    /** 撤销指定空间在系统里登记的全部闹钟与通知，不改动该空间数据库里的提醒记录。 */
    fun clearForSpace(context: Context, space: AccountSpace) {
        val appContext = context.applicationContext ?: context
        val store = Store.of(appContext, space)
        val alarmIds = store.atomicRead {
            store.get("alarms").split(':').filter(String::isNotBlank).toSet()
        }
        val alarmManager = alarms(appContext)
        for (id in alarmIds) {
            val pendingIntent = alarm(appContext, id, "", ACTION, space)
            alarmManager.cancel(pendingIntent)
            pendingIntent.cancel()
        }
        val notificationManager = manager(appContext)
        for (shown in notificationManager.activeNotifications) {
            val shownSpace = shown.notification.extras.getString(SHOWN_SPACE)
            if (shouldHandleSpace(shownSpace, space)) {
                val tag = shown.tag
                if (tag != null) notificationManager.cancel(tag, shown.id)
                else notificationManager.cancel(shown.id)
            }
        }
    }

    fun refresh(context: Context, space: AccountSpace = SpaceManager.activeSpace(context)) {
        val appContext = context.applicationContext ?: context
        if (SpaceManager.activeSpace(appContext) != space) return
        val store = Store.of(appContext, space)
        store.atomicRead {
            if (SpaceManager.activeSpace(appContext) != space) return@atomicRead
            val network = Network.forSpace(appContext, space)
            val device = runCatching { JSONObject(store.get("device")) }.getOrDefault(JSONObject())
            val primary = !network.paired || device.optBoolean("is_primary_reminder", true)
            val oldIds = store.get("alarms").split(':').filter(String::isNotBlank).toSet()
            val valid = mutableSetOf<String>()
            for (record in store.records()) {
                val id = record.str("id")
                val at = epoch(record.str("remind_at")) ?: continue
                if (!record.active() || !primary) continue
                val locallyDelivered = store.delivered(id, revision(record))
                val unchanged = !store.activePending().any { it.target == id && it.kind in listOf("task", "reminder") }
                if (locallyDelivered) {
                    if (network.paired && unchanged) report(network, record, "delivered")
                    continue
                }
                if (at <= System.currentTimeMillis()) continue
                val intent = alarm(appContext, id, revision(record), ACTION, space)
                val state = when {
                    !canNotify(appContext) -> "permission_denied"
                    else -> runCatching {
                        if (canExact(appContext)) {
                            alarms(appContext).setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent)
                            "registered"
                        } else {
                            alarms(appContext).setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent)
                            "inexact"
                        }
                    }.getOrDefault("failed")
                }
                if (state in listOf("registered", "inexact")) valid.add(id)
                val registration = "${revision(record)}:$state"
                if (registration != store.get("alarm:$id")) store.set("alarm:$id", registration)
                if (network.paired && unchanged) {
                    val wireState = if (state == "inexact") "failed" else state
                    report(network, record, wireState, if (state == "inexact") "未获准准时提醒，已登记近似提醒。" else null)
                }
            }
            for (id in oldIds - valid) {
                val pendingIntent = alarm(appContext, id, "", ACTION, space)
                alarms(appContext).cancel(pendingIntent)
                pendingIntent.cancel()
                val current = store.record(id)
                if (current?.active() != true || !primary) {
                    manager(appContext).cancel(id, 10)
                    store.set("alarm:$id", "")
                }
            }
            val shownManager = manager(appContext)
            for (shown in shownManager.activeNotifications) {
                val shownSpace = shown.notification.extras.getString(SHOWN_SPACE)
                val at = shown.notification.extras.getString(SHOWN_REVISION).orEmpty()
                val id = shown.tag ?: continue
                if (shouldWithdrawNotification(shownSpace, at, space, store.record(id))) {
                    shownManager.cancel(id, 10)
                }
            }
            val joined = valid.joinToString(":")
            if (store.get("alarms") != joined) store.set("alarms", joined)
        }
    }

    private fun report(network: Network, record: JSONObject, state: String, detail: String? = null) {
        val id = record.str("reminder_id")
        val plan = record.optLong("plan_version")
        if (id.isBlank() || plan == 0L) return
        val stamp = "$plan:$state"
        if (network.store.get("delivery:$id") == stamp) return
        network.queue("POST", "/reminders/$id/deliveries",
            json("plan_version" to plan, "state" to state, "detail" to detail, "occurred_at" to now()),
            record.str("id"), "delivery")
        network.store.set("delivery:$id", stamp)
    }

    /** 通知上的按钮。完成只要事项还开着就生效；延后只作用于通知对应的那个时间。 */
    fun respond(context: Context, event: String, id: String, revision: String, plan: String = "") {
        // 先让 Edition 初始化，冷进程收到广播时处理器才已挂上。
        Edition.captureActivity
        if (sunsetResponder?.respond(context, event, id, revision, plan) == true) return
        if (event == UNDO) return
        val store = Store.of(context)
        store.atomicRead {
            val record = store.record(id)
            val handled = runCatching {
                if (record == null) return@runCatching
                if (event == DONE && record.openTask()) {
                    update(context, record, "completed")
                } else if (event == SNOOZE && record.active() && revision(record) == revision) {
                    update(context, record, "rescheduled", java.time.Instant.now().plusSeconds(3600).toString())
                }
            }.isSuccess
            // 没写成就留着通知，免得以为已经处理了。
            if (handled) manager(context).cancel(id, NOTIFICATION_ID)
        }
    }

    fun fire(context: Context, id: String, revision: String, space: AccountSpace = SpaceManager.activeSpace(context)) {
        val appContext = context.applicationContext ?: context
        if (SpaceManager.activeSpace(appContext) != space) return
        val store = Store.of(appContext, space)
        store.atomicRead {
            if (SpaceManager.activeSpace(appContext) != space) return@atomicRead
            val record = store.record(id) ?: return@atomicRead
            if (!record.active() || revision(record) != revision || store.delivered(id, revision)) return@atomicRead
            val at = epoch(record.str("remind_at")) ?: return@atomicRead
            val delta = System.currentTimeMillis() - at
            if (delta < 0 || delta > 60 * 60 * 1000 || !canNotify(appContext)) return@atomicRead
            val manager = manager(appContext)
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "已确认的待办", NotificationManager.IMPORTANCE_HIGH))
            val open = PendingIntent.getActivity(appContext, 0, Intent(appContext, MainActivity::class.java).apply {
                action = OPEN
                data = Uri.parse("fubiao://item/$id")
                putExtra(EXTRA_SPACE_ID, space.spaceId)
                flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            manager.notify(id, 10, NotificationCompat.Builder(appContext, CHANNEL)
                .setSmallIcon(app.fubiao.mobile.R.drawable.fubiao_notification_icon)
                .setContentIntent(open)
                .apply {
                    Edition.dressReminder(
                        this,
                        appContext,
                        record,
                        alarm(appContext, id, revision, DONE, space),
                        alarm(appContext, id, revision, SNOOZE, space),
                        space,
                    )
                }
                .setAutoCancel(true)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .addExtras(Bundle().apply {
                    putString(SHOWN_REVISION, revision)
                    putString(SHOWN_SPACE, space.spaceId)
                })
                .build())
            store.markDelivered(id, revision)
            val network = Network.forSpace(appContext, space)
            if (network.paired && !store.activePending().any { it.target == id && it.kind in listOf("reminder", "task") }) {
                report(network, record, "delivered")
            }
            SyncWorker.enqueue(appContext, space)
        }
    }
    internal fun handleBroadcast(context: Context, intent: Intent) {
        val appContext = context.applicationContext ?: context
        val activeSpace = SpaceManager.activeSpace(appContext)
        val event = intent.action.orEmpty()
        if (event in listOf(ACTION, DONE, SNOOZE, UNDO)) {
            val intentSpaceId = intent.getStringExtra(EXTRA_SPACE_ID)
            if (!shouldHandleSpace(intentSpaceId, activeSpace)) return
            val id = intent.data?.lastPathSegment ?: return
            val revision = intent.getStringExtra("revision").orEmpty()
            val plan = intent.getStringExtra("plan").orEmpty()
            if (event == ACTION) fire(appContext, id, revision, activeSpace)
            else respond(appContext, event, id, revision, plan)
        } else {
            refresh(appContext, activeSpace)
            SyncWorker.enqueue(appContext, activeSpace)
        }
    }
}

class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // 先让 Edition 初始化，冷进程收到广播时后台调度器才已挂上。
        Edition.captureActivity
        if (Reminders.sunsetBroadcastDispatcher?.dispatch(this, context, intent) == true) return
        Reminders.handleBroadcast(context, intent)
    }
}
