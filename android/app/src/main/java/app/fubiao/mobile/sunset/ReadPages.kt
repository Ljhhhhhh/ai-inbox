package app.fubiao.mobile.sunset

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.material3.Text
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.fubiao.mobile.*
import app.fubiao.mobile.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.Duration
import java.time.Instant
import java.time.ZoneId

internal enum class ReadingState { Ready, Fetching, Analyzing, NoBody, Failed, Cancelled, Stale, Local, Waiting }

internal fun readingState(record: JSONObject, paired: Boolean, queued: Boolean): ReadingState {
    val state = record.str("processing_state")
    val stage = record.optJSONObject("processing")?.str("stage").orEmpty()
    val extraction = record.str("extraction_state")
    val hasBody = record.str("snapshot_id").isNotBlank() || record.objects("paragraphs").isNotEmpty()
    val result = record.optJSONObject("analysis")?.str("snapshot_id").orEmpty()
    val summarized = record.str("summary").isNotBlank() && record.str("coverage") != "none"
    return when {
        queued || state in setOf("queued", "running", "retrying") ->
            if (stage == "analyze" || (stage != "extract" && extraction != "failed" && hasBody)) ReadingState.Analyzing else ReadingState.Fetching
        state == "cancelled" -> ReadingState.Cancelled
        extraction == "failed" -> ReadingState.NoBody
        state == "failed" -> if (stage == "extract" || (!hasBody && !summarized && stage != "analyze")) ReadingState.NoBody else ReadingState.Failed
        summarized && result.isNotBlank() && result != record.str("snapshot_id") -> ReadingState.Stale
        summarized -> ReadingState.Ready
        !paired -> ReadingState.Local
        hasBody -> ReadingState.Waiting
        extraction == "pending" -> ReadingState.Fetching
        else -> ReadingState.Waiting
    }
}

private fun JSONObject.sourceLine(): String {
    val source = optJSONObject("source")
    val kind = str("source_type").ifBlank { source?.str("kind").orEmpty() }
    val name = str("author").ifBlank { source?.str("author").orEmpty() }
        .ifBlank { str("site_name") }.ifBlank { source?.str("site_name").orEmpty() }
    val label = if (kind.isBlank()) "" else Capture.sourceLabel(kind)
    return when {
        name.isBlank() -> label
        label.isBlank() || name.equals(label, ignoreCase = true) -> name
        else -> "$name，来自$label"
    }
}

internal fun JSONObject.readTitle(): String = str("title").trim()

private fun openReadingLink(app: AppState, url: String) {
    if (!openLink(app.context, url)) app.warn("没能打开原文链接")
}

internal data class SnapshotLocation(val snapshotId: String, val paragraphId: String)

internal fun readingLocation(location: String, current: String) =
    SnapshotLocation(location.substringBefore('|').ifBlank { current }, location.substringAfter('|', ""))

internal fun readingParagraphs(record: JSONObject, snapshotId: String): List<JSONObject> {
    val cached = record.str("snapshot_id_cached")
    // 补录还在待传时没有快照号。同步后的快照只读能核对版本的正文。
    return if (snapshotId == cached) record.objects("paragraphs") else emptyList()
}

private fun canOpenSnapshot(app: AppState, record: JSONObject): Boolean {
    val snapshot = record.str("snapshot_id")
    return readingParagraphs(record, snapshot).isNotEmpty() ||
        (snapshot.isNotBlank() && cached(app.store, "snapshot:$snapshot").objects("paragraphs").isNotEmpty()) ||
        (snapshot.isNotBlank() && (record.str("source_url").isBlank() ||
            record.str("processing_state") in setOf("queued", "running", "retrying")))
}

/** 日期说法：「今天」「周五」「上周三」「3 月 2 日」。 */
private fun dayWord(at: Instant, now: Instant, zone: ZoneId): String {
    val day = at.atZone(zone).toLocalDate()
    val today = now.atZone(zone).toLocalDate()
    val week = today.minusDays(today.dayOfWeek.value - 1L)
    val name = "周" + "一二三四五六日"[day.dayOfWeek.value - 1]
    return when {
        day == today -> "今天"
        day == today.minusDays(1) -> "昨天"
        day >= week -> name
        day >= week.minusDays(7) -> "上$name"
        day.year == today.year -> "${day.monthValue} 月 ${day.dayOfMonth} 日"
        else -> "${day.year} 年 ${day.monthValue} 月 ${day.dayOfMonth} 日"
    }
}

