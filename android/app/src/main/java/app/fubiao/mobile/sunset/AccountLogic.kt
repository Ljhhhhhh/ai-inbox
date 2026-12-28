package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import java.io.IOException
import java.net.URI
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlin.math.roundToInt

/**
 * 托管正式域名上线后只需改这一处。
 * 为空时登录页默认显示「服务器地址」输入框，方便开发与联调填写任意多用户服务地址；
 * 非空时自动使用该地址并折叠为可展开的「更换服务器」。
 */
internal const val DEFAULT_HOSTED_SERVER_URL: String = "https://buoy.plusdoit.com"

internal const val LOGIN_OTP_LENGTH = 6
internal const val RESEND_COOLDOWN_SECONDS = 60

internal enum class LoginStep { Email, Code }

internal data class LoginErrorNotice(
    val title: String,
    val detail: String,
    val tone: Tint,
    val isUpgradeRequired: Boolean = false,
)

internal data class QuotaItemUi(
    val label: String,
    val valueText: String,
    val fraction: Float,
    val exhausted: Boolean,
)

internal data class QuotaAlertUi(
    val title: String,
    val detail: String,
)

internal enum class SignOutMode { Clean, HasUnsent }

internal fun initialLoginServerAddress(
    defaultHostedUrl: String = DEFAULT_HOSTED_SERVER_URL,
    prefill: String = "",
): String = prefill.trim().ifBlank { defaultHostedUrl.trim() }

internal fun shouldShowServerFieldByDefault(
    defaultHostedUrl: String = DEFAULT_HOSTED_SERVER_URL,
): Boolean = defaultHostedUrl.isBlank()

internal fun isValidServerAddressInput(address: String): Boolean {
    val trimmed = address.trim().trimEnd('/')
    if (trimmed.isEmpty()) return false
    val uri = runCatching { URI(trimmed) }.getOrNull() ?: return false
    val host = uri.host?.lowercase().orEmpty()
    val loopback = host in listOf("localhost", "127.0.0.1", "10.0.2.2")
    return host.isNotEmpty() &&
        uri.userInfo == null &&
        uri.rawQuery == null &&
        uri.rawFragment == null &&
        uri.path.isNullOrEmpty() &&
        (uri.scheme == "https" || (uri.scheme == "http" && loopback))
}

internal fun isValidEmailAddress(email: String): Boolean {
    val value = email.trim()
    if (value.length < 5 || value.any { it.isWhitespace() }) return false
    val at = value.indexOf('@')
    if (at <= 0 || at != value.lastIndexOf('@')) return false
    val local = value.substring(0, at)
    val domain = value.substring(at + 1)
    if (local.isEmpty() || domain.startsWith('.') || domain.endsWith('.')) return false
    val dot = domain.indexOf('.')
    return dot > 0 && dot < domain.length - 1
}

internal fun normalizeOtpCode(raw: String): String =
    raw.filter { it in '0'..'9' }.take(LOGIN_OTP_LENGTH)

internal fun isReadyToSendCode(serverAddress: String, email: String, busy: Boolean): Boolean =
    !busy && isValidServerAddressInput(serverAddress) && isValidEmailAddress(email)

internal fun isReadyToVerifyCode(code: String, busy: Boolean): Boolean =
    !busy && normalizeOtpCode(code).length == LOGIN_OTP_LENGTH

/** 无论邮箱是否已注册、邀请码是否有效，步骤 2 提示文案完全一致，防止邮箱枚举。 */
internal fun antiEnumerationMessage(email: String): String =
    "如果 ${email.trim().ifBlank { "这个邮箱" }} 可以登录，6 位验证码已经发出。"

internal fun formatResendLabel(remainingSeconds: Int): String =
    if (remainingSeconds > 0) "$remainingSeconds 秒后可重新发送" else "重新发送"

internal fun resendCountdownAfterError(error: Throwable): Int? =
    if (error is ApiError && error.status == 429 && error.retryAfter > 0L) {
        error.retryAfter.coerceIn(1L, 3600L).toInt()
    } else null

