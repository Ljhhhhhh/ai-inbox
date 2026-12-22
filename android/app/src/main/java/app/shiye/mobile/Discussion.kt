package app.shiye.mobile

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material3.*
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.material.icons.outlined.Search
import androidx.compose.foundation.text.KeyboardActions
import kotlinx.coroutines.delay
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.time.ZoneId

fun startSkill(store: Store, network: Network, record: JSONObject, skill: String) {
    val item = record.str("id")
    if (store.pending().any { it.target == item && it.kind in listOf("message", "skill") }) return
    val reply = uuid()
    network.queue("POST", "/items/$item/skill", json("skill_id" to skill, "reply_id" to reply), item, "skill",
        record.copy().put("skill", skill))
    store.set("local_message:$item:$reply", message("assistant", "").put("id", reply)
        .put("skill_id", skill).put("status", "queued").toString())
}

internal fun Store.conversationMessages(id: String): List<JSONObject> {
    val remote = readPrefix("message:$id:")
    val seen = remote.mapTo(hashSetOf()) { it.str("id") }
    return remote + readPrefix("local_message:$id:").filter { it.str("id") !in seen }
}

@Composable
internal fun ConversationPage(
    store: Store,
    network: Network,
    voice: Voice,
    record: JSONObject,
    queue: List<Pending>,
    revision: Long,
    voiceAvailable: Boolean,
    voiceCapture: VoiceCaptureController,
    show: (String) -> Unit,
    go: (String) -> Unit,
    back: () -> Unit,
    sync: () -> Unit
) {
    val context = LocalContext.current
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val focusRequester = remember { FocusRequester() }
    val imeVisible = rememberImeVisible()
    val palette = ShiyePalette
    val id = record.str("id")
    val kind = Kind.from(record.str("type"))
    val skill = record.str("skill")
    var draft by rememberSaveable(id) { mutableStateOf(store.get("reply_draft:$id")) }
    var replyAttachments by remember(id) { mutableStateOf(emptyList<DraftAttachment>()) }
    var attachMenuOpen by remember(id) { mutableStateOf(false) }
    var contextExpanded by rememberSaveable(id) { mutableStateOf(false) }
    var problem by rememberSaveable(id) { mutableStateOf("") }
    var playingAudioId by remember(id) { mutableStateOf("") }
    var loadingAudioId by remember(id) { mutableStateOf("") }
    val selection = record.str("read_paragraph_id")
    val rows = remember(id, revision) {
        store.conversationMessages(id)
            .sortedWith(compareBy<JSONObject> { it.optLong("seq", Long.MAX_VALUE) }.thenBy { it.str("created_at") })
    }
    val pending = queue.filter { it.target == id && it.kind in listOf("message", "skill", "message_retry") }
    val hasPendingReply = pending.isNotEmpty() || rows.lastOrNull()?.str("status") in listOf("queued", "running")
    val paired = network.paired
    val generating = paired && hasPendingReply
    val hasAssistantQuestion = rows.any { it.str("role") == "assistant" && it.str("text").isNotBlank() }
    val scope = rememberCoroutineScope()
    val scrollState = rememberScrollState()

    DisposableEffect(id) { onDispose { voice.closePlayback() } }

    LaunchedEffect(id, generating) {
        while (generating) {
            delay(2500L)
            sync()
        }
    }

    fun toggleAudioPlayback(attId: String) {
        if (playingAudioId == attId) {
            voice.closePlayback()
            playingAudioId = ""
            return
        }
        loadingAudioId = attId
        scope.launch {
            runCatching {
                val local = store.attachmentFile(attId)
                val file = if (local.isFile) local else network.downloadAudio(attId)
                voice.play(file) { playingAudioId = "" }
                playingAudioId = attId
            }.onFailure { show(it.message ?: "语音无法播放。") }
            loadingAudioId = ""
        }
    }

    fun appendUris(uris: List<android.net.Uri>, forceImage: Boolean) {
        if (uris.isEmpty()) return
        val remaining = (MediaImport.MAX_ATTACHMENTS - replyAttachments.size).coerceAtLeast(0)
        if (remaining <= 0) {
            show("单条消息最多添加 ${MediaImport.MAX_ATTACHMENTS} 个附件。")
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
                replyAttachments = replyAttachments + added
                attachMenuOpen = false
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
        voiceCapture.show(if (granted) "已开启麦克风权限，按住输入框即可说话" else "需要麦克风权限才能录语音")
    }

    LaunchedEffect(rows.size) {
        if (rows.isNotEmpty()) scrollState.animateScrollTo(scrollState.maxValue)
    }
    LaunchedEffect(id, network.paired, record.optLong("version") > 0) {
        if (network.paired && record.optLong("version") > 0) {
            runCatching {
                var after = 0L
                do {
                    val response = network.get("/items/$id/messages?after_seq=$after&limit=200").objects("messages")
                    response.forEach { store.set("message:$id:${it.str("id")}", it.toString()) }
                    val next = response.maxOfOrNull { it.optLong("seq") } ?: after
                    val more = response.size == 200 && next > after
                    after = next
                } while (more)
            }.onFailure { problem = "无法读取最新对话，本机历史仍可查看。" }
        }
    }
    fun sendReply() {
        if ((draft.isBlank() && replyAttachments.isEmpty()) || generating) return
        val atts = replyAttachments
        val input = message("user", draft.trim()).apply {
            if (atts.isNotEmpty()) put("attachments", JSONArray().apply { atts.forEach { put(it.encode()) } })
        }
        val replyId = uuid()
        network.queue("POST", "/items/$id/messages", json(
            "id" to input.str("id"), "text" to input.str("text"), "reply_id" to replyId,
            "skill_id" to skill.ifBlank { null },
            "selection" to selection.takeIf { it.isNotBlank() && record.str("snapshot_id").isNotBlank() }?.let {
                json("snapshot_id" to record.str("snapshot_id"), "paragraph_ids" to JSONArray().put(it))
            },
            "attachments" to JSONArray().apply { atts.forEach { put(it.toWireJson()) } }
        ), id, "message")
        store.set("local_message:$id:${input.str("id")}", input.toString())
        store.set("local_message:$id:$replyId", message("assistant", "").put("id", replyId).put("status", "queued").toString())
        draft = ""
        replyAttachments = emptyList()
        attachMenuOpen = false
        store.set("reply_draft:$id", "")
        sync()
    }

    fun sendVoiceReply(audioId: String, durationMs: Long) {
        if (generating || audioId.isBlank()) return
        scope.launch {
            val att = runCatching {
                withContext(Dispatchers.IO) {
                    val file = store.audio(audioId)
                    require(file.isFile && file.length() > 0L) { "录音文件不可读。" }
                    DraftAttachment(
                        id = audioId,
                        kind = "audio",
                        filename = "$audioId.m4a",
                        mimeType = "audio/mp4",
                        byteSize = file.length(),
                        sha256 = MediaImport.sha256(file),
                        durationMs = durationMs
                    )
                }
            }.onFailure {
                show(it.message ?: "语音准备失败，请重试。")
            }.getOrNull() ?: return@launch
            val input = message("user", "").apply {
                put("attachments", JSONArray().put(att.encode()))
            }
            val replyId = uuid()
            network.queue("POST", "/items/$id/messages", json(
                "id" to input.str("id"), "text" to "", "reply_id" to replyId,
                "skill_id" to skill.ifBlank { null },
                "selection" to selection.takeIf { it.isNotBlank() && record.str("snapshot_id").isNotBlank() }?.let {
                    json("snapshot_id" to record.str("snapshot_id"), "paragraph_ids" to JSONArray().put(it))
                },
                "attachments" to JSONArray().put(att.toWireJson())
            ), id, "message")
            store.set("local_message:$id:${input.str("id")}", input.toString())
            store.set("local_message:$id:$replyId", message("assistant", "").put("id", replyId).put("status", "queued").toString())
            attachMenuOpen = false
            sync()
        }
    }

    val mode = when (skill) {
        "grill_me" -> "追问澄清"
        "value_feasibility" -> "价值与可行性"
        "conclusion" -> "阶段结论"
        else -> "本条对话"
    }
    val summaryText = record.str("body_text").ifBlank { record.str("title") }.ifBlank { record.str("original_text") }

    Column(Modifier.fillMaxSize().background(palette.paper)) {
        // 顶栏：标题是这条记录，副标题说明当前聊法和可见范围。
        Column(Modifier.background(palette.paper).statusBarsPadding()) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 54.dp).padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                IconButton(back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回", tint = palette.pine) }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Text(record.str("title"), fontSize = 16.sp, lineHeight = 21.sp, fontWeight = FontWeight.SemiBold, color = palette.ink,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("$mode · 只读这条记录", fontSize = 11.sp, lineHeight = 15.sp, color = palette.quiet)
                }
                if (skill.isNotBlank()) {
                    Surface(
                        color = palette.composerBar,
                        shape = RoundedCornerShape(15.dp),
                        modifier = Modifier
                            .padding(end = 8.dp)
                            .height(30.dp)
                            .clip(RoundedCornerShape(15.dp))
                            .clickable(role = Role.Button) {
                                network.queue("DELETE", "/items/$id/skill", null, id, "skill_exit", record.copy().put("skill", ""))
                                sync(); show("已结束，对话保留。")
                            }
                    ) {
                        Box(Modifier.padding(horizontal = 12.dp), contentAlignment = Alignment.Center) {
                            Text("结束", fontSize = 12.sp, fontWeight = FontWeight.Medium, color = palette.pine)
                        }
                    }
                }
            }
            Line()
        }

        Box(Modifier.weight(1f).fillMaxWidth()) {
        Column(
            Modifier
                .fillMaxSize()
                .verticalScroll(scrollState)
                .imePadding()
                .padding(horizontal = 16.dp)
                .padding(top = 12.dp, bottom = 128.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // 21B: Collapsible single-line context card instead of 5-line giant title
            if (summaryText.isNotBlank() && rows.isNotEmpty()) {
                Surface(
                    color = palette.composerBar,
                    shape = RoundedCornerShape(12.dp),
                    border = BorderStroke(0.5.dp, palette.rule),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .clickable(role = Role.Button) { contextExpanded = !contextExpanded }
                ) {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = if (contextExpanded) Alignment.Top else Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(painterResource(kind.icon), null, Modifier.size(15.dp), tint = kind.tint(palette))
                        Text(
                            summaryText,
                            Modifier.weight(1f),
                            fontSize = 12.sp,
                            lineHeight = 19.sp,
                            color = palette.quiet,
                            maxLines = if (contextExpanded) Int.MAX_VALUE else 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Icon(
                            painterResource(if (contextExpanded) R.drawable.shiye_up else R.drawable.shiye_down),
                            null,
                            Modifier.size(14.dp),
                            tint = palette.quiet
                        )
                    }
                }
            }

            if (problem.isNotBlank()) Meta(problem, true)

            rows.forEach { row ->
                val own = row.str("role") == "user"
                val text = row.str("text")
                val status = row.str("status")
                val rowAtts = row.objects("attachments")

                if (own) {
                    val audioAtts = rowAtts.filter { it.str("kind") == "audio" }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                        Surface(
                            color = palette.pine,
                            shape = RoundedCornerShape(topStart = 16.dp, topEnd = 6.dp, bottomEnd = 16.dp, bottomStart = 16.dp),
                            modifier = Modifier.widthIn(max = 296.dp)
                        ) {
                            Column(Modifier.padding(horizontal = 14.dp, vertical = 11.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                audioAtts.forEach { att ->
                                    VoiceAttachmentRow(
                                        attachment = att,
                                        messageText = text,
                                        paired = paired,
                                        playingId = playingAudioId,
                                        loadingId = loadingAudioId,
                                        onTogglePlay = ::toggleAudioPlayback
                                    )
                                }
                                if (text.isNotBlank()) {
                                    Text(text, fontSize = 15.sp, lineHeight = 23.sp, color = palette.onPine)
                                }
                                if (rowAtts.any { it.str("kind") != "audio" }) {
                                    AttachmentsGallery(rowAtts, store, network, show)
                                }
                            }
                        }
                    }
                } else {
                    Surface(
                        color = if (status == "failed") palette.warm else palette.moss,
                        shape = RoundedCornerShape(topStart = 6.dp, topEnd = 16.dp, bottomEnd = 16.dp, bottomStart = 16.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Text(
                                when (row.str("skill_id")) {
                                    "grill_me" -> "拾页 · 追问澄清"
                                    "value_feasibility" -> "拾页 · 价值与可行性"
                                    "conclusion" -> "拾页 · 阶段结论"
                                    else -> "拾页"
                                },
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = palette.pine
                            )
                            if (text.isNotBlank()) {
                                Text(text, fontSize = 15.sp, lineHeight = 23.sp, color = palette.ink)
                            }
                            if (rowAtts.isNotEmpty()) {
                                AttachmentsGallery(rowAtts, store, network, show)
                            }
                            if (status in listOf("queued", "running") && text.isBlank()) {
                                if (paired && status == "running") {
                                    LinearProgressIndicator(Modifier.fillMaxWidth())
                                    Meta("服务端正在生成回复…")
                                } else if (paired) {
                                    Meta("已加入同步队列，等待服务端生成")
                                } else {
                                    Meta("已存本机，连接后自动发送")
                                    Secondary("连接服务器") { go("sync") }
                                }
                            }
                            if (status == "failed" || status == "cancelled") {
                                Meta(row.optJSONObject("error")?.str("message").orEmpty().ifBlank { "这条回复未生成。" }, true)
                                Secondary("重试回复") {
                                    network.queue("POST", "/messages/${row.str("id")}/retry", json(), id, "message_retry")
                                    sync()
                                }
                            }
                            row.objects("citations").forEach { ref ->
                                val target = ref.str("item_id")
                                if (target.isNotBlank() && ref.str("paragraph_id").isNotBlank()) {
                                    SkillChoice(ref.str("title"), ref.str("quote")) {
                                        go("snapshot:$target/${ref.str("snapshot_id")}|${ref.str("paragraph_id")}")
                                    }
                                }
                            }
                            val structured = row.optJSONObject("structured")
                            if (structured != null) {
                                listOf("value" to "价值", "feasibility" to "可行性", "cost" to "成本",
                                    "experiment" to "最小验证", "decision" to "我的决定", "next_question" to "下一问").forEach { (key, label) ->
                                    val value = structured.str(key)
                                    if (value.isNotBlank() && value !in text) { Meta(label); Text(value) }
                                }
                            }
                            if (status == "succeeded" && text.isNotBlank()) {
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                                    Surface(
                                        color = palette.paper,
                                        shape = RoundedCornerShape(14.dp),
                                        border = BorderStroke(0.5.dp, palette.rule),
                                        modifier = Modifier
                                            .height(28.dp)
                                            .clip(RoundedCornerShape(14.dp))
                                            .clickable(role = Role.Button) {
                                                go("memory:$id/message|${row.str("id")}")
                                            }
                                    ) {
                                        Row(
                                            Modifier.padding(horizontal = 10.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(4.dp)
                                        ) {
                                            Icon(Icons.Outlined.Star, null, Modifier.size(12.dp), tint = palette.pine)
                                            Text("精选", fontSize = 11.sp, fontWeight = FontWeight.Medium, color = palette.pine)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            pending.firstOrNull { it.error.isNotBlank() }?.let {
                Meta(it.error, true)
                Secondary("查看待传内容") { go("sync") }
            }
        }

        // 23B Option A: Unified floating single-contour conversation composer
        val latestAssistantId = rows.lastOrNull()?.takeIf { it.str("role") == "assistant" }?.str("id").orEmpty()
        val canCancel = generating && pending.isEmpty() && latestAssistantId.isNotBlank()
        Column(
            Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .background(
                    androidx.compose.ui.graphics.Brush.verticalGradient(
                        0.0f to androidx.compose.ui.graphics.Color.Transparent,
                        0.26f to palette.paper.copy(alpha = 0.86f),
                        0.58f to palette.paper,
                        1.0f to palette.paper
                    )
                )
                .navigationBarsPadding()
                .imePadding()
                .padding(start = 14.dp, end = 14.dp, top = 20.dp, bottom = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (selection.isNotBlank()) {
                Text(
                    "本次附上已标记的原文段落",
                    color = palette.pine,
                    style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.padding(horizontal = 2.dp)
                )
            }
            if (rows.isEmpty() && skill.isBlank() && draft.isBlank() && replyAttachments.isEmpty()) {
                Text("可以这样问", fontSize = 12.sp, fontWeight = FontWeight.Medium, color = palette.quiet,
                    modifier = Modifier.padding(horizontal = 2.dp))
                val suggestions = if (kind == Kind.article) listOf("它适合解决什么问题？", "有哪些限制需要先知道？", "帮我列一个试用步骤")
                else listOf("这件事最关键的前提是什么？", "有哪些风险需要先知道？", "帮我列下一步")
                suggestions.forEach { text ->
                    val shape = RoundedCornerShape(12.dp)
                    Row(
                        Modifier.fillMaxWidth().clip(shape).background(palette.composerSurface).border(1.dp, palette.rule, shape)
                            .clickable(role = Role.Button) { draft = text; store.set("reply_draft:$id", text) }
                            .heightIn(min = 44.dp).padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(painterResource(R.drawable.shiye_sparkle), null, Modifier.size(15.dp), tint = palette.pine)
                        Text(text, fontSize = 13.sp, color = palette.ink)
                    }
                }
            }

            DraftAttachmentsBar(
                attachments = replyAttachments,
                store = store,
                enabled = !generating,
                onRemove = { removed ->
                    store.attachment(removed.id).delete()
                    replyAttachments = replyAttachments.filterNot { it.id == removed.id }
                }
            )
            if (skill.isNotBlank()) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Surface(
                        color = palette.moss,
                        shape = RoundedCornerShape(15.dp),
                        modifier = Modifier
                            .height(30.dp)
                            .clip(RoundedCornerShape(15.dp))
                            .clickable(enabled = !generating, role = Role.Button) {
                                startSkill(store, network, record, "conclusion"); sync()
                            }
                    ) {
                        Row(
                            Modifier.padding(horizontal = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp)
                        ) {
                            Icon(painterResource(R.drawable.shiye_sparkle), null, Modifier.size(13.dp), tint = palette.pine)
                            Text("整理阶段结论", fontSize = 12.sp, fontWeight = FontWeight.Medium, color = palette.pine)
                        }
                    }
                }
            }

            Surface(
                color = palette.composerSurface,
                shape = RoundedCornerShape(24.dp),
                shadowElevation = 10.dp,
                border = BorderStroke(if (attachMenuOpen) 1.dp else 0.5.dp, if (attachMenuOpen) palette.pine.copy(alpha = 0.72f) else palette.composerBorder),
                modifier = Modifier.fillMaxWidth()
            ) {
                val canHoldVoice = canHoldToRecord(
                    voiceAvailable = voiceAvailable,
                    busy = generating,
                    textEmpty = draft.isEmpty(),
                    imeVisible = imeVisible
                )
                val showSend = draft.isNotBlank() || replyAttachments.isNotEmpty() || generating
                val inputHint = conversationComposerHint(
                    skill = skill,
                    hasAssistantQuestion = hasAssistantQuestion,
                    isEmptyConversation = rows.isEmpty(),
                    voiceAvailable = voiceAvailable,
                    imeVisible = imeVisible
                )
                Column(Modifier.fillMaxWidth()) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(start = 6.dp, end = 6.dp),
                        verticalAlignment = Alignment.Bottom
                    ) {
                        val attachBg by animateColorAsState(
                            if (attachMenuOpen) palette.pine else palette.composerChip,
                            tween(FeedbackMillis), label = "conv-attach-bg"
                        )
                        Box(
                            Modifier
                                .padding(vertical = 6.dp)
                                .width(44.dp)
                                .height(48.dp)
                                .clip(CircleShape)
                                .clickable(enabled = !generating, role = Role.Button, onClickLabel = "添加附件") {
                                    val next = !attachMenuOpen
                                    attachMenuOpen = next
                                    if (next) {
                                        focusManager.clearFocus()
                                        keyboard?.hide()
                                    }
                                }
                                .semantics { contentDescription = if (attachMenuOpen) "收起附件面板" else "添加附件" },
                            contentAlignment = Alignment.Center
                        ) {
                            Box(
                                Modifier
                                    .size(38.dp)
                                    .clip(CircleShape)
                                    .background(attachBg),
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(
                                    if (attachMenuOpen) Icons.Outlined.Close else Icons.Outlined.Add,
                                    null,
                                    Modifier.size(18.dp),
                                    tint = if (attachMenuOpen) palette.onPine else palette.pine
                                )
                            }
                        }

                        Row(
                            Modifier
                                .weight(1f)
                                .heightIn(min = 60.dp)
                                .holdToRecord(
                                    enabled = canHoldVoice,
                                    controller = voiceCapture,
                                    holdDelayMs = INPUT_HOLD_DELAY_MS,
                                    onShortTap = {
                                        attachMenuOpen = false
                                        focusRequester.requestFocus()
                                        keyboard?.show()
                                    },
                                    onBeforeStart = {
                                        attachMenuOpen = false
                                        focusManager.clearFocus()
                                        keyboard?.hide()
                                    },
                                    onRecorded = ::sendVoiceReply
                                ),
                            verticalAlignment = Alignment.Bottom
                        ) {
                            BasicTextField(
                                value = draft,
                                onValueChange = { if (!generating && !voiceCapture.recording) { draft = it; store.set("reply_draft:$id", it) } },
                                readOnly = generating || voiceCapture.recording,
                                singleLine = false,
                                minLines = 1,
                                maxLines = 5,
                                textStyle = MaterialTheme.typography.bodyMedium.copy(color = palette.ink, lineHeight = 22.sp),
                                cursorBrush = SolidColor(palette.orange),
                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Default),
                                modifier = Modifier
                                    .weight(1f)
                                    .focusRequester(focusRequester)
                                    .semantics {
                                        contentDescription = inputHint.removeSuffix("…")
                                        if (canHoldVoice) {
                                            customActions = listOf(
                                                CustomAccessibilityAction("开始语音录音") {
                                                    if (!voiceCapture.hasPermission()) {
                                                        voicePermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                                                    } else {
                                                        attachMenuOpen = false
                                                        focusManager.clearFocus()
                                                        keyboard?.hide()
                                                        voiceCapture.start(::sendVoiceReply)
                                                    }
                                                    true
                                                }
                                            )
                                        }
                                    },
                                decorationBox = { inner ->
                                    Box(
                                        Modifier
                                            .fillMaxWidth()
                                            .heightIn(min = 60.dp)
                                            .padding(
                                                start = 6.dp,
                                                end = if (canHoldVoice) 4.dp else 10.dp,
                                                top = 14.dp,
                                                bottom = 14.dp
                                            ),
                                        contentAlignment = Alignment.CenterStart
                                    ) {
                                        if (draft.isEmpty()) {
                                            Text(
                                                inputHint,
                                                color = palette.quiet.copy(alpha = 0.72f),
                                                style = MaterialTheme.typography.bodyMedium
                                            )
                                        }
                                        inner()
                                    }
                                }
                            )

                            if (canHoldVoice) {
                                Box(
                                    Modifier
                                        .height(60.dp)
                                        .padding(start = 2.dp, end = if (canCancel || showSend) 6.dp else 14.dp),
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

                        if (canCancel) {
                            Box(
                                Modifier
                                    .padding(vertical = 6.dp, horizontal = 4.dp)
                                    .height(48.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                Surface(
                                    color = palette.composerChip,
                                    shape = RoundedCornerShape(17.dp),
                                    modifier = Modifier
                                        .height(34.dp)
                                        .clip(RoundedCornerShape(17.dp))
                                        .clickable(role = Role.Button) {
                                            network.queue("POST", "/messages/$latestAssistantId/cancel", json(), id, "message_retry")
                                            sync()
                                        }
                                ) {
                                    Box(Modifier.padding(horizontal = 12.dp), contentAlignment = Alignment.Center) {
                                        Text("停止", color = palette.pine, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                                    }
                                }
                            }
                        } else if (showSend) {
                            CircularSendButton(
                                enabled = (draft.isNotBlank() || replyAttachments.isNotEmpty()) && !generating,
                                busy = generating,
                                modifier = Modifier.padding(vertical = 6.dp),
                                onClick = ::sendReply
                            )
                        }
                    }

                    AnimatedVisibility(visible = attachMenuOpen) {
                        Column(
                            Modifier.fillMaxWidth().padding(start = 10.dp, end = 10.dp, bottom = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            HorizontalDivider(thickness = 0.5.dp, color = palette.composerBorder.copy(alpha = 0.75f))
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                Surface(
                                    color = palette.composerChip,
                                    shape = RoundedCornerShape(14.dp),
                                    modifier = Modifier
                                        .weight(1f)
                                        .height(44.dp)
                                        .clip(RoundedCornerShape(14.dp))
                                        .clickable(enabled = !generating, role = Role.Button) {
                                            photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                                        }
                                ) {
                                    Row(
                                        Modifier.fillMaxSize(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally)
                                    ) {
                                        Icon(painterResource(R.drawable.shiye_image), null, Modifier.size(17.dp), tint = palette.pine)
                                        Text("添加图片", fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = palette.ink)
                                    }
                                }
                                Surface(
                                    color = palette.composerChip,
                                    shape = RoundedCornerShape(14.dp),
                                    modifier = Modifier
                                        .weight(1f)
                                        .height(44.dp)
                                        .clip(RoundedCornerShape(14.dp))
                                        .clickable(enabled = !generating, role = Role.Button) {
                                            filePicker.launch(arrayOf("*/*"))
                                        }
                                ) {
                                    Row(
                                        Modifier.fillMaxSize(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally)
                                    ) {
                                        Icon(painterResource(R.drawable.shiye_attach), null, Modifier.size(17.dp), tint = palette.pine)
                                        Text("添加文件", fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = palette.ink)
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
fun SearchPage(store: Store, network: Network, records: List<JSONObject>, revision: Long, show: (String) -> Unit,
               go: (String) -> Unit, back: () -> Unit, sync: () -> Unit, initialQuery: String = "", onConsumedInitialQuery: () -> Unit = {}) {
    val scope = rememberCoroutineScope()
    var query by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(initialQuery) {
        if (initialQuery.isNotBlank()) {
            query = initialQuery
            onConsumedInitialQuery()
        }
    }
    var includeKnowledge by rememberSaveable { mutableStateOf(false) }
    var remoteHits by remember { mutableStateOf(listOf<JSONObject>()) }
    var remoteError by rememberSaveable { mutableStateOf("") }
    var questionId by rememberSaveable {
        mutableStateOf(store.get("last_question"))
    }
    var working by rememberSaveable { mutableStateOf(false) }
    val question = remember(revision, questionId) { cached(store, "question:$questionId") }
    val questions = remember(revision) { store.readPrefix("question:").sortedByDescending { it.str("created_at") }.take(8) }
    val knowledge = remember(revision) { cached(store, "capabilities").objects("knowledge") }
    val canReadKnowledge = network.paired && knowledge.any { it.optBoolean("readable") }
    val local = remember(records, revision, query) {
        val term = query.trim()
        if (term.isBlank()) emptyList() else records.filter { it.str("deleted_at").isBlank() &&
            (it.searchBody().contains(term, ignoreCase = true) ||
                store.readPrefix("message:${it.str("id")}:").any { msg -> msg.str("text").contains(term, ignoreCase = true) } ||
                store.readPrefix("local_message:${it.str("id")}:").any { msg -> msg.str("text").contains(term, ignoreCase = true) })
        }
    }
    fun openHit(hit: JSONObject) {
        val id = hit.str("item_id")
        if (id.isNotBlank()) {
            when {
                hit.str("paragraph_id").isNotBlank() -> go("snapshot:$id/${hit.str("snapshot_id")}|${hit.str("paragraph_id")}")
                hit.str("message_id").isNotBlank() -> go("conversation:$id")
                else -> go("detail:$id")
            }
        } else {
            show(hit.str("external_ref").ifBlank { "该引用尚未缓存到本机。" })
        }
    }
    var recent by remember { mutableStateOf(recentSearches(store)) }
    fun remember(text: String) {
        recent = (listOf(text) + recent.filter { it != text }).take(5)
        store.set("recent_searches", JSONArray(recent).toString())
    }
    fun search(value: String) {
        val text = value.trim()
        if (text.isEmpty() || working) return
        remember(text)
        if (!network.paired) return
        scope.launch {
            working = true
            runCatching { network.get("/search?q=${Network.encode(text)}&mode=hybrid&archived=all&limit=20") }
                .onSuccess { if (query.trim() == text) remoteHits = it.objects("hits") }
                .onFailure { remoteError = "服务器搜索暂不可用，继续显示本机结果。" }
            working = false
        }
    }
    fun ask() {
        remember(query.trim())
        val id = uuid()
        val body = json("id" to id, "question" to query.trim(), "item_ids" to null,
            "include_knowledge" to (includeKnowledge && canReadKnowledge), "timezone" to ZoneId.systemDefault().id)
        network.queue("POST", "/questions", body, id, "question")
        store.set("question:$id", body.copy().put("status", "queued").put("created_at", now()).toString())
        store.set("last_question", id)
        questionId = id
        includeKnowledge = false
        sync()
    }
    fun update(value: String) {
        query = value
        remoteHits = emptyList()
        remoteError = ""
    }
    val colors = ShiyePalette
    val focus = remember { FocusRequester() }
    val manager = LocalFocusManager.current
    // 进来就能打字；带着问题进来时不抢焦点。
    LaunchedEffect(Unit) { if (query.isBlank() && initialQuery.isBlank()) focus.requestFocus() }

    Column(Modifier.fillMaxSize().background(colors.paper)) {
        Row(Modifier.fillMaxWidth().statusBarsPadding().padding(start = 8.dp, end = 16.dp, top = 6.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically) {
            IconButton(back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回", tint = colors.pine) }
            val shape = RoundedCornerShape(24.dp)
            BasicTextField(
                value = query,
                onValueChange = ::update,
                modifier = Modifier.weight(1f).focusRequester(focus).semantics { contentDescription = "搜索记录，或问一个问题" },
                singleLine = true,
                textStyle = MaterialTheme.typography.bodyMedium.copy(color = colors.ink),
                cursorBrush = SolidColor(colors.orange),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { manager.clearFocus(); search(query) }),
                decorationBox = { inner ->
                    Row(
                        Modifier.fillMaxWidth().clip(shape).background(colors.composerChip).border(1.dp, colors.composerBorder, shape)
                            .heightIn(min = 44.dp).padding(start = 14.dp, end = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(Icons.Outlined.Search, null, Modifier.size(18.dp), tint = colors.quiet)
                        Box(Modifier.weight(1f).padding(vertical = 10.dp)) {
                            if (query.isEmpty()) Text("搜记录，或问一个问题", color = colors.quiet,
                                style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            inner()
                        }
                        if (query.isNotEmpty()) IconButton({ update("") }, Modifier.size(32.dp)) {
                            Icon(Icons.Outlined.Close, "清空", Modifier.size(16.dp), tint = colors.quiet)
                        }
                    }
                }
            )
        }
        Line()
        ScrollPage {
        if (query.isBlank() && recent.isNotEmpty()) {
            Column {
                Text("最近搜过", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = colors.quiet)
                recent.forEach { text ->
                    Row(
                        Modifier.fillMaxWidth().clickable(role = Role.Button) { update(text); manager.clearFocus(); search(text) }
                            .heightIn(min = 46.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Icon(painterResource(R.drawable.shiye_history), null, Modifier.size(16.dp), tint = colors.quiet)
                        Text(text, fontSize = 14.sp, color = colors.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
        if (query.isBlank()) SearchHints(records.any { it.str("deleted_at").isBlank() }, network.paired, connect = { go("scan") }) {
            // 只填进输入框，要不要问由用户决定。
            update(it)
            focus.requestFocus()
        } else {
            Primary("问资料库") { manager.clearFocus(); ask() }
            if (canReadKnowledge) Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(
                value = includeKnowledge, role = Role.Checkbox, onValueChange = { includeKnowledge = it }
            ), verticalAlignment = Alignment.CenterVertically) {
                Checkbox(checked = includeKnowledge, onCheckedChange = null)
                Text("问答时同时查阅已连接的知识库", Modifier.padding(start = 12.dp), fontSize = 14.sp)
            } else if (knowledge.isNotEmpty()) Meta("知识库暂不可读，仍可查询拾页历史。")
        }
        Reveal(working) { LinearProgressIndicator(Modifier.fillMaxWidth()) }
        Reveal(remoteError.isNotBlank()) { Meta(remoteError, true) }
        if (questionId.isNotBlank() && question.length() > 0) {
            Panel {
                val status = question.str("status")
                Section(question.str("question"))
                when (status) {
                    "succeeded" -> {
                        if (question.optBoolean("grounded")) Text(question.str("answer"))
                        else Meta(question.str("gap").ifBlank { "现有记录中没有足够的依据。" })
                    }
                    "invalidated" -> Meta("引用已失效。请重新提问。")
                    "failed", "cancelled" -> Meta(question.optJSONObject("error")?.str("message").orEmpty().ifBlank { "这次问答未完成。" }, true)
                    else -> {
                        Meta(if (network.paired) "已提交，等待服务端生成回答…" else "问题已存本机，连接服务器后会自动发送。")
                        if (!network.paired) Secondary("连接服务器") { go("sync") }
                    }
                }
                store.pending().firstOrNull { it.target == questionId && it.error.isNotBlank() }?.let {
                    Meta(it.error, true)
                    Secondary("查看待传内容") { go("sync") }
                }
            }
            val citations = question.objects("citations")
            if (citations.isNotEmpty()) {
                Section("引用与依据")
                Meta(question.optJSONObject("read_scope")?.str("note").orEmpty())
                citations.forEach { ref ->
                    SkillChoice(ref.str("title"), ref.str("quote")) { openHit(ref) }
                }
                Secondary("精选到知识库") { go("memory:$questionId/question") }
            }
        }
        if (query.isNotBlank()) {
            Section(if (network.paired) "搜索结果" else "本机搜索结果")
            remoteHits.forEach { hit -> SkillChoice(hit.str("title"), hit.str("snippet")) { openHit(hit) } }
            val remoteIds = remoteHits.mapTo(hashSetOf()) { it.str("item_id") }
            local.filter { it.str("id") !in remoteIds }.forEach { item ->
                val matching = item.objects("paragraphs").firstOrNull { it.str("text").contains(query.trim(), true) }
                SkillChoice(item.str("title"), matching?.str("text") ?: item.str("body_text")
                    .ifBlank { item.str("original_text") }.take(110)) {
                    if (matching == null) go("detail:${item.str("id")}")
                    else go("snapshot:${item.str("id")}/${item.str("snapshot_id_cached")}|${matching.str("id")}")
                }
            }
            if (local.isEmpty() && remoteHits.isEmpty() && !working) Meta("本机暂未找到匹配的记录。")
        }
        if (questions.any { it.str("id") != questionId }) {
            Section("问答历史")
            questions.filter { it.str("id") != questionId }.forEach { row ->
                SkillChoice(row.str("question"), displayTime(row.str("created_at"))) { questionId = row.str("id") }
            }
        }
    }
    }
}

/** 还没输入时的提示：没有记录、未连接、可以提问，三种情况各说各的。 */
@Composable
private fun SearchHints(hasRecords: Boolean, paired: Boolean, connect: () -> Unit, fill: (String) -> Unit) {
    val colors = ShiyePalette
    when {
        !hasRecords -> Panel {
            Section("先收几条，再来这里找")
            Meta("收下的链接、想法和待办，都能在这里搜到。")
        }
        !paired -> Panel {
            Section("可以搜这台手机上的记录")
            Meta("标题、正文和备注都能搜到。连接服务器后，还可以直接提问。")
            TextButton(connect, Modifier.heightIn(min = 48.dp), contentPadding = PaddingValues(0.dp)) { Text("连接服务器") }
        }
        else -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("可以这样问", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = colors.quiet)
            listOf("最近收的文章，哪几篇值得先读？", "我最近的想法里，有哪些可以放在一起看？", "这周还有哪些事没定时间？").forEach { text ->
                val shape = RoundedCornerShape(12.dp)
                Row(
                    Modifier.fillMaxWidth().clip(shape).background(colors.composerSurface).border(1.dp, colors.rule, shape)
                        .clickable(role = Role.Button, onClickLabel = "填入输入框") { fill(text) }
                        .heightIn(min = 48.dp).padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(painterResource(R.drawable.shiye_sparkle), null, Modifier.size(15.dp), tint = colors.pine)
                    Text(text, fontSize = 13.sp, lineHeight = 19.sp, color = colors.ink)
                }
            }
        }
    }
}

private fun recentSearches(store: Store): List<String> = runCatching {
    val values = JSONArray(store.get("recent_searches"))
    (0 until values.length()).map { values.getString(it) }
}.getOrDefault(emptyList())
