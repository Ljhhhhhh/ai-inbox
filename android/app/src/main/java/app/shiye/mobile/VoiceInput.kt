package app.shiye.mobile

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import kotlin.math.sqrt

internal const val MIN_VOICE_DURATION_MS = 600L
internal const val INPUT_HOLD_DELAY_MS = 220L
private const val VOICE_WAVE_BARS = 18

internal fun canHoldToRecord(
    voiceAvailable: Boolean,
    busy: Boolean,
    textEmpty: Boolean,
    imeVisible: Boolean
): Boolean = voiceAvailable && !busy && textEmpty && !imeVisible

internal fun shouldShowHomeSendButton(canSubmit: Boolean, busy: Boolean): Boolean =
    canSubmit || busy

/** 首页输入框的类型行何时展开；都不满足时是收起态，只留「当前类型」按钮。 */
internal fun showKindRow(focused: Boolean, imeVisible: Boolean, hasContent: Boolean, drawerOpen: Boolean,
                         picking: Boolean): Boolean = focused || imeVisible || hasContent || drawerOpen || picking

internal fun homeComposerHint(
    voiceAvailable: Boolean,
    imeVisible: Boolean,
    thinkActive: Boolean,
    chosen: Kind?
): String = when {
    voiceAvailable && !imeVisible ->
        if (thinkActive) "按住说话，并思考" else "打字，或按住说话"
    thinkActive -> "写下来，保存后自动思考…"
    chosen == Kind.article -> "粘贴一个链接…"
    chosen == Kind.idea -> "写下想法，一句话就够…"
    chosen == Kind.task -> "要做什么？例如明天下午三点交清单"
    chosen == Kind.note -> "写一条笔记…"
    else -> "记下想法或粘贴链接…"
}

internal fun conversationComposerHint(
    skill: String,
    hasAssistantQuestion: Boolean,
    isEmptyConversation: Boolean,
    voiceAvailable: Boolean,
    imeVisible: Boolean
): String {
    val holdHint = voiceAvailable && !imeVisible
    return when {
        skill == "grill_me" && hasAssistantQuestion ->
            if (holdHint) "回答这个问题，按住说话" else "回答这个问题…"
        skill == "grill_me" ->
            if (holdHint) "补充背景，按住说话" else "补充背景，或等待第一个问题…"
        isEmptyConversation ->
            if (holdHint) "问点什么，按住说话" else "问点什么…"
        else ->
            if (holdHint) "继续这条对话，按住说话" else "继续这条对话…"
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun rememberImeVisible(): Boolean =
    WindowInsets.isImeVisible || WindowInsets.ime.getBottom(LocalDensity.current) > 0

@Stable
internal class VoiceCaptureController(
    private val context: Context,
    private val voice: Voice,
    private val store: Store,
    private val scope: CoroutineScope,
    val show: (String) -> Unit,
    private val destination: () -> String = { "" },
    private val keepFinalized: (suspend (String, Long, String) -> Unit)? = null
) {
    var recording by mutableStateOf(false)
        private set
    var cancelling by mutableStateOf(false)
        private set
    var elapsedMs by mutableLongStateOf(0L)
        private set
    var levels by mutableStateOf(List(VOICE_WAVE_BARS) { 0.14f })
        private set

    private var activeAudioId = ""
    private var activeDestination = ""
    private var finalizing = false
    private var onRecorded: ((String, Long) -> Unit)? = null
    private var pollJob: Job? = null

    fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    fun start(onDone: (String, Long) -> Unit): Boolean {
        if (recording || finalizing) return false
        val audioId = uuid()
        val file = store.audio(audioId)
        val started = runCatching { voice.start(file) }.isSuccess
        if (!started) {
            show("无法启动录音，请检查麦克风权限或占用情况。")
            return false
        }
        activeAudioId = audioId
        activeDestination = destination()
        onRecorded = onDone
        recording = true
        cancelling = false
        elapsedMs = 0L
        levels = List(VOICE_WAVE_BARS) { 0.14f }
        pollJob?.cancel()
        pollJob = scope.launch {
            while (isActive && recording) {
                elapsedMs = voice.milliseconds()
                val raw = voice.amplitude().coerceIn(0f, 1f)
                val shaped = (0.14f + sqrt(raw) * 0.86f).coerceIn(0.14f, 1f)
                levels = levels.drop(1) + shaped
                delay(60L)
            }
        }
        return true
    }

    fun updateCancelling(next: Boolean) {
        if (recording) cancelling = next
    }

    fun finishOrCancel(cancel: Boolean) {
        if (!recording) return
        pollJob?.cancel()
        pollJob = null
        val audioId = activeAudioId
        val callback = onRecorded
        val target = activeDestination
        recording = false
        cancelling = false
        activeAudioId = ""
        onRecorded = null
        if (cancel) {
            voice.abort()
            return
        }
        val measured = voice.milliseconds()
        if (measured < MIN_VOICE_DURATION_MS) {
            voice.abort()
            show("说话时间太短")
            return
        }
        val preserve = keepFinalized
        if (preserve != null) {
            finalizing = true
            scope.launch {
                try {
                    val duration = withContext(Dispatchers.IO) {
                        voice.finish().also { preserve(audioId, it, target) }
                    }
                    callback?.invoke(audioId, maxOf(duration, MIN_VOICE_DURATION_MS))
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    show("录音保存失败，请重试。")
                } finally {
                    finalizing = false
                }
            }
            return
        }
        runCatching { voice.finish() }
            .onSuccess { duration ->
                callback?.invoke(audioId, maxOf(duration, MIN_VOICE_DURATION_MS))
            }
            .onFailure {
                store.audio(audioId).delete()
                show("录音保存失败，请重试。")
            }
    }

    fun abortIfActive() {
        if (recording) finishOrCancel(cancel = keepFinalized == null)
    }
}

@Composable
internal fun rememberVoiceCaptureController(
    voice: Voice,
    store: Store,
    show: (String) -> Unit
): VoiceCaptureController {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val controller = remember(context, voice, store) {
        VoiceCaptureController(context, voice, store, scope, show)
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, controller) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) controller.abortIfActive()
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            controller.abortIfActive()
        }
    }
    return controller
}

