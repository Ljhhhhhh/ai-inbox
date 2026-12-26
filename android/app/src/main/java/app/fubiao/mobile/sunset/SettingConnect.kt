package app.fubiao.mobile.sunset

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.SystemClock
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.fubiao.mobile.*
import app.fubiao.mobile.R
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import org.json.JSONObject
import java.time.Instant
import java.util.concurrent.Executors
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

// 连接服务器（扫码或手填）和连另一台设备。

private fun decodeFrame(image: ImageProxy): String? {
    val plane = image.planes[0]
    val width = image.width
    val height = image.height
    val data = ByteArray(width * height)
    val buffer = plane.buffer
    // 每行末尾可能有对齐填充，逐行拷贝。
    for (row in 0 until height) {
        buffer.position(row * plane.rowStride)
        buffer.get(data, row * width, width)
    }
    return decodeLuminance(data, width, height)
}

@Composable
private fun Viewfinder(found: (String) -> Unit, failed: () -> Unit) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    val currentFound by rememberUpdatedState(found)
    val currentFailed by rememberUpdatedState(failed)
    val view = remember { PreviewView(context).apply { implementationMode = PreviewView.ImplementationMode.COMPATIBLE } }
    DisposableEffect(owner) {
        val executor = Executors.newSingleThreadExecutor()
        val main = ContextCompat.getMainExecutor(context)
        val future = ProcessCameraProvider.getInstance(context)
        var provider: ProcessCameraProvider? = null
        var disposed = false
        future.addListener({
            if (disposed) return@addListener
            runCatching {
                val cameras = future.get()
                provider = cameras
                val preview = Preview.Builder().build().also { it.surfaceProvider = view.surfaceProvider }
                val analysis = ImageAnalysis.Builder().setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build()
                analysis.setAnalyzer(executor) { image ->
                    image.use { decodeFrame(it)?.let { text -> main.execute { if (!disposed) currentFound(text) } } }
                }
                cameras.unbindAll()
                val selector = if (cameras.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA))
                    CameraSelector.DEFAULT_BACK_CAMERA else CameraSelector.DEFAULT_FRONT_CAMERA
                cameras.bindToLifecycle(owner, selector, preview, analysis)
            }.onFailure { currentFailed() }
        }, main)
        onDispose {
            disposed = true
            provider?.unbindAll()
            executor.shutdown()
        }
    }
    AndroidView({ view }, Modifier.fillMaxSize())
}

/**
 * 连上自己的服务器。先确认地址再连；扫到的、手填的都走同一步确认。
 * 扫码时取景框外压暗，说明和按钮在下面的纸面上。
 */
