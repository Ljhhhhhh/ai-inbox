package app.fubiao.mobile

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.RandomAccessFile
import java.net.URI
import java.net.URLEncoder
import java.security.KeyStore
import java.time.ZoneId
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

private const val KEY_ALIAS = "app.fubiao.mobile.device"
private val DEFAULT_BASE_URL: String get() = if (BuildConfig.DEBUG) "http://10.0.2.2:18741" else ""
private val LAST_WRITE_WINS_FIELDS = setOf("bookmarked", "read_paragraph_id", "read")

internal enum class ItemFlag(val field: String) {
    Bookmark("bookmarked"), Read("read");

    fun supported(item: JSONObject?): Boolean = item != null && (this == Bookmark || item.opt(field) is Boolean)
}

internal fun itemFlagPatch(change: JSONObject, current: JSONObject?): JSONObject? {
    val patch = json("base_version" to (current?.optLong("version") ?: 0L))
    for (flag in ItemFlag.entries) {
        val value = change.opt(flag.field)
        if (value is Boolean && flag.supported(current)) patch.put(flag.field, value)
    }
    return patch.takeIf { it.length() > 1 }
}

internal fun applyPendingItemFlags(remote: JSONObject, pending: List<Pending>): JSONObject = remote.apply {
    for (op in pending.filter { it.kind == "item_flag" }) {
        val change = op.payload.optJSONObject("body") ?: op.payload
        val patch = itemFlagPatch(change, this) ?: continue
        for (flag in ItemFlag.entries) {
            if (patch.has(flag.field)) put(flag.field, patch.getBoolean(flag.field))
        }
    }
}
private val jsonType = "application/json; charset=utf-8".toMediaType()

internal fun canRebaseRecordPatch(
    sentVersion: Long,
    remoteVersion: Long,
    patchedFields: Set<String>,
    pendingFields: Set<String>
): Boolean {
    if (sentVersion <= 0L || remoteVersion <= sentVersion) return false
    if (remoteVersion == sentVersion + 1L) return true
    val guarded = pendingFields - LAST_WRITE_WINS_FIELDS
    return guarded.isNotEmpty() && guarded.all { it in patchedFields }
}

private class DeviceToken(context: Context) {
    private val preferences = context.getSharedPreferences("paired_device", Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keys.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
        }
    }

    private fun open(key: SecretKey): String {
        val value = preferences.getString("sealed", "").orEmpty().split(':')
        if (value.size != 2) return ""
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, Base64.decode(value[0], Base64.NO_WRAP)))
        return cipher.doFinal(Base64.decode(value[1], Base64.NO_WRAP)).decodeToString()
    }

    fun read(): String = synchronized(DeviceToken::class.java) {
        runCatching { open(key()) }.getOrElse {
            runCatching {
                val token = open(OldNames.tokenKey() ?: return "")
                write(token, baseUrl(), serverId(), deviceId())
                OldNames.forgetTokenKey()
                token
            }.getOrDefault("")
        }
    }

    fun write(token: String, baseUrl: String, serverId: String, deviceId: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val parts = listOf(cipher.iv, cipher.doFinal(token.encodeToByteArray()))
        check(preferences.edit()
            .putString("sealed", parts.joinToString(":") { Base64.encodeToString(it, Base64.NO_WRAP) })
            .putString("base_url", baseUrl)
            .putString("server_id", serverId)
            .putString("device_id", deviceId)
            .commit())
    }

    fun writeMetadata(baseUrl: String, serverId: String, deviceId: String) {
        check(preferences.edit()
            .putString("base_url", baseUrl)
            .putString("server_id", serverId)
            .putString("device_id", deviceId)
            .commit())
    }

    fun baseUrl(): String = preferences.getString("base_url", "").orEmpty()
    fun serverId(): String = preferences.getString("server_id", "").orEmpty()
    fun deviceId(): String = preferences.getString("device_id", "").orEmpty()

    fun clear() {
        preferences.edit().remove("sealed").commit()
    }
}

class ApiError(val status: Int, val body: JSONObject, val retryAfter: Long = 0) : Exception(
    body.optJSONObject("error")?.str("message")?.ifBlank { null } ?: "服务端返回 HTTP $status"
) {
    private val error = body.optJSONObject("error")
    val code = error?.str("code").orEmpty()
    val retryable = error?.optBoolean("retryable") ?: (status >= 500 || status == 429)
    val details = error?.optJSONObject("details") ?: JSONObject()
}

