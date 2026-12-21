package app.shiye.mobile

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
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

@Composable
fun ConversationPage(store: Store, network: Network, record: JSONObject, queue: List<Pending>, revision: Long,
                     show: (String) -> Unit, go: (String) -> Unit, sync: () -> Unit) {
    val context = LocalContext.current
    val id = record.str("id")
    val skill = record.str("skill")
    var draft by rememberSaveable(id) { mutableStateOf(store.get("reply_draft:$id")) }
    var replyAttachments by remember(id) { mutableStateOf(emptyList<DraftAttachment>()) }
    var attachMenuOpen by remember(id) { mutableStateOf(false) }
    var pendingCameraFile by remember(id) { mutableStateOf<File?>(null) }
    var problem by rememberSaveable(id) { mutableStateOf("") }
    val selection = record.str("read_paragraph_id")
    val rows = remember(id, revision) {
        val remote = store.readPrefix("message:$id:")
        val seen = remote.mapTo(hashSetOf()) { it.str("id") }
        (remote + store.readPrefix("local_message:$id:").filter { it.str("id") !in seen })
            .sortedWith(compareBy<JSONObject> { it.optLong("seq", Long.MAX_VALUE) }.thenBy { it.str("created_at") })
    }
    val pending = queue.filter { it.target == id && it.kind in listOf("message", "skill", "message_retry") }
    val generating = pending.isNotEmpty() || rows.lastOrNull()?.str("status") in listOf("queued", "running")
    val scope = rememberCoroutineScope()
    val scrollState = rememberScrollState()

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
                    replyAttachments = replyAttachments + att
                    attachMenuOpen = false
                }
                .onFailure { show(it.message ?: "拍照保存失败。") }
        }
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
    Column(Modifier.fillMaxSize()) {
        Column(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(scrollState)
                .padding(horizontal = 24.dp)
                .padding(top = 20.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Title(record.str("title"))
            if (skill.isNotBlank()) Actions {
                Meta("只使用当前记录")
                Secondary("退出 Skill") {
                    network.queue("DELETE", "/items/$id/skill", null, id, "skill_exit", record.copy().put("skill", ""))
                    sync(); show("Skill 已退出，历史保留。")
                }
                Secondary("整理阶段结论", !generating) { startSkill(store, network, record, "conclusion"); sync() }
            }
            if (rows.isEmpty()) Meta("原话和本条对话会保留在这条记录里。")
            if (problem.isNotBlank()) Meta(problem, true)
            rows.forEach { row ->
                val own = row.str("role") == "user"
                Panel(row.str("status") == "failed") {
                    Meta(if (own) "我" else when (row.str("skill_id")) {
                        "grill_me" -> "拾页 / Grill Me"
                        "value_feasibility" -> "拾页 / 价值与可行性"
                        "conclusion" -> "拾页 / 阶段结论"
                        else -> "拾页"
                    })
                    val text = row.str("text")
                    val status = row.str("status")
                    val rowAtts = row.objects("attachments")
                    if (text.isNotBlank()) Text(text)
                    if (rowAtts.isNotEmpty()) {
                        AttachmentsGallery(rowAtts, store, network, show)
                    }
                    if (status in listOf("queued", "running") && text.isBlank()) {
                        if (status == "running" && network.paired) LinearProgressIndicator(Modifier.fillMaxWidth())
                        Meta(if (network.paired) "正在等待生成" else "已加入待传队列，配对后继续")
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
                    if (!own && status == "succeeded" && text.isNotBlank()) TextButton({
                        go("memory:$id/message|${row.str("id")}")
                    }, Modifier.heightIn(min = 48.dp)) { Text("精选该回复") }
                }
            }
            pending.firstOrNull { it.error.isNotBlank() }?.let {
                Meta(it.error, true)
                Secondary("查看待传队列") { go("sync") }
            }
        }

        // Docked WeChat-style bottom composer bar
        val palette = ShiyePalette
        val latestAssistantId = rows.lastOrNull()?.takeIf { it.str("role") == "assistant" }?.str("id").orEmpty()
        val canCancel = generating && pending.isEmpty() && latestAssistantId.isNotBlank()
        Column(Modifier.fillMaxWidth().background(palette.composerBar)) {
            HorizontalDivider(thickness = 0.5.dp, color = palette.rule)
            if (selection.isNotBlank()) {
                Text(
                    "本次附上已标记的原文段落",
                    color = palette.pine,
                    style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.padding(horizontal = 12.dp).padding(top = 6.dp)
                )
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
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 10.dp, vertical = 8.dp),
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Box(
                    Modifier
                        .size(36.dp)
                        .clip(CircleShape)
                        .border(1.2.dp, if (attachMenuOpen || replyAttachments.isNotEmpty()) palette.pine else palette.ink, CircleShape)
                        .clickable(enabled = !generating, role = Role.Button) { attachMenuOpen = !attachMenuOpen },
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        if (attachMenuOpen) "×" else "+",
                        color = if (attachMenuOpen || replyAttachments.isNotEmpty()) palette.pine else palette.ink,
                        style = MaterialTheme.typography.titleMedium
                    )
                }
                WeChatComposerInput(
                    value = draft,
                    onValueChange = { draft = it; store.set("reply_draft:$id", it) },
                    placeholder = if (skill == "grill_me") "回答这个问题…" else "继续这条对话…",
                    contentDescription = if (skill == "grill_me") "回答这个问题" else "继续这条对话",
                    enabled = !generating,
                    onSubmit = ::sendReply,
                    modifier = Modifier.weight(1f)
                )
                if (canCancel) {
                    Box(
                        Modifier
                            .height(36.dp)
                            .widthIn(min = 56.dp)
                            .clip(RoundedCornerShape(6.dp))
                            .background(palette.warm)
                            .border(0.5.dp, palette.rust.copy(alpha = 0.5f), RoundedCornerShape(6.dp))
                            .clickable(role = Role.Button) {
                                network.queue("POST", "/messages/$latestAssistantId/cancel", json(), id, "message_retry")
                                sync()
                            }
                            .padding(horizontal = 12.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text("停止", color = palette.rust, style = MaterialTheme.typography.labelLarge)
                    }
                } else {
                    WeChatSendButton(
                        label = "发送",
                        enabled = (draft.isNotBlank() || replyAttachments.isNotEmpty()) && !generating,
                        busy = generating,
                        onClick = ::sendReply
                    )
                }
            }
            AnimatedVisibility(visible = attachMenuOpen) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Secondary("相册", !generating) {
                        photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                    }
                    Secondary("拍照", !generating) {
                        runCatching {
                            val (file, uri) = MediaImport.createCameraTarget(context)
                            pendingCameraFile = file
                            cameraLauncher.launch(uri)
                        }.onFailure { show("无法启动相机。") }
                    }
                    Secondary("文件", !generating) {
                        filePicker.launch(arrayOf("*/*"))
                    }
                }
            }
        }
    }
}

