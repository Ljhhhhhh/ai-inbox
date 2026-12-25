package app.shiye.mobile.sunset

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.shiye.mobile.*
import app.shiye.mobile.R
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

@Composable
internal fun IdeaPage(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val voice = record.str("audio_id").isNotBlank()
    val words = recordWords(record)
    val idea = Kind.from(record.str("type")) == Kind.idea
    val zone = recordZone(record)
    val date = instantOf(record.captureTime())?.atZone(zone)?.let { captureWords(it, rememberNow().atZone(zone)) }.orEmpty()
    val transcription = voiceTextState(record.str("transcript_state"), record.str("transcript").isNotBlank(), app.data.paired)
    val photos = record.objects("attachments").filter { it.str("kind") != "audio" }
    val player = rememberRecordingPlayer(app.recorder.recording)
    val messages by produceState(emptyList<JSONObject>(), app.data.revision, id) {
        value = withContext(Dispatchers.IO) { app.store.conversationMessages(id).filterNot { it.withdrawnTalk() } }
    }
    val busy = talkBusy(messages, app.data.pendingOf(id))
    val retrying = app.data.pendingOf(id).firstOrNull { it.kind == "processing" && it.payload.optJSONObject("body")?.str("stage") == "transcribe" }
    val scroll = rememberScrollState()
    DetailReplyPage(app, record, hint = replyHint(if (idea) Kind.idea else Kind.note, inTalk = false, hasPendingQuestion = false)) {
            Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(top = 12.dp).pageScrollPadding()) {
                Column(Modifier.padding(horizontal = Margin)) {
                    if (voice && !idea && date.isNotBlank()) {
                        val autoText = words.isNotBlank() && transcription == VoiceText.Ready && words == record.str("transcript")
                        Say(date + " 说的" + if (autoText) "，自动转成了文字" else "", 14f,
                            color = tones.quiet, line = 22f / 14f)
                        Gap(12.dp)
                    }
                    if (words.isNotBlank()) {
                        if (idea) IdeaQuote(words)
                        else Kai(words, 27f, Modifier.semantics { heading() }, line = 46f / 27f)
                    } else if (!voice && photos.isEmpty()) {
                        Say("这一页还没有文字", 20f, Modifier.semantics { heading() })
                    }
                    if (idea && voice) {
                        Gap(10.dp)
                        CompactVoicePlayer(app, record, player, caption = date.takeIf(String::isNotBlank)?.plus(" 说的").orEmpty())
                    } else if (!voice && date.isNotBlank()) {
                        Say(date + " 记的", 14f, Modifier.padding(top = 12.dp), color = tones.quiet)
                    }
                    if (voice && !idea) {
                        Gap(if (words.isBlank()) 34.dp else 176.dp)
                        FullVoicePlayer(app, record, player)
                        Gap(if (transcription == VoiceText.Ready) 38.dp else 14.dp)
                        val state = when {
                            retrying?.error?.isNotBlank() == true -> retrying.error
                            retrying != null -> if (app.online) "等服务器重新转写" else "连上网再转写"
                            else -> transcription.label
                        }
                        if (state.isNotBlank()) Say(state, 14f, color = if (transcription == VoiceText.Failed) tones.rust else tones.quiet)
                        if (transcription == VoiceText.Ready) Say("录音一直留着。改了字，也能随时听回原话。", 15f,
                            color = tones.quiet, line = 26f / 15f)
                        ActRow(Flush) {
                            ActionLink(if (words.isBlank()) "补上文字" else "改几个字") { app.go("edit:$id") }
                            if (transcription == VoiceText.Failed && app.data.paired && retrying == null) Quiet("重试转写") {
                                app.scope.launch {
                                    app.write {
                                        if (pending().none { it.target == id && it.kind == "processing" &&
                                                it.payload.optJSONObject("body")?.str("stage") == "transcribe" }) {
                                            app.network.queue("POST", "/items/$id/reprocess", json("stage" to "transcribe"), id, "processing")
                                        }
                                    }.onFailure { app.warn("没能存下转写请求，请再试一次。") }
                                }
                            }
                            if (retrying?.error?.isNotBlank() == true) ActionLink("看待传内容") { app.go("pending") }
                        }
                    }
                    if (photos.isNotEmpty()) {
                        Gap(16.dp)
                        AttachmentsGallery(photos, app.store, app.network, app::warn)
                    }
                    if (record.str("note").isNotBlank() && record.str("note") != words) {
                        Gap(16.dp)
                        Kai(record.str("note"), 18f)
                    }
                    if (idea) {
                        Gap(if (voice) 60.dp else 29.dp)
                        val quiet = messages.isEmpty() && record.str("processing_mode") != "think" &&
                            record.str("skill").isBlank() && record.optJSONObject("conversation")?.optInt("message_count", 0) in listOf(0, null)
                        Say(if (quiet) "拾页只替你存着。想往下想，叫它一声。" else "想往下想，叫拾页一声。",
                            14f, color = tones.quiet, line = 22f / 14f)
                    } else {
                        ActionLink("接着聊", Flush.padding(top = 12.dp)) { app.go("talk:$id") }
                    }
                }
                PendingTalkVoiceCard(app, id, Modifier.padding(horizontal = 20.dp).padding(top = 18.dp))
                RecordOrigin(app, record, words)
                if (idea) Column(Modifier.padding(horizontal = 20.dp).padding(top = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    ThoughtChoice("问我几个问题", "一次一个，答到想清楚为止") { beginThought(app, record, "grill_me", busy) }
                    ThoughtChoice("看看值不值得做", "价值、难处，和一个能先试的办法") { beginThought(app, record, "value_feasibility", busy) }
                    Row(Modifier.padding(start = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        ActionLink("整理成结论") { beginThought(app, record, "conclusion", busy) }
                        if (messages.isNotEmpty()) ActionLink("看聊过的") { app.go("talk:$id") }
                    }
                }
            }
    }
}

@Composable
private fun IdeaQuote(words: String) {
    val quoted = if (words.startsWith("“")) words else "“$words”"
    val hanging = with(LocalDensity.current) { 11.sp.toDp() }.coerceAtMost(Margin)
    Box {
        Kai(quoted.drop(1), 28f, Modifier.clearAndSetSemantics {
            heading()
            text = AnnotatedString(quoted)
        }, line = 42f / 28f)
        Kai("“", 28f, Modifier.offset(x = -hanging).clearAndSetSemantics {}, line = 42f / 28f)
    }
}

private fun captureWords(capture: ZonedDateTime, now: ZonedDateTime): String {
    val time = capture.format(DateTimeFormatter.ofPattern("HH:mm"))
    return when (capture.toLocalDate()) {
        now.toLocalDate() -> "今天 $time"
        now.toLocalDate().minusDays(1) -> "昨天 $time"
        else -> capture.format(DateTimeFormatter.ofPattern(if (capture.year == now.year) "M月d日 HH:mm" else "yyyy年M月d日 HH:mm"))
    }
}

@Composable
private fun ThoughtChoice(title: String, description: String, action: () -> Unit) {
    SoftCard(act = action, minHeight = 78.dp) {
        Say(title, 17f, color = tones.act, strong = true, line = 26f / 17f)
        Say(description, 14f, color = tones.quiet, line = 22f / 14f)
    }
}

private fun beginThought(app: AppState, record: JSONObject, skill: String, busy: Boolean) {
    val id = record.str("id")
    if (busy) {
        app.go("talk:$id")
        return
    }
    val reply = uuid()
    val from = app.route
    app.scope.launch {
        app.startTalkSkill(id, skill, reply)
            .onSuccess { if (app.route == from) app.go("talk:$id") }
            .onFailure { app.warn("没能开始，请再试一次。") }
    }
}

internal val talkOps = setOf("message", "skill", "message_retry", "message_cancel")

internal fun talkBusy(rows: List<JSONObject>, pending: List<Pending>): Boolean =
    pending.any { it.kind in talkOps } || rows.any {
        !it.withdrawnTalk() && it.str("role") == "assistant" && it.str("status") in setOf("queued", "running")
    }

internal enum class VoiceText(val label: String) {
    Ready(""),
    Waiting("在等转写，可以先补上文字。"),
    Transcribing("正在把录音转成文字。"),
    Failed("录音没转成文字，可以重试或自己补上。"),
    Empty("这段录音没有转出文字。"),
    Local("录音已存本机，连上服务器后可以转写。"),
    Unknown("暂时读不到转写状态。")
}

internal fun voiceTextState(state: String, hasTranscript: Boolean, paired: Boolean): VoiceText = when {
    state in setOf("failed", "unavailable", "cancelled") -> VoiceText.Failed
    state in setOf("queued", "running") && paired -> VoiceText.Transcribing
    hasTranscript -> VoiceText.Ready
    state == "succeeded" -> VoiceText.Empty
    state.isNotBlank() && state !in setOf("pending", "queued", "running") -> VoiceText.Unknown
    paired -> VoiceText.Waiting
    else -> VoiceText.Local
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun TalkPage(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val rows by produceState(emptyList<JSONObject>(), id, app.data.revision) {
        value = withContext(Dispatchers.IO) { orderTalk(app.store.conversationMessages(id).filterNot { it.withdrawnTalk() }) }
    }
    val pending = app.data.pendingOf(id).filter { it.kind in talkOps || it.kind == "skill_exit" }
    val busy = talkBusy(rows, pending)
    val scroll = rememberScrollState()
    val playback = rememberRecordingPlayer(app.recorder.recording)
    val skill = record.str("skill")
    val latest = rows.lastOrNull()
    val conclusion = latest?.takeIf { it.str("kind") == "conclusion" && it.str("status") == "succeeded" }
    val question = latest?.str("kind") == "question" && latest.str("status") == "succeeded"
    var creatingTask by rememberSaveable(id) { mutableStateOf(false) }
    var showHistory by rememberSaveable(conclusion?.str("id")) { mutableStateOf(false) }
    var sending by remember(id) { mutableStateOf(false) }
    var localError by remember(id) { mutableStateOf("") }
    var withdrawing by remember(id) { mutableStateOf<Pending?>(null) }
    var loadingProblem by remember(id) { mutableStateOf(false) }
    val replyController = remember(id) { ReplyBarController() }
    val rejected by produceState(emptySet<String>(), pending, app.data.revision) {
        value = withContext(Dispatchers.IO) { pending.filter { it.rejectedTalk(app.store) }.mapTo(hashSetOf()) { it.id } }
    }
    var kept by remember(id) { mutableStateOf(emptyList<KeptRecording>()) }
    LaunchedEffect(id, app.data.revision, app.returned) {
        kept = app.pendingRecordings().filter { it.route in setOf("talk:$id", "detail:$id") }
    }

    fun sendQuick(text: String) {
        if (busy || sending) return
        sending = true
        localError = ""
        app.scope.launch {
            app.sendTalkDraft(id, TalkDraft(text), clear = false)
                .onFailure { localError = "没能发送，这句话还在。请再试一次。" }
            sending = false
        }
    }

    LaunchedEffect(id, app.online, app.data.paired, record.optLong("version") > 0) {
        if (!app.online || !app.data.paired || record.optLong("version") <= 0) return@LaunchedEffect
        try {
            val after = pullConversation(app, id, 0L)
            loadingProblem = false
            // 同步队列会接收后续状态变化。打开时补齐这台手机还没有的历史。
            if (after > 0) app.sync()
        } catch (error: kotlinx.coroutines.CancellationException) {
            throw error
        } catch (_: Exception) {
            loadingProblem = true
        }
    }
    LaunchedEffect(id, busy, app.online, app.data.paired) {
        while (busy && app.online && app.data.paired) {
            app.sync()
            delay(2500)
            try {
                if (record.optLong("version") > 0) pullConversation(app, id, 0L)
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // 同步仍可接收事件，暂时保留当前状态。
            }
        }
    }
    var seen by rememberSaveable(id) { mutableStateOf("") }
    var place by rememberSaveable(id) { mutableIntStateOf(0) }
    LaunchedEffect(scroll) {
        snapshotFlow { scroll.isScrollInProgress to scroll.value }.collect { (moving, value) -> if (moving) place = if (value >= scroll.maxValue) Int.MAX_VALUE else value }
    }
    LaunchedEffect(id, latest?.str("id"), latest?.str("status"), rows.size, conclusion != null) {
        // 等回话时的占位和答好的那条是同一个编号，状态变了也要重新滚到底。
        val now = "${latest?.str("id")}/${latest?.str("status")}/${rows.size}/${conclusion != null}"
        if (rows.isEmpty()) return@LaunchedEffect
        if (now == seen) {
            // 界面重建或从别的页回来：对话读出来之前页面是空的，位置会被归零，读完放回去。
            if (scroll.maxValue == 0) withTimeoutOrNull(1000) { snapshotFlow { scroll.maxValue }.first { it > 0 } }
            scroll.scrollTo(place)
            return@LaunchedEffect
        }
        seen = now
        // 新内容要先排好版，才知道底在哪里。
        withFrameNanos { }
        if (conclusion == null) scroll.scrollTo(scroll.maxValue)
        if (conclusion != null) scroll.scrollTo(0)
        place = if (conclusion == null) Int.MAX_VALUE else 0
    }
    val imeBottom = WindowInsets.ime.getBottom(LocalDensity.current)
    LaunchedEffect(imeBottom, conclusion == null) {
        if (conclusion == null && imeBottom > 0) {
            scroll.scrollTo(scroll.maxValue)
            place = Int.MAX_VALUE
        }
    }

    // 新的一问刚出现、刚回到前台或键盘刚收起时，页面还在动，这一小会儿的点按不算数。
    val typing = rememberImeVisible()
    var choicesReady by remember(id) { mutableStateOf(false) }
    LaunchedEffect(latest?.str("id"), app.returned, typing) {
        choicesReady = false
        delay(700)
        choicesReady = true
    }

    fun leaveSkill() {
        if (sending) return
        if (skill.isBlank()) { app.back(); return }
        sending = true
        app.scope.launch {
            app.write {
                val current = record(id) ?: error("这页已经不在了。")
                if (pending().none { it.target == id && it.kind == "skill_exit" }) {
                    app.network.queue("DELETE", "/items/$id/skill", null, id, "skill_exit", current.copy().put("skill", ""))
                }
            }.onSuccess { if (app.route == "talk:$id") app.back() }
                .onFailure { localError = "没能结束这次聊法，请再试一次。" }
            sending = false
        }
    }

    val talkMemoryRoute = if (conclusion == null && latest?.str("role") == "assistant" &&
        latest.str("status") == "succeeded" && latest.str("text").isNotBlank()
    ) "memory:$id/message|${latest.str("id")}" else "memory:$id"

    DetailReplyPage(
        app = app,
        record = record,
        hint = replyHint(Kind.from(record.str("type")), inTalk = true, hasPendingQuestion = question),
        inTalk = true,
        talkBusyOverride = busy || sending,
        hasConclusion = conclusion != null,
        talkMessageCount = rows.size,
        showHistory = showHistory,
        memoryRoute = talkMemoryRoute,
        onToggleHistory = { showHistory = !showHistory },
        onMakeConclusion = { beginThought(app, record, "conclusion", busy) },
        onExitSkill = ::leaveSkill,
        controller = replyController,
        onVoiceSent = {
            app.scope.launch {
                kept = app.pendingRecordings().filter { it.route in setOf("talk:$id", "detail:$id") }
            }
        },
    ) {
            Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(horizontal = Margin)
                .padding(top = 12.dp).pageScrollPadding()) {
                if (record.str("title").isNotBlank()) Kai(marked(record), 18f,
                    Modifier.padding(bottom = if (conclusion != null) 4.dp else 16.dp).semantics { heading() },
                    color = tones.quiet, lines = 1)
                val notice = when {
                    !app.data.paired -> "写下的话先存本机，连上服务器就会发送。"
                    !app.online -> "离线，连上网就会发送。"
                    loadingProblem -> "暂时读不到最新对话，还能看已存的内容。"
                    else -> ""
                }
                if (conclusion == null) {
                    if (rows.isEmpty()) Say("想从哪里聊起？", 25f, Modifier.semantics { heading() }, strong = true)
                    val lines = talkLines(rows)
                    val history = if (question) lines.dropLast(1) else lines
                    TalkHistory(app, id, history, latest?.str("id").takeUnless { question }, pending, playback)
                    if (question) {
                        if (history.isNotEmpty()) Gap(32.dp)
                        Column(askReveal(latest.str("id"), 16, AskTiming.Section, AskTiming.ResultFade)) {
                            CurrentAsk(latest.str("text"))
                            TalkSources(app, latest)
                            // 键盘开着就是在答，收起这两个按钮，也免得收键盘时点到。
                            if (!typing) FlowRow(
                                Modifier.padding(top = 8.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                TalkChoiceButton("换个问法", enabled = !busy && !sending) { if (choicesReady) sendQuick(RephraseAsk) }
                                TalkChoiceButton("先不答", enabled = !busy && !sending) { if (choicesReady) sendQuick(PassAsk) }
                            }
                        }
                    }
                    if (notice.isNotBlank()) Say(notice, 14f, Modifier.padding(top = 14.dp), color = tones.quiet, line = 22f / 14f)
                } else {
                    ConclusionBody(app, id, conclusion, talkLines(rows).count { it.row.str("role") == "user" }) { creatingTask = true }
                    if (notice.isNotBlank()) Say(notice, 14f, color = tones.quiet)
                    if (showHistory && rows.size > 1) {
                        Gap(32.dp)
                        Heading("聊过的话")
                        Gap(8.dp)
                        TalkHistory(app, id, talkLines(rows.dropLast(1)), null, pending, playback)
                    }
                }
                if (localError.isNotBlank()) Say(localError, 14f, color = tones.rust)
                kept.forEach { recording ->
                    Say("这段录音还在本机", 14f, color = tones.quiet)
                    CompactVoicePlayer(app, json("audio_id" to recording.id, "voice_duration" to recording.durationMs), playback)
                    Quiet("发送这段录音", Flush, enabled = !busy && !sending) {
                        sending = true
                        app.scope.launch {
                            if (!app.send(id, audioId = recording.id, durationMs = recording.durationMs))
                                localError = "录音还在，请再试一次。"
                            kept = app.pendingRecordings().filter { it.route in setOf("talk:$id", "detail:$id") }
                            sending = false
                        }
                    }
                }
                pending.firstOrNull { it.error.isNotBlank() }?.let {
                    Say(it.error, 14f, color = tones.rust)
                    ActRow(Flush) {
                        if (it.id in rejected) ActionLink("处理未发送的话") { withdrawing = it }
                        else Quiet("重试发送", enabled = app.online && app.data.paired) {
                            app.scope.launch { app.network.sync(manual = true) }
                        }
                        ActionLink("看待传内容") { app.go("pending") }
                    }
                }
            }
    }
    withdrawing?.let { op ->
        Paper({ if (!sending) withdrawing = null }) {
            Say("处理未发送的操作", 24f, strong = true)
            fun remove(recover: Boolean) {
                if (sending) return
                sending = true
                localError = ""
                app.scope.launch {
                    app.withdrawTalk(id, op.id, recover).onSuccess {
                        withdrawing = null
                        if (it != null) replyController.recover(it)
                    }.onFailure { localError = it.message ?: "没能撤回，请再试一次。" }
                    sending = false
                }
            }
            if (localError.isNotBlank()) Say(localError, 14f, color = tones.rust)
            ActRow {
                if (op.kind == "message") Act("改好再发", enabled = !sending) { remove(true) }
                Quiet("撤回待发操作", enabled = !sending) { remove(false) }
                Quiet("先留着", enabled = !sending) { withdrawing = null }
            }
        }
    }
    val experiment = conclusion?.optJSONObject("structured")?.str("experiment").orEmpty()
    if (creatingTask && experiment.isNotBlank()) ConclusionTask(app, experiment) { creatingTask = false }
}

internal fun orderTalk(rows: List<JSONObject>): List<JSONObject> =
    rows.sortedWith(compareBy<JSONObject> { it.optLong("seq", Long.MAX_VALUE) }
        .thenBy { it.str("created_at") }.thenBy { it.str("role") != "user" })

private suspend fun pullConversation(app: AppState, id: String, start: Long): Long {
    var after = start
    do {
        val rows = app.network.get("/items/$id/messages?after_seq=$after&limit=200").objects("messages")
        val next = rows.maxOfOrNull { it.optLong("seq") } ?: after
        withContext(Dispatchers.IO) {
            app.store.atomicRead {
                rows.forEach { row ->
                    val key = "message:$id:${row.str("id")}"
                    val old = cached(app.store, key)
                    if (old.str("updated_at") <= row.str("updated_at") && old.toString() != row.toString()) {
                        app.store.set(key, row.toString())
                    }
                }
            }
        }
        if (rows.size < 200 || next <= after) return next
        after = next
    } while (true)
}

/** 一问一答挨着，换到下一问时拉开。[focus] 是最新那条的编号，重试只给它。 */
@Composable
private fun TalkHistory(app: AppState, item: String, lines: List<TalkLine>, focus: String?, pending: List<Pending>, playback: RecordingPlayer) {
    lines.forEachIndexed { index, line ->
        val own = line.row.str("role") == "user"
        if (index > 0) Gap(if (own && lines[index - 1].row.str("role") != "user") 10.dp else 26.dp)
        key(line.row.str("id")) {
            if (own) OwnTurn(app, line.row, playback)
            else ReplyTurn(app, item, line, line.row.str("id") == focus, pending)
        }
    }
}

/** 用户说的：靠右的浅底楷体。 */
@Composable
private fun OwnTurn(app: AppState, row: JSONObject, playback: RecordingPlayer) {
    val body = row.str("text")
    val attachments = row.objects("attachments")
    val voices = attachments.filter { it.str("kind") == "audio" && it.str("id").isNotBlank() }
    val gallery = attachments.filter { it.str("kind") != "audio" }
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterEnd) {
        Column(Modifier.fillMaxWidth(.86f).wrapContentWidth(Alignment.End)) {
            if (body.isNotBlank() || voices.isNotEmpty()) Column(
                Modifier.align(Alignment.End).background(tones.soft, RoundedCornerShape(20.dp)).padding(horizontal = 15.dp, vertical = 10.dp),
            ) {
                if (body.isNotBlank()) Kai(body, 17f, line = 27f / 17f)
                voices.forEach {
                    CompactVoicePlayer(app, json("audio_id" to it.str("id"), "voice_duration" to it.optLong("duration_ms")), playback,
                        Modifier.offset(x = (-8).dp))
                }
            }
            if (gallery.isNotEmpty()) Box(Modifier.align(Alignment.End).padding(top = 6.dp)) {
                AttachmentsGallery(gallery, app.store, app.network, app::warn)
            }
        }
    }
}

/** 眼下这一问：承接的话小一号，只有问题用大字。 */
@Composable
private fun CurrentAsk(text: String) {
    val (lead, ask) = remember(text) { splitAsk(text) }
    if (lead.isNotEmpty()) Say(lead, 15f, Modifier.padding(bottom = 6.dp), color = tones.quiet, line = 24f / 15f)
    Say(ask, 22f, Modifier.semantics { heading() }, strong = true, line = 34f / 22f)
}

/** 拾页说的：靠左，不加底。 */
@Composable
private fun ReplyTurn(app: AppState, item: String, line: TalkLine, focus: Boolean, pending: List<Pending>) {
    val c = tones
    val row = line.row
    val id = row.str("id")
    val body = row.str("text")
    val status = row.str("status")
    val parts = remember(row) { thinkParts(row) }
    Column(Modifier.fillMaxWidth()) {
        when {
            body.isBlank() -> Unit
            parts.isNotEmpty() -> {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(painterResource(R.drawable.sunset_sparkle), null, Modifier.size(16.dp), tint = c.act)
                    Say(ThinkLabel, 14f, Modifier.semantics { heading() }, color = c.act, strong = true, line = 22f / 14f)
                }
                parts.forEachIndexed { index, (label, text) ->
                    Heading(label, Modifier.padding(top = if (index == 0) 10.dp else 16.dp))
                    Say(text, 16f, Modifier.padding(top = 2.dp), line = 27f / 16f)
                }
            }
            row.str("kind") == "question" -> {
                val (lead, ask) = remember(body) { splitAsk(body) }
                // 没答的问题只留问题本身，退淡一档。
                if (lead.isNotEmpty() && line.note.isEmpty()) Say(lead, 13.5f, Modifier.padding(bottom = 2.dp), color = c.quiet, line = 21f / 13.5f)
                Say(ask, if (line.note.isEmpty()) 16.5f else 15.5f, color = if (line.note.isEmpty()) c.ink else c.quiet, line = 1.64f)
            }
            else -> body.lines().filter(String::isNotBlank).forEachIndexed { index, text ->
                Say(text, 16.5f, Modifier.padding(top = if (index == 0) 0.dp else 8.dp), line = 28f / 16.5f)
            }
        }
        if (line.note.isNotEmpty()) Say(line.note, 13f, Modifier.padding(top = 2.dp), color = c.quiet, line = 21f / 13f)
        val gallery = row.objects("attachments").filter { it.str("kind") != "audio" }
        if (gallery.isNotEmpty()) AttachmentsGallery(gallery, app.store, app.network, app::warn)
        if (status in setOf("queued", "running")) {
            val stopping = pending.any { it.kind == "message_cancel" && it.error.isBlank() }
            val label = when {
                stopping -> "已请求停止，等服务器回应"
                status == "running" -> "拾页在想"
                !app.online || !app.data.paired -> "已存本机，连上后发送"
                pending.any { it.kind in talkOps && it.error.isNotBlank() } -> "这次还没发出去"
                pending.any { it.kind in talkOps } -> "已存本机，等待发送"
                else -> "等拾页回话"
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (status == "running" && !stopping) ThinkingDots(Modifier.padding(end = 10.dp))
                Say(label, 15f, color = c.quiet, line = 24f / 15f)
            }
        }
        if (status in setOf("failed", "cancelled")) {
            // 自己叫停的不算出错。
            if (status == "cancelled") Say("已停止，这句没有答完。", 14f, color = c.quiet)
            else Say(row.optJSONObject("error")?.str("message").orEmpty().ifBlank { "拾页这次没答上。" }, 14f, color = c.rust)
            if (focus) {
                Quiet("重试回复", Flush, enabled = pending.none { it.kind in talkOps }) {
                    app.scope.launch {
                        app.talkReplyAction(item, id, cancel = false).onFailure { app.warn("没能重试，请再试一次。") }
                    }
                }
            }
        }
        val structured = row.optJSONObject("structured")
        if (structured != null && row.str("kind") != "conclusion") {
            listOf("value" to "价值", "feasibility" to "难处", "cost" to "成本", "experiment" to "可以先试", "next_question" to "下一问")
                .forEach { (key, label) ->
                    val text = structured.str(key)
                    if (text.isNotBlank() && text !in body) {
                        Heading(label, Modifier.padding(top = 8.dp))
                        Say(text, 16f)
                    }
                }
            structuredLines(structured, "risks").filter { it !in body }.takeIf { it.isNotEmpty() }?.let {
                Heading("要留意", Modifier.padding(top = 8.dp))
                Say(it.joinToString("\n"), 16f)
            }
        }
        TalkSources(app, row)
    }
}

