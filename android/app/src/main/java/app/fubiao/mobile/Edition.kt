package app.fubiao.mobile

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.accessibility.AccessibilityManager
import android.widget.RemoteViews
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.toArgb
import androidx.core.app.NotificationCompat
import app.fubiao.mobile.sunset.Day
import app.fubiao.mobile.sunset.QuickCaptureActivity
import app.fubiao.mobile.sunset.SunsetApp
import app.fubiao.mobile.sunset.SunsetTheme
import app.fubiao.mobile.sunset.TaskChange
import app.fubiao.mobile.sunset.TaskUndo
import app.fubiao.mobile.sunset.parsePrimaryReminder
import app.fubiao.mobile.sunset.persistTask
import app.fubiao.mobile.sunset.reminderFact
import app.fubiao.mobile.sunset.restoreTask
import app.fubiao.mobile.sunset.safeReminderNotification
import app.fubiao.mobile.sunset.snoozeReceiptNotification
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** 共用逻辑和界面之间的接缝：主界面、快速收下的入口、小组件和通知的样子从这里取。 */
internal object Edition {
    internal val AccentColor = Day.teal.toArgb()
    internal const val ReceiptBaseTimeoutMs = 5000L

    val captureActivity: Class<*> = QuickCaptureActivity::class.java

    init {
        Reminders.sunsetResponder = SunsetReminderResponder
        Reminders.sunsetBroadcastDispatcher = SunsetBroadcastDispatcher
    }

    @Composable
    fun App(dark: Boolean, store: Store, network: Network, voice: Voice, quick: QuickCapture, destination: String,
            request: Int, foreground: Boolean) = SunsetTheme(dark) { SunsetApp(store, network, voice, quick, destination, request, foreground) }

    fun widget(context: Context, widthDp: Int, heightDp: Int) =
        RemoteViews(context.packageName, widgetLayout(widthDp, heightDp)).apply {
            // 任何一次完整刷新都回到平常版。落纸条的那版只在真的存好之后换上。
            setViewVisibility(R.id.widget_back, View.VISIBLE)
            setViewVisibility(R.id.widget_saved, View.GONE)
            setTextViewText(R.id.widget_text, widgetHint(widthDp, heightDp))
            setOnClickPendingIntent(R.id.widget_open, open(context, "home"))
        }

    /** 宽不到 220 dp 算窄，高不到 130 dp 算矮；尺寸未知（0）按 4×2。 */
    internal fun widgetLayout(widthDp: Int, heightDp: Int): Int {
        val short = heightDp in 1 until 130
        return when {
            isNarrowWidget(widthDp) -> if (short) R.layout.capture_widget_small else R.layout.capture_widget_square
            short -> R.layout.capture_widget_row
            else -> R.layout.capture_widget
        }
    }

    /** 宽版不够宽时用短句；最窄的 2×1 放不下字就只留浮标和声波键，点纸面照样能写。 */
    internal fun widgetHint(widthDp: Int, heightDp: Int): String = when {
        !isNarrowWidget(widthDp) -> if (widthDp in 1 until 280) "记一句" else "记一句，或贴链接"
        widthDp < 134 && widgetLayout(widthDp, heightDp) == R.layout.capture_widget_small -> ""
        else -> "记一句"
    }

