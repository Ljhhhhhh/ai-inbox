package app.fubiao.mobile.sunset

import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.offset
import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.ui.input.pointer.pointerInput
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
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.core.content.ContextCompat
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import app.fubiao.mobile.R

internal val SideIn = fadeIn(tween(160, delayMillis = 40)) + expandHorizontally(tween(200, easing = EaseOut))
internal val SideOut = fadeOut(tween(80)) + shrinkHorizontally(tween(200, easing = EaseOut))

/** 写字和回话共用一张纸面，收起时为单行胶囊。 */
@Composable
internal fun ComposerCard(open: Boolean, modifier: Modifier = Modifier, error: Boolean = false, content: @Composable () -> Unit) {
    val c = tones
    val shape = if (open) RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp) else RoundedCornerShape(29.dp)
    Surface(
        color = c.raised,
        shape = shape,
        shadowElevation = if (open) 0.dp else 3.dp,
        border = if (open && !error) null else BorderStroke(1.dp, if (error) c.rust else c.stroke),
        modifier = modifier.fillMaxWidth().heightIn(min = if (open) 0.dp else 58.dp),
        content = content,
    )
}

/** 写字面板的类型、正文、附件和工具行有固定顺序，剩余高度很小时让整张滚动。 */
@Composable
internal fun ComposerPanel(modifier: Modifier = Modifier, open: Boolean = true, kindRow: (@Composable () -> Unit)? = null,
                           field: @Composable () -> Unit, attachments: (@Composable () -> Unit)? = null,
                           tools: (@Composable () -> Unit)? = null) {
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val available = if (maxHeight.value.isFinite()) maxHeight * .85f else 420.dp
        val scroll = rememberScrollState()
        Column(Modifier.fillMaxWidth().then(if (open) Modifier.heightIn(max = available).verticalScroll(scroll)
            .padding(horizontal = 6.dp, vertical = 6.dp) else Modifier),
            verticalArrangement = Arrangement.spacedBy(if (open) 5.dp else 0.dp)) {
            kindRow?.invoke()
            field()
            attachments?.invoke()
            tools?.invoke()
        }
    }
}

