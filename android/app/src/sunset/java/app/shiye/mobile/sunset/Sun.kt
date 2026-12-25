package app.shiye.mobile.sunset

import android.Manifest
import android.os.Build
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import android.view.View
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import app.shiye.mobile.R
import app.shiye.mobile.VoiceCaptureController
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.roundToInt
import kotlin.math.sqrt

internal val EaseOut = CubicBezierEasing(.2f, 0f, 0f, 1f)
internal val EaseIn = CubicBezierEasing(.5f, 0f, .9f, .4f)
internal val EaseIO = CubicBezierEasing(.45f, 0f, .2f, 1f)
internal val EasePull = CubicBezierEasing(.3f, 0f, .1f, 1f)
internal val EaseOver = CubicBezierEasing(.3f, 1.45f, .5f, 1f)
internal val EaseSwing = CubicBezierEasing(.25f, 1.2f, .45f, 1f)

/** 朱日在这一页做什么。每一页只有一个。 */
internal sealed interface SunRole {
    val label: String

    /**
     * 按住说话，松手交付；点一下开始、再点一下交付也行。
     * [releaseLabel]/[tapFinishLabel]/[cancelLabel] 由角色声明去向（默认首页「收下」，详情页由 talkRole 标为「发到对话」）。
     * [save] 真的存好才返回 true，日才会落山；返回 false 时日弹回来，原因由调用方写在页面上。
     */
    class Speak(
        override val label: String,
        val releaseLabel: String,
        val tapFinishLabel: String,
        val cancelLabel: String = "不收了",
        val save: suspend (audioId: String, durationMs: Long) -> Boolean,
    ) : SunRole {
        constructor(
            label: String,
            save: suspend (audioId: String, durationMs: Long) -> Boolean,
        ) : this(label, "松手收下", "点一下收下", "不收了", save)
    }

    /** 点一下就做。[act] 返回 true 表示已经存好，日落山；返回 false 表示没成；返回 null 表示只是打开别的东西，不演动画。 */
    class Tap(override val label: String, val icon: Int = R.drawable.sunset_tick, val enabled: Boolean = true,
              val muted: Boolean = false, val act: suspend () -> Boolean?) : SunRole
}

/** 系统关闭了动画。 */
internal suspend fun motionOff(): Boolean = currentCoroutineContext()[MotionDurationScale]?.scaleFactor == 0f

/** 听的时候纸面退到多淡。 */
internal const val PaperHush = .22f

@Stable
internal class SunState {
    /** 往山里沉了多少 dp，0 是停在山头。 */
    val drop = Animatable(0f)
    /** 按住说话往上滑取消时，朱日与提示往上跟手的距离（dp，恒 >= 0，不与落山混淆）。 */
    val cancelPull = Animatable(0f)
    val swell = Animatable(0f)
    val scale = Animatable(1f)
    val halo = Animatable(0f)
    val warmth = Animatable(0f)
    val paperAlpha = Animatable(1f)
    /** 正在听的提示在近山里占的那一行，像素。提示摆放时写，正文绘制时读。 */
    var hintTop by mutableFloatStateOf(0f)
    var hintBottom by mutableFloatStateOf(0f)
    val pressScale = Animatable(1f)
    val failureAlpha = Animatable(1f)
    val entranceDisk = Animatable(0f)
    val entranceHill = Animatable(0f)
    var dark = false
    var editor by mutableStateOf(false)
    var share = false
    var quick = false
    var receiptDelay by mutableStateOf(0)
        private set
    /** 声音的山脊：转绿、下沉、显隐。 */
    val turn = Animatable(0f)
    val fall = Animatable(0f)
    val band = Animatable(0f)
    val levels = mutableStateListOf<Float>()
    var toggled by mutableStateOf(false)
    /** 从桌面点「说一句」进来，不用再点一次。 */
    var wake by mutableStateOf(false)
    /** 没存成，声音要留在页上，直到重试成功或用户放弃。 */
    var kept by mutableStateOf(false)
    var working by mutableStateOf(false)
        private set