    /** 从小组件记下并且存好以后：纸条落进海里、浮标沉一下，约 4 秒后换回平常版。 */
    fun celebrateWidget(context: Context, widgetId: Int) {
        val app = context.applicationContext
        val manager = AppWidgetManager.getInstance(app) ?: return
        val provider: ComponentName
        val layouts: List<Pair<Int, Int>>
        if (widgetId == AppWidgetManager.INVALID_APPWIDGET_ID) {
            provider = ComponentName(app, CaptureWidget::class.java)
            layouts = manager.getAppWidgetIds(provider).map { id ->
                val options = manager.getAppWidgetOptions(id)
                id to widgetLayout(options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH),
                    options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT))
            }
        } else {
            val info = manager.getAppWidgetInfo(widgetId) ?: return
            val layout = info.initialLayout
            if (info.provider.packageName != app.packageName ||
                (layout != R.layout.capture_widget_text && layout != R.layout.capture_widget_voice)) return
            provider = info.provider
            layouts = listOf(widgetId to layout)
        }
        if (layouts.isEmpty()) return
        layouts.forEach { (id, layout) ->
            manager.partiallyUpdateAppWidget(id, RemoteViews(app.packageName, layout).apply {
                setViewVisibility(R.id.widget_back, View.GONE)
                setViewVisibility(R.id.widget_saved, View.VISIBLE)
            })
        }
        Handler(Looper.getMainLooper()).postDelayed({
            refreshWidgets(app, provider, layouts.map { it.first }.toIntArray())
        }, 4000)
    }

    /** 切换空间时恢复小组件平常态，清掉可能的收下动画残留。 */
    fun resetWidget(context: Context) {
        val app = context.applicationContext ?: context
        val manager = AppWidgetManager.getInstance(app) ?: return
        listOf(CaptureWidget::class.java, TextCaptureWidget::class.java, VoiceCaptureWidget::class.java).forEach { type ->
            val provider = ComponentName(app, type)
            refreshWidgets(app, provider, manager.getAppWidgetIds(provider))
        }
    }

    private fun refreshWidgets(context: Context, provider: ComponentName, ids: IntArray) {
        if (ids.isEmpty()) return
        context.sendBroadcast(
            Intent()
                .setComponent(provider)
                .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids),
        )
    }

    fun dressReminder(
        builder: NotificationCompat.Builder,
        context: Context,
        record: JSONObject,
        done: PendingIntent,
        snooze: PendingIntent,
        space: AccountSpace = SpaceManager.activeSpace(context),
    ) {
        val copy = safeReminderNotification(record, instantOf(record.str("remind_at")))
        builder.setContentTitle(copy.title)
            .setContentText(copy.body)
            .setColor(AccentColor)
            .addAction(0, "做完了", done)
            .addAction(0, "一小时后", snooze)
            .addAction(0, "换个时间", open(context, "time:${record.str("id")}", space))
    }

    internal fun open(
        context: Context,
        route: String,
        space: AccountSpace? = null,
    ): PendingIntent = PendingIntent.getActivity(context, 0,
        Intent(context, MainActivity::class.java)
            .setData(Uri.parse("fubiao://open/$route"))
            .putExtra(MainActivity.EXTRA_OPEN_ROUTE, route)
            .apply { if (space != null) putExtra(Reminders.EXTRA_SPACE_ID, space.spaceId) }
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    internal fun recommendedReceiptTimeoutMs(context: Context, baseMs: Long = ReceiptBaseTimeoutMs): Long {
        if (Build.VERSION.SDK_INT < 29) return baseMs
        val accessibility = context.getSystemService(AccessibilityManager::class.java) ?: return baseMs
        return accessibility.getRecommendedTimeoutMillis(
            baseMs.toInt(),
            AccessibilityManager.FLAG_CONTENT_TEXT or AccessibilityManager.FLAG_CONTENT_CONTROLS,
        ).toLong().coerceAtLeast(baseMs)
    }
}

internal sealed interface SunsetUndoOutcome {
    data object Stale : SunsetUndoOutcome
    data class Restored(val record: JSONObject) : SunsetUndoOutcome
}

/**
 * 广播后台调度器：通过 goAsync + 串行后台线程执行登记、数据库与同步，
 * 确保主线程不再调用 Store.records，且正常/异常/提交失败均释放 PendingResult。
 */
internal object SunsetBroadcastDispatcher : Reminders.BroadcastDispatcher {
    private val worker: ExecutorService = Executors.newSingleThreadExecutor { task ->
        Thread(task, "fubiao-sunset-reminder").apply { isDaemon = true }
    }

    override fun dispatch(receiver: BroadcastReceiver, context: Context, intent: Intent): Boolean {
        val appContext = context.applicationContext ?: context
        val copy = Intent(intent)
        val pending = receiver.goAsync()
        return dispatchWith(
            finish = { pending?.finish() },
            submit = { task -> worker.execute(task) },
            work = { Reminders.handleBroadcast(appContext, copy) },
        )
    }

