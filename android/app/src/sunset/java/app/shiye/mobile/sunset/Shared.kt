package app.shiye.mobile.sunset

import android.Manifest
import android.app.NotificationManager
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import app.shiye.mobile.*
import app.shiye.mobile.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId

/** 按新版安全分享规则打开分享预览；没有可安全外发的字段时直接说明原因。 */
internal fun openSunsetShare(app: AppState, record: JSONObject) {
    when (val share = buildReadShare(record)) {
        is ReadShareResult.Ready -> app.go("share:${record.str("id")}")
        is ReadShareResult.Unavailable -> app.warn(share.reason)
    }
}

/** 该条记录在详情页录完但尚未成功发出的对话录音（跨强停保留）。 */
internal fun KeptRecording.targetsRecord(recordId: String): Boolean =
    route.substringAfter(':', "").substringBefore('/') == recordId

/** 在详情页展示未能发出的对话录音，允许回听、单次幂等「重试」或明确放弃。 */
@Composable
internal fun PendingTalkVoiceCard(app: AppState, recordId: String, modifier: Modifier = Modifier) {
    val scope = rememberCoroutineScope()
    val player = rememberRecordingPlayer(app.recorder.recording)
    var items by remember(recordId) { mutableStateOf<List<KeptRecording>>(emptyList()) }
    var retryingId by remember(recordId) { mutableStateOf("") }

    suspend fun reload() {
        items = app.pendingRecordings().filter { it.targetsRecord(recordId) }
    }

    LaunchedEffect(recordId, app.data.revision, app.returned, app.receipt) { reload() }
    if (items.isEmpty()) return

    Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        items.forEach { voice ->
            key(voice.id) {
                SoftCard(radius = 18.dp, padding = PaddingValues(horizontal = 16.dp, vertical = 14.dp)) {
                    Say("有段对话录音没发出去，还留在手机上", 15f, color = tones.rust, strong = true, line = 22f / 15f)
                    CompactVoicePlayer(
                        state = player.stateFor(voice.id, voice.durationMs),
                        onToggle = {
                            player.toggle(voice.id, voice.durationMs) {
                                withContext(Dispatchers.IO) {
                                    val local = app.store.audio(voice.id)
                                    if (local.isFile && local.length() > 0L) local
                                    else resolveRecordingFile(app, voice.id)
                                }
                            }
                        },
                        caption = "录音",
                        modifier = Modifier.padding(top = 6.dp),
                    )
                    ActRow(Flush.padding(top = 4.dp)) {
                        Quiet("重试", enabled = retryingId.isBlank() && !app.recorder.recording) {
                            if (retryingId.isNotBlank()) return@Quiet
                            retryingId = voice.id
                            scope.launch {
                                try {
                                    val ok = app.send(recordId, audioId = voice.id, durationMs = voice.durationMs)
                                    reload()
                                    if (ok) {
                                        app.say("已存本机，等待发送", "去看") { app.go("talk:$recordId") }
                                        delay(400)
                                        app.go("talk:$recordId")
                                    }
                                } finally {
                                    retryingId = ""
                                }
                            }
                        }
                        Quiet("不要了", color = tones.quiet, enabled = retryingId.isBlank()) {
                            player.stop()
                            scope.launch {
                                app.forgetRecording(voice.id)
                                reload()
                            }
                        }
                    }
                }
            }
        }
    }
}

