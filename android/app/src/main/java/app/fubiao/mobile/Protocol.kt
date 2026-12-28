package app.fubiao.mobile

import android.content.Context
import android.os.Build
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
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
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.URI
import java.net.URLEncoder
import java.time.ZoneId
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

private val DEFAULT_BASE_URL: String get() = if (BuildConfig.DEBUG) "http://10.0.2.2:18741" else ""
private val LAST_WRITE_WINS_FIELDS = setOf("bookmarked", "read_paragraph_id", "read")
private val BEARER_TOKEN_PATTERN = Regex("""(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+""")
private val DEVICE_TOKEN_PATTERN = Regex("""\bshy_[A-Za-z0-9._~+/=-]+""")
private val EMAIL_PATTERN = Regex("""[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}""")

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

enum class LoginMethod(val wire: String) {
    Pairing("pairing"),
    Email("email");

    companion object {
        fun from(value: String?): LoginMethod = when (value?.trim()?.lowercase()) {
            "email" -> Email
            else -> Pairing
        }
    }
}

data class ServerHealth(
    val serverId: String,
    val loginMethod: LoginMethod,
    val version: String,
    val contractVersion: String,
    val raw: JSONObject,
)

data class EmailCodeResult(
    val status: String,
    val expiresInSeconds: Int,
)

data class EmailVerifyResult(
    val code: String,
    val expiresAt: String,
    val pairingUri: String,
    val accountId: String,
)

data class AccountAmounts(
    val dailyModelCalls: Int,
    val dailySocialCalls: Int,
    val monthlyTranscribeMinutes: Int,
    val storageBytes: Long,
)

data class AccountInfo(
    val accountId: String,
    val email: String?,
    val plan: String,
    val limits: AccountAmounts,
    val used: AccountAmounts,
    val dailyResetsAt: String,
    val monthlyResetsAt: String,
    val monthlyAllowanceUsedUp: Boolean,
    val servicePaused: Boolean,
    val raw: JSONObject,
)

class ApiError(val status: Int, val body: JSONObject, val retryAfter: Long = 0) : Exception(
    Protocol.describeError(
        body.optJSONObject("error")?.str("code").orEmpty(),
        Protocol.redactSensitive(body.optJSONObject("error")?.str("message").orEmpty()),
        status,
    )
) {
    private val error = body.optJSONObject("error")
    val code = error?.str("code").orEmpty()
    val retryable = if (Protocol.isNonAutoRetryError(code)) false
        else error?.optBoolean("retryable") ?: (status >= 500 || status == 429)
    val details = error?.optJSONObject("details") ?: JSONObject()
}

object Protocol {
    val QUOTA_ERROR_CODES = setOf(
        "ai_budget_exceeded",
        "provider_budget_exceeded",
        "transcription_budget_exceeded",
        "service_paused",
    )

    val NON_AUTO_RETRY_ERROR_CODES = QUOTA_ERROR_CODES + setOf(
        "login_failed",
        "client_upgrade_required",
        "storage_full",
        "output_truncated",
    )

    fun isQuotaError(code: String): Boolean = code in QUOTA_ERROR_CODES

    fun isNonAutoRetryError(code: String): Boolean = code in NON_AUTO_RETRY_ERROR_CODES

    fun describeError(code: String, serverMessage: String = "", status: Int = 0): String {
        val cleaned = redactSensitive(serverMessage.trim())
        if (cleaned.isNotBlank()) return cleaned
        return when (code) {
            "login_failed" -> "验证码无效或已过期，请重新获取。"
            "client_upgrade_required" -> "请先更新应用再登录。"
            "storage_full" -> "附件空间已用完，原件还在本机。清空回收站或删除不需要的附件后可以继续上传。"
            "output_truncated" -> "内容超过模型单次输出上限，原文已保留，可以稍后手动重试。"
            "ai_budget_exceeded" -> "智能处理额度已用完，收录、搜索和提醒照常，额度恢复后可以手动重试。"
            "provider_budget_exceeded" -> "链接解析额度已用完，收录、搜索和提醒照常，明天可以手动重试或补充正文。"
            "transcription_budget_exceeded" -> "本月语音转写时长已用完，录音已保留，下月恢复后可以手动重试。"
            "service_paused" -> "服务本月暂停智能处理，收录、搜索和提醒照常，下月恢复后可以手动重试。"
            else -> if (status > 0) "服务端返回 HTTP $status" else "请求失败，请稍后再试。"
        }
    }

    /** 清除日志与错误消息中绝不应出现的邮箱、验证码、邀请码和令牌。 */
    fun redactSensitive(text: String, vararg secrets: String?): String {
        if (text.isEmpty()) return ""
        var out = text
        for (secret in secrets) {
            val s = secret?.trim().orEmpty()
            if (s.length >= 4) out = out.replace(s, "[已隐去]", ignoreCase = true)
        }
        out = BEARER_TOKEN_PATTERN.replace(out, "Bearer [已隐去]")
        out = DEVICE_TOKEN_PATTERN.replace(out, "[已隐去]")
        out = EMAIL_PATTERN.replace(out, "[已隐去]")
        return out
    }

    /** 将服务器根地址规范化为隐私政策网页地址 `<base_url>/privacy`；空或非法返回 null。 */
    fun privacyPolicyUrl(baseUrl: String): String? {
        val cleaned = baseUrl.trim().trimEnd('/')
        if (cleaned.isEmpty()) return null
        val uri = runCatching { URI(cleaned) }.getOrNull() ?: return null
        val host = uri.host?.lowercase().orEmpty()
        val loopback = host in listOf("localhost", "127.0.0.1", "10.0.2.2")
        if (host.isEmpty() || uri.userInfo != null || uri.rawQuery != null || uri.rawFragment != null) return null
        if (!uri.path.isNullOrEmpty()) return null
        if (uri.scheme != "https" && !(uri.scheme == "http" && loopback)) return null
        return "$cleaned/privacy"
    }

    fun parseHealth(value: JSONObject): ServerHealth = ServerHealth(
        serverId = value.str("server_id"),
        loginMethod = LoginMethod.from(value.str("login_method")),
        version = value.str("version"),
        contractVersion = value.str("contract_version"),
        raw = value.copy(),
    )

    fun parseEmailCode(value: JSONObject): EmailCodeResult = EmailCodeResult(
        status = value.str("status").ifBlank { "accepted" },
        expiresInSeconds = value.optInt("expires_in", 600),
    )

    fun parseEmailVerify(value: JSONObject): EmailVerifyResult {
        val code = value.str("code").trim()
        val rawAccountId = value.str("account_id").trim()
        check(code.isNotBlank()) { "服务端没有返回有效的配对码。" }
        check(rawAccountId.isNotBlank()) { "服务端没有返回有效的账号标识。" }
        return EmailVerifyResult(
            code = code,
            expiresAt = value.str("expires_at"),
            pairingUri = value.str("pairing_uri"),
            accountId = AccountSpace.normalizeAccountId(rawAccountId),
        )
    }

