package app.shiye.mobile.sunset

import androidx.compose.ui.graphics.graphicsLayer
import android.Manifest
import android.app.Activity
import android.content.ContextWrapper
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
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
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
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.shiye.mobile.*
import app.shiye.mobile.R
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.Instant
import java.util.concurrent.Executors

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

/** 确认纸升起时脚下是纸面，导航条图标换成深色；收起后交回深色背景。 */
@Composable
private fun NavigationOnPaper(shown: Boolean) {
    val view = LocalView.current
    val dark = tones.dark
    LaunchedEffect(shown, dark) {
        val window = generateSequence(view.context) { (it as? ContextWrapper)?.baseContext }.filterIsInstance<Activity>().firstOrNull()?.window
            ?: return@LaunchedEffect
        WindowCompat.getInsetsController(window, view).isAppearanceLightNavigationBars = shown && !dark
    }
}

/**
 * 连上自己的服务器。先确认地址再连；扫到的、手填的都走同一步确认。
 * 整页固定用深色。
 */
@Composable
internal fun ScanPage(app: AppState) {
    val context = app.context
    val night = InsideNight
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
    NavigationOnPaper(sheet)
    // 纸升起时收掉键盘，否则按钮被挡在下面。
    val focus = LocalFocusManager.current
    LaunchedEffect(sheet) { if (sheet) focus.clearFocus() }

    fun close() {
        if (identified) declinedScan = candidate
        candidate = null
        identified = false
        scanFrame = 0f
        manualFrame = 0f
        problem = ""
    }
    BackHandler(candidate != null && connected < 0) { if (!busy) close() }
    BackHandler(manual && !startManual && !sheet) { manual = false }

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

    PlainPage(app, night.low) {
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(night.top, night.low))))
        val scanning = !manual && allowed && !broken
        if (scanning) {
            Viewfinder(found = { text ->
                if (candidate == null && connected < 0 && !busy) {
                    val link = parsePairingLink(text)
                    if (link == null) wrong = "这不是拾页的配对二维码。"
                    else if (link != declinedScan) {
                        wrong = ""
                        problem = ""
                        identified = true
                        candidate = link
                    }
                }
            }, failed = { broken = true })
            val ring = Day.sunHigh
            Canvas(Modifier.fillMaxSize()) {
                val center = Offset(size.width / 2, 292.dp.toPx())
                val radius = 130.dp.toPx()
                val outside = Path().apply {
                    fillType = PathFillType.EvenOdd
                    addRect(Rect(Offset.Zero, size))
                    addOval(Rect(center, radius))
                }
                drawPath(outside, night.low.copy(alpha = .82f))
                val scale = if (scanFrame < SettingMotion.scanRelease.start) SettingMotion.scanContract.at(scanFrame)
                    else SettingMotion.scanRelease.at(scanFrame)
                drawCircle(ring, radius * scale, center, alpha = SettingMotion.scanLight.at(scanFrame), style = Stroke(5.dp.toPx()))
            }
        }
        Column(Modifier.fillMaxSize().then(if (sheet) Modifier.clearAndSetSemantics {} else Modifier)) {
            TopRow({
                if (!busy) {
                    if (candidate != null) close() else if (manual && !startManual) manual = false else app.back()
                }
            }, tint = night.ink,
                icon = if (manual && !startManual) Icons.AutoMirrored.Outlined.ArrowBack else Icons.Outlined.Close,
                label = if (manual && !startManual) "回到扫码" else "关闭",
                title = {
                    if (!manual) Say("对准 Mac 上的二维码", 17f, Modifier.fillMaxWidth().semantics { heading() }, color = night.ink, strong = true,
                        align = TextAlign.Center)
                },
                // 右边占一样宽，标题才居中。
                actions = { Spacer(Modifier.width(44.dp)) })
            Column(Modifier.weight(1f).fillMaxWidth().navigationBarsPadding().imePadding().verticalScroll(rememberScrollState())
                .padding(horizontal = Margin).padding(bottom = 24.dp)) {
                if (manual) {
                    ManualForm(base, { base = it }, code, { code = it }, recovery, busy, if (sheet) "" else problem,
                        recover = {
                            run({ app.network.recoverServer(base) }) { app.home(); app.say("地址恢复了，开始同步", act = null) }
                        },
                        connect = { problem = ""; candidate = PairingLink(base.trim(), code.trim()) })
                } else {
                    if (!scanning) {
                        Gap(48.dp)
                        Say(when {
                            broken -> "相机打不开，可以手动填。"
                            denied -> "没有相机权限，暂时不能扫码。"
                            else -> "扫码需要相机权限。"
                        }, 22f, color = night.ink, strong = true)
                        if (!broken) {
                            Gap(20.dp)
                            if (denied) Act("去系统设置打开", onNear = true) {
                                runCatching {
                                    context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                                }
                            } else Act("打开相机", onNear = true) { request.launch(Manifest.permission.CAMERA) }
                        }
                        Gap(48.dp)
                    } else {
                        // 文字从取景圆下面开始；上面的页首连状态栏大约 80 dp。
                        Spacer(Modifier.height(374.dp))
                    }
                    Say("在 Mac 上打开「设置 → 添加手机」", 15f, Modifier.fillMaxWidth(), color = night.ink, align = TextAlign.Center)
                    Say("画面只用来认二维码，不保存，也不上传", 15f, Modifier.fillMaxWidth().padding(top = 4.dp), color = night.dim,
                        align = TextAlign.Center)
                    if (wrong.isNotBlank()) Say(wrong, 15f, Modifier.fillMaxWidth().padding(top = 8.dp).semantics { liveRegion = LiveRegionMode.Polite },
                        color = night.accent, strong = true, align = TextAlign.Center)
                    Gap(12.dp)
                    Quiet("手动填地址和配对码", Modifier.align(Alignment.CenterHorizontally), color = night.accent) { manual = true }
                }
            }
        }
        if (sheet) {
            // 纸升起来时，后面的页面不接手势。
            // 手填页后面还有一个实色按钮，压暗它。
            Box(Modifier.fillMaxSize().background(if (manual) night.low.copy(alpha = .7f) else Color.Transparent)
                .clickable(remember { MutableInteractionSource() }, null) {}.clearAndSetSemantics {})
            // 纸从下面升起来，系统关掉动画时直接到位。
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().graphicsLayer {
                val offset = when {
                    connected >= 0 -> 0f
                    identified -> SettingMotion.scanPaper.at(scanFrame)
                    else -> SettingMotion.manualPaper.at(manualFrame)
                }
                translationY = size.height * offset
            }.heightIn(min = 415.dp)
                .clip(RoundedCornerShape(topStart = 32.dp, topEnd = 32.dp)).background(tones.skyTop)
                .verticalScroll(rememberScrollState()).navigationBarsPadding().padding(horizontal = Margin).padding(top = 34.dp, bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)) {
                // 只数还没传上去的；重新配对时大多数页本来就在服务器上。
                val pages = if (connected >= 0) connected else app.unsent()
                if (connected >= 0) {
                    SettingTitle("连上了", size = 26f, height = 38f)
                    Say(if (pages > 0) "$pages 页已排队，可以先去用。" else "服务器上的记录会同步到这台手机。", 16f, Modifier.padding(top = 8.dp))
                    Act("去看记录", Modifier.padding(top = 24.dp)) { app.home() }
                } else {
                    val target = checkNotNull(candidate)
                    SettingTitle("连到这台服务器？", size = 26f, height = 38f)
                    Say(shownAddress(target.baseUrl), 19f, Modifier.padding(top = 6.dp), color = tones.act, strong = true, line = 30f / 19f)
                    Gap(14.dp)
                    if (pages > 0) Say("这台手机有 $pages 页待传，将向这台服务器同步。", 16f, line = 1.75f)
                    Say("只连自己的服务器。", 16f, line = 1.75f)
                    if (problem.isNotBlank()) Say(problem, 15f, Modifier.padding(top = 8.dp).semantics { liveRegion = LiveRegionMode.Polite },
                        color = tones.rust, strong = true)
                    ActRow(Modifier.padding(top = 24.dp)) {
                        Act(if (busy) "正在连…" else "连上", enabled = !busy, width = 104.dp) {
                            val count = app.unsent()
                            run({ app.network.pair(target.baseUrl, target.code) }) { connected = count; candidate = null; code = "" }
                        }
                        Quiet("不是这台", enabled = !busy) { close() }
                    }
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
private fun ColumnScope.ManualForm(base: String, setBase: (String) -> Unit, code: String, setCode: (String) -> Unit, recovery: Boolean,
                                   busy: Boolean, problem: String, recover: () -> Unit, connect: () -> Unit) {
    val night = InsideNight
    val ready = !busy && base.isNotBlank() && code.isNotBlank()
    PageTitleOn(if (recovery) "恢复服务器连接" else "手动填地址和配对码")
    if (recovery) Say("记录和待传的改动都在。填原来的服务器地址就能接上。", 15f, Modifier.padding(top = 4.dp), color = night.dim)
    Gap(24.dp)
    NightField("服务器地址", base, setBase, "https://example.com", KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri,
        imeAction = ImeAction.Next)) {}
    Gap(16.dp)
    NightField("配对码", code, setCode, "", KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Ascii,
        capitalization = KeyboardCapitalization.Characters, imeAction = ImeAction.Done), secret = true) { if (ready) connect() }
    Say("在 Mac 的「设置 → 添加手机」里拿配对码，或在服务器上运行 shiye pair-code。", 14f, Modifier.padding(top = 10.dp), color = night.dim)
    if (problem.isNotBlank()) Say(problem, 15f, Modifier.padding(top = 10.dp).semantics { liveRegion = LiveRegionMode.Polite },
        color = night.accent, strong = true)
    ActRow(Modifier.padding(top = 20.dp)) {
        if (recovery) {
            val can = !busy && base.isNotBlank()
            Act(if (busy) "正在连…" else "恢复地址", Modifier.alpha(if (can) 1f else .4f), enabled = can, onNear = true, act = recover)
            Quiet("用配对码重新配对", color = night.accent, enabled = ready, act = connect)
        // 深底上的浅色按钮禁用时不会自己变淡。
        } else Act("连接", Modifier.alpha(if (ready) 1f else .4f), enabled = ready, onNear = true, act = connect)
    }
}

