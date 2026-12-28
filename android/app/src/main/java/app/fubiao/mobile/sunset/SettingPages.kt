package app.fubiao.mobile.sunset

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.toggleableState
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.fubiao.mobile.*
import app.fubiao.mobile.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.URI
import java.time.ZoneId

internal val PageSide = 20.dp

/** 段落小标题。 */
@Composable
private fun Section(text: String) =
    Words(text, 14.5f, Modifier.padding(start = 4.dp, top = 12.dp).semantics { heading() }, color = tones.teal, medium = true, line = 22f / 14.5f)

/** 要去的页就是上一页时直接返回，免得两页来回叠。 */
private fun AppState.goOrBack(route: String) = if (stack.lastOrNull() == route) back() else go(route)

@Composable
internal fun SettingsPage(app: AppState) = TidePage(app, "设置", app::back) {
    val c = tones
    val context = app.context
    val store = app.store
    val revision = app.data.revision
    val now = rememberNow()
    val zone = ZoneId.systemDefault()
    val paired = app.data.paired
    val everPaired = app.data.everPaired
    val isMultiUser = isMultiUserAccountSpace(store.space, paired)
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
    val configuredBase = remember(revision) { app.network.configuredBase() }
    var busy by remember { mutableStateOf(false) }
    var exporting by remember { mutableStateOf(false) }
    var exportNotice by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    var licences by rememberSaveable { mutableStateOf(false) }
    var showPrivacy by rememberSaveable { mutableStateOf(false) }
    var showDeleteAccount by rememberSaveable { mutableStateOf(false) }
    var accountInfo by remember(store.space, isMultiUser) {
        mutableStateOf(if (isMultiUser) app.network.cachedAccount() else null)
    }
    var checkingSignOut by remember { mutableStateOf(false) }
    var signOutUnsent by remember { mutableStateOf<UnsentSummary?>(null) }

    val exportLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/zip")
    ) { uri ->
        if (uri == null || exporting) return@rememberLauncherForActivityResult
        exporting = true
        exportNotice = null
        app.scope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    val output = context.contentResolver.openOutputStream(uri)
                        ?: error("无法写入所选文件。")
                    output.use { app.network.exportArchive(it) }
                }
            }.onSuccess {
                val msg = "资料已导出，可随时导入自托管版"
                exportNotice = true to msg
                app.say(msg, act = null)
            }.onFailure { failure ->
                if (failure is CancellationException) throw failure
                val msg = Protocol.redactSensitive(failure.message.orEmpty())
                    .ifBlank { "导出没成功，请稍后再试。" }
                exportNotice = false to msg
                app.warn(msg)
            }
            exporting = false
        }
    }

    fun startExport() {
        if (exporting) return
        if (!paired || recovery) {
            val msg = if (!paired) "先连接服务器后才能导出完整资料包。" else "请先恢复服务器连接后再导出。"
            exportNotice = false to msg
            app.warn(msg)
            return
        }
        val filename = exportArchiveFilename(java.time.Instant.now(), zone)
        runCatching { exportLauncher.launch(filename) }
            .onFailure {
                val msg = "打不开系统文件保存器，请稍后再试。"
                exportNotice = false to msg
                app.warn(msg)
            }
    }

    LaunchedEffect(store.space, isMultiUser) {
        if (!isMultiUser) return@LaunchedEffect
        runCatching { app.network.fetchAccount() }.onSuccess { accountInfo = it }
    }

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

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = PageSide).padding(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val status = syncStatus(paired, everPaired, recovery, app.online, error, app.data.conflicts.size, waiting, synced,
            app.data.gone.size)
        fun syncNow() {
            busy = true
            app.scope.launch {
                val done = runCatching { app.network.sync(manual = true) }.getOrDefault(false)
                if (isMultiUser && app.network.paired) {
                    runCatching { app.network.fetchAccount() }.onSuccess { accountInfo = it }
                }
                if (done && app.network.paired && store.get("sync_error").isBlank()) app.say("同步过了", act = null)
                else app.warn("这次没同步成。内容都还在手机里。")
                busy = false
            }
        }
        Section(if (isMultiUser) "账号与同步" else "同步")
        TideGroup {
            if (isMultiUser) {
                val info = accountInfo
                val displayEmail = info?.email?.ifBlank { null } ?: "已登录账号"
                val planWarn = info != null && (info.servicePaused || info.monthlyAllowanceUsedUp)
                Column(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        androidx.compose.material3.Text(
                            text = displayEmail,
                            modifier = Modifier.weight(1f, fill = false),
                            style = sayStyle(16f, c.ink, line = 23f / 16f).copy(fontWeight = FontWeight.SemiBold),
                        )
                        if (info != null) {
                            Box(
                                Modifier
                                    .clip(CircleShape)
                                    .background(if (planWarn) c.warn else c.mint)
                                    .padding(horizontal = 9.dp, vertical = 3.dp),
                            ) {
                                Say(
                                    formatPlanLabel(info.plan),
                                    12f,
                                    color = if (planWarn) c.rust else c.teal,
                                    strong = true,
                                    line = 16f / 12f,
                                )
                            }
                        }
                    }
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Say(status.title, 13.5f, color = if (status.warn) c.rust else c.sub, line = 20f / 13.5f)
                        if (synced.isNotBlank()) Say(synced, 12.5f, color = c.sub, line = 18f / 12.5f)
                    }
                }
            } else {
                Column(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.padding(horizontal = 14.dp, vertical = 12.dp)) {
                    Say(status.title, 16f, color = if (status.warn) c.rust else c.ink, strong = true, line = 23f / 16f)
                    Say(status.detail, 13.5f, color = c.sub, line = 20f / 13.5f)
                }
            }
            if (!paired) {
                TideRow("邮箱登录", icon = R.drawable.fubiao_mail, divider = true) { app.go("login") }
                TideRow("连接自己的服务器", icon = R.drawable.fubiao_scan, divider = true) { app.go("scan") }
            } else {
                TideRow(when {
                    busy -> "正在同步…"
                    recovery -> "恢复服务器连接"
                    else -> "现在同步一次"
                }, icon = if (!recovery) R.drawable.sunset_retry else R.drawable.fubiao_scan, divider = true, enabled = !busy) {
                    if (recovery) app.go("scan") else syncNow()
                }
                if (waiting > 0) TideRow("还没传完的", value = "$waiting 条", icon = R.drawable.fubiao_cloud_upload, divider = true) { app.go("pending") }
                if (!recovery) TideRow("连另一台设备", value = "出示二维码", icon = R.drawable.fubiao_device, divider = true) { app.go("invite") }
                if (!recovery) TideRow(
                    label = if (exporting) "正在导出…" else "导出资料",
                    value = "ZIP 压缩包",
                    icon = R.drawable.fubiao_archive,
                    divider = true,
                    enabled = !exporting,
                ) { startExport() }
            }
        }

        if (isMultiUser) {
            val info = accountInfo
            if (info != null) {
                Section("当前额度")
                TideGroup {
                    Column(
                        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        for (item in buildQuotaItems(info)) {
                            QuotaMeterRow(item)
                        }
                        Say("每日额度次日 00:00 重置，每月额度下月 1 日重置。", 12.5f, color = c.sub, line = 18f / 12.5f)
                    }
                }
                val alert = remember(info, zone) { buildQuotaAlert(info, zone) }
                if (alert != null) {
                    TideNotice(Tint.Warn, R.drawable.fubiao_history, alert.title, alert.detail)
                }
            }
        }

        Section("提醒")
        TideGroup {
            PermissionRow("到点通知", when {
                elsewhere && !canNotify -> "本机关着，由另一台设备负责"
                !canNotify -> "关着，只在应用里看得到"
                elsewhere -> "开着，由另一台设备负责"
                else -> "开着"
            }, canNotify, R.drawable.fubiao_bell) {
                if (!canNotify && Build.VERSION.SDK_INT >= 33 && store.get("notify_permission_asked") != "true") {
                    store.set("notify_permission_asked", "true")
                    request.launch(Manifest.permission.POST_NOTIFICATIONS)
                } else open(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
            }
            if (Build.VERSION.SDK_INT >= 31) PermissionRow("准时提醒", if (canExact) "开着，能精确到分钟" else "关着，可能晚几分钟",
                canExact, R.drawable.fubiao_history, divider = true) {
                open(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:${context.packageName}")))
            }
        }

        Section("外观")
        val themeFlow by DevicePrefs.themeMode.collectAsState()
        val theme = themeFlow ?: remember { DevicePrefs.readThemeMode(context) }
        TideChips(ThemeMode.entries, theme, { it.label }) { DevicePrefs.writeThemeMode(context, it) }

        Section("哪些内容会离开手机")
        TideGroup {
            Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                val ai = capabilities.optJSONObject("ai")
                val transcription = capabilities.optJSONObject("transcription")
                when {
                    !paired -> Note(if (everPaired) "现在没连着服务器，新记的只存在这台手机上。" else "还没连服务器，记录只存在这台手机上。")
                    else -> {
                        Note(
                            if (isMultiUser) "记录同步到浮标服务器${if (host.isBlank()) "" else "（$host）"}。"
                            else "记录同步到你自己的服务器${if (host.isBlank()) "" else "（$host）"}。"
                        )
                        if (ai != null && !ai.optBoolean("available"))
                            Note("智能分析现在用不了：${ai.str("reason").ifBlank { "服务器没配置" }}")
                        else {
                            Note("提炼和聊天时，那一页的正文、对话和几段相关记录，会发给服务器上配的模型。")
                            listOf(ai?.str("inference_location").orEmpty(), ai?.str("data_sent").orEmpty()).filter { it.isNotBlank() }
                                .forEach { Say(it, 13.5f, color = c.sub, line = 20f / 13.5f) }
                        }
                        Note("联网同步时，录音文件会传到你的服务器。服务器启用转写后，会把录音交给配置的转写服务。")
                        if (transcription != null && !transcription.optBoolean("available")) {
                            Say("语音转写现在用不了：${transcription.str("reason").ifBlank { "服务器没配置" }}", 13.5f, color = c.sub, line = 20f / 13.5f)
                        }
                        if (featureError.isNotBlank()) Say(featureError, 13.5f, color = c.rust, line = 20f / 13.5f)
                    }
                }
            }
        }

        Section("关于")
        TideGroup {
            TideRow("版本", value = BuildConfig.VERSION_NAME)
            TideRow("隐私政策", value = "查看", divider = true) { showPrivacy = true }
            TideRow("开源许可", value = "查看", divider = true) { licences = true }
        }

        if (isMultiUser) {
            Spacer(Modifier.height(4.dp))
            TideGroup {
                TideRow(
                    label = if (checkingSignOut) "正在检查未传内容…" else "退出登录…",
                    danger = true,
                    enabled = !checkingSignOut && !showDeleteAccount,
                ) {
                    checkingSignOut = true
                    app.scope.launch {
                        val summary = withContext(Dispatchers.IO) {
                            SpaceManager.countUnsent(context, store.space)
                        }
                        signOutUnsent = summary
                        checkingSignOut = false
                    }
                }
                TideRow(
                    label = "注销账号…",
                    value = "彻底删除",
                    danger = true,
                    divider = true,
                    enabled = !checkingSignOut && !exporting,
                ) {
                    exportNotice = null
                    showDeleteAccount = true
                }
            }
            Say(
                "退出登录只离开当前账号；注销账号会彻底清空服务器和本机数据，无法恢复。",
                12.5f,
                Modifier.padding(horizontal = 4.dp),
                color = c.sub,
                line = 18f / 12.5f,
            )
        }
    }
    if (showPrivacy) {
        PrivacyPolicySheet(app, serverBaseUrl = configuredBase) { showPrivacy = false }
    }
    if (licences) LicenceSheet(app) { licences = false }
    val pendingSignOut = signOutUnsent
    if (pendingSignOut != null && store.space is AccountSpace.Account) {
        SignOutConfirmSheet(
            app = app,
            space = store.space,
            initialUnsent = pendingSignOut,
            close = { signOutUnsent = null },
        )
    }
    if (showDeleteAccount && isMultiUser && store.space is AccountSpace.Account) {
        DeleteAccountSheet(
            app = app,
            space = store.space,
            boundEmail = accountInfo?.email ?: app.network.cachedAccount()?.email,
            exporting = exporting,
            exportNotice = exportNotice,
            onExport = ::startExport,
            close = {
                exportNotice = null
                showDeleteAccount = false
            },
        )
    }
}

