package app.fubiao.mobile.sunset

import android.Manifest
import android.os.Build
import android.view.HapticFeedbackConstants
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.ui.composed
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.R
import app.fubiao.mobile.VoiceCancelDp
import app.fubiao.mobile.VoiceCaptureController
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.launch

internal val EaseOut = CubicBezierEasing(.2f, 0f, 0f, 1f)
internal val EaseIn = CubicBezierEasing(.5f, 0f, .9f, .4f)
internal val EaseIO = CubicBezierEasing(.45f, 0f, .2f, 1f)
internal val EasePull = CubicBezierEasing(.3f, 0f, .1f, 1f)
internal val EaseOver = CubicBezierEasing(.3f, 1.45f, .5f, 1f)
internal val EaseSwing = CubicBezierEasing(.25f, 1.2f, .45f, 1f)

internal sealed interface VoiceRole {
    val label: String

    class Speak(
        override val label: String,
        val releaseLabel: String,
        val tapFinishLabel: String,
        val cancelLabel: String = "不收了",
        val save: suspend (audioId: String, durationMs: Long) -> Boolean,
    ) : VoiceRole {
        constructor(label: String, save: suspend (String, Long) -> Boolean) :
            this(label, "松手收下", "点一下收下", "不收了", save)
    }

    /** true 已保存，false 保存失败，null 是打开界面等普通操作。 */
    class Tap(override val label: String, val icon: Int = R.drawable.sunset_tick, val enabled: Boolean = true,
              val muted: Boolean = false, val act: suspend () -> Boolean?) : VoiceRole
}

internal suspend fun motionOff(): Boolean = currentCoroutineContext()[MotionDurationScale]?.scaleFactor == 0f

@Stable
internal open class VoiceKeyState {
    var toggled by mutableStateOf(false)
    var wake by mutableStateOf(false)
    var kept by mutableStateOf(false)
    var working by mutableStateOf(false)
        private set
    val failureAlpha = Animatable(1f)

    suspend fun refuse() {
        if (motionOff()) failureAlpha.snapTo(1f)
        else failureAlpha.animateTo(1f, tween(210, easing = EaseOut))
    }

    suspend fun settle(block: suspend () -> Boolean?) {
        if (working) return
        working = true
        try {
            val saved = try {
                block()
            } catch (ex: CancellationException) {
                throw ex
            } catch (_: Exception) {
                false
            }
            when (saved) {
                true -> kept = false
                false -> refuse()
                null -> Unit
            }
        } finally {
            working = false
        }
    }
}

internal const val VoicePanelHeightDp = 300f
internal const val TideVoiceBars = 40
internal const val VoiceHoldMillis = 220L
internal const val CancelDistance = VoiceCancelDp

internal fun cancelPullDp(dragUpPx: Float, density: Float): Float {
    if (dragUpPx <= 0f || density <= 0f) return 0f
    val ratio = dragUpPx / (CancelDistance * density)
    return if (ratio <= 1f) ratio * 24f else 24f + (1f - 1f / (1f + (ratio - 1f) * .6f)) * 8f
}

private val Confirm = if (Build.VERSION.SDK_INT >= 30) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.VIRTUAL_KEY