internal fun Modifier.holdToRecord(
    enabled: Boolean,
    controller: VoiceCaptureController,
    holdDelayMs: Long,
    onShortTap: (() -> Unit)? = null,
    onBeforeStart: () -> Unit = {},
    onRecorded: (audioId: String, durationMs: Long) -> Unit
): Modifier = composed {
    val currentEnabled by rememberUpdatedState(enabled)
    val currentOnShortTap by rememberUpdatedState(onShortTap)
    val currentOnBeforeStart by rememberUpdatedState(onBeforeStart)
    val currentOnRecorded by rememberUpdatedState(onRecorded)
    val view = LocalView.current
    val density = LocalDensity.current
    val cancelThresholdPx = with(density) { 84.dp.toPx() }
    val touchSlop = LocalViewConfiguration.current.touchSlop
    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        controller.show(if (granted) "已开启麦克风权限，按住输入框即可说话" else "需要麦克风权限才能录语音")
    }

    pointerInput(controller, holdDelayMs) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            if (!currentEnabled) return@awaitEachGesture
            down.consume()
            val pointerId = down.id
            val startPos = down.position
            var endedBeforeHold = false
            var movedTooMuch = false

            if (holdDelayMs > 0L) {
                val deadline = SystemClock.uptimeMillis() + holdDelayMs
                while (true) {
                    val remaining = deadline - SystemClock.uptimeMillis()
                    if (remaining <= 0L) break
                    val event = withTimeoutOrNull(remaining) {
                        awaitPointerEvent(PointerEventPass.Initial)
                    } ?: break
                    val change = event.changes.firstOrNull { it.id == pointerId }
                    if (change == null || !change.pressed) {
                        change?.consume()
                        endedBeforeHold = true
                        break
                    }
                    if ((change.position - startPos).getDistance() > touchSlop) {
                        movedTooMuch = true
                        break
                    }
                    change.consume()
                }
                if (endedBeforeHold) {
                    currentOnShortTap?.invoke()
                    return@awaitEachGesture
                }
                if (movedTooMuch || !currentEnabled) return@awaitEachGesture
            }

            if (!controller.hasPermission()) {
                permissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                return@awaitEachGesture
            }

            currentOnBeforeStart()
            if (!controller.start(currentOnRecorded)) return@awaitEachGesture
            view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)

            var wasCancelling = false
            try {
                while (true) {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                    val change = event.changes.firstOrNull { it.id == pointerId }
                    if (change == null) {
                        controller.finishOrCancel(cancel = true)
                        break
                    }
                    change.consume()
                    val upwardDrag = startPos.y - change.position.y
                    val isCancelling = upwardDrag >= cancelThresholdPx
                    if (isCancelling != wasCancelling) {
                        wasCancelling = isCancelling
                        controller.updateCancelling(isCancelling)
                        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                    }
                    if (!change.pressed) {
                        controller.finishOrCancel(cancel = isCancelling)
                        if (!isCancelling) {
                            val confirm = if (Build.VERSION.SDK_INT >= 30) HapticFeedbackConstants.CONFIRM
                            else HapticFeedbackConstants.VIRTUAL_KEY
                            view.performHapticFeedback(confirm)
                        }
                        break
                    }
                }
            } catch (ex: CancellationException) {
                controller.abortIfActive()
                throw ex
            }
        }
    }
}

