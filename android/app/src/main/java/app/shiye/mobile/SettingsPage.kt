package app.shiye.mobile

import android.Manifest
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.net.URI

private fun qrBitmap(text: String, size: Int = 640): Bitmap {
    val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size, mapOf(EncodeHintType.MARGIN to 2))
    val pixels = IntArray(size * size) { if (matrix[it % size, it / size]) 0xFF13221D.toInt() else 0xFFFFFFFF.toInt() }
    return Bitmap.createBitmap(pixels, size, size, Bitmap.Config.ARGB_8888)
}

@Composable
private fun GroupLabel(text: String) = Text(
    text, Modifier.padding(start = 2.dp, top = 6.dp).semantics { heading() },
    fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ShiyePalette.quiet
)

/** 待传队列里每种操作的名称。新增入队种类时必须在这里补上，OperationLabelTest 会核对。 */
internal val operationLabels = mapOf(
    "create" to "新增记录",
    "item_flag" to "更新书签或已读状态",
    "record" to "修改记录",
    "duplicate" to "补充备注",
    "delete" to "删除记录",
    "task" to "更新待办状态",
    "reminder" to "提醒变更",
    "delivery" to "提醒送达回报",
    "manual" to "补充正文",
    "processing" to "重新处理",
    "message" to "发送追问",
    "message_retry" to "重试或停止回复",
    "skill" to "换个聊法",
    "skill_exit" to "结束当前聊法",
    "question" to "跨历史问答",
    "review" to "回顾操作",
    "memory" to "精选同步"
)

internal fun operationLabel(kind: String) = operationLabels[kind] ?: "其他改动"