/** 三个点依次变深，表示服务器正在答。系统关了动画时停着不动。 */
@Composable
private fun ThinkingDots(modifier: Modifier = Modifier) {
    val color = tones.act
    val phase = rememberInfiniteTransition(label = "thinking").animateFloat(
        0f, 3f, infiniteRepeatable(tween(1500, easing = LinearEasing)), label = "thinking-phase",
    )
    Box(modifier.size(width = 28.dp, height = 6.dp).drawBehind {
        repeat(3) { index ->
            val away = (phase.value - index).let { if (it < 0f) it + 3f else it }
            drawCircle(color, 3.dp.toPx(), Offset((3 + 11 * index).dp.toPx(), center.y), alpha = (1f - away * .36f).coerceIn(.28f, 1f))
        }
    })
}

@Composable
private fun TalkSources(app: AppState, row: JSONObject) {
    row.objects("citations").forEach { source ->
        val target = source.str("item_id")
        val snapshot = source.str("snapshot_id")
        val paragraph = source.str("paragraph_id")
        if (target.isNotBlank() && snapshot.isNotBlank() && paragraph.isNotBlank()) {
            val open = { app.go("snapshot:$target/$snapshot|$paragraph") }
            val title = source.str("title")
            if (title.isBlank()) ActionLink("看出处", Flush, external = false, act = open)
            else QuietBox(Flush, act = open) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    Kai(title, 15f, Modifier.weight(1f, fill = false), color = tones.act, medium = true, line = 1.6f)
                    Icon(painterResource(R.drawable.sunset_arrow_right), null, Modifier.size(16.dp), tint = tones.act)
                }
            }
        }
        // 对话引文都是从原文逐字摘的，没有「提炼」类。
        if (source.str("quote").isNotBlank()) Kai(source.str("quote"), 14f, color = tones.quiet, line = 1.6f)
    }
}

