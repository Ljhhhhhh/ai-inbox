package app.shiye.mobile

import android.content.Intent
import android.content.ComponentName
import android.content.Context
import androidx.compose.animation.*
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material.icons.outlined.Star
import androidx.compose.ui.platform.LocalView
import android.view.HapticFeedbackConstants
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.time.ZonedDateTime
import java.time.ZoneId

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun DetailPage(store: Store, network: Network, voice: Voice, record: JSONObject, queue: List<Pending>, revision: Long,
                        show: (String) -> Unit, go: (String) -> Unit, back: () -> Unit, sync: () -> Unit,
                        badge: SyncBadge, archive: (String) -> Unit, scheduled: (String) -> Unit,
                        canMarkRead: Boolean, suppressMarkRead: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val colors = ShiyePalette
    val id = record.str("id")
    val kind = Kind.from(record.str("type"))
    val marks = remember(record) { record.assessmentMarks() }
    val highlights = remember(record) { record.readingHighlights(3) }
    val judgment = remember(id) { BringIntoViewRequester() }
    var summaryVisible by remember(id) { mutableStateOf(false) }
    var highlightsVisible by remember(id) { mutableStateOf(false) }
    val autoRead = canMarkRead && record.unread() && (summaryVisible || (highlights.isNotEmpty() && highlightsVisible))
    LaunchedEffect(id, autoRead) {
        if (autoRead) {
            delay(1000L)
            if (store.record(id)?.unread() == true && store.setItemFlag(id, ItemFlag.Read, true)) sync()
        }
    }
    val pending = queue.filter { it.target == id }
    val conflict = remember(id, revision) { store.conflict(id) }
    val audio = record.str("audio_id")
    var playing by remember(id) { mutableStateOf(false) }
    var loadingAudio by remember(id) { mutableStateOf(false) }
    var edit by rememberSaveable(id) { mutableStateOf(false) }
    var menuOpen by remember(id) { mutableStateOf(false) }
    var poster by rememberSaveable(id) { mutableStateOf(false) }
    if (poster) PosterDialog(record, show) { poster = false }
    var draftTitle by rememberSaveable(id) { mutableStateOf(record.str("title")) }
    var draftType by rememberSaveable(id) { mutableStateOf(kind.name) }
    val transcript = record.str("transcript")
    val recordText = if (record.has("body_text")) record.str("body_text") else record.str("original_text")
    var draftBody by rememberSaveable(id) { mutableStateOf(recordText) }
    var draftNote by rememberSaveable(id) { mutableStateOf(record.str("note")) }
    var deletePrompt by rememberSaveable(id) { mutableStateOf(false) }
    var repair by rememberSaveable(id) { mutableStateOf(false) }
    var repairText by rememberSaveable(id) { mutableStateOf("") }
    var repairTitle by rememberSaveable(id) { mutableStateOf("") }
    var repairNote by rememberSaveable(id) { mutableStateOf("") }
    val isTask = kind == Kind.task
    val taskState = record.str("reminder_state")
    val taskDone = taskState in listOf("completed", "cancelled")
    val taskZone = (if (taskState == "proposed") record.str("proposed_timezone") else "")
        .ifBlank { record.str("timezone").ifBlank { ZoneId.systemDefault().id } }
    var picking by rememberSaveable(id) { mutableStateOf(false) }
    var cancelPrompt by rememberSaveable(id) { mutableStateOf(false) }
    val view = LocalView.current
    fun updateTask(action: String, time: String = "") {
        runCatching { Reminders.update(context, record, action, time, taskZone) }
            .onSuccess {
                if (action == "completed") view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                if (action == "confirmed" || action == "rescheduled") scheduled(time)
            }
            .onFailure { show(it.message ?: "无法保存提醒。") }
    }
    // 归档后回到上一页，提示条上可以撤销。
    fun toggleArchive() {
        if (record.optBoolean("archived")) {
            store.save(record.copy().put("archived", false))
            sync()
            show("已恢复到收件箱。")
        } else {
            archive(id)
            back()
        }
    }
    fun delete() {
        network.queue("DELETE", "/items/$id?remove_external_copies=false", null, id, "delete",
            record.copy().put("deleted_at", now()))
        Reminders.refresh(context); sync(); deletePrompt = false; go("inbox")
    }
    val rejectedCreate = pending.firstOrNull { it.kind in listOf("create", "duplicate") &&
        store.get("pending_error:${it.id}") in listOf("validation_error", "unsupported_null_character") }
    DisposableEffect(id) { onDispose { voice.closePlayback() } }

    fun toggleEdit() {
        draftTitle = record.str("title")
        draftType = kind.name
        draftBody = recordText
        draftNote = record.str("note")
        edit = !edit
    }

    Column(Modifier.fillMaxSize().background(colors.paper)) {
        Column(Modifier.background(colors.paper).statusBarsPadding()) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                IconButton(back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回", tint = colors.pine) }
                Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(kind.label, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
                    SyncChip(badge) { go("sync") }
                }
                if (edit) TextButton(onClick = ::toggleEdit) { Text("取消编辑", color = colors.pine) }
                Box {
                    IconButton({ menuOpen = true }) {
                        Icon(Icons.Outlined.MoreVert, "更多操作", tint = colors.pine)
                    }
                    DropdownMenu(
                        expanded = menuOpen,
                        onDismissRequest = { menuOpen = false },
                        containerColor = colors.elevated,
                        shape = RoundedCornerShape(14.dp)
                    ) {
                        @Composable
                        fun item(label: String, icon: @Composable () -> Unit, danger: Boolean = false, action: () -> Unit) =
                            DropdownMenuItem(
                                leadingIcon = icon,
                                text = { Text(label, color = if (danger) colors.rust else colors.ink) },
                                onClick = { menuOpen = false; action() }
                            )
                        item(if (edit) "取消编辑" else "编辑",
                            { Icon(Icons.Outlined.Edit, null, Modifier.size(18.dp), tint = colors.ink) }) { toggleEdit() }
                        if (record.shareable()) {
                            item("分享海报",
                                { Icon(Icons.Outlined.Share, null, Modifier.size(18.dp), tint = colors.ink) }) { poster = true }
                            item("分享文字",
                                { Icon(Icons.Outlined.Share, null, Modifier.size(18.dp), tint = colors.ink) }) {
                                if (!shareOut(context, record)) show("无法打开分享面板。")
                            }
                        }
                        val bookmarked = record.optBoolean("bookmarked")
                        item(if (bookmarked) "取消书签" else "加书签",
                            { Icon(painterResource(if (bookmarked) R.drawable.shiye_bookmark_filled else R.drawable.shiye_bookmark),
                                null, Modifier.size(18.dp), tint = colors.ink) }) {
                            if (store.setItemFlag(id, ItemFlag.Bookmark, !bookmarked)) sync()
                        }
                        if (record.canMarkReading()) {
                            item("标为未读",
                                { Box(Modifier.size(7.dp).clip(RoundedCornerShape(50)).background(colors.pine)) }) {
                                suppressMarkRead()
                                if (store.setItemFlag(id, ItemFlag.Read, false)) sync()
                            }
                        }
                        item("精选到知识库",
                            { Icon(Icons.Outlined.Star, null, Modifier.size(18.dp), tint = colors.ink) }) {
                            go("memory:$id")
                        }
                        item(if (record.optBoolean("archived")) "恢复到收件箱" else "归档",
                            { Icon(painterResource(R.drawable.shiye_archive), null, Modifier.size(18.dp), tint = colors.ink) }) {
                            toggleArchive()
                        }
                        HorizontalDivider(Modifier.padding(vertical = 4.dp), thickness = 0.5.dp, color = colors.rule)
                        if (isTask && !taskDone) item("取消事项",
                            { Icon(Icons.Outlined.Close, null, Modifier.size(18.dp), tint = colors.rust) }, danger = true) {
                            cancelPrompt = true
                        }
                        item("删除",
                            { Icon(Icons.Outlined.Delete, null, Modifier.size(18.dp), tint = colors.rust) }, danger = true) {
                            deletePrompt = true
                        }
                    }
                }
            }
            Line()
        }

        Column(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(top = 18.dp, bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            val typed = record.str("original_text").isNotBlank() && recordText != record.str("original_text")
            if (isTask) {
                TaskMasthead(record, recordText, showBody = audio.isBlank() || recordText != transcript)
            } else {
                // 标题只是正文开头时，直接按正文排版，不重复显示。
                val short = kind != Kind.article && repeats(record.str("title"), recordText)
                if (!short) Title(record.str("title"), big = false)
                if (highlights.isNotEmpty()) {
                    FlowRow(Modifier.onGloballyPositioned { highlightsVisible = !it.boundsInWindow().isEmpty },
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        highlights.forEach { mark ->
                            ReadingChip(mark.str("level_label"), negative = mark.assessmentTone() < 0)
                        }
                        Text("全部 ${marks.size} 项",
                            Modifier.clickable(role = Role.Button) { scope.launch { judgment.bringIntoView() } }
                                .heightIn(min = 36.dp).wrapContentHeight().padding(horizontal = 8.dp),
                            color = colors.quiet, fontSize = 13.sp)
                    }
                }
                KindMeta(record)
                if (short) Text(recordText.trim(), fontSize = 17.sp, lineHeight = 28.sp, color = colors.ink)
                else if (kind != Kind.article && recordText.isNotBlank() && (audio.isBlank() || recordText != transcript)) {
                    Text(recordText, style = MaterialTheme.typography.bodyLarge)
                }
            }
            if (kind != Kind.article && typed) {
                Meta("原始输入")
                Text(record.str("original_text"))
            }
        val preserved = record.str("local_original_text")
        if (record.str("input_warning").isNotBlank()) Meta(record.str("input_warning"), true)
        if (preserved.isNotBlank()) {
            var seeOriginal by rememberSaveable(id) { mutableStateOf(false) }
            Secondary(if (seeOriginal) "收起本机原始输入" else "查看本机原始输入") { seeOriginal = !seeOriginal }
            Reveal(seeOriginal) {
                Meta("用 ␀ 标示原始空字符。")
                Text(preserved.replace('\u0000', '␀'))
            }
        }
        val itemAttachments = record.objects("attachments").filter { it.str("kind") != "audio" }
        if (itemAttachments.isNotEmpty()) {
            AttachmentsGallery(itemAttachments, store, network, show)
        }
        if (audio.isNotBlank()) {
            val durationLabel = record.optLong("voice_duration").takeIf { it > 0L }?.let { " · ${formatVoiceDuration(it)}" }.orEmpty()
            Actions {
                Secondary(if (playing) "停止回听" else "回听录音$durationLabel", !loadingAudio) {
                    if (playing) { voice.closePlayback(); playing = false }
                    else scope.launch {
                        loadingAudio = true
                        runCatching {
                            val local = store.audio(audio)
                            val file = if (local.isFile) local else network.downloadAudio(audio)
                            voice.play(file) { playing = false }
                            playing = true
                        }.onFailure { show(it.message ?: "录音无法回听。") }
                        loadingAudio = false
                    }
                }
                if (record.str("transcript_state") in listOf("failed", "unavailable")) {
                    Secondary("重试转写") {
                        network.queue("POST", "/items/$id/reprocess", json("stage" to "transcribe"), id, "processing")
                        sync()
                    }
                }
            }
            if (record.str("transcript_error").isNotBlank()) Meta(record.str("transcript_error"), true)
            else if (transcript.isBlank()) Meta(
                when {
                    !network.paired -> "已存本机。可以先补充文字，连接后可转写。"
                    record.str("transcript_state") in listOf("queued", "running") -> "正在云端转写，完成后会自动填入文字…"
                    else -> "上传完成后由云端自动转写，也可以手动补充文字。"
                }
            )
            else {
                Panel {
                    Section("转写结果")
                    Text(transcript)
                    if (record.str("body_text") != transcript && record.str("body_text").isNotBlank()) {
                        Meta("记录文字和机器转写分别保留。")
                    }
                    Secondary("核对转写", !edit) {
                        draftTitle = record.str("title")
                        draftType = kind.name
                        draftBody = transcript
                        draftNote = record.str("note")
                        edit = true
                    }
                }
            }
        }
        // 正常的待传只在标题旁显示小状态；失败或离线改期时才展开说明。
        val failure = pending.firstOrNull { it.error.isNotBlank() }?.error
        val reminderPending = pending.any { it.kind == "reminder" }
        if (failure != null || rejectedCreate != null || (badge == SyncBadge.Offline && reminderPending)) Panel(true) {
            WarningText("这次修改还没传上去", style = MaterialTheme.typography.titleMedium)
            Meta(failure ?: "内容已存在本机，联网后会自动重试。")
            if (reminderPending) Meta("改期尚未跨端生效，旧安排仍可能在其他设备响起。", true)
            if (rejectedCreate != null) Secondary("修正同步稿") {
                val body = rejectedCreate.payload.optJSONObject("body")
                repairText = (body?.str("text") ?: record.str("original_text")).replace('\u0000', '�')
                repairTitle = (body?.str("title") ?: record.str("title")).replace('\u0000', '�')
                repairNote = (body?.str("note") ?: record.str("note")).replace('\u0000', '�')
                repair = true
            }
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                TextButton({ scope.launch { network.sync(manual = true) } }) { Text("立即重试") }
                TextButton({ go("sync") }) { Text("查看待传内容", color = colors.quiet) }
            }
        }
        Reveal(repair) {
            Section("修正同步稿")
            Meta("在同步稿中用 � 标示被替换的空字符。本机保留原始输入。")
            Field(repairTitle, { repairTitle = it }, "标题")
            Field(repairText, { repairText = it }, "同步正文", 4)
            Field(repairNote, { repairNote = it }, "同步备注", 2)
            Actions {
                Secondary("取消") { repair = false }
                Secondary("保存同步稿", !listOf(repairTitle, repairText, repairNote).any(::containsNullCharacter)) {
                    runCatching { store.repairCreate(id, rejectedCreate?.id.orEmpty(), repairText, repairTitle, repairNote) }
                        .onSuccess { repair = false; sync() }
                        .onFailure { show(it.message ?: "未能保存同步稿。") }
                }
            }
        }
        if (conflict != null) {
            if (conflict.str("conflict_kind") == "reminder") {
                val serverState = record.str("reminder_state")
                val serverLabel = when {
                    record.str("type") != Kind.task.name -> "已改为${Kind.from(record.str("type")).label}（不再是待办）"
                    serverState == "completed" -> "已完成"
                    serverState == "cancelled" -> "已取消事项"
                    serverState == "unscheduled" -> "已取消提醒"
                    serverState == "scheduled" && record.str("remind_at").isNotBlank() ->
                        "已改期至 " + displayTime(record.str("remind_at"), record.str("timezone"))
                    else -> "无提醒"
                }
                val draftAction = conflict.str("draft_action")
                val draftLabel = when (draftAction) {
                    "rescheduled" -> "改期至 " + displayTime(conflict.str("draft_remind_at"), conflict.str("draft_timezone"))
                    "unscheduled" -> "取消提醒"
                    "completed" -> "标为完成"
                    "cancelled" -> "取消事项"
                    else -> "修改提醒"
                }
                val needsReopen = draftAction == "rescheduled" && serverState in listOf("completed", "cancelled")
                ReminderConflictCard(
                    draftLabel, serverLabel, conflict.str("message"),
                    serverChoice = { store.resolveConflict(id, false); Reminders.refresh(context); sync() },
                    localLabel = if (needsReopen) "重新打开并采用本机修改" else "采用本机修改",
                    localChoice = { store.resolveConflict(id, true); Reminders.refresh(context); sync() }
                )
            } else {
                Panel(true) {
                    Section("另一台设备修改了这条记录")
                    Meta("当前设备 · " + record.str("title"))
                    Meta("服务器 · " + conflict.str("title"))
                    for ((key, label) in listOf("body_text" to "正文", "note" to "笔记")) {
                        if (record.str(key) != conflict.str(key)) {
                            Meta("本机$label")
                            Text(record.str(key).ifBlank { "空白" })
                            Meta("服务器$label")
                            Text(conflict.str(key).ifBlank { "空白" })
                        }
                    }
                    if (record.active() || conflict.active()) {
                        Meta("当前设备 · " + displayTime(record.str("remind_at"), record.str("timezone")))
                        Meta("服务器 · " + displayTime(conflict.str("remind_at"), conflict.str("timezone")))
                    }
                    Actions {
                        Secondary("采用服务器版本") { store.resolveConflict(id, false); Reminders.refresh(context); sync() }
                        Secondary("保留本机修改") { store.resolveConflict(id, true); Reminders.refresh(context); sync() }
                    }
                }
            }
        }
        val analyses = remember(id, revision) {
            store.readPrefix("message:$id:").filter {
                it.str("role") == "assistant" && it.str("skill_id") in listOf("think", "value_feasibility")
            }
        }
        val latestAnalysis = analyses.maxByOrNull { it.optLong("seq") }
        when (kind) {
            Kind.article -> {
                ReadingCard(record, marks, judgment, show, go, network, sync,
                    retryQueued = pending.any { it.kind == "processing" && it.error.isBlank() }) { summaryVisible = it }
                // 服务端在提炼成功后才写入思考；提炼期间的进度由上面的卡片说明。
                if (latestAnalysis != null) ThoughtPanel(latestAnalysis, analyses.size, "提炼已完成，正在思考。")
            }
            Kind.task -> {
                val now = rememberNow()
                val planPending = pending.any { it.kind in listOf("reminder", "task") && store.get("pending_error:${it.id}").isBlank() }
                val card = reminderCardModel(
                    record, now, Reminders.canNotify(context), remember(id, revision) { store.get("alarm:$id") },
                    record.str("setup_state").takeUnless { planPending }.orEmpty(),
                    remember(id, revision) { store.delivered(id, Reminders.revision(record)) }
                )
                ReminderCardView(card) { go("settings") }
                ReminderTimeline(record)
            }
            Kind.idea, Kind.note -> {
                val thinking = record.str("processing_mode") == "think" || record.str("capture_mode") == "think"
                if (thinking || latestAnalysis != null) ThoughtPanel(latestAnalysis, analyses.size,
                    record.str("processing_error").ifBlank {
                        if (network.paired) "已保留原始想法，等待分析结果。" else "已存本机，连接后可思考。"
                    })
            }
        }
        if (record.str("note").isNotBlank() && !edit) {
            Section("我的笔记")
            Text(record.str("note"))
        }
        record.objects("local_capture_notes").forEach { note ->
            Meta("本机原始附言 · ␀ 表示原始空字符")
            Text(note.str("text").replace('\u0000', '␀'))
        }
        record.objects("capture_notes").forEach { note ->
            Meta("再次收录 · " + displayTime(note.str("captured_at")))
            Text(note.str("text"))
        }
        Reveal(edit) {
            Field(draftTitle, { draftTitle = it }, "标题")
            Field(draftBody, { draftBody = it }, "记录文字", 3)
            Field(draftNote, { draftNote = it }, "我的笔记", 2)
            Section("记录类型")
            Actions {
                Kind.entries.forEach { option ->
                    FilterChip(selected = draftType == option.name, onClick = { draftType = option.name },
                        label = { Text(option.label) })
                }
            }
            if (record.active() && draftType != Kind.task.name) Meta("修改类型会撤销这条待办的提醒。", true)
            Primary("保存修改", draftTitle.isNotBlank()) {
                if (listOf(draftTitle, draftBody, draftNote).any(::containsNullCharacter)) {
                    show("输入含 U+0000。请修正后再保存，编辑内容仍保留。")
                } else {
                    val updated = record.copy().put("title", draftTitle.trim()).put("body_text", draftBody).put("note", draftNote)
                    if (draftType != kind.name) {
                        val zone = runCatching { ZoneId.of(record.str("timezone")) }.getOrDefault(ZoneId.systemDefault())
                        val captured = epoch(record.captureTime())?.let { java.time.Instant.ofEpochMilli(it).atZone(zone) }
                            ?: ZonedDateTime.now(zone)
                        val proposal = Capture.suggested(draftBody, captured).takeIf { draftType == Kind.task.name }
                        updated.put("type", draftType).put("type_source", "user")
                            .put("reminder_state", if (proposal == null) "unscheduled" else "proposed")
                            .put("proposed_at", proposal?.toInstant()?.toString()).put("remind_at", "")
                    }
                    store.save(updated)
                    Reminders.refresh(context)
                    sync(); edit = false
                }
            }
        }
        }
    if (!isTask && !edit) {
        if (kind == Kind.article) DetailBar(primary = "继续追问" to { go("conversation:$id") })
        else {
            val asked = remember(id, revision) {
                store.readPrefix("message:$id:").filter { it.str("role") == "assistant" }
                    .maxByOrNull { it.optLong("seq") }?.str("text").orEmpty().let { '？' in it || '?' in it }
            }
            DetailBar(primary = (if (asked) "回答这个问题" else "继续聊") to { go("conversation:$id") }) {
                Text("换个聊法", Modifier.fillMaxWidth(), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = colors.quiet)
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Pill("追问澄清", R.drawable.shiye_sparkle) {
                        startSkill(store, network, record, "grill_me"); sync(); go("conversation:$id")
                    }
                    Pill("价值与可行性", R.drawable.shiye_idea) {
                        startSkill(store, network, record, "value_feasibility"); sync(); go("conversation:$id")
                    }
                }
            }
        }
    }
    if (isTask && !edit) {
        val suggested = record.str("proposed_at")
        val now = rememberNow()
        val complete = TodoChoice("标为完成") { updateTask("completed") }
        val choose: () -> Unit = { picking = true }
        when {
            taskDone -> TodoActionBar(null, emptyList(), null,
                soft = TodoChoice(if (record.optBoolean("archived")) "恢复到收件箱" else "归档记录") { toggleArchive() })
            taskState == "proposed" && suggested.isNotBlank() -> TodoActionBar(
                TodoChoice("确认时间", (epoch(suggested) ?: 0L) > now.toEpochMilli()) { updateTask("confirmed", suggested) },
                listOf(TodoChoice("换个时间", action = choose), complete),
                TodoChoice("暂不设置，放入回顾") { updateTask("unscheduled") })
            taskState == "scheduled" -> TodoActionBar(
                complete,
                listOf(TodoChoice("一小时后再提醒") {
                    updateTask("rescheduled", ZonedDateTime.now().plusHours(1).toInstant().toString())
                }, TodoChoice("换个时间", action = choose)),
                TodoChoice("取消提醒") { updateTask("unscheduled") })
            else -> TodoActionBar(TodoChoice("补时间", action = choose), listOf(complete), null)
        }
    }
    }
    if (picking) TimeSheet(
        taskZone, if (taskState == "proposed") record.str("proposed_at") else record.str("remind_at"),
        confirm = { picking = false; updateTask(if (taskState == "scheduled") "rescheduled" else "confirmed", it) },
        dismiss = { picking = false },
        clear = if (taskState == "scheduled") ({ picking = false; updateTask("unscheduled") }) else null
    )
    if (cancelPrompt) AlertDialog(onDismissRequest = { cancelPrompt = false },
        title = { Text("取消事项？") }, text = { Text("取消后停止提醒，原话和变更记录会保留。") },
        confirmButton = { TextButton({ updateTask("cancelled"); cancelPrompt = false }) { Text("确认取消") } },
        dismissButton = { TextButton({ cancelPrompt = false }) { Text("返回") } })
    if (deletePrompt) AlertDialog(
        onDismissRequest = { deletePrompt = false }, title = { Text("删除这条记录？") },
        text = {
            Text("记录将从收件箱、通知与搜索中移除，应用里无法找回。已写入知识库的副本仍会保留。" +
                if (record.optBoolean("archived")) "" else "只是暂时不想看到的话，可以归档。")
        },
        confirmButton = {
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp),
                horizontalAlignment = Alignment.CenterHorizontally) {
                Button(::delete, Modifier.fillMaxWidth().heightIn(min = 46.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = colors.rust, contentColor = colors.paper)) {
                    Text("删除")
                }
                if (!record.optBoolean("archived")) OutlinedButton({ deletePrompt = false; toggleArchive() },
                    Modifier.fillMaxWidth().heightIn(min = 46.dp), border = BorderStroke(1.dp, colors.rule)) { Text("改为归档") }
                TextButton({ deletePrompt = false }) { Text("取消", color = colors.quiet) }
            }
        }
    )
}