internal fun capturedWords(record: JSONObject, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String {
    val at = instantOf(record.captureTime()) ?: return ""
    val minutes = Duration.between(at, now).toMinutes()
    if (minutes < 10) return "刚刚收下"
    if (minutes < 60) return "$minutes 分钟前收下"
    val day = dayWord(at, now, zone)
    val time = at.atZone(zone).toLocalTime()
    return if (day == "今天" || day == "昨天") "$day %02d:%02d 收下".format(time.hour, time.minute) else "${day}收下"
}

/** 关联卡第一行：哪天、说的还是记的。 */
internal fun relationLead(related: JSONObject, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String {
    val at = instantOf(related.captureTime()) ?: return "接得上你记的这一页"
    val what = when {
        related.str("audio_id").isNotBlank() -> "说的"
        Kind.from(related.str("type")) == Kind.article -> "收的这篇"
        Kind.from(related.str("type")) == Kind.task -> "记的待办"
        else -> "记的"
    }
    val day = dayWord(at, now, zone)
    // 中文和数字之间留一个空格：「接得上你 2025 年 8 月 22 日记的」。
    return "接得上你${if (day.first().isDigit()) " " else ""}$day$what"
}

/** 自己记下的引原话，文章和待办用标题。 */
internal fun relationWords(related: JSONObject, fallback: String): String {
    val kind = Kind.from(related.str("type"))
    if (kind == Kind.article || kind == Kind.task) return marked(related).takeIf { related.readTitle().isNotBlank() } ?: fallback
    val words = if (related.has("body_text")) related.str("body_text")
        else related.str("original_text").ifBlank { related.str("transcript") }
    val line = words.trim().lineSequence().firstOrNull().orEmpty().trimEnd('。')
    return if (line.isEmpty()) fallback else "“$line”"
}

@Composable
internal fun ArticlePage(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val pending = app.data.pendingOf(id)
    val processing = pending.lastOrNull { it.kind in setOf("processing", "manual") }
    val queued = processing?.error?.isBlank() == true
    val state = readingState(record, app.data.paired, queued)
    val ready = state == ReadingState.Ready
    val marks = record.assessmentMarks().ifEmpty { record.objects("assessments") }
        .filter { it.str("level_label").isNotBlank() }
    val source = record.str("source_url")
    val bodyAvailable = remember(record, app.data.revision) { canOpenSnapshot(app, record) }
    var summaryVisible by remember(id) { mutableStateOf(false) }
    val visit = rememberReadVisit(app, id)
    visit.observe(record)
    val autoRead = visit.shouldAutoMarkRead(record, ready, summaryVisible, app.route == "detail:$id")
    LaunchedEffect(visit, autoRead) { if (autoRead) autoMarkReadInVisit(app, visit) }

    DetailReplyPage(app, record, hint = replyHint(Kind.article, inTalk = false, hasPendingQuestion = false)) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 12.dp, bottom = 20.dp)) {
            Column(Modifier.padding(horizontal = 20.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    KindTile(Kind.article, size = 36.dp)
                    Column(Modifier.weight(1f)) {
                        Say(record.sourceLine().ifBlank { "阅读" }, 13.5f, color = tones.sub, line = 20f / 13.5f)
                        val captured = capturedWords(record)
                        if (captured.isNotBlank()) Say(captured, 12.5f, color = tones.sub, line = 18f / 12.5f)
                    }
                }
                Gap(10.dp)
                ReadingTitle(record)
                if (bodyAvailable && processing?.kind != "manual") TideLink("看原文", TideLinkFlush, arrow = true) { app.go("snapshot:$id") }
                else if (!bodyAvailable && source.isNotBlank() && state != ReadingState.NoBody) ActionLink("打开原文", Flush, external = true) {
                    openReadingLink(app, source)
                }
                if (!ready || record.str("coverage") == "partial" || processing != null) {
                    ArticleStatus(app, record, state, processing, bodyAvailable)
                }
                if (ready) {
                    Heading("提炼", Modifier.padding(top = 12.dp), color = tones.teal, size = 14.5f, lineHeight = 22f)
                    Say(record.str("summary"), 16.5f, Modifier.padding(top = 4.dp).onGloballyPositioned {
                        summaryVisible = !it.boundsInWindow().isEmpty
                    }, color = tones.body, line = 28f / 16.5f)
                }
            }
            if (ready) {
                ArticleRelation(app, record)
                val points = record.keyPoints()
                if (points.isNotEmpty()) {
                    Column(Modifier.padding(horizontal = 20.dp)) {
                        Heading("要点", Modifier.padding(top = 18.dp, bottom = 8.dp), color = tones.teal, size = 14.5f, lineHeight = 22f)
                        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) { points.forEach { ReadingBullet(it) } }
                    }
                }
                if (marks.isNotEmpty()) {
                    TintCard(Tint.Field, Modifier.padding(horizontal = 20.dp).padding(top = 18.dp),
                        act = { app.go("judge:$id") }) {
                        Say("内容判断", 14.5f, color = tones.teal, strong = true, line = 22f / 14.5f)
                        ReadingMarks(marks.take(3))
                    }
                }
                if (record.str("coverage") == "partial") {
                    Column(Modifier.padding(horizontal = 20.dp)) {
                        ActRow(Modifier.padding(top = 20.dp)) {
                            TidePrimary("补充正文") { app.go("manual:$id") }
                            if (source.isNotBlank()) Quiet("打开原文") { openReadingLink(app, source) }
                        }
                    }
                }
            }
            TideVoiceProposalSection(app, record, Modifier.padding(horizontal = 20.dp).padding(top = 16.dp))
            PendingTalkVoiceCard(app, id, Modifier.padding(horizontal = 20.dp).padding(top = 24.dp))
            RecordSources(app, record, Modifier.padding(horizontal = 20.dp).padding(top = 24.dp))
            ArticleNotes(record, Modifier.padding(horizontal = 20.dp)
                .padding(top = 18.dp, bottom = 8.dp))
            ReadingSyncProblem(app, record, pending.filter { it.kind !in setOf("processing", "manual") })
        }
    }
}