    /** [sized] 的朱日大小和高低由版面给，听的时候不再另外放大上浮。 */
    suspend fun listen(sized: Boolean = false) = coroutineScope {
        turn.snapTo(0f)
        fall.snapTo(0f)
        band.snapTo(0f)
        if (motionOff()) {
            warmth.snapTo(1f)
            paperAlpha.snapTo(PaperHush)
            return@coroutineScope
        }
        if (!quick) {
            if (!sized) launch { HomeMotion.voiceLift.play(drop, if (dark) -8f else -10f) }
            if (!sized) launch { HomeMotion.voiceScale.play(scale, if (dark) 1.14f else 49f / 42f) }
            launch { HomeMotion.voiceHalo.play(halo, 1f) }
        }
        launch { HomeMotion.moonWarm.play(warmth, 1f) }
        launch { paperAlpha.animateTo(PaperHush, tween(300, easing = EaseOut)) }
        HomeMotion.voiceBandIn.play(band, 1f)
    }

    suspend fun quietBand() {
        band.animateTo(0f, tween(200))
        levels.clear()
    }

    suspend fun releaseListening() = coroutineScope {
        launch { scale.animateTo(1f, tween(200, easing = EaseOut)) }
        launch { halo.animateTo(0f, tween(220, easing = EaseIn)) }
        launch { warmth.animateTo(0f, tween(220, easing = LinearEasing)) }
    }

    /** 存好了：声音沉进山里，日落山，山微微隆起，日再升起。 */
    suspend fun sink() = coroutineScope {
        kept = false
        if (motionOff()) {
            receiptDelay = 0
            band.snapTo(0f); levels.clear()
            paperAlpha.snapTo(1f)
            return@coroutineScope
        }
        receiptDelay = when {
            share -> HomeMotion.shareReceipt.start
            quick -> HomeMotion.quickReceipt.start
            dark -> HomeMotion.moonReceipt.start
            else -> HomeMotion.skyReceipt.start
        }
        launch { HomeMotion.bandGreen.play(turn, 1f) }
        launch {
            launch { HomeMotion.bandFall.play(fall, 108f) }
            delay(420)
            band.animateTo(0f, tween(160, easing = LinearEasing))
            levels.clear()
        }
        launch {
            val bump = if (quick) HomeMotion.quickBump else HomeMotion.nearBump
            val settle = if (quick) HomeMotion.quickSettle else HomeMotion.nearSettle
            bump.play(swell, 1f)
            settle.play(swell, 0f, after = bump.end)
        }
        launch {
            val down = when {
                share -> HomeMotion.shareFall
                quick -> HomeMotion.quickFall
                dark -> HomeMotion.moonFall
                else -> HomeMotion.sunFall
            }
            down.play(drop, if (dark && !share && !quick) 106f else 110f)
            if (!share && !quick) (if (dark) HomeMotion.moonRise else HomeMotion.sunRise).play(drop, 0f, after = down.end)
        }
        launch { HomeMotion.paperReturn.play(paperAlpha, 1f) }
    }

    /** 没存成：回弹时错误可读，声音留在原处。 */
    suspend fun refuse() = coroutineScope {
        receiptDelay = 0
        if (motionOff()) {
            paperAlpha.snapTo(1f)
            failureAlpha.snapTo(1f)
            return@coroutineScope
        }
        launch { HomeMotion.failureText.play(failureAlpha, 1f) }
        launch { HomeMotion.paperReturn.play(paperAlpha, 1f) }
        HomeMotion.failureFall.play(drop, 34f)
        HomeMotion.failureRise.play(drop, -9f, after = HomeMotion.failureFall.end)
        HomeMotion.failureOvershoot.play(drop, 3f, after = HomeMotion.failureRise.end)
        HomeMotion.failureSettle.play(drop, 0f, after = HomeMotion.failureOvershoot.end)
    }

    suspend fun arrive() = coroutineScope {
        if (motionOff()) return@coroutineScope
        entranceHill.snapTo(150f)
        entranceDisk.snapTo(130f)
        launch { HomeMotion.quickNear.play(entranceHill, 0f) }
        launch { HomeMotion.quickSun.play(entranceDisk, 0f) }
    }