/** 同步、提醒、外观与应用设置合在一页。 */
@Composable
internal fun SettingsPage(store: Store, network: Network, updater: UpdateController, records: List<JSONObject>,
                          queue: List<Pending>, conflicts: Set<String>, paired: Boolean, everPaired: Boolean, show: (String) -> Unit,
                          go: (String) -> Unit, sync: () -> Unit) {
    val colors = ShiyePalette
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val revision by store.changes.collectAsState()
    var base by rememberSaveable { mutableStateOf(network.base) }
    var code by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by rememberSaveable { mutableStateOf("") }
    var invite by remember { mutableStateOf<Pair<String, JSONObject>?>(null) }
    var inviting by remember { mutableStateOf(false) }
    val grouped = queue.groupBy { it.target }
    val configuredBase = remember(revision) { network.configuredBase() }
    val needsRecovery = remember(revision, paired) { paired && network.needsServerRecovery }
    val last = remember(revision) { store.get("last_sync") }
    val syncError = remember(revision) { store.get("sync_error") }
    val featureError = remember(revision) { store.get("feature_error") }
    val capabilities = remember(revision) { cached(store, "capabilities") }

    var canNotify by remember { mutableStateOf(Reminders.canNotify(context)) }
    var canExact by remember { mutableStateOf(Reminders.canExact(context)) }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
                canNotify = Reminders.canNotify(context)
                canExact = Reminders.canExact(context)
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        canNotify = Reminders.canNotify(context)
        Reminders.refresh(context)
        sync()
    }

    fun connect(block: suspend () -> Unit, success: String) {
        busy = true
        error = ""
        scope.launch {
            runCatching { block() }.onSuccess {
                code = ""
                show(success)
                sync()
            }.onFailure { error = it.message ?: "无法连接服务器。" }
            busy = false
        }
    }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(top = 10.dp, bottom = 28.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        GroupLabel("同步")
        CardGroup {
            val headline = when {
                !paired && everPaired -> "需要重新连接"
                !paired -> "仅本机"
                needsRecovery -> "服务器地址未恢复"
                syncError.isNotBlank() -> "同步遇到问题"
                conflicts.isNotEmpty() -> "有同步冲突待处理"
                queue.isNotEmpty() -> "还有 ${grouped.size} 条记录待传"
                last.isNotBlank() -> "已同步"
                else -> "等待同步"
            }
            val detail = when {
                needsRecovery -> syncError.ifBlank { Network.RECOVERY_REQUIRED_MESSAGE }
                paired && syncError.isNotBlank() -> syncError
                !paired && everPaired -> syncError.ifBlank { "登录已失效，本机记录都在。重新连接后继续同步。" }
                !paired -> "记录只保存在这台手机上。连接服务器后，其他设备可以接续。"
                else -> listOfNotNull(
                    last.takeIf(String::isNotBlank)?.let { displayTime(it) },
                    runCatching { URI(configuredBase).host }.getOrNull()
                ).joinToString(" · ")
            }
            SettingRow(headline, detail, warning = needsRecovery || everPaired && (!paired || syncError.isNotBlank())) {
                if (paired && !needsRecovery) TextButton({
                    busy = true
                    scope.launch {
                        val result = network.sync(manual = true)
                        show(if (result && network.paired) "已检查同步状态。" else "请查看同步状态与待传内容。")
                        busy = false
                    }
                }, enabled = !busy) { RowAction(if (busy) "同步中…" else "立即同步") }
            }
            if (paired && !needsRecovery) {
                Line()
                SettingRow("添加设备", "生成二维码，让另一台手机扫码连接", onClick = {
                    if (inviting) return@SettingRow
                    inviting = true
                    scope.launch {
                        runCatching { network.newPairingCode() }.onSuccess { result ->
                            val payload = pairingPayload(result.str("pairing_uri"), result.str("code"), configuredBase)
                            invite = payload.orEmpty() to result
                        }.onFailure { show(it.message ?: "没有拿到配对码。") }
                        inviting = false
                    }
                }) {
                    Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(20.dp), tint = colors.quiet)
                }
            }
        }
        if (paired && !needsRecovery && featureError.isNotBlank()) Meta(featureError, true)

        // 没连上时先给连接入口，待传内容排在后面。
        if (!paired || needsRecovery) {
            GroupLabel(if (needsRecovery) "恢复服务器连接" else if (everPaired) "重新连接服务器" else "连接服务器")
            if (needsRecovery) {
                Reveal(busy) { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                Meta("设备令牌仍在，但启动后未能恢复服务器地址或配对信息。填入原服务器地址可先尝试恢复，也可使用新配对码重新配对，本机记录和待传队列均会保留。")
            } else {
                FilledTonalButton({ go("scan") }, Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text("扫码连接服务器") }
                Meta("也可以手动填写服务器地址（如 https://example.com，不含 /v1）和配对码。配对码在服务器上运行 shiye pair-code 获取。")
            }
            Field(base, { base = it }, "服务器地址（HTTPS）")
            Field(code, { code = it }, if (needsRecovery) "一次性配对码（重新配对时填写）" else "一次性配对码", secret = true)
            Reveal(error.isNotBlank()) { Meta(error, true) }
            if (needsRecovery) {
                Primary("恢复服务器地址", base.isNotBlank() && !busy) {
                    connect({ network.recoverServer(base) }, "已恢复服务器地址，开始同步。")
                }
                Secondary("重新配对并同步", base.isNotBlank() && code.isNotBlank() && !busy) {
                    connect({ network.pair(base, code) }, "设备已重新配对，本机记录与队列已保留。")
                }
            } else Primary("配对并同步", code.isNotBlank(), busy = busy) {
                connect({ network.pair(base, code) }, "设备已配对。")
            }
        }

        if (grouped.isNotEmpty() || conflicts.isNotEmpty()) {
            GroupLabel(if (paired) "待传内容" else "连接后会上传")
            (grouped.keys + conflicts).forEach { id ->
                val operations = grouped[id].orEmpty()
                val record = store.record(id)
                val message = operations.lastOrNull { it.error.isNotBlank() }?.error
                if (record == null) {
                    Text(operationLabel(operations.firstOrNull()?.kind.orEmpty()), fontSize = 14.sp, color = colors.ink)
                    if (message != null || paired) Meta(message ?: "等待同步", message != null)
                } else {
                    ItemRow(record, recordSync(record, operations, id in conflicts), paired = paired) { go("detail:$id") }
                    if (operations.isNotEmpty()) {
                        Meta((if (paired) "待传操作（${operations.size} 项）：" else "") + operations.map { operationLabel(it.kind) }.distinct().joinToString(" · "))
                    }
                    if (message != null) Meta(message, true)
                    if (everPaired && operations.any { it.kind == "reminder" }) Meta("改期未同步，其他设备上的旧提醒仍可能响起。", true)
                }
                Line()
            }
        }

        GroupLabel("提醒")
        CardGroup {
            val next = records.filter { it.active() && (epoch(it.str("remind_at")) ?: 0) > System.currentTimeMillis() }
                .minByOrNull { it.str("remind_at") }
            SettingRow("系统通知", when {
                !canNotify -> "关闭时只在应用内提醒"
                next != null -> "下一条 ${displayTime(next.str("remind_at"), next.str("timezone"))} · ${next.str("title")}"
                else -> "到时会在手机上提示"
            }) {
                TextButton({
                    if (!canNotify && Build.VERSION.SDK_INT >= 33 && store.get("notify_permission_asked") != "true") {
                        store.set("notify_permission_asked", "true")
                        request.launch(Manifest.permission.POST_NOTIFICATIONS)
                    } else context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
                }) { RowAction(if (canNotify) "已开启" else "去打开") }
            }
            if (Build.VERSION.SDK_INT >= 31) {
                Line()
                SettingRow("准时提醒", if (canExact) "允许精确到分钟" else "关闭时只能登记近似时间") {
                    TextButton({
                        context.startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                            Uri.parse("package:${context.packageName}")))
                    }) { RowAction(if (canExact) "已开启" else "去打开") }
                }
            }
        }

        GroupLabel("外观")
        val themeMode = remember(revision) { ThemeMode.from(store.get("theme_mode")) }
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(colors.moss).padding(4.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            ThemeMode.entries.forEach { option ->
                val selected = themeMode == option
                Box(
                    Modifier.weight(1f).heightIn(min = 44.dp).clip(RoundedCornerShape(11.dp))
                        .background(if (selected) colors.paper else colors.moss)
                        .selectable(selected, role = Role.RadioButton) { store.set("theme_mode", option.key) },
                    contentAlignment = Alignment.Center
                ) {
                    Text(option.label, fontSize = 13.sp, color = if (selected) colors.pine else colors.quiet,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium)
                }
            }
        }

        GroupLabel("应用")
        val autoCheck = remember(revision) { AppUpdater.autoCheckEnabled(store) }
        val lastUpdateCheck = remember(revision) { store.get("update_last_check_at") }
        val updateState = updater.state
        CardGroup {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 52.dp).toggleable(autoCheck, role = Role.Switch) {
                    store.set("auto_update_check", if (it) "true" else "false")
                },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("自动检查更新", Modifier.weight(1f), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = colors.ink)
                ShiyeSwitch(autoCheck)
            }
            Line()
            SettingRow("当前版本 ${updater.currentVersionName}", when (updateState) {
                is UpdateState.Checking -> "正在检查新版本…"
                is UpdateState.Available -> "发现新版本 v${updateState.manifest.versionName}（${formatByteSize(updateState.manifest.byteSize)}）"
                is UpdateState.Downloading -> {
                    val pct = ((updateState.downloaded * 100L) / updateState.total.coerceAtLeast(1L)).coerceIn(0L, 100L)
                    "正在下载 v${updateState.manifest.versionName}（$pct%）…"
                }
                is UpdateState.PermissionRequired -> "v${updateState.manifest.versionName} 已下载，等待开启安装权限。"
                is UpdateState.ReadyToInstall -> "v${updateState.manifest.versionName} 已准备就绪，可立即安装。"
                is UpdateState.UpToDate -> "已是最新版本。"
                is UpdateState.Error -> updateState.message
                is UpdateState.Idle -> if (lastUpdateCheck.isNotBlank()) "上次检查 ${displayTime(lastUpdateCheck)}" else null
            }, warning = updateState is UpdateState.Error) {
                when (updateState) {
                    is UpdateState.Available -> TextButton({ updater.openDialog() }) { RowAction("更新") }
                    is UpdateState.PermissionRequired -> TextButton({ updater.openDialog() }) { RowAction("继续安装") }
                    is UpdateState.ReadyToInstall -> TextButton({
                        updater.triggerInstall(updateState.manifest, updateState.apkFile)
                    }) { RowAction("安装") }
                    is UpdateState.Checking, is UpdateState.Downloading -> Unit
                    else -> TextButton({ updater.check(manual = true) }) { RowAction("检查更新") }
                }
            }
        }

        GroupLabel("隐私")
        val ai = capabilities.optJSONObject("ai")
        Meta(when {
            !paired -> "未连接服务器时，记录只保存在这台手机上。"
            ai != null && !ai.optBoolean("available") -> "智能分析暂不可用：" + ai.str("reason").ifBlank { "服务器未配置" }
            else -> "智能分析会把当前记录的正文、对话和少量相关片段发给服务器配置的模型。"
        })
        if (paired && ai?.optBoolean("available") == true) {
            listOf(ai.str("inference_location"), ai.str("data_sent")).filter(String::isNotBlank)
                .takeIf { it.isNotEmpty() }?.let { Meta(it.joinToString(" · ")) }
        }
        capabilities.optJSONObject("transcription")?.takeIf { paired && !it.optBoolean("available") }?.let {
            Meta("语音转写暂不可用：" + it.str("reason").ifBlank { "服务器未配置" })
        }
    }

    invite?.let { (payload, result) ->
        AlertDialog(
            onDismissRequest = { invite = null },
            title = { Text("添加设备") },
            text = {
                Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()),
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    if (payload.isNotBlank()) {
                        val image = remember(payload) { qrBitmap(payload).asImageBitmap() }
                        Image(image, "配对二维码", Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(12.dp)),
                            filterQuality = FilterQuality.None)
                    } else Meta("服务器只配置了本机地址，其他设备连不上。请在服务器上设置 SHIYE_PUBLIC_BASE_URL。", true)
                    Text(result.str("code"), fontFamily = FontFamily.Monospace, fontSize = 22.sp, color = colors.pine,
                        fontWeight = FontWeight.Bold)
                    Text("10 分钟内有效，只能用一次。在另一台手机的拾页里扫码连接。", textAlign = TextAlign.Center,
                        fontSize = 13.sp, color = colors.quiet)
                }
            },
            confirmButton = { TextButton({ invite = null }) { Text("完成") } }
        )
    }
}
