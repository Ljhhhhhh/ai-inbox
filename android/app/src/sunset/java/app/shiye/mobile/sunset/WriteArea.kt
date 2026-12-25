package app.shiye.mobile.sunset

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import app.shiye.mobile.*
import app.shiye.mobile.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime

/** 代次和输入框一起更换，IME 迟到的值只会进入旧输入框。 */
@Stable
internal class WriteSession(val generation: Long, text: String) {
    var field by mutableStateOf(TextFieldValue(text, TextRange(text.length)))
    var importing by mutableStateOf(false)
    var leaving by mutableStateOf(false)
    var message by mutableStateOf("")
    var choosingTime by mutableStateOf(false)

    fun edit(quick: QuickCapture, change: (QuickDraft) -> QuickDraft): Boolean =
        !leaving && quick.editDraft(generation, change(quick.draft))

    suspend fun submit(app: AppState, previewTime: Instant?): SunsetCaptureResult? {
        val quick = app.quick
        val previous = quick.draft
        if (importing || leaving || quick.busy || previous.generation != generation || !previous.canSubmit) return null
        val draft = previous.copy(text = field.text)
        val kind = writeKind(draft)
        val predicted = previewTime
        if (kind == Kind.task && !draft.remindOff && predicted == null &&
            draft.reminderCandidate() != null) {
            choosingTime = true
            return null
        }
        val request = draft.copy(
            chosen = if (kind != draft.kind) kind else draft.chosen,
            remindAt = if (kind == Kind.task) predicted?.toString() ?: draft.remindAt else ""
        )
        if (!quick.editDraft(generation, request)) return null
        val result = app.captureTextResult(generation)
        if (result is SunsetCaptureResult.Failed && request != draft && quick.draft.generation == generation) {
            val reason = result.reason
            val adjusted = quick.draft.remindAt.takeIf { it != request.remindAt }
            quick.editDraft(generation, draft.copy(remindAt = adjusted ?: draft.remindAt))
            message = reason
        }
        return result
    }
}

@Composable
internal fun rememberWriteSession(quick: QuickCapture): WriteSession {
    val generation by remember(quick) { derivedStateOf { quick.draft.generation } }
    return remember(quick, generation) { WriteSession(generation, quick.draft.text) }
}

internal fun writeKind(draft: QuickDraft): Kind = draft.chosen ?: if (
    !draft.remindOff && soundsLikeTask(draft.text, ZonedDateTime.now())
) Kind.task else draft.kind

private fun QuickDraft.reminderCandidate(): Instant? =
    copy(chosen = Kind.task).reminder(ZonedDateTime.now())

internal fun writeTime(draft: QuickDraft, now: Instant): Instant? {
    if (writeKind(draft) != Kind.task || draft.remindOff) return null
    return if (draft.remindAt.isNotBlank() || hasExplicitTime(draft.text))
        draft.copy(chosen = Kind.task).reminder(now.atZone(ZoneId.systemDefault())) else null
}