object Protocol {
    fun item(value: JSONObject): JSONObject {
        val src = value.optJSONObject("source") ?: JSONObject()
        val processing = value.optJSONObject("processing") ?: JSONObject()
        val analysis = value.optJSONObject("analysis") ?: JSONObject()
        val extract = value.optJSONObject("extraction") ?: JSONObject()
        val transcript = value.optJSONObject("transcription") ?: JSONObject()
        val task = value.optJSONObject("task") ?: JSONObject()
        val reminder = task.optJSONObject("reminder")
        val proposal = task.optJSONObject("candidate") ?: JSONObject()
        val audio = value.objects("attachments").firstOrNull { it.str("kind") == "audio" }
        return value.copy().apply {
            put("original_text", value.str("raw_text"))
            put("source_url", src.str("url"))
            put("source_type", src.str("kind"))
            put("audio_id", audio?.str("id").orEmpty())
            put("audio_state", audio?.str("state").orEmpty())
            audio?.optLong("duration_ms")?.takeIf { it > 0L }?.let { put("voice_duration", it) }
            put("transcript", transcript.str("text"))
            put("transcript_state", transcript.str("state"))
            put("transcript_error", transcript.optJSONObject("error")?.str("message").orEmpty())
            put("processing_state", processing.str("state"))
            put("processing_error", processing.optJSONObject("error")?.str("message").orEmpty())
            put("extraction_state", extract.str("state"))
            put("extraction_message", extract.str("message"))
            put("extraction_error", if (extract.str("state") == "failed") extract.str("message") else "")
            put("coverage", extract.str("coverage"))
            put("snapshot_id", extract.str("snapshot_id"))
            put("summary", analysis.str("summary"))
            put("verdict", analysis.str("verdict_label"))
            put("reading_reason", analysis.str("reason"))
            put("recommended_sections", analysis.optJSONArray("recommended_sections") ?: JSONArray())
            put("category", analysis.str("category"))
            put("key_points", analysis.optJSONArray("key_points") ?: JSONArray())
            put("assessments", analysis.optJSONArray("assessments") ?: JSONArray())
            put("proposed_at", proposal.str("remind_at"))
            put("proposed_timezone", proposal.str("timezone"))
            put("proposed_note", proposal.str("explanation"))
            put("deadline_note", task.str("deadline_note"))
            put("dismissed_candidate_key", task.str("dismissed_candidate_key"))
            put("ambiguous_source", task.str("ambiguous_source"))
            put("ambiguous_times", task.optJSONArray("ambiguous_times") ?: JSONArray())
            put("multiple_count", task.optInt("multiple_count", 0))
            put("transcript_revision", value.optInt("transcript_revision", 0))
            put("supplements", value.optJSONArray("supplements") ?: JSONArray())
            put("voice_proposals", value.optJSONArray("voice_proposals") ?: JSONArray())
            put("skill", value.optJSONObject("conversation")?.str("active_skill").orEmpty())
            put("reminder_state", when {
                task.str("status") == "done" -> "completed"
                task.str("status") in listOf("paused", "dropped") -> "cancelled"
                reminder?.str("status") in listOf("scheduled", "due") -> "scheduled"
                proposal.str("remind_at").isNotBlank() -> "proposed"
                else -> "unscheduled"
            })
            if (reminder != null) reminderFields(this, reminder)
            if (str("reminder_state") != "scheduled") put("remind_at", "")
        }
    }

    fun reminderFields(record: JSONObject, reminder: JSONObject): JSONObject = record.apply {
        put("reminder_id", reminder.str("id"))
        put("reminder_version", reminder.optLong("version"))
        put("plan_version", reminder.optLong("plan_version"))
        put("remind_at", reminder.str("remind_at"))
        put("timezone", reminder.str("timezone").ifBlank { record.str("timezone") })
        put("setup_state", reminder.str("setup_state"))
        put("reminder_history", reminder.optJSONArray("history") ?: JSONArray())
    }

    fun applyReminder(record: JSONObject, reminder: JSONObject): JSONObject =
        reminderFields(record, reminder).apply {
            val status = reminder.str("status")
            put("reminder_state", when (status) {
                "completed" -> "completed"
                "cancelled" -> if (record.str("reminder_state") == "cancelled") "cancelled" else "unscheduled"
                "scheduled", "due" -> "scheduled"
                else -> record.str("reminder_state").ifBlank { "unscheduled" }
            })
            if (status in listOf("completed", "cancelled")) put("remind_at", "")
        }

    fun create(record: JSONObject, attachment: JSONObject?): JSONObject =
        create(record, listOfNotNull(attachment))

    fun create(record: JSONObject, attachments: List<JSONObject>): JSONObject = json(
        "id" to record.str("id"),
        "type" to record.str("type").takeIf { record.str("type_source") == "user" },
        "text" to record.str("original_text"),
        "url" to record.str("source_url").ifBlank { null },
        "title" to record.str("title").takeIf { it.isNotBlank() && record.str("title_source") != "auto" },
        "note" to record.str("note"),
        "capture_mode" to if (record.str("processing_mode") == "think") "think" else "save_only",
        "captured_at" to record.captureTime(),
        "timezone" to record.str("timezone"),
        "capture_context_item_id" to record.str("capture_context_item_id").ifBlank { null },
        "attachments" to JSONArray().apply { attachments.forEach(::put) }
    )
}

class Network(private val context: Context) {
    val store = Store.of(context)
    private val token = DeviceToken(context)
    val base: String get() = configuredBase().ifBlank { DEFAULT_BASE_URL }
    val paired: Boolean get() = token.read().isNotEmpty()
    /** 配过对就算，登录失效后仍为 true；只有从未连接过服务器时才是 false。 */
    val everPaired: Boolean get() = paired || configuredServerId().isNotBlank()
    val needsServerRecovery: Boolean
        get() = paired && (configuredBase().isBlank() || configuredServerId().isBlank() || configuredDeviceId().isBlank())

