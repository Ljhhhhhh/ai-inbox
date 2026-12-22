package app.shiye.mobile

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.CacheControl
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.UnknownHostException
import java.security.MessageDigest
import javax.net.ssl.SSLException
import java.util.Locale
import java.util.concurrent.TimeUnit

const val MAX_UPDATE_APK_BYTES = 200L * 1024 * 1024
const val AUTO_UPDATE_INTERVAL_MS = 6L * 60 * 60 * 1000
private val SHA256_REGEX = Regex("^[0-9a-fA-F]{64}$")

data class UpdateManifest(
    val versionCode: Long,
    val versionName: String,
    val apkUrl: String,
    val sha256: String,
    val byteSize: Long,
    val releaseNotes: String,
    val publishedAt: String,
    val minSupportedVersionCode: Long
)

sealed interface UpdateCheckResult {
    data class Available(val manifest: UpdateManifest) : UpdateCheckResult
    data class UpToDate(val manifest: UpdateManifest) : UpdateCheckResult
}

sealed interface UpdateState {
    data object Idle : UpdateState
    data object Checking : UpdateState
    data class UpToDate(val manifest: UpdateManifest) : UpdateState
    data class Available(val manifest: UpdateManifest) : UpdateState
    data class Downloading(val manifest: UpdateManifest, val downloaded: Long, val total: Long) : UpdateState
    data class PermissionRequired(val manifest: UpdateManifest, val apkFile: File) : UpdateState
    data class ReadyToInstall(val manifest: UpdateManifest, val apkFile: File) : UpdateState
    data class Error(val message: String, val manifest: UpdateManifest? = null) : UpdateState
}

fun isLoopbackHttpUrl(rawUrl: String): Boolean {
    val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return false
    if (uri.scheme?.lowercase(Locale.ROOT) != "http") return false
    val host = uri.host?.lowercase(Locale.ROOT) ?: return false
    return host == "127.0.0.1" || host == "localhost" || host == "10.0.2.2"
}

fun isAllowedUpdateUrl(rawUrl: String, allowLoopbackHttp: Boolean = true): Boolean {
    val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return false
    val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return false
    val host = uri.host?.lowercase(Locale.ROOT) ?: return false
    if (host.isBlank()) return false
    if (scheme == "https") return true
    return allowLoopbackHttp && isLoopbackHttpUrl(rawUrl)
}

fun parseUpdateManifest(raw: String, manifestUrl: String): UpdateManifest {
    val body = runCatching { JSONObject(raw) }.getOrElse {
        throw IllegalArgumentException("更新清单格式无效。")
    }
    val versionCode = body.optLong("version_code", -1L)
    require(versionCode > 0L) { "更新清单缺少有效的 version_code。" }
    val versionName = body.optString("version_name", "").trim()
    require(versionName.isNotBlank()) { "更新清单缺少有效的 version_name。" }
    val apkUrl = body.optString("apk_url", "").trim()
    val allowHttp = isLoopbackHttpUrl(manifestUrl)
    require(isAllowedUpdateUrl(apkUrl, allowLoopbackHttp = allowHttp)) {
        "安装包地址必须使用 HTTPS。"
    }
    val sha256 = body.optString("sha256", "").trim().lowercase(Locale.ROOT)
    require(SHA256_REGEX.matches(sha256)) { "更新清单缺少有效的 SHA-256 校验值。" }
    val byteSize = body.optLong("byte_size", -1L)
    require(byteSize in 1L..MAX_UPDATE_APK_BYTES) { "安装包体积超出允许范围。" }
    val releaseNotes = body.optString("release_notes", "").trim()
    val publishedAt = body.optString("published_at", "").trim()
    val minSupported = body.optLong("min_supported_version_code", 1L).coerceAtLeast(1L)
    return UpdateManifest(
        versionCode = versionCode,
        versionName = versionName,
        apkUrl = apkUrl,
        sha256 = sha256,
        byteSize = byteSize,
        releaseNotes = releaseNotes,
        publishedAt = publishedAt,
        minSupportedVersionCode = minSupported
    )
}

