package app.shiye.mobile

import android.app.DatePickerDialog
import android.app.TimePickerDialog
import android.content.Context
import androidx.compose.animation.*
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Star
import androidx.compose.ui.platform.LocalView
import android.view.HapticFeedbackConstants
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.time.ZonedDateTime
import java.time.ZoneId

@Composable
fun DetailPage(store: Store, network: Network, voice: Voice, record: JSONObject, queue: List<Pending>, revision: Long,
               show: (String) -> Unit, go: (String) -> Unit, back: () -> Unit, sync: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val colors = ShiyePalette
    val id = record.str("id")
    val kind = Kind.from(record.str("type"))
    val pending = queue.filter { it.target == id }
    val conflict = remember(id, revision) { store.conflict(id) }
    val audio = record.str("audio_id")
    var playing by remember(id) { mutableStateOf(false) }
    var loadingAudio by remember(id) { mutableStateOf(false) }
    var edit by rememberSaveable(id) { mutableStateOf(false) }
    var menuOpen by remember(id) { mutableStateOf(false) }
    var draftTitle by rememberSaveable(id) { mutableStateOf(record.str("title")) }
    var draftType by rememberSaveable(id) { mutableStateOf(kind.name) }
    val transcript = record.str("transcript").ifBlank { record.str("local_transcript") }
    val recordText = if (record.has("body_text")) record.str("body_text") else record.str("original_text")
    var draftBody by rememberSaveable(id) { mutableStateOf(recordText) }
    var draftNote by rememberSaveable(id) { mutableStateOf(record.str("note")) }
    var deletePrompt by rememberSaveable(id) { mutableStateOf(false) }
    var repair by rememberSaveable(id) { mutableStateOf(false) }
    var repairText by rememberSaveable(id) { mutableStateOf("") }
    var repairTitle by rememberSaveable(id) { mutableStateOf("") }
    var repairNote by rememberSaveable(id) { mutableStateOf("") }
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
        // 21B: Dedicated clean header with 编辑 + ⋯ overflow menu
        Column(Modifier.background(colors.paper).statusBarsPadding()) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 54.dp).padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                IconButton(back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回", tint = colors.pine) }
                Text(
                    kind.label,
                    Modifier.weight(1f),
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.ink
                )
                TextButton(onClick = ::toggleEdit) {
                    Text(if (edit) "取消" else "编辑", color = colors.pine, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                }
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
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Outlined.Edit, null, Modifier.size(18.dp), tint = colors.ink) },
                            text = { Text(if (edit) "取消编辑" else "编辑正文", color = colors.ink) },
                            onClick = { menuOpen = false; toggleEdit() }
                        )
                        DropdownMenuItem(
                            leadingIcon = { Icon(painterResource(R.drawable.shiye_archive), null, Modifier.size(18.dp), tint = colors.ink) },
                            text = { Text(if (record.optBoolean("archived")) "恢复到收件箱" else "归档记录", color = colors.ink) },
                            onClick = {
                                menuOpen = false
                                val archived = !record.optBoolean("archived")
                                store.save(record.copy().put("archived", archived))
                                sync()
                                show(if (archived) "已归档，可从搜索找到。" else "已恢复到收件箱。")
                            }
                        )
                        DropdownMenuItem(
                            leadingIcon = { Icon(painterResource(R.drawable.shiye_bookmark), null, Modifier.size(18.dp), tint = colors.ink) },
                            text = { Text("精选到知识库", color = colors.ink) },
                            onClick = { menuOpen = false; go("memory:$id") }
                        )
                        HorizontalDivider(Modifier.padding(vertical = 4.dp), thickness = 0.5.dp, color = colors.rule)
                        DropdownMenuItem(
                            leadingIcon = { Icon(Icons.Outlined.Delete, null, Modifier.size(18.dp), tint = colors.rust) },
                            text = { Text("删除记录", color = colors.rust, fontWeight = FontWeight.Medium) },
                            onClick = { menuOpen = false; deletePrompt = true }
                        )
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
                .navigationBarsPadding()
                .padding(horizontal = 20.dp)
                .padding(top = 18.dp, bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            val rawTitle = record.str("title").trim()
            val rawBody = recordText.trim()
            val duplicatedShortText = kind != Kind.article && rawBody.isNotBlank() && (
                rawTitle == rawBody || rawBody.startsWith(rawTitle) || rawTitle.startsWith(rawBody)
            )
            if (duplicatedShortText) {
                Text(
                    rawBody,
                    fontSize = 18.sp,
                    lineHeight = 29.sp,
                    fontWeight = FontWeight.Medium,
                    color = colors.ink
                )
            } else {
                Title(record.str("title"))
                if (kind != Kind.article && recordText.isNotBlank() && (audio.isBlank() || recordText != transcript)) {
                    Text(recordText, style = MaterialTheme.typography.bodyLarge)
                }
            }
            if (kind != Kind.article && record.str("original_text").isNotBlank() && recordText != record.str("original_text")) {
                Meta("原始输入")
                Text(record.str("original_text"))
            }

            // Compact type badge + source & time metadata
            val tint = kind.tint(colors)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Surface(color = tint.copy(alpha = 0.12f), shape = RoundedCornerShape(6.dp)) {
                    Row(
                        Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Icon(painterResource(kind.icon), null, Modifier.size(12.dp), tint = tint)
                        Text(kind.label, fontSize = 11.sp, fontWeight = FontWeight.Medium, color = tint)
                    }
                }
                Meta(Capture.sourceLabel(record.str("source_type")) + " · " + displayTime(record.str("created_at")))
            }
            HorizontalDivider(thickness = 0.5.dp, color = colors.rule.copy(alpha = 0.7f))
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
            Actions {
                Secondary(if (playing) "停止回听" else "回听录音", !loadingAudio) {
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
            else if (transcript.isBlank()) Meta("核对录音后可补充文字。配对并完成上传后，服务器可转写。")
            else {
                Panel {
                    Section(if (record.str("transcript").isNotBlank()) "转写结果" else "本机转写")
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
        if (pending.isNotEmpty()) Panel(pending.any { it.error.isNotBlank() }) {
            Section("已存本机")
            Meta(pending.firstOrNull { it.error.isNotBlank() }?.error ?: "待同步，其他设备暂时看不到这些修改。")
            if (pending.any { it.kind == "reminder" }) Meta("改期尚未跨端生效，旧安排仍可能在其他设备响起。", true)
            if (rejectedCreate != null) Secondary("修正同步稿") {
                val body = rejectedCreate.payload.optJSONObject("body")
                repairText = (body?.str("text") ?: record.str("original_text")).replace('\u0000', '�')
                repairTitle = (body?.str("title") ?: record.str("title")).replace('\u0000', '�')
                repairNote = (body?.str("note") ?: record.str("note")).replace('\u0000', '�')
                repair = true
            }
            TextButton({ go("sync") }, Modifier.heightIn(min = 48.dp)) { Text("查看待传队列") }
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
        if (conflict != null) Panel(true) {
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
                Section("提醒冲突（已按服务器状态更新闹钟）")
                Meta("本机离线草稿 · $draftLabel")
                Meta("服务器当前状态 · $serverLabel")
                if (conflict.str("message").isNotBlank()) Meta(conflict.str("message"))
                Actions {
                    Secondary("采用服务器版本") { store.resolveConflict(id, false); Reminders.refresh(context); sync() }
                    Secondary(if (needsReopen) "重新打开并采用本地草稿" else "采用本地草稿") {
                        store.resolveConflict(id, true); Reminders.refresh(context); sync()
                    }
                }
            } else {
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
        when (kind) {
            Kind.article -> ReadingCard(record, show, go, network, sync)
            Kind.task -> TaskCard(record, store, show, go)
            Kind.idea, Kind.note -> {
                val discussion = remember(id, revision) { store.readPrefix("message:$id:") }
                val latestAnalysis = discussion.filter {
                    it.str("role") == "assistant" && it.str("skill_id") in listOf("think", "value_feasibility")
                }.maxByOrNull { it.optLong("seq") }
                val thinking = record.str("processing_mode") == "think" || record.str("capture_mode") == "think"
                if (thinking || latestAnalysis != null) Panel(latestAnalysis?.str("status") == "failed") {
                    Section("主动思考")
                    val answer = latestAnalysis?.str("text").orEmpty()
                    if (answer.isNotBlank()) Text(answer)
                    else Meta(latestAnalysis?.optJSONObject("error")?.str("message").orEmpty()
                        .ifBlank { record.str("processing_error") }
                        .ifBlank { "已保留原始想法，等待分析结果。" })
                    if (latestAnalysis != null) Secondary("查看分析与追问") { go("conversation:$id") }
                }

                // 21B: Grouped Skill Card with icons and right chevrons
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("想继续聊聊吗？", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = colors.quiet)
                        Text("仅用于当前记录", fontSize = 11.sp, color = colors.quiet.copy(alpha = 0.78f))
                    }
                    Surface(
                        color = colors.elevated,
                        shape = RoundedCornerShape(16.dp),
                        border = BorderStroke(0.5.dp, colors.rule),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            SkillCardRow(
                                iconRes = R.drawable.shiye_sparkle,
                                iconBg = colors.moss,
                                iconTint = colors.pine,
                                title = "Grill Me",
                                description = "每次追问一个关键问题，帮你理清思路"
                            ) {
                                startSkill(store, network, record, "grill_me"); sync(); go("conversation:$id")
                            }
                            HorizontalDivider(thickness = 0.5.dp, color = colors.rule.copy(alpha = 0.6f))
                            SkillCardRow(
                                iconRes = R.drawable.shiye_idea,
                                iconBg = colors.warm,
                                iconTint = colors.amber,
                                title = "价值与可行性",
                                description = "看看谁会受益，能不能小范围先试用"
                            ) {
                                startSkill(store, network, record, "value_feasibility"); sync(); go("conversation:$id")
                            }
                        }
                    }
                }

                // 21B: Balanced Primary + Secondary CTA Row
                Row(
                    Modifier.fillMaxWidth().padding(top = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Button(
                        onClick = { go("conversation:$id") },
                        shape = RoundedCornerShape(23.dp),
                        modifier = Modifier.weight(1f).height(46.dp)
                    ) {
                        Text("继续这条对话", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    }
                    OutlinedButton(
                        onClick = { go("memory:$id") },
                        shape = RoundedCornerShape(23.dp),
                        border = BorderStroke(0.5.dp, colors.rule),
                        colors = ButtonDefaults.outlinedButtonColors(containerColor = colors.elevated, contentColor = colors.pine),
                        contentPadding = PaddingValues(horizontal = 16.dp),
                        modifier = Modifier.height(46.dp)
                    ) {
                        Icon(Icons.Outlined.Star, null, Modifier.size(16.dp))
                        Spacer(Modifier.width(5.dp))
                        Text("精选", fontSize = 14.sp, fontWeight = FontWeight.Medium)
                    }
                }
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
                        val captured = epoch(record.str("created_at"))?.let { java.time.Instant.ofEpochMilli(it).atZone(zone) }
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
    }
    if (deletePrompt) AlertDialog(
        onDismissRequest = { deletePrompt = false }, title = { Text("删除这条记录？") },
        text = { Text("记录将从收件箱、通知与搜索中移除。已写入知识库的副本仍会保留。") },
        confirmButton = { TextButton({
            network.queue("DELETE", "/items/$id?remove_external_copies=false", null, id, "delete",
                record.copy().put("deleted_at", now()))
            Reminders.refresh(context); sync(); deletePrompt = false; go("inbox")
        }) { Text("确认删除") } },
        dismissButton = { TextButton({ deletePrompt = false }) { Text("取消") } }
    )
}

@Composable
private fun ReadingCard(record: JSONObject, show: (String) -> Unit, go: (String) -> Unit, network: Network, sync: () -> Unit) {
    val context = LocalContext.current
    val id = record.str("id")
    val source = record.str("source_url")
    val coverage = record.str("coverage")
    val failure = record.str("extraction_state") == "failed"
    val ready = record.str("snapshot_id").isNotBlank() || record.objects("paragraphs").isNotEmpty()
    if (source.isNotBlank()) {
        TextButton({ if (!openLink(context, source)) show("无法打开来源链接。") }, Modifier.heightIn(min = 48.dp)) {
            Text(source)
        }
    }
    when {
        failure -> Panel(true) {
            Section("只收到了链接")
            Text(record.str("extraction_error").ifBlank { "暂时读不到正文。链接已保留。" })
            Meta("正文补全后才能生成阅读建议。")
        }
        record.str("summary").isNotBlank() && coverage != "none" -> {
            if (coverage == "partial") Meta("仅读到部分正文，以下基于已取得的片段。", true)
        }
        ready -> Panel {
            Section(if (coverage == "partial") "仅读到部分正文" else "正文已取得")
            Meta(record.str("processing_error").ifBlank { "正在提炼要点与内容判断。" })
        }
        else -> Panel {
            Section("链接已保留")
            Meta(record.str("processing_error").ifBlank { "同步后，服务器会尝试取得正文并提炼。" })
        }
    }
    val summarized = record.str("summary").isNotBlank() && coverage != "none" && !failure
    if (summarized) {
        val category = record.str("category")
        val verdict = record.str("verdict")
        if (category.isNotBlank() || verdict.isNotBlank()) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (category.isNotBlank()) ReadingChip(category, true)
                if (verdict.isNotBlank()) ReadingChip(verdict, false)
            }
        }
        Section("内容提炼")
        Text(record.str("summary"), style = MaterialTheme.typography.bodyLarge)
    }
    val points = record.optJSONArray("key_points")?.let { arr -> (0 until arr.length()).map { arr.optString(it) }.filter { it.isNotBlank() } }.orEmpty()
    if (summarized && points.isNotEmpty()) {
        Section("要点")
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            points.forEachIndexed { index, point ->
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("%02d".format(index + 1), color = ShiyePalette.orange, fontFamily = FontFamily.Serif, fontSize = 15.sp)
                    Text(point, Modifier.weight(1f), fontSize = 15.sp, lineHeight = 24.sp, color = ShiyePalette.ink)
                }
            }
        }
    }
    val marks = record.objects("assessments").filter { it.str("label").isNotBlank() && it.str("level_label").isNotBlank() }
    if (summarized && marks.isNotEmpty()) {
        Section("内容判断")
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            marks.chunked(2).forEach { pair ->
                Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    pair.forEach { AssessmentCard(it, Modifier.weight(1f).fillMaxHeight()) }
                    if (pair.size == 1) Spacer(Modifier.weight(1f))
                }
            }
        }
    }
    if (summarized && points.isEmpty() && marks.isEmpty()) {
        Meta("这条是旧版提炼，重新提炼后可得到要点、分类与内容判断。")
    }
    Actions {
        if (source.isNotBlank() && (!ready || failure)) Secondary("重试提取") {
            network.queue("POST", "/items/$id/reprocess", json("stage" to "extract"), id, "processing")
            sync(); show("已加入处理队列。")
        }
        if (summarized && points.isEmpty() && marks.isEmpty()) Secondary("重新提炼") {
            network.queue("POST", "/items/$id/reprocess", json("stage" to "analyze"), id, "processing")
            sync(); show("已加入处理队列。")
        }
        Secondary("补充正文") { go("manual:$id") }
        Secondary("继续追问") { go("conversation:$id") }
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
private fun ReadingChip(text: String, strong: Boolean) {
    val colors = ShiyePalette
    Text(text, Modifier.clip(RoundedCornerShape(50)).background(if (strong) colors.pine else colors.moss)
        .padding(horizontal = 10.dp, vertical = 4.dp),
        color = if (strong) colors.onPine else colors.pine, fontSize = 12.sp,
        fontWeight = if (strong) FontWeight.SemiBold else FontWeight.Normal)
}

@Composable
private fun AssessmentCard(mark: JSONObject, modifier: Modifier) {
    val colors = ShiyePalette
    val tone = assessmentTone(mark.str("dimension"), mark.str("level"),
        if (mark.has("higher_is_better") && !mark.isNull("higher_is_better")) mark.optBoolean("higher_is_better") else null)
    val accent = when (tone) { 1 -> colors.pine; -1 -> colors.rust; else -> colors.ink }
    val filled = when (mark.str("level")) { "low" -> 1; "medium" -> 2; "high" -> 3; else -> 0 }
    Column(modifier.clip(RoundedCornerShape(12.dp)).background(if (tone == -1) colors.warm else colors.moss)
        .padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(mark.str("label"), Modifier.weight(1f), color = colors.quiet, fontSize = 12.sp)
            repeat(3) { i ->
                Box(Modifier.padding(start = 3.dp).size(6.dp).clip(RoundedCornerShape(50))
                    .background(if (i < filled) accent else colors.rule))
            }
        }
        Text(mark.str("level_label"), color = accent, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        if (mark.str("reason").isNotBlank()) Text(mark.str("reason"), color = colors.quiet, fontSize = 12.sp, lineHeight = 18.sp)
    }
}

@Composable
private fun SkillCardRow(
    iconRes: Int,
    iconBg: androidx.compose.ui.graphics.Color,
    iconTint: androidx.compose.ui.graphics.Color,
    title: String,
    description: String,
    action: () -> Unit
) {
    val colors = ShiyePalette
    PressScale(Modifier.fillMaxWidth(), action = action) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box(
                Modifier.size(36.dp).clip(RoundedCornerShape(10.dp)).background(iconBg),
                contentAlignment = Alignment.Center
            ) {
                Icon(painterResource(iconRes), null, Modifier.size(18.dp), tint = iconTint)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
                Text(description, fontSize = 12.sp, color = colors.quiet)
            }
            Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(18.dp), tint = colors.quiet.copy(alpha = 0.7f))
        }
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
                    Line()
                } else {
                    Meta(sourceMeta)
                    Title(displayTitle)
                    Meta(if (cachedSnapshot.str("coverage").ifBlank { record.str("coverage") } == "partial") "部分原文快照" else "原文单独保存")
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
                            Meta("第 ${paragraph.optInt("section_index", block.index + 1)} 段", true)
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
                .put("recommended_sections", JSONArray()).put("extraction_state", "pending").put("processing_state", "queued")
            store.action("manual", record.str("id"), json("text" to text.trim(), "coverage" to coverage), local)
            show("原文已存本机。")
            saved()
        }
    }
}

