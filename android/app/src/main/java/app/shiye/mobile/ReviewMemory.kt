package app.shiye.mobile

import androidx.compose.foundation.layout.*
import java.time.ZoneId
import java.time.LocalDate
import androidx.compose.ui.unit.sp
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.draw.clip
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.Icons
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.clickable
import androidx.compose.foundation.border
import androidx.compose.foundation.background
import androidx.compose.foundation.BorderStroke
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
    val (label, tint) = when (kind) {
        "unconfirmed_task" -> "时间待确认" to colors.orangeText
        "undated_task" -> "还没有日期" to colors.blue
        "relation" -> "关联发现" to colors.violet
        else -> "回看记录" to colors.pine
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
        Box(Modifier.size(7.dp).clip(CircleShape).background(if (kind == "unconfirmed_task") colors.orange else tint))
        Text(label, color = tint, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun ReviewCard(warm: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    val colors = ShiyePalette
    val shape = RoundedCornerShape(18.dp)
    Column(
        Modifier.fillMaxWidth().clip(shape).background(if (warm) colors.warm else colors.composerSurface)
            .border(1.dp, if (warm) colors.warmRule else colors.rule, shape).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
        content = content
    )
}

@Composable
private fun CardTitle(text: String, open: () -> Unit) = Text(
    text, Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "打开记录", onClick = open),
    fontSize = 15.sp, fontWeight = FontWeight.SemiBold, lineHeight = 21.sp, color = ShiyePalette.ink,
    maxLines = 2, overflow = TextOverflow.Ellipsis
)

@Composable
private fun CardButtons(content: @Composable RowScope.() -> Unit) =
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), content = content)

@Composable
private fun RowScope.CardButton(label: String, primary: Boolean = false, action: () -> Unit) {
    val colors = ShiyePalette
    val modifier = Modifier.weight(1f)
    val padding = PaddingValues(horizontal = 8.dp, vertical = 6.dp)
    if (primary) Button(action, modifier, contentPadding = padding,
        colors = ButtonDefaults.buttonColors(containerColor = colors.pine, contentColor = colors.onPine)) { Text(label) }
    else OutlinedButton(action, modifier, contentPadding = padding, border = BorderStroke(1.dp, colors.rule)) { Text(label) }
}

/** 当天在回顾里做过什么，清空后用来收尾。 */
private fun tallyKey(): String = "review_tally:" + LocalDate.now()

private fun tally(store: Store, confirmed: Int = 0, seen: String = "") {
    val value = cached(store, tallyKey())
    val cards = value.optJSONArray("seen") ?: JSONArray()
    if (seen.isNotBlank() && (0 until cards.length()).none { cards.optString(it) == seen }) cards.put(seen)
    store.set(tallyKey(), json("confirmed" to value.optInt("confirmed") + confirmed, "seen" to cards).toString())
}

@Composable
private fun Cleared(store: Store, records: List<JSONObject>, enabled: Boolean) {
    val colors = ShiyePalette
    val value = cached(store, tallyKey())
    val confirmed = value.optInt("confirmed")
    val seen = value.optJSONArray("seen")?.length() ?: 0
    val worked = confirmed + seen > 0
    val tomorrow = LocalDate.now().plusDays(1)
    val next = records.filter {
        it.openTask() && !it.optBoolean("archived") && it.str("reminder_state") == "scheduled" &&
            instantOf(it.str("remind_at"))?.atZone(ZoneId.systemDefault())?.toLocalDate() == tomorrow
    }.sortedBy { epoch(it.str("remind_at")) }
    val shape = RoundedCornerShape(20.dp)
    Box(Modifier.fillMaxWidth().clip(shape).background(colors.composerSurface).border(1.dp, colors.rule, shape)) {
        if (enabled && LocalDensity.current.fontScale <= 1.15f) DistantHills(true, Modifier.matchParentSize().padding(1.dp))
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(top = 36.dp, bottom = 96.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.size(64.dp).clip(CircleShape).background(colors.moss), contentAlignment = Alignment.Center) {
                Icon(painterResource(R.drawable.shiye_check), null, Modifier.size(28.dp), tint = colors.pine)
            }
            Text(if (enabled) "今天都清了" else "今日回顾已暂停",
                fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 24.sp, color = colors.pine,
                textAlign = TextAlign.Center)
            if (enabled && worked) Meta(listOfNotNull(
                "确认了 $confirmed 个时间".takeIf { confirmed > 0 }, "看过 $seen 条关联".takeIf { seen > 0 }
            ).joinToString("，"))
            next.firstOrNull()?.let {
                Text("明天还有 ${next.size} 件事：${it.str("title")}", fontSize = 13.sp, fontWeight = FontWeight.Medium,
                    color = colors.ink, textAlign = TextAlign.Center)
            }
        }
    }
}