    fun configuredBase(): String {
        val stored = store.get("base_url")
        if (stored.isNotBlank()) return stored
        val backup = token.baseUrl()
        if (backup.isNotBlank()) {
            store.set("base_url", backup)
            return backup
        }
        return ""
    }

    fun configuredServerId(): String {
        val stored = store.get("server_id")
        if (stored.isNotBlank()) return stored
        val backup = token.serverId()
        if (backup.isNotBlank()) {
            store.set("server_id", backup)
            return backup
        }
        return ""
    }

    fun configuredDeviceId(): String {
        val stored = store.get("device_id")
        if (stored.isNotBlank()) return stored
        val backup = token.deviceId()
        if (backup.isNotBlank()) {
            store.set("device_id", backup)
            return backup
        }
        return ""
    }

    private fun requireConfiguredBase(): String {
        val configured = configuredBase()
        if (configured.isBlank()) {
            store.set("sync_error", RECOVERY_REQUIRED_MESSAGE)
            throw IllegalStateException(RECOVERY_REQUIRED_MESSAGE)
        }
        return configured
    }

    private fun validateBase(input: String): String {
        val value = input.trim().trimEnd('/')
        val uri = URI(value)
        val loopback = uri.host in listOf("localhost", "127.0.0.1", "10.0.2.2")
        require(uri.host != null && uri.userInfo == null && uri.rawQuery == null && uri.rawFragment == null &&
            uri.path.isEmpty() && (uri.scheme == "https" || (uri.scheme == "http" && loopback))) {
            "请输入 HTTPS 服务器地址。仅本机和模拟器支持 HTTP。"
        }
        return value
    }

    suspend fun pair(address: String, code: String) = gate.withLock {
        withContext(Dispatchers.IO) {
            val normalized = validateBase(address)
            val id = configuredDeviceId().ifBlank { uuid().also { store.set("device_id", it) } }
            val health = call("GET", "/health", anonymous = true, address = normalized)
            val server = health.str("server_id")
            val previous = configuredServerId()
            require(previous.isBlank() || previous == server) {
                "此安装已绑定另一台服务器。请使用原服务器地址重新配对。"
            }
            val result = call("POST", "/pairing/claim", json(
                "code" to code.trim(), "device_id" to id, "device_name" to Build.MODEL,
                "platform" to "android", "app_version" to "1.0.0", "timezone" to ZoneId.systemDefault().id
            ), anonymous = true, address = normalized)
            val credential = result.str("token")
            check(credential.isNotBlank()) { "服务端没有返回设备令牌。" }
            val resolvedServer = result.str("server_id").ifBlank { server }
            store.setAll(mapOf(
                "base_url" to normalized,
                "server_id" to resolvedServer,
                "device_id" to id,
                "device" to (result.optJSONObject("device") ?: JSONObject()).toString(),
                "permission_report" to "",
                "sync_error" to ""
            ))
            token.write(credential, normalized, resolvedServer, id)
        }
    }

    suspend fun recoverServer(address: String) = gate.withLock {
        withContext(Dispatchers.IO) {
            check(paired) { "本机没有可恢复的设备令牌，请直接重新配对。" }
            val normalized = validateBase(address)
            val health = call("GET", "/health", anonymous = true, address = normalized)
            val server = health.str("server_id")
            check(server.isNotBlank()) { "服务器未返回有效的 server_id。" }
            val previous = configuredServerId()
            require(previous.isBlank() || previous == server) {
                "此安装已绑定另一台服务器。请使用原服务器地址恢复或重新配对。"
            }
            val mine = call("GET", "/devices", address = normalized)
                .objects("devices").firstOrNull { it.optBoolean("is_current") }
            val deviceId = mine?.str("id").orEmpty().ifBlank { configuredDeviceId() }
            check(mine != null && deviceId.isNotBlank()) { "未能确认当前设备身份，请使用配对码重新配对。" }
            store.setAll(mapOf(
                "base_url" to normalized,
                "server_id" to server,
                "device_id" to deviceId,
                "device" to mine.toString(),
                "permission_report" to "",
                "sync_error" to ""
            ))
            token.writeMetadata(normalized, server, deviceId)
        }
    }

    private fun request(method: String, path: String, body: ByteArray?, operation: String?, anonymous: Boolean,
                        address: String, headers: Map<String, String> = emptyMap()): Request {
        val builder = Request.Builder().url("$address/v1$path")
        if (!anonymous) {
            val credential = token.read()
            check(credential.isNotBlank()) { "请先配对服务器。" }
            builder.header("Authorization", "Bearer $credential")
        }
        if (operation != null) builder.header("Idempotency-Key", operation)
        headers.forEach { (key, value) -> builder.header(key, value) }
        val type = headers["Content-Type"]?.toMediaType() ?: jsonType
        val requestBody = body?.toRequestBody(type) ?: if (method in listOf("POST", "PUT", "PATCH"))
            "{}".toRequestBody(jsonType) else null
        return builder.method(method, requestBody).build()
    }