@Composable
private fun QuotaMeterRow(item: QuotaItemUi) {
    val c = tones
    Column(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Say(item.label, 13.5f, Modifier.weight(1f), color = c.ink, line = 20f / 13.5f)
            androidx.compose.material3.Text(
                text = item.valueText,
                style = sayStyle(12.5f, if (item.exhausted) c.rust else c.ink, line = 18f / 12.5f)
                    .copy(fontWeight = FontWeight.SemiBold),
            )
        }
        Box(
            Modifier
                .fillMaxWidth()
                .height(6.dp)
                .clip(RoundedCornerShape(3.dp))
                .background(c.line),
        ) {
            val fillFraction = item.fraction.coerceIn(0f, 1f)
            if (fillFraction > 0f) {
                Box(
                    Modifier
                        .fillMaxWidth(fillFraction)
                        .fillMaxHeight()
                        .clip(RoundedCornerShape(3.dp))
                        .background(if (item.exhausted) c.rust else c.teal),
                )
            }
        }
    }
}

@Composable
private fun SignOutConfirmSheet(
    app: AppState,
    space: AccountSpace.Account,
    initialUnsent: UnsentSummary,
    close: () -> Unit,
) {
    val c = tones
    val context = app.context
    var unsent by remember(space) { mutableStateOf(initialUnsent) }
    var busy by remember { mutableStateOf(false) }
    var waitingUpload by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf("") }
    var noticeGood by remember { mutableStateOf(false) }
    val mode = signOutMode(unsent)

    fun signOutClean() {
        if (busy || waitingUpload) return
        busy = true
        notice = ""
        app.scope.launch {
            val result = runCatching {
                withContext(Dispatchers.IO) {
                    SpaceManager.deleteSpace(context, space, confirmUnsent = false)
                }
            }
            result.onSuccess { outcome ->
                when (outcome) {
                    DeleteSpaceResult.Deleted -> close()
                    is DeleteSpaceResult.RequiresConfirmation -> {
                        unsent = outcome.unsent
                        noticeGood = false
                        notice = "刚发现仍有未传内容，未删除本机数据。"
                        busy = false
                    }
                }
            }.onFailure {
                noticeGood = false
                notice = "退出没成功，本机数据仍保留。"
                busy = false
            }
        }
    }

    fun waitForUpload() {
        if (busy || waitingUpload) return
        if (!app.online) {
            noticeGood = false
            notice = "当前未联网，连上网络后才能传完。"
            return
        }
        waitingUpload = true
        notice = ""
        app.scope.launch {
            runCatching { app.network.sync(manual = true) }
            val fresh = withContext(Dispatchers.IO) { SpaceManager.countUnsent(context, space) }
            unsent = fresh
            if (!fresh.hasUnsent) {
                noticeGood = true
                notice = "都传完了，现在可以安全退出。"
            } else {
                val count = signOutUnsentCount(fresh)
                noticeGood = false
                notice = "还有 $count 条没传完，可打开查看原因。"
            }
            waitingUpload = false
        }
    }

    fun signOutKeepIsolated() {
        if (busy || waitingUpload) return
        busy = true
        notice = ""
        app.scope.launch {
            runCatching {
                withContext(Dispatchers.IO) {
                    SpaceManager.deactivateCurrentSpace(context, clearCredentials = true)
                }
            }.onSuccess {
                close()
            }.onFailure {
                noticeGood = false
                notice = "退出没成功，本机数据仍保留。"
                busy = false
            }
        }
    }

    TideSheet(
        title = if (mode == SignOutMode.Clean) "退出当前账号？" else "",
        close = { if (!busy && !waitingUpload) close() },
        dismissible = !busy && !waitingUpload,
    ) {
        if (mode == SignOutMode.Clean) {
            Say(
                "全部内容都已同步到服务器。退出后会从这台手机清掉已同步的缓存，避免换人登录时看到；以后重新登录会再下载回来。",
                14.5f,
                color = c.sub,
                line = 22f / 14.5f,
            )
            if (notice.isNotBlank()) {
                Say(
                    notice,
                    13.5f,
                    Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    color = if (noticeGood) c.good else c.rust,
                    line = 20f / 13.5f,
                )
            }
            val dangerExitButton: @Composable (Modifier) -> Unit = { mod ->
                Box(
                    mod
                        .clip(CircleShape)
                        .tideClick(enabled = !busy, base = c.cancel, action = ::signOutClean)
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Say(
                        if (busy) "正在退出…" else "退出登录",
                        15f,
                        color = c.onFill,
                        strong = true,
                        line = 22f / 15f,
                        align = TextAlign.Center,
                    )
                }
            }
            if (androidx.compose.ui.platform.LocalDensity.current.fontScale > 1.3f) {
                Column(Modifier.fillMaxWidth().padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    dangerExitButton(Modifier.fillMaxWidth())
                    TideSoft("取消", Modifier.fillMaxWidth(), enabled = !busy, act = close)
                }
            } else {
                Row(
                    Modifier.fillMaxWidth().padding(top = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    TideSoft("取消", Modifier.weight(4f), enabled = !busy, act = close)
                    dangerExitButton(Modifier.weight(6f))
                }
            }
        } else {
            val count = signOutUnsentCount(unsent)
            androidx.compose.material3.Text(
                text = signOutUnsentTitle(unsent),
                modifier = Modifier.semantics { heading() },
                style = sayStyle(20f, c.rust, line = 28f / 20f).copy(fontWeight = FontWeight.SemiBold),
            )
            Say(signOutUnsentDetail(unsent), 14.5f, color = c.sub, line = 22f / 14.5f)
            if (notice.isNotBlank()) {
                Say(
                    notice,
                    13.5f,
                    Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    color = if (noticeGood) c.good else c.rust,
                    line = 20f / 13.5f,
                )
            }
            Column(Modifier.fillMaxWidth().padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                TidePrimary(
                    label = if (waitingUpload) "正在同步…" else "等它传完",
                    modifier = Modifier.fillMaxWidth(),
                    enabled = !waitingUpload && !busy,
                    act = ::waitForUpload,
                )
                TideSoft(
                    label = "看看是哪 $count 条",
                    modifier = Modifier.fillMaxWidth(),
                    enabled = !busy && !waitingUpload,
                    act = { close(); app.go("pending") },
                )
                Box(
                    Modifier
                        .fillMaxWidth()
                        .clip(CircleShape)
                        .tideClick(enabled = !busy && !waitingUpload, base = c.field, action = ::signOutKeepIsolated)
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Say(
                        if (busy) "正在退出…" else "仍要退出（仅留给原账号）",
                        15f,
                        color = if (busy || waitingUpload) c.sub else c.rust,
                        strong = true,
                        line = 22f / 15f,
                        align = TextAlign.Center,
                    )
                }
            }
        }
    }
}