/** 详情页类型与来源的一行小字。 */
@Composable
private fun KindMeta(record: JSONObject) {
    val colors = ShiyePalette
    val kind = Kind.from(record.str("type"))
    val last = record.str("category").takeIf { kind == Kind.article && it.isNotBlank() }
        ?: instantOf(record.captureTime())?.let { TodoTime.headline(it, rememberNow(), ZoneId.systemDefault()) }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
        Icon(painterResource(kind.icon), null, Modifier.size(14.dp), tint = kind.tint(colors))
        Text(listOfNotNull(kind.label, Capture.sourceLabel(record.str("source_type")), last).joinToString(" · "),
            fontSize = 12.sp, color = colors.quiet)
    }
}

/** 阅读、想法、笔记的底部操作区：一个主按钮，上面可放次要入口。 */
@Composable
private fun DetailBar(primary: Pair<String, () -> Unit>, extra: @Composable ColumnScope.() -> Unit = {}) {
    Column(
        Modifier.fillMaxWidth().background(ShiyePalette.paper).navigationBarsPadding()
            .padding(start = 20.dp, end = 20.dp, top = 10.dp, bottom = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        extra()
        Button(primary.second, Modifier.fillMaxWidth().heightIn(min = 50.dp)) { Text(primary.first, fontSize = 15.sp) }
    }
}

internal fun readingRetryStage(record: JSONObject, legacyAnalysis: Boolean = false): String? {
    val hasSnapshot = record.str("snapshot_id").isNotBlank()
    val stopped = record.str("processing_state") in listOf("failed", "cancelled") ||
        record.str("extraction_state") == "failed"
    return when {
        hasSnapshot && (stopped || legacyAnalysis) -> "analyze"
        record.str("source_url").isNotBlank() &&
            (stopped || (!hasSnapshot && record.objects("paragraphs").isEmpty())) -> "extract"
        else -> null
    }
}

/** 主动思考或价值判断的最新一条；还没有结果时显示 [waiting]。 */
@Composable
private fun ThoughtPanel(latest: JSONObject?, count: Int, waiting: String) {
    val colors = ShiyePalette
    Panel(latest?.str("status") == "failed") {
        Text(if (count > 1) "拾页的最新想法" else "拾页的第一轮想法",
            fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = colors.pine)
        val answer = latest?.str("text").orEmpty()
        if (answer.isNotBlank()) Text(answer, fontSize = 14.sp, lineHeight = 23.sp, color = colors.ink)
        else Meta(latest?.optJSONObject("error")?.str("message").orEmpty().ifBlank { waiting })
    }
}

@Composable
private fun ReadingCard(record: JSONObject, marks: List<JSONObject>, judgment: BringIntoViewRequester,
                        show: (String) -> Unit, go: (String) -> Unit, network: Network, sync: () -> Unit,
                        retryQueued: Boolean, summaryVisibility: (Boolean) -> Unit) {
    val context = LocalContext.current
    val id = record.str("id")
    val source = record.str("source_url")
    val coverage = record.str("coverage")
    val extractionFailed = record.str("extraction_state") == "failed"
    val failed = extractionFailed || record.str("processing_state") == "failed"
    val cancelled = record.str("processing_state") == "cancelled"
    val ready = record.str("snapshot_id").isNotBlank() || record.objects("paragraphs").isNotEmpty()
    if (source.isNotBlank()) {
        val colors = ShiyePalette
        val shape = RoundedCornerShape(14.dp)
        Row(
            Modifier.fillMaxWidth().clip(shape).border(1.dp, colors.rule, shape)
                .clickable(role = Role.Button) { if (!openLink(context, source)) show("无法打开来源链接。") }
                .heightIn(min = 48.dp).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("打开原文 · " + runCatching { java.net.URI(source).host }.getOrNull().orEmpty().ifBlank { source },
                Modifier.weight(1f), fontSize = 14.sp, color = colors.ink, maxLines = 1,
                overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
            Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(18.dp), tint = colors.quiet)
        }
    }
    when {
        failed -> Panel(true) {
            val hasSnapshot = record.str("snapshot_id").isNotBlank()
            WarningText(if (extractionFailed && !hasSnapshot) "正文提取失败" else "提炼失败",
                style = MaterialTheme.typography.titleMedium)
            val error = if (extractionFailed && !hasSnapshot) {
                record.str("extraction_error")
                    .ifBlank { record.str("extraction_message") }
                    .ifBlank { record.optJSONObject("extraction")?.str("message").orEmpty() }
            } else {
                record.str("processing_error")
            }
            Text(error.ifBlank { if (hasSnapshot) "暂时无法生成内容提炼。" else "暂时读不到正文。" })
        }
        cancelled -> Panel {
            Section("提炼已取消")
            Meta(record.str("processing_error").ifBlank { "可以重新提炼。" })
        }
        record.str("summary").isNotBlank() && coverage != "none" -> {
            if (coverage == "partial") {
                Meta(record.partialCoverageNotice(), true)
            } else {
                val note = record.extractionMessage()
                if (note.isNotBlank()) Meta(note, false)
            }
        }
        ready -> Panel {
            Section(if (coverage == "partial") "部分内容已取得" else "正文已取得")
            val note = if (coverage == "partial") record.partialCoverageNotice() else record.extractionMessage()
            if (note.isNotBlank()) Meta(note, coverage == "partial")
            // 重试期间服务端仍带着上一次的错误，不能说成已经失败。
            val working = record.str("processing_state") in listOf("queued", "running", "retrying")
            Meta(record.str("processing_error").takeIf { it.isNotBlank() && !working } ?: "正在提炼要点与内容判断。")
        }
        else -> Panel {
            Section(if (network.paired) "链接已保留" else "已存本机")
            Meta(record.str("processing_error").ifBlank {
                if (network.paired) "同步后，服务器会尝试取得正文并提炼。" else "连接后可提炼。也可以先补充正文。"
            })
        }
    }
    val summarized = record.str("summary").isNotBlank() && coverage != "none" && !extractionFailed
    if (summarized) {
        val verdict = record.str("verdict")
        if (verdict.isNotBlank()) ReadingChip(verdict)
        Section("内容提炼")
        Text(record.str("summary"),
            Modifier.onGloballyPositioned { summaryVisibility(!it.boundsInWindow().isEmpty) },
            style = MaterialTheme.typography.bodyLarge)
    }
    val points = record.optJSONArray("key_points")?.let { arr -> (0 until arr.length()).map { arr.optString(it) }.filter { it.isNotBlank() } }.orEmpty()
    if (summarized && points.isNotEmpty()) {
        Section("要点")
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            points.forEachIndexed { index, point ->
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("%02d".format(index + 1), color = ShiyePalette.pine, fontFamily = FontFamily.Serif, fontSize = 15.sp)
                    Text(point, Modifier.weight(1f), fontSize = 15.sp, lineHeight = 24.sp, color = ShiyePalette.ink)
                }
            }
        }
    }
    if (summarized && marks.isNotEmpty()) {
        Column(Modifier.bringIntoViewRequester(judgment), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Section("内容判断")
            CardGroup {
                marks.forEachIndexed { index, mark ->
                    if (index > 0) Line()
                    AssessmentRow(mark)
                }
            }
        }
    }
    val legacyAnalysis = summarized && points.isEmpty() && marks.isEmpty()
    if (legacyAnalysis) {
        Meta("这条是旧版提炼，重新提炼后可得到要点、分类与内容判断。")
    }
    Actions {
        val retryStage = readingRetryStage(record, legacyAnalysis)
        if (network.paired && retryStage != null) {
            val label = if (failed || cancelled || retryStage == "analyze") "重新提炼" else "重试提取"
            Secondary(label, enabled = !retryQueued) {
                network.queue("POST", "/items/$id/reprocess", json("stage" to retryStage), id, "processing")
                sync(); show("已加入处理队列。")
            }
        }
        Secondary("补充正文") { go("manual:$id") }
    }
}

