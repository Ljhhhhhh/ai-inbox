package app.shiye.mobile.sunset

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.shiye.mobile.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

@Composable
internal fun MemoryPage(app: AppState, record: JSONObject?, id: String, reference: String) {
    val selection = reference.removeSuffix("|edit")
    val question = selection == "question"
    val replyId = selection.takeIf { it.startsWith("message|") }?.substringAfter('|')
    val marker = record?.str("read_paragraph_id").orEmpty()
    val savedKey = "memory_editor:$id:$selection"
    val saved = remember(savedKey) { cached(app.store, savedKey) }
    val reply = replyId?.let { cached(app.store, "message:$id:$it") }
    val questionData = if (question) cached(app.store, "question:$id") else null
    val title = if (question) questionData?.str("question").orEmpty() else record?.str("title").orEmpty()
    val sourceText = when {
        question -> questionData?.str("answer").orEmpty()
        replyId != null -> reply?.str("text").orEmpty()
        marker.isNotBlank() -> record?.objects("paragraphs")?.firstOrNull { it.str("id") == marker }?.str("text").orEmpty()
        else -> record?.let { it.str("summary").ifBlank { recordWords(it) } }.orEmpty()
    }
    var edited by rememberSaveable(savedKey) { mutableStateOf(saved.str("text").takeIf { saved.has("text") }) }
    val text = edited ?: sourceText
    var selectedTargets by rememberSaveable(savedKey) {
        mutableStateOf(memoryTargets(saved, "targets", "target"))
    }
    var draftId by rememberSaveable(savedKey) { mutableStateOf(saved.str("id")) }
    var submittedText by rememberSaveable(savedKey) { mutableStateOf(saved.str("submitted_text")) }
    var submittedTargets by rememberSaveable(savedKey) {
        mutableStateOf(memoryTargets(saved, "submitted_targets", "submitted_target"))
    }
    var editing by rememberSaveable(savedKey) { mutableStateOf(reference.endsWith("|edit")) }
    var diffOpen by rememberSaveable(savedKey) { mutableStateOf(false) }
    var withdrawing by rememberSaveable(savedKey) { mutableStateOf(false) }
    val capabilities = remember(app.data.revision) { cached(app.store, "capabilities").objects("knowledge") }
    val draft = remember(app.data.revision, draftId) { cached(app.store, "knowledge_draft:$draftId") }
    val status = draft.str("status")
    val pageTitle = when (status) {
        "synced" -> "放好了"
        "withdrawn" -> "副本撤回了"
        "partial", "failed", "writing", "withdrawing" -> "知识库写入记录"
        else -> "放进知识库前，看一眼"
    }
    val available = capabilities.filter { it.optBoolean("writable") }.map { it.str("target") }
    val targets = if (selectedTargets.isEmpty() && available.size == 1 && status.isBlank()) available else selectedTargets
    val previews = draft.objects("previews").associateBy { it.str("target") }
    val aligned = text.trim() == submittedText && targets.toSet() == submittedTargets.toSet() &&
        draft.str("text").trim() == text.trim()
    val hashes = memoryHashes(targets, previews.values.toList())
    val writes = draft.objects("writes")
    val pending = app.data.pendingOf(draftId).filter { draftId.isNotBlank() && it.kind == "memory" }
    val warning = remember(app.data.revision, draftId) { app.store.get("memory_warning:$draftId") }
    var submitting by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf("") }
    val writer = remember(app, savedKey) { TalkDraftWriter(app, savedKey) }
    val writable = targets.isNotEmpty() && targets.all { it in available }
    val changeable = status in setOf("", "draft", "cancelled") && pending.isEmpty() && !submitting
    val active = pending.isNotEmpty() || status in setOf("writing", "withdrawing")
    val sourceAvailable = if (question) questionData?.str("question").orEmpty().isNotBlank()
        else record != null && record.str("deleted_at").isBlank()

    fun editor(next: String = draftId, previewText: String = submittedText, previewTargets: List<String> = submittedTargets) =
        json("text" to (edited ?: sourceText), "targets" to JSONArray(targets), "id" to next,
            "submitted_text" to previewText, "submitted_targets" to JSONArray(previewTargets)).toString()

    fun saveEditor() { writer.edit(editor()) }

    fun queue(method: String, path: String, at: String, body: JSONObject? = json(), nextEditor: String = editor(),
              preview: Boolean = false, after: () -> Unit = {}) {
        if (submitting) return
        submitting = true
        problem = ""
        val currentEditor = editor()
        val priorStatus = status
        val priorVersion = draft.optLong("version")
        val confirm = path.endsWith("/confirm")
        app.scope.launch {
            if (writer.flush(currentEditor)) {
                app.write {
                    check(pending().none { it.kind == "memory" && it.target in setOf(draftId, at) }) {
                        "上一项知识库操作还在处理。"
                    }
                    if (draftId.isNotBlank()) {
                        val latest = cached(this, "knowledge_draft:$draftId")
                        check(latest.str("status") == priorStatus && latest.optLong("version") == priorVersion) {
                            "知识库草稿已变化，请重新核对。"
                        }
                        if (confirm) {
                            check(body != null)
                            validatedMemoryConfirmation(body, latest, targets, text, get("memory_warning:$draftId"))
                        }
                    }
                    if (preview || confirm) {
                        val allowed = cached(this, "capabilities").objects("knowledge").filter { it.optBoolean("writable") }
                            .map { it.str("target") }
                        check(targets.isNotEmpty() && targets.all { it in allowed }) { "所选知识库现在无法写入。" }
                    }
                    if (body != null) app.network.queue(method, path, body, at, "memory")
                    set(savedKey, nextEditor)
                    if (preview) set("memory_warning:$at", "")
                }.onSuccess { after() }.onFailure { problem = it.message ?: "没能存下操作，请再试一次。" }
            }
            submitting = false
        }
    }

    fun preview() {
        val update = status == "draft" && draftId.isNotBlank()
        val next = if (update) draftId else uuid()
        val selected = targets.toList()
        val previewText = text.trim()
        val body = if (update) json("base_version" to draft.optLong("version"), "text" to previewText, "targets" to JSONArray(selected))
        else json("id" to next, "title" to title.ifBlank { null }, "text" to previewText, "targets" to JSONArray(selected),
            "source" to json("item_id" to id.takeUnless { question }, "question_id" to id.takeIf { question },
                "message_id" to replyId, "paragraph_ids" to JSONArray().apply {
                    if (!question && marker.isNotBlank() && replyId == null) put(marker)
                }))
        queue(if (update) "PATCH" else "POST", "/knowledge/drafts" + if (update) "/$next" else "", next, body,
            editor(next, previewText, selected), preview = true) {
            draftId = next
            submittedText = previewText
            submittedTargets = selected
            selectedTargets = selected
            editing = false
        }
    }

    LaunchedEffect(draftId, active, app.online, app.data.paired) {
        while (draftId.isNotBlank() && active && app.online && app.data.paired) {
            app.sync()
            delay(2500)
        }
    }

    PlainPage(app) {
        Column(Modifier.fillMaxSize().imePadding()) {
            TopRow({ if (!submitting) { writer.edit(editor(), immediately = true); app.back() } }, icon = Icons.Outlined.Close, label = "关闭")
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 72.dp)) {
                Say(pageTitle, 28f,
                    Modifier.padding(horizontal = Margin).padding(top = 8.dp).semantics { heading() }, strong = true,
                    line = 42f / 28f)
                Gap(22.dp)
                SoftCard(Modifier.padding(horizontal = 20.dp), radius = 22.dp, minHeight = 250.dp,
                    padding = PaddingValues(horizontal = 18.dp, vertical = 18.dp)) {
                    val shownTitle = draft.str("title").takeIf { !changeable || aligned }.orEmpty().ifBlank { title }
                    val userWords = !question && (replyId == null || reply?.str("role") == "user") && record?.str("type") != "article"
                    if (shownTitle.isNotBlank()) {
                        Kai(shownTitle, 23f, medium = true, line = 36f / 23f)
                        Gap(22.dp)
                    }
                    if (editing && changeable) {
                        ThinkField(text, { edited = it; saveEditor() }, "要写入的内容", kai = userWords)
                        Quiet("看修改后的内容", Flush) { editing = false }
                    } else {
                        val shownText = draft.str("text").takeIf { !changeable && status.isNotBlank() } ?: text
                        if (shownText.isBlank()) Say("还没有可写入的内容", 17f, color = tones.quiet)
                        else shownText.split(Regex("\n[ \t]*\n")).forEachIndexed { index, paragraph ->
                            if (index > 0) Gap(10.dp)
                            if (userWords) Kai(paragraph, 19f, line = 31f / 19f)
                            else Say(paragraph, 19f, line = 31f / 19f)
                        }
                        if (changeable) Quiet("改几个字", Flush.padding(top = 22.dp)) { editing = true }
                    }
                }
                Column(Modifier.padding(horizontal = Margin).padding(top = 28.dp)) {
                    Heading("写到", size = 14f, lineHeight = 22f)
                    Column(Modifier.padding(top = 7.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        listOf("obsidian" to "Obsidian", "basic_memory" to "Basic Memory").forEach { (key, name) ->
                            val capability = capabilities.firstOrNull { it.str("target") == key }
                            val write = writes.firstOrNull { it.str("target") == key }
                            val selected = key in targets || write != null && !changeable
                            val preview = previews[key]
                            val path = write?.str("external_ref").orEmpty().ifBlank {
                                preview?.str("path").orEmpty().takeIf { selected && aligned }.orEmpty()
                            }
                            val location = capability?.str("location").orEmpty()
                            val why = capability?.str("reason").orEmpty()
                            val detail = when {
                                path.isNotBlank() -> path
                                key !in available -> why.ifBlank { "还没连接" }
                                location.isNotBlank() -> location
                                else -> "等待服务器确认目标"
                            }
                            Row(Modifier.fillMaxWidth().heightIn(min = 60.dp)
                                .toggleable(value = selected, enabled = changeable && key in available,
                                    role = Role.Checkbox) { next ->
                                    selectedTargets = if (next) targets + key else targets - key
                                    diffOpen = false
                                    saveEditor()
                                }.padding(vertical = 7.dp),
                                horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                                Box(Modifier.padding(start = 4.dp, top = 8.dp).size(9.dp).clip(CircleShape)
                                    .background(if (selected) tones.act else tones.far))
                                Column(Modifier.weight(1f)) {
                                    Say(name, 17f, strong = true, line = 26f / 17f)
                                    Say(detail, 14f, color = tones.quiet, line = 22f / 14f)
                                    if (!changeable) write?.let { MemoryWrite(it) }
                                }
                            }
                        }
                    }
                    if (aligned && status == "draft" && previews.isNotEmpty()) {
                        targets.mapNotNull { previews[it]?.optJSONObject("error")?.str("message") }
                            .filter(String::isNotBlank).forEach { Say(it, 14f, color = tones.rust) }
                        Quiet(if (diffOpen) "收起预览" else "看来源和文件预览", Flush) { diffOpen = !diffOpen }
                        if (diffOpen) {
                            draft.objects("sources").forEach { source ->
                                val title = source.str("title")
                                if (title.isBlank()) Say("来源记录", 14f, strong = true)
                                else Kai(title, 14f, medium = true, line = 1.6f)
                                if (source.str("quote").isNotBlank()) Kai(source.str("quote"), 15f)
                            }
                            targets.forEach { target ->
                                previews[target]?.let { preview ->
                                    Say(preview.str("path"), 14f, strong = true)
                                    Say(preview.str("diff").ifBlank { "没有文件变更可预览。" }, 14f, color = tones.quiet)
                                }
                            }
                        }
                    }
                    val localError = problem.ifBlank { writer.error }
                    if (localError.isNotBlank()) Say(localError, 14f, color = tones.rust)
                    if (warning.isNotBlank()) Say(warning, 14f, color = tones.rust)
                    pending.firstOrNull { it.error.isNotBlank() }?.let {
                        Say(it.error, 14f, color = tones.rust)
                        ActRow(Flush) {
                            Quiet("重试", enabled = app.online && app.data.paired) {
                                app.scope.launch { app.network.sync(manual = true) }
                            }
                            Quiet("看待传内容") { app.go("pending") }
                        }
                    }

                    if (changeable) {
                        val connected = app.data.paired && app.online
                        val confirm = aligned && status == "draft" && hashes != null && warning.isBlank()
                        ActRow(Modifier.padding(top = 18.dp)) {
                            Act(if (confirm) "放进去" else "核对写入预览", width = 104.dp,
                                enabled = connected && writable && sourceAvailable && text.isNotBlank() && !editing) {
                                if (confirm) {
                                    queue("POST", "/knowledge/drafts/$draftId/confirm", draftId, json(
                                        "base_version" to draft.optLong("version"), "content_hashes" to hashes))
                                } else preview()
                            }
                            Quiet("先不放") {
                                queue("POST", "/knowledge/drafts/$draftId/cancel", draftId,
                                    body = if (status == "draft") json() else null, nextEditor = "") {
                                    app.back()
                                }
                            }
                        }
                        val note = when {
                            !sourceAvailable -> "找不到来源，暂时不能写入。"
                            !app.data.paired -> "先存本机，连上服务器后可以核对写入预览。"
                            !app.online -> "离线，连上网再核对写入预览。"
                            targets.isEmpty() -> "先选一处要写入的知识库。"
                            !writable -> "所选知识库暂时不能写入。"
                            else -> "点「放进去」之前，什么都不会写。"
                        }
                        Say(note, 14f, Modifier.padding(top = 12.dp), color = tones.quiet)
                        if (!app.data.paired) Quiet("连接服务器", Flush) { app.go("scan") }
                    } else {
                        val label = when {
                            pending.isNotEmpty() && !app.data.paired -> "等连上服务器再继续"
                            pending.any { it.error.isNotBlank() } -> "操作未完成，摘录还在。"
                            else -> memoryStatus(status, pending.map { it.payload.str("path") }, app.online)
                        }
                        if (label.isNotBlank()) Say(label, 15f, Modifier.padding(top = 12.dp),
                            color = if (status in setOf("failed", "partial")) tones.rust else tones.quiet)
                        ActRow(Flush.padding(top = 12.dp)) {
                            if (pending.isNotEmpty() && !app.data.paired) Quiet("连接服务器") { app.go("scan") }
                            if (pending.isEmpty() && status in setOf("failed", "partial")) Quiet("重试失败的目标") {
                                queue("POST", "/knowledge/drafts/$draftId/retry", draftId)
                            }
                            if (pending.isEmpty() && writes.any { it.str("status") == "written" }) Quiet("撤回已写入副本") { withdrawing = true }
                        }
                    }
                }
            }
        }
    }
    if (withdrawing) Paper({ withdrawing = false }) {
        Say("撤回知识库里的副本？", 24f, Modifier.semantics { heading() }, strong = true)
        Say("在知识库里改过的文件会保留。")
        if (problem.isNotBlank()) Say(problem, 14f, color = tones.rust)
        ActRow {
            Act("撤回副本", enabled = !submitting) {
                queue("POST", "/knowledge/drafts/$draftId/withdraw", draftId) { withdrawing = false }
            }
            Quiet("先留着") { withdrawing = false }
        }
    }
}