    suspend fun settle(block: suspend () -> Boolean?) {
        if (working) return
        working = true
        receiptDelay = 0
        val saved = try {
            block()
        } catch (ex: CancellationException) {
            throw ex
        } catch (_: Exception) {
            // 数据库写不进去之类：当作没存成，不能让应用崩掉。
            false
        } finally {
            working = false
        }
        when (saved) {
            true -> sink()
            false -> refuse()
            null -> Unit
        }
    }
}

private fun View.tick(kind: Int) = performHapticFeedback(kind)
private val Confirm = if (Build.VERSION.SDK_INT >= 30) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.VIRTUAL_KEY

private const val HoldMillis = 260L
internal const val CancelDistance = 84f

/** 上滑取消录音时朱日往上跟手的距离（dp）：取消门槛内线性跟手到 24 dp，过门槛后阻尼过渡到 32 dp，绝不落到 0 以下。 */
internal fun cancelPullDp(dragUpPx: Float, density: Float): Float {
    if (dragUpPx <= 0f || density <= 0f) return 0f
    val ratio = dragUpPx / (CancelDistance * density)
    return if (ratio <= 1f) ratio * 24f else 24f + (1f - 1f / (1f + (ratio - 1f) * .6f)) * 8f
}

private fun diskUnderHill(state: SunState): Boolean =
    state.drop.value > 58f || state.entranceDisk.value > 65f

/**
 * 版面标准里的朱日：大小跟着滚动和按住走。按的地方单独放，看得见的部分怎么变都不挪它，上滑多远才算数。
 * [size] 是看得见的直径（dp），[rise] 是按住后往上长到的距离，[pressLift] 是热区为避开手势区抬高的距离（像素）。
 */
internal class SunLook(
    val size: () -> Float,
    val rise: () -> Float = { 0f },
    val pressLift: () -> Float = { 0f },
    val pressSize: androidx.compose.ui.unit.Dp = 56.dp,
)

private const val HaloScale = .68f