    private fun call(method: String, path: String, body: JSONObject? = null, operation: String? = null,
                     anonymous: Boolean = false, address: String? = null): JSONObject =
        execute(request(method, path, body?.toString()?.encodeToByteArray(), operation, anonymous,
            address ?: requireConfiguredBase()))

    private fun execute(request: Request): JSONObject = http.newCall(request).execute().use { response ->
        val raw = response.body?.string().orEmpty()
        val data = runCatching { JSONObject(raw) }.getOrDefault(JSONObject())
        if (!response.isSuccessful) {
            if (response.code == 401) {
                token.clear()
                store.set("sync_error", "设备需要重新配对，本机数据和待传操作已保留。")
            }
            throw ApiError(response.code, data, response.header("Retry-After")?.toLongOrNull() ?: 0)
        }
        data
    }

    suspend fun get(path: String): JSONObject = withContext(Dispatchers.IO) { call("GET", path) }

    /** 为另一台设备申请一次性配对码。 */
    suspend fun newPairingCode(): JSONObject = withContext(Dispatchers.IO) { call("POST", "/pairing/codes", JSONObject()) }

    suspend fun fetchSnapshot(id: String, snapshotId: String): JSONObject = withContext(Dispatchers.IO) {
        val suffix = if (snapshotId.isBlank()) "" else "?snapshot_id=${encode(snapshotId)}"
        val snapshot = call("GET", "/items/$id/snapshot$suffix")
        store.set("snapshot:${snapshot.str("id")}", snapshot.toString())
        if (store.record(id)?.str("snapshot_id") == snapshot.str("id")) {
            store.atomicRead {
                store.record(id)?.let {
                    store.local(it.put("paragraphs", snapshot.optJSONArray("paragraphs") ?: JSONArray())
                        .put("snapshot_id_cached", snapshot.str("id")))
                }
            }
        }
        snapshot
    }

    suspend fun downloadAudio(id: String) = withContext(Dispatchers.IO) {
        val file = store.audio(id)
        if (file.isFile) return@withContext file
        val temp = java.io.File.createTempFile(id, ".part", file.parentFile)
        try {
            http.newCall(request("GET", "/attachments/$id/content", null, null, false, requireConfiguredBase())).execute().use { response ->
                check(response.isSuccessful) { "录音下载失败 (HTTP ${response.code})" }
                val body = checkNotNull(response.body)
                body.byteStream().use { input -> temp.outputStream().use { input.copyTo(it) } }
            }
            check(temp.renameTo(file)) { "录音无法保存到本机。" }
            file
        } finally {
            temp.delete()
        }
    }

    suspend fun downloadAttachment(id: String) = withContext(Dispatchers.IO) {
        val file = store.attachment(id)
        if (file.isFile) return@withContext file
        val temp = java.io.File.createTempFile(id, ".part", file.parentFile)
        try {
            http.newCall(request("GET", "/attachments/$id/content", null, null, false, requireConfiguredBase())).execute().use { response ->
                check(response.isSuccessful) { "附件下载失败 (HTTP ${response.code})" }
                val body = checkNotNull(response.body)
                body.byteStream().use { input -> temp.outputStream().use { input.copyTo(it) } }
            }
            check(temp.renameTo(file)) { "附件无法保存到本机。" }
            file
        } finally {
            temp.delete()
        }
    }

    suspend fun downloadThumbnail(id: String) = withContext(Dispatchers.IO) {
        val file = store.thumbnail(id)
        if (file.isFile) return@withContext file
        val temp = java.io.File.createTempFile(id, ".part", file.parentFile)
        try {
            http.newCall(request("GET", "/attachments/$id/thumbnail?max_px=480", null, null, false, requireConfiguredBase())).execute().use { response ->
                check(response.isSuccessful) { "缩略图下载失败 (HTTP ${response.code})" }
                val body = checkNotNull(response.body)
                body.byteStream().use { input -> temp.outputStream().use { input.copyTo(it) } }
            }
            check(temp.renameTo(file)) { "缩略图无法保存到本机。" }
            file
        } finally {
            temp.delete()
        }
    }

    private fun attachments(record: JSONObject): List<JSONObject> {
        val out = mutableListOf<JSONObject>()
        val audioId = record.str("audio_id")
        if (audioId.isNotBlank()) {
            val file = store.audio(audioId)
            if (!file.isFile || file.length() == 0L) {
                throw ApiError(422, json("error" to json("code" to "validation_error",
                    "message" to "本机录音文件不可读。请回听检查或重新收录。", "retryable" to false)))
            }
            out.add(json(
                "id" to audioId, "kind" to "audio", "filename" to "$audioId.m4a",
                "mime_type" to record.str("audio_mime").ifBlank { "audio/mp4" },
                "byte_size" to file.length(), "sha256" to MediaImport.sha256(file),
                "duration_ms" to record.optLong("voice_duration").takeIf { it > 0 }
            ))
        }
        record.objects("attachments").forEach { att ->
            val id = att.str("id")
            if (id.isBlank() || id == audioId) return@forEach
            val file = store.attachmentFile(id)
            if (!file.isFile || file.length() == 0L) {
                throw ApiError(422, json("error" to json("code" to "validation_error",
                    "message" to "本机附件「${att.str("filename")}」不可读，请重新添加。", "retryable" to false)))
            }
            out.add(json(
                "id" to id, "kind" to att.str("kind"), "filename" to att.str("filename"),
                "mime_type" to att.str("mime_type"), "byte_size" to file.length(),
                "sha256" to att.str("sha256").ifBlank { MediaImport.sha256(file) }
            ))
        }
        return out
    }

