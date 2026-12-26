package app.fubiao.mobile.sunset

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import app.fubiao.mobile.R
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

private val Side = 20.dp
/** 文字链接自带 8 dp 内边距，往左收回去和正文对齐。 */
private val LinkFlush = Modifier.offset(x = (-8).dp)

/** 段落小标题。 */
@Composable
internal fun SectionTitle(text: String, modifier: Modifier = Modifier) =
    Words(text, 14.5f, modifier.semantics { heading() }, color = tones.teal, medium = true, line = 22f / 14.5f)

/** 内容页第一行：小底板加时间或来源。 */
@Composable
private fun RecordHead(kind: Kind, voice: Boolean, text: String, modifier: Modifier = Modifier, heading: Boolean = false) =
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        KindTile(kind, voice = voice, size = 36.dp, label = kindWord(kind))
        Say(text, 12.5f, if (heading) Modifier.weight(1f).semantics { heading() } else Modifier.weight(1f),
            color = tones.sub, lines = if (heading) 1 else Int.MAX_VALUE, line = 18f / 12.5f)
    }

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun IdeaPage(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val voice = record.str("audio_id").isNotBlank()
    val words = recordWords(record)
    val kind = Kind.from(record.str("type"))
    val idea = kind == Kind.idea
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
            Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(top = 12.dp, bottom = 16.dp)) {
                Column(Modifier.padding(horizontal = Side)) {
                    val autoText = !idea && words.isNotBlank() && transcription == VoiceText.Ready && words == record.str("transcript")
                    RecordHead(kind, voice, when {
                        date.isBlank() -> kindWord(kind)
                        !voice -> "$date 记的"
                        else -> "$date 说的" + if (autoText) "，自动转成了文字" else ""
                    })
                    if (words.isNotBlank()) {
                        Words(words, 20f, Modifier.padding(top = 14.dp).semantics { heading() }, color = tones.ink, line = 1.5f)
                    } else if (!voice && photos.isEmpty()) {
                        Say("这一页还没有文字", 20f, Modifier.padding(top = 14.dp).semantics { heading() }, strong = true, line = 1.5f)
                    }
                    if (idea && voice) {
                        CompactVoicePlayer(app, record, player, Modifier.padding(top = 10.dp), caption = "原话")
                    }
                    if (voice && !idea) {
                        FullVoicePlayer(app, record, player, Modifier.padding(top = 20.dp))
                        val state = when {
                            retrying?.error?.isNotBlank() == true -> retrying.error
                            retrying != null -> if (app.online) "等服务器重新转写" else "连上网再转写"
                            else -> transcription.label
                        }
                        if (state.isNotBlank()) Say(state, 13.5f, Modifier.padding(top = 10.dp),
                            color = if (transcription == VoiceText.Failed) tones.rust else tones.sub, line = 20f / 13.5f)
                        if (transcription == VoiceText.Ready) Say("录音一直留着。改了字，也能随时听回原话。", 13.5f,
                            Modifier.padding(top = 10.dp), color = tones.sub, line = 20f / 13.5f)
                        FlowRow(LinkFlush.padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            TideLink(if (words.isBlank()) "补上文字" else "改几个字", arrow = true) { app.go("edit:$id") }
                            if (transcription == VoiceText.Failed && app.data.paired && retrying == null) TideLink("重试转写") {
                                app.scope.launch {
                                    app.write {
                                        if (pending().none { it.target == id && it.kind == "processing" &&
                                                it.payload.optJSONObject("body")?.str("stage") == "transcribe" }) {
                                            app.network.queue("POST", "/items/$id/reprocess", json("stage" to "transcribe"), id, "processing")
                                        }
                                    }.onFailure { app.warn("没能存下转写请求，请再试一次。") }
                                }
                            }
                            if (retrying?.error?.isNotBlank() == true) TideLink("看待传内容", arrow = true) { app.go("pending") }
                        }
                    }
                    if (photos.isNotEmpty()) {
                        Gap(16.dp)
                        AttachmentsGallery(photos, app.store, app.network, app::warn)
                    }
                    val note = record.str("note")
                    if (note.isNotBlank() && note != words) {
                        Say("你的备注", 12.5f, Modifier.padding(top = 20.dp), color = tones.sub, line = 18f / 12.5f)
                        Words(note, modifier = Modifier.padding(top = 4.dp))
                    }
                    if (!idea) TideLink("接着聊", LinkFlush.padding(top = 12.dp), arrow = true) { app.go("talk:$id") }
                }
                VoiceMultipleNotice(record, Modifier.padding(horizontal = Side).padding(top = 14.dp))
                TideVoiceProposalSection(app, record, Modifier.padding(horizontal = Side).padding(top = 16.dp))
                VoiceSupplementsSection(app, record, Modifier.padding(horizontal = Side).padding(top = 16.dp))
                PendingTalkVoiceCard(app, id, Modifier.padding(horizontal = Side).padding(top = 18.dp))
                RecordOrigin(app, record, words)
                if (idea) Column(Modifier.padding(horizontal = Side).padding(top = 28.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    SectionTitle("可以接着想")
                    // 线索只取浮标说过的，用户自己的话不冒充它给的。
                    val trail = remember(messages, words) {
                        extractIdeaTrail(record, messages.filter { it.str("role") == "assistant" }, record.str("title"), words).removePrefix("续：")
                    }
                    if (trail.isNotBlank()) Say(trail, 16.5f, color = tones.body, line = 28f / 16.5f)
                    val quiet = messages.isEmpty() && record.str("processing_mode") != "think" &&
                        record.str("skill").isBlank() && record.optJSONObject("conversation")?.optInt("message_count", 0) in listOf(0, null)
                    Say(if (quiet) "浮标只替你存着。想往下想，叫它一声。" else "想往下想，叫浮标一声。",
                        13.5f, color = tones.sub, line = 20f / 13.5f)
                    ThoughtChoice("问我几个问题", "一次一个，答到想清楚为止") { beginThought(app, record, "grill_me", busy) }
                    ThoughtChoice("看看值不值得做", "价值、难处，和一个能先试的办法") { beginThought(app, record, "value_feasibility", busy) }
                    FlowRow(LinkFlush, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        TideLink("整理成结论") { beginThought(app, record, "conclusion", busy) }
                        if (messages.isNotEmpty()) TideLink("看聊过的", arrow = true) { app.go("talk:$id") }
                    }
                }
            }
    }
}