@Composable
private fun Note(text: String) = Say(text, 15f, line = 24f / 15f)

/** 系统权限的开关：点一下只是去系统里改，开关永远照实际权限画。 */
@Composable
private fun PermissionRow(name: String, state: String, on: Boolean, icon: Int, divider: Boolean = false, act: () -> Unit) {
    val c = tones
    if (divider) Spacer(Modifier.fillMaxWidth().height(1.dp).background(c.line))
    Row(Modifier.fillMaxWidth().tideClick(role = Role.Switch, action = act).semantics { toggleableState = ToggleableState(on) }
        .heightIn(min = 54.dp).padding(start = 14.dp, end = 14.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Icon(painterResource(icon), null, Modifier.size(20.dp), tint = c.teal)
        Column(Modifier.weight(1f)) {
            Say(name, 15f, line = 22f / 15f)
            Say(state, 13.5f, color = if (on) c.sub else c.rust, line = 20f / 13.5f)
        }
        Box(Modifier.clearAndSetSemantics {}) { TideSwitch(on, { act() }) }
    }
}

@Composable
internal fun PrivacyPolicySheet(
    app: AppState,
    serverBaseUrl: String,
    close: () -> Unit,
) {
    val c = tones
    val webUrl = remember(serverBaseUrl) { Protocol.privacyPolicyUrl(serverBaseUrl) }
    TideSheet("隐私政策", close) {
        Say("生效日期：$PRIVACY_POLICY_EFFECTIVE_DATE", 12.5f, color = c.sub, line = 18f / 12.5f)
        Say(PRIVACY_POLICY_INTRO, 14.5f, color = c.sub, line = 22f / 14.5f)
        for (section in PRIVACY_POLICY_SECTIONS) {
            Column(
                Modifier.fillMaxWidth().padding(top = 6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Words(section.title, 15.5f, color = c.ink, medium = true, line = 23f / 15.5f)
                for (bullet in section.bullets) {
                    Say(bullet, 14f, color = c.body, line = 22f / 14f)
                }
            }
        }
        if (webUrl != null) {
            TideLink("在浏览器查看网页版", TideLinkFlush, arrow = true) {
                if (!openLink(app.context, webUrl)) app.warn("没能打开隐私政策网页版")
            }
        }
    }
}

@Composable
private fun DeleteAccountSheet(
    app: AppState,
    space: AccountSpace.Account,
    boundEmail: String?,
    exporting: Boolean,
    exportNotice: Pair<Boolean, String>?,
    onExport: () -> Unit,
    close: () -> Unit,
) {
    val c = tones
    var resolvedEmail by remember(space, boundEmail) { mutableStateOf(boundEmail?.trim().orEmpty()) }
    var emailInput by rememberSaveable(space.spaceId) { mutableStateOf("") }
    var confirmInput by rememberSaveable(space.spaceId) { mutableStateOf("") }
    var deleting by remember { mutableStateOf(false) }
    var errorMessage by remember { mutableStateOf("") }

    LaunchedEffect(space, resolvedEmail) {
        if (resolvedEmail.isEmpty()) {
            runCatching { app.network.fetchAccount() }.onSuccess { info ->
                resolvedEmail = info.email?.trim().orEmpty()
            }
        }
    }

    val emailRequired = resolvedEmail.isNotEmpty()
    val busy = deleting || exporting
    val ready = isAccountDeleteReady(confirmInput, emailInput, resolvedEmail.ifEmpty { null }, busy)

    fun confirmDelete() {
        if (!ready) return
        deleting = true
        errorMessage = ""
        val targetEmail = if (emailRequired) emailInput.trim() else null
        app.scope.launch {
            val serverResult = runCatching {
                app.network.deleteAccount(confirm = ACCOUNT_DELETE_CONFIRM_PHRASE, email = targetEmail)
            }
            serverResult.onSuccess {
                // 只有在服务端明确返回 HTTP 200 成功确认后，才清除本机空间并切回默认空间。
                runCatching {
                    SpaceManager.postNotice("账号已注销，服务器和本机数据已清除")
                    withContext(Dispatchers.IO) {
                        SpaceManager.deleteSpace(app.context, space, confirmUnsent = true)
                    }
                }.onSuccess {
                    close()
                }.onFailure {
                    SpaceManager.consumeNotice()
                    errorMessage = "服务器账号已注销，但清理本机空间时遇到问题，请重启应用后重试。"
                    deleting = false
                }
            }.onFailure { failure ->
                if (failure is CancellationException) throw failure
                errorMessage = describeDeleteAccountError(failure, resolvedEmail.ifEmpty { targetEmail })
                deleting = false
            }
        }
    }

    TideSheet(
        title = "彻底注销账号？",
        close = { if (!busy) close() },
        dismissible = !busy,
    ) {
        TintCard(Tint.Error) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Icon(painterResource(R.drawable.fubiao_alert), null, Modifier.padding(top = 2.dp).size(18.dp), tint = c.rust)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Say(
                        "将立即清空服务器上的全部记录、附件与账号信息，同时清除这台手机上的本机资料且无法恢复。",
                        14f,
                        color = c.ink,
                        strong = true,
                        line = 21f / 14f,
                    )
                    Say(
                        "灾备备份最长保留 30 天，到期自动清除。注销期间已使用的邀请码保持作废状态。",
                        13f,
                        color = c.sub,
                        line = 19f / 13f,
                    )
                }
            }
        }

        TideSoft(
            label = if (exporting) "正在导出…" else "先导出资料",
            modifier = Modifier.fillMaxWidth(),
            enabled = !busy,
            icon = R.drawable.fubiao_archive,
            act = onExport,
        )
        exportNotice?.let { (good, text) ->
            Say(
                text,
                13.5f,
                Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                color = if (good) c.good else c.rust,
                line = 20f / 13.5f,
            )
        }

        if (emailRequired) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Say("当前账号邮箱：$resolvedEmail", 13.5f, color = c.sub, line = 20f / 13.5f)
                LabeledField(
                    label = "输入当前账号邮箱确认",
                    value = emailInput,
                    change = { emailInput = it; errorMessage = "" },
                    hint = resolvedEmail,
                    enabled = !busy,
                    keyboard = KeyboardOptions(
                        autoCorrectEnabled = false,
                        keyboardType = KeyboardType.Email,
                        imeAction = ImeAction.Next,
                    ),
                )
            }
        }

        LabeledField(
            label = "输入「$ACCOUNT_DELETE_CONFIRM_PHRASE」确认",
            value = confirmInput,
            change = { confirmInput = it; errorMessage = "" },
            hint = ACCOUNT_DELETE_CONFIRM_PHRASE,
            enabled = !busy,
        )

        if (errorMessage.isNotBlank()) {
            Say(
                errorMessage,
                13.5f,
                Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                color = c.rust,
                line = 20f / 13.5f,
            )
        }

        val confirmButton: @Composable (Modifier) -> Unit = { mod ->
            val bg = if (ready && !busy) c.cancel else c.field
            val fg = if (ready && !busy) c.onFill else c.sub
            Box(
                mod
                    .clip(CircleShape)
                    .tideClick(enabled = ready, base = bg, action = ::confirmDelete)
                    .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                contentAlignment = Alignment.Center,
            ) {
                Say(
                    if (deleting) "正在注销…" else "确认彻底注销",
                    15f,
                    color = fg,
                    strong = true,
                    line = 22f / 15f,
                    align = TextAlign.Center,
                )
            }
        }
        if (androidx.compose.ui.platform.LocalDensity.current.fontScale > 1.3f) {
            Column(Modifier.fillMaxWidth().padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                confirmButton(Modifier.fillMaxWidth())
                TideSoft("取消", Modifier.fillMaxWidth(), enabled = !busy, act = close)
            }
        } else {
            Row(
                Modifier.fillMaxWidth().padding(top = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TideSoft("取消", Modifier.weight(4f), enabled = !busy, act = close)
                confirmButton(Modifier.weight(6f))
            }
        }
    }
}