internal fun describeLoginError(
    error: Throwable,
    email: String = "",
    inviteCode: String = "",
    code: String = "",
): LoginErrorNotice {
    val secrets = arrayOf(email, inviteCode, code)
    return when {
        error is ApiError && error.code == "login_failed" -> LoginErrorNotice(
            title = "验证码不对，或已经过期",
            detail = "请核对数字，或重新发一封。连续输错 5 次会自动作废。",
            tone = Tint.Error,
        )
        error is ApiError && (error.status == 429 || error.code == "rate_limited") -> LoginErrorNotice(
            title = "发得太频繁了",
            detail = if (error.retryAfter > 0L) "请 ${error.retryAfter} 秒后再试。" else "请稍等一会儿再试。",
            tone = Tint.Warn,
        )
        error is ApiError && error.code == "client_upgrade_required" -> LoginErrorNotice(
            title = "请先更新浮标再登录",
            detail = "当前版本不支持多账号隔离，更新后再试。",
            tone = Tint.Warn,
            isUpgradeRequired = true,
        )
        error is ApiError && error.status == 503 && error.code == "capability_unavailable" -> LoginErrorNotice(
            title = "这台服务器不支持邮箱登录",
            detail = "请核对地址，或改用「连接自己的服务器」。",
            tone = Tint.Warn,
        )
        error is ApiError && error.status == 404 -> LoginErrorNotice(
            title = "这个地址上没有浮标服务",
            detail = "请检查服务器地址是否正确。",
            tone = Tint.Warn,
        )
        error is ApiError -> LoginErrorNotice(
            title = "暂时没能登录",
            detail = Protocol.redactSensitive(error.message.orEmpty(), *secrets)
                .ifBlank { "服务器返回异常（HTTP ${error.status}），请稍后再试。" },
            tone = Tint.Error,
        )
        error is IOException -> LoginErrorNotice(
            title = "连不上这台服务器",
            detail = "请检查服务器地址和网络连接，再试一次。",
            tone = Tint.Warn,
        )
        error is IllegalArgumentException -> LoginErrorNotice(
            title = "请检查填写内容",
            detail = Protocol.redactSensitive(error.message.orEmpty(), *secrets)
                .ifBlank { "输入格式不正确。" },
            tone = Tint.Warn,
        )
        else -> LoginErrorNotice(
            title = "登录没成功",
            detail = Protocol.redactSensitive(error.message.orEmpty(), *secrets)
                .ifBlank { "请稍后再试。" },
            tone = Tint.Error,
        )
    }
}

internal fun isMultiUserAccountSpace(space: AccountSpace, paired: Boolean): Boolean =
    space is AccountSpace.Account && paired

internal fun formatPlanLabel(rawPlan: String): String =
    rawPlan.trim().ifBlank { "标准" }

private const val KiB = 1024L
private const val MiB = 1024L * KiB
private const val GiB = 1024L * MiB

internal fun formatStorageBytes(bytes: Long): String {
    val safe = bytes.coerceAtLeast(0L)
    return when {
        safe >= GiB -> formatDecimalUnit(safe.toDouble() / GiB.toDouble(), "GB")
        safe >= MiB -> formatDecimalUnit(safe.toDouble() / MiB.toDouble(), "MB")
        safe >= KiB -> "${(safe.toDouble() / KiB.toDouble()).roundToInt()} KB"
        else -> "$safe B"
    }
}

private fun formatDecimalUnit(value: Double, unit: String): String {
    val roundedTenths = (value * 10.0).roundToInt()
    return if (roundedTenths % 10 == 0) {
        "${roundedTenths / 10} $unit"
    } else {
        "${roundedTenths / 10}.${roundedTenths % 10} $unit"
    }
}

private fun quotaFraction(used: Long, limit: Long): Float = when {
    limit <= 0L -> if (used > 0L) 1f else 0f
    else -> (used.toDouble() / limit.toDouble()).toFloat().coerceIn(0f, 1f)
}

private fun quotaExhausted(used: Long, limit: Long): Boolean =
    limit > 0L && used >= limit