/** 手势热区固定，录音面板出现时不会挪走按住的键。 */
@Composable
internal fun VoiceKey(role: VoiceRole, state: VoiceKeyState, recorder: VoiceCaptureController,
                      modifier: Modifier = Modifier, recordingScope: CoroutineScope = rememberCoroutineScope(),
                      width: Dp = 60.dp, height: Dp = 46.dp, onStart: (Boolean) -> Unit = {},
                      onTyping: () -> Unit = {}, onCancelled: () -> Unit = {}, choice: Boolean = false) {
    val c = tones
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    val current by rememberUpdatedState(role)
    val cancelAction by rememberUpdatedState(onCancelled)
    val offerChoice by rememberUpdatedState(choice)
    val beforeStart by rememberUpdatedState(onStart)
    val speak = role as? VoiceRole.Speak
    val tapRole = role as? VoiceRole.Tap
    val listening = recorder.recording && speak != null
    var pressed by remember { mutableStateOf(false) }
    val enabled = (tapRole?.enabled ?: true) && !state.working
    val canPress by rememberUpdatedState(enabled)

    fun begin(toggle: Boolean): Boolean {
        val voice = current as? VoiceRole.Speak ?: return false
        if (!canPress || recorder.recording) return false
        beforeStart(toggle)
        val started = recorder.start { audioId, duration -> recordingScope.launch {
            // 控制器先登记音频，提交在页面离开后仍继续。
            state.settle { voice.save(audioId, duration) }
        } }
        state.toggled = started && toggle
        if (started) view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        return started
    }
    fun finish(cancel: Boolean) {
        if (!recorder.recording) return
        recorder.finishOrCancel(cancel)
        state.toggled = false
        view.performHapticFeedback(if (cancel) HapticFeedbackConstants.CLOCK_TICK else Confirm)
        if (cancel) cancelAction()
    }
    val requestPermission = rememberMicrophonePermission(recorder, onTyping) { begin(toggle = true) }
    fun allowed(): Boolean {
        if (recorder.hasPermission()) return true
        requestPermission()
        return false
    }
    fun tap() {
        if (!canPress) return
        when (val now = current) {
            is VoiceRole.Tap -> {
                view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                scope.launch { state.settle(now.act) }
            }
            is VoiceRole.Speak -> if (recorder.recording) finish(cancel = false) else if (allowed()) begin(toggle = true)
        }
    }

    LaunchedEffect(state.wake) { if (state.wake) { state.wake = false; tap() } }
    val description = when {
        !listening -> role.label
        recorder.cancelling -> "松手取消"
        choice && state.toggled -> "收下并思考"
        state.toggled -> speak?.tapFinishLabel ?: "点一下收下"
        else -> speak?.releaseLabel ?: "松手收下"
    }

    suspend fun AwaitPointerEventScope.hold(down: PointerInputChange) {
        // 能选要不要思考的录音，手势被打断时照当时的选择收下，不丢。
        fun interrupted() = finish(cancel = !offerChoice && recorder.cancelling)
        try {
            while (true) {
                val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id }
                if (change == null) {
                    interrupted()
                    return
                }
                change.consume()
                if (recorder.drag((down.position.x - change.position.x) / density,
                        (down.position.y - change.position.y) / density, offerChoice)) {
                    view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                }
                if (!change.pressed) {
                    finish(cancel = recorder.cancelling)
                    return
                }
            }
        } catch (ex: CancellationException) {
            interrupted()
            throw ex
        }
    }

    val color = animateColorAsState(when {
        listening && recorder.cancelling -> c.cancel
        pressed -> c.fillPressed
        enabled && tapRole?.muted != true || state.working -> c.fill
        else -> c.field
    }, tween(120, easing = LinearEasing), label = "voice-key")

    Box(modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp)
        .semantics(mergeDescendants = true) {
            this.role = Role.Button
            contentDescription = description
            if (listening) {
                stateDescription = "正在听"
                customActions = listOfNotNull(
                    if (choice) CustomAccessibilityAction("只存着") { recorder.choose(true); finish(cancel = false); true } else null,
                    CustomAccessibilityAction("取消录音") { finish(cancel = true); true })
            }
            if (!enabled) disabled()
            else onClick { tap(); true }
        }
        .pointerInput(recorder, state) {
            awaitEachGesture {
                val down = awaitFirstDown()
                if (!canPress) return@awaitEachGesture
                down.consume()
                pressed = true
                try {
                    if (current is VoiceRole.Tap || recorder.recording) {
                        if (liftedInside(down.id.value)) tap()
                    } else {
                        val released = withTimeoutOrNull(VoiceHoldMillis) { liftedInside(down.id.value) }
                        when (released) {
                            true -> tap()
                            null -> if (allowed() && begin(toggle = false)) hold(down)
                            false -> Unit
                        }
                    }
                } finally {
                    pressed = false
                }
            }
        },
        contentAlignment = Alignment.Center) {
        val ink = if (enabled && tapRole?.muted != true || state.working) c.onFill else c.sub
        Box(Modifier.size(width, height).clip(CircleShape).drawBehind { drawRect(color.value) },
            contentAlignment = Alignment.Center) {
            if (tapRole == null && !listening) VoiceBars(ink, Modifier.size(24.dp))
            else Icon(painterResource(tapRole?.icon ?: if (recorder.cancelling) R.drawable.sunset_cancel else R.drawable.sunset_tick),
                null, Modifier.size(24.dp), tint = ink)
        }
    }
}

/** 权限提示在当前页面的底部出现，系统授权后切成点开式录音。 */
@Composable
internal fun rememberMicrophonePermission(recorder: VoiceCaptureController, onTyping: () -> Unit = {},
                                           onGranted: () -> Unit = {}): () -> Unit {
    var show by remember { mutableStateOf(false) }
    val grantedAction by rememberUpdatedState(onGranted)
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) grantedAction()
        else recorder.show("没有麦克风权限，可以先写一句，或去系统设置打开")
    }
    if (show) TideSheet("", { show = false }) {
        val tonesForPermission = tones.mint
        Box(Modifier.size(48.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(14.dp))
            .drawBehind { drawRect(tonesForPermission) }, contentAlignment = Alignment.Center) {
            Icon(painterResource(R.drawable.sunset_mic), null, Modifier.size(24.dp), tint = tones.teal)
        }
        Say("需要麦克风权限", 20f, Modifier.semantics { heading() }, strong = true, line = 1.5f)
        Say("开启后，按住说话就能录音。\n不方便开麦时，也可以直接打字。", 13.5f, color = tones.sub, line = 20f / 13.5f)
        TidePair("改用打字", "开启麦克风", onSecondary = { show = false; onTyping() }, onPrimary = {
            show = false
            request.launch(Manifest.permission.RECORD_AUDIO)
        })
    }
    return { show = true }
}

private suspend fun AwaitPointerEventScope.liftedInside(id: Long): Boolean {
    while (true) {
        val change = awaitPointerEvent().changes.firstOrNull { it.id.value == id } ?: return false
        change.consume()
        val slack = 24f * density
        val inside = change.position.x in -slack..size.width + slack && change.position.y in -slack..size.height + slack
        if (!change.pressed) return inside
    }
}

@Composable
internal fun VoiceBars(color: Color, modifier: Modifier = Modifier) = Canvas(modifier) {
    for (i in -2..2) {
        val x = center.x + i * size.width / 5
        val half = size.height * when (i) { 0 -> .39f; -1, 1 -> .29f; else -> .16f }
        drawLine(color, Offset(x, center.y - half), Offset(x, center.y + half), 2.dp.toPx(), StrokeCap.Round)
    }
}


/** 未授权时保留输入区的短按聚焦，长按打开解释。 */
internal fun Modifier.explainMicrophoneOnHold(enabled: Boolean, onTap: () -> Unit, onHold: () -> Unit): Modifier = composed {
    val tap by rememberUpdatedState(onTap)
    val hold by rememberUpdatedState(onHold)
    if (!enabled) this else pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown()
            down.consume()
            when (withTimeoutOrNull(VoiceHoldMillis) { liftedInside(down.id.value) }) {
                true -> tap()
                null -> hold()
                false -> Unit
            }
        }
    }
}
