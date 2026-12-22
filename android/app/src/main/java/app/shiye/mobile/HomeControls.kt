package app.shiye.mobile

import android.Manifest
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.selection.toggleable
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.PopupProperties
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private data class Choice<T>(
    val value: T, val label: String, val icon: Int, val tint: (ShiyeColors) -> Color = ShiyeColors::pine
)

private val sections = listOf(
    Choice("inbox", "收件箱", R.drawable.shiye_inbox),
    Choice("review", "今日回顾", R.drawable.shiye_review),
    Choice("archive", "归档", R.drawable.shiye_archive),
    Choice("bookmarks", "书签", R.drawable.shiye_bookmark)
)

// 默认「想法」排在第一位，移除自动识别
private val orderedKinds = listOf(Kind.idea, Kind.article, Kind.task, Kind.note)

@Composable
internal fun SectionMenu(route: String, go: (String) -> Unit, fold: () -> Float) {
    key(route) { ChoiceMenu(sections, route, "切换页面", header = true, fold = fold, select = go) }
}

@Composable
private fun <T> ChoiceMenu(
    options: List<Choice<T>>, current: T, label: String, header: Boolean,
    enabled: Boolean = true, fold: () -> Float = { 0f }, select: (T) -> Unit
) {
    var open by remember { mutableStateOf(false) }
    val active = options.firstOrNull { it.value == current } ?: options.first()
    val colors = ShiyePalette
    val tint = active.tint(colors)
    Box {
        if (header) {
            Row(
                Modifier.heightIn(min = 48.dp).clip(RoundedCornerShape(14.dp))
                    .clickable(enabled, onClickLabel = label, role = Role.DropdownList) { open = true }
                    .padding(horizontal = 6.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                ShiyeMark(Modifier.size(28.dp), fold)
                Title(active.label, big = false)
                Icon(painterResource(R.drawable.shiye_down), null, Modifier.size(16.dp), tint = colors.quiet)
            }
        } else {
            Surface(
                color = colors.moss, shape = RoundedCornerShape(12.dp),
                modifier = Modifier.heightIn(min = 38.dp).clip(RoundedCornerShape(12.dp))
                    .clickable(enabled, onClickLabel = label, role = Role.DropdownList) { open = true }
            ) {
                Row(
                    Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Icon(painterResource(active.icon), null, Modifier.size(16.dp), tint = tint)
                    Text(active.label, style = MaterialTheme.typography.labelLarge, color = colors.pine)
                    Icon(painterResource(R.drawable.shiye_down), null, Modifier.size(14.dp), tint = colors.quiet)
                }
            }
        }
        DropdownMenu(
            open, { open = false }, containerColor = colors.elevated,
            shape = RoundedCornerShape(14.dp), properties = PopupProperties(focusable = true)
        ) {
            options.forEach { option ->
                val chosen = option.value == current
                DropdownMenuItem(
                    leadingIcon = { Icon(painterResource(option.icon), null, Modifier.size(18.dp), tint = option.tint(colors)) },
                    text = { Text(option.label, color = if (chosen) colors.pine else colors.ink) },
                    trailingIcon = { if (chosen) Icon(Icons.Outlined.Check, null, Modifier.size(18.dp), tint = colors.pine) },
                    onClick = { open = false; select(option.value) }
                )
            }
        }
    }
}

@Composable
internal fun CircularSendButton(
    enabled: Boolean,
    busy: Boolean = false,
    contentDescription: String = "发送",
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val palette = ShiyePalette
    val bg by animateColorAsState(
        if (enabled || busy) palette.pine else palette.composerChip,
        tween(FeedbackMillis), label = "send-circle-bg"
    )
    val tint by animateColorAsState(
        if (enabled || busy) palette.onPine else palette.quiet.copy(alpha = 0.72f),
        tween(FeedbackMillis), label = "send-circle-tint"
    )
    Box(
        modifier
            .size(48.dp)
            .clip(CircleShape)
            .clickable(enabled = enabled && !busy, role = Role.Button, onClickLabel = contentDescription, onClick = onClick)
            .semantics { this.contentDescription = contentDescription },
        contentAlignment = Alignment.Center
    ) {
        Box(
            Modifier
                .size(40.dp)
                .clip(CircleShape)
                .background(bg),
            contentAlignment = Alignment.Center
        ) {
            if (busy) {
                CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = palette.onPine)
            } else {
                Icon(painterResource(R.drawable.shiye_up), null, Modifier.size(18.dp), tint = tint)
            }
        }
    }
}

