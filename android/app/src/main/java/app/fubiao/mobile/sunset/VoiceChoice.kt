package app.fubiao.mobile.sunset

import android.content.Context
import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.edit
import app.fubiao.mobile.R
import app.fubiao.mobile.VoiceCancelDp
import app.fubiao.mobile.VoiceCaptureController
import app.fubiao.mobile.VoiceZone
import app.fubiao.mobile.formatVoiceDuration
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private const val TravelDp = 118f
private const val PreviewDp = 54f
private const val HintDp = 12f
private const val HintDelayMillis = 520L
private const val HintStayMillis = 240L
private const val HintTimes = 3
private val Confirm = if (android.os.Build.VERSION.SDK_INT >= 30) HapticFeedbackConstants.CONFIRM
    else HapticFeedbackConstants.VIRTUAL_KEY

/**
 * 首页和快速收下的录音面板内容：结束录音那一下就是选择。见规范「说完再选要不要思考」。
 * [launchFrom] 报出松手时滑块或按钮的位置，收下的圆点从那里起飞。
 */
@Composable
internal fun VoiceChoiceBody(
    controller: VoiceCaptureController, samples: List<Float>, tapped: Boolean, kindNote: String,
    finish: (Boolean) -> Unit, launchFrom: (Offset) -> Unit,
) {
    val c = tones
    val recording = controller.recording
    // 面板收起时保持松手那一刻的样子，不闪回默认。
    val latched = remember { arrayOf<Any>(VoiceZone.Think, tapped) }
    if (recording) {
        latched[0] = when {
            controller.cancelling -> VoiceZone.Cancel
            controller.saveOnly -> VoiceZone.SaveOnly
            else -> VoiceZone.Think
        }
        latched[1] = tapped
    }
    val zone = latched[0] as VoiceZone
    val byTap = latched[1] as Boolean
    val cancelling = zone == VoiceZone.Cancel
    val accent = if (cancelling) c.rust else c.teal

    // 稿子的底距 30 含导航条：扣掉它，点开录时「收下并思考」正好盖住原来的声波键。
    val below = (30.dp - WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()).coerceAtLeast(6.dp)
    Column(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = 12.dp, bottom = below)) {
        Box(Modifier.align(Alignment.CenterHorizontally).size(40.dp, 4.dp).background(c.grab, CircleShape))
        Row(Modifier.fillMaxWidth().padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(Modifier.size(8.dp).background(c.rust, CircleShape))
            Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Say(if (cancelling) "松开取消" else "正在听", 20f, Modifier.alignByBaseline(), strong = true,
                    color = if (cancelling) c.rust else c.ink, line = 1.5f)
                if (kindNote.isNotEmpty() && !cancelling) Say(kindNote, 13.5f, Modifier.alignByBaseline(), color = c.sub)
            }
            Num(formatVoiceDuration(controller.elapsedMs), 20f, color = c.sub)
        }
        Canvas(Modifier.fillMaxWidth().padding(top = 10.dp).height(58.dp)) {
            val step = size.width / TideVoiceBars
            for (i in samples.indices) {
                val half = 2.dp.toPx() + samples[i].coerceIn(0f, 1f) * size.height * .43f
                val x = (i + .5f) * step
                drawLine(accent, Offset(x, center.y - half), Offset(x, center.y + half), 2.5.dp.toPx(), StrokeCap.Round)
            }
        }
        Explain(zone, byTap, Modifier.padding(top = 12.dp))
        Spacer(Modifier.height(20.dp))
        if (byTap) TapChoices(controller, finish, launchFrom)
        else SlideChoice(controller, zone, samples, launchFrom)
    }
}

/** 旧的淡出，新的从下面 6 dp 进来。 */
@Composable
private fun <T> Swap(state: T, modifier: Modifier = Modifier, content: @Composable (T) -> Unit) {
    val rise = with(LocalDensity.current) { 6.dp.roundToPx() }
    AnimatedContent(state, modifier, transitionSpec = {
        ContentTransform(fadeIn(tween(150)) + slideInVertically(tween(210, easing = EaseOut)) { rise },
            fadeOut(tween(150)), sizeTransform = SizeTransform(clip = false))
    }, label = "voice-swap") { content(it) }
}