internal fun buildQuotaItems(account: AccountInfo): List<QuotaItemUi> {
    val used = account.used
    val limit = account.limits
    return listOf(
        QuotaItemUi(
            label = "今日模型调用",
            valueText = "${used.dailyModelCalls} / ${limit.dailyModelCalls} 次",
            fraction = quotaFraction(used.dailyModelCalls.toLong(), limit.dailyModelCalls.toLong()),
            exhausted = quotaExhausted(used.dailyModelCalls.toLong(), limit.dailyModelCalls.toLong()),
        ),
        QuotaItemUi(
            label = "今日链接解析",
            valueText = "${used.dailySocialCalls} / ${limit.dailySocialCalls} 次",
            fraction = quotaFraction(used.dailySocialCalls.toLong(), limit.dailySocialCalls.toLong()),
            exhausted = quotaExhausted(used.dailySocialCalls.toLong(), limit.dailySocialCalls.toLong()),
        ),
        QuotaItemUi(
            label = "本月语音转写",
            valueText = "${used.monthlyTranscribeMinutes} / ${limit.monthlyTranscribeMinutes} 分钟",
            fraction = quotaFraction(used.monthlyTranscribeMinutes.toLong(), limit.monthlyTranscribeMinutes.toLong()),
            exhausted = quotaExhausted(used.monthlyTranscribeMinutes.toLong(), limit.monthlyTranscribeMinutes.toLong()),
        ),
        QuotaItemUi(
            label = "附件空间",
            valueText = "${formatStorageBytes(used.storageBytes)} / ${formatStorageBytes(limit.storageBytes)}",
            fraction = quotaFraction(used.storageBytes, limit.storageBytes),
            exhausted = quotaExhausted(used.storageBytes, limit.storageBytes),
        ),
    )
}

private val ResetDateFormatter = DateTimeFormatter.ofPattern("M 月 d 日 HH:mm")

internal fun formatResetHint(iso: String, zone: ZoneId, fallback: String): String {
    val instant = runCatching { Instant.parse(iso.trim()) }.getOrNull() ?: return fallback
    val local = instant.atZone(zone)
    return if (local.hour == 0 && local.minute == 0) {
        "${local.monthValue} 月 ${local.dayOfMonth} 日 00:00"
    } else {
        ResetDateFormatter.format(local)
    }
}

internal fun buildQuotaAlert(account: AccountInfo, zone: ZoneId = ZoneId.of("Asia/Shanghai")): QuotaAlertUi? {
    val dailyReset = formatResetHint(account.dailyResetsAt, zone, "次日 00:00")
    val monthlyReset = formatResetHint(account.monthlyResetsAt, zone, "下月 1 日")
    if (account.servicePaused) {
        return QuotaAlertUi(
            title = "服务本月暂停智能处理",
            detail = "${monthlyReset}恢复。收录、全文搜索和提醒照常，恢复后可手动重试。",
        )
    }
    if (account.monthlyAllowanceUsedUp) {
        return QuotaAlertUi(
            title = "本月智能处理额度已用完",
            detail = "${monthlyReset}恢复。收录、全文搜索和提醒照常，恢复后可手动重试。",
        )
    }
    val modelFull = quotaExhausted(account.used.dailyModelCalls.toLong(), account.limits.dailyModelCalls.toLong())
    val socialFull = quotaExhausted(account.used.dailySocialCalls.toLong(), account.limits.dailySocialCalls.toLong())
    val transcribeFull = quotaExhausted(account.used.monthlyTranscribeMinutes.toLong(), account.limits.monthlyTranscribeMinutes.toLong())
    val storageFull = quotaExhausted(account.used.storageBytes, account.limits.storageBytes)
    if (!modelFull && !socialFull && !transcribeFull && !storageFull) return null

    val parts = buildList {
        if (modelFull) add("今日模型调用已用完，${dailyReset}恢复")
        if (socialFull) add("今日链接解析已用完，${dailyReset}恢复")
        if (transcribeFull) add("本月语音转写已用完，${monthlyReset}恢复")
        if (storageFull) add("附件空间已用完，清理回收站或删除不需要的附件后可继续上传")
    }
    val title = when {
        modelFull -> "今日模型调用已用完"
        socialFull -> "今日链接解析已用完"
        transcribeFull -> "本月语音转写已用完"
        else -> "附件空间已用完"
    }
    val suffix = if (modelFull || socialFull || transcribeFull) {
        "收录、全文搜索和提醒照常，恢复后可手动重试。"
    } else {
        "文字和链接仍可正常收录、全文搜索和提醒。"
    }
    return QuotaAlertUi(
        title = title,
        detail = "${parts.joinToString("；")}。$suffix",
    )
}

internal fun signOutMode(unsent: UnsentSummary): SignOutMode =
    if (unsent.hasUnsent) SignOutMode.HasUnsent else SignOutMode.Clean

internal fun signOutUnsentCount(unsent: UnsentSummary): Int =
    if (unsent.totalUnsentItems > 0) unsent.totalUnsentItems else unsent.conflicts

internal fun signOutUnsentTitle(unsent: UnsentSummary): String = when {
    unsent.totalUnsentItems > 0 -> "还有 ${unsent.totalUnsentItems} 条没传上去"
    unsent.conflicts > 0 -> "还有 ${unsent.conflicts} 处改动待确认"
    else -> "还有内容没传完"
}