    private fun upload(id: String) {
        val state = call("GET", "/attachments/$id")
        if (state.str("state") == "ready") return
        RandomAccessFile(store.attachmentFile(id), "r").use { file ->
            var offset = state.optLong("uploaded_bytes")
            var recovered = 0
            require(offset in 0..file.length()) { "服务端附件偏移量无效。" }
            while (offset < file.length()) {
                file.seek(offset)
                val bytes = ByteArray(minOf(1024 * 1024L, file.length() - offset).toInt())
                file.readFully(bytes)
                val result = try {
                    execute(request("PATCH", "/attachments/$id/content", bytes, null, false, requireConfiguredBase(),
                        mapOf("Upload-Offset" to offset.toString(), "Content-Type" to "application/octet-stream")))
                } catch (error: ApiError) {
                    if (recovered >= 2 || error.code !in listOf("offset_mismatch", "checksum_mismatch")) throw error
                    val current = call("GET", "/attachments/$id")
                    val retryOffset = current.optLong("uploaded_bytes")
                    if (retryOffset !in 0..file.length()) throw error
                    offset = retryOffset
                    recovered++
                    continue
                }
                val next = result.optLong("uploaded_bytes")
                check(next > offset && next <= file.length()) { "附件上传未返回有效进度。" }
                offset = next
            }
        }
    }

    private fun targetPath(op: Pending): String = "/items/${op.target}"

    private fun wire(op: Pending): JSONObject? {
        if (op.kind == "item_flag") {
            val current = store.record(op.target)
            val frozen = op.payload.optJSONObject("body")
            val patch = itemFlagPatch(frozen ?: op.payload, current) ?: return null
            // 重试沿用第一次发送的版本和请求内容。
            if (frozen != null) return op.payload.takeIf { frozen.length() == patch.length() }
            return json("method" to "PATCH", "path" to targetPath(op), "body" to patch).also { store.freeze(op, it) }
        }
        if (op.payload.has("method")) return op.payload
        val item = targetPath(op)
        val local = store.record(op.target)
        val body = op.payload.copy()
        val method: String
        val path: String
        val requestBody: JSONObject?
        when (op.kind) {
            "create", "duplicate" -> {
                method = "POST"; path = "/items"; requestBody = Protocol.create(body, attachments(body))
            }
            "record" -> {
                method = "PATCH"; path = item
                if (body.optLong("base_version") == 0L) body.put("base_version", local?.optLong("version") ?: 0)
                requestBody = body
            }
            "reminder" -> {
                val version = body.optLong("base_version").takeIf { it > 0 } ?: (local?.optLong("reminder_version") ?: 0)
                if (body.str("remind_at").isBlank()) {
                    method = "DELETE"; path = "$item/reminder?base_version=$version"; requestBody = null
                } else {
                    method = "PUT"; path = "$item/reminder"
                    requestBody = body.put("base_version", version)
                }
            }
            "task" -> { method = "POST"; path = "$item/task-status"; requestBody = body }
            "candidate_dismiss" -> { method = "POST"; path = "$item/task-candidate/dismiss"; requestBody = body }
            "proposal_select" -> {
                val pid = body.str("_proposal_id").also { body.remove("_proposal_id") }
                method = "POST"; path = "/voice-proposals/$pid/select-target"; requestBody = body
            }
            "proposal_apply" -> {
                val pid = body.str("_proposal_id").also { body.remove("_proposal_id") }
                method = "POST"; path = "/voice-proposals/$pid/apply"; requestBody = body
            }
            "proposal_reject" -> {
                val pid = body.str("_proposal_id").also { body.remove("_proposal_id") }
                method = "POST"; path = "/voice-proposals/$pid/reject"; requestBody = body
            }
            "manual" -> { method = "PUT"; path = "$item/manual-content"; requestBody = body }
            else -> error("无法识别的待传操作")
        }
        return json("method" to method, "path" to path, "body" to requestBody).also { store.freeze(op, it) }
    }

    fun queue(method: String, path: String, body: JSONObject?, target: String, kind: String, local: JSONObject? = null): String =
        store.action(kind, target, json("method" to method, "path" to path, "body" to body), local)