@Composable
private fun PageTitleOn(text: String) = Say(text, 26f, Modifier.padding(top = 16.dp).semantics { heading() }, color = InsideNight.ink, strong = true)

@Composable
private fun NightField(label: String, value: String, change: (String) -> Unit, hint: String, keyboard: KeyboardOptions, secret: Boolean = false, done: () -> Unit) {
    val night = InsideNight
    // 标签放进输入框的装饰里：点它能聚焦，读屏先念标签再念填的内容。
    BasicTextField(value, change, Modifier.fillMaxWidth(),
        singleLine = true, textStyle = sayStyle(20f, night.ink, line = 1.42f), cursorBrush = SolidColor(night.accent),
        keyboardOptions = keyboard,
        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardActions = KeyboardActions(onDone = { done() }),
        decorationBox = { field ->
            Column {
                Say(label, 13f, Modifier.padding(bottom = 6.dp), color = night.dim)
                Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(night.field).heightIn(min = 52.dp)
                    .padding(horizontal = 14.dp, vertical = 10.dp), contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty() && hint.isNotEmpty()) Say(hint, 16f, color = night.dim.copy(alpha = .6f))
                    field()
                }
            }
        })
}

// 连另一台设备

private class Invite(val payload: String?, val code: String, val deadline: Long, val before: Set<String>)