private fun captureWords(capture: ZonedDateTime, now: ZonedDateTime): String {
    val time = capture.format(DateTimeFormatter.ofPattern("HH:mm"))
    return when (capture.toLocalDate()) {
        now.toLocalDate() -> "今天 $time"
        now.toLocalDate().minusDays(1) -> "昨天 $time"
        else -> capture.format(DateTimeFormatter.ofPattern(if (capture.year == now.year) "M 月 d 日 HH:mm" else "yyyy 年 M 月 d 日 HH:mm"))
    }
}

@Composable
private fun ThoughtChoice(title: String, description: String, action: () -> Unit) =
    TintCard(Tint.Field, act = action) {
        Say(title, 15f, color = tones.teal, strong = true, line = 22f / 15f)
        Say(description, 13.5f, color = tones.sub, line = 20f / 13.5f)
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
            Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(horizontal = Side).padding(top = 12.dp, bottom = 16.dp)) {
                if (record.str("title").isNotBlank()) RecordHead(Kind.from(record.str("type")), voice = false, marked(record),
                    Modifier.padding(bottom = 16.dp), heading = true)
                val notice = when {
                    !app.data.paired -> "写下的话先存本机，连上服务器就会发送。"
                    !app.online -> "离线，连上网就会发送。"
                    loadingProblem -> "暂时读不到最新对话，还能看已存的内容。"
                    else -> ""
                }
                if (conclusion == null) {
                    if (rows.isEmpty()) Say("想从哪里聊起？", 20f, Modifier.semantics { heading() }, strong = true, line = 1.5f)
                    val lines = talkLines(rows)
                    val history = if (question) lines.dropLast(1) else lines
                    TalkHistory(app, id, history, latest?.str("id").takeUnless { question }, pending, playback)
                    if (question) {
                        if (history.isNotEmpty()) Gap(28.dp)
                        Column(askReveal(latest.str("id"), 13, AskTiming.Section, AskTiming.ResultFade)) {
                            CurrentAsk(latest.str("text"))
                            TalkSources(app, latest)
                            // 键盘开着就是在答，收起这两个按钮，也免得收键盘时点到。
                            if (!typing) FlowRow(
                                Modifier.padding(top = 12.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                TideSoft("换个问法", enabled = !busy && !sending) { if (choicesReady) sendQuick(RephraseAsk) }
                                TideSoft("先不答", enabled = !busy && !sending) { if (choicesReady) sendQuick(PassAsk) }
                            }
                        }
                    }
                    if (notice.isNotBlank()) TideNotice(Tint.Warn, R.drawable.fubiao_cloud_alert, notice, modifier = Modifier.padding(top = 16.dp))
                } else {
                    ConclusionBody(app, id, conclusion, talkLines(rows).count { it.row.str("role") == "user" }) { creatingTask = true }
                    if (notice.isNotBlank()) TideNotice(Tint.Warn, R.drawable.fubiao_cloud_alert, notice, modifier = Modifier.padding(top = 16.dp))
                    if (showHistory && rows.size > 1) {
                        SectionTitle("聊过的话", Modifier.padding(top = 32.dp, bottom = 12.dp))
                        TalkHistory(app, id, talkLines(rows.dropLast(1)), null, pending, playback)
                    }
                }
                if (localError.isNotBlank()) Say(localError, 13.5f, Modifier.padding(top = 10.dp), color = tones.rust, line = 20f / 13.5f)
                kept.forEach { recording ->
                    TintCard(Tint.Warn, Modifier.padding(top = 16.dp)) {
                        Say("这段录音还在本机", 14.5f, strong = true, line = 22f / 14.5f)
                        CompactVoicePlayer(app, json("audio_id" to recording.id, "voice_duration" to recording.durationMs), playback)
                        TideLink("发送这段录音", LinkFlush, enabled = !busy && !sending) {
                            sending = true
                            app.scope.launch {
                                if (!app.send(id, audioId = recording.id, durationMs = recording.durationMs))
                                    localError = "录音还在，请再试一次。"
                                kept = app.pendingRecordings().filter { it.route in setOf("talk:$id", "detail:$id") }
                                sending = false
                            }
                        }
                    }
                }
                pending.firstOrNull { it.error.isNotBlank() }?.let { failed ->
                    TintCard(Tint.Error, Modifier.padding(top = 16.dp)) {
                        Say(failed.error, 14.5f, color = tones.rust, line = 22f / 14.5f)
                        FlowRow(LinkFlush, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            if (failed.id in rejected) TideLink("处理未发送的话") { withdrawing = failed }
                            else TideLink("重试发送", enabled = app.online && app.data.paired) {
                                app.scope.launch { app.network.sync(manual = true) }
                            }
                            TideLink("看待传内容", arrow = true) { app.go("pending") }
                        }
                    }
                }
            }
    }
    withdrawing?.let { op ->
        TideSheet("处理未发送的操作", { if (!sending) withdrawing = null }) {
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
            if (localError.isNotBlank()) Say(localError, 13.5f, color = tones.rust, line = 20f / 13.5f)
            if (op.kind == "message") TidePrimary("改好再发", Modifier.fillMaxWidth(), enabled = !sending) { remove(true) }
            TideSoft("撤回待发操作", Modifier.fillMaxWidth(), enabled = !sending) { remove(false) }
            TideLink("先留着", Modifier.align(Alignment.CenterHorizontally), enabled = !sending) { withdrawing = null }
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

/** 用户说的：靠右的薄荷底。 */
@Composable
private fun OwnTurn(app: AppState, row: JSONObject, playback: RecordingPlayer) {
    val body = row.str("text")
    val attachments = row.objects("attachments")
    val voices = attachments.filter { it.str("kind") == "audio" && it.str("id").isNotBlank() }
    val gallery = attachments.filter { it.str("kind") != "audio" }
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterEnd) {
        Column(Modifier.fillMaxWidth(.86f).wrapContentWidth(Alignment.End)) {
            if (body.isNotBlank() || voices.isNotEmpty()) Column(
                Modifier.align(Alignment.End).clip(RoundedCornerShape(18.dp)).background(tones.mint)
                    .padding(horizontal = 14.dp, vertical = 10.dp),
            ) {
                if (body.isNotBlank()) Words(body)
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
    if (lead.isNotEmpty()) Say(lead, 15f, Modifier.padding(bottom = 6.dp), color = tones.body, line = 24f / 15f)
    Words(ask, 20f, Modifier.semantics { heading() }, color = tones.ink, medium = true, line = 1.5f)
}

/** 浮标说的：靠左，不加底。 */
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
                    Icon(painterResource(R.drawable.sunset_sparkle), null, Modifier.size(16.dp), tint = c.teal)
                    SectionTitle(ThinkLabel)
                }
                parts.forEachIndexed { index, (label, text) ->
                    SectionTitle(label, Modifier.padding(top = if (index == 0) 10.dp else 16.dp))
                    Say(text, 16.5f, Modifier.padding(top = 2.dp), color = c.body, line = 28f / 16.5f)
                }
            }
            row.str("kind") == "question" -> {
                val (lead, ask) = remember(body) { splitAsk(body) }
                // 没答的问题只留问题本身，退淡一档。
                if (lead.isNotEmpty() && line.note.isEmpty()) Say(lead, 13.5f, Modifier.padding(bottom = 2.dp), color = c.sub, line = 20f / 13.5f)
                Say(ask, if (line.note.isEmpty()) 16.5f else 15f, color = if (line.note.isEmpty()) c.ink else c.sub, line = 28f / 16.5f)
            }
            else -> body.lines().filter(String::isNotBlank).forEachIndexed { index, text ->
                Say(text, 16.5f, Modifier.padding(top = if (index == 0) 0.dp else 8.dp), color = c.body, line = 28f / 16.5f)
            }
        }
        if (line.note.isNotEmpty()) Say(line.note, 12.5f, Modifier.padding(top = 2.dp), color = c.sub, line = 18f / 12.5f)
        val gallery = row.objects("attachments").filter { it.str("kind") != "audio" }
        if (gallery.isNotEmpty()) AttachmentsGallery(gallery, app.store, app.network, app::warn)
        if (status in setOf("queued", "running")) {
            val stopping = pending.any { it.kind == "message_cancel" && it.error.isBlank() }
            val label = when {
                stopping -> "已请求停止，等服务器回应"
                status == "running" -> "浮标在想"
                !app.online || !app.data.paired -> "已存本机，连上后发送"
                pending.any { it.kind in talkOps && it.error.isNotBlank() } -> "这次还没发出去"
                pending.any { it.kind in talkOps } -> "已存本机，等待发送"
                else -> "等浮标回话"
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (status == "running" && !stopping) ThinkingDots(Modifier.padding(end = 10.dp))
                Say(label, 15f, color = c.sub, line = 24f / 15f)
            }
        }
        if (status in setOf("failed", "cancelled")) {
            // 自己叫停的不算出错。
            if (status == "cancelled") Say("已停止，这句没有答完。", 13.5f, color = c.sub)
            else Say(row.optJSONObject("error")?.str("message").orEmpty().ifBlank { "浮标这次没答上。" }, 13.5f, color = c.rust)
            if (focus) {
                TideLink("重试回复", LinkFlush, enabled = pending.none { it.kind in talkOps }) {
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
                        SectionTitle(label, Modifier.padding(top = 10.dp))
                        Say(text, 16.5f, color = c.body, line = 28f / 16.5f)
                    }
                }
            structuredLines(structured, "risks").filter { it !in body }.takeIf { it.isNotEmpty() }?.let {
                SectionTitle("要留意", Modifier.padding(top = 10.dp))
                Say(it.joinToString("\n"), 16.5f, color = c.body, line = 28f / 16.5f)
            }
        }
        TalkSources(app, row)
    }
}

