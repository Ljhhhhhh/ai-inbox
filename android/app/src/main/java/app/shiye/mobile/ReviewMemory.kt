package app.shiye.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import org.json.JSONArray
import org.json.JSONObject
import java.time.ZonedDateTime

@Composable
private fun ReviewHeading(kind: String) {
    val colors = ShiyePalette
    val (icon, label, tint) = when (kind) {
        "due" -> Triple(R.drawable.shiye_alert, "提醒时间到了", colors.rust)
        "unconfirmed_task" -> Triple(R.drawable.shiye_calendar, "时间待确认", colors.rust)
        "undated_task" -> Triple(R.drawable.shiye_calendar, "还没有日期", colors.blue)
        "relation" -> Triple(R.drawable.shiye_link, "关联发现", colors.violet)
        else -> Triple(R.drawable.shiye_review, "回看记录", colors.pine)
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(painterResource(icon), null, Modifier.size(19.dp), tint = tint)
        Text(label, color = tint, style = MaterialTheme.typography.titleMedium)
    }
}

@Composable
fun ReviewPage(store: Store, network: Network, records: List<JSONObject>, show: (String) -> Unit,
               go: (String) -> Unit, sync: () -> Unit) {
    val context = LocalContext.current
    val review = cached(store, "review")
    val time = System.currentTimeMillis()
    val due = records.filter { it.active() && (epoch(it.str("remind_at")) ?: Long.MAX_VALUE) <= time }
    val enabled = store.get("review_enabled") != "false" && review.optBoolean("enabled", true)
    fun snoozed(id: String): Boolean = (epoch(store.get("review_snooze:$id")) ?: 0L) > time
    val availableCards = review.objects("cards").filter {
        val local = cached(store, "review_action:${it.str("id")}")
        local.str("status") !in listOf("dismissed", "done") &&
            (epoch(local.str("snoozed_until")) ?: 0) <= time &&
            it.objects("items").all { item ->
                val id = item.str("item_id")
                val localRecord = store.record(id)
                localRecord == null || (localRecord.str("deleted_at").isBlank() && (it.str("kind") == "relation"
                    || (!snoozed(id) && localRecord.str("reminder_state") in listOf("unscheduled", "proposed"))))
            }
    }
    val taskKinds = setOf("undated_task", "unconfirmed_task")
    val taskCards = availableCards.filter { it.str("kind") in taskKinds }.take(3)
    val covered = taskCards.flatMap { it.objects("items").map { row -> row.str("item_id") } }.toSet()
    val local = records.filter { it.str("id") !in covered && it.str("deleted_at").isBlank() && !it.optBoolean("archived") &&
        it.str("type") == "task" && it.str("reminder_state") in listOf("unscheduled", "proposed") &&
        (epoch(it.str("review_after")) ?: 0L) <= time && !snoozed(it.str("id")) }.take(3 - taskCards.size)
    val activeCards = taskCards + availableCards.filter { it.str("kind") !in taskKinds }
        .take(3 - taskCards.size - local.size)
    fun open(item: JSONObject) {
        val id = item.str("item_id")
        if (item.str("paragraph_id").isNotBlank()) {
            go("snapshot:$id/${item.str("snapshot_id")}|${item.str("paragraph_id")}")
        } else go("detail:$id")
    }
    var timing by rememberSaveable { mutableStateOf("") }
    fun setTime(item: JSONObject) { timing = item.str("id") }
    records.firstOrNull { it.str("id") == timing }?.let { item ->
        val zone = item.str("proposed_timezone").ifBlank { item.str("timezone") }
        TimeSheet(zone, item.str("proposed_at"), confirm = { value ->
            timing = ""
            runCatching { Reminders.update(context, item, "confirmed", value, zone) }
                .onFailure { show(it.message ?: "保存提醒失败。") }
        }, dismiss = { timing = "" })
    }
    fun postpone(card: JSONObject, dismiss: Boolean) {
        val id = card.str("id")
        val until = if (dismiss) "" else ZonedDateTime.now().plusDays(1).toInstant().toString()
        if (!dismiss) card.objects("items").forEach { store.set("review_snooze:${it.str("item_id")}", until) }
        store.set("review_action:$id", card.copy().put("snoozed_until", until)
            .put("status", if (dismiss) "dismissed" else "snoozed").toString())
        network.queue("POST", "/review/cards/$id/action", json(
            "action" to if (dismiss) "dismiss" else "snooze", "until" to until.ifBlank { null }
        ), id, "review")
        sync()
    }
    ScrollPage {
        Meta(displayTime(now(), pattern = "M 月 d 日 EEEE"))
        due.forEach { item -> Panel(warning = true) {
            ReviewHeading("due")
            SkillChoice(item.str("title"), displayTime(item.str("remind_at"), item.str("timezone"))) { go("detail:${item.str("id")}") }
        } }
        if (enabled) {
            activeCards.forEach { card ->
                val related = card.str("kind") == "relation"
                Panel {
                    ReviewHeading(card.str("kind"))
                    Text(card.str("insight").ifBlank { card.str("reason") })
                    card.objects("items").forEach { item -> SkillChoice(item.str("title"), item.str("quote")) { open(item) } }
                    Actions {
                        val first = card.objects("items").firstOrNull()
                        val record = first?.str("item_id")?.let(store::record)
                        if (!related && record != null && record.str("type") == "task") Secondary("补时间") { setTime(record) }
                        Secondary(if (related) "略过这条关联" else "明天再看") { postpone(card, related) }
                    }
                }
            }
            local.forEach { item ->
                Panel {
                    ReviewHeading(if (item.str("reminder_state") == "proposed") "unconfirmed_task" else "undated_task")
                    val title = item.str("title")
                    SkillChoice(title, item.str("original_text").takeUnless { it.trim() == title }.orEmpty()) { go("detail:${item.str("id")}") }
                    Actions {
                        Secondary("补时间") { setTime(item) }
                        Secondary("明天再看") {
                            store.set("review_snooze:${item.str("id")}", ZonedDateTime.now().plusDays(1).toInstant().toString())
                        }
                    }
                }
            }
        }
        if (due.isEmpty() && (!enabled || (activeCards.isEmpty() && local.isEmpty()))) {
            Title(if (enabled) "今天没有新的线索" else "今日回顾已暂停")
        }
        Secondary(if (store.get("review_enabled") != "false") "暂停本机回顾" else "恢复本机回顾") {
            store.set("review_enabled", if (store.get("review_enabled") == "false") "true" else "false")
        }
    }
}