@Composable
internal fun InvitePage(app: AppState) = PlainPage(app) {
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

    Column(Modifier.fillMaxSize()) {
        TopRow(app::back)
        Column(Modifier.weight(1f).fillMaxWidth().navigationBarsPadding().verticalScroll(rememberScrollState())
            .padding(horizontal = Margin).padding(top = 8.dp, bottom = 32.dp)) {
            val shown = invite
            val unreachable = shown != null && shown.payload == null
            SettingTitle(when {
                !paired -> "先连上服务器"
                unreachable -> "别的设备连不上这里"
                else -> "用另一台手机扫一扫"
            })
            Say(when {
                !paired -> "连上自己的服务器以后，才能把另一台设备也连进来。"
                unreachable -> "服务器地址只在本机可用。请在服务器上设置 SHIYE_PUBLIC_BASE_URL。"
                else -> "在那台手机上打开拾页，选「连接服务器」。"
            }, 16f, Modifier.padding(top = 6.dp), color = c.quiet, line = 26f / 16f)
            val center = Modifier.align(Alignment.CenterHorizontally)
            when {
                !paired -> Act("连接服务器", Modifier.padding(top = 24.dp)) { app.go("scan") }
                attempt == 0 -> Act("生成配对码", Modifier.padding(top = 28.dp)) { attempt++ }
                problem.isNotBlank() -> {
                    Say(problem, 16f, Modifier.padding(top = 32.dp), color = c.rust)
                    Act("再试一次", Modifier.padding(top = 20.dp)) { attempt++ }
                }
                shown == null -> Say("正在向服务器要配对码…", 16f, Modifier.padding(top = 32.dp), color = c.quiet)
                unreachable -> Act("再试一次", Modifier.padding(top = 24.dp)) { attempt++ }
                else -> {
                    val expired = left <= 0
                    val device = joined
                    Box(center.padding(top = 44.dp).widthIn(max = 300.dp).fillMaxWidth().aspectRatio(1f)) {
                        if (!markVisible) {
                            Box(Modifier.fillMaxSize().graphicsLayer {
                                alpha = SettingMotion.inviteFade.at(joinedFrame)
                                scaleX = SettingMotion.inviteShrink.at(joinedFrame)
                                scaleY = scaleX
                            }.clip(RoundedCornerShape(30.dp)).background(Day.onAct), contentAlignment = Alignment.Center) {
                                if (device == null && !expired) QrCode(checkNotNull(shown.payload), Modifier.fillMaxSize().padding(38.dp))
                                if (expired && device == null) Say("过期了", 22f, color = Day.ink, strong = true)
                            }
                        }
                        if (device != null && markVisible) Joined(device, Modifier.align(Alignment.TopCenter).padding(top = 92.dp)) { SettingMotion.inviteMark.at(joinedFrame) }
                    }
                    if (device == null) {
                        Say(if (expired) "这个码用不了了" else "还剩 ${countdown(left)}", 18f, center.padding(top = 34.dp),
                            strong = true, line = 28f / 18f)
                        if (expired) Act("换一个新的", center.padding(top = 12.dp)) { attempt++ } else {
                            Say("只能用一次，过期后可以换码", 14.5f, center.padding(top = 4.dp), color = c.quiet, align = TextAlign.Center)
                            if (manual) Say(shown.code, 18f, center.padding(top = 10.dp), align = TextAlign.Center)
                            else Quiet("查看手填配对码", center.padding(top = 8.dp)) { manual = true }
                        }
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
        horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.size(56.dp).graphicsLayer { scaleX = scale(); scaleY = scale() }.clip(CircleShape)
            .background(Brush.verticalGradient(0f to c.sunHigh, .72f to c.sun)), contentAlignment = Alignment.Center) {
            Icon(painterResource(R.drawable.sunset_tick), null, Modifier.size(30.dp), tint = c.onSun)
        }
        Say("有一台设备连上了", 22f, Modifier.padding(top = 22.dp).semantics { heading() }, strong = true, align = TextAlign.Center)
        val name = device.str("name")
        if (name.isNotBlank()) Say(name, 15f, Modifier.padding(top = 4.dp), color = c.quiet, lines = 2, align = TextAlign.Center)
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