fun isUpdateAvailable(currentVersionCode: Long, manifest: UpdateManifest): Boolean =
    manifest.versionCode > currentVersionCode

fun computeFileSha256(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(65536)
    FileInputStream(file).use { input ->
        while (true) {
            val read = input.read(buffer)
            if (read < 0) break
            if (read > 0) digest.update(buffer, 0, read)
        }
    }
    return digest.digest().joinToString("") { "%02x".format(it) }
}

fun verifyApkFile(file: File, expectedSha256: String, expectedSize: Long): Boolean {
    if (!file.isFile) return false
    if (expectedSize > 0L && file.length() != expectedSize) return false
    val actual = runCatching { computeFileSha256(file) }.getOrNull() ?: return false
    return actual.equals(expectedSha256.trim(), ignoreCase = true)
}

fun formatByteSize(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    val mb = bytes.toDouble() / (1024.0 * 1024.0)
    if (mb >= 1.0) return String.format(Locale.US, "%.1f MB", mb)
    val kb = bytes.toDouble() / 1024.0
    if (kb >= 1.0) return String.format(Locale.US, "%.0f KB", kb)
    return "$bytes B"
}

fun friendlyUpdateError(err: Throwable, currentVersionName: String, forDownload: Boolean = false): String {
    val action = if (forDownload) "下载安装包" else "检查更新"
    val suffix = "已安装 v$currentVersionName（本机记录不受影响）。"
    return when (err) {
        is UnknownHostException, is ConnectException -> "当前离线或无法连接更新服务，暂时无法$action。$suffix"
        is SocketTimeoutException -> "连接更新服务超时，请稍后重试$action。$suffix"
        is SSLException -> "更新服务安全连接校验未通过，暂时无法$action。$suffix"
        is IOException -> "网络连接异常，暂时无法$action。$suffix"
        else -> err.message?.takeIf { msg -> msg.any { it.code > 127 } }
            ?: "暂时无法$action，请稍后重试。$suffix"
    }
}

object AppUpdater {
    private val checkHttp = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(15, TimeUnit.SECONDS)
        .followRedirects(true)
        .followSslRedirects(true)
        .build()

    private val downloadHttp = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .followRedirects(true)
        .followSslRedirects(true)
        .build()