/** 今天要看的内容。首页入口和回顾页用同一份，数量才对得上。 */
internal class ReviewPlan(val enabled: Boolean, val due: List<JSONObject>, val cards: List<JSONObject>, val local: List<JSONObject>) {
    val count: Int get() = due.size + cards.size + local.size
}

internal fun reviewPlan(store: Store, records: List<JSONObject>, time: Long): ReviewPlan {
    val review = cached(store, "review")
    val due = records.filter {
        it.active() && !it.optBoolean("archived") && (epoch(it.str("remind_at")) ?: Long.MAX_VALUE) <= time
    }
    if (store.get("review_enabled") == "false" || !review.optBoolean("enabled", true)) {
        return ReviewPlan(false, due, emptyList(), emptyList())
    }
    fun snoozed(id: String): Boolean = (epoch(store.get("review_snooze:$id")) ?: 0L) > time
    val availableCards = review.objects("cards").filter {
        val local = cached(store, "review_action:${it.str("id")}")
        local.str("status") !in listOf("dismissed", "done") &&
            (epoch(local.str("snoozed_until")) ?: 0) <= time &&
            it.objects("items").all { item ->
                val id = item.str("item_id")
                val localRecord = store.record(id)
                localRecord == null || (localRecord.str("deleted_at").isBlank() && (it.str("kind") == "relation"
                    || (!localRecord.optBoolean("archived") && !snoozed(id) && localRecord.str("reminder_state") in listOf("unscheduled", "proposed"))))
            }
    }
    val taskKinds = setOf("undated_task", "unconfirmed_task")
    val taskCards = availableCards.filter { it.str("kind") in taskKinds }.take(3)
    val covered = taskCards.flatMap { it.objects("items").map { row -> row.str("item_id") } }.toSet()
    val local = records.filter { it.str("id") !in covered && it.str("deleted_at").isBlank() && !it.optBoolean("archived") &&
        it.str("type") == "task" && it.str("reminder_state") in listOf("unscheduled", "proposed") &&
        (epoch(it.str("review_after")) ?: 0L) <= time && !snoozed(it.str("id")) }.take(3 - taskCards.size)
    val cards = taskCards + availableCards.filter { it.str("kind") !in taskKinds }.take(3 - taskCards.size - local.size)
    return ReviewPlan(true, due, cards, local)
}

