package app.shiye.mobile.sunset

import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.offset
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.lerp as lerpColor
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.shiye.mobile.*
import app.shiye.mobile.R

internal val SideIn = fadeIn(tween(160, delayMillis = 40)) + expandHorizontally(tween(200, easing = EaseOut))
internal val SideOut = fadeOut(tween(80)) + shrinkHorizontally(tween(200, easing = EaseOut))

/** 首屏输入条和详情页回话条共用的卡片：四边描边一致，写字时描边深一档。 */
@Composable
internal fun ComposerCard(open: Boolean, modifier: Modifier = Modifier, error: Boolean = false, content: @Composable () -> Unit) {
    val c = tones
    val border by animateColorAsState(
        when {
            error -> c.rust
            open -> if (c.dark) Color(0xFF3F6A59) else c.act.copy(alpha = 0.32f)
            else -> c.writeCardStroke
        },
        tween(160),
        label = "composer-border",
    )
    Surface(
        color = c.writeCardBg,
        shape = RoundedCornerShape(24.dp),
        shadowElevation = if (c.dark) 6.dp else 8.dp,
        border = BorderStroke(1.dp, border),
        modifier = modifier.fillMaxWidth().clickable(remember { MutableInteractionSource() }, null) {},
        content = content,
    )
}

/** 卡片里的文字框。收起时一行 56 dp，两边按 [start]、[end] 让出按钮；[open] 后独占整行。 */
@Composable
internal fun ComposerText(
    value: TextFieldValue, onValueChange: (TextFieldValue) -> Unit, hint: String, open: Boolean, maxLines: Int, readOnly: Boolean,
    focus: FocusRequester, start: Dp, end: Dp, modifier: Modifier = Modifier, underline: Modifier = Modifier,
    onLayout: (TextLayoutResult) -> Unit = {},
) {
    val c = tones
    val left by animateDpAsState(if (open) 17.dp else start, tween(200, easing = EaseOut), label = "text-start")
    val right by animateDpAsState(if (open) 17.dp else end, tween(200, easing = EaseOut), label = "text-end")
    val top by animateDpAsState(if (open) 17.dp else 16.dp, tween(200, easing = EaseOut), label = "text-top")
    val bottom by animateDpAsState(if (open) 8.dp else 16.dp, tween(200, easing = EaseOut), label = "text-bottom")
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        readOnly = readOnly,
        maxLines = maxLines,
        textStyle = kaiStyle(17f, c.ink, line = 25f / 17f),
        cursorBrush = SolidColor(c.editCursor),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Default),
        onTextLayout = onLayout,
        modifier = Modifier.fillMaxWidth().focusRequester(focus).then(modifier),
        decorationBox = { inner ->
            HintedField(
                if (value.text.isEmpty()) ({ Say(hint, 15f, color = c.hint, lines = 1, line = 22f / 15f) }) else null,
                Modifier.layout { measurable, constraints ->
                    // 收放时只重新排版，不逐帧重组。
                    val across = left.roundToPx() + right.roundToPx()
                    val down = top.roundToPx() + bottom.roundToPx()
                    val placeable = measurable.measure(constraints.offset(-across, -down))
                    layout(placeable.width + across, placeable.height + down) { placeable.place(left.roundToPx(), top.roundToPx()) }
                },
            ) { Box(underline, propagateMinConstraints = true) { inner() } }
        },
    )
}

/** 键盘收起就算写完一段，焦点一起放下，输入框跟着收回一行。没弹过键盘（外接键盘）时不动。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun BlurWithKeyboard() {
    val focusManager = LocalFocusManager.current
    val up = WindowInsets.imeAnimationTarget.getBottom(LocalDensity.current) > 0
    var was by remember { mutableStateOf(false) }
    LaunchedEffect(up) {
        if (was && !up) focusManager.clearFocus()
        was = up
    }
}

/** 卡片里的一件附件：图片直接看缩略图，录音写时长，文件写名字。 */
@Composable
internal fun ComposerAttachment(app: AppState, file: DraftAttachment, enabled: Boolean, remove: () -> Unit) {
    val c = tones
    Row(
        Modifier.clip(RoundedCornerShape(12.dp)).background(c.chipBg).heightIn(min = 48.dp).padding(start = if (file.kind == "image") 5.dp else 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (file.kind == "image") NoteThumbBox(
            attachmentId = file.id, imageCount = 1, store = app.store, network = app.network, canFetchRemote = false,
            bgColor = c.thumbBg, strokeColor = c.thumbStroke, iconTint = c.quiet, badgeBg = c.near, badgeInk = c.onNear, size = 38.dp,
        ) else {
            Icon(painterResource(if (file.kind == "audio") R.drawable.sunset_mic else R.drawable.shiye_attach), null, Modifier.size(15.dp), tint = c.act)
            Say(if (file.kind == "audio") "录音 ${formatVoiceDuration(file.durationMs ?: 0)}" else file.filename,
                13f, Modifier.padding(start = 6.dp).widthIn(max = 150.dp), lines = 1, line = 18f / 13f)
        }
        Box(
            Modifier.size(width = 40.dp, height = 48.dp).clickable(enabled = enabled, role = Role.Button, onClick = remove)
                .semantics { contentDescription = "移除 ${file.filename}" },
            contentAlignment = Alignment.Center,
        ) { Icon(Icons.Outlined.Close, null, Modifier.size(15.dp), tint = c.quiet) }
    }
}

/** 圆形发送按钮（有内容或提交中时出现）。 */
@Composable
internal fun ComposerSendButton(enabled: Boolean, busy: Boolean, label: String = "收下", onClick: () -> Unit) {
    val c = tones
    Box(
        Modifier.size(48.dp).clip(CircleShape)
            .clickable(enabled = enabled && !busy, role = Role.Button, onClick = onClick)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(40.dp).clip(CircleShape).background(if (enabled || busy) c.sun else c.chipBg), contentAlignment = Alignment.Center) {
            if (busy) CircularProgressIndicator(Modifier.size(17.dp), strokeWidth = 2.dp, color = c.onSun)
            else Icon(painterResource(R.drawable.shiye_up), null, Modifier.size(20.dp), tint = if (enabled) c.onSun else c.quiet)
        }
    }
}

