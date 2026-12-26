package app.fubiao.mobile.sunset

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import app.fubiao.mobile.*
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

/** 拍照和相册导入共用存储格式，选择期间换掉的草稿不接收旧照片。 */
@Composable
internal fun rememberDraftCamera(app: AppState, session: WriteSession): () -> Unit {
    val quick = app.quick
    return rememberComposerCamera(app, "draft:${session.generation}", canAdd = {
        !session.importing && !session.leaving && !quick.busy && quick.draft.generation == session.generation &&
            quick.draft.attachments.size < MediaImport.MAX_ATTACHMENTS
    }, onImporting = { session.importing = it }, onError = { session.message = it }) { attachment ->
        session.edit(quick) { it.copy(attachments = it.attachments + attachment) }
    }
}