    fun currentVersionCode(context: Context): Long {
        val info = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
        return if (info == null) {
            BuildConfig.VERSION_CODE.toLong()
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
    }

    fun currentVersionName(context: Context): String {
        val info = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
        return info?.versionName?.takeIf { it.isNotBlank() } ?: BuildConfig.VERSION_NAME
    }

    fun manifestUrl(store: Store): String =
        store.get("update_manifest_url").trim().ifBlank { BuildConfig.UPDATE_MANIFEST_URL }

    fun autoCheckEnabled(store: Store): Boolean =
        store.get("auto_update_check") != "false"

    fun shouldAutoCheck(store: Store, nowMs: Long = System.currentTimeMillis()): Boolean {
        if (!autoCheckEnabled(store)) return false
        val last = store.get("update_last_check_ms").toLongOrNull() ?: 0L
        return nowMs - last >= AUTO_UPDATE_INTERVAL_MS
    }

    fun isVersionSkipped(store: Store, versionCode: Long): Boolean =
        store.get("update_skipped_version").toLongOrNull() == versionCode

    fun checkForUpdate(
        manifestUrl: String,
        currentVersionCode: Long,
        client: OkHttpClient = checkHttp
    ): UpdateCheckResult {
        val cleanUrl = manifestUrl.trim()
        require(cleanUrl.isNotEmpty()) { "未配置更新地址。" }
        require(isAllowedUpdateUrl(cleanUrl)) { "更新地址无效，请使用 HTTPS。" }
        val request = Request.Builder()
            .url(cleanUrl)
            .cacheControl(CacheControl.FORCE_NETWORK)
            .header("Accept", "application/json")
            .build()
        client.newCall(request).execute().use { response ->
            if (!response.isSuccessful) {
                throw IllegalStateException("检查更新失败（HTTP ${response.code}）。")
            }
            val raw = response.body?.string().orEmpty()
            require(raw.isNotBlank()) { "更新清单为空。" }
            val manifest = parseUpdateManifest(raw, cleanUrl)
            return if (isUpdateAvailable(currentVersionCode, manifest)) {
                UpdateCheckResult.Available(manifest)
            } else {
                UpdateCheckResult.UpToDate(manifest)
            }
        }
    }

    fun downloadAndVerify(
        context: Context,
        manifest: UpdateManifest,
        client: OkHttpClient = downloadHttp,
        onProgress: (Long, Long) -> Unit = { _, _ -> }
    ): File {
        val updatesDir = File(context.cacheDir, "updates").apply { mkdirs() }
        val finalFile = File(updatesDir, "shiye-${manifest.versionCode}.apk")
        if (verifyApkFile(finalFile, manifest.sha256, manifest.byteSize)) {
            onProgress(manifest.byteSize, manifest.byteSize)
            return finalFile
        }
        val partFile = File(updatesDir, "shiye-${manifest.versionCode}.apk.part")
        if (partFile.exists()) partFile.delete()

        val request = Request.Builder()
            .url(manifest.apkUrl)
            .cacheControl(CacheControl.FORCE_NETWORK)
            .build()
        try {
            client.newCall(request).execute().use { response ->
                if (!response.isSuccessful) {
                    throw IllegalStateException("下载安装包失败（HTTP ${response.code}）。")
                }
                val body = response.body ?: throw IllegalStateException("安装包响应为空。")
                val total = body.contentLength().takeIf { it > 0L } ?: manifest.byteSize
                if (total > MAX_UPDATE_APK_BYTES) {
                    throw IllegalStateException("安装包体积超过 200 MB 上限。")
                }
                val digest = MessageDigest.getInstance("SHA-256")
                var downloaded = 0L
                var lastReported = 0L
                val buffer = ByteArray(65536)
                onProgress(0L, total)
                body.byteStream().use { input ->
                    FileOutputStream(partFile).use { output ->
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            if (read == 0) continue
                            downloaded += read
                            if (downloaded > MAX_UPDATE_APK_BYTES) {
                                throw IllegalStateException("安装包体积超过限制。")
                            }
                            digest.update(buffer, 0, read)
                            output.write(buffer, 0, read)
                            if (downloaded - lastReported >= 131072L || downloaded == total) {
                                lastReported = downloaded
                                onProgress(downloaded, total)
                            }
                        }
                        output.fd.sync()
                    }
                }
                if (manifest.byteSize > 0L && downloaded != manifest.byteSize) {
                    throw IllegalStateException("安装包大小不匹配，已取消安装。")
                }
                val actualSha256 = digest.digest().joinToString("") { "%02x".format(it) }
                if (!actualSha256.equals(manifest.sha256, ignoreCase = true)) {
                    throw IllegalStateException("安装包 SHA-256 校验未通过，已取消安装。")
                }
            }
            if (finalFile.exists()) finalFile.delete()
            if (!partFile.renameTo(finalFile)) {
                partFile.copyTo(finalFile, overwrite = true)
                partFile.delete()
            }
            updatesDir.listFiles()?.forEach { candidate ->
                if (candidate.name != finalFile.name) candidate.delete()
            }
            onProgress(manifest.byteSize, manifest.byteSize)
            return finalFile
        } catch (ex: Exception) {
            partFile.delete()
            throw ex
        }
    }

    fun canInstallPackages(context: Context): Boolean =
        context.packageManager.canRequestPackageInstalls()

    fun installApk(context: Context, apkFile: File): Boolean = runCatching {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", apkFile)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(intent)
    }.isSuccess

    fun openInstallPermissionSettings(context: Context): Boolean = runCatching {
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${context.packageName}")
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    }.isSuccess
}