/** 图标互换：旧的转 45° 缩小淡出，新的弹出来。 */
@Composable
private fun <T> TurnSwap(state: T, modifier: Modifier = Modifier, content: @Composable (T) -> Unit) {
    AnimatedContent(state, modifier, transitionSpec = {
        ContentTransform(fadeIn(tween(130)) + scaleIn(tween(240, easing = EaseOver), initialScale = .4f),
            fadeOut(tween(130)) + scaleOut(tween(130), targetScale = .4f), sizeTransform = SizeTransform(clip = false))
    }, contentAlignment = Alignment.Center, label = "voice-icon") { shown ->
        val turn by transition.animateFloat({ tween(240, easing = EaseOver) }, label = "voice-turn") {
            when (it) { EnterExitState.PreEnter -> -45f; EnterExitState.Visible -> 0f; EnterExitState.PostExit -> 45f }
        }
        Box(Modifier.graphicsLayer { rotationZ = turn }) { content(shown) }
    }
}

@Composable
private fun Explain(zone: VoiceZone, tapped: Boolean, modifier: Modifier) {
    val c = tones
    val (title, note) = when {
        tapped -> "说完点一下就收下" to "两个都会存好，只差要不要思考"
        zone == VoiceZone.Think -> "松手收下，会主动思考" to "左滑到「只存着」，这条就不多想"
        zone == VoiceZone.SaveOnly -> "松手收下，只存着" to "滑回去，又会主动思考"
        else -> "松手就不留这段录音" to "滑回来继续录"
    }
    Swap(Triple(title, note, zone), modifier.fillMaxWidth()) { (first, second, state) ->
        Column(Modifier.fillMaxWidth()) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                if (state == VoiceZone.Think) Icon(painterResource(R.drawable.fubiao_star), null, Modifier.size(16.dp), tint = c.teal)
                Say(first, 15f, Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    color = if (state == VoiceZone.Cancel) c.rust else c.ink, strong = true, line = 22f / 15f)
            }
            Say(second, 13.5f, color = c.sub, line = 20f / 13.5f)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SlideChoice(controller: VoiceCaptureController, zone: VoiceZone, samples: List<Float>, launchFrom: (Offset) -> Unit) {
    val c = tones
    val context = LocalContext.current
    val density = LocalDensity.current
    val recording = controller.recording
    val slide = remember { Animatable(0f) }
    var hint by remember { mutableStateOf(false) }
    val base = remember { arrayOf(Offset.Zero) }

    // 提醒能左滑，只在头三次按住录音时出现。
    LaunchedEffect(recording) {
        if (!recording || motionOff()) return@LaunchedEffect
        val prefs = context.getSharedPreferences("sunset", Context.MODE_PRIVATE)
        val seen = prefs.getInt("voice_hint", 0)
        if (seen >= HintTimes) return@LaunchedEffect
        delay(HintDelayMillis)
        if (kotlin.math.abs(controller.dragLeftDp) < 4f && !controller.saveOnly && !controller.cancelling) {
            prefs.edit { putInt("voice_hint", seen + 1) }
            hint = true
            delay(HintStayMillis)
            hint = false
        }
    }
    LaunchedEffect(recording) {
        if (!recording) return@LaunchedEffect
        slide.snapTo(0f)
        hint = false
        snapshotFlow {
            when {
                controller.cancelling -> 0f
                controller.saveOnly -> TravelDp
                hint -> HintDp
                else -> (controller.dragLeftDp * .9f).coerceIn(0f, PreviewDp)
            }
        }.collect { to ->
            val spec = when {
                to == TravelDp -> spring<Float>(dampingRatio = .62f, stiffness = 620f)
                !controller.cancelling && slide.value > PreviewDp + 4f -> spring(dampingRatio = .7f, stiffness = 620f)
                else -> spring(dampingRatio = .9f, stiffness = 900f)
            }
            // 不取消上一段：新的动画接着当前速度走。
            launch { slide.animateTo(to, spec) }
        }
    }
    fun lift() = if (controller.saveOnly) 0f
        else (controller.dragUpDp / VoiceCancelDp * 24f).coerceIn(0f, 24f)
    LaunchedEffect(recording) {
        if (!recording && base[0] != Offset.Zero) with(density) {
            launchFrom(base[0] - Offset(slide.value.dp.toPx(), lift().dp.toPx()))
        }
    }

    val rest by animateFloatAsState(if (zone == VoiceZone.Cancel) 0f else 1f, tween(150), label = "voice-rest")
    val knob by animateColorAsState(if (zone == VoiceZone.Cancel) c.cancel else c.fill, tween(120, easing = LinearEasing), label = "voice-knob")
    val halo by animateColorAsState(if (zone == VoiceZone.Cancel) c.err else c.mint, tween(120, easing = LinearEasing), label = "voice-halo")
    // 装饰和手势示意不单独念，读屏靠说明第一行和声波键的动作。
    Row(Modifier.fillMaxWidth().clearAndSetSemantics {}, verticalAlignment = Alignment.Bottom,
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.weight(1f).heightIn(min = 72.dp).padding(bottom = 26.dp).graphicsLayer { alpha = rest },
            contentAlignment = Alignment.BottomStart) {
            // 字放大时箭头单独一行，四个字不从中间断开。
            FlowRow(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                Say("↑", 13.5f, color = c.sub, line = 20f / 13.5f)
                Say("上滑取消", 13.5f, color = c.sub, line = 20f / 13.5f)
            }
        }
        Box(Modifier.size(190.dp, 72.dp)) {
            Box(Modifier.matchParentSize().graphicsLayer { alpha = rest }.background(c.field, CircleShape)) {
                Box(Modifier.width(122.dp).fillMaxHeight().graphicsLayer {
                    alpha = 1f - ((slide.value - 14f) / 44f).coerceIn(0f, 1f)
                }, contentAlignment = Alignment.Center) { Say("只存着", 15f, strong = true, line = 22f / 15f) }
                Box(Modifier.width(122.dp).fillMaxHeight().align(Alignment.CenterEnd).graphicsLayer {
                    alpha = ((slide.value - 70f) / 40f).coerceIn(0f, 1f)
                }, contentAlignment = Alignment.Center) { Say("想一想", 15f, strong = true, line = 22f / 15f) }
            }
            Box(Modifier.align(Alignment.CenterEnd).size(72.dp)
                .onGloballyPositioned { base[0] = it.boundsInRoot().center }) {
                Box(Modifier.fillMaxSize().graphicsLayer {
                    translationX = -slide.value.dp.toPx()
                    translationY = -lift().dp.toPx()
                }, contentAlignment = Alignment.Center) {
                    Canvas(Modifier.fillMaxSize()) {
                        drawCircle(halo, 36.dp.toPx() * (1f + .13f * (samples.lastOrNull() ?: .14f)))
                    }
                    Box(Modifier.size(64.dp).clip(CircleShape).drawBehind { drawRect(knob) },
                        contentAlignment = Alignment.Center) {
                        TurnSwap(zone) { shown ->
                            when (shown) {
                                VoiceZone.Think -> Icon(painterResource(R.drawable.fubiao_star), null, Modifier.size(28.dp), tint = c.onFill)
                                VoiceZone.SaveOnly -> Icon(painterResource(R.drawable.sunset_tick), null, Modifier.size(28.dp), tint = c.onFill)
                                VoiceZone.Cancel -> Icon(Icons.Outlined.Close, null, Modifier.size(26.dp), tint = Color.White)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun TapChoices(controller: VoiceCaptureController, finish: (Boolean) -> Unit, launchFrom: (Offset) -> Unit) {
    val c = tones
    val view = LocalView.current
    val spots = remember { arrayOf(Offset.Zero, Offset.Zero) }
    fun keep(save: Boolean) {
        if (!controller.recording) return
        controller.choose(save)
        launchFrom(spots[if (save) 0 else 1])
        view.performHapticFeedback(Confirm)
        finish(false)
    }

    @Composable
    fun button(label: String, modifier: Modifier, base: Color, pressed: Color?, ink: Color, star: Boolean, act: () -> Unit) {
        Row(modifier.heightIn(min = 52.dp).clip(CircleShape).tideClick(base = base, pressed = pressed, action = act)
            .padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally)) {
            if (star) Icon(painterResource(R.drawable.fubiao_star), null, Modifier.size(17.dp), tint = ink)
            Say(label, 15f, color = ink, strong = true, line = 22f / 15f, align = TextAlign.Center)
        }
    }
    @Composable
    fun cancel(modifier: Modifier) = button("取消", modifier, Color.Transparent, null, c.rust, false) { finish(true) }
    @Composable
    fun save(modifier: Modifier) = button("只存着", modifier.onGloballyPositioned { spots[0] = it.boundsInRoot().center },
        c.field, null, c.ink, false) { keep(true) }
    @Composable
    fun think(modifier: Modifier) = button("收下并思考", modifier.onGloballyPositioned { spots[1] = it.boundsInRoot().center },
        c.fill, c.fillPressed, c.onFill, true) { keep(false) }

    BoxWithConstraints(Modifier.fillMaxWidth().heightIn(min = 62.dp)) {
        // 十个字加内边距、星和间距放不下时上下排。
        val needed = with(LocalDensity.current) { (15.sp.toDp() * 10) } + 134.dp
        if (needed > maxWidth) Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            think(Modifier.fillMaxWidth())
            save(Modifier.fillMaxWidth())
            cancel(Modifier.fillMaxWidth())
        } else Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            cancel(Modifier)
            save(Modifier.widthIn(min = 92.dp))
            Spacer(Modifier.weight(1f))
            think(Modifier.widthIn(min = 133.dp))
        }
    }
}

/** 录音收下后的提示：可以改要不要思考，可以撤销。字放不下时按钮换到下一行。 */
@Composable
internal fun VoiceToast(voice: VoiceSaved, rethink: () -> Unit, undo: (() -> Unit)?, modifier: Modifier = Modifier) {
    val c = tones
    TrailingOrBelow(modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(c.toast)
        .heightIn(min = 54.dp).padding(start = 14.dp, end = 7.dp, top = 3.dp, bottom = 3.dp)) {
        Row(Modifier.heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TurnSwap(voice.think) { think ->
                Icon(painterResource(if (think) R.drawable.fubiao_star else R.drawable.sunset_tick), null,
                    Modifier.size(18.dp), tint = c.toastAct)
            }
            Column {
                Swap(voice.think) { think ->
                    Say(if (think) "收下了，会主动思考" else "收下了，只存着", 14.5f,
                        Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = c.onFill, line = 22f / 14.5f)
                }
                if (voice.timeLine.isNotEmpty()) Say(voice.timeLine, 12.5f, color = c.onFill, line = 18f / 12.5f)
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy((-8).dp), verticalAlignment = Alignment.CenterVertically) {
            Swap(voice.think) { think -> TideLink(if (think) "不用想" else "想一想", color = c.toastAct, act = rethink) }
            if (undo != null) TideLink("撤销", color = c.toastAct, act = undo)
        }
    }
}

/** 两块内容：放得下就一行、后一块靠右；放不下时后一块整个换到下一行靠右。 */
@Composable
private fun TrailingOrBelow(modifier: Modifier, content: @Composable () -> Unit) {
    Layout(content, modifier) { (message, actions), constraints ->
        val loose = constraints.copy(minWidth = 0, minHeight = 0)
        val tail = actions.measure(loose)
        val room = constraints.maxWidth - tail.width
        val together = message.maxIntrinsicWidth(constraints.maxHeight) <= room
        val head = message.measure(if (together) loose.copy(maxWidth = room) else loose)
        val height = maxOf(constraints.minHeight, if (together) maxOf(head.height, tail.height) else head.height + tail.height)
        layout(constraints.maxWidth, height) {
            head.place(0, if (together) (height - head.height) / 2 else (height - head.height - tail.height) / 2)
            tail.place(constraints.maxWidth - tail.width,
                if (together) (height - tail.height) / 2 else height - tail.height)
        }
    }
}