/** 删掉之前确认纸（画板 45I）：弹纸 420 Out、退 340 In、遮罩 260 L，提交成功才离页。 */
@Composable
internal fun DeletePaper(app: AppState, record: JSONObject, close: () -> Unit) {
    val id = record.str("id")
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val slideSpanPx = with(density) { 370.dp.toPx() }
    val scrimAlpha = remember { Animatable(0f) }
    val sheetOffset = remember { Animatable(slideSpanPx) }
    var busy by remember(id) { mutableStateOf(false) }
    var closing by remember(id) { mutableStateOf(false) }
    var error by remember(id) { mutableStateOf("") }

    fun dismiss(after: () -> Unit = {}) {
        if (closing) return
        closing = true
        scope.launch {
            if (!motionOff()) {
                coroutineScope {
                    launch { scrimAlpha.animateTo(0f, tween(260, easing = LinearEasing)) }
                    launch { sheetOffset.animateTo(slideSpanPx, tween(340, easing = EaseIn)) }
                }
            }
            close()
            after()
        }
    }

    Dialog(
        onDismissRequest = { if (!busy) dismiss() },
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        // 去掉系统 Dialog 默认暗幕和进出窗动效，确保遮罩与确认纸按 260L / 420Out / 340In 精确运行。
        val view = LocalView.current
        SideEffect {
            (view.parent as? DialogWindowProvider)?.window?.apply {
                clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
                setDimAmount(0f)
                setWindowAnimations(0)
            }
        }
        // 等 Dialog 窗口挂好首帧再启动入场动画，避免窗口挂载耗时吃掉前段位移与淡入。
        LaunchedEffect(Unit) {
            if (motionOff()) {
                scrimAlpha.snapTo(1f)
                sheetOffset.snapTo(0f)
            } else {
                withFrameNanos {}
                coroutineScope {
                    launch { scrimAlpha.animateTo(1f, tween(260, easing = LinearEasing)) }
                    launch { sheetOffset.animateTo(0f, tween(420, easing = EaseOut)) }
                }
            }
        }
        BackHandler(enabled = !busy) { dismiss() }
        val bottomInset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
        Box(Modifier.fillMaxSize()) {
            Box(
                Modifier.fillMaxSize()
                    .graphicsLayer { alpha = scrimAlpha.value }
                    .background(Color(0x6B0C1512))
                    .semantics { contentDescription = "关掉" }
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        enabled = !busy && !closing,
                    ) { dismiss() },
            )
            Column(
                Modifier.align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .graphicsLayer { translationY = sheetOffset.value }
                    .clip(RoundedCornerShape(topStart = 32.dp, topEnd = 32.dp))
                    .background(tones.skyTop)
                    .draggable(
                        orientation = Orientation.Vertical,
                        enabled = !busy && !closing,
                        state = rememberDraggableState { delta ->
                            scope.launch {
                                val next = (sheetOffset.value + delta).coerceAtLeast(0f)
                                sheetOffset.snapTo(next)
                                scrimAlpha.snapTo((1f - next / slideSpanPx).coerceIn(0f, 1f))
                            }
                        },
                        onDragStopped = { velocity ->
                            if (sheetOffset.value > slideSpanPx * 0.28f || velocity > 900f) {
                                dismiss()
                            } else {
                                scope.launch {
                                    coroutineScope {
                                        launch { scrimAlpha.animateTo(1f, tween(180, easing = LinearEasing)) }
                                        launch { sheetOffset.animateTo(0f, tween(220, easing = EaseOut)) }
                                    }
                                }
                            }
                        },
                    )
                    .navigationBarsPadding()
                    .heightIn(min = (355.dp - bottomInset).coerceAtLeast(0.dp))
                    .verticalScroll(rememberScrollState())
                    .padding(start = Margin, top = 34.dp, end = Margin, bottom = 28.dp),
            ) {
                Say("删掉这一页？", 26f, Modifier.semantics { heading() }, strong = true, line = 38f / 26f)
                Say(
                    "删了就找不回来" + (if (record.active()) "，提醒也会一起取消" else "") + "。\n已经写进知识库的那份还在。",
                    16f,
                    Modifier.padding(top = 14.dp),
                    line = 28f / 16f,
                )
                if (error.isNotBlank()) {
                    Say(error, 14f, Modifier.padding(top = 10.dp), color = tones.rust, line = 22f / 14f)
                }
                ActRow(Modifier.padding(top = 40.dp)) {
                    if (!record.optBoolean("archived")) {
                        Act("改为归档", width = 118.dp, height = 46.dp, enabled = !busy && !closing) {
                            if (busy || closing) return@Act
                            busy = true
                            error = ""
                            scope.launch {
                                try {
                                    app.write {
                                        val cur = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@write false
                                        if (cur.optBoolean("archived")) return@write false
                                        save(cur.copy().put("archived", true))
                                        true
                                    }.onSuccess { changed ->
                                        if (changed) {
                                            dismiss {
                                                app.home()
                                                app.say("归档了，搜索里还能找到") {
                                                    app.scope.launch {
                                                        app.write {
                                                            val cur = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@write false
                                                            save(cur.copy().put("archived", false))
                                                        }
                                                    }
                                                }
                                            }
                                        } else {
                                            error = "这一页已经归档或不在了。"
                                        }
                                    }.onFailure {
                                        error = "没能归档，请再试一次。"
                                        app.warn(error)
                                    }
                                } finally {
                                    busy = false
                                }
                            }
                        }
                    }
                    Quiet("仍要删掉", color = tones.rust, enabled = !busy && !closing) {
                        if (busy || closing) return@Quiet
                        busy = true
                        error = ""
                        scope.launch {
                            try {
                                app.write(reminders = true) { deleteSunsetItem(id) }
                                    .onSuccess { deleted ->
                                        if (deleted) {
                                            runCatching {
                                                app.context.getSystemService(NotificationManager::class.java)
                                                    .cancel(id, Reminders.NOTIFICATION_ID)
                                            }
                                            dismiss {
                                                app.home()
                                                app.say("删掉了", act = null)
                                            }
                                        } else {
                                            error = "这一页已经不在了。"
                                        }
                                    }
                                    .onFailure {
                                        error = "没能删掉，请再试一次。"
                                        app.warn(error)
                                    }
                            } finally {
                                busy = false
                            }
                        }
                    }
                    Quiet("先留着", enabled = !busy && !closing) { dismiss() }
                }
            }
        }
    }
}