@Composable
internal fun VoiceRecordingOverlay(
    controller: VoiceCaptureController,
    modifier: Modifier = Modifier
) {
    val palette = ShiyePalette
    BackHandler(controller.recording) {
        controller.finishOrCancel(cancel = true)
    }
    AnimatedVisibility(
        visible = controller.recording,
        enter = fadeIn(tween(120)),
        exit = fadeOut(tween(120)),
        modifier = modifier.fillMaxSize()
    ) {
        val cancelling = controller.cancelling
        val bubbleBg by animateColorAsState(
            if (cancelling) palette.rust else palette.pine,
            tween(FeedbackMillis), label = "voice-bubble-bg"
        )
        val cancelSize by animateDpAsState(
            if (cancelling) 66.dp else 54.dp,
            tween(FeedbackMillis), label = "voice-cancel-size"
        )
        val cancelBg by animateColorAsState(
            if (cancelling) palette.rust else palette.composerSurface.copy(alpha = 0.92f),
            tween(FeedbackMillis), label = "voice-cancel-bg"
        )
        val cancelTint by animateColorAsState(
            if (cancelling) Color.White else palette.ink,
            tween(FeedbackMillis), label = "voice-cancel-tint"
        )
        val dockBg by animateColorAsState(
            if (cancelling) palette.composerBar.copy(alpha = 0.72f) else palette.composerSurface,
            tween(FeedbackMillis), label = "voice-dock-bg"
        )

        Box(
            Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.48f))
        ) {
            // 中上部：微信风格实时声波胶囊 + 不限时长计时
            Surface(
                color = bubbleBg,
                shape = RoundedCornerShape(24.dp),
                shadowElevation = 12.dp,
                modifier = Modifier
                    .align(Alignment.Center)
                    .padding(bottom = 112.dp)
                    .widthIn(min = 196.dp, max = 264.dp)
            ) {
                Column(
                    Modifier.padding(horizontal = 24.dp, vertical = 20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Row(
                        Modifier.height(34.dp),
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        controller.levels.forEach { level ->
                            val barHeight = (6f + level * 26f).dp
                            Box(
                                Modifier
                                    .width(3.5.dp)
                                    .height(barHeight)
                                    .clip(CircleShape)
                                    .background(Color.White.copy(alpha = 0.92f))
                            )
                        }
                    }
                    Text(
                        formatVoiceDuration(controller.elapsedMs),
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = Color.White,
                        style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum")
                    )
                }
            }

            // 下部：取消圆钮 + 底部弧形松开发送区（同时支持 TalkBack 点按完成或取消）
            Column(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .padding(bottom = 26.dp)
                        .clip(RoundedCornerShape(24.dp))
                        .clickable(role = Role.Button, onClickLabel = "取消录音") {
                            controller.finishOrCancel(cancel = true)
                        }
                        .semantics(mergeDescendants = true) { contentDescription = "取消录音" }
                        .padding(horizontal = 12.dp, vertical = 4.dp)
                ) {
                    Box(
                        Modifier
                            .size(cancelSize)
                            .clip(CircleShape)
                            .background(cancelBg),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(Icons.Outlined.Close, null, Modifier.size(24.dp), tint = cancelTint)
                    }
                    Text(
                        if (cancelling) "松开取消" else "上滑取消",
                        fontSize = 13.sp,
                        fontWeight = if (cancelling) FontWeight.SemiBold else FontWeight.Medium,
                        color = if (cancelling) Color.White else Color.White.copy(alpha = 0.82f)
                    )
                }

                Surface(
                    color = dockBg,
                    shape = RoundedCornerShape(topStart = 96.dp, topEnd = 96.dp),
                    shadowElevation = 14.dp,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(topStart = 96.dp, topEnd = 96.dp))
                        .clickable(role = Role.Button, onClickLabel = "发送语音") {
                            controller.finishOrCancel(cancel = false)
                        }
                        .semantics(mergeDescendants = true) {
                            contentDescription = if (cancelling) "松开手指，取消发送" else "发送语音"
                            liveRegion = LiveRegionMode.Polite
                        }
                ) {
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .navigationBarsPadding()
                            .padding(top = 24.dp, bottom = 26.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            painterResource(R.drawable.shiye_voice),
                            null,
                            Modifier.size(24.dp),
                            tint = if (cancelling) palette.quiet else palette.pine
                        )
                        Text(
                            if (cancelling) "松开手指，取消发送" else "松开发送",
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = if (cancelling) palette.quiet else palette.pine
                        )
                    }
                }
            }
        }
    }
}

