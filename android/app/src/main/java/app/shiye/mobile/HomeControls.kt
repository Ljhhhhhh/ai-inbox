package app.shiye.mobile

import android.Manifest
import android.content.pm.PackageManager
import android.view.accessibility.AccessibilityManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.*
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.PopupProperties
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale

private data class Choice<T>(
    val value: T, val label: String, val icon: Int, val tint: (ShiyeColors) -> Color = ShiyeColors::pine
)

private val sections = listOf(
    Choice("inbox", "收件箱", R.drawable.shiye_inbox),
    Choice("review", "今日回顾", R.drawable.shiye_review),
    Choice("archive", "归档", R.drawable.shiye_archive)
)

private val types = Kind.entries.map { Choice(it, it.label, it.icon, it::tint) }

internal enum class VoiceHoldZone { Send, Cancel, Transcribe }

internal class VoiceHoldState {
    var active by mutableStateOf(false)
    var audioId by mutableStateOf("")
    var durationMs by mutableLongStateOf(0L)
    var zone by mutableStateOf(VoiceHoldZone.Send)
    var samples by mutableStateOf(List(12) { 0.15f })

    fun start(id: String) {
        audioId = id
        durationMs = 0L
        zone = VoiceHoldZone.Send
        samples = List(12) { 0.15f }
        active = true
    }

    fun reset() {
        active = false
        audioId = ""
        durationMs = 0L
        zone = VoiceHoldZone.Send
    }
}

@Composable
internal fun SectionMenu(route: String, go: (String) -> Unit) {
    // Dispose the popup with the old section, including its exit animation and focus.
    key(route) { ChoiceMenu(sections, route, "切换分区", go, heading = true) }
}

@Composable
private fun <T> ChoiceMenu(
    options: List<Choice<T>>, current: T, action: String, select: (T) -> Unit,
    heading: Boolean = false, keepInput: Boolean = false, enabled: Boolean = true
) {
    var expanded by remember { mutableStateOf(false) }
    val item = options.first { it.value == current }
    val angle by animateFloatAsState(if (expanded) 180f else 0f, tween(FeedbackMillis), label = "menu")
    val colors = ShiyePalette
    val tint = item.tint(colors)
    val focusable = !keepInput || LocalContext.current.getSystemService(AccessibilityManager::class.java)?.isTouchExplorationEnabled == true
    BackHandler(expanded && !focusable) { expanded = false }
    Box {
        Row(Modifier.clip(RoundedCornerShape(12.dp))
            .clickable(enabled, onClickLabel = action, role = Role.Button) { expanded = true }
            .heightIn(min = 48.dp).padding(horizontal = 4.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (heading) {
                ShiyeMark(Modifier.size(28.dp))
                Title(item.label, Modifier.weight(1f, fill = false))
            } else {
                Icon(painterResource(item.icon), null, Modifier.size(19.dp), tint = tint)
                Text(item.label, color = tint, style = MaterialTheme.typography.labelLarge)
            }
            Icon(painterResource(R.drawable.shiye_down), null, Modifier.size(18.dp).rotate(angle), tint = colors.pine)
        }
        DropdownMenu(expanded, onDismissRequest = { expanded = false },
            properties = PopupProperties(focusable = focusable),
            shape = RoundedCornerShape(16.dp), containerColor = colors.elevated,
            modifier = Modifier.width(192.dp).padding(horizontal = 6.dp)) {
            options.forEach { option ->
                val active = current == option.value
                DropdownMenuItem(
                    text = { Text(option.label, color = if (active) colors.pine else colors.ink) },
                    leadingIcon = { Icon(painterResource(option.icon), null, Modifier.size(20.dp), tint = option.tint(colors)) },
                    trailingIcon = { if (active) Icon(Icons.Outlined.Check, null, tint = colors.pine) },
                    modifier = Modifier.clip(RoundedCornerShape(10.dp))
                        .then(if (active) Modifier.background(colors.moss) else Modifier)
                        .semantics { selected = active },
                    onClick = {
                        expanded = false
                        if (!active) select(option.value)
                    }
                )
            }
        }
    }
}

@Composable
internal fun WeChatComposerInput(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    contentDescription: String,
    enabled: Boolean = true,
    isError: Boolean = false,
    focusRequester: FocusRequester? = null,
    onFocusChange: (Boolean) -> Unit = {},
    onSubmit: () -> Unit,
    modifier: Modifier = Modifier
) {
    val palette = ShiyePalette
    val shape = RoundedCornerShape(6.dp)
    val borderColor = if (isError) palette.rust else palette.rule.copy(alpha = 0.7f)
    BasicTextField(
        value = value,
        onValueChange = { if (enabled) onValueChange(it) },
        enabled = enabled,
        modifier = modifier
            .then(if (focusRequester != null) Modifier.focusRequester(focusRequester) else Modifier)
            .onFocusChanged { onFocusChange(it.isFocused) }
            .semantics { this.contentDescription = contentDescription }
            .onPreviewKeyEvent { event ->
                if (event.key != Key.Enter && event.key != Key.NumPadEnter) false
                else {
                    if (event.type == KeyEventType.KeyDown && event.nativeKeyEvent.repeatCount == 0) onSubmit()
                    true
                }
            },
        singleLine = false,
        minLines = 1,
        maxLines = 5,
        textStyle = MaterialTheme.typography.bodyLarge.copy(color = palette.ink, lineHeight = 22.sp),
        cursorBrush = SolidColor(palette.orange),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
        keyboardActions = KeyboardActions(onSend = { onSubmit() }, onDone = { onSubmit() }),
        decorationBox = { inner ->
            Box(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = 38.dp)
                    .background(palette.elevated, shape)
                    .border(0.5.dp, borderColor, shape)
                    .padding(horizontal = 10.dp, vertical = 8.dp),
                contentAlignment = Alignment.CenterStart
            ) {
                if (value.isEmpty()) {
                    Text(placeholder, color = palette.quiet.copy(alpha = 0.72f), style = MaterialTheme.typography.bodyLarge)
                }
                inner()
            }
        }
    )
}

