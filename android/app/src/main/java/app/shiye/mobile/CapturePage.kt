package app.shiye.mobile

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.togetherWith
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale

private const val WaveSamples = 58

@Composable
fun CapturePage(store: Store, voice: Voice, openVoice: Boolean, active: Boolean, show: (String) -> Unit, saved: (String) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var draft by remember(store) { mutableStateOf(store.captureDraft()) }
    var duration by remember { mutableLongStateOf(draft.duration) }
    var state by remember { mutableStateOf(if (draft.audio.isBlank()) "idle" else "ready") }
    var thinking by rememberSaveable { mutableStateOf(false) }
    val canThink = remember { Network(context).everPaired }
    var recordingPage by rememberSaveable { mutableStateOf(openVoice || draft.hasVoice) }
    var playing by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var discarding by remember { mutableStateOf(false) }
    var samples by remember { mutableStateOf(emptyList<Float>()) }
    val input = draft.text
    val audio = draft.audio
    fun persist(next: CaptureDraft) {
        store.saveCaptureDraft(next)
        draft = next
    }
    fun start() {
        val id = uuid()
        runCatching {
            persist(draft.copy(recording = id, interrupted = false))
            voice.start(store.audio(id))
            duration = 0L
            samples = emptyList()
            state = "recording"
            playing = false
        }.onFailure {
            persist(draft.copy(recording = ""))
            show("麦克风无法开始录音。请重试或使用文字。")
        }
    }
    fun finish() {
        val id = draft.recording
        if (id.isBlank()) return
        runCatching {
            val finished = voice.finish()
            val previous = draft.audio
            persist(draft.completed(id, finished))
            if (previous.isNotBlank()) store.audio(previous).delete()
            duration = finished
            state = "ready"
        }.onFailure {
            persist(draft.copy(recording = "", interrupted = true))
            duration = draft.duration
            state = if (draft.audio.isBlank()) "idle" else "ready"
            show("这段录音未能完成。已有的录音和核对文字仍保留。")
        }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (!active) return@rememberLauncherForActivityResult
        if (granted) start() else show("麦克风权限未开启。你可以继续输入文字。")
    }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current
    if (active) DisposableEffect(lifecycle) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_PAUSE && state in listOf("recording", "paused")) finish()
        }
        lifecycle.lifecycle.addObserver(observer)
        onDispose {
            lifecycle.lifecycle.removeObserver(observer)
            if (state in listOf("recording", "paused")) finish()
            voice.closePlayback()
        }
    }
    if (active) LaunchedEffect(Unit) {
        val interrupted = draft.recording
        if (interrupted.isNotBlank()) {
            val file = store.audio(interrupted)
            val recovered = withContext(Dispatchers.IO) { playableDuration(file) }
            if (draft.recording == interrupted && state !in listOf("recording", "paused")) {
                val previous = draft.audio
                if (recovered == null) {
                    persist(draft.copy(recording = "", interrupted = true))
                    file.delete()
                } else {
                    persist(draft.completed(interrupted, recovered))
                    if (previous.isNotBlank()) store.audio(previous).delete()
                    duration = recovered
                    state = "ready"
                }
            }
        }
    }
    if (active) LaunchedEffect(audio, state, draft.recognition, draft.recording, discarding, busy) {
        if (state == "ready" && audio.isNotBlank() && draft.recording.isBlank() &&
            draft.recognition == "pending" && !discarding && !busy) {
            val result = transcribeLocally(context, store.audio(audio))
            val next = draft.recognized(audio, result)
            if (next != draft) persist(next)
        }
    }
    LaunchedEffect(state) {
        while (state == "recording") {
            duration = voice.milliseconds()
            samples = (samples + runCatching { voice.amplitude() }.getOrDefault(0f)).takeLast(WaveSamples)
            delay(100)
        }
    }
    ScrollPage {
        Meta(displayTime(now()) + if (recordingPage) " / 语音" else " / 文字")
        Reveal(recordingPage) {
            Panel {
                Title(String.format(Locale.ROOT, "%02d:%02d", duration / 60000, duration / 1000 % 60))
                AnimatedContent(state, transitionSpec = { fadeIn(tween(130, 65)) togetherWith fadeOut(tween(70)) }, label = "recording-state") { currentState ->
                    Meta(when (currentState) {
                        "recording" -> "正在录音"
                        "paused" -> "录音已暂停"
                        "ready" -> "录音已保存在本机"
                        else -> "点击开始录音"
                    })
                }
                // Keep the controls still when the first sample arrives or recording restarts.
                val waveActive by animateColorAsState(
                    if (state == "recording") ShiyePalette.orange else ShiyePalette.pine,
                    tween(FeedbackMillis), label = "wave-tail"
                )
                val waveBase = ShiyePalette.pine
                Canvas(Modifier.fillMaxWidth().height(46.dp)) {
                    val center = size.height / 2
                    val spacing = size.width / WaveSamples
                    drawLine(waveBase.copy(alpha = .18f), Offset(0f, center), Offset(size.width, center), 1.dp.toPx())
                    samples.forEachIndexed { index, level ->
                        val x = (WaveSamples - samples.size + index + 0.5f) * spacing
                        val half = (0.065f + level.coerceIn(0f, 1f) * 0.43f) * size.height
                        drawLine(if (index >= samples.size - 8) waveActive else waveBase,
                            Offset(x, center - half), Offset(x, center + half),
                            strokeWidth = 2.dp.toPx(), cap = StrokeCap.Round)
                    }
                }
            }
            if (draft.interrupted) Meta("上次录音被中断。已完成的录音和核对文字仍可使用。", true)
            Actions {
                when (state) {
                    "recording" -> {
                        Secondary("暂停录音") { runCatching { voice.pause(); state = "paused" }.onFailure { show("无法暂停录音。") } }
                        Secondary("结束录音") { finish() }
                    }
                    "paused" -> {
                        Secondary("继续录音") { runCatching { voice.resume(); state = "recording" }.onFailure { show("无法继续录音。") } }
                        Secondary("结束录音") { finish() }
                    }
                    else -> {
                        Secondary(if (state == "ready") "重新录制" else "开始录音", !busy && draft.recording.isBlank()) {
                            if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) start()
                            else permission.launch(Manifest.permission.RECORD_AUDIO)
                        }
                        if (state == "ready") Secondary(if (playing) "停止回听" else "回听录音") {
                            if (playing) {
                                voice.closePlayback()
                                playing = false
                            } else runCatching {
                                voice.play(store.audio(audio)) { playing = false }; playing = true
                            }.onFailure { show("这段录音无法播放。") }
                        }
                    }
                }
            }
            Section("核对转写")
            Reveal(audio.isNotBlank() && state == "ready") {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    BusyIndicator(draft.recognition == "pending")
                    Meta(when (draft.recognition) {
                        "pending" -> "正在本机转写…"
                        "ready" -> "本机转写已就绪，可修改后发送。"
                        "unavailable" -> "本机中文离线转写不可用。可回听、手动输入，或发送后转写。"
                        else -> "本机转写未完成。可重试、回听或手动输入。"
                    }, draft.recognition in listOf("unavailable", "failed"))
                }
                if (draft.recognition in listOf("failed", "unavailable")) Secondary("重试本机转写", !busy) {
                    persist(draft.copy(recognition = "pending"))
                }
                if (draft.suggestion.isNotBlank() && draft.suggestion != input) {
                    Meta("本机转写建议")
                    Text(draft.suggestion)
                    Secondary("采用转写建议", !busy) { persist(draft.editText(draft.suggestion)) }
                }
            }
            Meta("发送前，录音和文字仅保存在这台设备。")
            if (audio.isNotBlank() && input.isBlank()) Meta(
                if (draft.shouldKeepBlank) "已清空文字，发送后服务器转写不会自动填入记录文字。"
                else "文字留空时，发送后的服务器转写可填入记录文字。"
            )
        }
        Field(input, { if (!busy) persist(draft.editText(it)) },
            if (recordingPage) "核对文字" else "记下一件事", lines = 5)
        if (!recordingPage) Secondary("改用语音") { recordingPage = true }
        Line()
        // 从未连接服务器时不提供思考；阅读会自动提炼，也不需要选。
        if (canThink && draft.kind != Kind.article) Section("这次怎么处理？")
        if (canThink && draft.kind != Kind.article) listOf(false to ("仅保存" to "等我想聊的时候再说。"), true to ("主动思考" to "给出价值假设和一个验证问题。"))
            .forEach { (key, labels) ->
                Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).selectable(key == thinking, role = Role.RadioButton) {
                    thinking = key
                }, verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = thinking == key, onClick = null)
                    Column(Modifier.padding(start = 12.dp)) { Section(labels.first); Meta(labels.second) }
                }
            }
        if (canThink && draft.kind != Kind.article) Meta("只对本次生效，下次仍默认仅保存。")
        Section("类型")
        Actions {
            Kind.entries.forEach { option ->
                FilterChip(selected = option == draft.kind, onClick = { if (!busy) persist(draft.copy(chosen = option)) },
                    label = { Text(option.label) })
            }
        }
        if (recordingPage && (draft.hasVoice || input.isNotBlank())) {
            Secondary("取消录入", !busy) { discarding = true }
        }
        Primary(if (busy) "正在保存…" else "发送并保存", draft.recording.isBlank() && (input.isNotBlank() || audio.isNotBlank()), busy = busy) {
            busy = true
            val recordedInput = input
            val keepBlank = draft.shouldKeepBlank
            scope.launch {
                runCatching {
                    val submitText = if (keepBlank) "" else input
                    val record = Capture.record(submitText, "", audio, thinking && canThink, draft.chosen ?: Capture.defaultKind(submitText))
                        .put("voice_duration", duration).put("local_transcript", draft.suggestion)
                    withContext(Dispatchers.IO) { store.submitCaptureDraft(record, keepBlank) }
                }.onSuccess { (id, duplicate) ->
                    draft = CaptureDraft()
                    duration = 0L
                    thinking = false
                    state = "idle"
                    show(when {
                        containsNullCharacter(recordedInput) -> "已保留本机原文。内容含 U+0000，需修正同步稿后上传。"
                        duplicate -> "已有这条记录，本次备注已保留。"
                        else -> "已存本机。"
                    })
                    saved(id)
                }.onFailure { show("保存失败，输入仍保留。") }
                busy = false
            }
        }
    }
    if (discarding) AlertDialog(
        onDismissRequest = { discarding = false }, title = { Text("丢弃录音草稿？") },
        text = { Text("将删除本机录音和核对文字。") },
        dismissButton = { TextButton({ discarding = false }) { Text("继续编辑") } },
        confirmButton = {
            TextButton({
                voice.abort()
                voice.closePlayback()
                val files = listOf(draft.audio, draft.recording).filter(String::isNotBlank)
                persist(CaptureDraft())
                files.forEach { store.audio(it).delete() }
                duration = 0L
                state = "idle"
                playing = false
                samples = emptyList()
                thinking = false
                discarding = false
            }) { Text("丢弃草稿") }
        }
    )
}
