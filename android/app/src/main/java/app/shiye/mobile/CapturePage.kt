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
    var chosen by rememberSaveable { mutableStateOf(Kind.idea.name) }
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
        Section("这次怎么处理？")
        listOf(false to ("仅保存" to "等我想聊的时候再说。"), true to ("主动思考" to "给出价值假设和一个验证问题。"))
            .forEach { (key, labels) ->
                Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).selectable(key == thinking, role = Role.RadioButton) {
                    thinking = key
                }, verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = thinking == key, onClick = null)
                    Column(Modifier.padding(start = 12.dp)) { Section(labels.first); Meta(labels.second) }
                }
            }
        Meta("只对本次生效，下次仍默认仅保存。")
        Section("类型")
        Actions {
            Kind.entries.map { it.name to it.label }.forEach { (key, label) ->
                FilterChip(selected = key == chosen, onClick = { chosen = key }, label = { Text(label) })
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
                    val record = Capture.record(submitText, "", audio, thinking, Kind.from(chosen))
                        .put("voice_duration", duration).put("local_transcript", draft.suggestion)
                    withContext(Dispatchers.IO) { store.submitCaptureDraft(record, keepBlank) }
                }.onSuccess { (id, duplicate) ->
                    draft = CaptureDraft()
                    duration = 0L
                    thinking = false
                    chosen = Kind.idea.name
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
                chosen = ""
                discarding = false
            }) { Text("丢弃草稿") }
        }
    )
}