@Composable
internal fun ScanPage(app: AppState) {
    val context = app.context
    val recovery = app.data.paired && app.network.needsServerRecovery
    val again = app.data.everPaired && !app.data.paired
    val startManual = remember { recovery || again }
    var manual by rememberSaveable { mutableStateOf(startManual) }
    // 只有要重新配对时才替人填好原地址。
    var base by rememberSaveable { mutableStateOf(if (again) app.network.base else "") }
    var code by remember { mutableStateOf("") }
    // 待确认的服务器：地址和配对码。
    var candidate by remember { mutableStateOf<PairingLink?>(null) }
    var identified by remember { mutableStateOf(false) }
    var declinedScan by remember { mutableStateOf<PairingLink?>(null) }
    var scanFrame by remember { mutableFloatStateOf(0f) }
    var manualFrame by remember { mutableFloatStateOf(0f) }
    var connected by rememberSaveable { mutableStateOf(-1) }
    var busy by remember { mutableStateOf(false) }
    var problem by rememberSaveable { mutableStateOf("") }
    var wrong by remember { mutableStateOf("") }
    fun granted() = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    var allowed by remember { mutableStateOf(granted()) }
    var denied by rememberSaveable { mutableStateOf(false) }
    var broken by remember { mutableStateOf(false) }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        allowed = it
        denied = !it
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        // 从系统设置返回后重新读一次权限。
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_RESUME) allowed = granted() }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    val sheet = candidate != null && (!identified || scanFrame >= SettingMotion.scanPaper.start) || connected >= 0
    LaunchedEffect(candidate, identified) {
        if (candidate != null) {
            if (identified) playSettingMotion(SettingMotion.scanPaper.end) { scanFrame = it }
            else playSettingMotion(SettingMotion.manualPaper.end) { manualFrame = it }
        }
    }
    // 纸升起时收掉键盘，否则按钮被挡在下面。
    val focus = LocalFocusManager.current
    LaunchedEffect(sheet) { if (sheet) focus.clearFocus() }

    fun close() {
        if (busy) return
        if (identified) declinedScan = candidate
        candidate = null
        identified = false
        scanFrame = 0f
        manualFrame = 0f
        problem = ""
    }
    BackHandler(candidate != null && connected < 0) { close() }
    BackHandler(manual && !startManual && !sheet) { manual = false }
    val leave: () -> Unit = {
        if (!busy) {
            if (candidate != null) close() else if (manual && !startManual) manual = false else app.back()
        }
    }

    fun run(block: suspend () -> Unit, done: () -> Unit) {
        if (busy) return
        busy = true
        problem = ""
        app.scope.launch {
            try {
                block()
                done()
                app.sync()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                problem = connectFailure(failure)
            } finally {
                busy = false
            }
        }
    }

    val scanning = !manual && allowed && !broken
    Box(Modifier.fillMaxSize()) {
        // 纸升起来时，后面的页面读屏读不到。
        val behind = if (sheet) Modifier.clearAndSetSemantics {} else Modifier
        when {
            manual -> TidePage(app, if (recovery) "恢复服务器连接" else "手动填地址和配对码", leave, modifier = behind) {
                ManualForm(base, { base = it }, code, { code = it }, recovery, busy, if (sheet) "" else problem,
                    recover = { run({ app.network.recoverServer(base) }) { app.home(); app.say("地址恢复了，开始同步", act = null) } },
                    connect = { problem = ""; candidate = PairingLink(base.trim(), code.trim()) })
            }
            !scanning -> TidePage(app, "连接服务器", leave, modifier = behind) {
                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = PageSide)
                    .padding(top = 24.dp, bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    TideState(R.drawable.fubiao_scan, when {
                        broken -> "相机打不开，可以手动填。"
                        denied -> "没有相机权限，暂时不能扫码。"
                        else -> "扫码需要相机权限。"
                    }, "在 Mac 上打开「设置 → 添加手机」。画面只用来认二维码，不保存，也不上传。")
                    if (!broken) {
                        if (denied) TidePrimary("去系统设置打开", Modifier.fillMaxWidth()) {
                            runCatching {
                                context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            }
                        } else TidePrimary("打开相机", Modifier.fillMaxWidth()) { request.launch(Manifest.permission.CAMERA) }
                    }
                    TideLink("手动填地址和配对码", Modifier.align(Alignment.CenterHorizontally)) { manual = true }
                }
            }
            else -> Scanner(behind, leave, wrong, scanFrame, { manual = true }, found = { text ->
                if (candidate == null && connected < 0 && !busy) {
                    val link = parsePairingLink(text)
                    if (link == null) wrong = "这不是浮标的配对二维码。"
                    else if (link != declinedScan) {
                        wrong = ""
                        problem = ""
                        identified = true
                        candidate = link
                    }
                }
            }, failed = { broken = true })
        }
        if (sheet) {
            // 纸升起来时，后面的页面不接手势。
            Box(Modifier.fillMaxSize().background(tones.scrim)
                .clickable(remember { MutableInteractionSource() }, null) {}.clearAndSetSemantics {})
            // 纸从下面升起来，系统关掉动画时直接到位。
            BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                Column(Modifier.fillMaxWidth().graphicsLayer {
                    val offset = when {
                        connected >= 0 -> 0f
                        identified -> SettingMotion.scanPaper.at(scanFrame)
                        else -> SettingMotion.manualPaper.at(manualFrame)
                    }
                    translationY = size.height * offset
                }.heightIn(max = maxHeight * .85f)
                    .clip(RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).background(tones.raised)
                    .verticalScroll(rememberScrollState()).navigationBarsPadding().padding(horizontal = PageSide).padding(top = 24.dp, bottom = 20.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    // 只数还没传上去的；重新配对时大多数页本来就在服务器上。
                    val pages = if (connected >= 0) connected else app.unsent()
                    val heading = Modifier.semantics { heading() }
                    if (connected >= 0) {
                        Say("连上了", 20f, heading, strong = true, line = 30f / 20f)
                        Say(if (pages > 0) "$pages 页已排队，可以先去用。" else "服务器上的记录会同步到这台手机。", 15f)
                        TidePrimary("去看记录", Modifier.fillMaxWidth().padding(top = 6.dp)) { app.home() }
                    } else {
                        val target = checkNotNull(candidate)
                        Say("连到这台服务器？", 20f, heading, strong = true, line = 30f / 20f)
                        Say(shownAddress(target.baseUrl), 16.5f, color = tones.teal, strong = true, line = 26f / 16.5f)
                        if (pages > 0) Say("这台手机有 $pages 页待传，将向这台服务器同步。", 15f)
                        Say("只连自己的服务器。", 15f)
                        if (problem.isNotBlank()) Say(problem, 13.5f, Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                            color = tones.rust, strong = true)
                        TidePair("不是这台", if (busy) "正在连…" else "连上", ::close, {
                            val count = app.unsent()
                            run({ app.network.pair(target.baseUrl, target.code) }) { connected = count; candidate = null; code = "" }
                        }, Modifier.padding(top = 6.dp), enabled = !busy)
                    }
                }
            }
        }
    }
}