    /** 返回 false 表示没有发给服务器，本机直接作废了这一项。 */
    private fun push(op: Pending): Boolean {
        val wire = wire(op)
        if (wire == null) {
            store.acknowledge(op)
            return false
        }
        if (op.kind == "reminder" && wire.str("method") == "DELETE" &&
            wire.str("path").endsWith("base_version=0")) {
            store.acknowledge(op)
            return false
        }
        val submitted = wire.optJSONObject("body")
        if (containsNullCharacter(submitted)) {
            throw ApiError(422, json("error" to json(
                "code" to "unsupported_null_character",
                "message" to "这项内容包含无法上传的空字符（U+0000）。已保留本机原文，请修正同步稿。",
                "retryable" to false
            )))
        }
        val result = call(wire.str("method"), wire.str("path"), submitted, op.id)
        val item = when {
            result.optJSONObject("item") != null -> result.optJSONObject("item")
            result.has("raw_text") -> result
            else -> null
        }
        val queuedAttachments = wire.optJSONObject("body")?.objects("attachments").orEmpty()
        if (queuedAttachments.isNotEmpty() && (op.kind == "message" || result.str("result") in listOf("created", "exists"))) {
            queuedAttachments.forEach { att ->
                val attId = att.str("id")
                if (attId.isNotBlank()) upload(attId)
            }
        }
        if (op.kind == "message" || op.kind == "skill" || op.kind == "message_retry") {
            (listOfNotNull(result.optJSONObject("message"), result.optJSONObject("reply")) +
                listOf(result).filter { it.has("role") }).forEach {
                store.set("message:${op.target}:${it.str("id")}", it.toString())
            }
        }
        if (op.kind == "question") store.set("question:${result.str("id")}", result.toString())
        if (op.kind == "memory" && result.str("id").isNotBlank()) {
            val id = result.str("id")
            val data = if (result.str("status") == "draft" && result.objects("previews").isEmpty()) {
                runCatching { call("GET", "/knowledge/drafts/$id") }.getOrDefault(result)
            } else result
            store.set("knowledge_draft:$id", data.toString())
        }
        if (op.kind == "review" && result.str("id").isNotBlank()) store.set("review_action:${result.str("id")}", result.toString())
        if (op.kind == "reminder" && result.str("item_id").isNotBlank()) {
            val version = wire.optJSONObject("body")?.optLong("base_version")
                ?: wire.str("path").substringAfter("base_version=", "0").toLongOrNull() ?: 0L
            store.acknowledgeReminder(op, result, version)
            return true
        }
        if (op.kind == "delivery" && result.str("item_id").isNotBlank()) {
            store.atomicRead {
                val id = result.str("item_id")
                val current = store.record(id)
                if (current != null && store.activePending().none { it.target == id && it.kind in listOf("reminder", "task") }) {
                    store.local(Protocol.applyReminder(current.copy(), result))
                }
            }
        }
        if (op.kind in listOf("proposal_select", "proposal_apply", "proposal_reject")) {
            val prop = result.optJSONObject("proposal") ?: result
            val target = result.optJSONObject("target")?.let(Protocol::item)
            store.applyVoiceProposalResponse(op, prop, target)
            return true
        }
        val normalized = item?.let(Protocol::item)
        val input = submitted?.str("text").orEmpty()
        if (normalized != null && op.kind == "create" && result.str("result") == "created" &&
            input.isNotEmpty() && input != normalized.str("original_text")) {
            normalized.put("local_original_text", input)
            normalized.put("input_warning", "服务器返回的原文与发送内容不同，本机保留了原始输入。")
        }
        val sentVersion = if (op.kind == "record") submitted?.optLong("base_version") ?: 0L else 0L
        val patchedFields = if (op.kind == "record" && submitted != null) {
            submitted.keys().asSequence().filter { it != "base_version" }.toSet()
        } else emptySet()
        store.acknowledge(op, normalized, result.str("merged_from"), sentVersion, patchedFields)
        return true
    }