    internal fun dispatchWith(
        finish: () -> Unit,
        submit: (Runnable) -> Unit,
        work: () -> Unit,
    ): Boolean {
        val finished = AtomicBoolean(false)
        fun finishOnce() {
            if (finished.compareAndSet(false, true)) runCatching { finish() }
        }
        try {
            submit(Runnable {
                try {
                    work()
                } catch (_: Throwable) {
                    // 后台广播异常不得漏掉 finish 或击穿进程。
                } finally {
                    finishOnce()
                }
            })
        } catch (_: Throwable) {
            finishOnce()
        }
        return true
    }
}

internal object SunsetReminderResponder : Reminders.Responder {
    override fun respond(context: Context, event: String, id: String, revision: String, plan: String): Boolean {
        return when (event) {
            Reminders.DONE -> { handleDone(context, id); true }
            Reminders.SNOOZE -> { handleSnooze(context, id, revision); true }
            Reminders.UNDO -> { handleUndo(context, id, revision, plan); true }
            else -> false
        }
    }

    private fun manager(context: Context) = context.getSystemService(NotificationManager::class.java)

    private fun ensureChannel(context: Context) {
        manager(context).createNotificationChannel(
            NotificationChannel(Reminders.CHANNEL, "已确认的待办", NotificationManager.IMPORTANCE_HIGH)
        )
    }

    private fun isOnline(context: Context): Boolean = runCatching {
        context.getSystemService(ConnectivityManager::class.java)?.activeNetwork != null
    }.getOrDefault(false)

    private fun handleDone(context: Context, id: String) {
        val store = Store.of(context)
        val result = runCatching {
            store.sunsetTransaction {
                val current = store.record(id)
                if (current == null || !current.openTask()) return@sunsetTransaction false
                store.persistTask(id, TaskChange.Complete)
                true
            }
        }
        if (result.isFailure) return
        if (result.getOrDefault(false)) {
            runCatching { Reminders.refresh(context) }
            runCatching { SyncWorker.enqueue(context) }
        }
        manager(context).cancel(id, Reminders.NOTIFICATION_ID)
    }

    private fun handleSnooze(context: Context, id: String, revision: String) {
        val store = Store.of(context)
        val now = Instant.now()
        val newAt = now.plusSeconds(3600).truncatedTo(ChronoUnit.SECONDS)
        val committed = runCatching {
            store.sunsetTransaction {
                val current = store.record(id) ?: return@sunsetTransaction Pair<TaskUndo?, Boolean>(null, true)
                if (!current.openTask()) return@sunsetTransaction Pair<TaskUndo?, Boolean>(null, true)
                if (!current.active() || Reminders.revision(current) != revision) {
                    return@sunsetTransaction Pair<TaskUndo?, Boolean>(null, false)
                }
                val zone = recordZone(current).id
                val undo = store.persistTask(id, TaskChange.Reschedule, newAt.toString(), zone)
                Pair(undo, false)
            }
        }.getOrElse { return }

        val (undo, shouldCancel) = committed
        if (undo == null) {
            if (shouldCancel) manager(context).cancel(id, Reminders.NOTIFICATION_ID)
            return
        }

        runCatching { Reminders.refresh(context) }
        runCatching { SyncWorker.enqueue(context) }

        val network = Network(context)
        val snapshot = store.atomicRead {
            val updated = store.record(id)
            val primary = parsePrimaryReminder(store.get("device"))
            val alarmReg = store.get("alarm:$id")
            val pending = store.pending().filter { it.target == id }
            Triple(updated, Pair(primary, alarmReg), pending)
        }
        val updated = snapshot.first ?: return
        val (primary, alarmReg) = snapshot.second
        val pending = snapshot.third
        val fact = reminderFact(
            record = updated,
            paired = network.paired,
            isPrimaryReminder = primary,
            canNotify = Reminders.canNotify(context),
            canExactAlarm = Reminders.canExact(context),
            alarmRegistration = alarmReg,
            pending = pending,
            online = isOnline(context),
            now = now,
            phoneZone = ZoneId.systemDefault(),
            currentPlan = newAt.toString(),
            locallyDelivered = false,
        )
        val copy = snoozeReceiptNotification(updated, fact, newAt, now)
        val timeoutMs = Edition.recommendedReceiptTimeoutMs(context)
        val activeSpace = SpaceManager.activeSpace(context)
        val undoIntent = Reminders.actionIntent(context, id, newAt.toString(), Reminders.UNDO, undo.plan, activeSpace)
        runCatching {
            ensureChannel(context)
            manager(context).notify(
                id,
                Reminders.NOTIFICATION_ID,
                NotificationCompat.Builder(context, Reminders.CHANNEL)
                    .setSmallIcon(R.drawable.fubiao_notification_icon)
                    .setContentTitle(copy.title)
                    .setContentText(copy.body)
                    .setColor(Edition.AccentColor)
                    .setContentIntent(Edition.open(context, "detail:$id", activeSpace))
                    .setSilent(true)
                    .setOnlyAlertOnce(true)
                    .setAutoCancel(true)
                    .setTimeoutAfter(timeoutMs)
                    .setCategory(NotificationCompat.CATEGORY_REMINDER)
                    .addExtras(android.os.Bundle().apply { putString(Reminders.SHOWN_SPACE, activeSpace.spaceId) })
                    .addAction(0, "撤销", undoIntent)
                    .build(),
            )
        }
    }