@Composable
fun SyncPage(store: Store, network: Network, updater: UpdateController, queue: List<Pending>, conflicts: Set<String>, paired: Boolean, show: (String) -> Unit,
             go: (String) -> Unit, sync: () -> Unit) {
    val scope = rememberCoroutineScope()
    val revision by store.changes.collectAsState()
    var base by rememberSaveable { mutableStateOf(network.base) }
    var code by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by rememberSaveable { mutableStateOf("") }
    val grouped = queue.groupBy { it.target }
    val configuredBase = remember(revision) { network.configuredBase() }
    val needsRecovery = remember(revision, paired) { paired && network.needsServerRecovery }
    val queueHeadline = when {
        queue.isEmpty() -> "同步与缓存"
        queue.size != grouped.size -> "还有 ${grouped.size} 条记录 · ${queue.size} 项操作待传"
        else -> "还有 ${grouped.size} 条记录待传"
    }
    ScrollPage {
        Title(queueHeadline)
        val last = remember(revision) { store.get("last_sync") }
        val syncError = remember(revision) { store.get("sync_error") }
        Panel(needsRecovery || syncError.isNotBlank()) {
            Section(when {
                !paired -> "本机模式"
                needsRecovery -> "服务器地址未恢复"
                syncError.isNotBlank() -> "同步遇到问题"
                conflicts.isNotEmpty() -> "有同步冲突待处理"
                queue.isEmpty() && last.isNotBlank() -> "已同步"
                else -> "等待同步"
            })
            Meta(when {
                needsRecovery -> syncError.ifBlank { Network.RECOVERY_REQUIRED_MESSAGE }
                syncError.isNotBlank() -> syncError
                paired -> "待传内容保存在本机。"
                else -> "配对后，其他设备可以接续本机记录。"
            })
            if (paired && configuredBase.isNotBlank()) Meta("服务器 · $configuredBase")
            if (last.isNotBlank()) Meta("上次成功同步 · " + displayTime(last))
        }
        val featureError = store.get("feature_error")
        if (paired && !needsRecovery && featureError.isNotBlank()) Meta(featureError, true)
        if (paired && !needsRecovery) {
            Primary(if (busy) "正在同步…" else "重试同步", busy = busy) {
                busy = true
                scope.launch {
                    val result = network.sync(manual = true)
                    show(if (result && network.paired) "已检查同步状态。" else "请查看同步状态与待传队列。")
                    busy = false
                }
            }
        }
        (grouped.keys + conflicts).forEach { id ->
            val operations = grouped[id].orEmpty()
            val record = store.record(id)
            val message = operations.lastOrNull { it.error.isNotBlank() }?.error
            if (record == null) {
                Section(when (operations.firstOrNull()?.kind) {
                    "question" -> "跨历史问答"
                    "memory" -> "精选知识"
                    else -> "待传操作"
                })
                Meta(message ?: "等待同步", message != null)
            } else {
                ItemRow(record, recordSync(record, operations, id in conflicts)) { go("detail:$id") }
                if (operations.isNotEmpty()) {
                    val labels = operations.map { op ->
                        when (op.kind) {
                            "capture" -> "新增记录"
                            "message" -> "发送追问"
                            "message_retry" -> "重试回复"
                            "skill" -> "启用 Skill"
                            "skill_exit" -> "退出 Skill"
                            "reminder" -> "提醒变更"
                            "manual" -> "补充正文"
                            "memory" -> "精选同步"
                            "patch" -> "修改记录"
                            "delete" -> "删除记录"
                            else -> "待传操作"
                        }
                    }.distinct().joinToString(" · ")
                    Meta("待传操作（${operations.size} 项）：$labels")
                }
                if (message != null) Meta(message, true)
                if (operations.any { it.kind == "reminder" }) Meta("改期未同步，其他设备上的旧提醒仍可能响起。", true)
            }
        }
        if (!paired || needsRecovery) {
            Line()
            Section(if (needsRecovery) "恢复服务器连接" else "配对设备")
            if (needsRecovery) Reveal(busy) { LinearProgressIndicator(Modifier.fillMaxWidth()) }
            if (needsRecovery) Meta("设备令牌仍在，但启动后未能恢复服务器地址或配对信息。填入原服务器地址可先尝试恢复，也可使用新配对码重新配对，本机记录和待传队列均会保留。")
            else Meta("填写拾页服务器地址（如 https://example.com，不含 /v1），并在服务端运行 shiye pair-code 获取一次性配对码。")
            Field(base, { base = it }, "服务器地址（HTTPS）")
            Field(code, { code = it }, if (needsRecovery) "一次性配对码（重新配对时填写）" else "一次性配对码", secret = true)
            Reveal(error.isNotBlank()) { Meta(error, true) }
            if (needsRecovery) {
                Primary("恢复服务器地址", base.isNotBlank() && !busy) {
                    busy = true
                    error = ""
                    scope.launch {
                        runCatching { network.recoverServer(base) }.onSuccess {
                            show("已恢复服务器地址，开始同步。")
                            sync()
                        }.onFailure { error = it.message ?: "无法恢复服务器地址，请核对地址或重新配对。" }
                        busy = false
                    }
                }
                Secondary("重新配对并同步", base.isNotBlank() && code.isNotBlank() && !busy) {
                    busy = true
                    error = ""
                    scope.launch {
                        runCatching { network.pair(base, code) }.onSuccess {
                            code = ""
                            show("设备已重新配对，本机记录与队列已保留。")
                            sync()
                        }.onFailure { error = it.message ?: "无法连接服务器。" }
                        busy = false
                    }
                }
            } else {
                Primary("配对并同步", code.isNotBlank(), busy = busy) {
                    busy = true
                    error = ""
                    scope.launch {
                        runCatching { network.pair(base, code) }.onSuccess {
                            code = ""
                            show("设备已配对。")
                            sync()
                        }.onFailure { error = it.message ?: "无法连接服务器。" }
                        busy = false
                    }
                }
            }
        } else {
            val capabilities = cached(store, "capabilities")
            listOf("ai" to "智能分析", "transcription" to "语音转写").forEach { (key, label) ->
                capabilities.optJSONObject(key)?.let { info ->
                    if (info.optBoolean("available")) {
                        Meta("$label · " + listOf(info.str("inference_location"), info.str("data_sent")).filter(String::isNotBlank).joinToString(" · "))
                    } else Meta("$label · " + info.str("reason").ifBlank { "暂不可用" }, true)
                }
            }
        }
        val themeMode = remember(revision) { ThemeMode.from(store.get("theme_mode")) }
        Line()
        Section("外观主题")
        Meta("选择浅色纸面、暗夜松墨，或自动跟随系统设置。")
        Surface(color = ShiyePalette.moss, shape = androidx.compose.foundation.shape.RoundedCornerShape(14.dp), modifier = Modifier.fillMaxWidth()) {
            Row(Modifier.fillMaxWidth().padding(6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                ThemeMode.entries.forEach { option ->
                    val selected = themeMode == option
                    Surface(
                        color = if (selected) ShiyePalette.pine else ShiyePalette.moss,
                        shape = androidx.compose.foundation.shape.RoundedCornerShape(10.dp),
                        modifier = Modifier.weight(1f).heightIn(min = 44.dp)
                            .selectable(selected, role = Role.RadioButton) { store.set("theme_mode", option.key) }
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Text(
                                option.label,
                                color = if (selected) ShiyePalette.onPine else ShiyePalette.quiet,
                                style = MaterialTheme.typography.labelLarge
                            )
                        }
                    }
                }
            }
        }
        Line()
        Section("应用更新")
        val autoCheck = remember(revision) { AppUpdater.autoCheckEnabled(store) }
        val lastUpdateCheck = remember(revision) { store.get("update_last_check_at") }
        val updateState = updater.state
        Panel(updateState is UpdateState.Error) {
            Text("当前版本 · v${updater.currentVersionName} (${updater.currentVersionCode})", style = MaterialTheme.typography.bodyMedium)
            Meta(when (updateState) {
                is UpdateState.Checking -> "正在检查新版本…"
                is UpdateState.Available -> "发现新版本 v${updateState.manifest.versionName}（${formatByteSize(updateState.manifest.byteSize)}）"
                is UpdateState.Downloading -> {
                    val total = updateState.total.coerceAtLeast(1L)
                    val pct = ((updateState.downloaded * 100L) / total).coerceIn(0L, 100L)
                    "正在下载 v${updateState.manifest.versionName}（$pct%）…"
                }
                is UpdateState.PermissionRequired -> "v${updateState.manifest.versionName} 已下载，等待开启安装权限。"
                is UpdateState.ReadyToInstall -> "v${updateState.manifest.versionName} 已准备就绪，可立即安装。"
                is UpdateState.UpToDate -> "已是最新版本（最新 v${updateState.manifest.versionName}）。"
                is UpdateState.Error -> updateState.message
                is UpdateState.Idle -> if (lastUpdateCheck.isNotBlank()) "上次检查 · ${displayTime(lastUpdateCheck)}" else "将自动检查拾页新版本。"
            }, updateState is UpdateState.Error)
        }
        Actions {
            when (updateState) {
                is UpdateState.Available -> Secondary("更新到 v${updateState.manifest.versionName}") {
                    updater.openDialog()
                }
                is UpdateState.PermissionRequired -> Secondary("继续安装 v${updateState.manifest.versionName}") {
                    updater.openDialog()
                }
                is UpdateState.ReadyToInstall -> Secondary("安装 v${updateState.manifest.versionName}") {
                    updater.triggerInstall(updateState.manifest, updateState.apkFile)
                }
                else -> Secondary(
                    if (updateState is UpdateState.Checking) "正在检查…" else "检查更新",
                    enabled = updateState !is UpdateState.Checking && updateState !is UpdateState.Downloading
                ) {
                    updater.check(manual = true)
                }
            }
            Secondary(if (autoCheck) "已开启自动检查" else "已关闭自动检查") {
                store.set("auto_update_check", if (autoCheck) "false" else "true")
            }
        }
        Line()
        Secondary("提醒权限与设置") { go("settings") }
    }
}