@Composable
internal fun VoiceAttachmentRow(
    attachment: JSONObject,
    messageText: String,
    paired: Boolean,
    playingId: String,
    loadingId: String,
    onTogglePlay: (String) -> Unit
) {
    val palette = ShiyePalette
    val attId = attachment.str("id")
    val durationMs = attachment.optLong("duration_ms")
    val extractState = attachment.str("extract_state")
    val extractErr = attachment.optJSONObject("extract_error")?.str("message").orEmpty()
    val playing = playingId == attId
    val loading = loadingId == attId

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            Modifier
                .clip(RoundedCornerShape(12.dp))
                .background(palette.onPine.copy(alpha = 0.14f))
                .clickable(enabled = !loading && attId.isNotBlank(), role = Role.Button,
                    onClickLabel = if (playing) "停止播放语音" else "播放语音") {
                    onTogglePlay(attId)
                }
                .padding(horizontal = 10.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp)
        ) {
            if (loading) {
                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp, color = palette.onPine)
            } else {
                Icon(painterResource(R.drawable.shiye_voice), null, Modifier.size(16.dp), tint = palette.onPine)
            }
            Text(
                buildString {
                    append(if (playing) "正在播放" else "语音")
                    if (durationMs > 0L) {
                        append(" · ")
                        append(formatVoiceShort(durationMs))
                    }
                },
                fontSize = 13.sp,
                fontWeight = FontWeight.Medium,
                color = palette.onPine
            )
        }
        if (messageText.isBlank()) {
            val statusText = when {
                extractState in listOf("failed", "unavailable") -> extractErr.ifBlank { "语音转写失败，可点击下方重试回复" }
                !paired -> "已存本机，配对后自动上传转写"
                else -> "正在云端转写…"
            }
            Text(
                statusText,
                fontSize = 12.sp,
                lineHeight = 18.sp,
                color = palette.onPine.copy(alpha = 0.82f)
            )
        }
    }
}