/** 明确时间随收录保存。建议时间由用户选定。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun WriteArea(app: AppState, session: WriteSession, modifier: Modifier, now: Instant, top: Dp = 22.dp) {
    val c = tones
    val quick = app.quick
    val draft = quick.draft
    val focus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val field = session.field
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val bring = remember { BringIntoViewRequester() }
    var focused by remember { mutableStateOf(false) }
    val viewport = hillViewport?.height
    LaunchedEffect(focused, viewport, field.selection, field.text, layout) {
        val measured = layout ?: return@LaunchedEffect
        if (focused) bring.bringIntoView(measured.getCursorRect(field.selection.end.coerceIn(0, measured.layoutInput.text.length)))
    }
    val zone = ZoneId.systemDefault()
    val kind = writeKind(draft)
    val at = writeTime(draft, now)
    val suggested = if (kind == Kind.task && at == null && !draft.remindOff) draft.reminderCandidate() else null
    val span = remember(draft.text, at, draft.remindAt) { if (at != null && draft.remindAt.isEmpty()) timeSpan(draft.text) else null }

    fun write(next: TextFieldValue) {
        if (session.edit(quick) { it.copy(text = next.text) }) {
            if (next.text != field.text) session.message = ""
            session.field = next
        }
    }
    LaunchedEffect(draft.text) {
        if (draft.text != session.field.text) session.field = TextFieldValue(draft.text, TextRange(draft.text.length))
    }
    LaunchedEffect(Unit) { focus.requestFocus() }
    DisposableEffect(Unit) { onDispose { focusManager.clearFocus() } }

    val size = when { field.text.length <= 40 -> 30f; field.text.length <= 120 -> 24f; else -> 20f }
    val line = 1.8f
    Column(modifier.hillEditorViewport().verticalScroll(rememberScrollState()).padding(horizontal = Margin).padding(top = top).pageScrollPadding()) {
        BasicTextField(
            value = field, onValueChange = ::write, enabled = !quick.busy && !session.leaving,
            textStyle = kaiStyle(size, c.ink, line = line), cursorBrush = SolidColor(c.editCursor), onTextLayout = { layout = it },
            modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp).bringIntoViewRequester(bring).onFocusChanged { focused = it.isFocused }
                .focusRequester(focus).semantics { contentDescription = "写一句，或贴个链接" }
                .drawBehind {
                    val range = span ?: return@drawBehind
                    val text = layout?.takeIf { it.layoutInput.text.length > range.last } ?: return@drawBehind
                    for (line in text.getLineForOffset(range.first)..text.getLineForOffset(range.last)) {
                        val from = if (line == text.getLineForOffset(range.first)) text.getHorizontalPosition(range.first, true) else text.getLineLeft(line)
                        val to = if (line == text.getLineForOffset(range.last)) text.getHorizontalPosition(range.last + 1, true).takeIf { it > from } ?: text.getLineRight(line) else text.getLineRight(line)
                        brushStroke(c.editCursor, Offset(from, text.getLineBottom(line) - 5.dp.toPx()), to - from, 3f)
                    }
                },
            decorationBox = { inner ->
                HintedField(if (field.text.isEmpty()) ({ Say("写一句，或贴个链接", 30f, color = c.hint, line = line) }) else null, field = inner)
            }
        )
        if (kind == Kind.task) {
            Say(when {
                at != null -> "提醒时间 ${TodoTime.headline(at, now, zone)}"
                suggested != null -> "建议${joined(TodoTime.headline(suggested, now, zone))}，请确认"
                draft.remindOff -> "记成待办，不提醒"
                else -> "还没有时间，记下就不提醒"
            }, 15f, Modifier.padding(top = 30.dp), color = if (at != null) c.rust else c.quiet, strong = at != null, line = 22f / 15f)
            FlowRow(Flush, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Quiet(if (at != null) "换个时间" else "补个时间", size = 14f) { focusManager.clearFocus(); session.choosingTime = true }
                if (at != null || suggested != null) Quiet("不用提醒", size = 14f) {
                    session.edit(quick) { it.copy(remindOff = true, remindAt = "", chosen = Kind.task) }
                }
            }
        }
        if (app.data.everPaired) ThinkChip(!draft.thinkOff, Modifier.padding(top = 18.dp), enabled = !quick.busy && !session.leaving) { on ->
            session.edit(quick) { it.copy(thinkOff = !on) }
        }
        if (draft.attachments.isNotEmpty()) Column(Modifier.padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            val player = if (draft.attachments.any { it.kind == "audio" }) rememberRecordingPlayer(app.recorder.recording) else null
            draft.attachments.forEach { file ->
                key(file.id) {
                    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(c.soft).padding(start = 14.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        if (file.kind == "audio" && player != null) {
                            val duration = file.durationMs ?: 0
                            CompactVoicePlayer(player.stateFor(file.id, duration), onToggle = {
                                player.toggle(file.id, duration) { resolveRecordingFile(app, file.id) }
                            }, modifier = Modifier.weight(1f), caption = "录音")
                        } else {
                            Icon(painterResource(if (file.kind == "image") R.drawable.shiye_image else R.drawable.shiye_attach),
                                null, Modifier.size(20.dp), tint = c.act)
                            Say(file.filename, 14f, Modifier.weight(1f).padding(start = 10.dp), lines = 1)
                        }
                        Quiet("拿掉", size = 14f, color = c.quiet) {
                            player?.stop()
                            session.edit(quick) { it.copy(attachments = it.attachments.filterNot { item -> item.id == file.id }) }
                        }
                    }
                }
            }
        }
        val message = if (session.importing) "正在复制附件" else quick.error.ifBlank { session.message }
        if (message.isNotBlank()) Say(message, 15f, Modifier.padding(top = 12.dp)
            .semantics { liveRegion = LiveRegionMode.Polite }, color = c.rust, strong = true)
    }
    if (session.choosingTime) TimeDialog(app, draft.text.ifBlank { "这件事" }, zone, (at ?: suggested)?.toString().orEmpty(),
        close = { session.choosingTime = false }) { value ->
        session.choosingTime = false
        session.message = ""
        session.edit(quick) { it.copy(chosen = Kind.task, remindAt = value, remindOff = false) }
    }
}

/** 写字时的三样工具：照片、文件、它是什么。[ink] 跟着脚下是山还是纸换。 */
@Composable
internal fun RowScope.WriteTools(app: AppState, session: WriteSession, ink: Color = tones.onNear, compact: Boolean = false) {
    val quick = app.quick
    val kind by remember(quick) { derivedStateOf { writeKind(quick.draft) } }
    val pick = rememberDraftAttachments(app, session)
    IconAct(painterResource(R.drawable.shiye_image), "加照片", tint = ink) { pick(true) }
    IconAct(painterResource(R.drawable.shiye_attach), "加文件", tint = ink) { pick(false) }
    KindPicker(kind, { selected -> session.edit(quick) {
        if (selected == Kind.task) it.copy(chosen = selected)
        else it.copy(chosen = selected, remindAt = "", remindOff = false)
    } }, ink = ink, modifier = if (compact) Modifier.weight(100f, fill = false) else Modifier, compact = compact)
}