@Composable
fun MemoryPage(store: Store, network: Network, record: JSONObject?, reference: String, selection: String, revision: Long,
               show: (String) -> Unit, sync: () -> Unit, back: () -> Unit) {
    val question = selection == "question"
    val replyId = selection.takeIf { it.startsWith("message|") }?.substringAfter('|')
    val reply = if (replyId != null) cached(store, "message:$reference:$replyId") else JSONObject()
    val questionData = if (question) cached(store, "question:$reference") else JSONObject()
    val sourceName = if (question) questionData.str("question") else record?.str("title").orEmpty()
    val marker = record?.str("read_paragraph_id").orEmpty()
    val savedKey = "memory_editor:$reference:$selection"
    val saved = remember(savedKey) { cached(store, savedKey) }
    var excerpt by rememberSaveable(savedKey) { mutableStateOf(saved.str("text").ifBlank {
        when {
            question -> questionData.str("answer")
            replyId != null -> reply.str("text")
            marker.isNotBlank() -> record?.objects("paragraphs")?.firstOrNull { it.str("id") == marker }?.str("text").orEmpty()
            else -> record?.str("summary").orEmpty().ifBlank { record?.str("body_text").orEmpty() }
                .ifBlank { record?.str("original_text").orEmpty() }
        }
    }) }
    var target by rememberSaveable(savedKey) { mutableStateOf(saved.str("target").ifBlank { "obsidian" }) }
    var draftId by rememberSaveable(savedKey) { mutableStateOf(saved.str("id")) }
    var previewText by rememberSaveable(savedKey) { mutableStateOf(saved.str("submitted_text")) }
    var previewTarget by rememberSaveable(savedKey) { mutableStateOf(saved.str("submitted_target")) }
    val capabilities = remember(revision) { cached(store, "capabilities").objects("knowledge") }
    val draft = remember(revision, draftId) { cached(store, "knowledge_draft:$draftId") }
    val status = draft.str("status")
    val preview = draft.objects("previews").firstOrNull { it.str("target") == target }
    val hash = preview?.str("content_hash").orEmpty()
    val aligned = previewText == excerpt && previewTarget == target
    val pending = remember(revision, draftId) { store.pending().filter { draftId.isNotBlank() && it.target == draftId } }
    fun saveEditor() {
        store.set(savedKey, json("text" to excerpt, "target" to target, "id" to draftId,
            "submitted_text" to previewText, "submitted_target" to previewTarget).toString())
    }
    ScrollPage {
        Title("拟写入的摘录")
        Field(excerpt, { excerpt = it; saveEditor() }, "摘录内容", 5)
        if (sourceName.isNotBlank()) Meta("来源 · $sourceName")
        if (question) questionData.objects("citations").forEach { Meta(it.str("title") + " · " + it.str("quote")) }
        if (!question && record?.str("source_url").orEmpty().isNotBlank()) Meta(record?.str("source_url").orEmpty())
        Line()
        Section("同步到哪里？")
        listOf("obsidian" to "Obsidian", "basic_memory" to "Basic Memory").forEach { (key, name) ->
            val availability = capabilities.firstOrNull { it.str("target") == key }
            Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).selectable(target == key, role = Role.RadioButton) {
                target = key
                saveEditor()
            }, verticalAlignment = Alignment.CenterVertically) {
                RadioButton(selected = target == key, onClick = null)
                Column(Modifier.padding(start = 12.dp)) {
                    Section(name)
                    Meta(availability?.str("location").orEmpty().ifBlank {
                        availability?.str("reason").orEmpty().ifBlank { "等待服务器确认目标" }
                    })
                }
            }
        }
        Meta("确认前不会写入外部知识库。同步范围为上面的摘录与来源。")
        val previewWarning = store.get("memory_warning:$draftId")
        if (previewWarning.isNotBlank()) Meta(previewWarning, true)
        pending.firstOrNull { it.error.isNotBlank() }?.let { Meta(it.error, true) }
        if (preview != null && aligned && status == "draft") {
            Panel {
                Section("待写入 · " + preview.str("path").ifBlank { target })
                if (preview.str("diff").isNotBlank()) Text(preview.str("diff"))
                val problem = preview.optJSONObject("error")?.str("message").orEmpty()
                if (problem.isNotBlank()) Meta(problem, true)
            }
        }
        if (status in listOf("synced", "writing", "partial", "failed", "withdrawn", "withdrawing")) {
            Panel {
                Section(when (status) {
                    "synced" -> "已同步到知识库"
                    "writing" -> "正在写入知识库"
                    "partial" -> "部分目标写入失败"
                    "failed" -> "写入失败，摘录仍保留"
                    "withdrawing" -> "正在撤回"
                    else -> "已撤回"
                })
                draft.objects("writes").forEach { write ->
                    Meta(write.str("external_ref").ifBlank { write.optJSONObject("error")?.str("message").orEmpty() })
                }
            }
        }
        Actions {
            Secondary("取消", pending.none { it.payload.str("path").endsWith("/confirm") }) {
                if (status == "draft") {
                    network.queue("POST", "/knowledge/drafts/$draftId/cancel", json(), draftId, "memory")
                    sync()
                }
                store.set(savedKey, "")
                back()
            }
            if (pending.isEmpty() && status in listOf("partial", "failed")) Secondary("重试失败目标") {
                network.queue("POST", "/knowledge/drafts/$draftId/retry", json(), draftId, "memory")
                sync()
            }
            if (pending.isEmpty() && status == "synced") Secondary("撤回已写入副本") {
                network.queue("POST", "/knowledge/drafts/$draftId/withdraw", json(), draftId, "memory")
                sync()
            }
        }
        if (status in listOf("", "draft", "cancelled") && (preview == null || !aligned || hash.isBlank())) {
            Primary("生成同步预览", excerpt.isNotBlank() && pending.isEmpty() && network.paired) {
                val id = draftId.takeIf { status == "draft" && it.isNotBlank() } ?: uuid()
                val targets = JSONArray().put(target)
                if (status == "draft" && id == draftId) {
                    network.queue("PATCH", "/knowledge/drafts/$id", json("base_version" to draft.optLong("version"),
                        "text" to excerpt.trim(), "targets" to targets), id, "memory")
                } else {
                    network.queue("POST", "/knowledge/drafts", json(
                        "id" to id, "title" to sourceName, "text" to excerpt.trim(), "targets" to targets,
                        "source" to json("item_id" to reference.takeUnless { question }, "question_id" to reference.takeIf { question },
                            "message_id" to replyId,
                            "paragraph_ids" to JSONArray().apply { if (marker.isNotBlank() && replyId == null) put(marker) })
                    ), id, "memory")
                }
                draftId = id
                previewText = excerpt
                previewTarget = target
                saveEditor()
                sync()
            }
            if (!network.paired) Meta("摘录草稿已存在本机。配对后可以核对同步预览。")
        }
        if (status == "draft" && aligned && hash.isNotBlank()) {
            Primary("确认同步", pending.isEmpty()) {
                store.set("memory_warning:$draftId", "")
                network.queue("POST", "/knowledge/drafts/$draftId/confirm", json(
                    "base_version" to draft.optLong("version"), "content_hashes" to json(target to hash)
                ), draftId, "memory")
                sync()
            }
        }
    }
}