/** 定好时间后解释一次为什么要通知权限，再交给系统弹窗。 */
@Composable
internal fun NotifyPaper(app: AppState, time: String, close: () -> Unit) {
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        app.scope.launch {
            val (canNotify, canExact, primary) = withContext(Dispatchers.IO) {
                runCatching { Reminders.refresh(app.context) }
                val isPrimary = !app.data.paired || parsePrimaryReminder(app.store.get("device"))
                Triple(Reminders.canNotify(app.context), Reminders.canExact(app.context), isPrimary)
            }
            app.sync()
            close()
            when {
                granted && canNotify && primary && canExact -> app.say("通知已打开，已登记到这台手机", act = null)
                granted && canNotify && primary -> app.say("通知已打开，未开准时权限，可能晚几分钟", act = null)
                granted && canNotify -> app.say("通知已打开，提醒仍由另一台设备响", act = null)
                granted -> app.warn("系统里仍关着提醒通道，请检查通知设置")
                else -> app.say("没开通知，只在拾页里看得到", act = null)
            }
        }
    }
    val at = instantOf(time)?.let { TodoTime.headline(it, Instant.now(), ZoneId.systemDefault()) }
    Paper(
        close = close,
        padding = PaddingValues(start = Margin, top = 34.dp, end = Margin, bottom = 28.dp),
        spacing = 0.dp,
    ) {
        Say("到点要响一声吗？", 26f, Modifier.semantics { heading() }, strong = true, line = 38f / 26f)
        Say(
            "时间已经记下。打开通知，${at ?: "到点时"}手机会提醒你；不打开，就只在拾页里看得到。",
            16f,
            Modifier.padding(top = 14.dp),
            line = 28f / 16f,
        )
        ActRow(Modifier.padding(top = 28.dp)) {
            Act("打开通知", width = 118.dp, height = 46.dp) {
                app.scope.launch {
                    val asked = withContext(Dispatchers.IO) { app.store.get("notify_permission_asked") == "true" }
                    if (Build.VERSION.SDK_INT >= 33 && !asked) {
                        withContext(Dispatchers.IO) { app.store.set("notify_permission_asked", "true") }
                        request.launch(Manifest.permission.POST_NOTIFICATIONS)
                    } else {
                        runCatching {
                            app.context.startActivity(
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                    .putExtra(Settings.EXTRA_APP_PACKAGE, app.context.packageName)
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                        }
                        close()
                    }
                }
            }
            Quiet("先不用") {
                app.scope.launch(Dispatchers.IO) { app.store.set("notify_primer_dismissed", "true") }
                close()
            }
        }
    }
}

/** 记录不在了：删掉了，或还没同步过来。 */
@Composable
internal fun GonePage(app: AppState) = PlainPage(app) {
    Column {
        TopRow(app::back)
        Say("这一页不在了", 28f, Modifier.padding(horizontal = Margin).semantics { heading() }, strong = true)
        Say("可能已经删掉，或者还没同步到这台手机。", 16f, Modifier.padding(horizontal = Margin, vertical = 10.dp), color = tones.quiet)
    }
}