/** 扫码：相机铺满，取景框外压暗，说明写在下面的纸面上，不让字压在画面上。 */
@Composable
private fun Scanner(modifier: Modifier, close: () -> Unit, wrong: String, scanFrame: Float, manual: () -> Unit,
                    found: (String) -> Unit, failed: () -> Unit) {
    val c = tones
    // 画面是暗的，系统栏一律用浅色图标。
    TideBars(darkStatus = true)
    BoxWithConstraints(modifier.fillMaxSize().background(Color.Black)) {
        val panel = maxHeight * .5f
        Viewfinder(found, failed)
        Column(Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxWidth().background(Night.scrim).windowInsetsPadding(
                WindowInsets.statusBars.union(WindowInsets.displayCutout).only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
                .padding(horizontal = 12.dp, vertical = 2.dp)) {
                Box(Modifier.size(48.dp).clip(CircleShape).tideClick(base = Night.paper, action = close)
                    .semantics { contentDescription = "关闭" }, contentAlignment = Alignment.Center) {
                    Icon(Icons.Outlined.Close, null, Modifier.size(22.dp), tint = Night.ink)
                }
            }
            val ring = Night.teal
            val shade = Night.scrim
            Canvas(Modifier.weight(1f).fillMaxWidth()) {
                val side = minOf(size.width - 96.dp.toPx(), size.height - 32.dp.toPx()).coerceAtLeast(0f)
                val corner = CornerRadius(28.dp.toPx())
                val frame = Rect(center, side / 2)
                drawPath(Path().apply {
                    fillType = PathFillType.EvenOdd
                    addRect(Rect(Offset.Zero, size))
                    addRoundRect(RoundRect(frame, corner))
                }, shade)
                val scale = if (scanFrame < SettingMotion.scanRelease.start) SettingMotion.scanContract.at(scanFrame)
                    else SettingMotion.scanRelease.at(scanFrame)
                val drawn = Rect(center, side / 2 * scale)
                drawRoundRect(ring, drawn.topLeft, drawn.size, corner, style = Stroke(3.dp.toPx()),
                    alpha = SettingMotion.scanLight.at(scanFrame))
            }
            // 纸面圆角外露出来的画面也压暗。
            Box(Modifier.fillMaxWidth().background(shade)) {
                Column(Modifier.fillMaxWidth().heightIn(max = panel).clip(RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp))
                    .background(c.paper).verticalScroll(rememberScrollState()).navigationBarsPadding()
                    .padding(horizontal = PageSide).padding(top = 20.dp, bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Say("对准 Mac 上的二维码", 20f, Modifier.semantics { heading() }, strong = true, line = 30f / 20f)
                    Say("在 Mac 上打开「设置 → 添加手机」", 15f)
                    Say("画面只用来认二维码，不保存，也不上传", 13.5f, color = c.sub, line = 20f / 13.5f)
                    if (wrong.isNotBlank()) Say(wrong, 13.5f, Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                        color = c.rust, strong = true, line = 20f / 13.5f)
                    TideLink("手动填地址和配对码", Modifier.align(Alignment.CenterHorizontally), act = manual)
                }
            }
        }
    }
}

private fun AppState.unsent(): Int {
    val waiting = data.queue.map { it.target }.toSet()
    return data.alive.count { it.str("id") in waiting }
}