private const val TitleSize = 24f

/** 大字号也量实际行数，必要时用 21 sp，标题仍允许完整换行。 */
internal fun titleSize(lines: (Float) -> Int): Float = if (lines(TitleSize) > 2) 21f else TitleSize

@Composable
private fun ReadingTitle(record: JSONObject) {
    val title = record.readTitle().ifBlank { "无标题" }
    val ink = tones.ink
    val measurer = rememberTextMeasurer()
    fun styled(size: Float) = sayStyle(size, ink, line = if (size == 24f) 34f / 24f else 31f / 21f)
        .copy(fontWeight = FontWeight.SemiBold)
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val width = constraints.maxWidth
        val shown = titleSize { at -> measurer.measure(title, styled(at), constraints = Constraints(maxWidth = width)).lineCount }
        Text(title, Modifier.semantics { heading() }, style = styled(shown))
    }
}

@Composable
private fun ReadingMarks(marks: List<JSONObject>) {
    val scale = LocalDensity.current.fontScale
    if (scale > 1.15f) {
        ActRow {
            marks.forEach { Mark(it.str("level_label"), readingMarkColor(it), size = 15f) }
        }
    } else {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            marks.forEach { Mark(it.str("level_label"), readingMarkColor(it), Modifier.weight(1f), size = 15f) }
        }
    }
}

@Composable
private fun readingMarkColor(mark: JSONObject): Color = when (mark.assessmentTone()) {
    1 -> tones.good
    -1 -> tones.rust
    else -> tones.fair
}

@Composable
private fun ReadingBullet(text: String) {
    Row(Modifier.heightIn(min = 24.dp)) {
        Box(Modifier.padding(start = 2.dp, top = 9.dp).size(5.dp).clip(CircleShape).background(if (tones.dark) tones.good else tones.teal))
        Spacer(Modifier.width(11.dp))
        Say(text, 16.5f, Modifier.weight(1f), color = tones.body, line = 28f / 16.5f)
    }
}