@Composable
private fun ThinkIconButton(
    on: Boolean,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onToggle: (Boolean) -> Unit
) {
    val palette = ShiyePalette
    val bg by animateColorAsState(
        if (on) palette.pine else palette.composerChip,
        tween(FeedbackMillis), label = "think-icon-bg"
    )
    val tint by animateColorAsState(
        if (on) palette.onPine else palette.quiet,
        tween(FeedbackMillis), label = "think-icon-tint"
    )
    Box(
        modifier
            .size(48.dp)
            .clip(CircleShape)
            .toggleable(value = on, enabled = enabled, role = Role.Switch, onValueChange = onToggle)
            .semantics { contentDescription = "保存后思考" },
        contentAlignment = Alignment.Center
    ) {
        Box(
            Modifier
                .size(40.dp)
                .clip(CircleShape)
                .background(bg),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                painterResource(R.drawable.shiye_sparkle),
                contentDescription = null,
                modifier = Modifier.size(19.dp),
                tint = if (enabled) tint else tint.copy(alpha = 0.55f)
            )
        }
    }
}

@Composable
internal fun HomeComposer(
    model: QuickCapture,
    store: Store,
    canThink: Boolean,
    show: (String) -> Unit,
    modifier: Modifier = Modifier,
    voiceAvailable: Boolean = false,
    voiceCapture: VoiceCaptureController? = null,
    onAskLibrary: (String) -> Unit = {}
) {
    val context = LocalContext.current
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val focusRequester = remember { FocusRequester() }
    val draft = model.draft
    val busy = model.busy
    // 从未连接服务器时没有思考可用；阅读会自动提炼。
    val offerThink = canThink && draft.kind != Kind.article
    val palette = ShiyePalette
    val scope = rememberCoroutineScope()

    // 从外部填入内容（粘贴链接、清空、恢复草稿）时光标落在末尾。
    var field by remember { mutableStateOf(TextFieldValue(draft.text, TextRange(draft.text.length))) }
    if (field.text != draft.text) field = TextFieldValue(draft.text, TextRange(draft.text.length))
    var drawerOpen by rememberSaveable { mutableStateOf(false) }
    var focused by remember { mutableStateOf(false) }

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

    val voicePermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        voiceCapture?.show(if (granted) "已开启麦克风权限，按住输入框即可说话" else "需要麦克风权限才能录语音")
    }

    val imeVisible = rememberImeVisible()

    BackHandler(drawerOpen) { drawerOpen = false }

    LaunchedEffect(model.focusRequested) {
        if (model.focusRequested) {
            focusRequester.requestFocus()
            keyboard?.show()
            model.focusHandled()
        }
    }

    val cardBorder by animateColorAsState(
        when {
            model.error.isNotEmpty() -> palette.rust
            focused || drawerOpen -> palette.pine.copy(alpha = 0.72f)
            else -> palette.composerBorder
        },
        tween(FeedbackMillis), label = "composer-border"
    )

    // 23A Option A: Floating single-layer composer over soft vertical paper-fade scrim
    Column(
        modifier
            .fillMaxWidth()
            .background(
                Brush.verticalGradient(
                    0.0f to Color.Transparent,
                    0.28f to palette.paper.copy(alpha = 0.86f),
                    0.58f to palette.paper,
                    1.0f to palette.paper
                )
            )
            .navigationBarsPadding()
            .imePadding()
            .padding(start = 14.dp, end = 14.dp, top = 22.dp, bottom = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        // Attachment preview strip above the floating card
        DraftAttachmentsBar(
            attachments = draft.attachments,
            store = store,
            enabled = !busy,
            onRemove = { removed ->
                store.attachment(removed.id).delete()
                model.edit(model.draft.copy(attachments = model.draft.attachments.filterNot { it.id == removed.id }))
            }
        )

        // Single unified 24dp floating surface (also houses tag row and expanded '+' drawer)
        val canHoldVoice = voiceCapture != null && canHoldToRecord(
            voiceAvailable = voiceAvailable,
            busy = busy,
            textEmpty = draft.text.isEmpty(),
            imeVisible = imeVisible
        )
        val recordingVoice = voiceCapture?.recording == true
        val showSend = shouldShowHomeSendButton(canSubmit = draft.canSubmit, busy = busy)
        val showKindTag = !drawerOpen && (draft.kind != Kind.idea || draft.chosen != null)
        val showAskLibrary = draft.text.isNotBlank() && Capture.link(draft.text).isBlank() && draft.attachments.isEmpty() && !busy
        val hasTagRow = showKindTag || showAskLibrary
        val hint = homeComposerHint(
            voiceAvailable = voiceAvailable,
            imeVisible = imeVisible,
            thinkActive = draft.think && offerThink,
            chosen = draft.chosen
        )
        val buttonTopPad = if (hasTagRow) 2.dp else 6.dp
        val rowMinHeight = if (hasTagRow) 56.dp else 60.dp

        Surface(
            color = palette.composerSurface,
            shape = RoundedCornerShape(24.dp),
            shadowElevation = 10.dp,
            border = BorderStroke(if (focused || drawerOpen) 1.dp else 0.5.dp, cardBorder),
            modifier = Modifier.fillMaxWidth()
        ) {
            Column(Modifier.fillMaxWidth()) {
                // 标签行：仅在有内容时出现在输入区上方，不属录音热区。
                if (hasTagRow) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState())
                            .padding(start = 12.dp, end = 12.dp, top = 10.dp, bottom = 0.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        if (showKindTag) {
                            Surface(
                                color = palette.moss,
                                shape = RoundedCornerShape(16.dp),
                                modifier = Modifier
                                    .height(32.dp)
                                    .clip(RoundedCornerShape(16.dp))
                                    .clickable(enabled = !busy, role = Role.Button,
                                        onClickLabel = model.draft.clearKind().let { next ->
                                            if (next.kind == draft.kind) "取消选定的类型" else "改为${next.kind.label}"
                                        }) { model.edit(model.draft.clearKind()) }
                            ) {
                                Row(
                                    Modifier.padding(horizontal = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                                ) {
                                    Icon(painterResource(draft.kind.icon), null, Modifier.size(14.dp), tint = draft.kind.tint(palette))
                                    Text(draft.kind.label, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = palette.pine)
                                    Icon(Icons.Outlined.Close, null, Modifier.size(12.dp), tint = palette.quiet)
                                }
                            }
                        }

                        if (showAskLibrary) {
                            Surface(
                                color = palette.composerChip,
                                shape = RoundedCornerShape(16.dp),
                                modifier = Modifier
                                    .height(32.dp)
                                    .clip(RoundedCornerShape(16.dp))
                                    .clickable(role = Role.Button) {
                                        val q = draft.text.trim()
                                        focusManager.clearFocus()
                                        keyboard?.hide()
                                        onAskLibrary(q)
                                    }
                            ) {
                                Box(Modifier.padding(horizontal = 11.dp), contentAlignment = Alignment.Center) {
                                    Text(
                                        "问资料库",
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = palette.pine
                                    )
                                }
                            }
                        }
                    }
                }

                // 主输入行：[+] [输入区 + 声波提示 / 清空×] [思考图标] [发送]
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(start = 6.dp, end = 6.dp),
                    verticalAlignment = Alignment.Bottom
                ) {
                    val plusBg by animateColorAsState(
                        if (drawerOpen) palette.pine else palette.composerChip,
                        tween(FeedbackMillis), label = "plus-bg"
                    )
                    Box(
                        Modifier
                            .padding(top = buttonTopPad, bottom = 6.dp)
                            .width(44.dp)
                            .height(48.dp)
                            .clip(CircleShape)
                            .clickable(
                                enabled = !busy,
                                role = Role.Button,
                                onClickLabel = if (drawerOpen) "收起更多选项" else "展开更多选项"
                            ) {
                                val next = !drawerOpen
                                drawerOpen = next
                                if (next) {
                                    focusManager.clearFocus()
                                    keyboard?.hide()
                                }
                            }
                            .semantics { contentDescription = if (drawerOpen) "收起更多选项" else "展开更多选项" },
                        contentAlignment = Alignment.Center
                    ) {
                        Box(
                            Modifier
                                .size(38.dp)
                                .clip(CircleShape)
                                .background(plusBg),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                if (drawerOpen) Icons.Outlined.Close else Icons.Outlined.Add,
                                null,
                                Modifier.size(18.dp),
                                tint = if (drawerOpen) palette.onPine else palette.pine
                            )
                        }
                    }

                    // 整块输入区（含装饰声波提示）均为按住说话热区；键盘弹出或有文字时不接管触摸。
                    Row(
                        Modifier
                            .weight(1f)
                            .heightIn(min = rowMinHeight)
                            .then(
                                if (voiceCapture != null) Modifier.holdToRecord(
                                    enabled = canHoldVoice,
                                    controller = voiceCapture,
                                    holdDelayMs = INPUT_HOLD_DELAY_MS,
                                    onShortTap = {
                                        drawerOpen = false
                                        focusRequester.requestFocus()
                                        keyboard?.show()
                                    },
                                    onBeforeStart = {
                                        drawerOpen = false
                                        focusManager.clearFocus()
                                        keyboard?.hide()
                                    },
                                    onRecorded = { audioId, duration -> model.submitVoice(audioId, duration) }
                                ) else Modifier
                            ),
                        verticalAlignment = Alignment.Bottom
                    ) {
                        BasicTextField(
                            value = field,
                            onValueChange = {
                                if (!busy && !recordingVoice) {
                                    field = it
                                    if (it.text != model.draft.text) model.edit(model.draft.copy(text = it.text))
                                }
                            },
                            // 保存和录音期间只读而不是禁用，否则会丢焦点、收起键盘。
                            readOnly = busy || recordingVoice,
                            modifier = Modifier
                                .weight(1f)
                                .focusRequester(focusRequester)
                                .onFocusChanged {
                                    focused = it.isFocused
                                    if (it.isFocused) drawerOpen = false
                                }
                                .semantics {
                                    contentDescription = "记下一件事"
                                    if (canHoldVoice) {
                                        customActions = listOf(
                                            CustomAccessibilityAction("开始语音录音") {
                                                val vc = voiceCapture ?: return@CustomAccessibilityAction false
                                                if (!vc.hasPermission()) {
                                                    voicePermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                                                } else {
                                                    drawerOpen = false
                                                    focusManager.clearFocus()
                                                    keyboard?.hide()
                                                    vc.start { audioId, duration ->
                                                        model.submitVoice(audioId, duration)
                                                    }
                                                }
                                                true
                                            }
                                        )
                                    }
                                }
                                .onPreviewKeyEvent { event ->
                                    if ((event.key == Key.Enter || event.key == Key.NumPadEnter) && event.isCtrlPressed) {
                                        if (event.type == KeyEventType.KeyDown && event.nativeKeyEvent.repeatCount == 0) model.submit()
                                        true
                                    } else false
                                },
                            singleLine = false,
                            minLines = 1,
                            maxLines = 5,
                            textStyle = MaterialTheme.typography.bodyMedium.copy(color = palette.ink, lineHeight = 22.sp),
                            cursorBrush = SolidColor(palette.orange),
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Default),
                            decorationBox = { inner ->
                                Box(
                                    Modifier
                                        .fillMaxWidth()
                                        .heightIn(min = rowMinHeight)
                                        .padding(
                                            start = 6.dp,
                                            end = if (draft.text.isNotEmpty() || canHoldVoice) 4.dp else 10.dp,
                                            top = if (hasTagRow) 10.dp else 14.dp,
                                            bottom = 14.dp
                                        ),
                                    contentAlignment = Alignment.CenterStart
                                ) {
                                    if (draft.text.isEmpty()) {
                                        Text(
                                            hint,
                                            color = palette.quiet.copy(alpha = 0.72f),
                                            style = MaterialTheme.typography.bodyMedium
                                        )
                                    }
                                    inner()
                                }
                            }
                        )

                        if (draft.text.isNotEmpty() && !busy) {
                            Box(
                                Modifier
                                    .padding(bottom = 14.dp, end = 2.dp)
                                    .size(32.dp)
                                    .clip(CircleShape)
                                    .clickable(role = Role.Button, onClickLabel = "清空文字") {
                                        model.edit(model.draft.copy(text = ""))
                                    }
                                    .semantics { contentDescription = "清空文字" },
                                contentAlignment = Alignment.Center
                            ) {
                                Box(
                                    Modifier
                                        .size(22.dp)
                                        .clip(CircleShape)
                                        .background(palette.composerChip),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Icon(Icons.Outlined.Close, null, Modifier.size(13.dp), tint = palette.quiet)
                                }
                            }
                        } else if (canHoldVoice) {
                            Box(
                                Modifier
                                    .height(rowMinHeight)
                                    .padding(
                                        start = 2.dp,
                                        end = if (offerThink || showSend) 6.dp else 14.dp
                                    ),
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(
                                    painterResource(R.drawable.shiye_voice),
                                    contentDescription = null,
                                    modifier = Modifier.size(18.dp),
                                    tint = palette.quiet.copy(alpha = 0.72f)
                                )
                            }
                        }
                    }

                    if (offerThink) {
                        ThinkIconButton(
                            on = draft.think,
                            enabled = !busy,
                            modifier = Modifier.padding(top = buttonTopPad, bottom = 6.dp)
                        ) { model.edit(model.draft.copy(think = it)) }
                    }

                    if (showSend) {
                        CircularSendButton(
                            enabled = draft.canSubmit && !busy,
                            busy = busy,
                            modifier = Modifier.padding(top = buttonTopPad, bottom = 6.dp),
                            onClick = model::submit
                        )
                    }
                }

                // Streamlined Plus Drawer expanded INSIDE the same 24dp floating card
                AnimatedVisibility(
                    visible = drawerOpen,
                    enter = expandVertically(tween(ExpandMillis)) + fadeIn(tween(FeedbackMillis)),
                    exit = shrinkVertically(tween(FeedbackMillis)) + fadeOut(tween(100))
                ) {
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .padding(start = 12.dp, end = 12.dp, top = 4.dp, bottom = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        HorizontalDivider(thickness = 0.5.dp, color = palette.composerBorder.copy(alpha = 0.75f))

                        // Row 1: Two equal-width borderless tonal attachment tiles
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            AttachmentActionCard(
                                label = "添加图片",
                                iconRes = R.drawable.shiye_image,
                                enabled = !busy,
                                modifier = Modifier.weight(1f),
                                onClick = {
                                    photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                                }
                            )
                            AttachmentActionCard(
                                label = "添加文件",
                                iconRes = R.drawable.shiye_attach,
                                enabled = !busy,
                                modifier = Modifier.weight(1f),
                                onClick = { filePicker.launch(arrayOf("*/*")) }
                            )
                        }

                        // Row 2: Single-row 4-chip borderless tonal type selector
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Text("类型", fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = palette.quiet)
                            Row(
                                Modifier.weight(1f),
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                orderedKinds.forEach { option ->
                                    val selected = draft.kind == option
                                    Surface(
                                        color = if (selected) palette.pine else palette.composerChip,
                                        shape = RoundedCornerShape(16.dp),
                                        modifier = Modifier
                                            .weight(1f)
                                            .height(32.dp)
                                            .clip(RoundedCornerShape(16.dp))
                                            .clickable(enabled = !busy, role = Role.RadioButton) {
                                                model.edit(model.draft.copy(chosen = option))
                                            }
                                            .semantics { this.selected = selected }
                                    ) {
                                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                                            Text(
                                                option.label,
                                                fontSize = 12.5.sp,
                                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                                                color = if (selected) palette.onPine else palette.ink.copy(alpha = 0.88f)
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Inline error bar if save fails
        if (model.error.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite }) { WarningText(model.error) }
                if (draft.canSubmit) TextButton(onClick = model::submit) { Text("重试") }
            }
        }
    }
}

@Composable
private fun AttachmentActionCard(
    label: String,
    iconRes: Int,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val palette = ShiyePalette
    Surface(
        color = palette.composerChip,
        shape = RoundedCornerShape(14.dp),
        modifier = modifier
            .height(44.dp)
            .clip(RoundedCornerShape(14.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
    ) {
        Row(
            Modifier.fillMaxSize().padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally)
        ) {
            Icon(painterResource(iconRes), null, Modifier.size(17.dp), tint = palette.pine)
            Text(label, fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = palette.ink)
        }
    }
}