@Composable
private fun ManualForm(base: String, setBase: (String) -> Unit, code: String, setCode: (String) -> Unit, recovery: Boolean,
                       busy: Boolean, problem: String, recover: () -> Unit, connect: () -> Unit) {
    val ready = !busy && base.isNotBlank() && code.isNotBlank()
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = PageSide).padding(top = 12.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        if (recovery) Say("记录和待传的改动都在。填原来的服务器地址就能接上。", 15f, color = tones.sub)
        LabeledField("服务器地址", base, setBase, hint = "https://example.com",
            keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri, imeAction = ImeAction.Next))
        LabeledField("配对码", code, setCode, keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Ascii,
            capitalization = KeyboardCapitalization.Characters, imeAction = ImeAction.Done), secret = true) { if (ready) connect() }
        Say("在 Mac 的「设置 → 添加手机」里拿配对码，或在服务器上运行 shiye pair-code。", 13.5f, color = tones.sub, line = 20f / 13.5f)
        if (problem.isNotBlank()) Say(problem, 13.5f, Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            color = tones.rust, strong = true, line = 20f / 13.5f)
        if (recovery) {
            TidePrimary(if (busy) "正在连…" else "恢复地址", Modifier.fillMaxWidth(), enabled = !busy && base.isNotBlank(), act = recover)
            TideLink("用配对码重新配对", Modifier.align(Alignment.CenterHorizontally), enabled = ready, act = connect)
        } else TidePrimary("连接", Modifier.fillMaxWidth(), enabled = ready, act = connect)
    }
}

/** 带名字的输入框，样子同 [TideField]，多了标签和密码遮挡。名字放在输入框的装饰里：点它能聚焦，读屏先念名字再念内容。 */
@Composable
internal fun LabeledField(label: String, value: String, change: (String) -> Unit, hint: String = "", singleLine: Boolean = true,
                          enabled: Boolean = true, keyboard: KeyboardOptions = KeyboardOptions.Default, secret: Boolean = false,
                          done: () -> Unit = {}) {
    val c = tones
    BasicTextField(value, change, Modifier.fillMaxWidth(), enabled = enabled, singleLine = singleLine,
        textStyle = sayStyle(16.5f, c.body, line = 28f / 16.5f), cursorBrush = SolidColor(c.teal), keyboardOptions = keyboard,
        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardActions = KeyboardActions(onDone = { done() }),
        decorationBox = { field ->
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Say(label, 12.5f, color = c.sub, line = 18f / 12.5f)
                Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(c.field).heightIn(min = 52.dp)
                    .padding(horizontal = 14.dp, vertical = 10.dp), contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty() && hint.isNotEmpty()) Say(hint, 16.5f, color = c.hint, line = 28f / 16.5f)
                    field()
                }
            }
        })
}

// 连另一台设备

// 连另一台设备

private class Invite(val payload: String?, val code: String, val deadline: Long, val before: Set<String>)