/** 第 52D 页：长按输入框录音时的全屏覆盖层（居中声波胶囊 + 类型/思考诚实说明 + 上滑取消 + 底部松开发送弧区）。 */
@Composable
internal fun SunsetVoiceOverlay(
    controller: VoiceCaptureController,
    /** 说清松手后去哪、会发生什么。 */
    banner: String,
    modifier: Modifier = Modifier,
    /** 点开的录音：没有按着的手指，提示改成点哪里。 */
    tapped: Boolean = false,
) {
    val c = tones
    BackHandler(controller.recording) {
        controller.finishOrCancel(cancel = true)
    }
    AnimatedVisibility(
        visible = controller.recording,
        enter = fadeIn(tween(120)),
        exit = fadeOut(tween(120)),
        modifier = modifier.fillMaxSize(),
    ) {
        val cancelling = controller.cancelling
        val bubbleBg by animateColorAsState(
            if (cancelling) c.rust else if (c.dark) Color(0xFF1E4B3E) else c.near,
            tween(160),
            label = "sunset-voice-bubble",
        )
        val cancelSize by animateDpAsState(
            if (cancelling) 64.dp else 52.dp,
            tween(160),
            label = "sunset-voice-cancel-size",
        )
        val cancelBg by animateColorAsState(
            if (cancelling) c.rust else if (c.dark) Color(0xFF22312C) else Color.White.copy(alpha = 0.92f),
            tween(160),
            label = "sunset-voice-cancel-bg",
        )
        val cancelTint by animateColorAsState(
            if (cancelling) Color.White else if (c.dark) Color(0xFFB8CCC2) else c.ink,
            tween(160),
            label = "sunset-voice-cancel-tint",
        )
        val dockBg by animateColorAsState(
            if (cancelling) {
                if (c.dark) Color(0xFF16221E) else Color(0xFFDCE5DF)
            } else {
                if (c.dark) Color(0xFF1A352C) else c.writeCardBg
            },
            tween(160),
            label = "sunset-voice-dock-bg",
        )
        val dockInk = if (cancelling) c.quiet else if (c.dark) Color(0xFFDCECE4) else c.act

        Box(
            Modifier
                .fillMaxSize()
                .background(Color(0xB30A1210))
        ) {
            Column(
                Modifier
                    .align(Alignment.Center)
                    .padding(bottom = 110.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Surface(
                    color = bubbleBg,
                    shape = RoundedCornerShape(24.dp),
                    shadowElevation = 10.dp,
                ) {
                    Column(
                        Modifier.padding(horizontal = 20.dp, vertical = 14.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Row(
                            Modifier.height(28.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.5.dp),
                        ) {
                            controller.levels.forEach { level ->
                                Box(
                                    Modifier
                                        .width(3.dp)
                                        .height((6f + level * 22f).dp)
                                        .clip(RoundedCornerShape(1.5.dp))
                                        .background(Color.White.copy(alpha = 0.9f)),
                                )
                            }
                        }
                        Text(
                            text = formatVoiceDuration(controller.elapsedMs),
                            style = sayStyle(13.5f, Color.White, strong = true, line = 18f / 13.5f)
                                .copy(fontFeatureSettings = "tnum"),
                        )
                    }
                }
                Say(
                    banner,
                    12.5f,
                    color = Color(0xFFDCE8E2),
                    lines = 1,
                    line = 18f / 12.5f,
                )
            }

            Column(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .padding(bottom = 24.dp)
                        .clip(RoundedCornerShape(24.dp))
                        .clickable(role = Role.Button, onClickLabel = "取消录音") {
                            controller.finishOrCancel(cancel = true)
                        }
                        .semantics(mergeDescendants = true) { contentDescription = "取消录音" }
                        .padding(horizontal = 12.dp, vertical = 4.dp),
                ) {
                    Box(
                        Modifier
                            .size(cancelSize)
                            .clip(CircleShape)
                            .background(cancelBg),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.Outlined.Close, null, Modifier.size(22.dp), tint = cancelTint)
                    }
                    Say(
                        if (tapped) "取消" else if (cancelling) "松开取消" else "上滑取消",
                        12.5f,
                        color = if (cancelling) Color.White else Color.White.copy(alpha = 0.84f),
                        strong = cancelling,
                        lines = 1,
                    )
                }

                Surface(
                    color = dockBg,
                    shape = RoundedCornerShape(topStart = 96.dp, topEnd = 96.dp),
                    shadowElevation = 12.dp,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(topStart = 96.dp, topEnd = 96.dp))
                        .clickable(role = Role.Button, onClickLabel = "发送语音") {
                            controller.finishOrCancel(cancel = false)
                        }
                        .semantics(mergeDescendants = true) {
                            contentDescription = if (cancelling) "松开手指，取消发送" else "发送语音"
                            liveRegion = LiveRegionMode.Polite
                        },
                ) {
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .navigationBarsPadding()
                            .padding(top = 24.dp, bottom = 24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(painterResource(R.drawable.sunset_mic), null, Modifier.size(24.dp), tint = dockInk)
                        Say(
                            if (tapped) "点这里发送" else if (cancelling) "松开手指，取消发送" else "松开发送",
                            14f,
                            color = dockInk,
                            strong = true,
                            lines = 1,
                        )
                    }
                }
            }
        }
    }
}

