package app.fubiao.mobile.sunset

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

/** 草稿仅供编辑页恢复，保存时仍走旧版的记录和待传操作。 */
private class ReadingDraft(private val prefs: SharedPreferences, private val prefix: String) {
    private val changes = mutableStateMapOf<String, String>()
    private val baseline = mutableMapOf<String, String>()

    init {
        prefs.all.forEach { (key, value) ->
            if (key.startsWith(prefix) && value is String) {
                val field = key.removePrefix(prefix)
                if (field.startsWith("base:")) baseline[field.removePrefix("base:")] = value
                else changes[field] = value
            }
        }
    }

    fun get(field: String, fallback: String): String = changes[field] ?: fallback

    fun put(field: String, value: String, current: String) {
        val base = baseline.getOrPut(field) { current }
        changes[field] = value
        prefs.edit().putString(prefix + field, value).putString(prefix + "base:" + field, base).apply()
    }

    fun overrides(): Map<String, String> = changes.filter { (field, value) -> baseline[field] != value }

    fun conflicts(current: Map<String, String>): List<String> = overrides().keys.filter { field ->
        current[field] != baseline[field] && current[field] != changes[field]
    }

    fun clear() {
        val editor = prefs.edit()
        changes.keys.forEach { field -> editor.remove(prefix + field).remove(prefix + "base:" + field) }
        editor.apply()
    }
}

@Composable
private fun readingDraft(app: AppState, key: String): ReadingDraft = remember(app, key) {
    val prefsName = SpaceLayout.of(app.context, app.store.space).readingDraftsPrefsName
    ReadingDraft(app.context.getSharedPreferences(prefsName, Context.MODE_PRIVATE), "$key:")
}