@Composable
internal fun rememberDraftAttachments(app: AppState, session: WriteSession): (Boolean) -> Unit {
    val quick = app.quick
    var over by remember { mutableStateOf<Pair<List<Uri>, Boolean>?>(null) }
    var requested by rememberSaveable { mutableStateOf<Long?>(null) }
    val room by remember(quick) { derivedStateOf { MediaImport.MAX_ATTACHMENTS - quick.draft.attachments.size } }
    fun copy(uris: List<Uri>, image: Boolean, skipped: Int = 0) {
        if (session.importing || quick.busy || quick.draft.generation != session.generation) return
        session.importing = true
        session.message = ""
        app.scope.launch {
            try {
                val (added, failures) = withContext(Dispatchers.IO) {
                    val added = mutableListOf<DraftAttachment>()
                    val failures = mutableListOf<String>()
                    uris.forEach { uri ->
                        runCatching { MediaImport.importUri(app.context, app.store, uri, forceImage = image) }
                            .onSuccess { added += it }.onFailure { failures += it.message ?: "文件读不出来" }
                    }
                    added to failures
                }
                if (added.isNotEmpty() && !session.edit(quick) { it.copy(attachments = it.attachments + added) }) {
                    withContext(Dispatchers.IO) { added.forEach { app.store.attachment(it.id).delete() } }
                    app.warn("草稿已经换过了，请重选附件")
                    return@launch
                }
                val missed = skipped + failures.size
                if (missed > 0) session.message = buildString {
                    append("已加 ${added.size} 件，跳过 $missed 件。")
                    failures.firstOrNull()?.let { append("$it。可以重选。") }
                }
            } finally {
                session.importing = false
            }
        }
    }
    fun take(selected: List<Uri>, image: Boolean) {
        val generation = requested
        requested = null
        if (selected.isEmpty() || generation != session.generation || generation != quick.draft.generation) return
        if (room <= 0) session.message = "一页最多放 ${MediaImport.MAX_ATTACHMENTS} 件附件"
        else if (selected.size > room) over = selected to image
        else copy(selected, image)
    }
    // 照片选择器也接收超额结果，再由页面交代可用名额。
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { take(it, true) }
    val files = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { take(it, false) }
    over?.let { (selected, image) ->
        Paper(close = { over = null }) {
            Say("选了 ${selected.size} 件，还能加 ${room.coerceAtLeast(0)} 件", 22f, strong = true)
            ActRow {
                if (room > 0) Act("只加前 $room 件") {
                    over = null
                    copy(selected.take(room), image, selected.size - room)
                }
                Quiet("重新选择") {
                    over = null
                    requested = session.generation
                    if (image) photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                    else files.launch(arrayOf("*/*"))
                }
            }
        }
    }
    return { image ->
        if (!session.importing && !session.leaving && !quick.busy) {
            requested = session.generation
            if (image) photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
            else files.launch(arrayOf("*/*"))
        }
    }
}