@Composable
internal fun WeChatSendButton(
    label: String = "发送",
    enabled: Boolean = true,
    busy: Boolean = false,
    onClick: () -> Unit
) {
    val palette = ShiyePalette
    val bg by animateColorAsState(
        if (enabled && !busy) palette.pine else palette.rule,
        tween(FeedbackMillis), label = "wx-send-bg"
    )
    val fg = if (enabled && !busy) palette.onPine else palette.quiet
    Box(
        Modifier
            .height(36.dp)
            .widthIn(min = 56.dp)
            .clip(RoundedCornerShape(6.dp))
            .background(bg)
            .clickable(enabled = enabled && !busy, role = Role.Button, onClick = onClick)
            .padding(horizontal = 14.dp),
        contentAlignment = Alignment.Center
    ) {
        if (busy) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = palette.pine)
        } else {
            Text(label, color = fg, style = MaterialTheme.typography.labelLarge)
        }
    }
}

@Composable
private fun WeChatCircleIconButton(
    description: String,
    badge: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit,
    drawIcon: androidx.compose.ui.graphics.drawscope.DrawScope.(Color) -> Unit
) {
    val palette = ShiyePalette
    val tint = if (enabled) palette.ink else palette.quiet.copy(alpha = 0.5f)
    Box(
        Modifier
            .size(38.dp)
            .clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClickLabel = description, onClick = onClick)
            .semantics { contentDescription = description },
        contentAlignment = Alignment.Center
    ) {
        Canvas(Modifier.size(26.dp)) {
            drawIcon(tint)
        }
        if (badge) {
            Box(
                Modifier
                    .align(Alignment.TopEnd)
                    .padding(top = 5.dp, end = 4.dp)
                    .size(7.dp)
                    .background(palette.orange, CircleShape)
            )
        }
    }
}