/** 跟着光标滚：键盘升起、山脚让位后，正在写的那一行仍看得见。 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ReadingField(label: String, value: String, size: Float, minLines: Int = 1,
                         showLabel: Boolean = true, onChange: (String) -> Unit) {
    var typed by remember { mutableStateOf(TextFieldValue(value, TextRange(value.length))) }
    val field = if (typed.text == value) typed else typed.copy(text = value)
    var drawn by remember { mutableStateOf<TextLayoutResult?>(null) }
    var focused by remember { mutableStateOf(false) }
    val visible = remember { BringIntoViewRequester() }
    val place = remember { arrayOfNulls<LayoutCoordinates>(1) }
    val room = LocalTideViewportHeight.current
    LaunchedEffect(field.selection, drawn, focused, room) {
        val layout = drawn ?: return@LaunchedEffect
        if (!focused) return@LaunchedEffect
        // 键盘动画途中视口一直在变，等它停住再滚，免得按过渡尺寸滚过头。
        delay(120)
        val cursor = layout.getCursorRect(field.selection.end.coerceIn(0, layout.layoutInput.text.length))
        // 光标本来就看得见时不请求：平台会把整页滚到底，版式跟着上移。
        val box = place[0]?.takeIf { it.isAttached } ?: return@LaunchedEffect
        val shown = box.boundsInRoot()
        val top = box.positionInRoot().y
        if (top + cursor.top >= shown.top && top + cursor.bottom <= shown.bottom) return@LaunchedEffect
        visible.bringIntoView(Rect(cursor.left, cursor.top - 8f, cursor.right, cursor.bottom + 24f))
    }
    if (showLabel) Heading(label, Modifier.padding(bottom = 3.dp))
    BasicTextField(field, { typed = it; if (it.text != value) onChange(it.text) },
        Modifier.fillMaxWidth().heightIn(min = 48.dp).onFocusChanged { focused = it.isFocused }
            .semantics { contentDescription = label },
        // 首末行保留完整行高，和画板的行框一致，下面各组才不会上移。
        textStyle = sayStyle(size, tones.body, line = 1.56f).copy(
            lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None)),
        cursorBrush = SolidColor(tones.teal),
        minLines = minLines, onTextLayout = { drawn = it },
        decorationBox = { inner ->
            // 名称已经挂在输入框上，占位字再念一遍就重了。
            HintedField(if (value.isEmpty()) ({ Say(label, size, Modifier.clearAndSetSemantics {}, color = tones.hint) }) else null,
                Modifier.clip(RoundedCornerShape(16.dp)).background(tones.field).padding(12.dp)
                    .onGloballyPositioned { place[0] = it }.bringIntoViewRequester(visible), inner)
        })
}

@Composable
internal fun ManualPage(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val draft = readingDraft(app, "manual:$id")
    val pending = app.data.pendingOf(id).lastOrNull { it.kind == "manual" }
    val previous = pending?.payload?.let { it.optJSONObject("body") ?: it }
    val previousText = previous?.str("text").orEmpty()
    val previousCoverage = previous?.str("coverage").orEmpty().ifBlank { "full" }
    val text = draft.get("text", previousText)
    val coverage = draft.get("coverage", previousCoverage)
    var error by remember(id) { mutableStateOf("") }
    var busy by remember(id) { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    fun save() {
        if (busy) return
        val body = text.trim()
        fun refuse(why: String) { error = why; app.warn(why) }
        if (containsNullCharacter(body)) { refuse("正文含有空字符，请改好再存。"); return }
        if (body.codePointCount(0, body.length) > 500_000) { refuse("正文超过 50 万字，请分段后再存。"); return }
        busy = true
        // 点了存就要存完，马上返回也不取消这次写入。
        app.scope.launch {
            app.write {
                val current = liveReadingRecord(this, id)
                val outstanding = pending().filter { it.target == id && it.kind == "manual" }
                val latest = outstanding.lastOrNull()
                val request = latest?.payload?.let { it.optJSONObject("body") ?: it }
                val rejected = outstanding.filter {
                    get("pending_error:${it.id}") in setOf("validation_error", "unsupported_null_character", "needs_action")
                }
                if (latest == null || latest in rejected || request?.str("text") != body || request?.str("coverage") != coverage) {
                    action("manual", id, json("text" to body, "coverage" to coverage), localManualRecord(current, body, coverage))
                    // 新正文先入队，才移除被服务器明确拒绝的旧稿。
                    rejected.forEach { acknowledge(it) }
                }
            }.onSuccess {
                focus.clearFocus()
                draft.clear()
                if (app.route == "manual:$id") app.back()
                app.say("正文已存本机", act = null)
            }.onFailure { error = "没能保存正文，草稿还在。"; app.warn(error) }
            busy = false
        }
    }
    TidePage(app, "补充正文", { app.back() }, dock = {
        TidePrimary("保存正文", Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 6.dp),
            enabled = text.isNotBlank() && !busy, act = ::save)
    }) {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)
                .padding(top = 12.dp, bottom = 20.dp)) {
                val title = record.readTitle()
                if (title.isNotBlank()) Words(title, 24f, Modifier.semantics { heading() }, line = 1.42f)
                Gap(17.dp)
                ReadingField("粘贴或输入正文", text, 19f, minLines = 6, showLabel = false) {
                    draft.put("text", it, previousText)
                    error = ""
                }
                Heading("正文范围", Modifier.padding(top = 18.dp))
                TideChips(listOf("full", "partial"), coverage, { if (it == "full") "全部正文" else "部分正文" }) {
                    draft.put("coverage", it, previousCoverage)
                }
                Say(error.ifBlank {
                    if (app.data.paired) "先存在本机，再交给服务器提炼。" else "可先存在本机，连接服务器后再提炼。"
                }, 14f, Modifier.padding(top = 10.dp), color = if (error.isBlank()) tones.sub else tones.rust)
            }
    }
}

internal fun localManualRecord(record: JSONObject, text: String, coverage: String): JSONObject = record.copy().apply {
    val paragraphs = JSONArray()
    text.split(Regex("\\n\\s*\\n")).filter(String::isNotBlank).forEachIndexed { index, paragraph ->
        paragraphs.put(json("id" to "local-${index + 1}", "section_index" to index + 1, "text" to paragraph.trim()))
    }
    put("paragraphs", paragraphs)
    put("snapshot_id", "").put("snapshot_id_cached", "")
    put("coverage", coverage).put("summary", "").put("verdict", "").put("reading_reason", "")
    put("key_points", JSONArray()).put("assessments", JSONArray()).put("recommended_sections", JSONArray())
    put("extraction_message", if (coverage == "partial") "由你补充的部分正文。" else "")
    put("extraction_error", "").put("extraction_state", "pending")
    put("processing_error", "").put("processing_state", "queued")
    remove("processing")
    remove("extraction")
    remove("analysis")
}

private fun liveReadingRecord(store: Store, id: String): JSONObject =
    checkNotNull(store.record(id)?.takeIf { it.str("deleted_at").isBlank() }) { "这条记录已不在了。" }

private val repairableErrors = setOf("validation_error", "unsupported_null_character")

/** 被服务器永久拒收、要靠改内容才能重传的那一项。 */
internal fun rejectedInput(pending: List<Pending>, errorOf: (String) -> String): Pending? =
    pending.firstOrNull { it.kind in setOf("create", "duplicate") && errorOf("pending_error:${it.id}") in repairableErrors }