class UpdateController(
    private val context: Context,
    private val store: Store,
    private val scope: CoroutineScope,
    private val showNotice: (String) -> Unit
) {
    var state by mutableStateOf<UpdateState>(UpdateState.Idle)
        private set
    var dialogVisible by mutableStateOf(false)
        private set
    private var activeJob: Job? = null

    val currentVersionCode: Long get() = AppUpdater.currentVersionCode(context)
    val currentVersionName: String get() = AppUpdater.currentVersionName(context)

    fun check(manual: Boolean) {
        if (state is UpdateState.Checking || state is UpdateState.Downloading) return
        if (!manual && !AppUpdater.shouldAutoCheck(store)) return
        activeJob?.cancel()
        activeJob = scope.launch {
            if (manual) state = UpdateState.Checking
            val result = runCatching {
                withContext(Dispatchers.IO) {
                    AppUpdater.checkForUpdate(AppUpdater.manifestUrl(store), currentVersionCode)
                }
            }
            result.onSuccess { checkResult ->
                store.set("update_last_check_ms", System.currentTimeMillis().toString())
                store.set("update_last_check_at", now())
                when (checkResult) {
                    is UpdateCheckResult.Available -> {
                        state = UpdateState.Available(checkResult.manifest)
                        if (manual || !AppUpdater.isVersionSkipped(store, checkResult.manifest.versionCode)) {
                            dialogVisible = true
                        }
                    }
                    is UpdateCheckResult.UpToDate -> {
                        state = UpdateState.UpToDate(checkResult.manifest)
                        if (manual) showNotice("当前已是最新版本（v$currentVersionName）。")
                    }
                }
            }.onFailure { err ->
                if (err is CancellationException) throw err
                val msg = friendlyUpdateError(err, currentVersionName, forDownload = false)
                if (manual) {
                    state = UpdateState.Error(msg)
                }
            }
        }
    }

    fun startDownload(manifest: UpdateManifest) {
        if (state is UpdateState.Downloading) return
        dialogVisible = true
        activeJob?.cancel()
        activeJob = scope.launch {
            state = UpdateState.Downloading(manifest, 0L, manifest.byteSize)
            val result = runCatching {
                withContext(Dispatchers.IO) {
                    AppUpdater.downloadAndVerify(context, manifest) { downloaded, total ->
                        scope.launch(Dispatchers.Main.immediate) {
                            if (state is UpdateState.Downloading) {
                                state = UpdateState.Downloading(manifest, downloaded, total)
                            }
                        }
                    }
                }
            }
            result.onSuccess { apkFile ->
                triggerInstall(manifest, apkFile)
            }.onFailure { err ->
                if (err is CancellationException) throw err
                state = UpdateState.Error(friendlyUpdateError(err, currentVersionName, forDownload = true), manifest)
            }
        }
    }

    fun triggerInstall(manifest: UpdateManifest, apkFile: File) {
        if (!AppUpdater.canInstallPackages(context)) {
            state = UpdateState.PermissionRequired(manifest, apkFile)
            dialogVisible = true
            return
        }
        state = UpdateState.ReadyToInstall(manifest, apkFile)
        if (!AppUpdater.installApk(context, apkFile)) {
            state = UpdateState.Error("未能拉起系统安装界面，请稍后重试。", manifest)
        }
    }

    fun openInstallPermission() {
        if (!AppUpdater.openInstallPermissionSettings(context)) {
            showNotice("未能打开系统安装权限设置，请在系统设置中允许「拾页」安装未知应用。")
        }
    }

    fun onForegroundResumed() {
        val current = state
        if (current is UpdateState.PermissionRequired && AppUpdater.canInstallPackages(context)) {
            triggerInstall(current.manifest, current.apkFile)
        }
    }

    fun openDialog() {
        dialogVisible = true
    }

    fun dismiss(skipVersion: Boolean = false) {
        val current = state
        if (current is UpdateState.Downloading) {
            activeJob?.cancel()
            state = UpdateState.Available(current.manifest)
        }
        if (skipVersion) {
            val code = when (current) {
                is UpdateState.Available -> current.manifest.versionCode
                is UpdateState.Downloading -> current.manifest.versionCode
                is UpdateState.PermissionRequired -> current.manifest.versionCode
                is UpdateState.ReadyToInstall -> current.manifest.versionCode
                is UpdateState.Error -> current.manifest?.versionCode
                else -> null
            }
            if (code != null) store.set("update_skipped_version", code.toString())
        }
        dialogVisible = false
    }
}