    private fun handleUndo(context: Context, id: String, revision: String, plan: String) {
        val store = Store.of(context)
        val outcome = runCatching {
            executeSunsetUndo(store, id, revision, plan)
        }.getOrElse { return }

        when (outcome) {
            SunsetUndoOutcome.Stale -> {
                val staleClose = store.atomicRead {
                    val cur = store.record(id)
                    cur == null || !cur.openTask() || Reminders.revision(cur) == revision
                }
                if (staleClose) manager(context).cancel(id, Reminders.NOTIFICATION_ID)
            }
            is SunsetUndoOutcome.Restored -> {
                runCatching { Reminders.refresh(context) }
                runCatching { SyncWorker.enqueue(context) }
                manager(context).cancel(id, Reminders.NOTIFICATION_ID)
            }
        }
    }

    /** 校验当前计划版本后原样撤销（原时间是否已过均恢复原提醒时间与状态；过去时间不新建本地闹钟也不补发迟到通知）。 */
    internal fun executeSunsetUndo(
        store: Store,
        id: String,
        revision: String,
        plan: String,
    ): SunsetUndoOutcome = store.sunsetTransaction {
        val current = store.record(id)?.takeIf { it.str("type") == "task" && it.str("deleted_at").isBlank() }
            ?: return@sunsetTransaction SunsetUndoOutcome.Stale
        val key = "sunset_task_undo:$id"
        val undo = store.get(key).takeIf(String::isNotBlank)?.let { runCatching { JSONObject(it) }.getOrNull() }
            ?: return@sunsetTransaction SunsetUndoOutcome.Stale
        if (plan.isBlank() || current.str("local_plan") != plan || undo.str("plan") != plan) {
            return@sunsetTransaction SunsetUndoOutcome.Stale
        }
        if (undo.str("state") != current.str("reminder_state")) {
            return@sunsetTransaction SunsetUndoOutcome.Stale
        }
        val currentAt = instantOf(current.str("remind_at"))
        if (instantOf(undo.str("time")) != currentAt) {
            return@sunsetTransaction SunsetUndoOutcome.Stale
        }
        if (revision.isNotBlank() && instantOf(revision) != currentAt) {
            return@sunsetTransaction SunsetUndoOutcome.Stale
        }

        if (undo.optJSONObject("before") == null) return@sunsetTransaction SunsetUndoOutcome.Stale
        store.restoreTask(id, TaskUndo(id, plan))
        SunsetUndoOutcome.Restored(store.record(id) ?: current)
    }
}