/** 朱日本体，直径 84 dp，外圈留给声音的光晕。夜里是月亮，按下仍转成朱色。 */
@Composable
internal fun Sun(role: SunRole, state: SunState, recorder: VoiceCaptureController, modifier: Modifier = Modifier,
                 recordingScope: kotlinx.coroutines.CoroutineScope = rememberCoroutineScope(), look: SunLook? = null) {
    val c = tones
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    val current by rememberUpdatedState(role)
    val listening = recorder.recording && role is SunRole.Speak
    SideEffect { state.dark = c.dark }
    var normalMotion by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { normalMotion = !motionOff() }

    fun begin(toggle: Boolean): Boolean {
        val speak = current as? SunRole.Speak ?: return false
        state.levels.clear()
        state.toggled = toggle
        val started = recorder.start { audioId, duration -> recordingScope.launch {
            // 音频已登记，提交不随手势或页面离开取消。
            state.settle { speak.save(audioId, duration) }
        } }
        if (started) view.tick(HapticFeedbackConstants.LONG_PRESS) else state.toggled = false
        return started
    }
    fun finish(cancel: Boolean) {
        recorder.finishOrCancel(cancel)
        state.toggled = false
        view.tick(if (cancel) HapticFeedbackConstants.CLOCK_TICK else Confirm)
    }

    var wanted by remember { mutableStateOf(false) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        // 授权弹窗已经打断了按住的手势，回来时改成点一下收下。
        if (granted && wanted) begin(toggle = true)
        else if (!granted) recorder.show("没有麦克风权限，先点空白处写一句，或去系统设置打开")
        wanted = false
    }
    fun allowed(): Boolean {
        if (recorder.hasPermission()) return true
        wanted = true
        permission.launch(Manifest.permission.RECORD_AUDIO)
        return false
    }
    fun tap(automatic: Boolean = false) {
        if (!automatic && diskUnderHill(state)) return
        when (val now = current) {
            is SunRole.Tap -> if (now.enabled && !state.working) {
                view.tick(HapticFeedbackConstants.VIRTUAL_KEY)
                scope.launch {
                    if (state.share && normalMotion) launch {
                        HomeMotion.sharePress.play(state.pressScale, .94f)
                        HomeMotion.shareRelease.play(state.pressScale, 1f, after = HomeMotion.sharePress.end)
                    }
                    state.settle(now.act)
                }
            }
            is SunRole.Speak -> when {
                recorder.recording -> finish(cancel = false)
                state.working -> Unit
                allowed() -> begin(toggle = true)
            }
        }
    }

    LaunchedEffect(state.wake) { if (state.wake) { state.wake = false; tap(automatic = true) } }
    LaunchedEffect(listening) {
        if (listening) {
            launch { state.listen(sized = look != null) }
            if (motionOff()) return@LaunchedEffect
            while (true) {
                // 控制器给的是 0.14–1 的柱高，这里还原成 0–1。
                state.levels += ((recorder.levels.lastOrNull() ?: .14f) - .14f) / .86f
                if (state.levels.size > 90) state.levels.removeAt(0)
                delay(60)
            }
        } else {
            if (motionOff()) {
                state.paperAlpha.snapTo(1f)
                state.warmth.snapTo(0f)
                return@LaunchedEffect
            }
            launch { state.releaseListening() }
            // 手势取消或声音太短时没有提交。已登记的录音等实际提交结果。
            delay(600)
            if (!state.working && state.turn.value == 0f && !recorder.recording) {
                // 有没存成的录音时，声纹和日留在原处；纸面照样淡回来。
                if (!state.kept) {
                    launch { state.quietBand() }
                    launch { state.drop.animateTo(0f, tween(220, easing = EaseOut)) }
                }
                launch { state.paperAlpha.animateTo(1f, tween(280, easing = EaseIO)) }
            }
        }
    }

    val tapRole = role as? SunRole.Tap
    val speakRole = role as? SunRole.Speak
    val behindRidge by remember(state) { derivedStateOf { diskUnderHill(state) } }
    val enabled = (tapRole?.enabled ?: true) && !behindRidge
    val description = when {
        !listening -> role.label
        recorder.cancelling -> "松手取消"
        state.toggled -> speakRole?.tapFinishLabel ?: "点一下收下"
        else -> speakRole?.releaseLabel ?: "松手收下"
    }

    /** 按着的这一下：跟着手指看要不要取消，抬手收下或丢掉。[since] 为 0 表示这一下不会变成点开式录音。 */
    suspend fun AwaitPointerEventScope.hold(down: PointerInputChange, since: Long) {
        fun resetPull() {
            scope.launch {
                if (motionOff()) state.cancelPull.snapTo(0f)
                else state.cancelPull.animateTo(0f, tween(200, easing = EaseOut))
            }
        }
        var cancelling = false
        try {
            while (true) {
                val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id }
                if (change == null) {
                    finish(cancel = cancelling)
                    break
                }
                change.consume()
                val dragUp = down.position.y - change.position.y
                if (normalMotion) {
                    val pull = cancelPullDp(dragUp, density)
                    scope.launch { state.cancelPull.snapTo(pull) }
                }
                val away = dragUp >= CancelDistance * density
                if (away != cancelling) {
                    cancelling = away
                    recorder.updateCancelling(away)
                    view.tick(HapticFeedbackConstants.CLOCK_TICK)
                }
                if (!change.pressed) {
                    if (!cancelling && SystemClock.uptimeMillis() - since < HoldMillis) state.toggled = true
                    else finish(cancel = cancelling)
                    break
                }
            }
        } catch (ex: CancellationException) {
            finish(cancel = cancelling)
            throw ex
        } finally {
            resetPull()
        }
    }

    val press = Modifier
        .semantics(mergeDescendants = true) {
            this.role = Role.Button
            contentDescription = description
            if (listening) stateDescription = "正在听"
            if (behindRidge) hideFromAccessibility()
            if (!enabled) disabled()
            if (enabled) onClick { tap(); true }
        }
        .pointerInput(recorder, state, look) {
            awaitEachGesture {
                val down = awaitFirstDown()
                if (diskUnderHill(state)) return@awaitEachGesture
                down.consume()
                val speak = current as? SunRole.Speak
                // 点一下的角色，或者正处在「点开的录音」里：抬手算一次点按。
                if (speak == null || recorder.recording) {
                    if (liftedInside(down.id.value)) tap()
                    return@awaitEachGesture
                }
                if (state.working) return@awaitEachGesture
                if (!allowed()) return@awaitEachGesture
                val since = SystemClock.uptimeMillis()
                // 按下即录，第一个字不会丢；很快抬手就当成「点一下开始」。
                if (!begin(toggle = false)) return@awaitEachGesture
                hold(down, since)
            }
        }
    val disk = Modifier.size((SunRadius * 2).dp).graphicsLayer {
        val sized = if (look == null) 1f else look.size() / (SunRadius * 2)
        scaleX = state.scale.value * state.pressScale.value * sized
        scaleY = scaleX
        translationY = -(look?.rise?.invoke() ?: 0f) - state.cancelPull.value.dp.toPx()
        alpha = if ((tapRole?.enabled == false || tapRole?.muted == true) && !state.working) .45f else 1f
    }
    val face: @Composable BoxScope.() -> Unit = {
        Canvas(Modifier.fillMaxSize()) {
            // 夜里的月亮在录音时转成朱色。
            val warm = if (c.dark) state.warmth.value else 0f
            drawCircle(Brush.verticalGradient(0f to lerp(c.sunHigh, Day.sunHigh, warm), .72f to lerp(c.sun, Day.sun, warm)))
        }
        val icon = tapRole?.icon ?: R.drawable.sunset_mic
        val iconSize = if (tapRole == null) 32.dp else 34.dp
        val iconTint = if (c.dark && listening) Day.onSun else c.onSun
        AnimatedContent(
            targetState = icon,
            transitionSpec = {
                if (!normalMotion) EnterTransition.None togetherWith ExitTransition.None
                else (fadeIn(tween(140)) + scaleIn(tween(140), initialScale = .82f)) togetherWith
                    (fadeOut(tween(100)) + scaleOut(tween(100), targetScale = .82f))
            },
            label = "sunIcon",
        ) { res ->
            Icon(painterResource(res), null, Modifier.size(iconSize), tint = iconTint)
        }
    }
    Box(
        modifier.size(224.dp),
        contentAlignment = Alignment.Center
    ) {
        if (listening && normalMotion) Canvas(Modifier.fillMaxSize().graphicsLayer {
            translationY = -(look?.rise?.invoke() ?: 0f) - state.cancelPull.value.dp.toPx()
            if (look != null) {
                scaleX = HaloScale
                scaleY = HaloScale
            }
        }) {
            val loud = sqrt(state.levels.lastOrNull() ?: 0f)
            val rings = if (c.dark) listOf(95f to .12f, 70f to .24f) else listOf(112f to .09f, 87f to .16f, 65f to .26f)
            rings.forEach { (radius, alpha) ->
                drawCircle(Day.sun, radius * density * (.95f + .1f * loud), alpha = alpha * state.halo.value)
            }
        }
        if (look == null) {
            // 热区不随 cancelPull 上移，避免拖动取消时局部坐标系漂移。
            Box(Modifier.size((SunRadius * 2).dp).then(press), contentAlignment = Alignment.Center) {
                Box(disk, contentAlignment = Alignment.Center, content = face)
            }
        } else {
            Box(disk, contentAlignment = Alignment.Center, content = face)
            // 点开式录音时大日头就是按钮，热区跟上去。
            val following = state.toggled && recorder.recording
            Box(Modifier.offset {
                IntOffset(0, -(look.pressLift() + if (following) look.rise() else 0f).roundToInt())
            }.size(if (following) (SunRadius * 2).dp else look.pressSize).then(press))
        }
    }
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
