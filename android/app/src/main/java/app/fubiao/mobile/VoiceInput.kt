package app.fubiao.mobile

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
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