    suspend fun sync(manual: Boolean = false): Boolean = gate.withLock {
        withContext(Dispatchers.IO) {
            if (!paired) return@withContext true
            if (needsServerRecovery) {
                store.set("sync_error", RECOVERY_REQUIRED_MESSAGE)
                return@withContext false
            }
            if (token.baseUrl().isBlank() || token.serverId().isBlank() || token.deviceId().isBlank()) {
                token.writeMetadata(configuredBase(), configuredServerId(), configuredDeviceId())
            }
            try {
                var retry = false
                val until = store.get("retry_at").toLongOrNull() ?: 0L
                if (until > System.currentTimeMillis()) return@withContext false
                val blocked = hashSetOf<String>()
                store.pending().map { it.id }.forEach { operationId ->
                    // An earlier acknowledgement can rebase a queued reminder in this batch.
                    // Read eligibility together so resolution cannot unblock a discarded edit.
                    val (op, existingConflict) = store.atomicRead {
                        val current = store.pending().firstOrNull { it.id == operationId } ?: return@atomicRead null
                        current to store.conflict(current.target)
                    } ?: return@forEach
                    val terminal = op.kind in listOf("task", "delete")
                    val blockedByConflict = existingConflict != null && op.kind != "item_flag" &&
                        !(existingConflict.str("conflict_kind") == "reminder" && op.kind == "delivery")
                    if (!terminal && (op.target in blocked || blockedByConflict)) return@forEach
                    val failureMode = store.get("pending_error:${op.id}")
                    if (failureMode in listOf("idempotency_key_reused", "validation_error", "unsupported_null_character") ||
                        (!manual && failureMode == "needs_action")) {
                        if (!terminal) blocked.add(op.target)
                        return@forEach
                    }
                    try {
                        if (push(op)) store.confirmed.tryEmit(op.id)
                        if (failureMode.isNotBlank()) store.set("pending_error:${op.id}", "")
                    } catch (failure: ApiError) {
                        if (failure.status == 401) throw failure
                        if (failure.code == "item_deleted") {
                            store.discardTarget(op.target)
                            blocked.add(op.target)
                        } else if (op.kind in listOf("proposal_select", "proposal_apply", "proposal_reject") &&
                            failure.code in listOf("version_conflict", "invalid_state", "time_passed")) {
                            val pid = wire(op)?.str("path")
                                ?.substringAfter("/voice-proposals/", "")
                                ?.substringBefore("/")
                                .orEmpty()
                            val refreshedProposal = failure.details.optJSONObject("proposal")
                            val refreshedTarget = failure.details.optJSONObject("current")?.let(Protocol::item)
                            store.applyVoiceProposalConflict(op, pid, refreshedProposal, refreshedTarget, failure.message.orEmpty())
                        } else if (failure.code == "stale_plan") {
                            store.acknowledge(op)
                        } else if (op.kind in listOf("reminder", "task") &&
                            (failure.code in listOf("version_conflict", "invalid_state") ||
                                (op.kind == "reminder" && failure.status == 404))) {
                            val current = failure.details.optJSONObject("current")
                            val fetched = runCatching { Protocol.item(call("GET", "/items/${op.target}")) }.getOrNull()
                            if (fetched != null && fetched.str("deleted_at").isNotEmpty()) {
                                store.discardTarget(op.target)
                                blocked.add(op.target)
                                return@forEach
                            }
                            val local = store.record(op.target)
                            val remoteRecord = fetched ?: if (current != null && local != null) {
                                Protocol.applyReminder(local.copy(), current)
                            } else null
                            if (remoteRecord != null) {
                                val draftAction = when {
                                    op.kind == "task" -> local?.str("reminder_state").orEmpty()
                                    local?.str("reminder_state") == "scheduled" -> "rescheduled"
                                    else -> "unscheduled"
                                }
                                val redundant = op.kind == "reminder" && draftAction == "unscheduled" &&
                                    remoteRecord.str("reminder_state") == "unscheduled"
                                val draft = if (redundant || local == null) null else json(
                                    "conflict_kind" to "reminder",
                                    "draft_action" to draftAction,
                                    "draft_reminder_state" to local.str("reminder_state"),
                                    "draft_remind_at" to local.str("remind_at"),
                                    "draft_timezone" to local.str("timezone"),
                                    "message" to failure.message.orEmpty()
                                )
                                store.applyReminderConflict(op.target, remoteRecord, draft)
                                blocked.add(op.target)
                                return@forEach
                            }
                            store.failure(op, failure.message.orEmpty())
                            blocked.add(op.target)
                            retry = true
                        } else {
                            val current = failure.details.optJSONObject("current")
                            val conflict = if (failure.code == "version_conflict") when {
                                current?.has("raw_text") == true -> Protocol.item(current)
                                op.kind == "reminder" && current != null -> store.record(op.target)?.copy()?.let { local ->
                                    Protocol.reminderFields(local, current).put("reminder_state",
                                        when (current.str("status")) {
                                            "completed" -> "completed"
                                            "cancelled" -> "unscheduled"
                                            else -> "scheduled"
                                        })
                                }
                                else -> null
                            } else null
                            val memoryPath = op.payload.str("path")
                            if (op.kind == "memory" && failure.status == 409 && memoryPath.endsWith("/confirm")) {
                                store.acknowledge(op)
                                val refreshed = call("GET", "/knowledge/drafts/${op.target}")
                                store.set("knowledge_draft:${op.target}", refreshed.toString())
                                store.set("memory_warning:${op.target}", "目标已变动，请重新核对预览。")
                                return@forEach
                            }
                            val fields = failure.details.objects("fields").joinToString("；") {
                                "${it.str("field")}：${it.str("message")}"
                            }
                            val explanation = listOf(failure.message.orEmpty(), fields).filter(String::isNotBlank).joinToString(" ")
                            store.failure(op, explanation, conflict)
                            if (!failure.retryable) store.set("pending_error:${op.id}",
                                when {
                                    failure.code in listOf("unsupported_null_character", "idempotency_key_reused") -> failure.code
                                    failure.status == 422 -> "validation_error"
                                    else -> "needs_action"
                                })
                            blocked.add(op.target)
                            retry = retry || failure.retryable
                            if (failure.retryAfter > 0) {
                                store.set("retry_at", (System.currentTimeMillis() + failure.retryAfter * 1000).toString())
                                throw failure
                            }
                        }
                    } catch (failure: java.io.IOException) {
                        store.failure(op, "连接中断，本机副本已保留。")
                        throw failure
                    }
                }
                var reset = false
                while (true) {
                    val cursor = store.get("cursor")
                    val page = try {
                        call("GET", "/sync/changes?cursor=${encode(cursor)}&limit=200&wait_seconds=0")
                    } catch (failure: ApiError) {
                        if (failure.code != "cursor_expired" || reset) throw failure
                        store.resetCursor()
                        reset = true
                        continue
                    }
                    store.pull(page.objects("changes"), page.str("next_cursor"))
                    if (!page.optBoolean("has_more") || page.str("next_cursor") == cursor) break
                }
                store.set("last_sync", now())
                val capabilityWarnings = buildList {
                    optional({
                        reportDevice()
                        val mine = call("GET", "/devices").objects("devices").firstOrNull { it.optBoolean("is_current") }
                        if (mine != null) store.set("device", mine.toString())
                    })?.let { add("设备状态：$it") }
                    optional({ store.set("capabilities", call("GET", "/capabilities").toString()) })
                        ?.let { add("能力列表：$it") }
                    optional({
                        val review = call("GET", "/review/today?timezone=${encode(ZoneId.systemDefault().id)}")
                        store.set("review", review.toString())
                    })?.let { add("回顾：$it") }
                }
                store.set("feature_error", capabilityWarnings.joinToString("；"))
                store.set("sync_error", if (store.pending().any { it.error.isNotBlank() }) "部分操作未同步，请查看待传队列。" else "")
                !retry
            } catch (failure: Exception) {
                if (failure is kotlinx.coroutines.CancellationException) throw failure
                store.set("sync_error", when (failure) {
                    is ApiError -> failure.message.orEmpty()
                    else -> "连接中断，本机副本已保留。"
                })
                !paired
            } finally {
                runCatching { Reminders.refresh(context) }
            }
        }
    }