@Composable
fun SearchPage(store: Store, network: Network, records: List<JSONObject>, revision: Long, show: (String) -> Unit,
               go: (String) -> Unit, sync: () -> Unit) {
    val scope = rememberCoroutineScope()
    var query by rememberSaveable { mutableStateOf("") }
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
    ScrollPage {
        Field(query, { query = it; remoteHits = emptyList(); remoteError = "" }, "搜索记录，或问一个问题", 2)
        if (query.isNotBlank() && knowledge.isNotEmpty()) {
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(
                value = includeKnowledge && canReadKnowledge, enabled = canReadKnowledge,
                role = Role.Checkbox, onValueChange = { includeKnowledge = it }
            ), verticalAlignment = Alignment.CenterVertically) {
                Checkbox(checked = includeKnowledge && canReadKnowledge, onCheckedChange = null, enabled = canReadKnowledge)
                Column(Modifier.padding(start = 12.dp)) {
                    Text("问答时同时查阅已连接的知识库")
                    if (!canReadKnowledge) Meta("知识库暂不可读，仍可查询拾页历史。")
                }
            }
        }
        Actions {
            Secondary("搜索全部记录", query.isNotBlank() && !working) {
                if (!network.paired) {
                    remoteError = "当前显示本机搜索结果。"
                } else scope.launch {
                    working = true
                    val text = query.trim()
                    runCatching { network.get("/search?q=${Network.encode(text)}&mode=hybrid&archived=all&limit=20") }
                        .onSuccess { if (query.trim() == text) remoteHits = it.objects("hits") }
                        .onFailure { remoteError = "服务器搜索暂不可用，继续显示本机结果。" }
                    working = false
                }
            }
            Secondary("跨历史问答", query.isNotBlank()) {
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
                    else -> Meta(if (network.paired) "等待问答结果" else "问题已保存在本机，配对后发送")
                }
                store.pending().firstOrNull { it.target == questionId && it.error.isNotBlank() }?.let {
                    Meta(it.error, true)
                    Secondary("查看待传队列") { go("sync") }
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
            Section("搜索结果")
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
