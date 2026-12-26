package app.fubiao.mobile.sunset

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.animation.*
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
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
import app.fubiao.mobile.*
import app.fubiao.mobile.R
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
    var rescheduling by rememberSaveable(id) { mutableStateOf(false) }
    var stayedInApp by rememberSaveable(id) { mutableStateOf(false) }
    var followupRecording by remember(id) { mutableStateOf(false) }

    LaunchedEffect(app.recorder.recording) {
        if (!app.recorder.recording) {
            followupRecording = false
            if (app.recordingRouteOverride == followupVoiceRoute(id)) app.recordingRouteOverride = null
        }
    }
    DisposableEffect(id) {
        onDispose {
            if (app.recordingRouteOverride == followupVoiceRoute(id)) app.recordingRouteOverride = null
        }
    }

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
                app.say("没开通知，先在浮标里看", act = null)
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

    fun dismissCandidate() {
        if (busy) return
        busy = true
        scope.launch {
            try {
                app.dismissTaskCandidate(id)
                    .onSuccess { changed ->
                        if (changed) {
                            reloadTick++
                            app.say("不再提醒，待办已保留", act = null)
                        }
                    }
                    .onFailure { err -> app.warn(err.message ?: "没能保存，请再试一次。") }
            } finally {
                busy = false
            }
        }
    }

    fun revertToIdea() {
        if (busy) return
        busy = true
        scope.launch {
            try {
                app.revertTaskToIdea(id)
                    .onSuccess { changed ->
                        if (changed) app.say("已改回想法", act = null)
                    }
                    .onFailure { err -> app.warn(err.message ?: "没能改回想法，请再试一次。") }
            } finally {
                busy = false
            }
        }
    }

    fun startFollowupVoice() {
        if (busy || app.recorder.recording) return
        followupRecording = true
        app.recordingRouteOverride = followupVoiceRoute(id)
        app.recorder.start { audioId, duration ->
            followupRecording = false
            if (app.recordingRouteOverride == followupVoiceRoute(id)) app.recordingRouteOverride = null
            app.scope.launch {
                app.keepFollowupVoice(id, audioId, duration)
                    .onSuccess { newId ->
                        app.say("录音已存本机，识别后给你核对", act = null)
                        app.go("detail:$newId")
                    }
                    .onFailure { err ->
                        app.warn(err.message ?: "录音暂未保存，已留在本机可重试。")
                    }
            }
        }
    }

    val requestFollowupMic = rememberMicrophonePermission(app.recorder, onTyping = {}, onGranted = ::startFollowupVoice)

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

    val title = record.str("title").ifBlank { "没有标题的待办" }
    val completed = fact.outcome == ReminderOutcome.Completed
    var reducedMotion by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { reducedMotion = motionOff() }
    val dusk = animateFloatAsState(
        targetValue = taskSeaSettledLevel(fact.outcome),
        animationSpec = if (reducedMotion) snap() else if (completed) TideMotion.sunSetSpec() else TideMotion.sunUndoSpec(),
        label = "task-sea",
    )
    val night = rememberUpdatedState(c.dark)
    val headerDepth = with(androidx.compose.ui.platform.LocalDensity.current) { 23.dp.toPx() }
    val shift = rememberUpdatedState(headerDepth)
    val sea = remember { SeaLook(parallaxPx = { -shift.value }, night = { if (night.value) 1f else 0f },
        sunDropDp = { dusk.value * TideMotion.SunDropMaxDp }, lamp = { dusk.value }, showTerns = false) }
    val clock = fact.plannedAt?.let { TodoTime.format(it, fact.recordZone, "HH:mm") }
    val suggested = fact.outcome == ReminderOutcome.Proposed && fact.plannedAt?.isAfter(now) == true
    val offerRevert = open && shouldOfferRevertToIdea(record, fact.outcome)


    DetailReplyPage(
        app,
        record,
        hint = replyHint(Kind.task, inTalk = false, hasPendingQuestion = false),
        onCancelTask = { runTaskChange(TaskChange.Drop) },
        voiceBannerOverride = if (followupRecording) "说一句改这条待办，识别后先给你核对" else null,
        voiceTappedOverride = if (followupRecording) true else null,
        voiceTapFinishLabelOverride = if (followupRecording) "再点一下保存" else null,
        onVoicePanelFinishOverride = if (followupRecording) { cancel ->
            app.recorder.finishOrCancel(cancel)
            followupRecording = false
            if (cancel) app.say("没有留下录音", act = null)
        } else null,
        edgeToEdgeTop = true,
    ) {
        TideBars(c.dark)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Box(Modifier.fillMaxWidth().heightIn(min = 266.dp)) {
                SeaScene(Modifier.matchParentSize(), sea)
                BoxWithConstraints(Modifier.fillMaxWidth().statusBarsPadding().padding(bottom = 32.dp)) {
                    val titleWidth = maxWidth * .58f
                    val (enterShift, exitShift) = with(androidx.compose.ui.platform.LocalDensity.current) { 13.dp.roundToPx() to -10.dp.roundToPx() }
                    AnimatedContent(fact.outcome, transitionSpec = {
                        (fadeIn(tween(TideMotion.CompleteNewInDurationMs, TideMotion.CompleteNewInDelayMs)) +
                            slideInVertically(tween(TideMotion.CompleteNewInDurationMs, TideMotion.CompleteNewInDelayMs, EaseOut)) { enterShift }) togetherWith
                            (fadeOut(tween(TideMotion.CompleteOldOutMs)) +
                                slideOutVertically(tween(TideMotion.CompleteOldOutMs)) { exitShift })
                    }, label = "task-header") { shown ->
                        val allowAction = !busy && shown == fact.outcome
                        val shownOpen = shown !in setOf(ReminderOutcome.Completed, ReminderOutcome.Cancelled)
                        val header = when (shown) {
                            ReminderOutcome.Proposed -> "建议时间"
                            ReminderOutcome.PastDue -> "已到期"
                            ReminderOutcome.Unscheduled -> "没定时间"
                            ReminderOutcome.Completed -> "已完成"
                            ReminderOutcome.Cancelled -> "已取消"
                            else -> "提醒时间"
                        }
                        Column(Modifier.padding(start = 20.dp, top = 8.dp, end = 12.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                val tint = if (shown == ReminderOutcome.PastDue) c.onSkyDue else c.onSkyTeal
                                Icon(painterResource(if (shown == ReminderOutcome.Completed) R.drawable.sunset_tick else R.drawable.fubiao_bell),
                                    null, Modifier.size(16.dp), tint = tint)
                                Say(header, 12.5f, color = tint, strong = true, line = 18f / 12.5f)
                            }
                            if (clock != null && shownOpen) Num(clock, 52f, color = c.onSky, lineHeight = 72f, letterSpacing = -1.4f)
                            val small = clock != null && shownOpen
                            Words(title, if (small) 17f else 23f, Modifier.width(titleWidth).semantics { heading() },
                                color = c.onSky, medium = true, line = if (small) 25f / 17f else 33f / 23f,
                                lines = if (androidx.compose.ui.platform.LocalDensity.current.fontScale <= 1.3f) 2 else Int.MAX_VALUE)
                            ActRow(Modifier.padding(top = 12.dp)) {
                                if (shownOpen) {
                                    if (suggested) {
                                        TidePrimary("按这个时间提醒", enabled = allowAction) {
                                            runTaskChange(TaskChange.Confirm, record.str("proposed_at"), recordZone(record).id)
                                        }
                                    } else {
                                        TidePrimary("完成", enabled = allowAction, icon = R.drawable.sunset_tick) { runTaskChange(TaskChange.Complete) }
                                    }
                                    TideSoft(if (clock == null) "定个时间" else "改时间", enabled = allowAction) { rescheduling = true }
                                } else TideSoft("重新打开", enabled = allowAction) { runTaskChange(TaskChange.Reopen) }
                            }
                        }
                    }
                }
            }
            Column(Modifier.offset(y = (-26).dp).fillMaxWidth().clip(RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp))
                .background(c.paper).padding(horizontal = 20.dp, vertical = 18.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)) {
                if (showFaultPriority) {
                    val explanation = buildString {
                        append("这台手机关掉了浮标的通知。时间还留着，打开就能响。")
                        if (fact.zoneDiffers && fact.phoneTimeText.isNotBlank()) append(" 按${fact.zoneLabel}，对应本机 ${fact.phoneTimeText}。")
                    }
                    TideNotice(Tint.Warn, R.drawable.fubiao_bell, "系统通知未开启", explanation, action = ::requestNotifyPermission)
                    TideLink("先在应用里看", TideLinkFlush, enabled = !busy) {
                        stayedInApp = true
                        scope.launch(Dispatchers.IO) { app.store.set("notify_primer_dismissed", "true") }
                        app.say("好，打开浮标时会看到")
                    }
                } else if (currentEnv != null && (fact.detailNote.isNotBlank() || fact.needsExactAlarmPermission)) {
                    ReminderStatusCard(app, fact, ::requestNotifyPermission, modifier = Modifier, onRetryRegister = {
                        scope.launch {
                            withContext(Dispatchers.IO) { runCatching { Reminders.refresh(app.context) } }
                            reloadTick++
                        }
                    })
                }
                Say(fact.detailLine, 13.5f, color = c.sub, line = 20f / 13.5f)
                TaskVoiceExtraHints(app, record, open = open, unscheduled = fact.outcome == ReminderOutcome.Unscheduled)
                if (open && (record.str("remind_at").isNotBlank() || fact.outcome == ReminderOutcome.Proposed || offerRevert)) {
                    ActRow(TideLinkFlush) {
                        if (suggested) TideLink("做完了", enabled = !busy) { runTaskChange(TaskChange.Complete) }
                        if (fact.outcome == ReminderOutcome.Proposed) {
                            TideLink("不提醒了", enabled = !busy) { dismissCandidate() }
                        } else if (record.str("remind_at").isNotBlank()) {
                            TideLink("不提醒了", enabled = !busy) { runTaskChange(TaskChange.NoReminder) }
                        }
                        if (offerRevert) {
                            TideLink("改回想法", enabled = !busy) { revertToIdea() }
                        }
                    }
                }
                if (open) {
                    ActRow {
                        TideSoft(
                            label = if (followupRecording) "停止并保存改动" else "说一句改这条待办",
                            icon = R.drawable.sunset_mic,
                            enabled = !busy && (!app.recorder.recording || followupRecording),
                        ) {
                            if (followupRecording) {
                                app.recorder.finishOrCancel(false)
                                followupRecording = false
                            } else if (app.recorder.hasPermission()) {
                                startFollowupVoice()
                            } else {
                                requestFollowupMic()
                            }
                        }
                    }
                }
                PendingFollowupVoiceCard(app, id)
                TideVoiceProposalSection(app, record)
                VoiceSupplementsSection(app, record)
                if (notes.isNotEmpty()) TintCard(Tint.Mint) {
                    Heading("你的备注", color = c.teal)
                    notes.forEach { Words(it.trim()) }
                }
                if (record.objects("attachments").any { it.str("kind") != "audio" }) {
                    AttachmentsGallery(record.objects("attachments"), app.store, app.network) { app.warn(it) }
                }
                if (record.str("audio_id").isNotBlank()) CompactVoicePlayer(app, record, player)
                PendingTalkVoiceCard(app, id)
                RecordOrigin(app, record, recordWords(record))
                if (historyRows.isNotEmpty()) History(historyRows, fact.outcome == ReminderOutcome.Cancelled, fact.recordZone, now, Modifier)
            }
        }
    }
    if (rescheduling) RescheduleSheet(app, record) { rescheduling = false }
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
        else -> c.sub
    }
    val textColor = when {
        positive -> c.teal
        warning -> c.ink
        else -> c.ink
    }
    TintCard(if (warning || caution) Tint.Warn else Tint.Field, modifier) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(painterResource(R.drawable.fubiao_bell), null, Modifier.size(22.dp), tint = iconTint)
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
            ActRow(Modifier.padding(start = 26.dp, top = 4.dp)) {
                if (fact.needsNotificationPermission) {
                    TideLink("去打开通知", act = onEnableNotify)
                }
                if (showRetry) {
                    TideLink("重新登记", act = onRetryRegister)
                }
                if (showExact) {
                    TideLink("让它准时") {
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
                    TideLink("看待传内容") { app.go("pending") }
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
                            .background(if (index == 0) c.teal else c.grab)
                    )
                    Column(Modifier.padding(start = 16.dp)) {
                        Say(
                            text = historyWord(row.str("action"), planned, index == 0 && dropped),
                            size = 16f,
                            strong = index == 0,
                            color = if (index == 0) c.ink else c.sub,
                            line = 24f / 16f,
                        )
                        instantOf(row.str("at"))?.let {
                            Say(
                                text = TodoTime.headline(it, now, zone),
                                size = 13.5f,
                                color = c.sub,
                                line = 20f / 13.5f,
                            )
                        }
                    }
                }
            }
        }
    }
}

internal fun taskSeaSettledLevel(outcome: ReminderOutcome): Float =
    if (outcome == ReminderOutcome.Completed) 1f else 0f

internal fun historyWord(action: String, planned: String, dropped: Boolean): String = when (action) {
    "confirmed" -> "定${joined(planned)}"
    "rescheduled" -> "改${joined(planned).replaceFirst("在", "到")}"
    "due" -> "到点提醒过"
    "completed" -> "做完了"
    "cancelled" -> if (dropped) "取消了这件事" else "取消了提醒"
    "unscheduled" -> "取消了提醒"
    else -> "时间改过一次"
}
