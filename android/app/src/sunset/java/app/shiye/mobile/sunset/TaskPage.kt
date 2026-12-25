package app.shiye.mobile.sunset

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.shiye.mobile.*
import app.shiye.mobile.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId

/** 一件待办（画板 43H、44J）：最大的字是事，朱色是时间；一切状态来自真实提醒事实。 */
@Composable
internal fun TaskPage(app: AppState, record: JSONObject) {
    val c = tones
    val id = record.str("id")
    val scope = rememberCoroutineScope()
    val now = rememberNow()
    val phoneZone = ZoneId.systemDefault()
    val pending = app.data.pendingOf(id)
    val player = rememberRecordingPlayer(app.recorder.recording)

    var env by remember(id) { mutableStateOf<ReminderEnv?>(null) }
    var canNotify by remember { mutableStateOf(Reminders.canNotify(app.context)) }
    var canExact by remember { mutableStateOf(Reminders.canExact(app.context)) }
    var reloadTick by remember(id) { mutableIntStateOf(0) }
    var lastReturned by remember(id) { mutableIntStateOf(app.returned) }
    var busy by remember(id) { mutableStateOf(false) }
    var stayedInApp by rememberSaveable(id) { mutableStateOf(false) }

    LaunchedEffect(id, app.data.revision, app.returned, app.online, reloadTick) {
        val currentNotify = Reminders.canNotify(app.context)
        val currentExact = Reminders.canExact(app.context)
        canNotify = currentNotify
        canExact = currentExact
        if (currentNotify) stayedInApp = false
        val resumed = app.returned != lastReturned
        lastReturned = app.returned
        if (resumed || reloadTick > 0) {
            withContext(Dispatchers.IO) { runCatching { Reminders.refresh(app.context) } }
        }
        env = readReminderEnv(app.store, id, record.str("remind_at"))
    }

    val permissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { Reminders.refresh(app.context) } }
            canNotify = Reminders.canNotify(app.context)
            canExact = Reminders.canExact(app.context)
            if (canNotify) stayedInApp = false
            reloadTick++
            app.sync()
            if (!granted || !canNotify) {
                app.say("没开通知，先在拾页里看", act = null)
            }
        }
    }

    fun requestNotifyPermission() {
        scope.launch {
            val asked = withContext(Dispatchers.IO) { app.store.get("notify_permission_asked") == "true" }
            if (Build.VERSION.SDK_INT >= 33 && !asked) {
                withContext(Dispatchers.IO) { app.store.set("notify_permission_asked", "true") }
                permissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            } else {
                runCatching {
                    app.context.startActivity(
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, app.context.packageName)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                }
            }
        }
    }

    fun undoTaskChange(token: TaskUndo) {
        scope.launch {
            app.undoTask(id, token)
                .onSuccess {
                    reloadTick++
                    app.say("已撤销", act = null)
                }
                .onFailure { err ->
                    app.warn(err.message.orEmpty().ifBlank { "没能撤销。" })
                }
        }
    }

    fun runTaskChange(change: TaskChange, time: String = "", zone: String = "") {
        if (busy) return
        busy = true
        scope.launch {
            try {
                app.changeTask(id, change, time, zone)
                    .onSuccess { token ->
                        val (freshRecord, freshPending, freshEnv) = withContext(Dispatchers.IO) {
                            val r = app.store.record(id)
                            val p = app.store.pending().filter { it.target == id }
                            val e = readReminderEnvBlocking(app.store, id, r?.str("remind_at").orEmpty())
                            Triple(r, p, e)
                        }
                        val latestNotify = Reminders.canNotify(app.context)
                        val latestExact = Reminders.canExact(app.context)
                        canNotify = latestNotify
                        canExact = latestExact
                        env = freshEnv
                        val freshFact = freshRecord?.let {
                            reminderFact(
                                record = it,
                                paired = app.data.paired,
                                isPrimaryReminder = freshEnv.isPrimaryReminder,
                                canNotify = latestNotify,
                                canExactAlarm = latestExact,
                                alarmRegistration = freshEnv.alarmRegistration,
                                pending = freshPending,
                                online = app.online,
                                now = Instant.now(),
                                phoneZone = phoneZone,
                                currentPlan = it.str("remind_at"),
                                locallyDelivered = freshEnv.locallyDelivered,
                            )
                        }
                        val receiptText = when {
                            change == TaskChange.Reopen -> "重新打开了"
                            freshFact != null -> freshFact.receiptLine
                            else -> "改好了"
                        }
                        app.say(receiptText) { undoTaskChange(token) }
                        if (change == TaskChange.Confirm && freshFact?.needsNotificationPermission == true) {
                            val showPrimer = withContext(Dispatchers.IO) { needsNotifyPrimer(app.context, app.store) }
                            if (showPrimer) app.primer = time
                        }
                    }
                    .onFailure { err ->
                        app.warn(err.message ?: "没能保存，请再试一次。")
                    }
            } finally {
                busy = false
            }
        }
    }

    val currentEnv = env
    val fact = reminderFact(
        record = record,
        paired = app.data.paired,
        isPrimaryReminder = currentEnv?.isPrimaryReminder ?: !app.data.paired,
        canNotify = canNotify,
        canExactAlarm = canExact,
        alarmRegistration = currentEnv?.alarmRegistration.orEmpty(),
        pending = pending,
        online = app.online,
        now = now,
        phoneZone = phoneZone,
        currentPlan = record.str("remind_at"),
        locallyDelivered = currentEnv?.locallyDelivered == true,
    )
    val open = fact.outcome != ReminderOutcome.Completed && fact.outcome != ReminderOutcome.Cancelled
    val notifyDeniedFault = open && currentEnv != null &&
        fact.outcome == ReminderOutcome.WillNotRing &&
        fact.reason == ReminderReason.NotificationDenied
    val showFaultPriority = notifyDeniedFault && !stayedInApp
    val historyRows = remember(record) { record.objects("reminder_history").asReversed() }
    val notes = remember(record) {
        listOf(remainder(record), record.str("note")).filter { it.isNotBlank() }.distinct()
    }

    val scroll = rememberScrollState()
    DetailReplyPage(
        app = app,
        record = record,
        hint = replyHint(Kind.task, inTalk = false, hasPendingQuestion = false),
        onCancelTask = { runTaskChange(TaskChange.Drop) },
    ) {
            Column(
                Modifier.fillMaxSize()
                    .verticalScroll(scroll)
                    .padding(top = 12.dp, bottom = HillClearance),
            ) {
                Column(Modifier.padding(horizontal = Margin)) {
                    val title = record.str("title").ifBlank { "没有标题的待办" }
                    val titleSize = headlineSize(title)
                    Kai(
                        text = title,
                        size = titleSize,
                        modifier = Modifier.semantics { heading() },
                        color = if (open) c.ink else c.quiet,
                        medium = true,
                        line = if (titleSize >= 44f) 60f / 44f else 1.36f,
                        struck = !open,
                    )
                    val rustLine = open && (fact.plannedAt != null || fact.outcome == ReminderOutcome.Proposed)
                    Say(
                        text = fact.detailLine,
                        size = 16f,
                        modifier = Modifier.padding(top = 17.dp),
                        color = if (rustLine) c.rust else c.quiet,
                        strong = open,
                        line = 24f / 16f,
                    )
                    notes.forEachIndexed { i, line ->
                        Kai(line.trim(), 19f, Modifier.padding(top = if (i == 0) 11.dp else 10.dp), line = 30f / 19f)
                    }

                    if (showFaultPriority) {
                        val explanation = buildString {
                            append("这台手机关掉了拾页的通知。\n时间还留着，打开就能响。")
                            if (fact.zoneDiffers && fact.phoneTimeText.isNotBlank()) {
                                append("\n按${fact.zoneLabel}，对应本机 ${fact.phoneTimeText}。")
                            }
                        }
                        Say(
                            text = explanation,
                            size = 17f,
                            modifier = Modifier.padding(top = if (notes.isEmpty()) 25.dp else 18.dp),
                            line = 30f / 17f,
                        )
                        ActRow(Modifier.padding(top = 24.dp)) {
                            Act("去打开通知", width = 132.dp, height = 46.dp, enabled = !busy) {
                                requestNotifyPermission()
                            }
                            Quiet("先在应用里看", enabled = !busy) {
                                stayedInApp = true
                                scope.launch(Dispatchers.IO) { app.store.set("notify_primer_dismissed", "true") }
                                app.say("好，打开拾页时会看到", act = null)
                            }
                        }
                        // 故障优先态下，常规待办操作降为次级文字按钮，保持全页仅一个实色按钮。
                        ActRow(Flush.padding(top = 12.dp)) {
                            Quiet("做完了", enabled = !busy) { runTaskChange(TaskChange.Complete) }
                            Quiet("换个时间", enabled = !busy) { app.go("time:$id") }
                            if (record.str("remind_at").isNotBlank()) {
                                Quiet("不提醒了", enabled = !busy) { runTaskChange(TaskChange.NoReminder) }
                            }
                        }
                    } else if (open) {
                        ActRow(Modifier.padding(top = if (notes.isEmpty()) 28.dp else 31.dp)) {
                            if (fact.outcome == ReminderOutcome.Proposed && fact.plannedAt?.isAfter(now) == true) {
                                Act("就这个时间", width = 100.dp, height = 46.dp, enabled = !busy) {
                                    runTaskChange(TaskChange.Confirm, record.str("proposed_at"), recordZone(record).id)
                                }
                                Quiet("换个时间", enabled = !busy) { app.go("time:$id") }
                                Quiet("做完了", enabled = !busy) { runTaskChange(TaskChange.Complete) }
                            } else if (fact.outcome == ReminderOutcome.Proposed) {
                                Act("换个时间", width = 100.dp, height = 46.dp, enabled = !busy) { app.go("time:$id") }
                                Quiet("做完了", enabled = !busy) { runTaskChange(TaskChange.Complete) }
                                Quiet("不提醒了", enabled = !busy) { runTaskChange(TaskChange.NoReminder) }
                            } else {
                                Act("做完了", width = 100.dp, height = 46.dp, enabled = !busy) {
                                    runTaskChange(TaskChange.Complete)
                                }
                                Quiet(if (fact.plannedAt == null) "定个时间" else "换个时间", enabled = !busy) {
                                    app.go("time:$id")
                                }
                                if (record.str("remind_at").isNotBlank()) {
                                    Quiet("不提醒了", enabled = !busy) { runTaskChange(TaskChange.NoReminder) }
                                }
                            }
                        }
                    } else {
                        ActRow(Modifier.padding(top = if (notes.isEmpty()) 28.dp else 31.dp)) {
                            Act("重新打开", width = 112.dp, height = 46.dp, enabled = !busy) {
                                runTaskChange(TaskChange.Reopen)
                            }
                        }
                    }

                    if (record.objects("attachments").any { it.str("kind") != "audio" }) {
                        Box(Modifier.padding(top = 18.dp)) {
                            AttachmentsGallery(record.objects("attachments"), app.store, app.network) { app.warn(it) }
                        }
                    }
                    if (record.str("audio_id").isNotBlank()) {
                        Box(Modifier.padding(top = 18.dp)) {
                            CompactVoicePlayer(app, record, player)
                        }
                    }
                }

                PendingTalkVoiceCard(
                    app = app,
                    recordId = id,
                    modifier = Modifier.padding(horizontal = 20.dp).padding(top = 18.dp),
                )

                RecordOrigin(app, record, recordWords(record))

                // 正常态顺序（画板 43H）：先动作、再提醒历史、再整机状态卡。
                if (historyRows.isNotEmpty()) {
                    History(
                        rows = historyRows,
                        dropped = fact.outcome == ReminderOutcome.Cancelled,
                        zone = fact.recordZone,
                        now = now,
                        modifier = Modifier.padding(horizontal = Margin).padding(top = 47.dp),
                    )
                }

                if (currentEnv != null && !showFaultPriority &&
                    (fact.detailNote.isNotBlank() || fact.needsExactAlarmPermission)
                ) {
                    ReminderStatusCard(
                        app = app,
                        fact = fact,
                        onEnableNotify = ::requestNotifyPermission,
                        onRetryRegister = {
                            scope.launch {
                                withContext(Dispatchers.IO) { runCatching { Reminders.refresh(app.context) } }
                                reloadTick++
                            }
                        },
                        modifier = Modifier.padding(horizontal = 20.dp)
                            .padding(top = if (historyRows.isNotEmpty()) 36.dp else 24.dp),
                    )
                }
            }
    }
}