@Composable
private fun ArticleRelation(app: AppState, record: JSONObject) {
    val relations = record.optJSONObject("analysis")?.objects("relations").orEmpty()
    val relation = relations.firstOrNull {
        val relatedId = it.str("item_id")
        relatedId != record.str("id") && app.record(relatedId)?.let { r -> r.str("deleted_at").isBlank() } == true
    } ?: return
    val related = app.record(relation.str("item_id")) ?: return
    val fallback = related.readTitle().ifBlank { relation.str("title") }.ifBlank { return }
    var open by rememberSaveable(record.str("id")) { mutableStateOf(false) }
    TintCard(Tint.Mint, Modifier.padding(horizontal = 20.dp).padding(top = 16.dp), act = { open = true }) {
        Say(relationLead(related), 13.5f, color = tones.teal, line = 20f / 13.5f)
        Words(fallback, 16f, medium = true, line = 23f / 16f)
    }
    if (open) TideSheet("为什么有关", { open = false }) {
        val reason = relation.str("reason")
        if (reason.isNotBlank()) Say(reason, 16.5f, color = tones.body, line = 28f / 16.5f)
        TideGroup {
            TideRow(record.readTitle().ifBlank { "这一页" })
            TideRow(fallback, divider = true)
        }
        val original = related.str("local_original_text").ifBlank { related.str("original_text") }
            .ifBlank { related.str("transcript") }.ifBlank { related.str("body_text") }.trim()
        if (original.isNotBlank() && original != related.str("source_url")) TintCard(Tint.Mint) {
            Heading("你写过", color = tones.teal)
            Words(original)
        }
        TidePair("先收起", "打开这条笔记", { open = false }, {
            open = false
            app.go("detail:${related.str("id")}")
        })
    }
}

@Composable
private fun ArticleNotes(record: JSONObject, modifier: Modifier) {
    val notes = listOf(record.str("note")) +
        (record.objects("capture_notes") + record.objects("local_capture_notes")).map { it.str("text") }
    val present = notes.filter(String::isNotBlank)
    if (present.isNotEmpty()) TintCard(Tint.Mint, modifier) {
        Heading("你的备注", color = tones.teal)
        present.forEach { Words(it) }
    }
}