internal fun signOutUnsentDetail(unsent: UnsentSummary): String {
    val parts = buildList {
        if (unsent.pendingRecordings > 0) add("${unsent.pendingRecordings} 段录音")
        if (unsent.pendingRecords > 0) add("${unsent.pendingRecords} 条记录")
        if (unsent.conflicts > 0) add("${unsent.conflicts} 处冲突")
    }
    val prefix = if (parts.isNotEmpty()) "包含 ${parts.joinToString("和")}。" else ""
    return "${prefix}建议先传完再退出；如果现在退出，它们会留在这个账号的隔离空间里，换别人登录也看不到，等你重新登录再继续传。"
}

internal fun localImportSheetTitle(pending: PendingLocalImport): String =
    if (pending.totalCount > 0) "把本机的 ${pending.totalCount} 条放进这个账号吗？"
    else "把本机的草稿放进这个账号吗？"

internal fun localImportSheetDetail(pending: PendingLocalImport): String {
    val lead = when {
        pending.recordCount > 0 && pending.recordingCount > 0 ->
            "登录前你在这台手机上记了 ${pending.recordCount} 条内容和 ${pending.recordingCount} 段未存成录音。"
        pending.recordingCount > 0 ->
            "登录前你在这台手机上留了 ${pending.recordingCount} 段未存成录音。"
        pending.recordCount > 0 ->
            "登录前你在这台手机上记了 ${pending.recordCount} 条内容。"
        else ->
            "登录前你在这台手机上有未发出的草稿。"
    }
    return "${lead}为免误合并他人的记录，不会自动上传。"
}

internal fun localImportKeepNote(pending: PendingLocalImport): String =
    if (pending.totalCount > 0) "选「先留在本机」时，这 ${pending.totalCount} 条仅留本机，不传给此账号。"
    else "选「先留在本机」时，这些草稿仅留本机，不传给此账号。"

internal fun localImportResultToast(result: MigrationResult): Pair<Boolean, String> = when (result) {
    is MigrationResult.Completed -> {
        val count = result.recordsMigrated + result.recordingsMigrated
        true to if (count > 0) "已移入 $count 条，正在排队同步" else "已移入当前账号"
    }
    is MigrationResult.Rejected -> false to result.reason
}

internal const val ACCOUNT_DELETE_CONFIRM_PHRASE = "注销账号"

internal fun isAccountDeleteReady(
    confirmInput: String,
    emailInput: String,
    boundEmail: String?,
    busy: Boolean,
): Boolean {
    if (busy) return false
    if (confirmInput.trim() != ACCOUNT_DELETE_CONFIRM_PHRASE) return false
    val targetEmail = boundEmail?.trim().orEmpty()
    if (targetEmail.isNotEmpty() && !emailInput.trim().equals(targetEmail, ignoreCase = true)) {
        return false
    }
    return true
}

internal fun describeDeleteAccountError(error: Throwable, email: String? = null): String {
    val cleaned = Protocol.redactSensitive(error.message.orEmpty(), email)
    return when {
        error is ApiError && error.status == 400 && error.code == "validation_error" ->
            "确认信息不匹配，请核对绑定的邮箱和「注销账号」四字。服务器和本机数据都没有删除。"
        error is ApiError && error.status == 503 && error.code == "capability_unavailable" ->
            "这台服务器不支持自助注销账号，本机数据仍保留。"
        error is ApiError && error.status == 401 ->
            "当前登录已失效，请重新登录确认后再试。本机数据仍保留。"
        error is ApiError ->
            cleaned.ifBlank { "注销没成功（HTTP ${error.status}），本机数据仍保留。" }
        error is IOException ->
            "连不上服务器，注销未执行，服务器和本机数据都还在。"
        else ->
            cleaned.ifBlank { "注销没成功，本机数据仍保留。" }
    }
}

private val ExportArchiveDateFormatter = DateTimeFormatter.ofPattern("yyyyMMdd")