@Composable
internal fun ReviewPage(store: Store, network: Network, records: List<JSONObject>, show: (String) -> Unit,
                        go: (String) -> Unit, sync: () -> Unit, scheduled: (String) -> Unit,
                        complete: (JSONObject) -> Unit, snooze: (JSONObject) -> Unit) {
    val context = LocalContext.current
    val colors = ShiyePalette
    val now = rememberNow()
    val plan = reviewPlan(store, records, now.toEpochMilli())
    val enabled = plan.enabled
    val due = plan.due
    val activeCards = plan.cards
    val local = plan.local
    fun open(item: JSONObject) {
        val id = item.str("item_id")
        if (item.str("paragraph_id").isNotBlank()) {
            go("snapshot:$id/${item.str("snapshot_id")}|${item.str("paragraph_id")}")
        } else go("detail:$id")
    }
    fun confirm(item: JSONObject, value: String) {
        val latest = store.record(item.str("id")) ?: item
        runCatching { Reminders.update(context, latest, "confirmed", value, recordZone(latest).id) }
            .onSuccess { tally(store, confirmed = 1); sync(); scheduled(value) }
            .onFailure { show(it.message ?: "保存提醒失败。") }
    }
    var timing by rememberSaveable { mutableStateOf("") }
    records.firstOrNull { it.str("id") == timing }?.let { item ->
        TimeSheet(recordZone(item).id, item.str("proposed_at"), confirm = { value ->
            timing = ""
            confirm(item, value)
        }, dismiss = { timing = "" })
    }
    fun postpone(card: JSONObject, dismiss: Boolean) {
        val id = card.str("id")
        val until = if (dismiss) "" else ZonedDateTime.now().plusDays(1).toInstant().toString()
        if (!dismiss) card.objects("items").forEach { store.set("review_snooze:${it.str("item_id")}", until) }
        else tally(store, seen = id)
        store.set("review_action:$id", card.copy().put("snoozed_until", until)
            .put("status", if (dismiss) "dismissed" else "snoozed").toString())
        network.queue("POST", "/review/cards/$id/action", json(
            "action" to if (dismiss) "dismiss" else "snooze", "until" to until.ifBlank { null }
        ), id, "review")
        sync()
    }

    /** 待办的时间卡：有建议时间时一步拍板。 */
    @Composable
    fun TaskCard(kind: String, title: String, reason: String, record: JSONObject?, later: () -> Unit, open: () -> Unit) {
        ReviewCard {
            ReviewHeading(kind)
            CardTitle(title, open)
            val suggested = record?.takeIf { it.str("reminder_state") == "proposed" }
                ?.let { instantOf(it.str("proposed_at")) }?.takeIf { it.isAfter(now) }
            val note = if (record != null && suggested != null) dueOf(record, now).text
                else record?.str("proposed_note").orEmpty().ifBlank { reason }
            if (note.isNotBlank()) Text(note, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                color = if (suggested != null) colors.orangeText else colors.quiet)
            CardButtons {
                if (record != null) {
                    if (suggested != null) CardButton("确认时间", primary = true) { confirm(record, record.str("proposed_at")) }
                    CardButton(if (suggested != null) "换个时间" else "补时间", primary = suggested == null) {
                        timing = record.str("id")
                    }
                }
                CardButton("明天再看", action = later)
            }
        }
    }

    val count = plan.count
    Column(Modifier.fillMaxSize()) {
        Column(
            Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)
                .padding(top = 14.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Meta(displayTime(now(), pattern = "M 月 d 日 EEEE") + if (count > 0) " · $count 项" else "")
            due.forEach { item ->
                ReviewCard(warm = true) {
                    CardTitle(item.str("title")) { go("detail:${item.str("id")}") }
                    Text(dueOf(item, now).text, fontSize = 12.sp, color = colors.orangeText)
                    CardButtons {
                        CardButton("完成", primary = true) { complete(item) }
                        CardButton("一小时后") { snooze(item) }
                    }
                }
            }
            run {
                activeCards.forEach { card ->
                    val first = card.objects("items").firstOrNull()
                    val record = first?.str("item_id")?.let(store::record)
                    if (card.str("kind") != "relation" && first != null) {
                        TaskCard(card.str("kind"), first.str("title"), card.str("reason"),
                            record?.takeIf { it.str("type") == "task" }, { postpone(card, false) }) { open(first) }
                    } else ReviewCard {
                        ReviewHeading(card.str("kind"))
                        Text(card.str("insight").ifBlank { card.str("reason") }, fontSize = 16.sp, lineHeight = 24.sp,
                            fontWeight = FontWeight.SemiBold, color = colors.ink)
                        card.objects("items").forEach { item ->
                            Row(
                                Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(colors.moss)
                                    .clickable(role = Role.Button) { tally(store, seen = card.str("id")); open(item) }
                                    .heightIn(min = 44.dp).padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Text(item.str("title"), Modifier.weight(1f), fontSize = 13.sp, color = colors.ink,
                                    maxLines = 2, overflow = TextOverflow.Ellipsis)
                                Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(16.dp), tint = colors.quiet)
                            }
                        }
                        Text("略过这条关联", Modifier.clickable(role = Role.Button) { postpone(card, true) }
                            .heightIn(min = 36.dp).wrapContentHeight(), fontSize = 13.sp, color = colors.quiet)
                    }
                }
                local.forEach { item ->
                    val title = item.str("title")
                    TaskCard(
                        if (item.str("reminder_state") == "proposed") "unconfirmed_task" else "undated_task", title,
                        item.str("original_text").takeUnless { it.trim() == title }.orEmpty(), item,
                        { store.set("review_snooze:${item.str("id")}", ZonedDateTime.now().plusDays(1).toInstant().toString()) }
                    ) { go("detail:${item.str("id")}") }
                }
            }
            if (count == 0) Cleared(store, records, enabled)
        }
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            if (count == 0) Button({ go("inbox") }, Modifier.fillMaxWidth().heightIn(min = 50.dp)) { Text("回到收件箱") }
            TextButton({
                store.set("review_enabled", if (store.get("review_enabled") == "false") "true" else "false")
            }) { Text(if (store.get("review_enabled") != "false") "暂停本机回顾" else "恢复本机回顾", color = colors.quiet, fontSize = 13.sp) }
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
    var help by remember { mutableStateOf(false) }
    val unconfigured = network.paired && capabilities.isNotEmpty() && capabilities.none { it.optBoolean("writable") } &&
        status in listOf("", "draft", "cancelled")
    if (help) AlertDialog(
        onDismissRequest = { help = false },
        title = { Text("连接知识库") },
        text = {
            Text("在服务器的 .env 里配置后重启服务，任选一种：\n\n" +
                "Obsidian\nSHIYE_OBSIDIAN_VAULT\nSHIYE_OBSIDIAN_FOLDER\n\n" +
                "Basic Memory\nSHIYE_BASIC_MEMORY_PROJECT\nSHIYE_BASIC_MEMORY_CONFIG_DIR\nSHIYE_BASIC_MEMORY_FOLDER",
                Modifier.verticalScroll(rememberScrollState()))
        },
        confirmButton = { TextButton({ help = false }) { Text("知道了") } }
    )
    ScrollPage {
        Title("拟写入的摘录")
        Field(excerpt, { excerpt = it; saveEditor() }, "摘录内容", 5)
        if (sourceName.isNotBlank()) Meta("来源 · $sourceName")
        if (question) questionData.objects("citations").forEach { Meta(it.str("title") + " · " + it.str("quote")) }
        if (!question && record?.str("source_url").orEmpty().isNotBlank()) Meta(record?.str("source_url").orEmpty())
        if (unconfigured) {
            CardGroup {
                Column(Modifier.padding(vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Section("还没有连接知识库")
                    Meta("在服务器上配置 Obsidian 或 Basic Memory 后，才能把摘录写过去。")
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button({}, Modifier.weight(1f).heightIn(min = 44.dp), enabled = false,
                            contentPadding = PaddingValues(horizontal = 8.dp)) { Text("生成同步预览") }
                        OutlinedButton({ help = true }, Modifier.weight(1f).heightIn(min = 44.dp),
                            border = BorderStroke(1.dp, ShiyePalette.rule), contentPadding = PaddingValues(horizontal = 8.dp)) {
                            Text("查看配置方法")
                        }
                    }
                }
            }
            return@ScrollPage
        }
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