@Composable
private fun ArticleStatus(app: AppState, record: JSONObject, state: ReadingState, pending: Pending?, bodyAvailable: Boolean) {
    val id = record.str("id")
    val source = record.str("source_url")
    val partial = record.str("coverage") == "partial"
    val scope = rememberCoroutineScope()
    val queued = pending?.error?.isBlank() == true
    // 新建请求还没传上去时，服务器手里没有这条，谈不上在读。
    val unsent = app.data.pendingOf(id).any { it.kind == "create" }
    val failed = pending?.error?.takeIf(String::isNotBlank)
    val stage = retryReadingStage(record, state)
    fun retry() {
        if (!app.data.paired) {
            app.receipt = Receipt("先连接服务器，再重试", "去连接", good = false) { app.go("scan") }
            return
        }
        if (app.store.pending().any { it.target == id && it.kind in setOf("processing", "manual") }) {
            scope.launch { if (!app.network.sync(manual = true)) app.warn("还没能传上去，请再试一次") }
            return
        }
        if (stage == null) return
        scope.launch {
            app.write { app.network.queue("POST", "/items/$id/reprocess", json("stage" to stage), id, "processing") }
                .onSuccess { app.say("已排队，等服务器处理", act = null) }
                .onFailure { app.warn("没能排队，请再试一次") }
        }
    }
    val extractionError = record.str("extraction_error").ifBlank { record.str("extraction_message") }
        .ifBlank { record.optJSONObject("extraction")?.str("message").orEmpty() }
    val processingError = record.str("processing_error")
    val title = when {
        failed != null -> "这次还没传上去"
        queued && !app.data.paired -> "已存本机，连接后处理"
        queued && !app.online -> "已排队，等联网"
        queued -> "等服务器处理"
        state == ReadingState.Fetching && (!app.data.paired || unsent) -> "链接已存本机"
        state == ReadingState.Fetching -> "正在读正文"
        state == ReadingState.Analyzing && unsent -> "已存本机"
        state == ReadingState.Analyzing -> "正在提炼"
        state == ReadingState.NoBody -> "没读到正文"
        state == ReadingState.Failed -> "提炼失败"
        state == ReadingState.Cancelled -> "处理已取消"
        state == ReadingState.Stale -> "提炼需要更新"
        state == ReadingState.Local -> "已存本机"
        state == ReadingState.Waiting -> "还没有提炼结果"
        partial -> "只读到部分正文"
        else -> ""
    }
    if (title.isBlank()) return
    val message = failed ?: when (state) {
        ReadingState.NoBody -> extractionError.ifBlank { processingError }.ifBlank { "暂时读不到来源的正文。" }
        ReadingState.Failed, ReadingState.Cancelled -> processingError.ifBlank {
            if (state == ReadingState.Cancelled) "可以再试一次。" else "服务器没能生成提炼。"
        }
        ReadingState.Stale -> "之前的提炼对应的是旧正文。"
        ReadingState.Local, ReadingState.Fetching -> if (!app.data.paired) "连接服务器后可以提炼，也可以自己补正文。" else ""
        ReadingState.Waiting -> "目前没有可看的要点和判断。"
        ReadingState.Ready -> if (partial) record.partialCoverageNotice() else ""
        else -> ""
    }
    val attention = state in setOf(ReadingState.NoBody, ReadingState.Failed, ReadingState.Stale) || failed != null
    // 状态换了才淡出淡入，让「重试过了」看得见。
    AnimatedContent(Triple(title, message, state), Modifier.padding(top = if (state == ReadingState.NoBody) 30.dp else 16.dp),
        transitionSpec = {
            (fadeIn(tween(270, delayMillis = 200)) + slideInVertically(tween(340, delayMillis = 200, easing = EaseOut)) { 24 }) togetherWith
                fadeOut(tween(200))
        }, label = "reading") { (shownTitle, shownMessage, shown) ->
        Column {
            val detail = buildList {
                if (shownMessage.isNotBlank() && !(queued && shown == ReadingState.Fetching && app.data.paired)) add(shownMessage)
                if (shown == ReadingState.NoBody && source.isNotBlank()) {
                    add(if (record.str("note").isNotBlank()) "链接和你写的备注都还在。" else "链接还在。")
                }
            }.joinToString("\n")
            val tint = if (attention || shown == ReadingState.Cancelled) Tint.Warn else Tint.Field
            TideNotice(tint, R.drawable.sunset_read, shownTitle, detail.takeIf(String::isNotBlank),
                Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            if (pending?.kind == "manual" && bodyAvailable) ActionLink("看刚贴的正文", Flush.padding(top = 12.dp), external = false) {
                app.go("snapshot:$id")
            }
            val settled = !queued && (shown !in setOf(ReadingState.Fetching, ReadingState.Analyzing) || failed != null)
            // 只读到部分时，动作放在要点后面。
            if (settled && shown != ReadingState.Ready) {
                val pill = shown == ReadingState.NoBody || stage == null
                FlowRow(Modifier.fillMaxWidth().then(if (pill) Modifier else TideLinkFlush)
                    .padding(top = if (shown == ReadingState.NoBody) 38.dp else 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(if (pill) 18.dp else 8.dp), itemVerticalAlignment = Alignment.CenterVertically) {
                    if (pill) TidePrimary("粘贴正文") { app.go("manual:$id") }
                    else TideLink("补充正文") { app.go("manual:$id") }
                    if (stage != null || failed != null) Quiet("再试一次") { retry() }
                    if (shown == ReadingState.NoBody && source.isNotBlank() && !bodyAvailable) Quiet("打开原文") {
                        openReadingLink(app, source)
                    }
                }
            } else if (shown == ReadingState.Ready && failed != null) Quiet("再试一次", Flush) { retry() }
        }
    }
}

internal fun retryReadingStage(record: JSONObject, state: ReadingState): String? {
    if (state !in setOf(ReadingState.NoBody, ReadingState.Failed, ReadingState.Cancelled, ReadingState.Stale,
            ReadingState.Waiting, ReadingState.Local)) return null
    if (record.optJSONObject("extraction")?.optBoolean("manual") == true) return null
    if (state == ReadingState.NoBody) return "extract".takeIf { record.str("source_url").isNotBlank() }
    return readingRetryStage(record, state == ReadingState.Stale || state == ReadingState.Waiting)
        ?: "extract".takeIf { record.str("source_url").isNotBlank() && state == ReadingState.Stale }
}

@Composable
internal fun ReadingSyncProblem(app: AppState, record: JSONObject, operations: List<Pending>) {
    val id = record.str("id")
    // 聊天没发出去由对话页说，不算这一页的修改。
    val pending = operations.filter { it.kind !in talkOps }
    val rejected = pending.firstOrNull { it.kind in setOf("create", "duplicate") &&
        app.store.get("pending_error:${it.id}") in setOf("validation_error", "unsupported_null_character") }
    val failure = pending.firstOrNull { it.error.isNotBlank() }
    if (failure == null && rejected == null && id !in app.data.conflicts) return
    val scope = rememberCoroutineScope()
    Column(Modifier.padding(horizontal = 20.dp).padding(top = 16.dp)) {
        TideNotice(Tint.Warn, R.drawable.sunset_retry, "这次修改还没传上去", failure?.error)
        ActRow(Flush) {
            if (rejected != null) ActionLink("修正同步稿", external = false) { app.go("edit:$id/repair") }
            if (id in app.data.conflicts) ActionLink("看看两份修改", external = false) { app.go("conflict:$id") }
            else Quiet("再试同步") { scope.launch { if (!app.network.sync(manual = true)) app.warn("还没能传上去") } }
        }
    }
}

@Composable
internal fun JudgePage(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val state = readingState(record, app.data.paired, false)
    val marks = if (state == ReadingState.Ready) record.objects("assessments") else emptyList()
    val analysis = record.optJSONObject("analysis")
    val coverage = analysis?.str("coverage").orEmpty().ifBlank { record.str("coverage") }
    rememberReadVisit(app, id).observe(record)
    DetailReplyPage(app, record, hint = replyHint(Kind.article, inTalk = false, hasPendingQuestion = false)) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)
            .padding(top = 12.dp, bottom = 20.dp)) {
            if (record.readTitle().isNotBlank()) Words(marked(record), 18f, Modifier.padding(bottom = 12.dp),
                color = tones.sub, lines = 1, line = 26f / 18f)
            Say("内容判断", 20f, Modifier.semantics { heading() }, strong = true, line = 1.5f)
            if (marks.isEmpty()) {
                TideState(R.drawable.sunset_read,
                    if (state == ReadingState.Stale) "正文已更新，旧判断需要重新提炼。" else "目前没有可用的内容判断。",
                    modifier = Modifier.padding(top = 12.dp))
                ActionLink("回到这一页", Flush, external = false) {
                    if (app.stack.lastOrNull() == "detail:$id") app.back() else app.swap("detail:$id")
                }
            }
            marks.forEachIndexed { index, mark ->
                Column(Modifier.fillMaxWidth().padding(top = if (index == 0) 16.dp else 32.dp)) {
                    val label = mark.str("label")
                    val level = mark.str("level_label")
                    val color = if (level.isBlank()) tones.sub else readingMarkColor(mark)
                    val levelText = level.ifBlank { "未提供等级" }
                    if (label.isBlank()) Mark(levelText, color, size = 15f, lineHeight = 24f)
                    else Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Say(label, 15f, Modifier.weight(1f), color = tones.sub)
                        Mark(levelText, color, Modifier.widthIn(min = 80.dp), size = 15f, lineHeight = 24f)
                    }
                    val reason = mark.str("reason")
                    Say(reason.ifBlank { "这项判断没有附理由。" }, 16f, Modifier.padding(top = 7.dp),
                        color = if (reason.isBlank()) tones.sub else tones.ink, line = 26f / 16f)
                }
            }
            if (marks.isNotEmpty()) {
                val basis = when (coverage) {
                    "full" -> "按设置里的标准，根据取得的正文判断。"
                    "partial" -> "按设置里的标准，只根据读到的部分判断。"
                    else -> "这次判断没有提供正文范围。"
                }
                val limits = listOf(if (coverage == "partial") record.partialCoverageNotice() else "",
                    analysis?.str("limitations").orEmpty()).filter(String::isNotBlank).distinct()
                Column(Modifier.padding(top = 47.dp).widthIn(max = 320.dp)) {
                    (listOf(basis) + limits).forEach { Say(it, 14f, color = tones.sub, line = 24f / 14f) }
                }
            }
        }
    }
}