    private inline fun optional(block: () -> Unit): String? = try {
        block()
        null
    } catch (error: ApiError) {
        if (error.status == 401) throw error
        error.message ?: "暂不可用"
    } catch (_: java.io.IOException) {
        "连接中断"
    }

    private fun reportDevice() {
        val state = if (Reminders.canNotify(context)) "granted" else "denied"
        val timezone = ZoneId.systemDefault().id
        val signature = "$state/$timezone"
        if (store.get("permission_report") == signature) return
        val response = call("PATCH", "/devices/me", json(
            "notification_permission" to state, "timezone" to timezone, "app_version" to BuildConfig.VERSION_NAME
        ), uuid())
        store.set("device", response.toString())
        store.set("permission_report", signature)
    }

    companion object {
        const val RECOVERY_REQUIRED_MESSAGE = "未能恢复自定义服务器地址或设备配对信息。请确认原服务器地址后恢复或重新配对，本机记录和待传队列已保留。"
        private val gate = Mutex()
        private val http = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .connectTimeout(8, TimeUnit.SECONDS).readTimeout(20, TimeUnit.SECONDS).build()

        fun encode(value: String): String = URLEncoder.encode(value, Charsets.UTF_8.name())
    }
}

internal const val MAX_SYNC_ROUNDS = 5

/**
 * 同步途中若有新操作入队，立刻补跑下一轮，避免被 KEEP 策略丢弃后等下一次定时触发。
 * 每轮前先记录当前待传 id；已存在的受阻、冲突或待处理操作不会触发额外轮次。
 */
internal suspend fun runSyncUntilSettled(
    pendingIds: () -> Set<String>,
    syncOnce: suspend () -> Boolean,
    isStopped: () -> Boolean = { false },
    maxRounds: Int = MAX_SYNC_ROUNDS
): Boolean {
    for (round in 1..maxRounds) {
        coroutineContext.ensureActive()
        if (isStopped()) return true
        val before = pendingIds()
        if (!syncOnce()) return false
        coroutineContext.ensureActive()
        if (isStopped() || round == maxRounds) return true
        val after = pendingIds()
        if (after.none { it !in before }) return true
    }
    return true
}

class SyncWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val network = Network(applicationContext)
        val retryAt = network.store.get("retry_at").toLongOrNull() ?: 0
        if (retryAt > System.currentTimeMillis()) return Result.retry()
        if (network.needsServerRecovery) {
            network.sync()
            return Result.success()
        }
        val synced = runSyncUntilSettled(
            pendingIds = { network.store.pending().mapTo(hashSetOf()) { it.id } },
            syncOnce = { network.sync() },
            isStopped = { isStopped }
        )
        return if (synced) Result.success() else Result.retry()
    }

    companion object {
        private val connected = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

        fun enqueue(context: Context) {
            WorkManager.getInstance(context).enqueueUniqueWork("fubiao-sync", ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<SyncWorker>().setConstraints(connected).build())
        }

        fun periodic(context: Context) {
            OldNames.cancelWork(context)
            WorkManager.getInstance(context).enqueueUniquePeriodicWork("fubiao-refresh", ExistingPeriodicWorkPolicy.KEEP,
                PeriodicWorkRequestBuilder<SyncWorker>(15, TimeUnit.MINUTES).setConstraints(connected).build())
        }
    }
}