@Composable
private fun TaskCard(record: JSONObject, store: Store, show: (String) -> Unit, go: (String) -> Unit) {
    val context = LocalContext.current
    val state = record.str("reminder_state")
    val currentTime = record.str("remind_at")
    val suggested = record.str("proposed_at")
    val zone = record.str("proposed_timezone").ifBlank { record.str("timezone").ifBlank { ZoneId.systemDefault().id } }
    val done = state in listOf("completed", "cancelled")
    val due = state == "scheduled" && (epoch(currentTime) ?: Long.MAX_VALUE) <= System.currentTimeMillis()
    val planPending = store.activePending().any { it.target == record.str("id") && it.kind in listOf("reminder", "task") }
    val setup = record.str("setup_state").takeUnless { planPending }
    var cancelPrompt by rememberSaveable { mutableStateOf(false) }
    val canNotify = Reminders.canNotify(context)
    val view = LocalView.current
    fun update(action: String, time: String = "") {
        runCatching { Reminders.update(context, record, action, time, zone) }
            .onSuccess {
                if (action == "completed") view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
            }
            .onFailure { show(it.message ?: "无法保存提醒。") }
    }
    fun choose() {
        pickTime(context, zone, if (state == "proposed") suggested else currentTime) {
            update(if (state == "scheduled") "rescheduled" else "confirmed", it)
        }
    }
    Panel(warning = state == "proposed" || due) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            AnimatedVisibility(state == "completed", enter = scaleIn(tween(ExpandMillis)) + fadeIn(tween(FeedbackMillis))) {
                Icon(Icons.Outlined.Check, null, Modifier.padding(end = 8.dp), tint = ShiyePalette.pine)
            }
            Section(when {
                state == "completed" -> "已完成，后续提醒已取消。"
                state == "cancelled" -> "事项已取消"
                due -> "提醒时间到了"
                state == "proposed" -> "待确认"
                state == "scheduled" -> {
                    val alarm = store.get("alarm:${record.str("id")}")
                    when {
                        !canNotify -> "目前只在应用内提醒"
                        alarm.endsWith(":registered") -> "本机已设提醒"
                        alarm.endsWith(":inexact") -> "本机已设近似提醒"
                        setup == "registered" -> "主提醒设备已登记"
                        setup == "delivered" -> "已送达"
                        else -> "已保存时间，等待登记"
                    }
                }
                else -> "还没有日期"
            })
        }
        if (!done) {
            val date = if (state == "proposed") suggested else currentTime
            if (date.isNotBlank()) {
                Title(displayTime(date, zone))
                Meta(zone)
            }
            if (state == "proposed") Meta("确认后才会安排提醒。")
            if (due) {
                val delivered = store.delivered(record.str("id"), Reminders.revision(record)) ||
                    setup == "delivered"
                Meta(when {
                    delivered -> "已送达"
                    !canNotify -> "系统通知关闭，仅在应用内显示。"
                    else -> "已逾期，尚无送达回报。"
                }, warning = !delivered)
            }
        }
    }
    Reveal(!done) {
        if (!canNotify && state == "scheduled") Secondary("开启系统通知") { go("settings") }
        if (state == "proposed") {
            Primary("确认时间", (epoch(suggested) ?: 0L) > System.currentTimeMillis()) { update("confirmed", suggested) }
        }
        Actions {
            if (state == "scheduled") Secondary("延期一小时") {
                update("rescheduled", ZonedDateTime.now().plusHours(1).toInstant().toString())
            }
            Secondary(if (state in listOf("scheduled", "proposed")) "换个时间" else "补时间") { choose() }
            if (state == "proposed") Secondary("暂不设置，放入回顾") { update("unscheduled") }
            if (state == "scheduled") Secondary("取消提醒") { update("unscheduled") }
            Secondary("标为完成") { update("completed") }
            TextButton({ cancelPrompt = true }, Modifier.heightIn(min = 48.dp)) { Text("取消事项", color = ShiyePalette.rust) }
        }
    }
    val history = record.objects("reminder_history")
    if (history.isNotEmpty()) {
        Section("提醒记录")
        history.forEach { entry ->
            Meta(displayTime(entry.str("at"), zone))
            Text(when (entry.str("action")) {
                "confirmed" -> "确认提醒 · " + displayTime(entry.str("remind_at"), zone)
                "rescheduled" -> "延期 · " + displayTime(entry.str("remind_at"), zone)
                "completed" -> "标为完成"
                "unscheduled" -> "取消提醒"
                else -> "取消事项"
            })
        }
    }
    if (cancelPrompt) AlertDialog(onDismissRequest = { cancelPrompt = false },
        title = { Text("取消事项？") }, text = { Text("取消后停止提醒，原话和变更记录会保留。") },
        confirmButton = { TextButton({ update("cancelled"); cancelPrompt = false }) { Text("确认取消") } },
        dismissButton = { TextButton({ cancelPrompt = false }) { Text("返回") } })
}

fun pickTime(context: Context, zone: String, proposed: String, chosen: (String) -> Unit) {
    val zoneId = runCatching { ZoneId.of(zone) }.getOrDefault(ZoneId.systemDefault())
    val initial = epoch(proposed)?.let { java.time.Instant.ofEpochMilli(it).atZone(zoneId) }
        ?.takeIf { it.isAfter(ZonedDateTime.now(zoneId)) } ?: ZonedDateTime.now(zoneId).plusHours(1)
    DatePickerDialog(context, { _, year, month, day ->
        TimePickerDialog(context, { _, hour, minute ->
            chosen(ZonedDateTime.of(year, month + 1, day, hour, minute, 0, 0, zoneId).toInstant().toString())
        }, initial.hour, initial.minute, true).show()
    }, initial.year, initial.monthValue - 1, initial.dayOfMonth).show()
}