/** 1 正面、0 中性、-1 负面。方向以服务端给的 higher_is_better 为准，旧数据按内置维度推断，未知维度中性。 */
internal fun assessmentTone(dimension: String, level: String, higherIsBetter: Boolean? = null): Int {
    val better = higherIsBetter ?: when (dimension) {
        "knowledge", "credibility" -> true
        "clickbait", "advertorial" -> false
        else -> return 0
    }
    return when (level) {
        "high" -> if (better) 1 else -1
        "low" -> if (better) -1 else 1
        else -> 0
    }
}

@Composable
private fun ReadingChip(text: String, negative: Boolean = false) {
    val colors = ShiyePalette
    val tint = if (negative) colors.rust else colors.pine
    val fill = if (negative) colors.composerSurface else colors.moss
    Text(text, Modifier.clip(RoundedCornerShape(50)).background(fill).padding(horizontal = 10.dp, vertical = 4.dp),
        color = tint, fontSize = 12.sp)
}

/** 一行一个维度：名称在左，圆点和结论在右；点开看判断理由。 */
@Composable
private fun AssessmentRow(mark: JSONObject) {
    val colors = ShiyePalette
    val tone = mark.assessmentTone()
    val accent = when {
        tone == 1 -> colors.green
        tone == -1 -> colors.rust
        mark.str("level") == "medium" -> colors.amber
        else -> colors.quiet
    }
    val reason = mark.str("reason")
    var open by rememberSaveable(mark.str("dimension")) { mutableStateOf(false) }
    Column(
        Modifier.fillMaxWidth().animateContentSize(tween(ExpandMillis))
            .then(if (reason.isBlank()) Modifier else Modifier.clickable(
                role = Role.Button, onClickLabel = if (open) "收起理由" else "查看理由") { open = !open })
            .heightIn(min = 44.dp).padding(vertical = 11.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(mark.str("label"), Modifier.weight(1f), color = colors.quiet, fontSize = 13.sp)
            Box(Modifier.size(7.dp).clip(RoundedCornerShape(50)).background(accent))
            Text(mark.str("level_label"), color = accent, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        }
        if (open && reason.isNotBlank()) Text(reason, color = colors.quiet, fontSize = 12.sp, lineHeight = 18.sp)
    }
}

@Composable
fun SkillChoice(title: String, description: String, action: () -> Unit) {
    val colors = ShiyePalette
    PressScale(Modifier.fillMaxWidth(), action = action) {
        Row(
            Modifier.fillMaxWidth().animateContentSize().heightIn(min = 52.dp).padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Section(title)
                if (description.isNotBlank()) Meta(description)
            }
            Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(18.dp), tint = colors.quiet.copy(alpha = 0.7f))
        }
    }
    Line()
}

