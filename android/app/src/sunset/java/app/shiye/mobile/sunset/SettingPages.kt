package app.shiye.mobile.sunset

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.shiye.mobile.*
import app.shiye.mobile.R
import kotlinx.coroutines.delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.URI
import java.time.ZoneId

/** 页首的大标题。 */
@Composable
internal fun SettingTitle(text: String, modifier: Modifier = Modifier, size: Float = 28f) =
    SettingTitle(text, modifier, size, if (size == 28f) 42f else size * 1.45f)

@Composable
internal fun SettingTitle(text: String, modifier: Modifier = Modifier, size: Float, height: Float) =
    Say(text, size, modifier.semantics { heading() }, strong = true, line = height / size)

/** 要去的页就是上一页时直接返回，免得两页来回叠。 */
private fun AppState.goOrBack(route: String) = if (stack.lastOrNull() == route) back() else go(route)

@Composable
internal fun SettingsPage(app: AppState) = PlainPage(app) {
    val c = tones
    val context = app.context
    val store = app.store
    val revision = app.data.revision
    val now = rememberNow()
    val zone = ZoneId.systemDefault()
    val paired = app.data.paired
    val everPaired = app.data.everPaired
    val recovery = remember(revision, paired) { paired && app.network.needsServerRecovery }
    val host = remember(revision) { runCatching { URI(app.network.configuredBase()).host }.getOrNull().orEmpty() }
    val error = remember(revision) { store.get("sync_error") }
    val featureError = remember(revision) { store.get("feature_error") }
    val capabilities = remember(revision) { cached(store, "capabilities") }
    val synced = remember(revision, now) { instantOf(store.get("last_sync"))?.let { syncedAgo(it, now, zone) }.orEmpty() }
    val waiting = remember(revision) { (app.data.queue.map { it.target } + app.data.conflicts).distinct().size }
    // 另一台设备被指定为提醒设备时，这台手机不会响。
    val elsewhere = remember(revision, paired) {
        paired && !runCatching { JSONObject(store.get("device")) }.getOrDefault(JSONObject()).optBoolean("is_primary_reminder", true)
    }
    var busy by remember { mutableStateOf(false) }
    var licences by rememberSaveable { mutableStateOf(false) }

    var canNotify by remember { mutableStateOf(Reminders.canNotify(context)) }
    var canExact by remember { mutableStateOf(Reminders.canExact(context)) }
    fun recheck() {
        canNotify = Reminders.canNotify(context)
        canExact = Reminders.canExact(context)
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        // 从系统设置回来时重新读一次权限。重新登记提醒由 MainActivity 回前台时在后台做。
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_RESUME) recheck() }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        recheck()
        app.scope.launch {
            withContext(Dispatchers.IO) { Reminders.refresh(context) }
            app.sync()
        }
    }
    fun open(intent: Intent) {
        runCatching { context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            .onFailure { app.warn("打不开系统设置，请手动打开。") }
    }

    Column(Modifier.fillMaxSize()) {
        TopRow(app::back)
        Column(Modifier.weight(1f).navigationBarsPadding().verticalScroll(rememberScrollState()).padding(bottom = 32.dp)) {
            SettingTitle("设置", Modifier.padding(horizontal = Margin).padding(top = 8.dp), 34f, 48f)
            val status = syncStatus(paired, everPaired, recovery, app.online, error, app.data.conflicts.size, waiting, synced)
            Column(Modifier.padding(horizontal = Margin).padding(top = 26.dp)) {
                Say(status.title, 20f, color = if (status.warn) c.rust else c.ink, strong = true, line = 1.5f)
                Say(status.detail, 14.5f, color = c.quiet, line = 1.5f)
                Quiet(when {
                    busy -> "正在同步…"
                    recovery -> "恢复服务器连接"
                    paired -> "现在同步一次"
                    everPaired -> "重新连接服务器"
                    else -> "连接服务器"
                }, Modifier.offset(x = (-10).dp).padding(top = 4.dp), enabled = !busy) {
                    if (!paired || recovery) app.go("scan") else {
                        busy = true
                        app.scope.launch {
                            val done = runCatching { app.network.sync(manual = true) }.getOrDefault(false)
                            if (done && app.network.paired && store.get("sync_error").isBlank()) app.say("同步过了", act = null)
                            else app.warn("这次没同步成。内容都还在手机里。")
                            busy = false
                        }
                    }
                }
            }
            Gap(12.dp)
            if (waiting > 0) SettingRow("还没传完的", "$waiting 条") { app.go("pending") }
            SettingRow("到点通知", when {
                elsewhere && !canNotify -> "本机关着，由另一台设备负责"
                !canNotify -> "关着，只在应用里看得到"
                elsewhere -> "开着，由另一台设备负责"
                else -> "开着"
            }, warn = !canNotify) {
                if (!canNotify && Build.VERSION.SDK_INT >= 33 && store.get("notify_permission_asked") != "true") {
                    store.set("notify_permission_asked", "true")
                    request.launch(Manifest.permission.POST_NOTIFICATIONS)
                } else open(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
            }
            if (Build.VERSION.SDK_INT >= 31) SettingRow("准时提醒", if (canExact) "开着，能精确到分钟" else "关着，可能晚几分钟", warn = !canExact) {
                open(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:${context.packageName}")))
            }
            if (paired && !recovery) SettingRow("连另一台设备", "出示二维码") { app.go("invite") }

            Heading("外观", Modifier.padding(horizontal = Margin).padding(top = 24.dp))
            val theme = remember(revision) { ThemeMode.from(store.get("theme_mode")) }
            FlowRow(Modifier.padding(horizontal = Margin), horizontalArrangement = Arrangement.spacedBy(22.dp)) {
                ThemeMode.entries.forEach { mode ->
                    BrushTab(mode.label, theme == mode, color = c.ink, size = 17f) { store.set("theme_mode", mode.key) }
                }
            }
            Gap(34.dp)
            SettingRow("版本", BuildConfig.VERSION_NAME, act = null)

            Column(Modifier.padding(horizontal = Margin).padding(top = 32.dp, bottom = 20.dp)) {
                Heading("哪些内容会离开手机", Modifier.padding(bottom = 6.dp))
                val ai = capabilities.optJSONObject("ai")
                val transcription = capabilities.optJSONObject("transcription")
                when {
                    !paired -> Say(if (everPaired) "现在没连着服务器，新记的只存在这台手机上。" else "还没连服务器，记录只存在这台手机上。", 16f, line = 1.75f)
                    else -> {
                        Say("记录同步到你自己的服务器${if (host.isBlank()) "" else "（$host）"}。", 16f, line = 1.75f)
                        if (ai != null && !ai.optBoolean("available"))
                            Say("智能分析现在用不了：${ai.str("reason").ifBlank { "服务器没配置" }}", 16f, line = 1.75f)
                        else {
                            Say("提炼和聊天时，那一页的正文、对话和几段相关记录，会发给服务器上配的模型。", 16f, line = 1.75f)
                            listOf(ai?.str("inference_location").orEmpty(), ai?.str("data_sent").orEmpty()).filter { it.isNotBlank() }
                                .forEach { Say(it, 14f, Modifier.padding(top = 4.dp), color = c.quiet) }
                        }
                        Say("联网同步时，录音文件会传到你的服务器。服务器启用转写后，会把录音交给配置的转写服务。", 16f, line = 1.75f)
                        if (transcription != null && !transcription.optBoolean("available")) {
                            Say("语音转写现在用不了：${transcription.str("reason").ifBlank { "服务器没配置" }}", 14f, Modifier.padding(top = 4.dp), color = c.quiet)
                        }
                        if (featureError.isNotBlank()) Say(featureError, 14f, Modifier.padding(top = 4.dp), color = c.rust)
                    }
                }
            }
            SettingRow("开源许可", "查看") { licences = true }
        }
    }
    if (licences) LicencePaper(app) { licences = false }
}

/** 一行：左边是项目，右边是现在的状态。能点的整行都能点。 */
@Composable
private fun SettingRow(name: String, value: String, warn: Boolean = false, act: (() -> Unit)?) = Row(
    Modifier.fillMaxWidth().then(if (act == null) Modifier.semantics(mergeDescendants = true) {} else Modifier.clickable(role = Role.Button, onClick = act))
        .heightIn(min = 52.dp).padding(horizontal = Margin, vertical = 10.dp),
    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)
) {
    Say(name, 17f)
    Say(value, 15f, Modifier.weight(1f), color = if (warn) tones.rust else tones.quiet, align = TextAlign.End, line = 1.5f)
}

@Composable
private fun LicencePaper(app: AppState, close: () -> Unit) = Paper(close) {
    val font = remember {
        runCatching { app.context.assets.open("licenses/OFL-LXGWWenKai.txt").bufferedReader().use { it.readText() } }.getOrNull()
    }
    SettingTitle("开源许可", size = 24f)
    Say("拾页按 GNU AGPL-3.0 开源。", 16f)
    Say("楷体用的是霞鹜文楷，按 SIL Open Font License 1.1 授权，原文如下。", 16f)
    Say(font ?: "这个安装包里没有读到许可原文。", 12f, color = tones.quiet)
}

// 还没传完的

@Composable
internal fun PendingPage(app: AppState) = PlainPage(app) {
    val c = tones
    val store = app.store
    val data = app.data
    val now = rememberNow()
    val zone = ZoneId.systemDefault()
    val grouped = data.queue.groupBy { it.target }
    val ids = (grouped.keys + data.conflicts).toList()
    // 服务器明确没收的操作。其中内容本身不合格的，不改内容就不会再发。
    val refusal = remember(data.revision) { data.queue.associate { it.id to store.get("pending_error:${it.id}") }.filterValues { it.isNotBlank() } }
    val rejected = refusal.keys
    val recoveries = grouped.mapValues { (id, ops) ->
        ops.firstNotNullOfOrNull { op ->
            pendingRecovery(op, refusal[op.id].orEmpty(), data.record(id))
        }
    }
    val activeRows = ids.associateWith { id ->
        PendingDisplay(id, data.record(id), grouped[id].orEmpty(), id in data.conflicts)
    }
    val rows = remember { mutableStateListOf<PendingDisplay>().apply { addAll(activeRows.values) } }
    val confirmed = remember { mutableStateListOf<String>() }
    val rowScope = rememberCoroutineScope()
    LaunchedEffect(app) {
        store.confirmed.collect { operation ->
            if (rows.any { row -> row.ops.any { it.id == operation } }) confirmed.add(operation)
        }
    }
    LaunchedEffect(data.revision) {
        for (row in rows.toList()) {
            val index = rows.indexOf(row)
            val current = activeRows[row.id]
            if (current != null) rows[index] = current
            else if (!row.leaving) {
                val leaving = row.copy(leaving = true)
                rows[index] = leaving
                rowScope.launch {
                    if (!motionOff() && !leaving.conflict && leaving.ops.isNotEmpty()) {
                        // 确收通知和队列快照分别到达。纯本机移除等待一个短窗口，不画勾。
                        repeat(10) {
                            if (!allPendingConfirmed(leaving.ops, confirmed)) delay(16)
                        }
                        if (allPendingConfirmed(leaving.ops, confirmed) && rows.contains(leaving)) {
                            val frame = mutableFloatStateOf(0f)
                            val success = leaving.copy(confirmedFrame = frame)
                            rows[rows.indexOf(leaving)] = success
                            playSettingMotion(SettingMotion.confirmedSlide.end) { frame.floatValue = it }
                            rows.remove(success)
                        }
                    }
                    rows.remove(leaving)
                    confirmed.removeAll(leaving.ops.map { it.id }.toSet())
                }
            }
        }
        val displayed = rows.map { it.id }.toSet()
        rows.addAll(activeRows.values.filter { it.id !in displayed })
        val operationIds = rows.flatMap { row -> row.ops.map { it.id } }.toSet()
        confirmed.retainAll(operationIds)
    }
    val recovery = remember(data.revision) { data.paired && app.network.needsServerRecovery }
    val error = remember(data.revision) { store.get("sync_error") }
    val synced = remember(data.revision, now) { instantOf(store.get("last_sync"))?.let { syncedAgo(it, now, zone) }.orEmpty() }
    var busy by remember { mutableStateOf(false) }
    var withdrawal by remember { mutableStateOf<Pending?>(null) }
    var withdrawing by remember { mutableStateOf(false) }
    var withdrawalError by remember { mutableStateOf("") }
    // 再传一次也没用的两种情况：要先选一版，或要先改内容。
    val displayedCount = rows.count { it.id in activeRows || it.leaving }
    val choose = ids.isNotEmpty() && ids.all { it in data.conflicts }
    val repair = ids.firstNotNullOfOrNull { recoveries[it] }.takeIf {
        ids.all { id -> grouped[id].orEmpty().any { refusal[it.id] in PermanentPendingErrors } }
    }
    Column(Modifier.fillMaxSize()) {
        TopRow(app::back)
        LazyColumn(Modifier.weight(1f).fillMaxWidth().navigationBarsPadding(), contentPadding = PaddingValues(bottom = 96.dp)) {
            item {
                Column(Modifier.padding(horizontal = Margin).padding(top = 8.dp, bottom = 66.dp)) {
                    if (displayedCount == 0) {
                        SettingTitle(if (data.paired && synced.isNotBlank() && error.isBlank()) "都传完了" else "没有要传的")
                        Say(when {
                            !data.paired && data.everPaired -> "要重新连接服务器，之后记的才传得过去。"
                            !data.paired -> "还没连服务器，记录只存在这台手机上。"
                            synced.isBlank() -> "还没同步成功过。"
                            else -> "${synced}${if (synced.last().isDigit()) " " else ""}同步过。"
                        }, 16f, Modifier.padding(top = 6.dp), color = c.quiet)
                    } else {
                        SettingTitle(when {
                            ids.isEmpty() -> "已处理最后一条"
                            data.everPaired -> "还有 ${ids.size} 条没传完"
                            else -> "${ids.size} 条只在这台手机里"
                        })
                        val refused = data.queue.any { it.id in rejected && it.target !in data.conflicts }
                        Say(if (ids.isEmpty()) "" else pendingWhy(data.paired, data.everPaired, recovery, app.online, error,
                            data.conflicts.size, refused), 16f, Modifier.padding(top = 6.dp), color = c.quiet, line = 26f / 16f)
                    }
                }
            }
            items(rows.toList(), key = { it.id }) { row ->
                PendingRow(app, row, refusal, recoveries[row.id], now, zone) {
                    withdrawalError = ""
                    withdrawal = it
                }
            }
            if (ids.isNotEmpty()) item {
                Box(Modifier.padding(horizontal = Margin).padding(top = 30.dp)) {
                    if (busy) Say("正在传", 15f, Modifier.padding(vertical = 12.dp), color = c.quiet)
                    else ActRow {
                        if (choose) Act("选一版") { app.go("conflict:${ids.first()}") }
                        else if (repair != null) Act(recoveryAction(repair), width = 116.dp) { app.go(repair) }
                        else if (data.paired && !recovery) Act("再试一次", width = 116.dp) {
                            busy = true
                            app.scope.launch {
                                try {
                                    val ok = app.network.sync(manual = true)
                                    val remaining = withContext(Dispatchers.IO) { store.pending().isNotEmpty() || store.conflictIds().isNotEmpty() }
                                    if (!ok || remaining) app.warn("还没传完，内容都在手机里。")
                                } finally {
                                    busy = false
                                }
                            }
                        } else Act(if (recovery) "恢复连接" else "连接服务器") { app.go("scan") }
                        Quiet("看看连接", Modifier.padding(start = 6.dp)) { app.goOrBack("settings") }
                    }
                }
            }
        }
    }
    val failed = withdrawal
    if (failed != null) Paper({ if (!withdrawing) withdrawal = null }) {
        SettingTitle("撤下这项待传？", size = 26f, height = 38f)
        Say(pendingLine(failed, now, zone), 16f)
        Say("这项改动不会再传。手机上的内容先保留，之后同步时可能被服务器上的版本更新。", 16f, line = 1.75f)
        if (withdrawalError.isNotBlank()) Say(withdrawalError, 15f, color = c.rust)
        ActRow {
            Act("撤下这项", enabled = !withdrawing) {
                withdrawing = true
                app.scope.launch {
                    app.write {
                        val current = pending().firstOrNull { it.id == failed.id && it.target == failed.target }
                        check(current != null && get("pending_error:${current.id}") in PermanentPendingErrors)
                        acknowledge(current)
                        set("pending_error:${current.id}", "")
                    }.onSuccess { withdrawal = null }
                        .onFailure { withdrawalError = "还没能撤下，请再试一次。" }
                    withdrawing = false
                }
            }
            Quiet("先留着", enabled = !withdrawing) { withdrawal = null }
        }
    }

}

private data class PendingDisplay(
    val id: String, val record: JSONObject?, val ops: List<Pending>, val conflict: Boolean,
    val leaving: Boolean = false, val confirmedFrame: FloatState? = null,
)

@Composable
private fun PendingRow(app: AppState, row: PendingDisplay, refusal: Map<String, String>,
                       recovery: String?, now: java.time.Instant, zone: ZoneId, withdraw: (Pending) -> Unit) {
    val c = tones
    val (id, record, ops, conflict) = row
    val alive = record != null && record.str("deleted_at").isBlank()
    // 提问和回顾卡片不是一页记录，用请求里自己的话当标题。
    val asked = ops.firstNotNullOfOrNull { (it.payload.optJSONObject("body") ?: it.payload).str("question").ifBlank { null } }
    val title = record?.let { it.str("title").ifBlank { it.str("original_text").ifBlank { it.str("transcript") } } }
        ?.ifBlank { "没有标题的一页" } ?: asked
    val withdrawable = if (row.leaving) emptyList() else ops.filter {
        !conflict && refusal[it.id] in PermanentPendingErrors && it.kind !in ManagedRepairKinds &&
            (it.kind != "record" || recovery == null)
    }
    val act: (() -> Unit)? = when {
        row.leaving || withdrawable.isNotEmpty() -> null
        conflict && record != null -> ({ app.go("conflict:$id") })
        recovery != null -> ({ app.go(recovery) })
        alive -> ({ app.go("detail:$id") })
        else -> null
    }
    Column(Modifier.fillMaxWidth().graphicsLayer {
        val ms = row.confirmedFrame?.floatValue ?: 0f
        translationX = SettingMotion.confirmedSlide.at(ms).dp.toPx()
        alpha = SettingMotion.confirmedFade.at(ms)
    }
        .then(if (act == null) Modifier.semantics(mergeDescendants = true) {} else Modifier.clickable(role = Role.Button, onClick = act))
        .heightIn(min = 74.dp).padding(horizontal = Margin).padding(top = 9.dp, bottom = 5.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (title != null) Kai(title, 20f, Modifier.weight(1f).offset(x = if (title.startsWith("“")) (-8).dp else 0.dp),
                lines = 2, line = 1.6f)
            if (row.confirmedFrame != null) Icon(painterResource(R.drawable.sunset_tick), null,
                Modifier.size(24.dp).graphicsLayer { alpha = SettingMotion.confirmedTick.at(row.confirmedFrame.floatValue) },
                tint = c.goodOnPaper)
        }
        if (title != null) Gap(6.dp)
        if (row.confirmedFrame != null) {
            Say("服务器已收到", 14.5f, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = c.goodOnPaper, line = 1.55f)
            return@Column
        }
        if (conflict) Say("两边改得不一样，点开选一版", 14.5f, color = c.rust, strong = true, line = 1.55f)
        pendingLines(ops, now, record?.let(::recordZone) ?: zone).forEach { Say(it, 14.5f, color = c.quiet, line = 1.55f) }
        staleAlarm(ops, record, now, zone)?.takeIf { app.data.everPaired }?.let {
            Say(it, 14.5f, Modifier.padding(top = 2.dp, bottom = 10.dp), color = c.rust, strong = true, line = 1.55f)
        }
        if (!conflict) {
            ops.mapNotNull {
                failureLine(it.error, it.id in refusal && refusal[it.id] != "unsupported_null_character")
            }.distinct().forEach { Say(it, 14.5f, color = c.rust, line = 1.55f) }
            if (recovery != null) {
                if (withdrawable.isEmpty()) Say(recoveryAction(recovery), 14.5f, color = c.act, strong = true, line = 1.55f)
                else Quiet(recoveryAction(recovery)) { app.go(recovery) }
            } else if (ops.any { refusal[it.id] in PermanentPendingErrors }) {
                Say("这项没传上去，仍存在本机。", 14.5f, color = c.quiet, line = 1.55f)
            }
            for (failed in withdrawable) Quiet("撤下待传：${pendingLine(failed, now, zone)}") { withdraw(failed) }
        }
    }
}

private val ManagedRepairKinds = setOf("create", "duplicate", "message", "message_retry", "skill", "skill_exit", "question")

private fun recoveryAction(route: String): String = when (route.substringBefore(':')) {
    "edit" -> "修正同步稿"
    "talk" -> "去对话处理"
    "ask" -> "查看这个问题"
    "manual" -> "修改补的正文"
    else -> "打开这一页"
}

// 两边改得不一样

@Composable
internal fun ConflictPage(app: AppState, record: JSONObject) = PlainPage(app) {
    val c = tones
    val id = record.str("id")
    var live by remember(id) { mutableStateOf<ConflictVersion?>(null) }
    var loaded by remember(id) { mutableStateOf(false) }
    var held by remember(id) { mutableStateOf<ConflictVersion?>(null) }
    var keepMine by rememberSaveable(id) { mutableStateOf(true) }
    var merging by rememberSaveable(id) { mutableStateOf(false) }
    var busy by remember(id) { mutableStateOf(false) }
    var problem by remember(id) { mutableStateOf("") }
    var result by remember(id) { mutableStateOf("") }
    val now = rememberNow()
    var settleFrame by remember(id) { mutableFloatStateOf(0f) }
    val scope = rememberCoroutineScope()

    LaunchedEffect(id, app.data.revision) {
        live = withContext(Dispatchers.IO) { app.store.readConflictVersion(id) }
        loaded = true
    }

    fun choose(shown: ConflictVersion, mine: Boolean, merged: Map<String, String> = emptyMap()) {
        if (busy) return
        busy = true
        problem = ""
        held = shown
        app.scope.launch {
            app.write(reminders = true) { chooseConflict(shown, mine, merged) }.onSuccess { queued ->
                val choice = when {
                    shown.deleted -> "这页已经删掉了"
                    merged.isNotEmpty() -> "合稿已存在手机里"
                    mine -> "用了手机上的"
                    else -> "用了服务器上的"
                }
                result = if (queued) "$choice，改动在待传队列里。" else "$choice。"
                if (merged.isEmpty() && !shown.deleted && shown.differences.isNotEmpty()) {
                    scope.launch {
                        playSettingMotion(SettingMotion.survivingConflict.end) { settleFrame = it }
                        if (app.route == "conflict:$id") {
                            app.say(result, act = null)
                            app.back()
                        }
                    }
                    return@onSuccess
                }
                if (app.route == "conflict:$id") {
                    app.say(result, act = null)
                    app.back()
                }
            }.onFailure {
                live = withContext(Dispatchers.IO) { app.store.readConflictVersion(id) }
                val message = it.message.orEmpty()
                problem = if (message in ConflictMessages) message else "没能保存，两版都还在。再试一次。"
                held = null
                busy = false
            }
        }
    }

    fun refresh() {
        if (busy) return
        busy = true
        problem = ""
        scope.launch {
            try {
                val current = app.network.get("/items/$id")
                check(current.str("id") == id && current.has("raw_text"))
                app.write {
                    val before = checkNotNull(readConflictVersion(id))
                    check(current.optLong("version") >= before.record.optLong("version"))
                    pull(listOf(json("entity_id" to id, "entity_type" to "item", "op" to "upsert", "data" to current)), get("cursor"))
                }.getOrThrow()
                live = withContext(Dispatchers.IO) { app.store.readConflictVersion(id) }
            } catch (failure: kotlinx.coroutines.CancellationException) {
                throw failure
            } catch (_: Exception) {
                problem = "还没拿到新的服务器版本，两版都留着。"
            } finally {
                busy = false
            }
        }
    }

    BackHandler(busy || merging) { if (!busy) merging = false }
    Column(Modifier.fillMaxSize()) {
        TopRow({
            if (!busy) {
                if (merging) merging = false else app.back()
            }
        })
        Column(Modifier.weight(1f).navigationBarsPadding().imePadding().verticalScroll(rememberScrollState()).padding(bottom = 32.dp)) {
            val shown = held ?: live
            val head = Modifier.padding(horizontal = Margin)
            if (shown == null) {
                SettingTitle(if (loaded) "这一页没有要选的了" else "正在核对两版", head.padding(top = 8.dp))
                return@Column
            }
            val remote = shown.remote
            val zone = recordZone(shown.record)
            val differences = shown.differences
            val canKeep = shown.canKeep(now)
            val mineSelected = keepMine && canKeep
            SettingTitle(if (merging) "合在一起改" else "这页两边改得不一样", head.padding(top = 8.dp))
            Kai(shown.record.str("title").ifBlank { shown.record.str("original_text") }, 20f, head.padding(top = 14.dp),
                color = c.quiet, lines = 2, line = 1.6f)
            Gap(30.dp)
            if (merging) {
                MergeForm(id, differences, busy, { choose(shown, true, it) }) { merging = false }
            } else if (shown.needsRefresh) {
                Say("本机已拿到更新的记录。刷新后才能核对服务器上的正文和其他改动。", 16f, head, color = c.quiet)
                Act(if (busy) "正在刷新…" else "刷新服务器版本", head.padding(top = 16.dp), enabled = !busy, act = ::refresh)
            } else if (shown.deleted) {
                Say("这页已被删除，手机上的改动不能传上去。", 16f, head, color = c.rust)
                Act("关闭冲突", head.padding(top = 16.dp), enabled = !busy) { choose(shown, false) }
            } else if (!shown.reminder && differences.isEmpty()) {
                Say("需要核对的字段现在一样。", 16f, head)
                Act("好", head.padding(top = 20.dp), enabled = !busy) { choose(shown, false) }
            } else {
                Version("这台手机", mineSelected, canKeep && !busy, { keepMine = true }, Modifier.graphicsLayer {
                    alpha = if (mineSelected) 1f else SettingMotion.oldConflict.at(settleFrame)
                }) {
                    if (shown.reminder) Say(draftLabel(remote, now, zone), 19f, strong = true)
                    else differences.forEach { Value(it, it.mine, differences.size > 1 || it.key != "body_text") }
                }
                Gap(16.dp)
                Version(if (shown.reminder) "现在生效的" else "服务器上", !mineSelected, !busy, { keepMine = false },
                    Modifier.graphicsLayer {
                        alpha = if (mineSelected) SettingMotion.oldConflict.at(settleFrame) else 1f
                        translationY = if (mineSelected) 0f else SettingMotion.survivingConflict.at(settleFrame).dp.toPx()
                    }) {
                    if (shown.reminder) Say(settledLabel(shown.record, now, zone), 19f, strong = true)
                    else differences.forEach { Value(it, it.theirs, differences.size > 1 || it.key != "body_text") }
                }
                if (result.isBlank()) {
                    val outcome = when {
                        !canKeep && shown.reminder -> "这次手机上的安排已不能生效。"
                        !canKeep -> "这件事已经在别处做完了。"
                        !shown.reminder -> fate(mineSelected, differences, remote)
                        mineSelected && shown.record.str("type") != Kind.task.name -> "这页会改成待办。"
                        mineSelected -> "现在生效的安排会被换掉。"
                        else -> "手机上这次改动会丢掉。"
                    }
                    val largerText = LocalDensity.current.fontScale > 1.3f
                    val warning = "选好之前，两版都留着。\n$outcome"
                    if (largerText) Say(warning, 14.5f, head.padding(top = 19.dp), color = c.quiet, line = 24f / 14.5f)
                    ActRow(head.padding(top = if (largerText) 16.dp else 32.dp)) {
                        Act(if (mineSelected) "用手机上的" else "用服务器上的", Modifier.semantics { stateDescription = outcome },
                            enabled = !busy, width = 132.dp) { choose(shown, mineSelected) }
                        if (canKeep && differences.any { it.editable }) Quiet("合在一起改", enabled = !busy) { merging = true }
                    }
                    if (!largerText) Say(warning, 14.5f, head.padding(top = 25.dp), color = c.quiet, line = 24f / 14.5f)
                }
            }
            if (problem.isNotBlank()) Say(problem, 15f, head.padding(top = 14.dp).semantics { liveRegion = LiveRegionMode.Polite }, color = c.rust)
            if (result.isNotBlank()) Say(result, 15f, head.padding(top = 14.dp).semantics { liveRegion = LiveRegionMode.Polite }, color = c.goodOnPaper)
        }
    }
}

private val ConflictMessages = setOf(
    "这处冲突已经处理过了。", "版本有变化，请重新核对两版。", "服务器上的版本有更新，请先刷新。",
    "现在用不了手机这版，请重新核对。", "服务器版本还没收全，请先刷新。", "合稿里还有空字符，请删掉后再存。"
)

@Composable
private fun Version(who: String, selected: Boolean, enabled: Boolean, choose: () -> Unit,
                    modifier: Modifier, content: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(22.dp)
    var stroke by remember { mutableFloatStateOf(if (selected) 1f else 0f) }
    LaunchedEffect(selected) {
        val start = stroke
        val end = if (selected) 1f else 0f
        if (start != end) playSettingMotion(SettingMotion.selected.end) {
            stroke = start + (end - start) * SettingMotion.selected.at(it)
        }
    }
    Column(modifier.padding(horizontal = 20.dp).fillMaxWidth().clip(shape)
        .selectable(selected, enabled = enabled, role = Role.RadioButton, onClick = choose)) {
        SoftCard(radius = 22.dp, minHeight = 134.dp, padding = PaddingValues(horizontal = 18.dp, vertical = 16.dp),
            stroke = tones.act.copy(alpha = stroke), strokeWidth = 2.5.dp) {
            Say(who, 14f, color = tones.quiet, line = 22f / 14f)
            Gap(13.dp)
            content()
        }
    }
}

@Composable
private fun Value(difference: Difference, value: String, labelled: Boolean) {
    if (labelled) Say(difference.label, 13f, Modifier.padding(top = 4.dp), color = tones.quiet)
    if (difference.editable && value.isNotBlank()) Kai(value, 21f, line = 34f / 21f) else Say(difference.show(value), 19f, strong = true)
}

@Composable
private fun MergeForm(id: String, differences: List<Difference>, busy: Boolean, saved: (Map<String, String>) -> Unit, cancel: () -> Unit) {
    val c = tones
    val texts = differences.filter { it.editable }
    val keys = texts.map { it.key }
    var values by rememberSaveable(id, keys) { mutableStateOf(texts.map { it.merged() }) }
    Column(Modifier.padding(horizontal = 20.dp)) {
        texts.forEachIndexed { index, difference ->
            BasicTextField(values.getOrElse(index) { "" }, { next -> values = values.mapIndexed { i, old -> if (i == index) next else old } },
                Modifier.fillMaxWidth().padding(bottom = 16.dp), enabled = !busy, textStyle = kaiStyle(20f, c.ink, line = 1.6f),
                cursorBrush = SolidColor(c.act), decorationBox = { field ->
                    Column {
                        Say(difference.label, 13f, Modifier.padding(start = 8.dp, bottom = 6.dp), color = c.quiet)
                        SoftCard { Box(Modifier.fillMaxWidth().heightIn(min = 48.dp)) { field() } }
                    }
                })
        }
    }
    ActRow(Modifier.padding(horizontal = Margin).padding(top = 8.dp)) {
        Act("存这一版", enabled = !busy && values.size == texts.size && texts.isNotEmpty()) { saved(keys.zip(values).toMap()) }
        Quiet("先不合", enabled = !busy, act = cancel)
    }
    Say("存好之前，两版都留着。" + if (differences.any { !it.editable }) "\n其他冲突字段按手机上的。" else "", 14.5f,
        Modifier.padding(horizontal = Margin).padding(top = 20.dp), color = c.quiet)
}