@Composable
internal fun InvitePage(app: AppState) = TidePage(app, "连另一台设备", app::back) {
    val c = tones
    val paired = app.data.paired
    var attempt by remember { mutableIntStateOf(0) }
    var invite by remember { mutableStateOf<Invite?>(null) }
    var problem by remember { mutableStateOf("") }
    var left by remember { mutableLongStateOf(0L) }
    var joined by remember { mutableStateOf<JSONObject?>(null) }
    var manual by remember { mutableStateOf(false) }
    var joinedFrame by remember { mutableFloatStateOf(0f) }
    val markVisible = joined != null && joinedFrame >= SettingMotion.inviteMark.start

    LaunchedEffect(attempt, paired) {
        invite = null
        problem = ""
        joined = null
        manual = false
        joinedFrame = 0f
        if (!paired || attempt == 0) return@LaunchedEffect
        try {
            val before = deviceStamps(app.network.get("/devices").objects("devices"))
            val response = app.network.newPairingCode()
            val code = response.str("code")
            val lifetime = inviteLifetime(instantOf(response.str("expires_at")), Instant.now())
            check(code.isNotBlank() && response.str("expires_at").isNotBlank())
            left = lifetime
            invite = Invite(pairingPayload(response.str("pairing_uri"), code, app.network.configuredBase()),
                code, SystemClock.elapsedRealtime() + lifetime, before)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            problem = if (failure is ApiError) "服务器没有发出配对码，可以再试一次。" else "连不上服务器，拿不到配对码。"
        }
    }
    LaunchedEffect(invite) {
        val shown = invite ?: return@LaunchedEffect
        var tick = 0
        while (joined == null) {
            left = shown.deadline - SystemClock.elapsedRealtime()
            if (left <= 0) break
            if (++tick % 3 == 0) {
                val result = try {
                    newcomer(shown.before, app.network.get("/devices").objects("devices"))
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                if (result != null) {
                    // 设备列表只证明新设备已连接。立刻停止展示之前的码和手填内容。
                    joined = result
                    manual = false
                    playSettingMotion(SettingMotion.inviteMark.end) { joinedFrame = it }
                    break
                }
            }
            delay(1000)
        }
    }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = PageSide).padding(top = 12.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        val shown = invite
        val unreachable = shown != null && shown.payload == null
        Say(when {
            !paired -> "先连上服务器"
            unreachable -> "别的设备连不上这里"
            else -> "用另一台手机扫一扫"
        }, 20f, Modifier.semantics { heading() }, strong = true, line = 30f / 20f)
        Say(when {
            !paired -> "连上自己的服务器以后，才能把另一台设备也连进来。"
            unreachable -> "服务器地址只在本机可用。请在服务器上设置 SHIYE_PUBLIC_BASE_URL。"
            else -> "在那台手机上打开浮标，选「连接服务器」。"
        }, 13.5f, color = c.sub, line = 20f / 13.5f)
        val wide = Modifier.fillMaxWidth().padding(top = 14.dp)
        val center = Modifier.align(Alignment.CenterHorizontally)
        when {
            !paired -> TidePrimary("连接服务器", wide) { app.go("scan") }
            attempt == 0 -> TidePrimary("生成配对码", wide) { attempt++ }
            problem.isNotBlank() -> {
                TideNotice(Tint.Error, R.drawable.fubiao_alert, problem, modifier = Modifier.padding(top = 6.dp)
                    .semantics { liveRegion = LiveRegionMode.Polite })
                TidePrimary("再试一次", wide) { attempt++ }
            }
            shown == null -> Say("正在向服务器要配对码…", 15f, Modifier.padding(top = 14.dp), color = c.sub)
            unreachable -> TidePrimary("再试一次", wide) { attempt++ }
            else -> {
                val expired = left <= 0
                val device = joined
                Box(center.padding(top = 20.dp).widthIn(max = 260.dp).fillMaxWidth().aspectRatio(1f)) {
                    if (!markVisible) {
                        // 二维码要黑字白底才认得出，夜里也一样。
                        Box(Modifier.fillMaxSize().graphicsLayer {
                            alpha = SettingMotion.inviteFade.at(joinedFrame)
                            scaleX = SettingMotion.inviteShrink.at(joinedFrame)
                            scaleY = scaleX
                        }.clip(RoundedCornerShape(18.dp)).background(Day.raised), contentAlignment = Alignment.Center) {
                            if (device == null && !expired) QrCode(checkNotNull(shown.payload), Modifier.fillMaxSize().padding(24.dp))
                            if (expired && device == null) Say("过期了", 20f, color = Day.ink, strong = true)
                        }
                    }
                    if (device != null && markVisible) Joined(device, Modifier.align(Alignment.Center)) { SettingMotion.inviteMark.at(joinedFrame) }
                }
                if (device == null) {
                    Say(if (expired) "这个码用不了了" else "还剩 ${countdown(left)}", 16f, center.padding(top = 12.dp), strong = true)
                    if (expired) TidePrimary("换一个新的", wide) { attempt++ } else {
                        Say("只能用一次，过期后可以换码", 13.5f, center, color = c.sub, align = TextAlign.Center)
                        if (manual) Say(shown.code, 20f, center.padding(top = 6.dp), strong = true, align = TextAlign.Center)
                        else TideLink("查看手填配对码", center) { manual = true }
                    }
                }
            }
        }
    }
}

@Composable
private fun Joined(device: JSONObject, modifier: Modifier, scale: () -> Float) {
    val c = tones
    Column(modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.size(56.dp).graphicsLayer { scaleX = scale(); scaleY = scale() }.clip(CircleShape).background(c.fill),
            contentAlignment = Alignment.Center) {
            Icon(painterResource(R.drawable.sunset_tick), null, Modifier.size(28.dp), tint = c.onFill)
        }
        Say("有一台设备连上了", 20f, Modifier.padding(top = 8.dp).semantics { heading() }, strong = true, align = TextAlign.Center)
        val name = device.str("name")
        if (name.isNotBlank()) Say(name, 13.5f, color = c.sub, lines = 2, align = TextAlign.Center)
    }
}

@Composable
private fun QrCode(content: String, modifier: Modifier) {
    val matrix = remember(content) { QRCodeWriter().encode(content, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.MARGIN to 0)) }
    val ink = Day.ink
    Canvas(modifier.semantics { contentDescription = "配对二维码" }) {
        val module = Size(size.width / matrix.width, size.height / matrix.height)
        // 多画半个像素，格子之间不露缝。
        val cell = Size(module.width + .5f, module.height + .5f)
        for (x in 0 until matrix.width) for (y in 0 until matrix.height)
            if (matrix[x, y]) drawRect(ink, Offset(x * module.width, y * module.height), cell)
    }
}