@Composable
fun UpdateDialog(controller: UpdateController) {
    if (!controller.dialogVisible) return
    when (val current = controller.state) {
        is UpdateState.Available -> {
            val m = current.manifest
            AlertDialog(
                onDismissRequest = { controller.dismiss(skipVersion = false) },
                title = { Text("发现新版本 v${m.versionName}") },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Meta("当前版本 v${controller.currentVersionName} (${controller.currentVersionCode}) → v${m.versionName} (${m.versionCode}) · ${formatByteSize(m.byteSize)}")
                        if (m.releaseNotes.isNotBlank()) {
                            Text(m.releaseNotes, style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                },
                confirmButton = {
                    Button(onClick = { controller.startDownload(m) }) { Text("立即更新") }
                },
                dismissButton = {
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        TextButton(onClick = { controller.dismiss(skipVersion = true) }) { Text("忽略此版") }
                        TextButton(onClick = { controller.dismiss(skipVersion = false) }) { Text("稍后") }
                    }
                }
            )
        }
        is UpdateState.Downloading -> {
            val total = current.total.coerceAtLeast(1L)
            val fraction = (current.downloaded.toFloat() / total.toFloat()).coerceIn(0f, 1f)
            val percent = (fraction * 100).toInt()
            AlertDialog(
                onDismissRequest = {},
                title = { Text("正在下载 v${current.manifest.versionName}") },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
                        Meta("${formatByteSize(current.downloaded)} / ${formatByteSize(total)}（$percent%）· 下载后将校验 SHA-256")
                    }
                },
                confirmButton = {},
                dismissButton = {
                    TextButton(onClick = { controller.dismiss(skipVersion = false) }) { Text("取消") }
                }
            )
        }
        is UpdateState.PermissionRequired -> {
            AlertDialog(
                onDismissRequest = { controller.dismiss(skipVersion = false) },
                title = { Text("需要开启安装权限") },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("安装包已下载并通过安全校验。请在系统设置中允许「拾页」安装未知应用，返回后将自动继续安装。")
                    }
                },
                confirmButton = {
                    Button(onClick = { controller.openInstallPermission() }) { Text("前往开启") }
                },
                dismissButton = {
                    TextButton(onClick = { controller.dismiss(skipVersion = false) }) { Text("稍后") }
                }
            )
        }
        is UpdateState.ReadyToInstall -> {
            AlertDialog(
                onDismissRequest = { controller.dismiss(skipVersion = false) },
                title = { Text("准备安装 v${current.manifest.versionName}") },
                text = {
                    Text("安装包校验通过。如果系统安装界面未弹出，可以点击下方重新拉起安装。")
                },
                confirmButton = {
                    Button(onClick = { controller.triggerInstall(current.manifest, current.apkFile) }) { Text("安装更新") }
                },
                dismissButton = {
                    TextButton(onClick = { controller.dismiss(skipVersion = false) }) { Text("关闭") }
                }
            )
        }
        is UpdateState.Error -> {
            AlertDialog(
                onDismissRequest = { controller.dismiss(skipVersion = false) },
                title = { Text("更新未完成") },
                text = { Text(current.message) },
                confirmButton = {
                    if (current.manifest != null) {
                        Button(onClick = { controller.startDownload(current.manifest) }) { Text("重试下载") }
                    } else {
                        Button(onClick = { controller.check(manual = true) }) { Text("重试") }
                    }
                },
                dismissButton = {
                    TextButton(onClick = { controller.dismiss(skipVersion = false) }) { Text("关闭") }
                }
            )
        }
        else -> Unit
    }
}