private data class SnapOcrChunk(val id: String, val text: String)

private data class SnapImageGroup(
    val id: String,
    val label: String,
    val description: String?,
    val descriptionId: String?,
    val ocrChunks: List<SnapOcrChunk>
) {
    val totalChars: Int get() = ocrChunks.sumOf { it.text.length }
    val collapseByDefault: Boolean get() = totalChars > 160 || ocrChunks.size > 2
    fun hasOcrAnchor(target: String): Boolean = target.isNotBlank() && ocrChunks.any { it.id == target }
}

private sealed class SnapBlock(val key: String) {
    class Heading(val id: String, val text: String, val major: Boolean) : SnapBlock("h-$id")
    class Body(val paragraph: JSONObject, val index: Int) : SnapBlock("b-${paragraph.str("id").ifBlank { "p$index" }}")
    class ImageCard(val group: SnapImageGroup) : SnapBlock("img-${group.id}")
}

@Composable
fun SnapshotPage(store: Store, network: Network, record: JSONObject, location: String, show: (String) -> Unit) {
    val id = record.str("id")
    val snapshotId = location.substringBefore('|').ifBlank { record.str("snapshot_id") }
    val focus = location.substringAfter('|', "")
    var selected by rememberSaveable(id, snapshotId, focus) { mutableStateOf(focus) }
    val scope = rememberCoroutineScope()
    var cachedSnapshot by remember(id, snapshotId) { mutableStateOf(cached(store, "snapshot:$snapshotId")) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    fun load() {
        if (snapshotId.isEmpty() || cachedSnapshot.objects("paragraphs").isNotEmpty()) return
        scope.launch {
            busy = true
            runCatching { network.fetchSnapshot(id, snapshotId) }
                .onSuccess { cachedSnapshot = it; error = "" }
                .onFailure { error = it.message ?: "原文快照暂不可用。" }
            busy = false
        }
    }
    LaunchedEffect(id, snapshotId) { load() }
    val paragraphs = cachedSnapshot.objects("paragraphs").ifEmpty {
        if (snapshotId.isBlank() || record.str("snapshot_id_cached") == snapshotId) record.objects("paragraphs") else emptyList()
    }
    val rawTitle = record.str("title").trim()
    val firstBodyText = paragraphs.firstOrNull { it.str("kind") != "heading" && it.str("text").trim() != "帖文正文" }
        ?.str("text")?.trim().orEmpty()
    val displayTitle = rawTitle.takeIf { it.isNotEmpty() && it != "帖文正文" }
        ?: firstBodyText.lineSequence().firstOrNull()?.let { line ->
            if (line.length <= 60) line
            else Regex("^.{12,58}?[。！？!?]").find(line)?.value ?: (line.take(59).trimEnd() + "…")
        }
        ?: rawTitle
    val normTitle = displayTitle.removeSuffix("…").removeSuffix("...").trim()
    val titleDuplicatedInBody = normTitle.length >= 10 && firstBodyText.replace("\n", " ").startsWith(normTitle)
    val author = record.str("author").trim()
    val sourceMeta = buildList {
        val site = record.str("site_name").trim()
        val label = Capture.sourceLabel(record.str("source_type")).trim()
        if (author.isNotEmpty() && !titleDuplicatedInBody) add(author)
        if (site.isNotEmpty() && !site.equals(label, ignoreCase = true) && !site.equals(author, ignoreCase = true)) add(site)
        if (label.isNotEmpty()) add(label)
    }.joinToString(" · ")

    val blocks = remember(paragraphs, selected) {
        val out = mutableListOf<SnapBlock>()
        var i = 0
        while (i < paragraphs.size) {
            val p = paragraphs[i]
            val pId = p.str("id").ifBlank { "p$i" }
            val kind = p.str("kind")
            val text = p.str("text").trim()
            if (kind == "heading" && i == 0 && text == "帖文正文" && selected != pId) {
                i++
                continue
            }
            if (kind == "heading" && Regex("^图\\s*\\d+$").matches(text)) {
                var desc: String? = null
                var descId: String? = null
                val ocr = mutableListOf<SnapOcrChunk>()
                var j = i + 1
                while (j < paragraphs.size && paragraphs[j].str("kind") != "heading") {
                    val sub = paragraphs[j]
                    val subId = sub.str("id").ifBlank { "p$j" }
                    val subText = sub.str("text").trim()
                    when {
                        subText.startsWith("画面描述：") -> {
                            val split = subText.indexOf("\n图中文字：")
                            if (split >= 0) {
                                desc = subText.substring(5, split).trim().ifEmpty { null }
                                descId = subId
                                val rest = subText.substring(split + 6).trim()
                                if (rest.isNotEmpty()) ocr.add(SnapOcrChunk(subId, rest))
                            } else {
                                desc = subText.removePrefix("画面描述：").trim().ifEmpty { null }
                                descId = subId
                            }
                        }
                        subText.startsWith("图中文字：") -> {
                            val rest = subText.removePrefix("图中文字：").trim()
                            if (rest.isNotEmpty()) ocr.add(SnapOcrChunk(subId, rest))
                        }
                        subText.isNotEmpty() -> ocr.add(SnapOcrChunk(subId, subText))
                    }
                    j++
                }
                out.add(SnapBlock.ImageCard(SnapImageGroup(pId, text, desc, descId, ocr)))
                i = j
                continue
            }
            if (kind == "heading") {
                val major = listOf("配图内容", "引用帖文", "字幕内容", "口播转写", "视频简介").any { text.startsWith(it) }
                out.add(SnapBlock.Heading(pId, text, major))
            } else {
                out.add(SnapBlock.Body(p, i))
            }
            i++
        }
        out
    }

    val scroll = rememberLazyListState()
    val position = blocks.indexOfFirst { block ->
        when (block) {
            is SnapBlock.Heading -> block.id == focus
            is SnapBlock.Body -> block.paragraph.str("id") == focus
            is SnapBlock.ImageCard -> block.group.id == focus || block.group.descriptionId == focus || block.group.hasOcrAnchor(focus)
        }
    }
    LaunchedEffect(position) { if (position >= 0) scroll.scrollToItem(position + 1) }
    LazyColumn(state = scroll, contentPadding = PaddingValues(horizontal = 22.dp, vertical = 20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        item {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                val snapCoverage = cachedSnapshot.str("coverage").ifBlank { record.str("coverage") }
                val snapNote = cachedSnapshot.str("coverage_note").trim()
                    .ifEmpty { record.extractionMessage() }
                    .ifEmpty { if (snapCoverage == "partial") record.str("reading_reason").trim() else "" }
                if (titleDuplicatedInBody) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Box(
                            Modifier.size(34.dp).clip(androidx.compose.foundation.shape.CircleShape).background(ShiyePalette.moss),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                (author.firstOrNull() ?: Capture.sourceLabel(record.str("source_type")).firstOrNull() ?: '拾').uppercase(),
                                fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = ShiyePalette.pine
                            )
                        }
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                author.ifBlank { Capture.sourceLabel(record.str("source_type")) },
                                fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = ShiyePalette.ink
                            )
                            Meta(sourceMeta)
                        }
                    }
                    if (snapCoverage == "partial") {
                        Meta(snapNote.ifBlank { "部分原文快照" }, true)
                    } else if (snapNote.isNotBlank()) {
                        Meta(snapNote, false)
                    }
                    Line()
                } else {
                    Meta(sourceMeta)
                    Title(displayTitle)
                    Meta(
                        when {
                            snapCoverage == "partial" -> snapNote.ifBlank { "部分原文快照" }
                            snapNote.isNotBlank() -> snapNote
                            else -> "原文单独保存"
                        },
                        snapCoverage == "partial"
                    )
                }
                Reveal(busy) { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                if (error.isNotBlank() && paragraphs.isEmpty()) {
                    Meta("本机暂未缓存快照。$error", true)
                    Secondary("重新获取原文") { load() }
                }
                if (focus.isNotBlank() && position < 0 && paragraphs.isNotEmpty()) Meta("这一版快照没有推荐的段落。", true)
            }
        }
        itemsIndexed(blocks, key = { _, b -> b.key }) { blockIndex, block ->
            when (block) {
                is SnapBlock.Heading -> {
                    val highlighted = block.id == selected
                    Column(
                        Modifier.fillMaxWidth()
                            .background(if (highlighted) ShiyePalette.moss else ShiyePalette.paper, RoundedCornerShape(8.dp))
                            .padding(top = if (block.major && blockIndex > 0) 10.dp else 4.dp, bottom = 2.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        if (block.major && blockIndex > 0) Line()
                        Text(
                            block.text,
                            fontSize = if (block.major) 14.sp else 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = ShiyePalette.pine
                        )
                    }
                }
                is SnapBlock.Body -> {
                    val paragraph = block.paragraph
                    val paragraphId = paragraph.str("id")
                    val kind = paragraph.str("kind")
                    val text = paragraph.str("text").trim()
                    val highlighted = paragraphId == selected
                    val background by animateColorAsState(if (highlighted) ShiyePalette.moss else ShiyePalette.paper,
                        tween(FeedbackMillis), label = "paragraph-highlight")
                    Column(
                        Modifier.fillMaxWidth()
                            .background(background, RoundedCornerShape(10.dp))
                            .animateContentSize(tween(ExpandMillis))
                            .clickable(role = Role.Button, onClickLabel = "选择第 ${paragraph.optInt("section_index", block.index + 1)} 段") {
                                selected = paragraphId
                            }
                            .padding(horizontal = if (highlighted) 12.dp else 0.dp, vertical = if (highlighted) 10.dp else 2.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        if (highlighted) {
                            Text("第 ${paragraph.optInt("section_index", block.index + 1)} 段", color = ShiyePalette.pine,
                                style = MaterialTheme.typography.bodySmall)
                        }
                        Text(
                            text,
                            style = TextStyle(
                                fontFamily = if (kind == "code") FontFamily.Monospace else FontFamily.Default,
                                fontSize = if (kind == "code") 14.sp else 16.sp,
                                lineHeight = if (kind == "code") 22.sp else 28.sp,
                                color = if (kind == "quote") ShiyePalette.quiet else ShiyePalette.ink
                            )
                        )
                        if (highlighted && snapshotId.isNotBlank()) TextButton({
                            val latest = store.record(id) ?: record
                            store.save(latest.copy().put("read_paragraph_id", paragraphId))
                            show("已记下阅读位置。")
                        }, Modifier.heightIn(min = 44.dp)) { Text("记下阅读位置") }
                    }
                }
                is SnapBlock.ImageCard -> {
                    val group = block.group
                    var ocrOpen by rememberSaveable(group.id) {
                        mutableStateOf(!group.collapseByDefault || group.hasOcrAnchor(selected))
                    }
                    LaunchedEffect(selected) {
                        if (group.hasOcrAnchor(selected)) ocrOpen = true
                    }
                    Surface(
                        color = ShiyePalette.moss.copy(alpha = 0.55f),
                        shape = RoundedCornerShape(14.dp),
                        border = BorderStroke(0.5.dp, ShiyePalette.rule),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(group.label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = ShiyePalette.pine)
                                if (group.ocrChunks.isNotEmpty()) {
                                    Text("图内文字 · 约 ${group.totalChars} 字", fontSize = 11.sp, color = ShiyePalette.quiet)
                                }
                            }
                            if (!group.description.isNullOrBlank()) {
                                Text(group.description, fontSize = 14.sp, lineHeight = 23.sp, color = ShiyePalette.ink)
                            }
                            if (group.ocrChunks.isNotEmpty()) {
                                Surface(
                                    color = ShiyePalette.paper.copy(alpha = 0.78f),
                                    shape = RoundedCornerShape(10.dp),
                                    border = BorderStroke(0.5.dp, ShiyePalette.rule.copy(alpha = 0.8f)),
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Column(Modifier.fillMaxWidth()) {
                                        if (group.collapseByDefault) {
                                            Row(
                                                Modifier.fillMaxWidth()
                                                    .clickable(role = Role.Button) { ocrOpen = !ocrOpen }
                                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                                horizontalArrangement = Arrangement.SpaceBetween,
                                                verticalAlignment = Alignment.CenterVertically
                                            ) {
                                                Text(
                                                    if (ocrOpen) "收起图中文字" else "展开图中文字（共 ${group.ocrChunks.size} 段 · 约 ${group.totalChars} 字）",
                                                    fontSize = 12.5.sp,
                                                    fontWeight = FontWeight.Medium,
                                                    color = ShiyePalette.pine
                                                )
                                                Icon(
                                                    painterResource(if (ocrOpen) R.drawable.shiye_up else R.drawable.shiye_down),
                                                    null,
                                                    Modifier.size(14.dp),
                                                    tint = ShiyePalette.quiet
                                                )
                                            }
                                        }
                                        if (ocrOpen) {
                                            if (group.collapseByDefault) Line()
                                            Column(
                                                Modifier.fillMaxWidth().padding(12.dp),
                                                verticalArrangement = Arrangement.spacedBy(8.dp)
                                            ) {
                                                group.ocrChunks.forEach { chunk ->
                                                    val chunkHi = chunk.id == selected
                                                    Text(
                                                        chunk.text,
                                                        fontSize = 13.5.sp,
                                                        lineHeight = 22.sp,
                                                        color = ShiyePalette.ink.copy(alpha = 0.92f),
                                                        modifier = Modifier
                                                            .fillMaxWidth()
                                                            .background(
                                                                if (chunkHi) ShiyePalette.moss else androidx.compose.ui.graphics.Color.Transparent,
                                                                RoundedCornerShape(6.dp)
                                                            )
                                                            .padding(if (chunkHi) 6.dp else 0.dp)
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
            }
        }
    }
}

@Composable
fun ManualPage(store: Store, record: JSONObject, show: (String) -> Unit, saved: () -> Unit) {
    var text by rememberSaveable { mutableStateOf("") }
    var partial by rememberSaveable { mutableStateOf(false) }
    ScrollPage {
        Title(record.str("title"))
        Field(text, { text = it }, "粘贴可读正文", 8)
        FilterChip(selected = partial, onClick = { partial = !partial }, label = { Text("只有部分正文") })
        Primary("保存正文并提炼", text.isNotBlank()) {
            val paragraphs = JSONArray()
            text.split(Regex("\\n\\s*\\n")).filter(String::isNotBlank).forEachIndexed { index, paragraph ->
                paragraphs.put(json("id" to "local-${index + 1}", "section_index" to index + 1, "text" to paragraph.trim()))
            }
            val coverage = if (partial) "partial" else "full"
            val local = record.copy().put("paragraphs", paragraphs).put("snapshot_id", "")
                .put("coverage", coverage).put("summary", "").put("verdict", "")
                .put("extraction_message", if (partial) "由你补充的部分正文。" else "")
                .put("extraction_error", "").put("reading_reason", "")
                .put("recommended_sections", JSONArray()).put("extraction_state", "pending").put("processing_state", "queued")
            local.remove("extraction")
            store.action("manual", record.str("id"), json("text" to text.trim(), "coverage" to coverage), local)
            show("原文已存本机。")
            saved()
        }
    }
}

/** 待办的题头：来源与时间、标题；原文与标题不同时接在下面。 */
@Composable
private fun TaskMasthead(record: JSONObject, recordText: String, showBody: Boolean) {
    val colors = ShiyePalette
    val title = record.str("title")
    val zone = ZoneId.systemDefault()
    val created = instantOf(record.captureTime())
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            if (record.done()) Box(contentAlignment = Alignment.Center) {
                Icon(painterResource(R.drawable.shiye_task_done), "已完成待办", Modifier.size(14.dp), tint = colors.quiet)
                Icon(painterResource(R.drawable.shiye_task_check), null, Modifier.size(14.dp), tint = colors.paper)
            } else Icon(painterResource(Kind.task.icon), "待办", Modifier.size(14.dp), tint = colors.quiet)
            Text(
                Capture.sourceLabel(record.str("source_type")) +
                    created?.let { " · " + TodoTime.headline(it, rememberNow(), zone) }.orEmpty(),
                fontSize = 12.sp, color = colors.quiet
            )
        }
        Text(title, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 24.sp, lineHeight = 34.sp,
            color = colors.pine)
        fun plain(value: String) = value.trim().trimEnd('。', '.', '！', '!')
        if (showBody && recordText.isNotBlank() && plain(recordText) != plain(title)) {
            Text(recordText, style = MaterialTheme.typography.bodyLarge, color = colors.ink)
        }
    }
}

/** 系统分享面板里去掉拾页自己，免得同一条又收进来一次。 */
private fun shareOut(context: Context, record: JSONObject): Boolean = runCatching {
    val send = Intent(Intent.ACTION_SEND).setType("text/plain")
        .putExtra(Intent.EXTRA_TEXT, record.shareText())
        .putExtra(Intent.EXTRA_SUBJECT, record.str("title"))
    context.startActivity(Intent.createChooser(send, "分享").putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS,
        arrayOf(ComponentName(context, ShareActivity::class.java))))
}.isSuccess