/** 三个点依次变深，表示服务器正在答。系统关了动画时停着不动。 */
@Composable
private fun ThinkingDots(modifier: Modifier = Modifier) {
    val color = tones.teal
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

/** 出处的原话放薄荷卡，能定位时整张卡点开。 */
@Composable
private fun TalkSources(app: AppState, row: JSONObject) {
    row.objects("citations").forEach { source ->
        val target = source.str("item_id")
        val snapshot = source.str("snapshot_id")
        val paragraph = source.str("paragraph_id")
        val quote = source.str("quote")
        val open: (() -> Unit)? = if (target.isBlank() || snapshot.isBlank() || paragraph.isBlank()) null
            else ({ app.go("snapshot:$target/$snapshot|$paragraph") })
        // 对话引文都是从原文逐字摘的，没有「提炼」类。
        if (open != null || quote.isNotBlank()) TintCard(Tint.Mint, Modifier.padding(top = 10.dp), act = open) {
            if (open != null) Say(source.str("title").ifBlank { "看出处" }, 14.5f, color = tones.teal, strong = true, lines = 2, line = 22f / 14.5f)
            if (quote.isNotBlank()) Words(quote, 14.5f, line = 22f / 14.5f)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ConclusionBody(app: AppState, item: String, row: JSONObject, turns: Int, makeTask: () -> Unit) {
    val details = row.optJSONObject("structured")
    val decision = details?.str("decision").orEmpty()
    val unresolved = (structuredLines(details, "assumptions") + structuredLines(details, "risks")).distinct()
    val experiment = details?.str("experiment").orEmpty()
    val route = "memory:$item/message|${row.str("id")}"
    val turn = row.str("id")
    Words(if (turns == 0) "整理成这样" else "聊了 $turns 轮，整理成这样", 24f,
        askReveal(turn, 13, AskTiming.Section, AskTiming.ResultFade).semantics { heading() }, color = tones.ink, medium = true, line = 34f / 24f)
    if (decision.isNotBlank()) {
        TintCard(Tint.Mint, askReveal(turn, 13, AskTiming.Section, AskTiming.ResultFade, AskTiming.SectionStagger).padding(top = 20.dp)) {
            SectionTitle("你已经定了")
            Words(decision, 20f, color = tones.ink, line = 1.5f)
        }
    }
    if (unresolved.isNotEmpty()) {
        Column(askReveal(turn, 13, AskTiming.Section, AskTiming.ResultFade, AskTiming.SectionStagger * 2).padding(top = 24.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                SectionTitle("还没验证")
                Say("浮标整理", 12.5f, color = tones.sub, line = 18f / 12.5f)
            }
            unresolved.forEach { Say(it, 16.5f, Modifier.padding(top = 6.dp), color = tones.body, line = 28f / 16.5f) }
        }
    }
    if (experiment.isNotBlank()) {
        Column(askReveal(turn, 13, AskTiming.Section, AskTiming.ResultFade, AskTiming.SectionStagger * 3).padding(top = 24.dp)) {
            SectionTitle("浮标建议先试")
            Say(experiment, 16.5f, Modifier.padding(top = 6.dp), color = tones.body, line = 28f / 16.5f)
        }
    }
    if (decision.isBlank() && unresolved.isEmpty() && experiment.isBlank()) {
        Say(row.str("text").ifBlank { "这次没有整理出结论。" }, 16.5f, Modifier.padding(top = 20.dp), color = tones.body, line = 28f / 16.5f)
    }
    TalkSources(app, row)
    val written = row.str("text").isNotBlank()
    if (written) TidePrimary("放进知识库", Modifier.fillMaxWidth().padding(top = 28.dp)) { app.go(route) }
    FlowRow(Modifier.fillMaxWidth().padding(top = if (written) 4.dp else 20.dp), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally)) {
        if (written) TideLink("改写入稿") { app.go("$route|edit") }
        if (experiment.isNotBlank()) TideLink("记成待办", act = makeTask)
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
    TideSheet("记成待办", { if (!saving) close() }) {
        TideField(value, { if (!saving) { value = it; problem = "" } }, "待办内容",
            Modifier.fillMaxWidth().semantics { contentDescription = "待办内容" }, singleLine = false)
        if (problem.isNotBlank()) Say(problem, 13.5f, color = tones.rust, line = 20f / 13.5f)
        TidePair("先不记", "收下", { if (!saving) close() }, {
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
        }, enabled = !saving && value.isNotBlank())
    }
}