@Composable
private fun LicenceSheet(app: AppState, close: () -> Unit) = TideSheet("开源许可", close) {
    val font = remember {
        runCatching { app.context.assets.open("licenses/OFL-Inter.txt").bufferedReader().use { it.readText() } }.getOrNull()
    }
    Note("浮标按 GNU AGPL-3.0 开源。")
    Note("时间和时长的数字使用 Inter，按 SIL Open Font License 1.1 授权，原文如下。")
    Say(font ?: "这个安装包里没有读到许可原文。", 12.5f, color = tones.sub, line = 18f / 12.5f)
}

// 还没传完的

@Composable
internal fun PendingPage(app: AppState) {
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
    val dock: (@Composable () -> Unit)? = if (ids.isEmpty()) null else ({
        Column(Modifier.fillMaxWidth().padding(horizontal = PageSide, vertical = 8.dp)) {
            if (busy) Say("正在传", 15f, Modifier.fillMaxWidth().padding(vertical = 12.dp), color = c.sub, align = TextAlign.Center)
            else {
                val (label, act) = when {
                    choose -> (if (ids.all { it in data.gone }) "去处理" else "选一版") to { app.go("conflict:${ids.first()}") }
                    repair != null -> recoveryAction(repair) to { app.go(repair) }
                    data.paired && !recovery -> "再试一次" to {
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
                        Unit
                    }
                    else -> (if (recovery) "恢复连接" else "连接服务器") to { app.go("scan") }
                }
                TidePair("看看连接", label, { app.goOrBack("settings") }, act)
            }
        }
    })
    TidePage(app, "还没传完的", app::back, dock = dock) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = PageSide, end = PageSide, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item {
                Box(Modifier.padding(top = 8.dp, bottom = 8.dp)) {
                    if (displayedCount == 0) {
                        val done = data.paired && synced.isNotBlank() && error.isBlank()
                        TideState(if (done) R.drawable.fubiao_cloud_done else R.drawable.fubiao_cloud_upload,
                            if (done) "都传完了" else "没有要传的", when {
                                !data.paired && data.everPaired -> "要重新连接服务器，之后记的才传得过去。"
                                !data.paired -> "还没连服务器，记录只存在这台手机上。"
                                synced.isBlank() -> "还没同步成功过。"
                                else -> "${synced}${if (synced.last().isDigit()) " " else ""}同步过。"
                            })
                    } else Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Say(when {
                            ids.isEmpty() -> "已处理最后一条"
                            data.everPaired -> "还有 ${ids.size} 条没传完"
                            else -> "${ids.size} 条只在这台手机里"
                        }, 20f, Modifier.semantics { heading() }, strong = true, line = 30f / 20f)
                        val refused = data.queue.any { it.id in rejected && it.target !in data.conflicts }
                        if (ids.isNotEmpty()) Say(pendingWhy(data.paired, data.everPaired, recovery, app.online, error,
                            data.conflicts.size, refused, data.gone.size), 13.5f, color = c.sub, line = 20f / 13.5f)
                    }
                }
            }
            items(rows.toList(), key = { it.id }) { row ->
                PendingRow(app, row, refusal, recoveries[row.id], now, zone) {
                    withdrawalError = ""
                    withdrawal = it
                }
            }
        }
        val failed = withdrawal
        if (failed != null) TideSheet("撤下这项待传？", { if (!withdrawing) withdrawal = null }) {
            Say(pendingLine(failed, now, zone), 15f)
            Note("这项改动不会再传。手机上的内容先保留，之后同步时可能被服务器上的版本更新。")
            if (withdrawalError.isNotBlank()) Say(withdrawalError, 13.5f, color = c.rust)
            TidePrimary("先留着", Modifier.fillMaxWidth(), enabled = !withdrawing) { withdrawal = null }
            TideLink("撤下这项", Modifier.align(Alignment.CenterHorizontally), enabled = !withdrawing, color = c.rust) {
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
    Row(Modifier.fillMaxWidth().graphicsLayer {
        val ms = row.confirmedFrame?.floatValue ?: 0f
        translationX = SettingMotion.confirmedSlide.at(ms).dp.toPx()
        alpha = SettingMotion.confirmedFade.at(ms)
    }
        .clip(RoundedCornerShape(18.dp))
        .then(if (act == null) Modifier.background(c.field).semantics(mergeDescendants = true) {} else Modifier.tideClick(base = c.field, action = act))
        .heightIn(min = 54.dp).padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            if (title != null) Words(title, 16f, color = c.ink, medium = true, lines = 2, line = 23f / 16f,
                hang = if (title.startsWith("“")) 8.dp else 0.dp)
            if (row.confirmedFrame != null) {
                Say("服务器已收到", 13.5f, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = c.good, line = 20f / 13.5f)
                return@Column
            }
            if (conflict) Say(if (id in app.data.gone) "这页在别处删掉了，点开选怎么办" else "两边改得不一样，点开选一版", 13.5f, color = c.rust, strong = true, line = 20f / 13.5f)
            pendingLines(ops, now, record?.let(::recordZone) ?: zone).forEach { Say(it, 13.5f, color = c.sub, line = 20f / 13.5f) }
            staleAlarm(ops, record, now, zone)?.takeIf { app.data.everPaired }?.let {
                Say(it, 13.5f, Modifier.padding(top = 2.dp, bottom = 6.dp), color = c.rust, strong = true, line = 20f / 13.5f)
            }
            if (!conflict) {
                ops.mapNotNull {
                    failureLine(it.error, it.id in refusal && refusal[it.id] != "unsupported_null_character")
                }.distinct().forEach { Say(it, 13.5f, color = c.rust, line = 20f / 13.5f) }
                if (recovery != null) {
                    if (withdrawable.isEmpty()) Say(recoveryAction(recovery), 13.5f, color = c.teal, strong = true, line = 20f / 13.5f)
                    else TideLink(recoveryAction(recovery), Modifier.offset(x = (-8).dp)) { app.go(recovery) }
                } else if (ops.any { refusal[it.id] in PermanentPendingErrors }) {
                    Say("这项没传上去，仍存在本机。", 13.5f, color = c.sub, line = 20f / 13.5f)
                }
                for (failed in withdrawable) TideLink("撤下待传：${pendingLine(failed, now, zone)}", Modifier.offset(x = (-8).dp),
                    color = c.rust) { withdraw(failed) }
            }
        }
        if (row.confirmedFrame != null) Icon(painterResource(R.drawable.sunset_tick), null,
            Modifier.size(20.dp).graphicsLayer { alpha = SettingMotion.confirmedTick.at(row.confirmedFrame.floatValue) }, tint = c.good)
        else if (act != null) Icon(painterResource(R.drawable.sunset_arrow_right), null, Modifier.size(16.dp), tint = c.teal)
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
internal fun ConflictPage(app: AppState, record: JSONObject) {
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
    TidePage(app, "选一版", { if (!busy) { if (merging) merging = false else app.back() } }) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = PageSide).padding(top = 8.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            val shown = held ?: live
            val title = Modifier.semantics { heading() }
            if (shown == null) {
                Say(if (loaded) "这一页没有要选的了" else "正在核对两版", 20f, title, strong = true, line = 30f / 20f)
                return@Column
            }
            val remote = shown.remote
            val zone = recordZone(shown.record)
            val differences = shown.differences
            val canKeep = shown.canKeep(now)
            val mineSelected = keepMine && canKeep
            Say(if (merging) "合在一起改" else "这页两边改得不一样", 20f, title, strong = true, line = 30f / 20f)
            Words(shown.record.str("title").ifBlank { shown.record.str("original_text") }, 13.5f, color = c.sub, lines = 2, line = 20f / 13.5f)
            if (merging) {
                MergeForm(id, differences, busy, { choose(shown, true, it) }) { merging = false }
            } else if (shown.needsRefresh) {
                Say("本机已拿到更新的记录。刷新后才能核对服务器上的正文和其他改动。", 15f, color = c.sub)
                TidePrimary(if (busy) "正在刷新…" else "刷新服务器版本", Modifier.fillMaxWidth(), enabled = !busy, act = ::refresh)
            } else if (shown.deleted) {
                Say("这页已被删除，手机上的改动不能传上去。", 15f, color = c.rust)
                TidePrimary("关闭冲突", Modifier.fillMaxWidth(), enabled = !busy) { choose(shown, false) }
            } else if (!shown.reminder && differences.isEmpty()) {
                Say("需要核对的字段现在一样。", 15f)
                TidePrimary("好", Modifier.fillMaxWidth(), enabled = !busy) { choose(shown, false) }
            } else {
                Version("这台手机", mineSelected, canKeep && !busy, { keepMine = true }, Modifier.graphicsLayer {
                    alpha = if (mineSelected) 1f else SettingMotion.oldConflict.at(settleFrame)
                }) {
                    if (shown.reminder) Say(draftLabel(remote, now, zone), 18f, strong = true)
                    else differences.forEach { Value(it, it.mine, differences.size > 1 || it.key != "body_text") }
                }
                Version(if (shown.reminder) "现在生效的" else "服务器上", !mineSelected, !busy, { keepMine = false },
                    Modifier.graphicsLayer {
                        alpha = if (mineSelected) SettingMotion.oldConflict.at(settleFrame) else 1f
                        translationY = if (mineSelected) 0f else SettingMotion.survivingConflict.at(settleFrame).dp.toPx()
                    }) {
                    if (shown.reminder) Say(settledLabel(shown.record, now, zone), 18f, strong = true)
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
                    Say("选好之前，两版都留着。\n$outcome", 13.5f, Modifier.padding(top = 6.dp), color = c.sub, line = 20f / 13.5f)
                    TidePrimary(if (mineSelected) "用手机上的" else "用服务器上的",
                        Modifier.fillMaxWidth().semantics { stateDescription = outcome }, enabled = !busy) { choose(shown, mineSelected) }
                    if (canKeep && differences.any { it.editable }) TideSoft("合在一起改", Modifier.fillMaxWidth(), enabled = !busy) { merging = true }
                }
            }
            if (problem.isNotBlank()) Say(problem, 13.5f, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = c.rust)
            if (result.isNotBlank()) Say(result, 13.5f, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = c.good)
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
    val c = tones
    val shape = RoundedCornerShape(18.dp)
    var stroke by remember { mutableFloatStateOf(if (selected) 1f else 0f) }
    LaunchedEffect(selected) {
        val start = stroke
        val end = if (selected) 1f else 0f
        if (start != end) playSettingMotion(SettingMotion.selected.end) {
            stroke = start + (end - start) * SettingMotion.selected.at(it)
        }
    }
    Column(modifier.fillMaxWidth().clip(shape).background(if (selected) c.mint else c.field)
        .border(2.dp, c.teal.copy(alpha = stroke), shape)
        .selectable(selected, enabled = enabled, role = Role.RadioButton, onClick = choose)
        .heightIn(min = 88.dp).padding(horizontal = 16.dp, vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            val ring = if (selected) c.teal else c.trackOff
            Box(Modifier.size(18.dp).border(2.dp, ring, CircleShape).padding(5.dp).background(if (selected) ring else Color.Transparent, CircleShape))
            Say(who, 14.5f, strong = true, line = 22f / 14.5f)
        }
        content()
    }
}

@Composable
private fun Value(difference: Difference, value: String, labelled: Boolean) {
    if (labelled) Say(difference.label, 12.5f, color = tones.sub, line = 18f / 12.5f)
    if (difference.editable && value.isNotBlank()) Words(value) else Say(difference.show(value), 16f, strong = true)
}

@Composable
private fun MergeForm(id: String, differences: List<Difference>, busy: Boolean, saved: (Map<String, String>) -> Unit, cancel: () -> Unit) {
    val texts = differences.filter { it.editable }
    val keys = texts.map { it.key }
    var values by rememberSaveable(id, keys) { mutableStateOf(texts.map { it.merged() }) }
    texts.forEachIndexed { index, difference ->
        LabeledField(difference.label, values.getOrElse(index) { "" },
            { next -> values = values.mapIndexed { i, old -> if (i == index) next else old } }, singleLine = false, enabled = !busy)
    }
    Say("存好之前，两版都留着。" + if (differences.any { !it.editable }) "\n其他冲突字段按手机上的。" else "", 13.5f,
        color = tones.sub, line = 20f / 13.5f)
    TidePair("先不合", "存这一版", { if (!busy) cancel() }, { saved(keys.zip(values).toMap()) },
        enabled = !busy && values.size == texts.size && texts.isNotEmpty())
}