internal fun exportArchiveFilename(now: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
    "fubiao-${ExportArchiveDateFormatter.format(now.atZone(zone))}.zip"

internal data class PrivacyPolicySection(
    val title: String,
    val bullets: List<String>,
)

internal const val PRIVACY_POLICY_EFFECTIVE_DATE = "2026 年 12 月 26 日"

internal const val PRIVACY_POLICY_INTRO =
    "本政策说明浮标收集哪些信息、如何存储与处理、哪些内容会按需发送给第三方服务商，以及你如何随时导出或彻底删除自己的数据。"

internal val PRIVACY_POLICY_SECTIONS: List<PrivacyPolicySection> = listOf(
    PrivacyPolicySection(
        title = "1. 我们收集的信息与系统权限",
        bullets = listOf(
            "账号与登录信息：你的电子邮箱、邀请码使用记录、登录验证码摘要（服务端不保存明文验证码），以及用于防刷限流的请求频率记录。",
            "设备信息：设备标识、名称、系统平台、应用版本、时区、通知权限状态和最近在线时间，用于多端同步与提醒判断。",
            "你主动收录的内容：文字、网页与社媒链接、笔记、语音录音与转写文本、图片与文件附件、对话与问答、待办提醒以及个人设置。",
            "系统权限：仅在使用对应功能时申请麦克风、通知、相机和相册或文件选择权限，拒绝非必要权限不影响文字与链接收录。",
        ),
    ),
    PrivacyPolicySection(
        title = "2. 数据存储与隔离方式",
        bullets = listOf(
            "境内存储：托管服务的数据库与附件均存储在中华人民共和国境内服务器。",
            "每用户独立隔离：在多用户托管模式下，每位用户拥有独立的数据库 schema 和独立的磁盘附件目录，与其他用户的数据在查询范围和文件路径上彼此隔离。",
            "自托管选择：你也可以自行部署单人自托管版本，把全部数据留在自己的服务器上。",
        ),
    ),
    PrivacyPolicySection(
        title = "3. 模型处理、语音转写与链接解析",
        bullets = listOf(
            "按需发送：只有当你触发文章提炼、对话、跨记录问答、画面识别、语音转写、语义检索或社媒链接解析时，才会发送完成该次处理所需的必要内容。",
            "境内已备案模型：文字提炼、对话与问答调用中华人民共和国境内已备案的大模型服务。",
            "随时可关闭：关闭智能处理后，收录、全文检索、多端同步和提醒照常工作，不会向模型服务商发送你的收录内容。",
            "公开链接解析：收录公开链接时服务端会代为抓取；部分境外链接可能无法抓取，此时仅保存链接本身，可自行补录正文。",
        ),
    ),
    PrivacyPolicySection(
        title = "4. 链接原文与短期暂存",
        bullets = listOf(
            "提炼成功即丢弃原文：链接正文快照仅用于生成提炼结果，提炼成功后立即丢弃原文正文，只保留元信息与提炼结果。",
            "多用户失败保留：因额度用尽、服务暂时不可用、输出超限或重试耗尽导致提炼未成功时，会暂时保留原文正文，方便手动重试，直到提炼成功或记录被彻底删除。",
            "短期识别暂存：画面识别、语音转写和上游社媒解析结果默认短期暂存 24 小时，删除记录时立即清除，到期自动清理。",
        ),
    ),
    PrivacyPolicySection(
        title = "5. 导出、迁移与删除单条记录",
        bullets = listOf(
            "随时导出与自托管迁移：你可以在设置中导出包含全部未删记录、设置、对话、提醒和附件的完整 ZIP 压缩包（内含 portable.json），通过服务端命令行无损导入自托管版本。",
            "删除单条记录：删除后立即从列表、检索、回顾和问答中隐藏，提醒自动取消；回收期默认 24 小时可恢复，期满彻底清除正文、附件、对话与索引。",
        ),
    ),
    PrivacyPolicySection(
        title = "6. 彻底注销账号与灾备备份",
        bullets = listOf(
            "线上立即清空：注销确认后，服务端立即停用账号并使全部设备与配对码失效，在同一事务内清空你的独立数据库 schema、账号记录、验证码与频控记录，并删除磁盘附件与缩略图目录。",
            "匿名统计与作废绑定：已使用的邀请码保持作废状态；为核算全站预算上限，已发生的资源汇总数字会以匿名方式保留，不再关联你的账号、邮箱或任何收录内容。",
            "灾备备份最多保留 30 天：为防止故障或误操作，灾备备份最长保留 30 天，到期自动清除；恢复流程默认拒绝复活已注销的账号。",
        ),
    ),
    PrivacyPolicySection(
        title = "7. 政策更新",
        bullets = listOf(
            "如本政策有实质性变化（例如新增服务商或调整保留期限），我们会更新生效日期并在客户端内提示。继续使用即表示你已知悉更新后的政策。",
        ),
    ),
)