/** 修正稿的起点。新建项用本机现在的内容（含拒收后又改过的）；补记项用当时发出去的那一段。 */
internal fun repairFields(record: JSONObject, repair: Pending): Map<String, String> {
    val current = readEditFields(record)
    val request = repair.payload.optJSONObject("body")
    val fields = if (repair.kind == "duplicate") current + mapOf(
        "title" to (request?.str("title") ?: record.str("title")),
        "body_text" to (request?.str("text") ?: repair.payload.str("original_text")),
        // 还没冻结请求时，备注取这次收录的，不能拿原记录的顶上。
        "note" to (request?.str("note") ?: repair.payload.str("note"))
    ) else current
    return fields.mapValues { it.value.replace('\u0000', '\uFFFD') }
}

private val editFieldLabels = mapOf("title" to "标题", "body_text" to "记录文字", "note" to "备注", "type" to "类型")

internal fun readEditFields(record: JSONObject): Map<String, String> = mapOf(
    "title" to record.str("title"),
    "body_text" to if (record.has("body_text")) record.str("body_text") else record.str("original_text").ifBlank { record.str("transcript") },
    "note" to record.str("note"),
    "type" to Kind.from(record.str("type")).name
)

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun EditPage(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val focus = LocalFocusManager.current
    // 进页时定下是改记录还是改被拒收的同步稿；两种草稿分开存，中途不换。
    val rejected = remember(id) { rejectedInput(app.data.pendingOf(id), app.store::get) }
    val repairRoute = remember(id) { app.route == "edit:$id/repair" || rejected != null }
    val repair = rejected
    val initial = if (repair != null) repairFields(record, repair) else readEditFields(record)
    val draft = readingDraft(app, "edit:$id${repair?.let { ":${it.id}" }.orEmpty()}")
    var details by rememberSaveable(id, repairRoute) { mutableStateOf(repairRoute || initial.getValue("type") == Kind.article.name) }
    var error by remember(id) { mutableStateOf("") }
    var conflict by remember(id) { mutableStateOf<Map<String, String>?>(null) }
    val edits = draft.overrides()
    val type = Kind.from(draft.get("type", initial.getValue("type")))
    val label = if (repairRoute) "修正同步稿" else "改这一页"
    var saved by remember(id) { mutableStateOf(false) }
    var busy by remember(id) { mutableStateOf(false) }

    /** 返回 true 表示已提交到本机；null 表示要先让用户看冲突。 */
    suspend fun save(confirmed: Map<String, String>?): Boolean? {
        val changes = if (repair != null) initial + draft.overrides() else draft.overrides()
        if (changes.values.any(::containsNullCharacter)) { error = "文字含有空字符，请改好再存。"; return false }
        val title = changes["title"]?.trim()
        if (title != null && title.codePointCount(0, title.length) > 500) { error = "标题最多 500 字。"; return false }
        if (listOf("body_text", "note").mapNotNull(changes::get).any { it.codePointCount(0, it.length) > 200_000 }) {
            error = "记录文字和备注各最多 20 万字。"
            return false
        }
        var differing = emptyMap<String, String>()
        val stored = app.write(reminders = true) {
            val current = liveReadingRecord(this, id)
            if (repairRoute) {
                check(repair != null && pending().any { it.id == repair.id }) { "待修正的同步稿已变化，请返回看看。" }
                repairCreate(id, repair.id, changes.getValue("body_text"), title.orEmpty(), changes.getValue("note"))
            } else {
                val values = readEditFields(current)
                differing = draft.conflicts(values).associateWith { values.getValue(it) }
                if (differing.isNotEmpty() && confirmed != differing) return@write false
                val updated = current.copy()
                changes.forEach { (field, value) -> updated.put(field, if (field == "title") value.trim() else value) }
                // 换类型不顺带加提醒，时间要用户自己补。
                if ("type" in changes && updated.str("type") != current.str("type")) {
                    updated.put("type_source", "user").put("reminder_state", "unscheduled")
                        .put("proposed_at", "").put("remind_at", "")
                }
                save(updated)
            }
            true
        }.getOrElse {
            error = it.message?.takeIf { repairRoute } ?: "没能保存修改，草稿还在。"
            return false
        }
        if (!stored) {
            conflict = differing
            return null
        }
        saved = true
        error = ""
        conflict = null
        draft.clear()
        focus.clearFocus()
        return true
    }

    fun submit(confirmed: Map<String, String>? = null) {
        if (saved || busy) return
        busy = true
        app.scope.launch {
            try {
                if (save(confirmed) == true) {
                    if (app.route.substringBefore('/') == "edit:$id") app.back()
                    app.say("改好了，已存本机")
                }
            } finally { busy = false }
        }
    }

    val canSetTime = !saved && record.str("type") == Kind.task.name && type == Kind.task && record.openTask()
    TidePage(app, label, { app.back() }, dock = {
        ActRow(Modifier.padding(horizontal = 20.dp, vertical = 6.dp)) {
            if (canSetTime) TideLink(if (record.active()) "换个时间" else "补个时间", TideLinkFlush) {
                focus.clearFocus()
                app.go("time:$id")
            }
            TidePrimary("保存修改", enabled = !busy && !saved && (edits.isNotEmpty() || repair != null)) { submit() }
        }
    }) {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)
                .padding(top = 12.dp, bottom = 20.dp)) {
                if (repair != null) Say((if (initial.values.any { '\uFFFD' in it }) "同步稿中的空字符用 � 标出。"
                    else "服务器没收下这条。改好再存，会重新发。") + "本机保留最初的输入。", 14f,
                    Modifier.padding(bottom = 12.dp), color = tones.sub)
                // 文章的记录文字多半只是一条链接，标题排在前面。
                val titleFirst = !repairRoute && initial.getValue("type") == Kind.article.name
                if (titleFirst) {
                    ReadingField(editFieldLabels.getValue("title"), draft.get("title", initial.getValue("title")), 25f, showLabel = false) {
                        draft.put("title", it, initial.getValue("title"))
                        error = ""
                    }
                    Gap(18.dp)
                }
                val bodyLabel = if (repair != null) "同步正文" else if (record.str("audio_id").isNotBlank()) "转写文字" else "记录文字"
                val body = draft.get("body_text", initial.getValue("body_text"))
                val bodySize = 16.5f
                ReadingField(bodyLabel, body, bodySize, minLines = if (titleFirst) 1 else 2,
                    showLabel = titleFirst || bodyLabel != "记录文字") {
                    draft.put("body_text", it, initial.getValue("body_text"))
                    error = ""
                }
                if (repair == null) {
                    Heading("这是", Modifier.padding(top = 16.dp))
                    TideChips(listOf(Kind.idea, Kind.article, Kind.task, Kind.note), type, ::kindWord) { option ->
                        draft.put("type", option.name, initial.getValue("type"))
                    }
                    if (record.active() && type != Kind.task) Say("改类型会取消这条待办的提醒。", 14f, color = tones.rust)
                    if (type == Kind.task && record.str("type") != Kind.task.name)
                        Say("存好后它是一件待办，不会自动提醒。要提醒，打开它补个时间。", 14f, color = tones.sub)
                }
                if (!details) TideLink("改标题和备注", TideLinkFlush) { details = true }
                else {
                    Gap(12.dp)
                    listOf("title", "note").filterNot { titleFirst && it == "title" }.forEach { field ->
                        ReadingField(editFieldLabels.getValue(field), draft.get(field, initial.getValue(field)), 18f) {
                            draft.put(field, it, initial.getValue(field))
                            error = ""
                        }
                        Gap(12.dp)
                    }
                }
                if (error.isNotBlank()) Say(error, 15f, color = tones.rust)
                if (repairRoute && repair == null) Say("没有需要修正的同步稿。", 15f, color = tones.sub)
            }
    }
    // 键盘可能挡着文末的说明，没存成时工具行上方再说一次。
    LaunchedEffect(error) { if (error.isNotBlank()) app.warn(error) }
    conflict?.let { current ->
        TideSheet("这页在别处改过", { conflict = null }) {
            Column(Modifier.heightIn(max = 300.dp).verticalScroll(rememberScrollState())) {
                current.forEach { (field, value) ->
                    Heading("现在的${editFieldLabels.getValue(field)}")
                    ConflictValue(field, value, Modifier.padding(bottom = 8.dp))
                    TintCard(Tint.Mint, Modifier.padding(bottom = 12.dp)) {
                        Heading("你的草稿", color = tones.teal)
                        ConflictValue(field, edits[field].orEmpty(), Modifier)
                    }
                }
            }
            TidePair("先留着", "用这份草稿", { conflict = null }, { conflict = null; submit(current) })
        }
    }
}

@Composable
private fun ConflictValue(field: String, value: String, modifier: Modifier) {
    // 类型名和「（空白）」是浮标的话。
    if (value.isBlank() || field == "type") Say(editValue(field, value), 17f, modifier, line = 1.42f)
    else Words(value, 17f, modifier)
}

private fun editValue(field: String, value: String) = when {
    value.isBlank() -> "（空白）"
    field == "type" -> kindWord(Kind.from(value))
    else -> value
}