@Composable
private fun TalkChoiceButton(label: String, enabled: Boolean, act: () -> Unit) {
    val c = tones
    val source = remember { MutableInteractionSource() }
    val shape = RoundedCornerShape(18.dp)
    Box(
        Modifier
            .pressFeedback(source, enabled)
            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .clickable(source, LocalIndication.current, enabled = enabled, role = Role.Button, onClick = act),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .clip(shape)
                .border(1.dp, c.writeCardStroke, shape)
                .padding(horizontal = 16.dp, vertical = 9.dp),
            contentAlignment = Alignment.Center,
        ) {
            Say(label, 14.5f, color = if (enabled) c.act else c.act.copy(alpha = .45f), strong = true, line = 20f / 14.5f)
        }
    }
}

@Composable
private fun ConclusionBody(app: AppState, item: String, row: JSONObject, turns: Int, makeTask: () -> Unit) {
    val details = row.optJSONObject("structured")
    val decision = details?.str("decision").orEmpty()
    val unresolved = (structuredLines(details, "assumptions") + structuredLines(details, "risks")).distinct()
    val experiment = details?.str("experiment").orEmpty()
    val route = "memory:$item/message|${row.str("id")}"
    val turn = row.str("id")
    Say(if (turns == 0) "整理成这样" else "聊了 $turns 轮，整理成这样", 22f,
        askReveal(turn, 16, AskTiming.Section, AskTiming.ResultFade).semantics { heading() }, strong = true, line = 32f / 22f)
    if (decision.isNotBlank()) {
        Column(askReveal(turn, 16, AskTiming.Section, AskTiming.ResultFade, AskTiming.SectionStagger)) {
            Heading("你已经定了", Modifier.padding(top = 24.dp), size = 14f, lineHeight = 22f)
            Kai(decision, 21f, Modifier.padding(top = 9.dp), line = 33f / 21f)
        }
    }
    if (unresolved.isNotEmpty()) {
        Column(askReveal(turn, 16, AskTiming.Section, AskTiming.ResultFade, AskTiming.SectionStagger * 2)) {
            Heading("还没验证 · 拾页整理", Modifier.padding(top = 23.dp), size = 14f, lineHeight = 22f)
            Say(unresolved.joinToString("\n"), 21f, Modifier.padding(top = 4.dp), line = 33f / 21f)
        }
    }
    if (experiment.isNotBlank()) {
        Column(askReveal(turn, 16, AskTiming.Section, AskTiming.ResultFade, AskTiming.SectionStagger * 3)) {
            Heading("拾页建议先试", Modifier.padding(top = 35.dp), size = 14f, lineHeight = 22f)
            Say(experiment, 17f, Modifier.padding(top = 6.dp), line = 30f / 17f)
        }
    }
    if (decision.isBlank() && unresolved.isEmpty() && experiment.isBlank()) {
        Say(row.str("text").ifBlank { "这次没有整理出结论。" }, 17f, Modifier.padding(top = 20.dp))
    }
    TalkSources(app, row)
    ActRow(Modifier.padding(top = if (experiment.isBlank()) 26.dp else 64.dp)) {
        if (row.str("text").isNotBlank()) {
            Act("放进知识库", width = 128.dp) { app.go(route) }
            Quiet("改写入稿") { app.go("$route|edit") }
        }
        if (experiment.isNotBlank()) Quiet("记成待办", act = makeTask)
    }
}