/** 整机提醒状态卡（画板 43H 底部）：四边一致浅底卡片，如实反映本机/他机/待同步/权限状态。 */
@Composable
private fun ReminderStatusCard(
    app: AppState,
    fact: ReminderFact,
    onEnableNotify: () -> Unit,
    onRetryRegister: () -> Unit,
    modifier: Modifier,
) {
    val c = tones
    val positive = (fact.outcome == ReminderOutcome.ThisPhoneWillRing && fact.exactOnThisPhone) ||
        fact.outcome == ReminderOutcome.OtherDeviceWillRing
    val warning = fact.outcome == ReminderOutcome.WillNotRing || fact.oldPlanMayStillRing
    val caution = fact.outcome == ReminderOutcome.MayNotRing ||
        fact.outcome == ReminderOutcome.PendingSync ||
        (fact.outcome == ReminderOutcome.ThisPhoneWillRing && !fact.exactOnThisPhone)
    val iconTint = when {
        positive -> c.good
        warning -> c.rust
        caution -> c.fair
        else -> c.quiet
    }
    val textColor = when {
        positive -> c.act
        warning -> c.ink
        else -> c.ink
    }
    SoftCard(
        modifier = modifier,
        radius = 18.dp,
        minHeight = 54.dp,
        padding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(painterResource(R.drawable.shiye_bell), null, Modifier.size(22.dp), tint = iconTint)
            Say(
                text = fact.detailNote,
                size = 15f,
                modifier = Modifier.padding(start = 12.dp).weight(1f),
                color = textColor,
                line = 24f / 15f,
            )
        }
        val showExact = fact.needsExactAlarmPermission &&
            (fact.willRingOnThisPhone || fact.reason == ReminderReason.RegistrationFailed)
        val showRetry = fact.reason == ReminderReason.RegistrationFailed || fact.reason == ReminderReason.NotRegisteredYet
        val showPending = fact.reason == ReminderReason.SyncFailed
        if (fact.needsNotificationPermission || showExact || showRetry || showPending) {
            ActRow(Modifier.padding(start = 24.dp, top = 4.dp)) {
                if (fact.needsNotificationPermission) {
                    Quiet("去打开通知", size = 14f, act = onEnableNotify)
                }
                if (showRetry) {
                    Quiet("重新登记", size = 14f, act = onRetryRegister)
                }
                if (showExact) {
                    Quiet("让它准时", size = 14f) {
                        runCatching {
                            app.context.startActivity(
                                Intent(
                                    Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                                    Uri.parse("package:${app.context.packageName}"),
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                        }
                    }
                }
                if (showPending) {
                    Quiet("看待传内容", size = 14f) { app.go("pending") }
                }
            }
        }
    }
}

/** 改过几次时间，最新的在上面（画板 43H：条目步长 60 dp，9 dp 圆点）。 */
@Composable
private fun History(
    rows: List<JSONObject>,
    dropped: Boolean,
    zone: ZoneId,
    now: Instant,
    modifier: Modifier,
) {
    val c = tones
    Column(modifier) {
        Heading("提醒记录", Modifier.padding(bottom = 12.dp))
        Column(verticalArrangement = Arrangement.spacedBy(17.dp)) {
            rows.forEachIndexed { index, row ->
                val planned = instantOf(row.str("remind_at"))?.let { TodoTime.headline(it, now, zone) }.orEmpty()
                Row {
                    Box(
                        Modifier.padding(start = 1.dp, top = 8.dp)
                            .size(9.dp)
                            .clip(CircleShape)
                            .background(if (index == 0) c.act else c.far)
                    )
                    Column(Modifier.padding(start = 16.dp)) {
                        Say(
                            text = historyWord(row.str("action"), planned, index == 0 && dropped),
                            size = 16f,
                            strong = index == 0,
                            color = if (index == 0) c.ink else c.quiet,
                            line = 24f / 16f,
                        )
                        instantOf(row.str("at"))?.let {
                            Say(
                                text = TodoTime.headline(it, now, zone),
                                size = 13.5f,
                                color = c.quiet,
                                line = 20f / 13.5f,
                            )
                        }
                    }
                }
            }
        }
    }
}

internal fun historyWord(action: String, planned: String, dropped: Boolean): String = when (action) {
    "confirmed" -> "定${joined(planned)}"
    "rescheduled" -> "改${joined(planned).replaceFirst("在", "到")}"
    "due" -> "到点提醒过"
    "completed" -> "做完了"
    "cancelled" -> if (dropped) "取消了这件事" else "取消了提醒"
    "unscheduled" -> "取消了提醒"
    else -> "时间改过一次"
}