@Composable
private fun MemoryWrite(write: JSONObject) {
    val state = write.str("status")
    val label = when (state) {
        "pending" -> "等待写入"
        "written" -> "写好了"
        "withdrawn" -> "撤回了"
        "conflict" -> "文件在知识库里改过，已保留"
        "failed" -> "写入没完成"
        else -> "暂时读不到写入状态"
    }
    val error = write.optJSONObject("error")?.str("message").orEmpty()
    val reveal = if (state in setOf("written", "failed", "conflict", "withdrawn"))
        askReveal(state, 0, AskTiming.ResultFade, AskTiming.ResultFade) else Modifier
    Say(error.ifBlank { label }, 14f, reveal, color = when (state) {
        "written", "withdrawn" -> tones.good
        "failed", "conflict" -> tones.rust
        else -> tones.quiet
    })
}

internal fun memoryPreviewMatches(text: String, target: String, submittedText: String, submittedTarget: String): Boolean =
    text.trim() == submittedText.trim() && target == submittedTarget

internal fun memoryStatus(status: String, paths: List<String>, online: Boolean): String = when {
    paths.isNotEmpty() && !online -> "等连上网再继续"
    paths.any { it.endsWith("/withdraw") } || status == "withdrawing" -> "正在撤回"
    paths.any { it.endsWith("/confirm") || it.endsWith("/retry") } -> "等待写入结果"
    paths.any { it.endsWith("/cancel") } -> "正在取消预览"
    paths.isNotEmpty() -> "正在核对写入预览"
    status == "writing" -> "正在写入知识库"
    status in setOf("synced", "withdrawn") -> ""
    status == "failed" -> "这次没写完，摘录还在。"
    status == "partial" -> "还有目标没处理完。"
    else -> "暂时读不到写入状态"
}
