package app.fubiao.mobile.sunset

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

private val LinkFlush = Modifier.offset(x = (-8).dp)

@OptIn(ExperimentalLayoutApi::class)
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
            "submitted_text" to previewText, "submitted_targets" to JSONArray(previewTargets),
            "edited" to (edited != null && edited != sourceText)).toString()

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

    TidePage(app, "知识库", { if (!submitting) { writer.edit(editor(), immediately = true); app.back() } }) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(top = 4.dp, bottom = 32.dp)) {
            Words(pageTitle, 24f, Modifier.padding(bottom = 16.dp).semantics { heading() }, color = tones.ink, medium = true, line = 34f / 24f)
            val shownTitle = draft.str("title").takeIf { !changeable || aligned }.orEmpty().ifBlank { title }
            val userWords = !question && (replyId == null || reply?.str("role") == "user") && record?.str("type") != "article"
            if (editing && changeable) {
                if (shownTitle.isNotBlank()) Words(shownTitle, 20f, Modifier.padding(bottom = 12.dp), color = tones.ink, medium = true, line = 1.5f)
                TideField(text, { edited = it; saveEditor() }, "要写入的内容",
                    Modifier.fillMaxWidth().semantics { contentDescription = "要写入的内容" }, singleLine = false, maxLines = Int.MAX_VALUE)
                TideLink("看修改后的内容", LinkFlush) { editing = false }
            } else {
                // 用户的原话放薄荷卡，别处摘来的放雾灰卡。
                TintCard(if (userWords) Tint.Mint else Tint.Field) {
                    if (shownTitle.isNotBlank()) Words(shownTitle, 20f, Modifier.padding(bottom = 8.dp), color = tones.ink, medium = true, line = 1.5f)
                    val shownText = draft.str("text").takeIf { !changeable && status.isNotBlank() } ?: text
                    if (shownText.isBlank()) Say("还没有可写入的内容", 16.5f, color = tones.sub)
                    else shownText.split(Regex("\n[ \t]*\n")).forEachIndexed { index, paragraph ->
                        if (index > 0) Gap(8.dp)
                        Words(paragraph)
                    }
                }
                if (changeable) TideLink("改几个字", LinkFlush.padding(top = 4.dp)) { editing = true }
            }
            SectionTitle("写到", Modifier.padding(top = 20.dp, bottom = 8.dp))
            TideGroup {
                listOf("obsidian" to "Obsidian", "basic_memory" to "Basic Memory").forEachIndexed { index, (key, name) ->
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
                    if (index > 0) Spacer(Modifier.fillMaxWidth().height(1.dp).background(tones.line))
                    Row(Modifier.fillMaxWidth().heightIn(min = 60.dp)
                        .toggleable(value = selected, enabled = changeable && key in available,
                            role = Role.Checkbox) { next ->
                            selectedTargets = if (next) targets + key else targets - key
                            diffOpen = false
                            saveEditor()
                        }.padding(horizontal = 14.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Box(Modifier.padding(top = 7.dp).size(9.dp).clip(CircleShape)
                            .background(if (selected) tones.teal else tones.grab))
                        Column(Modifier.weight(1f)) {
                            Say(name, 15f, strong = true, line = 22f / 15f)
                            Say(detail, 13.5f, color = tones.sub, line = 20f / 13.5f)
                            if (!changeable) write?.let { MemoryWrite(it) }
                        }
                    }
                }
            }
            if (aligned && status == "draft" && previews.isNotEmpty()) {
                targets.mapNotNull { previews[it]?.optJSONObject("error")?.str("message") }
                    .filter(String::isNotBlank).forEach { Say(it, 13.5f, Modifier.padding(top = 8.dp), color = tones.rust) }
                TideLink(if (diffOpen) "收起预览" else "看来源和文件预览", LinkFlush.padding(top = 4.dp)) { diffOpen = !diffOpen }
                if (diffOpen) {
                    draft.objects("sources").forEach { source ->
                        val title = source.str("title")
                        if (title.isBlank()) Say("来源记录", 13.5f, strong = true)
                        else Words(title, 14.5f, color = tones.ink, medium = true, line = 22f / 14.5f)
                        if (source.str("quote").isNotBlank()) Words(source.str("quote"), 14.5f, line = 22f / 14.5f)
                    }
                    targets.forEach { target ->
                        previews[target]?.let { preview ->
                            TintCard(Tint.Field, Modifier.padding(top = 8.dp)) {
                                Say(preview.str("path"), 13.5f, strong = true)
                                Say(preview.str("diff").ifBlank { "没有文件变更可预览。" }, 13.5f, color = tones.sub)
                            }
                        }
                    }
                }
            }
            val localError = problem.ifBlank { writer.error }
            if (localError.isNotBlank()) Say(localError, 13.5f, Modifier.padding(top = 8.dp), color = tones.rust)
            if (warning.isNotBlank()) Say(warning, 13.5f, Modifier.padding(top = 8.dp), color = tones.rust)
            pending.firstOrNull { it.error.isNotBlank() }?.let { failed ->
                TintCard(Tint.Error, Modifier.padding(top = 12.dp)) {
                    Say(failed.error, 14.5f, color = tones.rust, line = 22f / 14.5f)
                    FlowRow(LinkFlush, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        TideLink("重试", enabled = app.online && app.data.paired) {
                            app.scope.launch { app.network.sync(manual = true) }
                        }
                        TideLink("看待传内容", arrow = true) { app.go("pending") }
                    }
                }
            }

            if (changeable) {
                val connected = app.data.paired && app.online
                val confirm = aligned && status == "draft" && hashes != null && warning.isBlank()
                TidePair("先不放", if (confirm) "放进去" else "核对写入预览", {
                    queue("POST", "/knowledge/drafts/$draftId/cancel", draftId,
                        body = if (status == "draft") json() else null, nextEditor = "") {
                        app.back()
                    }
                }, {
                    if (confirm) {
                        queue("POST", "/knowledge/drafts/$draftId/confirm", draftId, json(
                            "base_version" to draft.optLong("version"), "content_hashes" to hashes))
                    } else preview()
                }, Modifier.padding(top = 20.dp), enabled = connected && writable && sourceAvailable && text.isNotBlank() && !editing)
                val note = when {
                    !sourceAvailable -> "找不到来源，暂时不能写入。"
                    !app.data.paired -> "先存本机，连上服务器后可以核对写入预览。"
                    !app.online -> "离线，连上网再核对写入预览。"
                    targets.isEmpty() -> "先选一处要写入的知识库。"
                    !writable -> "所选知识库暂时不能写入。"
                    else -> "点「放进去」之前，什么都不会写。"
                }
                Say(note, 13.5f, Modifier.padding(top = 12.dp), color = tones.sub, line = 20f / 13.5f)
                if (!app.data.paired) TideLink("连接服务器", LinkFlush, arrow = true) { app.go("scan") }
            } else {
                val label = when {
                    pending.isNotEmpty() && !app.data.paired -> "等连上服务器再继续"
                    pending.any { it.error.isNotBlank() } -> "操作未完成，摘录还在。"
                    else -> memoryStatus(status, pending.map { it.payload.str("path") }, app.online)
                }
                if (label.isNotBlank()) Say(label, 15f, Modifier.padding(top = 16.dp),
                    color = if (status in setOf("failed", "partial")) tones.rust else tones.sub)
                FlowRow(LinkFlush.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (pending.isNotEmpty() && !app.data.paired) TideLink("连接服务器", arrow = true) { app.go("scan") }
                    if (pending.isEmpty() && status in setOf("failed", "partial")) TideLink("重试失败的目标") {
                        queue("POST", "/knowledge/drafts/$draftId/retry", draftId)
                    }
                    if (pending.isEmpty() && writes.any { it.str("status") == "written" }) TideLink("撤回已写入副本") { withdrawing = true }
                }
            }
        }
    }
    if (withdrawing) TideSheet("撤回知识库里的副本？", { withdrawing = false }) {
        Say("在知识库里改过的文件会保留。")
        if (problem.isNotBlank()) Say(problem, 13.5f, color = tones.rust)
        TidePair("先留着", "撤回副本", { withdrawing = false },
            { queue("POST", "/knowledge/drafts/$draftId/withdraw", draftId) { withdrawing = false } }, enabled = !submitting)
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
    Say(error.ifBlank { label }, 13.5f, reveal, color = when (state) {
        "written", "withdrawn" -> tones.good
        "failed", "conflict" -> tones.rust
        else -> tones.sub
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