@Composable
internal fun ComposerAttachmentStrip(app: AppState, files: List<DraftAttachment>, enabled: Boolean,
                                     modifier: Modifier = Modifier, remove: (DraftAttachment) -> Unit) {
    if (files.isEmpty()) return
    Row(modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 3.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        files.forEach { file -> key(file.id) { ComposerAttachment(app, file, enabled) { remove(file) } } }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ComposerAttachmentActions(photos: () -> Unit, files: () -> Unit, camera: (() -> Unit)? = null,
                                       modifier: Modifier = Modifier, enabled: Boolean = true) {
    FlowRow(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        TideSoft("照片", enabled = enabled, icon = R.drawable.fubiao_image, act = photos)
        if (camera != null) TideSoft("拍照", enabled = enabled, act = camera)
        TideSoft("文件", enabled = enabled, icon = R.drawable.fubiao_attach, act = files)
    }
}

/** 只接收同一次草稿编辑发起的拍照结果，失败或切换后清理临时文件。 */
@Composable
internal fun rememberComposerCamera(
    app: AppState, requestKey: String, canAdd: () -> Boolean, onImporting: (Boolean) -> Unit,
    onError: (String) -> Unit, add: (DraftAttachment) -> Boolean,
): () -> Unit {
    val currentKey by rememberUpdatedState(requestKey)
    val stillAccepting by rememberUpdatedState(canAdd)
    val accept by rememberUpdatedState(add)
    val reportError by rememberUpdatedState(onError)
    val importing by rememberUpdatedState(onImporting)
    var target by rememberSaveable { mutableStateOf<String?>(null) }
    var startedFor by rememberSaveable { mutableStateOf<String?>(null) }

    val take = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { accepted ->
        val raw = target?.let(::File)
        val key = startedFor
        target = null
        startedFor = null
        if (raw == null) return@rememberLauncherForActivityResult
        if (!accepted || !stillAccepting() || key != currentKey) {
            raw.delete()
            return@rememberLauncherForActivityResult
        }
        importing(true)
        app.scope.launch {
            try {
                withContext(Dispatchers.IO) { runCatching { MediaImport.importCameraFile(app.store, raw) } }
                    .onSuccess { attachment ->
                        if (key != currentKey || !accept(attachment)) {
                            withContext(Dispatchers.IO) { app.store.attachment(attachment.id).delete() }
                            app.warn("草稿已经换过了，请重新拍照")
                        }
                    }.onFailure { reportError(it.message ?: "没能存下照片，请再试一次") }
            } finally {
                importing(false)
            }
        }
    }
    fun capture() {
        if (!stillAccepting() || target != null) return
        runCatching {
            val (file, uri) = MediaImport.createCameraTarget(app.context)
            target = file.path
            startedFor = currentKey
            take.launch(uri)
        }.onFailure {
            target?.let { File(it).delete() }
            target = null
            startedFor = null
            reportError("没能打开相机，请再试一次")
        }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) capture() else reportError("没有相机权限，可以从相册选照片")
    }
    return {
        if (stillAccepting()) {
            if (ContextCompat.checkSelfPermission(app.context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) capture()
            else permission.launch(Manifest.permission.CAMERA)
        }
    }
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
    val top by animateDpAsState(if (open) 10.dp else 17.dp, tween(200, easing = EaseOut), label = "text-top")
    val bottom by animateDpAsState(if (open) 8.dp else 17.dp, tween(200, easing = EaseOut), label = "text-bottom")
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        readOnly = readOnly,
        maxLines = maxLines,
        textStyle = sayStyle(16.5f, c.body, line = 28f / 16.5f),
        cursorBrush = SolidColor(c.teal),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Default),
        onTextLayout = onLayout,
        modifier = Modifier.fillMaxWidth().focusRequester(focus).then(modifier),
        decorationBox = { inner ->
            HintedField(
                if (value.text.isEmpty()) ({ Say(hint, 16.5f, color = c.hint, lines = if (open) 2 else 1, line = 28f / 16.5f) }) else null,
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
        Modifier.clip(RoundedCornerShape(12.dp)).background(c.field).heightIn(min = 48.dp).padding(start = if (file.kind == "image") 5.dp else 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (file.kind == "image") NoteThumbBox(
            attachmentId = file.id, imageCount = 1, store = app.store, network = app.network, canFetchRemote = false,
            bgColor = c.field, strokeColor = c.stroke, iconTint = c.sub, badgeBg = c.fill, badgeInk = c.onFill, size = 38.dp,
        ) else {
            Icon(painterResource(if (file.kind == "audio") R.drawable.sunset_mic else R.drawable.fubiao_attach), null, Modifier.size(15.dp), tint = c.teal)
            Say(if (file.kind == "audio") "录音 ${formatVoiceDuration(file.durationMs ?: 0)}" else file.filename,
                13f, Modifier.padding(start = 6.dp).widthIn(max = 150.dp), lines = 1, line = 18f / 13f)
        }
        Box(
            Modifier.size(48.dp).tideClick(enabled, action = remove)
                .semantics { contentDescription = "移除 ${file.filename}" },
            contentAlignment = Alignment.Center,
        ) { Icon(Icons.Outlined.Close, null, Modifier.size(15.dp), tint = c.sub) }
    }
}

/** 有内容就用实心键，工作中保留位置和读屏状态。 */
@Composable
internal fun ComposerSendButton(enabled: Boolean, busy: Boolean, label: String = "收下", onClick: () -> Unit) {
    if (!busy) {
        TidePrimary(label, enabled = enabled, act = onClick)
    } else {
        val c = tones
        Box(Modifier.size(60.dp, 48.dp).background(c.fill, CircleShape)
            .semantics { contentDescription = "正在处理" }, contentAlignment = Alignment.Center) {
            CircularProgressIndicator(Modifier.size(17.dp), strokeWidth = 2.dp, color = c.onFill)
        }
    }
}

/** 录音在控制器里进行，面板只显示实际采集的音量和当前操作。 */
@Composable
internal fun VoicePanel(
    controller: VoiceCaptureController, banner: String, modifier: Modifier = Modifier,
    tapped: Boolean = false, releaseLabel: String = "松手收下", tapFinishLabel: String = "再点一下收下",
    onFinish: ((Boolean) -> Unit)? = null,
    /** 首页和快速收下：结束时选要不要思考。 */
    choice: Boolean = false, kindNote: String = "", launchFrom: (Offset) -> Unit = {},
) {
    val c = tones
    val recording = controller.recording
    val finish: (Boolean) -> Unit = onFinish ?: { controller.finishOrCancel(it) }
    BackHandler(recording) { finish(true) }
    val samples = remember(controller) { mutableStateListOf<Float>() }
    LaunchedEffect(controller, recording) {
        if (recording) {
            samples.clear()
            repeat(TideVoiceBars) { samples.add(.14f) }
            while (true) {
                samples.removeAt(0)
                samples.add(controller.levels.lastOrNull() ?: .14f)
                kotlinx.coroutines.delay(60L)
            }
        }
    }

    Box(modifier.fillMaxSize()) {
        AnimatedVisibility(recording, Modifier.fillMaxSize(), enter = fadeIn(tween(270)), exit = fadeOut(tween(280))) {
            Box(Modifier.fillMaxSize().background(c.scrim)
                .pointerInput(Unit) { awaitEachGesture { awaitFirstDown().consume() } })
        }
        val travel = with(LocalDensity.current) { 230.dp.roundToPx() }
        AnimatedVisibility(recording, Modifier.align(Alignment.BottomCenter),
            enter = slideInVertically(tween(320, easing = EaseOut)) { travel } + fadeIn(tween(180)),
            exit = slideOutVertically(tween(280, easing = EaseIn)) { travel } + fadeOut(tween(200))) {
            val sheet = Modifier.fillMaxWidth().clip(RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp))
                .background(c.raised).navigationBarsPadding().verticalScroll(rememberScrollState())
            if (choice) {
                Column(sheet) { VoiceChoiceBody(controller, samples, tapped, kindNote, finish, launchFrom) }
                return@AnimatedVisibility
            }
            val cancelling = controller.cancelling
            val accent = if (cancelling) c.rust else c.teal
            Column(sheet.heightIn(min = VoicePanelHeightDp.dp).padding(horizontal = 20.dp, vertical = 18.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
                Box(Modifier.align(Alignment.CenterHorizontally).size(40.dp, 4.dp).background(c.grab, CircleShape))
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(Modifier.size(8.dp).background(c.rust, CircleShape))
                    Say(if (cancelling) "松开取消" else "正在听", 20f, Modifier.weight(1f).semantics {
                        liveRegion = LiveRegionMode.Polite
                    }, strong = true, color = if (cancelling) c.rust else c.ink, line = 1.5f)
                    VoiceDuration(controller)
                }
                Canvas(Modifier.fillMaxWidth().height(80.dp)) {
                    val step = size.width / TideVoiceBars
                    for (i in samples.indices) {
                        val half = 2.dp.toPx() + samples[i].coerceIn(0f, 1f) * size.height * .43f
                        val x = (i + .5f) * step
                        drawLine(accent, Offset(x, center.y - half), Offset(x, center.y + half), 2.5.dp.toPx(), StrokeCap.Round)
                    }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f).heightIn(min = 76.dp), contentAlignment = Alignment.CenterStart) {
                        Column(Modifier.then(if (cancelling) Modifier.alpha(0f).clearAndSetSemantics {} else Modifier)) {
                            Say(if (tapped) tapFinishLabel else "$releaseLabel，上滑取消", 15f,
                                color = c.ink, strong = true, line = 22f / 15f)
                            if (banner.isNotBlank()) Say(banner, 13.5f, color = c.sub, line = 20f / 13.5f)
                            if (tapped && !cancelling) TideLink("取消", TideLinkFlush, color = c.rust) { finish(true) }
                        }
                        if (cancelling) Say("滑回麦克风继续录音", 15f, color = c.rust, line = 22f / 15f)
                    }
                    Box(Modifier.size(76.dp).drawBehind {
                        val level = samples.lastOrNull() ?: .14f
                        drawCircle(if (cancelling) c.err else c.mint, 34.dp.toPx() + 4.dp.toPx() * level)
                    }, contentAlignment = Alignment.Center) {
                        val bg = if (cancelling) c.cancel else c.fill
                        Box(Modifier.size(64.dp).clip(CircleShape)
                            .tideClick(base = bg, pressed = if (cancelling) c.cancel else c.fillPressed) { finish(cancelling) }
                            .semantics { contentDescription = if (cancelling) "取消录音" else tapFinishLabel },
                            contentAlignment = Alignment.Center) {
                            if (cancelling) Icon(Icons.Outlined.Close, null, Modifier.size(24.dp), tint = Color.White)
                            else Icon(painterResource(R.drawable.sunset_mic), null, Modifier.size(26.dp), tint = c.onFill)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun VoiceDuration(controller: VoiceCaptureController) =
    Num(formatVoiceDuration(controller.elapsedMs), 20f, color = tones.sub)