internal fun structuredLines(details: JSONObject?, key: String): List<String> {
    val items = details?.optJSONArray(key) ?: return emptyList()
    return (0 until items.length()).mapNotNull { (items.opt(it) as? String)?.trim()?.takeIf(String::isNotBlank) }
}

@Composable
private fun ConclusionTask(app: AppState, text: String, close: () -> Unit) {
    var value by rememberSaveable(text) { mutableStateOf(text) }
    var saving by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf("") }
    Paper({ if (!saving) close() }) {
        Say("记成待办", 24f, Modifier.semantics { heading() }, strong = true)
        ThinkField(value, { if (!saving) { value = it; problem = "" } }, "待办内容", kai = true)
        if (problem.isNotBlank()) Say(problem, 14f, color = tones.rust)
        ActRow {
            Act("收下", enabled = !saving && value.isNotBlank()) {
                val record = Capture.record(value.trim(), "", "", false, Kind.task)
                saving = true
                app.scope.launch {
                    when (val result = app.capture(record)) {
                        is SunsetCaptureResult.Created -> {
                            close()
                            app.say("待办已存本机", "看看") { app.go("detail:${result.id}") }
                        }
                        is SunsetCaptureResult.Merged -> problem = "没有新建待办，请再试一次。"
                        is SunsetCaptureResult.Failed -> problem = result.reason
                    }
                    saving = false
                }
            }
            Quiet("先不记", enabled = !saving, act = close)
        }
    }
}

@Composable
internal fun ThinkField(value: String, change: (String) -> Unit, label: String, kai: Boolean) {
    val c = tones
    BasicTextField(value, change, Modifier.fillMaxWidth().heightIn(min = 64.dp).semantics { contentDescription = label }
        .clip(RoundedCornerShape(12.dp)).background(c.soft).padding(12.dp),
        textStyle = if (kai) kaiStyle(20f, c.ink) else sayStyle(17f, c.ink, line = 27f / 17f),
        cursorBrush = SolidColor(c.act), decorationBox = { text ->
            HintedField(if (value.isBlank()) ({ Say(label, 16f, color = c.quiet) }) else null, field = text)
        })
}