/** 它是什么：山上一个词，点开换。[auto] 为真时显示「自动」，下拉菜单多「自动」一项用于恢复自动判断。 */
@Composable
internal fun KindPicker(kind: Kind, pick: (Kind) -> Unit, ink: Color = tones.onNear,
                        modifier: Modifier = Modifier, compact: Boolean = false,
                        auto: Boolean = false, pickAuto: (() -> Unit)? = null) {
    val c = tones
    var open by remember { mutableStateOf(false) }
    val shown = if (auto) "自动" else kindWord(kind)
    Box(modifier) {
        Row(Modifier.clip(RoundedCornerShape(12.dp)).clickable(role = Role.Button, onClickLabel = "换个类型") { open = true }
            .heightIn(min = 48.dp).widthIn(min = 48.dp).padding(horizontal = if (compact) 2.dp else 6.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Say(shown, 15f, Modifier.weight(1f, fill = false), color = ink, strong = true, lines = 1)
            Icon(painterResource(R.drawable.shiye_down), null, Modifier.padding(start = if (compact) 2.dp else 4.dp).size(if (compact) 12.dp else 14.dp), tint = ink)
        }
        DropdownMenu(open, { open = false }, containerColor = c.skyTop) {
            if (pickAuto != null) {
                DropdownMenuItem({ Say("自动", 15f, strong = auto, color = if (auto) c.rust else c.ink) }, { open = false; pickAuto() })
            }
            Kind.entries.forEach { item ->
                val isSelected = !auto && item == kind
                DropdownMenuItem({ Say(kindWord(item), 15f, strong = isSelected, color = if (isSelected) c.rust else c.ink) }, { open = false; pick(item) })
            }
        }
    }
}

internal fun kindWord(kind: Kind): String = when (kind) {
    Kind.article -> "阅读"
    Kind.idea -> "想法"
    Kind.task -> "待办"
    Kind.note -> "笔记"
}

/** 选照片或文件并复制进本机。返回的函数传 true 选照片，传 false 选文件。 */
@Composable
internal fun rememberAttach(app: AppState, used: Int, add: (List<DraftAttachment>) -> Unit): (Boolean) -> Unit {
    val scope = rememberCoroutineScope()
    val current by rememberUpdatedState(add)
    val room by rememberUpdatedState((MediaImport.MAX_ATTACHMENTS - used).coerceAtLeast(0))
    fun take(uris: List<Uri>, image: Boolean) {
        if (uris.isEmpty()) return
        if (room == 0) { app.warn("一页最多放 ${MediaImport.MAX_ATTACHMENTS} 个附件。"); return }
        scope.launch {
            val added = mutableListOf<DraftAttachment>()
            var problem = ""
            withContext(Dispatchers.IO) {
                uris.take(room).forEach { uri ->
                    runCatching { MediaImport.importUri(app.context, app.store, uri, forceImage = image) }
                        .onSuccess { added.add(it) }.onFailure { problem = it.message ?: "这个文件读不出来。" }
                }
            }
            if (added.isNotEmpty()) current(added)
            if (problem.isNotBlank()) app.warn(problem)
        }
    }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(MediaImport.MAX_ATTACHMENTS)) { take(it, true) }
    val files = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { take(it, false) }
    return { image ->
        if (image) photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) else files.launch(arrayOf("*/*"))
    }
}