    fun parseAccount(value: JSONObject): AccountInfo {
        val rawAccountId = value.str("account_id").trim()
        check(rawAccountId.isNotBlank()) { "服务端没有返回有效的账号标识。" }
        fun amounts(obj: JSONObject?) = AccountAmounts(
            dailyModelCalls = obj?.optInt("daily_model_calls", 0) ?: 0,
            dailySocialCalls = obj?.optInt("daily_social_calls", 0) ?: 0,
            monthlyTranscribeMinutes = obj?.optInt("monthly_transcribe_minutes", 0) ?: 0,
            storageBytes = obj?.optLong("storage_bytes", 0L) ?: 0L,
        )
        return AccountInfo(
            accountId = AccountSpace.normalizeAccountId(rawAccountId),
            email = value.str("email").ifBlank { null },
            plan = value.str("plan"),
            limits = amounts(value.optJSONObject("limits")),
            used = amounts(value.optJSONObject("used")),
            dailyResetsAt = value.str("daily_resets_at"),
            monthlyResetsAt = value.str("monthly_resets_at"),
            monthlyAllowanceUsedUp = value.optBoolean("monthly_allowance_used_up", false),
            servicePaused = value.optBoolean("service_paused", false),
            raw = value.copy(),
        )
    }

    fun emailCodeBody(email: String, inviteCode: String? = null): JSONObject = json(
        "email" to email.trim(),
    ).apply {
        val invite = inviteCode?.trim().orEmpty()
        if (invite.isNotEmpty()) put("invite_code", invite)
    }

    fun emailVerifyBody(email: String, code: String, inviteCode: String? = null): JSONObject = json(
        "email" to email.trim(),
        "code" to code.trim(),
    ).apply {
        val invite = inviteCode?.trim().orEmpty()
        if (invite.isNotEmpty()) put("invite_code", invite)
    }

    /**
     * 认领配对码请求体。
     * 多用户服务带 `account_isolation: true`；单人服务与旧服务端绝不发送该字段。
     */
    fun claimBody(
        code: String,
        deviceId: String,
        deviceName: String,
        appVersion: String,
        timezone: String,
        accountIsolation: Boolean,
    ): JSONObject = json(
        "code" to code.trim(),
        "device_id" to deviceId,
        "device_name" to deviceName,
        "platform" to "android",
        "app_version" to appVersion,
        "timezone" to timezone,
    ).apply {
        if (accountIsolation) put("account_isolation", true)
    }

