package app.shiye.mobile

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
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
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import kotlinx.coroutines.launch
import java.util.concurrent.Executors

/** 从一帧灰度数据里找二维码；找不到返回 null。 */
internal fun decodeLuminance(data: ByteArray, width: Int, height: Int): String? {
    val source = PlanarYUVLuminanceSource(data, width, height, 0, 0, width, height, false)
    // 浅色终端里打印的二维码黑白相反，原样读不出时反色再试一次。
    return sequenceOf(source, source.invert()).firstNotNullOfOrNull { candidate ->
        runCatching {
            QRCodeReader().decode(BinaryBitmap(HybridBinarizer(candidate)), mapOf(DecodeHintType.TRY_HARDER to true)).text
        }.getOrNull()
    }
}

private fun decodeQr(image: ImageProxy): String? {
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
private fun CameraPreview(found: (String) -> Unit, failed: () -> Unit) {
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
                val analysis = ImageAnalysis.Builder()
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build()
                analysis.setAnalyzer(executor) { image ->
                    image.use { decodeQr(it)?.let { text -> main.execute { if (!disposed) currentFound(text) } } }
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

/** 扫码页固定用深色，取景框之外的状态栏图标也换成浅色。 */
@Composable
private fun LightSystemIcons() {
    val view = LocalView.current
    DisposableEffect(view) {
        val window = (view.context as? Activity)?.window
        val controller = window?.let { WindowCompat.getInsetsController(it, view) }
        val status = controller?.isAppearanceLightStatusBars ?: false
        val navigation = controller?.isAppearanceLightNavigationBars ?: false
        controller?.isAppearanceLightStatusBars = false
        controller?.isAppearanceLightNavigationBars = false
        onDispose {
            controller?.isAppearanceLightStatusBars = status
            controller?.isAppearanceLightNavigationBars = navigation
        }
    }
}

@Composable
internal fun ScanPage(network: Network, show: (String) -> Unit, back: () -> Unit, manual: () -> Unit, done: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val colors = DarkShiyeColors
    var granted by remember {
        mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
    }
    var candidate by remember { mutableStateOf<PairingLink?>(null) }
    var message by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var denied by rememberSaveable { mutableStateOf(false) }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        granted = it
        denied = !it
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        // 从系统设置返回后重新读一次权限。
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME)
                granted = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LightSystemIcons()

    Column(Modifier.fillMaxSize().background(colors.paper)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回", tint = colors.ink) }
            Text("连接服务器", fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
        }
        HorizontalDivider(color = colors.rule)
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 24.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp)) {
            if (!granted) Text("二维码从哪来", Modifier.semantics { heading() }, fontSize = 20.sp, fontWeight = FontWeight.SemiBold,
                color = colors.ink)
            if (granted) Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(20.dp)).background(Color(0xFF070B0A)),
                contentAlignment = Alignment.Center) {
                CameraPreview(
                    found = { text ->
                        if (candidate == null && !busy) {
                            val link = parsePairingLink(text)
                            if (link == null) message = "这不是拾页的配对二维码。"
                            else {
                                message = ""
                                candidate = link
                            }
                        }
                    },
                    failed = { message = "相机打不开，请手动输入地址和配对码。" }
                )
                Canvas(Modifier.fillMaxSize().padding(52.dp)) {
                    val arm = 34.dp.toPx()
                    val stroke = 4.dp.toPx()
                    for ((x, dx) in listOf(0f to arm, size.width to -arm)) for ((y, dy) in listOf(0f to arm, size.height to -arm)) {
                        drawLine(colors.pine, Offset(x, y), Offset(x + dx, y), stroke, StrokeCap.Round)
                        drawLine(colors.pine, Offset(x, y), Offset(x, y + dy), stroke, StrokeCap.Round)
                    }
                }
            }
            if (busy) LinearProgressIndicator(Modifier.fillMaxWidth(), color = colors.pine)
            if (message.isNotBlank()) Text(message, color = colors.rust, fontSize = 13.sp)
            listOf("在已连接的 Mac 上打开「设置 → 添加手机」", "或在服务器上运行 shiye pair-code 显示二维码").forEachIndexed { index, text ->
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("${index + 1}", color = colors.pine, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                    Text(text, color = colors.ink, fontSize = 13.sp, lineHeight = 20.sp)
                }
            }
            if (!granted) {
                Text(if (denied) "没有相机权限，暂时不能扫码。可以去系统设置里打开，或手动输入。"
                    else "扫码需要相机权限。画面只用来识别二维码，不会保存或上传。",
                    color = if (denied) colors.ink else colors.quiet, fontSize = 13.sp, lineHeight = 20.sp)
                Button({ request.launch(Manifest.permission.CAMERA) }, Modifier.fillMaxWidth().heightIn(min = 48.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = colors.pine, contentColor = colors.onPine)) {
                    Text("开始扫码")
                }
                if (denied) TextButton({
                    context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:${context.packageName}")))
                }, Modifier.align(Alignment.CenterHorizontally).heightIn(min = 48.dp)) {
                    Text("去系统设置里打开", color = colors.pine)
                }
            }
        }
        OutlinedButton(manual, Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp).heightIn(min = 48.dp)
            .border(1.dp, colors.composerBorder, RoundedCornerShape(24.dp)), border = null) {
            Text("手动输入地址和配对码", color = colors.pine)
        }
    }

    candidate?.let { link ->
        AlertDialog(
            onDismissRequest = { candidate = null },
            title = { Text("连接到这台服务器？") },
            text = { Text("${link.baseUrl}\n\n连接后，这台手机上的记录会同步过去。只扫自己服务器给出的二维码。") },
            confirmButton = {
                Button({
                    candidate = null
                    busy = true
                    scope.launch {
                        runCatching { network.pair(link.baseUrl, link.code) }.onSuccess {
                            show("设备已配对。")
                            done()
                        }.onFailure { message = it.message ?: "无法连接服务器。" }
                        busy = false
                    }
                }) { Text("连接") }
            },
            dismissButton = { TextButton({ candidate = null }) { Text("取消") } }
        )
    }
}