@Composable
@OptIn(ExperimentalLayoutApi::class)
internal fun HomeComposer(
    model: QuickCapture,
    store: Store,
    voice: Voice,
    holdState: VoiceHoldState,
    show: (String) -> Unit,
    openVoice: () -> Unit
) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val focusRequester = remember { FocusRequester() }
    val draft = model.draft
    val busy = model.busy
    val palette = ShiyePalette
    val scope = rememberCoroutineScope()

    var voiceMode by rememberSaveable { mutableStateOf(false) }
    var drawerOpen by rememberSaveable { mutableStateOf(false) }
    var requestFocusAfterSwitch by remember { mutableStateOf(false) }
    var pendingCameraFile by remember { mutableStateOf<File?>(null) }

    val hasOptions = draft.kind != Kind.idea || draft.think || draft.attachments.isNotEmpty()

    fun appendUris(uris: List<android.net.Uri>, forceImage: Boolean) {
        if (uris.isEmpty()) return
        val remaining = (MediaImport.MAX_ATTACHMENTS - model.draft.attachments.size).coerceAtLeast(0)
        if (remaining <= 0) {
            show("单条最多添加 ${MediaImport.MAX_ATTACHMENTS} 个附件。")
            return
        }
        scope.launch {
            val added = mutableListOf<DraftAttachment>()
            var lastError = ""
            withContext(Dispatchers.IO) {
                uris.take(remaining).forEach { uri ->
                    runCatching { MediaImport.importUri(context, store, uri, forceImage = forceImage) }
                        .onSuccess { added.add(it) }
                        .onFailure { lastError = it.message ?: "附件读取失败。" }
                }
            }
            if (added.isNotEmpty()) {
                model.edit(model.draft.copy(attachments = model.draft.attachments + added))
                voiceMode = false
                drawerOpen = false
            }
            if (lastError.isNotBlank()) show(lastError)
        }
    }

    val photoPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(MediaImport.MAX_ATTACHMENTS)
    ) { uris -> appendUris(uris, forceImage = true) }

    val filePicker = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris -> appendUris(uris, forceImage = false) }

    val cameraLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.TakePicture()
    ) { ok ->
        val raw = pendingCameraFile
        pendingCameraFile = null
        if (!ok || raw == null) {
            raw?.delete()
            return@rememberLauncherForActivityResult
        }
        scope.launch {
            runCatching { withContext(Dispatchers.IO) { MediaImport.importCameraFile(store, raw) } }
                .onSuccess { att ->
                    model.edit(model.draft.copy(attachments = model.draft.attachments + att))
                    voiceMode = false
                    drawerOpen = false
                }
                .onFailure { show(it.message ?: "拍照保存失败。") }
        }
    }

    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) show("麦克风权限已开启，请长按「按住 说话」录音。")
        else show("麦克风权限未开启，请先授权或改用文字输入。")
    }

    val lifecycle = LocalLifecycleOwner.current
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE && holdState.active) {
                val id = holdState.audioId
                voice.abort()
                if (id.isNotBlank()) store.audio(id).delete()
                holdState.reset()
            }
        }
        lifecycle.lifecycle.addObserver(observer)
        onDispose { lifecycle.lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(holdState.active) {
        while (holdState.active) {
            holdState.durationMs = voice.milliseconds()
            val amp = runCatching { voice.amplitude() }.getOrDefault(0f)
            holdState.samples = (holdState.samples + amp.coerceIn(0.12f, 1f)).takeLast(12)
            delay(80)
        }
    }

    LaunchedEffect(requestFocusAfterSwitch, voiceMode) {
        if (requestFocusAfterSwitch && !voiceMode) {
            requestFocusAfterSwitch = false
            runCatching { focusRequester.requestFocus() }
            keyboard?.show()
        }
    }

    BackHandler(drawerOpen) { drawerOpen = false }

    Column(
        Modifier
            .fillMaxWidth()
            .background(palette.composerBar)
            .navigationBarsPadding()
            .imePadding()
    ) {
        HorizontalDivider(thickness = 0.5.dp, color = palette.rule)

        // Lightweight active option chips above the bar when non-default options are selected.
        AnimatedVisibility(
            visible = draft.kind != Kind.idea || draft.think,
            enter = expandVertically(tween(FeedbackMillis)) + fadeIn(tween(FeedbackMillis)),
            exit = shrinkVertically(tween(FeedbackMillis)) + fadeOut(tween(100))
        ) {
            FlowRow(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp)
                    .padding(top = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                if (draft.kind != Kind.idea) {
                    ActiveOptionChip(draft.kind.label, enabled = !busy) {
                        model.edit(model.draft.copy(kind = Kind.idea))
                    }
                }
                if (draft.think) {
                    ActiveOptionChip("✦ 主动思考", enabled = !busy) {
                        model.edit(model.draft.copy(think = false))
                    }
                }
            }
        }

        // Attachment preview strip above the composer bar
        DraftAttachmentsBar(
            attachments = draft.attachments,
            store = store,
            enabled = !busy,
            onRemove = { removed ->
                store.attachment(removed.id).delete()
                model.edit(model.draft.copy(attachments = model.draft.attachments.filterNot { it.id == removed.id }))
            }
        )

        // Main WeChat-style bottom bar row.
        Row(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 10.dp, vertical = 8.dp),
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            // Left: Voice / Keyboard toggle
            WeChatCircleIconButton(
                description = if (voiceMode) "切换文字输入" else "切换语音输入",
                enabled = !busy,
                onClick = {
                    if (voiceMode) {
                        voiceMode = false
                        drawerOpen = false
                        requestFocusAfterSwitch = true
                    } else {
                        voiceMode = true
                        drawerOpen = false
                        focusManager.clearFocus()
                        keyboard?.hide()
                    }
                }
            ) { tint ->
                val stroke = 1.8.dp.toPx()
                drawCircle(tint, radius = size.minDimension / 2f - stroke, style = Stroke(stroke))
                if (voiceMode) {
                    // Keyboard icon inside circle
                    val w = size.width * 0.44f
                    val h = size.height * 0.30f
                    val left = (size.width - w) / 2f
                    val top = (size.height - h) / 2f
                    drawRoundRect(
                        tint, Offset(left, top), Size(w, h),
                        CornerRadius(1.5.dp.toPx()), style = Stroke(1.4.dp.toPx())
                    )
                    drawLine(
                        tint,
                        Offset(left + w * 0.25f, top + h * 0.65f),
                        Offset(left + w * 0.75f, top + h * 0.65f),
                        strokeWidth = 1.4.dp.toPx(), cap = StrokeCap.Round
                    )
                } else {
                    // Voice waves inside circle
                    val cy = size.height / 2f
                    val dotX = size.width * 0.33f
                    drawCircle(tint, radius = 1.4.dp.toPx(), center = Offset(dotX, cy))
                    drawArc(
                        tint, -42f, 84f, false,
                        topLeft = Offset(dotX - 3.dp.toPx(), cy - 4.dp.toPx()),
                        size = Size(8.dp.toPx(), 8.dp.toPx()),
                        style = Stroke(1.6.dp.toPx(), cap = StrokeCap.Round)
                    )
                    drawArc(
                        tint, -46f, 92f, false,
                        topLeft = Offset(dotX - 4.dp.toPx(), cy - 6.5.dp.toPx()),
                        size = Size(13.dp.toPx(), 13.dp.toPx()),
                        style = Stroke(1.6.dp.toPx(), cap = StrokeCap.Round)
                    )
                }
            }

            // Center: Text field OR "按住 说话"
            if (voiceMode) {
                val holdBg by animateColorAsState(
                    if (holdState.active) palette.rule else palette.elevated,
                    tween(90), label = "hold-bg"
                )
                Box(
                    Modifier
                        .weight(1f)
                        .height(38.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(holdBg)
                        .border(0.5.dp, palette.rule.copy(alpha = 0.7f), RoundedCornerShape(6.dp))
                        .semantics { contentDescription = "按住 说话" }
                        .pointerInput(busy) {
                            if (busy) return@pointerInput
                            awaitEachGesture {
                                val down = awaitFirstDown(requireUnconsumed = false)
                                val granted = ContextCompat.checkSelfPermission(
                                    context, Manifest.permission.RECORD_AUDIO
                                ) == PackageManager.PERMISSION_GRANTED
                                if (!granted) {
                                    permission.launch(Manifest.permission.RECORD_AUDIO)
                                    while (awaitPointerEvent().changes.any { it.pressed }) { /* wait */ }
                                    return@awaitEachGesture
                                }
                                val id = uuid()
                                val started = runCatching {
                                    voice.start(store.audio(id))
                                    holdState.start(id)
                                    true
                                }.getOrElse {
                                    store.audio(id).delete()
                                    show("麦克风无法开始录音，请重试或改用文字。")
                                    false
                                }
                                if (!started) return@awaitEachGesture

                                val upThreshold = 56.dp.toPx()
                                val highThreshold = 88.dp.toPx()
                                val sideThreshold = 18.dp.toPx()
                                var cancelledBySystem = false
                                try {
                                    while (true) {
                                        val event = awaitPointerEvent()
                                        val change = event.changes.firstOrNull { it.id == down.id } ?: event.changes.firstOrNull()
                                        if (change == null || !change.pressed) {
                                            cancelledBySystem = change?.isConsumed == true && !change.pressed && event.changes.isEmpty()
                                            break
                                        }
                                        val dx = change.position.x - down.position.x
                                        val dy = change.position.y - down.position.y
                                        holdState.zone = when {
                                            dy < -upThreshold && dx < -sideThreshold -> VoiceHoldZone.Cancel
                                            dy < -upThreshold && dx > sideThreshold -> VoiceHoldZone.Transcribe
                                            dy < -highThreshold -> if (dx <= 0f) VoiceHoldZone.Cancel else VoiceHoldZone.Transcribe
                                            else -> VoiceHoldZone.Send
                                        }
                                        change.consume()
                                    }
                                } catch (_: Exception) {
                                    cancelledBySystem = true
                                }

                                if (!holdState.active) return@awaitEachGesture
                                val finalZone = holdState.zone
                                val elapsed = voice.milliseconds()
                                holdState.reset()
                                when {
                                    cancelledBySystem || finalZone == VoiceHoldZone.Cancel -> {
                                        voice.abort()
                                        store.audio(id).delete()
                                    }
                                    elapsed < 500L -> {
                                        voice.abort()
                                        store.audio(id).delete()
                                        show("说话时间太短")
                                    }
                                    finalZone == VoiceHoldZone.Transcribe -> {
                                        runCatching { voice.finish() }.onSuccess { finished ->
                                            store.saveCaptureDraft(CaptureDraft().completed(id, finished))
                                            openVoice()
                                        }.onFailure {
                                            store.audio(id).delete()
                                            show("录音未能完成，请重试。")
                                        }
                                    }
                                    else -> {
                                        runCatching { voice.finish() }.onSuccess { finished ->
                                            model.submitVoice(id, finished)
                                        }.onFailure {
                                            store.audio(id).delete()
                                            show("录音未能完成，请重试。")
                                        }
                                    }
                                }
                            }
                        },
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        if (holdState.active) "松开 结束" else "按住 说话",
                        color = palette.ink,
                        style = MaterialTheme.typography.labelLarge
                    )
                }
            } else {
                WeChatComposerInput(
                    value = draft.text,
                    onValueChange = { model.edit(model.draft.copy(text = it)) },
                    placeholder = "记下一件事…",
                    contentDescription = "记下一件事",
                    enabled = !busy,
                    isError = model.error.isNotEmpty(),
                    focusRequester = focusRequester,
                    onFocusChange = { isFocused ->
                        if (isFocused) drawerOpen = false
                    },
                    onSubmit = { model.submit() },
                    modifier = Modifier.weight(1f)
                )
            }

            // Right: Plus drawer toggle (kept visible even when typing per confirmation)
            WeChatCircleIconButton(
                description = if (drawerOpen) "收起更多选项" else "展开更多选项",
                badge = hasOptions && !drawerOpen,
                enabled = !busy,
                onClick = {
                    val next = !drawerOpen
                    drawerOpen = next
                    if (next) {
                        focusManager.clearFocus()
                        keyboard?.hide()
                    }
                }
            ) { tint ->
                val stroke = 1.8.dp.toPx()
                drawCircle(tint, radius = size.minDimension / 2f - stroke, style = Stroke(stroke))
                val c = size.minDimension / 2f
                val arm = size.minDimension * 0.22f
                drawLine(tint, Offset(c - arm, c), Offset(c + arm, c), stroke, StrokeCap.Round)
                drawLine(tint, Offset(c, c - arm), Offset(c, c + arm), stroke, StrokeCap.Round)
            }

            // Right: WeChat-style "发送" button appears when text is non-empty (or busy)
            AnimatedVisibility(
                visible = (!voiceMode && draft.canSubmit) || busy,
                enter = fadeIn(tween(120)) + expandHorizontally(tween(150)),
                exit = fadeOut(tween(90)) + shrinkHorizontally(tween(120))
            ) {
                WeChatSendButton(
                    label = "发送",
                    enabled = draft.canSubmit && !busy,
                    busy = busy,
                    onClick = model::submit
                )
            }
        }

        // Inline error bar if save fails
        if (model.error.isNotEmpty()) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp)
                    .padding(bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    model.error,
                    Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                    color = palette.rust,
                    style = MaterialTheme.typography.bodySmall
                )
                if (draft.canSubmit) TextButton(onClick = model::submit) { Text("重试") }
            }
        }

        // WeChat-style Plus Drawer
        AnimatedVisibility(
            visible = drawerOpen,
            enter = expandVertically(tween(ExpandMillis)) + fadeIn(tween(FeedbackMillis)),
            exit = shrinkVertically(tween(FeedbackMillis)) + fadeOut(tween(100))
        ) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .background(palette.composerBar)
            ) {
                HorizontalDivider(thickness = 0.5.dp, color = palette.rule)
                Column(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    // Row 1: Media & file upload tiles
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        DrawerTile(
                            label = "相册",
                            modifier = Modifier.weight(1f),
                            onClick = {
                                photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                            }
                        ) { tint ->
                            Icon(painterResource(R.drawable.shiye_book), null, Modifier.size(24.dp), tint = tint)
                        }
                        DrawerTile(
                            label = "拍照",
                            modifier = Modifier.weight(1f),
                            onClick = {
                                runCatching {
                                    val (file, uri) = MediaImport.createCameraTarget(context)
                                    pendingCameraFile = file
                                    cameraLauncher.launch(uri)
                                }.onFailure { show("无法启动相机。") }
                            }
                        ) { tint ->
                            Icon(painterResource(R.drawable.shiye_device), null, Modifier.size(24.dp), tint = tint)
                        }
                        DrawerTile(
                            label = "文件",
                            modifier = Modifier.weight(1f),
                            onClick = { filePicker.launch(arrayOf("*/*")) }
                        ) { tint ->
                            Icon(painterResource(R.drawable.shiye_note), null, Modifier.size(24.dp), tint = tint)
                        }
                        DrawerTile(
                            label = "长录音",
                            modifier = Modifier.weight(1f),
                            onClick = {
                                drawerOpen = false
                                openVoice()
                            }
                        ) { tint ->
                            Icon(painterResource(R.drawable.shiye_mic), null, Modifier.size(24.dp), tint = tint)
                        }
                    }

                    // Row 2: Action tiles
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        DrawerTile(
                            label = "主动思考",
                            active = draft.think,
                            modifier = Modifier.weight(1f),
                            onClick = { model.edit(model.draft.copy(think = !draft.think)) }
                        ) { tint ->
                            Icon(painterResource(R.drawable.shiye_idea), null, Modifier.size(24.dp), tint = tint)
                        }
                        DrawerTile(
                            label = "贴入链接",
                            modifier = Modifier.weight(1f),
                            onClick = {
                                val clip = clipboard.getText()?.text?.trim().orEmpty()
                                if (clip.isBlank()) {
                                    show("剪贴板暂无文字")
                                } else {
                                    val nextText = if (draft.text.isBlank()) clip else "${draft.text}\n$clip"
                                    model.edit(model.draft.copy(text = nextText))
                                    voiceMode = false
                                    drawerOpen = false
                                }
                            }
                        ) { tint ->
                            Icon(painterResource(R.drawable.shiye_link), null, Modifier.size(24.dp), tint = tint)
                        }
                        val canClear = draft.text.isNotBlank() || hasOptions
                        DrawerTile(
                            label = "清空草稿",
                            enabled = canClear,
                            modifier = Modifier.weight(1f),
                            onClick = {
                                draft.attachments.forEach { store.attachment(it.id).delete() }
                                model.edit(QuickDraft())
                                drawerOpen = false
                            }
                        ) { tint ->
                            Icon(painterResource(R.drawable.shiye_archive), null, Modifier.size(24.dp), tint = tint)
                        }
                        Spacer(Modifier.weight(1f))
                    }

                    HorizontalDivider(thickness = 0.5.dp, color = palette.rule)

                    // Type selector pills
                    FlowRow(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        itemVerticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("类型", color = palette.quiet, style = MaterialTheme.typography.bodySmall)
                        types.forEach { option ->
                            val selected = draft.kind == option.value
                            Surface(
                                color = if (selected) palette.pine else palette.elevated,
                                shape = RoundedCornerShape(8.dp),
                                border = androidx.compose.foundation.BorderStroke(
                                    0.5.dp, if (selected) palette.pine else palette.rule
                                ),
                                modifier = Modifier
                                    .clip(RoundedCornerShape(8.dp))
                                    .clickable(enabled = !busy, role = Role.RadioButton) {
                                        model.edit(model.draft.copy(kind = option.value))
                                    }
                                    .semantics { this.selected = selected }
                            ) {
                                Text(
                                    option.label,
                                    color = if (selected) palette.onPine else palette.ink,
                                    style = MaterialTheme.typography.bodySmall.copy(
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal
                                    ),
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ActiveOptionChip(label: String, enabled: Boolean = true, onDismiss: () -> Unit) {
    val palette = ShiyePalette
    Surface(
        color = palette.moss,
        shape = RoundedCornerShape(6.dp),
        border = androidx.compose.foundation.BorderStroke(0.5.dp, palette.rule),
        modifier = Modifier
            .clip(RoundedCornerShape(6.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onDismiss)
    ) {
        Row(
            Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Text(label, color = palette.pine, style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.SemiBold))
            Text("×", color = palette.quiet, style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
private fun DrawerTile(
    label: String,
    active: Boolean = false,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
    icon: @Composable (Color) -> Unit
) {
    val palette = ShiyePalette
    val tileBg by animateColorAsState(
        if (active) palette.pine else palette.elevated,
        tween(FeedbackMillis), label = "tile-bg"
    )
    val iconTint = when {
        !enabled -> palette.quiet.copy(alpha = 0.4f)
        active -> palette.onPine
        else -> palette.ink
    }
    Column(
        modifier
            .clip(RoundedCornerShape(12.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(vertical = 2.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Box(
            Modifier
                .size(54.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(tileBg)
                .border(0.5.dp, if (active) palette.pine else palette.rule, RoundedCornerShape(14.dp)),
            contentAlignment = Alignment.Center
        ) {
            icon(iconTint)
        }
        Text(
            label,
            color = when {
                !enabled -> palette.quiet.copy(alpha = 0.45f)
                active -> palette.pine
                else -> palette.quiet
            },
            style = MaterialTheme.typography.bodySmall.copy(
                fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal
            )
        )
    }
}

@Composable
internal fun VoiceHoldOverlay(state: VoiceHoldState) {
    AnimatedVisibility(
        visible = state.active,
        enter = fadeIn(tween(120)),
        exit = fadeOut(tween(120))
    ) {
        val isCancel = state.zone == VoiceHoldZone.Cancel
        val isTranscribe = state.zone == VoiceHoldZone.Transcribe
        val bubbleBg by animateColorAsState(
            if (isCancel) Color(0xFF9B371E) else Color(0xFF1D5A4C),
            tween(120), label = "voice-bubble-bg"
        )
        val cancelScale by animateFloatAsState(if (isCancel) 1.18f else 1f, tween(120), label = "cancel-scale")
        val textScale by animateFloatAsState(if (isTranscribe) 1.18f else 1f, tween(120), label = "text-scale")

        Box(
            Modifier
                .fillMaxSize()
                .background(Color(0xCC111816))
        ) {
            Column(
                Modifier
                    .fillMaxSize()
                    .navigationBarsPadding(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Bottom
            ) {
                // Live waveform bubble
                Column(
                    Modifier
                        .width(184.dp)
                        .height(80.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(bubbleBg)
                        .padding(horizontal = 18.dp, vertical = 12.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center
                ) {
                    Canvas(Modifier.fillMaxWidth().height(28.dp)) {
                        val count = state.samples.size.coerceAtLeast(1)
                        val spacing = size.width / count
                        val cy = size.height / 2f
                        state.samples.forEachIndexed { idx, amp ->
                            val x = (idx + 0.5f) * spacing
                            val half = (0.14f + amp * 0.36f) * size.height
                            drawLine(
                                Color(0xFFFCFBF6),
                                Offset(x, cy - half),
                                Offset(x, cy + half),
                                strokeWidth = 3.dp.toPx(),
                                cap = StrokeCap.Round
                            )
                        }
                    }
                    Spacer(Modifier.height(6.dp))
                    Text(
                        String.format(Locale.ROOT, "%02d:%02d", state.durationMs / 60000, state.durationMs / 1000 % 60),
                        color = Color(0xD9FCFBF6),
                        style = MaterialTheme.typography.bodySmall
                    )
                }

                Spacer(Modifier.height(64.dp))

                // Left (Cancel) & Right (Transcribe) circular gesture targets
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 44.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Box(
                            Modifier
                                .size(60.dp)
                                .graphicsLayer { scaleX = cancelScale; scaleY = cancelScale }
                                .clip(CircleShape)
                                .background(if (isCancel) Color(0xFFFCFBF6) else Color(0x28FFFFFF)),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                "✕",
                                color = if (isCancel) Color(0xFF9B371E) else Color(0xFFFCFBF6),
                                fontSize = 22.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                        }
                        Text(
                            if (isCancel) "松开 取消" else "取消",
                            color = if (isCancel) Color(0xFFFCFBF6) else Color(0xB8FCFBF6),
                            style = MaterialTheme.typography.bodySmall
                        )
                    }

                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Box(
                            Modifier
                                .size(60.dp)
                                .graphicsLayer { scaleX = textScale; scaleY = textScale }
                                .clip(CircleShape)
                                .background(if (isTranscribe) Color(0xFFFCFBF6) else Color(0x28FFFFFF)),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                "文",
                                color = if (isTranscribe) Color(0xFF143E35) else Color(0xFFFCFBF6),
                                fontSize = 20.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                        }
                        Text(
                            if (isTranscribe) "松开 转文字" else "转文字",
                            color = if (isTranscribe) Color(0xFFFCFBF6) else Color(0xB8FCFBF6),
                            style = MaterialTheme.typography.bodySmall
                        )
                    }
                }

                Spacer(Modifier.height(22.dp))

                Text(
                    when (state.zone) {
                        VoiceHoldZone.Cancel -> "松开手指，取消发送"
                        VoiceHoldZone.Transcribe -> "松开手指，转文字核对"
                        VoiceHoldZone.Send -> "松开 发送"
                    },
                    color = Color(0xCCFCFBF6),
                    style = MaterialTheme.typography.bodySmall
                )

                Spacer(Modifier.height(12.dp))

                // Bottom WeChat-style curved speaking dock
                Box(
                    Modifier
                        .fillMaxWidth()
                        .height(92.dp)
                        .clip(RoundedCornerShape(topStart = 180.dp, topEnd = 180.dp))
                        .background(if (state.zone == VoiceHoldZone.Send) Color(0xFF2C3E38) else Color(0xFF202B27)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        painterResource(R.drawable.shiye_mic),
                        contentDescription = null,
                        tint = Color(0xE6FCFBF6),
                        modifier = Modifier.size(28.dp)
                    )
                }
            }
        }
    }
}