    fun item(value: JSONObject): JSONObject {
        val src = value.optJSONObject("source") ?: JSONObject()
        val processing = value.optJSONObject("processing") ?: JSONObject()
        val processingError = processing.optJSONObject("error")
        val processingErrorCode = processingError?.str("code").orEmpty()
        val processingErrorMsg = processingError?.str("message").orEmpty().ifBlank {
            if (processingErrorCode.isNotBlank()) describeError(processingErrorCode) else ""
        }
        val analysis = value.optJSONObject("analysis") ?: JSONObject()
        val extract = value.optJSONObject("extraction") ?: JSONObject()
        val extractErrorCode = extract.str("error_code")
        val transcript = value.optJSONObject("transcription") ?: JSONObject()
        val transcriptError = transcript.optJSONObject("error")
        val transcriptErrorCode = transcriptError?.str("code").orEmpty()
        val transcriptErrorMsg = transcriptError?.str("message").orEmpty().ifBlank {
            if (transcriptErrorCode.isNotBlank()) describeError(transcriptErrorCode) else ""
        }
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
            put("transcript_error", transcriptErrorMsg)
            put("transcript_error_code", transcriptErrorCode)
            put("processing_state", processing.str("state"))
            put("processing_error", processingErrorMsg)
            put("processing_error_code", processingErrorCode)
            put("processing_retryable", if (isNonAutoRetryError(processingErrorCode)) false
                else processingError?.optBoolean("retryable", false) ?: false)
            put("extraction_state", extract.str("state"))
            put("extraction_message", extract.str("message"))
            put("extraction_error_code", extractErrorCode)
            put("extraction_error", if (extract.str("state") == "failed") {
                extract.str("message").ifBlank {
                    if (extractErrorCode.isNotBlank()) describeError(extractErrorCode) else ""
                }
            } else "")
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

internal interface NetworkRuntime {
    fun dataFor(space: AccountSpace): SpaceData
    fun vaultFor(space: AccountSpace): TokenVault
    fun activeSpace(): AccountSpace
    fun isSpaceActive(space: AccountSpace): Boolean = activeSpace() == space
    fun isSpaceDeleted(space: AccountSpace): Boolean = false
    fun activateSpace(space: AccountSpace)
    fun refreshReminders(space: AccountSpace)
    fun canNotify(): Boolean
    fun deviceName(): String
    fun appVersion(): String
    fun timezone(): String
}

private class AndroidNetworkRuntime(context: Context) : NetworkRuntime {
    private val appContext = context.applicationContext ?: context

    override fun dataFor(space: AccountSpace): SpaceData = Store.of(appContext, space).asSpaceData()
    override fun vaultFor(space: AccountSpace): TokenVault = AndroidTokenVault(appContext, space)
    override fun activeSpace(): AccountSpace = Store.activeSpaceResolver(appContext)
    override fun isSpaceDeleted(space: AccountSpace): Boolean = Network.deletedSpaces.contains(space.spaceId)

    override fun activateSpace(space: AccountSpace) {
        val activator = Network.spaceActivator
        if (activator != null) activator(appContext, space)
        else ActiveSpacePointer.of(appContext).write(space)
    }

    override fun refreshReminders(space: AccountSpace) {
        if (isSpaceActive(space)) Reminders.refresh(appContext)
    }

    override fun canNotify(): Boolean = Reminders.canNotify(appContext)
    override fun deviceName(): String = Build.MODEL.orEmpty().ifBlank { "Android" }
    override fun appVersion(): String = BuildConfig.VERSION_NAME.ifBlank { "1.0.0" }
    override fun timezone(): String = ZoneId.systemDefault().id
}

class Network internal constructor(
    val space: AccountSpace,
    internal val data: SpaceData,
    private val vault: TokenVault,
    private val runtime: NetworkRuntime,
    private val androidStore: Store? = null,
    private val client: OkHttpClient = http,
) {
    constructor(context: Context) : this(context, Store.activeSpaceResolver(context))

    private constructor(context: Context, resolvedSpace: AccountSpace) : this(
        space = resolvedSpace,
        data = Store.of(context, resolvedSpace).asSpaceData(),
        vault = AndroidTokenVault(context, resolvedSpace),
        runtime = AndroidNetworkRuntime(context),
        androidStore = Store.of(context, resolvedSpace),
    )

    val store: Store
        get() = checkNotNull(androidStore) { "当前网络实例未绑定 Android Store。" }

    val base: String get() = configuredBase().ifBlank { DEFAULT_BASE_URL }
    val paired: Boolean get() = vault.readToken().isNotEmpty()
    /** 配过对就算，登录失效后仍为 true；只有从未连接过服务器时才是 false。 */
    val everPaired: Boolean get() = paired || configuredServerId().isNotBlank()
    val needsServerRecovery: Boolean
        get() = paired && (configuredBase().isBlank() || configuredServerId().isBlank() || configuredDeviceId().isBlank())

    fun configuredBase(): String = configuredBase(data, vault)
    fun configuredServerId(): String = configuredServerId(data, vault)
    fun configuredDeviceId(): String = configuredDeviceId(data, vault)
    fun configuredAccountId(): String = configuredAccountId(data, vault)

    private fun configuredBase(targetData: SpaceData, targetVault: TokenVault): String {
        val stored = targetData.get("base_url")
        if (stored.isNotBlank()) return stored
        val backup = targetVault.baseUrl()
        if (backup.isNotBlank()) {
            targetData.set("base_url", backup)
            return backup
        }
        return ""
    }

    private fun configuredServerId(targetData: SpaceData, targetVault: TokenVault): String {
        val stored = targetData.get("server_id")
        if (stored.isNotBlank()) return stored
        val backup = targetVault.serverId()
        if (backup.isNotBlank()) {
            targetData.set("server_id", backup)
            return backup
        }
        return ""
    }

    private fun configuredDeviceId(targetData: SpaceData, targetVault: TokenVault): String {
        val stored = targetData.get("device_id")
        if (stored.isNotBlank()) return stored
        val backup = targetVault.deviceId()
        if (backup.isNotBlank()) {
            targetData.set("device_id", backup)
            return backup
        }
        return ""
    }

    private fun configuredAccountId(targetData: SpaceData, targetVault: TokenVault): String {
        val stored = targetData.get("account_id").trim().lowercase()
        if (stored.isNotBlank()) return stored
        val backup = targetVault.accountId().trim().lowercase()
        if (backup.isNotBlank()) {
            targetData.set("account_id", backup)
            return backup
        }
        return ""
    }

    private fun requireConfiguredBase(): String {
        val configured = configuredBase()
        if (configured.isBlank()) {
            data.set("sync_error", RECOVERY_REQUIRED_MESSAGE)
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

    /**
     * 核对本空间的账号绑定不变式：
     * - 账号空间只能由绑定到同一 account_id 的令牌访问；
     * - 默认空间绝不能使用带 account_id 的多用户令牌同步。
     */
    private fun verifySpaceBinding() {
        check(!runtime.isSpaceDeleted(space)) { "该空间已被删除，已停止同步。" }
        val vaultAccount = vault.accountId().trim().lowercase()
        val storeAccount = data.get("account_id").trim().lowercase()
        when (space) {
            AccountSpace.Default -> {
                check(vaultAccount.isBlank() && storeAccount.isBlank()) {
                    "默认空间不能使用多用户账号令牌同步。"
                }
            }
            is AccountSpace.Account -> {
                val expected = space.accountId
                if (vaultAccount.isNotBlank()) {
                    check(vaultAccount == expected) { "当前空间的账号标识与凭据不一致，已停止同步。" }
                }
                if (storeAccount.isNotBlank()) {
                    check(storeAccount == expected) { "当前空间的账号标识不一致，已停止同步。" }
                }
                if (vault.readToken().isNotEmpty()) {
                    check(vaultAccount == expected || storeAccount == expected) {
                        "当前空间缺少有效的账号绑定信息，已停止同步。"
                    }
                }
            }
        }
    }

    /** 读取服务端健康状态及登录方式（缺失 login_method 时按 pairing 处理）。 */
    suspend fun fetchHealth(address: String): ServerHealth = withContext(Dispatchers.IO) {
        val normalized = validateBase(address)
        Protocol.parseHealth(call("GET", "/health", anonymous = true, address = normalized))
    }

    /** 邮箱登录第一步：请求发送 6 位验证码。错误信息与日志中绝不回显邮箱和邀请码。 */
    suspend fun requestEmailCode(
        address: String,
        email: String,
        inviteCode: String? = null,
    ): EmailCodeResult = withContext(Dispatchers.IO) {
        val normalized = validateBase(address)
        val cleanEmail = email.trim()
        require(cleanEmail.isNotBlank()) { "请输入邮箱地址。" }
        try {
            val response = call(
                "POST",
                "/auth/email/code",
                Protocol.emailCodeBody(cleanEmail, inviteCode),
                anonymous = true,
                address = normalized,
            )
            Protocol.parseEmailCode(response)
        } catch (error: ApiError) {
            throw redactedApiError(error, cleanEmail, inviteCode)
        } catch (error: Exception) {
            throw redactedException(error, cleanEmail, inviteCode)
        }
    }

    /** 邮箱登录第二步：校验验证码，换取一次性配对码与 account_id。 */
    suspend fun verifyEmailCode(
        address: String,
        email: String,
        code: String,
        inviteCode: String? = null,
    ): EmailVerifyResult = withContext(Dispatchers.IO) {
        val normalized = validateBase(address)
        val cleanEmail = email.trim()
        val cleanCode = code.trim()
        require(cleanEmail.isNotBlank()) { "请输入邮箱地址。" }
        require(cleanCode.isNotBlank()) { "请输入验证码。" }
        try {
            val response = call(
                "POST",
                "/auth/email/verify",
                Protocol.emailVerifyBody(cleanEmail, cleanCode, inviteCode),
                anonymous = true,
                address = normalized,
            )
            Protocol.parseEmailVerify(response)
        } catch (error: ApiError) {
            throw redactedApiError(error, cleanEmail, cleanCode, inviteCode)
        } catch (error: Exception) {
            throw redactedException(error, cleanEmail, cleanCode, inviteCode)
        }
    }

    /**
     * 邮箱登录第三步：用验证接口返回的配对码认领设备令牌，核对返回的 account_id 一致后才写入并进入该账号空间。
     * 核对不一致时不写入任何数据、不切换空间。
     */
    suspend fun claimEmailLogin(address: String, verify: EmailVerifyResult): AccountSpace.Account =
        authGate.withLock {
            withContext(Dispatchers.IO) {
                val normalized = validateBase(address)
                val expectedAccountId = AccountSpace.normalizeAccountId(verify.accountId)
                val targetSpace = AccountSpace.Account(expectedAccountId)
                try {
                    val health = Protocol.parseHealth(call("GET", "/health", anonymous = true, address = normalized))
                    val targetData = runtime.dataFor(targetSpace)
                    val targetVault = runtime.vaultFor(targetSpace)
                    val previousServer = configuredServerId(targetData, targetVault)
                    require(previousServer.isBlank() || previousServer == health.serverId) {
                        "该账号空间已绑定另一台服务器，不能覆盖写入。"
                    }
                    val existingAccount = configuredAccountId(targetData, targetVault)
                    require(existingAccount.isBlank() || existingAccount == expectedAccountId) {
                        "该账号空间已绑定其他账号，不能覆盖写入。"
                    }
                    // 认领成功并核对一致之前，不向目标空间写入任何元数据或凭据。
                    val deviceId = configuredDeviceId(targetData, targetVault).ifBlank { uuid() }
                    val result = call(
                        "POST",
                        "/pairing/claim",
                        Protocol.claimBody(
                            code = verify.code,
                            deviceId = deviceId,
                            deviceName = runtime.deviceName(),
                            appVersion = runtime.appVersion(),
                            timezone = runtime.timezone(),
                            accountIsolation = true,
                        ),
                        anonymous = true,
                        address = normalized,
                    )
                    val credential = result.str("token")
                    check(credential.isNotBlank()) { "服务端没有返回设备令牌。" }
                    val claimedAccountRaw = result.str("account_id").trim()
                    val claimedAccountId = if (claimedAccountRaw.isBlank()) ""
                    else runCatching { AccountSpace.normalizeAccountId(claimedAccountRaw) }.getOrDefault("")
                    check(claimedAccountId.isNotBlank() && claimedAccountId == expectedAccountId) {
                        "服务器返回的账号信息与验证结果不一致，未写入任何数据。"
                    }
                    val resolvedServer = result.str("server_id").ifBlank { health.serverId }
                    require(previousServer.isBlank() || previousServer == resolvedServer) {
                        "该账号空间已绑定另一台服务器，未写入任何数据。"
                    }
                    val deviceObj = result.optJSONObject("device") ?: JSONObject()
                    val resolvedDeviceId = deviceObj.str("id").ifBlank { deviceId }
                    commitSpaceBinding(
                        targetSpace = targetSpace,
                        targetData = targetData,
                        targetVault = targetVault,
                        token = credential,
                        baseUrl = normalized,
                        serverId = resolvedServer,
                        deviceId = resolvedDeviceId,
                        accountId = claimedAccountId,
                        deviceJson = deviceObj,
                    )
                    runtime.activateSpace(targetSpace)
                    targetSpace
                } catch (error: ApiError) {
                    throw redactedApiError(error, verify.code)
                } catch (error: Exception) {
                    throw redactedException(error, verify.code)
                }
            }
        }

    /** 邮箱验证码一键登录（验证 + 认领 + 切换空间）。 */
    suspend fun loginWithEmail(
        address: String,
        email: String,
        code: String,
        inviteCode: String? = null,
    ): AccountSpace.Account {
        val verify = verifyEmailCode(address, email, code, inviteCode)
        return try {
            claimEmailLogin(address, verify)
        } catch (error: ApiError) {
            throw redactedApiError(error, email, code, inviteCode, verify.code)
        } catch (error: Exception) {
            throw redactedException(error, email, code, inviteCode, verify.code)
        }
    }

    /**
     * 使用一次性配对码连接服务器（兼容单人服务与多用户服务扫码配对）：
     * - 单人服务（login_method 缺失或 pairing）：绝不发送 account_isolation，写入默认空间，行为与旧版完全一致；
     * - 多用户服务（login_method == email）：发送 account_isolation: true，按返回的 account_id 写入并进入对应账号空间。
     */
    suspend fun pair(address: String, code: String): AccountSpace = authGate.withLock {
        withContext(Dispatchers.IO) {
            val normalized = validateBase(address)
            val cleanCode = code.trim()
            try {
                val health = Protocol.parseHealth(call("GET", "/health", anonymous = true, address = normalized))
                val server = health.serverId
                val multiUser = health.loginMethod == LoginMethod.Email
                val defaultData = runtime.dataFor(AccountSpace.Default)
                val defaultVault = runtime.vaultFor(AccountSpace.Default)
                val deviceId = if (!multiUser) {
                    val previous = configuredServerId(defaultData, defaultVault)
                    require(previous.isBlank() || previous == server) {
                        "此安装已绑定另一台服务器。请使用原服务器地址重新配对。"
                    }
                    configuredDeviceId(defaultData, defaultVault).ifBlank { uuid() }
                } else {
                    uuid()
                }
                val result = call(
                    "POST",
                    "/pairing/claim",
                    Protocol.claimBody(
                        code = cleanCode,
                        deviceId = deviceId,
                        deviceName = runtime.deviceName(),
                        appVersion = runtime.appVersion(),
                        timezone = runtime.timezone(),
                        accountIsolation = multiUser,
                    ),
                    anonymous = true,
                    address = normalized,
                )
                val credential = result.str("token")
                check(credential.isNotBlank()) { "服务端没有返回设备令牌。" }
                val resolvedServer = result.str("server_id").ifBlank { server }
                val claimedAccountRaw = result.str("account_id").trim()
                val targetSpace = if (claimedAccountRaw.isBlank()) AccountSpace.Default
                else AccountSpace.Account(claimedAccountRaw)
                val targetData = runtime.dataFor(targetSpace)
                val targetVault = runtime.vaultFor(targetSpace)
                val previousServer = configuredServerId(targetData, targetVault)
                require(previousServer.isBlank() || previousServer == resolvedServer) {
                    "此安装已绑定另一台服务器。请使用原服务器地址重新配对。"
                }
                if (targetSpace is AccountSpace.Account) {
                    val previousAccount = configuredAccountId(targetData, targetVault)
                    require(previousAccount.isBlank() || previousAccount == targetSpace.accountId) {
                        "该账号空间已绑定其他账号，未写入任何数据。"
                    }
                }
                val deviceObj = result.optJSONObject("device") ?: JSONObject()
                val resolvedDeviceId = deviceObj.str("id").ifBlank { deviceId }
                commitSpaceBinding(
                    targetSpace = targetSpace,
                    targetData = targetData,
                    targetVault = targetVault,
                    token = credential,
                    baseUrl = normalized,
                    serverId = resolvedServer,
                    deviceId = resolvedDeviceId,
                    accountId = targetSpace.accountId.orEmpty(),
                    deviceJson = deviceObj,
                )
                if (runtime.activeSpace() != targetSpace) {
                    runtime.activateSpace(targetSpace)
                }
                targetSpace
            } catch (error: ApiError) {
                throw redactedApiError(error, cleanCode)
            } catch (error: Exception) {
                throw redactedException(error, cleanCode)
            }
        }
    }

    private fun commitSpaceBinding(
        targetSpace: AccountSpace,
        targetData: SpaceData,
        targetVault: TokenVault,
        token: String,
        baseUrl: String,
        serverId: String,
        deviceId: String,
        accountId: String,
        deviceJson: JSONObject,
    ) {
        when (targetSpace) {
            AccountSpace.Default -> require(accountId.isBlank()) { "默认空间不能绑定多用户账号。" }
            is AccountSpace.Account -> require(accountId == targetSpace.accountId) { "空间与账号标识不匹配。" }
        }
        val entries = linkedMapOf(
            "base_url" to baseUrl,
            "server_id" to serverId,
            "device_id" to deviceId,
            "device" to deviceJson.toString(),
            "permission_report" to "",
            "sync_error" to "",
        )
        if (accountId.isNotBlank()) entries["account_id"] = accountId
        targetData.setAll(entries)
        targetVault.write(token, baseUrl, serverId, deviceId, accountId)
    }

    suspend fun recoverServer(address: String) = gateFor(space).withLock {
        withContext(Dispatchers.IO) {
            verifySpaceBinding()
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
            val accountId = space.accountId.orEmpty()
            val entries = linkedMapOf(
                "base_url" to normalized,
                "server_id" to server,
                "device_id" to deviceId,
                "device" to mine.toString(),
                "permission_report" to "",
                "sync_error" to "",
            )
            if (accountId.isNotBlank()) entries["account_id"] = accountId
            data.setAll(entries)
            vault.writeMetadata(normalized, server, deviceId, accountId)
        }
    }

    /** 读取 `/v1/account` 并核对令牌所属账号与当前空间一致，结果缓存在当前空间内。 */
    suspend fun fetchAccount(): AccountInfo = withContext(Dispatchers.IO) {
        fetchAccountBlocking()
    }

    private fun fetchAccountBlocking(): AccountInfo {
        verifySpaceBinding()
        val response = call("GET", "/account")
        val info = Protocol.parseAccount(response)
        when (space) {
            AccountSpace.Default -> {
                vault.clearToken()
                data.set("sync_error", "默认空间不能使用多用户账号令牌同步。")
                throw IllegalStateException("默认空间不能使用多用户账号令牌同步。")
            }
            is AccountSpace.Account -> {
                if (info.accountId != space.accountId) {
                    vault.clearToken()
                    data.set("sync_error", "令牌所属账号与当前空间不一致，已停止同步。")
                    throw IllegalStateException("令牌所属账号与当前空间不一致，已停止同步。")
                }
            }
        }
        if (!runtime.isSpaceDeleted(space)) {
            data.set("account", response.toString())
        }
        return info
    }

    /** 读取当前空间缓存的账号信息（未缓存或解析失败时返回 null）。 */
    fun cachedAccount(): AccountInfo? = runCatching {
        val raw = data.get("account")
        if (raw.isBlank()) null else Protocol.parseAccount(JSONObject(raw))
    }.getOrNull()

    /**
     * 流式下载完整导出 ZIP（`GET /v1/export`）并写入 [destination]，避免大附件 OOM。
     * 校验 HTTP 200 与 ZIP 文件头（`PK`），返回实际写入字节数；所有错误经敏感脱敏。
     */
    suspend fun exportArchive(destination: OutputStream): Long = withContext(Dispatchers.IO) {
        try {
            val exportClient = client.newBuilder()
                .readTimeout(120, TimeUnit.SECONDS)
                .build()
            val req = request("GET", "/export", null, null, false, requireConfiguredBase())
            exportClient.newCall(req).execute().use { response ->
                if (!response.isSuccessful) {
                    val raw = response.body?.string().orEmpty()
                    val parsed = runCatching { JSONObject(raw) }.getOrDefault(JSONObject())
                    if (response.code == 401 && !runtime.isSpaceDeleted(space)) {
                        vault.clearToken()
                        data.set("sync_error", "设备需要重新配对，本机数据和待传操作已保留。")
                    }
                    throw ApiError(response.code, parsed, response.header("Retry-After")?.toLongOrNull() ?: 0)
                }
                check(response.code == 200) { "导出失败（HTTP ${response.code}），请稍后再试。" }
                val body = checkNotNull(response.body) { "服务器没有返回导出文件。" }
                val contentType = response.header("Content-Type").orEmpty().lowercase()
                check(!contentType.startsWith("text/") && !contentType.startsWith("application/json")) {
                    "服务器返回的内容不是有效的 ZIP 压缩包。"
                }
                val stream = body.byteStream()
                val header = ByteArray(4)
                var headerLen = 0
                while (headerLen < header.size) {
                    val read = stream.read(header, headerLen, header.size - headerLen)
                    if (read <= 0) break
                    headerLen += read
                }
                check(isZipHeader(header, headerLen)) { "服务器返回的内容不是有效的 ZIP 压缩包。" }
                var total = 0L
                destination.write(header, 0, headerLen)
                total += headerLen
                val buffer = ByteArray(16 * 1024)
                while (true) {
                    coroutineContext.ensureActive()
                    val read = stream.read(buffer)
                    if (read <= 0) break
                    destination.write(buffer, 0, read)
                    total += read
                }
                destination.flush()
                total
            }
        } catch (error: ApiError) {
            throw redactedApiError(error)
        } catch (error: Exception) {
            throw redactedException(error)
        }
    }

    /**
     * 彻底注销当前账号（`POST /v1/account/delete`，不发送 `Idempotency-Key`）。
     * 仅在 HTTP 200、`status == "deleted"` 且返回的 `account_id` 与当前空间一致时返回规范化 `account_id`。
     */
    suspend fun deleteAccount(confirm: String = "注销账号", email: String? = null): String =
        gateFor(space).withLock {
            withContext(Dispatchers.IO) {
                val cleanEmail = email?.trim().orEmpty()
                try {
                    val payload = json("confirm" to confirm).apply {
                        if (cleanEmail.isNotEmpty()) put("email", cleanEmail)
                    }
                    val req = request(
                        method = "POST",
                        path = "/account/delete",
                        body = payload.toString().encodeToByteArray(),
                        operation = null,
                        anonymous = false,
                        address = requireConfiguredBase(),
                    )
                    client.newCall(req).execute().use { response ->
                        val raw = response.body?.string().orEmpty()
                        val parsed = runCatching { JSONObject(raw) }.getOrDefault(JSONObject())
                        if (!response.isSuccessful) {
                            if (response.code == 401 && !runtime.isSpaceDeleted(space)) {
                                vault.clearToken()
                                data.set("sync_error", "设备需要重新配对，本机数据和待传操作已保留。")
                            }
                            throw ApiError(response.code, parsed, response.header("Retry-After")?.toLongOrNull() ?: 0)
                        }
                        check(response.code == 200) { "服务器未确认账号已注销，本机数据仍保留。" }
                        check(parsed.str("status").trim() == "deleted") { "服务器未确认账号已注销，本机数据仍保留。" }
                        val rawAccountId = parsed.str("account_id").trim()
                        check(rawAccountId.isNotBlank()) { "服务器未返回已注销的账号标识，本机数据仍保留。" }
                        val normalizedAccountId = AccountSpace.normalizeAccountId(rawAccountId)
                        if (space is AccountSpace.Account && normalizedAccountId != space.accountId) {
                            throw IllegalStateException("服务器返回的账号与当前空间不符，本机数据仍保留。")
                        }
                        normalizedAccountId
                    }
                } catch (error: ApiError) {
                    throw redactedApiError(error, cleanEmail.ifEmpty { null })
                } catch (error: Exception) {
                    throw redactedException(error, cleanEmail.ifEmpty { null })
                }
            }
        }

    private fun isZipHeader(header: ByteArray, length: Int): Boolean {
        if (length < 4) return false
        if (header[0] != 0x50.toByte() || header[1] != 0x4B.toByte()) return false
        val b2 = header[2].toInt() and 0xFF
        val b3 = header[3].toInt() and 0xFF
        return (b2 == 0x03 && b3 == 0x04) || (b2 == 0x05 && b3 == 0x06) || (b2 == 0x07 && b3 == 0x08)
    }

    private fun request(
        method: String,
        path: String,
        body: ByteArray?,
        operation: String?,
        anonymous: Boolean,
        address: String,
        headers: Map<String, String> = emptyMap(),
    ): Request {
        val builder = Request.Builder().url("$address/v1$path")
        if (!anonymous) {
            verifySpaceBinding()
            val credential = vault.readToken()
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

    private fun call(
        method: String,
        path: String,
        body: JSONObject? = null,
        operation: String? = null,
        anonymous: Boolean = false,
        address: String? = null,
    ): JSONObject = execute(
        request(
            method,
            path,
            body?.toString()?.encodeToByteArray(),
            operation,
            anonymous,
            address ?: requireConfiguredBase(),
        ),
        anonymous = anonymous,
    )

    private fun execute(request: Request, anonymous: Boolean = false): JSONObject =
        client.newCall(request).execute().use { response ->
            val raw = response.body?.string().orEmpty()
            val parsed = runCatching { JSONObject(raw) }.getOrDefault(JSONObject())
            if (!response.isSuccessful) {
                if (!anonymous && response.code == 401 && !runtime.isSpaceDeleted(space)) {
                    vault.clearToken()
                    data.set("sync_error", "设备需要重新配对，本机数据和待传操作已保留。")
                }
                throw ApiError(response.code, parsed, response.header("Retry-After")?.toLongOrNull() ?: 0)
            }
            parsed
        }

    private fun redactedApiError(error: ApiError, vararg secrets: String?): ApiError {
        val bodyCopy = error.body.copy()
        bodyCopy.optJSONObject("error")?.let { err ->
            val msg = err.str("message")
            if (msg.isNotBlank()) err.put("message", Protocol.redactSensitive(msg, *secrets))
        }
        return ApiError(error.status, bodyCopy, error.retryAfter)
    }

    private fun redactedException(error: Exception, vararg secrets: String?): Exception {
        if (error is kotlinx.coroutines.CancellationException) return error
        val message = Protocol.redactSensitive(error.message.orEmpty(), *secrets)
        return when (error) {
            is IllegalArgumentException -> IllegalArgumentException(message)
            is IllegalStateException -> IllegalStateException(message)
            is java.io.IOException -> java.io.IOException(message)
            else -> IllegalStateException(message.ifBlank { "请求失败，请稍后再试。" })
        }
    }

    suspend fun get(path: String): JSONObject = withContext(Dispatchers.IO) { call("GET", path) }

    /** 为另一台设备申请一次性配对码。 */
    suspend fun newPairingCode(): JSONObject = withContext(Dispatchers.IO) { call("POST", "/pairing/codes", JSONObject()) }

    suspend fun fetchSnapshot(id: String, snapshotId: String): JSONObject = withContext(Dispatchers.IO) {
        val suffix = if (snapshotId.isBlank()) "" else "?snapshot_id=${encode(snapshotId)}"
        val snapshot = call("GET", "/items/$id/snapshot$suffix")
        if (runtime.isSpaceDeleted(space)) return@withContext snapshot
        data.set("snapshot:${snapshot.str("id")}", snapshot.toString())
        if (data.record(id)?.str("snapshot_id") == snapshot.str("id")) {
            data.atomicRead {
                data.record(id)?.let {
                    data.local(
                        it.put("paragraphs", snapshot.optJSONArray("paragraphs") ?: JSONArray())
                            .put("snapshot_id_cached", snapshot.str("id"))
                    )
                }
            }
        }
        snapshot
    }

    suspend fun downloadAudio(id: String) = withContext(Dispatchers.IO) {
        val file = data.audio(id)
        if (file.isFile) return@withContext file
        val temp = java.io.File.createTempFile(id, ".part", file.parentFile)
        try {
            client.newCall(request("GET", "/attachments/$id/content", null, null, false, requireConfiguredBase())).execute().use { response ->
                check(response.isSuccessful) { "录音下载失败 (HTTP ${response.code})" }
                val body = checkNotNull(response.body)
                body.byteStream().use { input -> temp.outputStream().use { input.copyTo(it) } }
            }
            check(!runtime.isSpaceDeleted(space)) { "该空间已被删除。" }
            check(temp.renameTo(file)) { "录音无法保存到本机。" }
            file
        } finally {
            temp.delete()
        }
    }

    suspend fun downloadAttachment(id: String) = withContext(Dispatchers.IO) {
        val file = data.attachment(id)
        if (file.isFile) return@withContext file
        val temp = java.io.File.createTempFile(id, ".part", file.parentFile)
        try {
            client.newCall(request("GET", "/attachments/$id/content", null, null, false, requireConfiguredBase())).execute().use { response ->
                check(response.isSuccessful) { "附件下载失败 (HTTP ${response.code})" }
                val body = checkNotNull(response.body)
                body.byteStream().use { input -> temp.outputStream().use { input.copyTo(it) } }
            }
            check(!runtime.isSpaceDeleted(space)) { "该空间已被删除。" }
            check(temp.renameTo(file)) { "附件无法保存到本机。" }
            file
        } finally {
            temp.delete()
        }
    }

    suspend fun downloadThumbnail(id: String) = withContext(Dispatchers.IO) {
        val file = data.thumbnail(id)
        if (file.isFile) return@withContext file
        val temp = java.io.File.createTempFile(id, ".part", file.parentFile)
        try {
            client.newCall(request("GET", "/attachments/$id/thumbnail?max_px=480", null, null, false, requireConfiguredBase())).execute().use { response ->
                check(response.isSuccessful) { "缩略图下载失败 (HTTP ${response.code})" }
                val body = checkNotNull(response.body)
                body.byteStream().use { input -> temp.outputStream().use { input.copyTo(it) } }
            }
            check(!runtime.isSpaceDeleted(space)) { "该空间已被删除。" }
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
            val file = data.audio(audioId)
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
            val file = data.attachmentFile(id)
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
        RandomAccessFile(data.attachmentFile(id), "r").use { file ->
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
            val current = data.record(op.target)
            val frozen = op.payload.optJSONObject("body")
            val patch = itemFlagPatch(frozen ?: op.payload, current) ?: return null
            // 重试沿用第一次发送的版本和请求内容。
            if (frozen != null) return op.payload.takeIf { frozen.length() == patch.length() }
            return json("method" to "PATCH", "path" to targetPath(op), "body" to patch).also { data.freeze(op, it) }
        }
        if (op.payload.has("method")) return op.payload
        val item = targetPath(op)
        val local = data.record(op.target)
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
        return json("method" to method, "path" to path, "body" to requestBody).also { data.freeze(op, it) }
    }

    fun queue(method: String, path: String, body: JSONObject?, target: String, kind: String, local: JSONObject? = null): String =
        data.action(kind, target, json("method" to method, "path" to path, "body" to body), local)

    /** 返回 false 表示没有发给服务器，本机直接作废了这一项。 */
    private fun push(op: Pending): Boolean {
        val wire = wire(op)
        if (wire == null) {
            data.acknowledge(op)
            return false
        }
        if (op.kind == "reminder" && wire.str("method") == "DELETE" &&
            wire.str("path").endsWith("base_version=0")) {
            data.acknowledge(op)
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
        if (runtime.isSpaceDeleted(space)) return false
        if (op.kind == "message" || op.kind == "skill" || op.kind == "message_retry") {
            (listOfNotNull(result.optJSONObject("message"), result.optJSONObject("reply")) +
                listOf(result).filter { it.has("role") }).forEach {
                data.set("message:${op.target}:${it.str("id")}", it.toString())
            }
        }
        if (op.kind == "question") data.set("question:${result.str("id")}", result.toString())
        if (op.kind == "memory" && result.str("id").isNotBlank()) {
            val id = result.str("id")
            val fetched = if (result.str("status") == "draft" && result.objects("previews").isEmpty()) {
                runCatching { call("GET", "/knowledge/drafts/$id") }.getOrDefault(result)
            } else result
            data.set("knowledge_draft:$id", fetched.toString())
        }
        if (op.kind == "review" && result.str("id").isNotBlank()) data.set("review_action:${result.str("id")}", result.toString())
        if (op.kind == "reminder" && result.str("item_id").isNotBlank()) {
            val version = wire.optJSONObject("body")?.optLong("base_version")
                ?: wire.str("path").substringAfter("base_version=", "0").toLongOrNull() ?: 0L
            data.acknowledgeReminder(op, result, version)
            return true
        }
        if (op.kind == "delivery" && result.str("item_id").isNotBlank()) {
            data.atomicRead {
                val id = result.str("item_id")
                val current = data.record(id)
                if (current != null && data.activePending().none { it.target == id && it.kind in listOf("reminder", "task") }) {
                    data.local(Protocol.applyReminder(current.copy(), result))
                }
            }
        }
        if (op.kind in listOf("proposal_select", "proposal_apply", "proposal_reject")) {
            val prop = result.optJSONObject("proposal") ?: result
            val target = result.optJSONObject("target")?.let(Protocol::item)
            data.applyVoiceProposalResponse(op, prop, target)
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
        data.acknowledge(op, normalized, result.str("merged_from"), sentVersion, patchedFields)
        return true
    }

    suspend fun sync(manual: Boolean = false): Boolean = gateFor(space).withLock {
        withContext(Dispatchers.IO) {
            if (runtime.isSpaceDeleted(space)) return@withContext false
            if (!paired) return@withContext true
            if (needsServerRecovery) {
                data.set("sync_error", RECOVERY_REQUIRED_MESSAGE)
                return@withContext false
            }
            if (vault.baseUrl().isBlank() || vault.serverId().isBlank() || vault.deviceId().isBlank()) {
                vault.writeMetadata(configuredBase(), configuredServerId(), configuredDeviceId(), space.accountId.orEmpty())
            }
            try {
                verifySpaceBinding()
                // 多用户空间先向服务端核对令牌归属账号，杜绝把本空间待传内容发进别的账号。
                if (space is AccountSpace.Account) {
                    try {
                        fetchAccountBlocking()
                    } catch (error: ApiError) {
                        if (error.status == 401) throw error
                        if (error.status != 503 || error.code != "capability_unavailable") throw error
                    }
                }
                var retry = false
                val until = data.get("retry_at").toLongOrNull() ?: 0L
                if (until > System.currentTimeMillis()) return@withContext false
                val blocked = hashSetOf<String>()
                // 暂缓中的记录连同它后面的操作整条跳过，待办和删除也不能越过新建。
                val held = hashSetOf<String>()
                data.pending().map { it.id }.forEach { operationId ->
                    // 切换账号后不再为非活动空间开启新的上传，已发出的请求仍只写回原空间，其余留待下次。
                    if (runtime.isSpaceDeleted(space) || !runtime.isSpaceActive(space)) return@withContext true
                    val (op, existingConflict) = data.atomicRead {
                        val current = data.pending().firstOrNull { it.id == operationId } ?: return@atomicRead null
                        if (current.target in held || data.uploadHeld(current.target)) {
                            held.add(current.target)
                            return@atomicRead null
                        }
                        current to data.conflict(current.target)
                    } ?: return@forEach
                    // 别处删掉、还没选的一页：任何操作都不能再写向旧编号。
                    if (existingConflict.heldDeletion) return@forEach
                    val terminal = op.kind in listOf("task", "delete")
                    val blockedByConflict = existingConflict != null && op.kind != "item_flag" &&
                        !(existingConflict.str("conflict_kind") == "reminder" && op.kind == "delivery")
                    if (!terminal && (op.target in blocked || blockedByConflict)) return@forEach
                    val failureMode = data.get("pending_error:${op.id}")
                    if (failureMode in listOf("idempotency_key_reused", "validation_error", "unsupported_null_character") ||
                        (!manual && failureMode in listOf("needs_action", "storage_full"))) {
                        if (!terminal) blocked.add(op.target)
                        return@forEach
                    }
                    try {
                        if (push(op)) data.notifyConfirmed(op.id)
                        if (failureMode.isNotBlank() && !runtime.isSpaceDeleted(space)) {
                            data.set("pending_error:${op.id}", "")
                        }
                    } catch (failure: ApiError) {
                        if (failure.status == 401) throw failure
                        if (runtime.isSpaceDeleted(space)) return@withContext false
                        if (failure.code == "item_deleted") {
                            data.remoteDeleted(op.target)
                            blocked.add(op.target)
                        } else if (op.kind in listOf("proposal_select", "proposal_apply", "proposal_reject") &&
                            failure.code in listOf("version_conflict", "invalid_state", "time_passed")) {
                            val pid = wire(op)?.str("path")
                                ?.substringAfter("/voice-proposals/", "")
                                ?.substringBefore("/")
                                .orEmpty()
                            val refreshedProposal = failure.details.optJSONObject("proposal")
                            val refreshedTarget = failure.details.optJSONObject("current")?.let(Protocol::item)
                            data.applyVoiceProposalConflict(op, pid, refreshedProposal, refreshedTarget, failure.message.orEmpty())
                        } else if (failure.code == "stale_plan") {
                            data.acknowledge(op)
                        } else if (op.kind in listOf("reminder", "task") &&
                            (failure.code in listOf("version_conflict", "invalid_state") ||
                                (op.kind == "reminder" && failure.status == 404))) {
                            val current = failure.details.optJSONObject("current")
                            val lookup = runCatching { Protocol.item(call("GET", "/items/${op.target}")) }
                            val fetched = lookup.getOrNull()
                            if ((lookup.exceptionOrNull() as? ApiError)?.code == "item_deleted" ||
                                fetched?.str("deleted_at").orEmpty().isNotEmpty()) {
                                data.remoteDeleted(op.target)
                                blocked.add(op.target)
                                return@forEach
                            }
                            val local = data.record(op.target)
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
                                data.applyReminderConflict(op.target, remoteRecord, draft)
                                blocked.add(op.target)
                                return@forEach
                            }
                            data.failure(op, failure.message.orEmpty())
                            blocked.add(op.target)
                            retry = true
                        } else {
                            val current = failure.details.optJSONObject("current")
                            val conflict = if (failure.code == "version_conflict") when {
                                current?.has("raw_text") == true -> Protocol.item(current)
                                op.kind == "reminder" && current != null -> data.record(op.target)?.copy()?.let { local ->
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
                                data.acknowledge(op)
                                val refreshed = call("GET", "/knowledge/drafts/${op.target}")
                                data.set("knowledge_draft:${op.target}", refreshed.toString())
                                data.set("memory_warning:${op.target}", "目标已变动，请重新核对预览。")
                                return@forEach
                            }
                            val fields = failure.details.objects("fields").joinToString("；") {
                                "${it.str("field")}：${it.str("message")}"
                            }
                            val explanation = Protocol.redactSensitive(
                                listOf(failure.message.orEmpty(), fields).filter(String::isNotBlank).joinToString(" ")
                            )
                            data.failure(op, explanation, conflict)
                            if (!failure.retryable) data.set(
                                "pending_error:${op.id}",
                                when {
                                    failure.code in listOf(
                                        "unsupported_null_character",
                                        "idempotency_key_reused",
                                        "storage_full",
                                    ) -> failure.code
                                    failure.status == 422 -> "validation_error"
                                    else -> "needs_action"
                                },
                            )
                            // 只阻断同一条目的后续操作，不堵住其他条目的上传（包括 storage_full）。
                            blocked.add(op.target)
                            retry = retry || failure.retryable
                            if (failure.retryAfter > 0) {
                                data.set("retry_at", (System.currentTimeMillis() + failure.retryAfter * 1000).toString())
                                throw failure
                            }
                        }
                    } catch (failure: java.io.IOException) {
                        if (!runtime.isSpaceDeleted(space)) data.failure(op, "连接中断，本机副本已保留。")
                        throw failure
                    }
                }
                var reset = false
                while (true) {
                    if (runtime.isSpaceDeleted(space) || !runtime.isSpaceActive(space)) return@withContext true
                    val cursor = data.get("cursor")
                    val page = try {
                        call("GET", "/sync/changes?cursor=${encode(cursor)}&limit=200&wait_seconds=0")
                    } catch (failure: ApiError) {
                        if (failure.code != "cursor_expired" || reset) throw failure
                        data.resetCursor()
                        reset = true
                        continue
                    }
                    if (runtime.isSpaceDeleted(space)) return@withContext false
                    data.pull(page.objects("changes"), page.str("next_cursor"))
                    if (!page.optBoolean("has_more") || page.str("next_cursor") == cursor) break
                }
                if (runtime.isSpaceDeleted(space)) return@withContext false
                data.set("last_sync", now())
                val capabilityWarnings = buildList {
                    if (!runtime.isSpaceActive(space)) return@buildList
                    optional({
                        reportDevice()
                        val mine = call("GET", "/devices").objects("devices").firstOrNull { it.optBoolean("is_current") }
                        if (mine != null) data.set("device", mine.toString())
                    })?.let { add("设备状态：$it") }
                    optional({ data.set("capabilities", call("GET", "/capabilities").toString()) })
                        ?.let { add("能力列表：$it") }
                    optional({
                        val review = call("GET", "/review/today?timezone=${encode(runtime.timezone())}")
                        data.set("review", review.toString())
                    })?.let { add("回顾：$it") }
                }
                data.set("feature_error", capabilityWarnings.joinToString("；"))
                data.set("sync_error", if (data.pending().any { it.error.isNotBlank() }) "部分操作未同步，请查看待传队列。" else "")
                !retry
            } catch (failure: Exception) {
                if (failure is kotlinx.coroutines.CancellationException) throw failure
                if (!runtime.isSpaceDeleted(space)) {
                    data.set("sync_error", when (failure) {
                        is ApiError -> Protocol.redactSensitive(failure.message.orEmpty())
                        is IllegalStateException -> Protocol.redactSensitive(failure.message.orEmpty()).ifBlank { "同步已停止。" }
                        else -> "连接中断，本机副本已保留。"
                    })
                }
                !paired
            } finally {
                if (!runtime.isSpaceDeleted(space) && runtime.isSpaceActive(space)) {
                    runCatching { runtime.refreshReminders(space) }
                }
            }
        }
    }

    private inline fun optional(block: () -> Unit): String? = try {
        block()
        null
    } catch (error: ApiError) {
        if (error.status == 401) throw error
        Protocol.redactSensitive(error.message ?: "暂不可用")
    } catch (_: java.io.IOException) {
        "连接中断"
    }

    private fun reportDevice() {
        val state = if (runtime.canNotify()) "granted" else "denied"
        val timezone = runtime.timezone()
        val signature = "$state/$timezone"
        if (data.get("permission_report") == signature) return
        val response = call("PATCH", "/devices/me", json(
            "notification_permission" to state, "timezone" to timezone, "app_version" to runtime.appVersion()
        ), uuid())
        data.set("device", response.toString())
        data.set("permission_report", signature)
    }

    companion object {
        const val RECOVERY_REQUIRED_MESSAGE = "未能恢复自定义服务器地址或设备配对信息。请确认原服务器地址后恢复或重新配对，本机记录和待传队列已保留。"
        private val authGate = Mutex()
        private val spaceGates = ConcurrentHashMap<String, Mutex>()
        internal val deletedSpaces: MutableSet<String> = ConcurrentHashMap.newKeySet()

        @Volatile
        internal var spaceActivator: ((Context, AccountSpace) -> Unit)? = null

        private val http = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .connectTimeout(8, TimeUnit.SECONDS).readTimeout(20, TimeUnit.SECONDS).build()

        internal fun gateFor(space: AccountSpace): Mutex =
            spaceGates.computeIfAbsent(space.spaceId) { Mutex() }

        fun forSpace(context: Context, space: AccountSpace): Network = Network(context, space)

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
        val activeSpace = Store.activeSpaceResolver(applicationContext)
        val workSpaceId = inputData.getString(KEY_SPACE_ID)
        if (!shouldRunForSpace(workSpaceId, activeSpace)) return Result.success()
        val network = Network.forSpace(applicationContext, activeSpace)
        val retryAt = network.data.get("retry_at").toLongOrNull() ?: 0
        if (retryAt > System.currentTimeMillis()) return Result.retry()
        if (network.needsServerRecovery) {
            network.sync()
            return Result.success()
        }
        val synced = runSyncUntilSettled(
            pendingIds = { network.data.pending().mapTo(hashSetOf()) { it.id } },
            syncOnce = { network.sync() },
            isStopped = { isStopped || Store.activeSpaceResolver(applicationContext) != activeSpace }
        )
        return if (synced) Result.success() else Result.retry()
    }

    companion object {
        internal const val KEY_SPACE_ID = "space_id"
        private val connected = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

        internal fun spaceTag(space: AccountSpace): String = "space:${space.spaceId}"

        internal fun syncWorkName(space: AccountSpace): String =
            if (space == AccountSpace.Default) "fubiao-sync" else "fubiao-sync-${space.spaceId}"

        internal fun releaseWorkName(space: AccountSpace, id: String): String =
            if (space == AccountSpace.Default) "fubiao-release-$id" else "fubiao-release-${space.spaceId}-$id"

        internal fun periodicWorkName(space: AccountSpace): String =
            if (space == AccountSpace.Default) "fubiao-refresh" else "fubiao-refresh-${space.spaceId}"

        /** 旧版未带 space_id 的任务视为默认空间；与当前活动空间不符的任务一律跳过。 */
        internal fun shouldRunForSpace(workSpaceId: String?, activeSpace: AccountSpace): Boolean {
            val target = runCatching { AccountSpace.fromId(workSpaceId) }.getOrNull() ?: return false
            return target == activeSpace
        }

        private fun workData(space: AccountSpace): Data = Data.Builder()
            .putString(KEY_SPACE_ID, space.spaceId)
            .build()

        fun enqueue(context: Context, space: AccountSpace = Store.activeSpaceResolver(context)) {
            if (Store.activeSpaceResolver(context) != space) return
            WorkManager.getInstance(context).enqueueUniqueWork(
                syncWorkName(space),
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<SyncWorker>()
                    .setConstraints(connected)
                    .setInputData(workData(space))
                    .addTag(spaceTag(space))
                    .build(),
            )
        }

        /** 暂缓到期后补跑一次，应用被关掉也会到点上传。按空间和记录取名，新的延时顶掉旧的。 */
        fun releaseLater(
            context: Context,
            id: String,
            delayMillis: Long,
            space: AccountSpace = Store.activeSpaceResolver(context),
        ) {
            if (Store.activeSpaceResolver(context) != space) return
            WorkManager.getInstance(context).enqueueUniqueWork(
                releaseWorkName(space, id),
                ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<SyncWorker>()
                    .setConstraints(connected)
                    .setInitialDelay(delayMillis, TimeUnit.MILLISECONDS)
                    .setInputData(workData(space))
                    .addTag(spaceTag(space))
                    .build(),
            )
        }

        fun periodic(context: Context, space: AccountSpace = Store.activeSpaceResolver(context)) {
            OldNames.cancelWork(context)
            if (Store.activeSpaceResolver(context) != space) return
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                periodicWorkName(space),
                ExistingPeriodicWorkPolicy.KEEP,
                PeriodicWorkRequestBuilder<SyncWorker>(15, TimeUnit.MINUTES)
                    .setConstraints(connected)
                    .setInputData(workData(space))
                    .addTag(spaceTag(space))
                    .build(),
            )
        }

        fun cancelForSpace(context: Context, space: AccountSpace) {
            val manager = WorkManager.getInstance(context)
            manager.cancelAllWorkByTag(spaceTag(space))
            manager.cancelUniqueWork(syncWorkName(space))
            manager.cancelUniqueWork(periodicWorkName(space))
        }
    }
}