@Composable
internal fun SnapshotPage(app: AppState, record: JSONObject, location: String) {
    val id = record.str("id")
    val (snapshotId, focus) = readingLocation(location, record.str("snapshot_id"))
    val scope = rememberCoroutineScope()
    var snapshot by remember(id, snapshotId) { mutableStateOf(cached(app.store, "snapshot:$snapshotId")) }
    var loading by remember(id, snapshotId) { mutableStateOf(false) }
    var tried by remember(id, snapshotId) { mutableStateOf(false) }
    var error by remember(id, snapshotId) { mutableStateOf("") }
    val paragraphs = snapshot.objects("paragraphs").ifEmpty { readingParagraphs(record, snapshotId) }
    val highlighted = paragraphs.indexOfFirst { it.str("id") == focus }.takeIf { focus.isNotBlank() } ?: -1
    val scroll = rememberLazyListState()
    fun load() {
        if (loading || !app.data.paired || snapshotId.isBlank()) return
        loading = true
        scope.launch {
            try {
                snapshot = app.network.fetchSnapshot(id, snapshotId)
                error = ""
            } catch (failure: CancellationException) {
                throw failure
            } catch (failure: Exception) {
                error = if (failure is ApiError && failure.status == 404) "服务器没有这份原文。"
                    else "暂时读不到这份原文。"
            } finally {
                tried = true
                loading = false
            }
        }
    }
    LaunchedEffect(id, snapshotId, app.online, app.data.paired) {
        if (!tried && app.online && paragraphs.isEmpty()) load()
    }
    LaunchedEffect(id, snapshotId, focus, highlighted) {
        if (highlighted >= 0) scroll.scrollToItem(highlighted + 1)
    }
    val url = snapshot.str("url").ifBlank { record.str("source_url") }
    ReadFrame(app) {
            LazyColumn(Modifier.fillMaxSize(), state = scroll, contentPadding = PaddingValues(start = 20.dp, end = 20.dp,
                top = 12.dp, bottom = 20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                item {
                    ReadingTitle(snapshot.takeIf { it.readTitle().isNotBlank() } ?: record)
                    val source = snapshot.sourceLine().ifBlank { record.sourceLine() }
                    if (source.isNotBlank()) Say(source, 14f, Modifier.padding(top = 8.dp), color = tones.sub)
                    val partial = snapshot.str("coverage").ifBlank { record.str("coverage") } == "partial"
                    if (partial) Say(snapshot.str("coverage_note").ifBlank { record.partialCoverageNotice() }, 14f,
                        Modifier.padding(top = 8.dp), color = tones.fair)
                    when {
                        loading -> TideNotice(Tint.Field, R.drawable.sunset_read, "正在取原文", modifier = Modifier.padding(top = 12.dp))
                        paragraphs.isEmpty() -> {
                            val notice = when {
                                !app.data.paired -> "手机上没有保存这份原文。"
                                !app.online -> "离线时只能看手机上已保存的原文。"
                                error.isNotBlank() -> error
                                else -> "这里没存下正文，可以打开原文看。"
                            }
                            TideNotice(Tint.Warn, R.drawable.sunset_read, notice, modifier = Modifier.padding(top = 12.dp))
                        }
                        focus.isNotBlank() && highlighted < 0 -> Say("这份原文里找不到引用的段落。", 14f,
                            Modifier.padding(top = 12.dp), color = tones.sub)
                    }
                    ActRow(Flush) {
                        if (url.isNotBlank()) ActionLink("打开原文", external = true) { openReadingLink(app, url) }
                        if (paragraphs.isEmpty() && !loading && app.data.paired && snapshotId.isNotBlank() &&
                            (error.isNotBlank() || !app.online)) Quiet("再试一次") { load() }
                    }
                }
                itemsIndexed(paragraphs) { index, paragraph ->
                    val quoted = index == highlighted
                    val isHeading = paragraph.str("kind") == "heading"
                    val modifier = Modifier.fillMaxWidth()
                        .then(if (quoted) Modifier.semantics(mergeDescendants = true) { stateDescription = "引用的段落" }
                            .clip(RoundedCornerShape(10.dp)).background(tones.mint).padding(10.dp) else Modifier)
                        .then(if (isHeading) Modifier.semantics { heading() } else Modifier)
                    SelectionContainer(modifier) {
                        Words(paragraph.str("text"), if (isHeading) 20f else 16.5f, medium = isHeading, line = if (isHeading) 1.45f else 28f / 16.5f)
                    }
                }
            }
    }
}
