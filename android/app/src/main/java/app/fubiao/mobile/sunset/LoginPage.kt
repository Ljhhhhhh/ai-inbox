package app.fubiao.mobile.sunset

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import app.fubiao.mobile.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * 邮箱验证码登录页（纯纸面 TidePage，绝不放海景）。
 * 步骤 1：填邮箱（与可选邀请码；默认托管地址为空时显示服务器地址输入框）。
 * 步骤 2：填 6 位验证码，展示防枚举提示与 60 秒重发倒计时。
 */
@Composable
internal fun LoginPage(app: AppState) {
    val c = tones
    val showServerByDefault = remember { shouldShowServerFieldByDefault() }
    var serverExpanded by rememberSaveable { mutableStateOf(showServerByDefault) }
    var serverAddress by rememberSaveable { mutableStateOf(initialLoginServerAddress()) }
    var email by rememberSaveable { mutableStateOf("") }
    var inviteCode by rememberSaveable { mutableStateOf("") }
    var code by rememberSaveable { mutableStateOf("") }
    var step by rememberSaveable { mutableStateOf(LoginStep.Email) }
    var busy by remember { mutableStateOf(false) }
    var resendLeft by rememberSaveable { mutableIntStateOf(0) }
    var errorNotice by remember { mutableStateOf<LoginErrorNotice?>(null) }
    var codeInvalid by remember { mutableStateOf(false) }
    var showPrivacy by rememberSaveable { mutableStateOf(false) }

    val otpFocus = remember { FocusRequester() }

    LaunchedEffect(step, resendLeft) {
        if (resendLeft > 0) {
            delay(1000L)
            resendLeft--
        }
    }

    LaunchedEffect(step) {
        if (step == LoginStep.Code) {
            runCatching { otpFocus.requestFocus() }
        }
    }

    fun goBackToEmail() {
        if (busy) return
        step = LoginStep.Email
        code = ""
        errorNotice = null
        codeInvalid = false
    }

    BackHandler(step == LoginStep.Code && !busy) { goBackToEmail() }

    fun sendCode(moveToCodeStep: Boolean) {
        if (busy) return
        val cleanAddress = serverAddress.trim().trimEnd('/')
        val cleanEmail = email.trim()
        val cleanInvite = inviteCode.trim()
        if (!isValidServerAddressInput(cleanAddress)) {
            serverExpanded = true
            errorNotice = LoginErrorNotice(
                title = "服务器地址格式不对",
                detail = "请输入 HTTPS 地址，如 https://fubiao.example.com（仅本机和模拟器支持 HTTP）。",
                tone = Tint.Warn,
            )
            return
        }
        if (!isValidEmailAddress(cleanEmail)) {
            errorNotice = LoginErrorNotice(
                title = "请检查邮箱地址",
                detail = "请输入正确的邮箱地址后再发送验证码。",
                tone = Tint.Warn,
            )
            return
        }
        busy = true
        errorNotice = null
        codeInvalid = false
        app.scope.launch {
            try {
                app.network.requestEmailCode(cleanAddress, cleanEmail, cleanInvite.ifBlank { null })
                resendLeft = RESEND_COOLDOWN_SECONDS
                code = ""
                if (moveToCodeStep) {
                    step = LoginStep.Code
                } else {
                    app.say("验证码已重新请求", act = null)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Throwable) {
                resendCountdownAfterError(failure)?.let { resendLeft = it }
                errorNotice = describeLoginError(failure, email = cleanEmail, inviteCode = cleanInvite)
            } finally {
                busy = false
            }
        }
    }

    fun verifyAndLogin() {
        if (busy) return
        val cleanAddress = serverAddress.trim().trimEnd('/')
        val cleanEmail = email.trim()
        val cleanInvite = inviteCode.trim()
        val cleanCode = normalizeOtpCode(code)
        if (cleanCode.length != LOGIN_OTP_LENGTH) {
            codeInvalid = true
            errorNotice = LoginErrorNotice(
                title = "请输入 6 位验证码",
                detail = "请核对邮件中的 6 位数字。",
                tone = Tint.Warn,
            )
            return
        }
        busy = true
        errorNotice = null
        codeInvalid = false
        app.scope.launch {
            var claimedAccountId: String? = null
            try {
                val verify = app.network.verifyEmailCode(
                    cleanAddress,
                    cleanEmail,
                    cleanCode,
                    cleanInvite.ifBlank { null },
                )
                claimedAccountId = verify.accountId
                // 在切换空间之前暂存已核验邮箱提示，供重建后的「本机内容归属确认弹层」展示。
                SpaceManager.noteLoginEmailHint(verify.accountId, cleanEmail)
                app.network.claimEmailLogin(cleanAddress, verify)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Throwable) {
                claimedAccountId?.let { SpaceManager.clearLoginEmailHint(it) }
                codeInvalid = failure is ApiError && failure.code == "login_failed"
                resendCountdownAfterError(failure)?.let { resendLeft = it }
                errorNotice = describeLoginError(
                    failure,
                    email = cleanEmail,
                    inviteCode = cleanInvite,
                    code = cleanCode,
                )
                busy = false
            }
        }
    }

    val pageTitle = if (step == LoginStep.Email) "邮箱登录" else "输入验证码"
    val onBack: () -> Unit = {
        if (!busy) {
            if (step == LoginStep.Code) goBackToEmail() else app.back()
        }
    }

    TidePage(app, pageTitle, onBack) {
        Column(
            Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = PageSide)
                .padding(top = 12.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (step == LoginStep.Email) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    androidx.compose.material3.Text(
                        text = "用邮箱登录浮标",
                        modifier = Modifier.semantics { heading() },
                        style = sayStyle(24f, c.ink, line = 33f / 24f).copy(fontWeight = FontWeight.SemiBold),
                    )
                    Say("发一封 6 位验证码到你的邮箱，免记密码。", 14.5f, color = c.sub, line = 22f / 14.5f)
                }

                if (serverExpanded) {
                    LabeledField(
                        label = "服务器地址",
                        value = serverAddress,
                        change = { serverAddress = it; errorNotice = null },
                        hint = "https://fubiao.example.com",
                        enabled = !busy,
                        keyboard = KeyboardOptions(
                            autoCorrectEnabled = false,
                            keyboardType = KeyboardType.Uri,
                            imeAction = ImeAction.Next,
                        ),
                    )
                } else {
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Say(
                            "服务器：${shownAddress(serverAddress)}",
                            13.5f,
                            Modifier.weight(1f),
                            color = c.sub,
                            line = 20f / 13.5f,
                        )
                        TideLink("更换服务器", enabled = !busy) { serverExpanded = true }
                    }
                }

                LabeledField(
                    label = "邮箱地址",
                    value = email,
                    change = { email = it; errorNotice = null },
                    hint = "name@example.com",
                    enabled = !busy,
                    keyboard = KeyboardOptions(
                        autoCorrectEnabled = false,
                        keyboardType = KeyboardType.Email,
                        imeAction = ImeAction.Next,
                    ),
                )

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    LabeledField(
                        label = "邀请码（首次使用填写，老用户可留空）",
                        value = inviteCode,
                        change = { inviteCode = it; errorNotice = null },
                        hint = "老用户可留空",
                        enabled = !busy,
                        keyboard = KeyboardOptions(
                            autoCorrectEnabled = false,
                            keyboardType = KeyboardType.Ascii,
                            capitalization = KeyboardCapitalization.Characters,
                            imeAction = ImeAction.Done,
                        ),
                        done = { if (isReadyToSendCode(serverAddress, email, busy)) sendCode(true) },
                    )
                    Say("已经注册过的邮箱可以留空。", 12.5f, color = c.sub, line = 18f / 12.5f)
                }

                errorNotice?.let { notice ->
                    LoginNoticeCard(notice)
                }

                TidePrimary(
                    label = if (busy) "正在发送…" else "发送验证码",
                    modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
                    enabled = isReadyToSendCode(serverAddress, email, busy),
                    act = { sendCode(moveToCodeStep = true) },
                )

                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                    IconLink(
                        icon = R.drawable.fubiao_scan,
                        label = "已有设备？扫码直接连",
                        color = c.teal,
                        enabled = !busy,
                    ) { app.go("scan") }
                }

                Spacer(Modifier.height(16.dp))

                Box(Modifier.fillMaxWidth().padding(top = 12.dp), contentAlignment = Alignment.Center) {
                    IconLink(
                        icon = R.drawable.fubiao_server,
                        label = "连接自己的服务器",
                        color = c.sub,
                        enabled = !busy,
                    ) { app.go("scan") }
                }

                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                    TideLink("隐私政策", color = c.sub) { showPrivacy = true }
                }
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    androidx.compose.material3.Text(
                        text = "查看你的邮箱",
                        modifier = Modifier.semantics { heading() },
                        style = sayStyle(24f, c.ink, line = 33f / 24f).copy(fontWeight = FontWeight.SemiBold),
                    )
                    AntiEnumerationCopy(email)
                }

                OtpCodeInput(
                    value = code,
                    onValueChange = { next ->
                        code = normalizeOtpCode(next)
                        codeInvalid = false
                        errorNotice = null
                    },
                    invalid = codeInvalid,
                    enabled = !busy,
                    focusRequester = otpFocus,
                    onDone = { if (isReadyToVerifyCode(code, busy)) verifyAndLogin() },
                )

                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    if (resendLeft > 0) {
                        Say(formatResendLabel(resendLeft), 13.5f, color = c.sub, line = 20f / 13.5f)
                    } else {
                        TideLink("重新发送", TideLinkFlush, enabled = !busy) {
                            sendCode(moveToCodeStep = false)
                        }
                    }
                    TideLink("换一个邮箱", enabled = !busy, act = ::goBackToEmail)
                }

                errorNotice?.let { notice ->
                    LoginNoticeCard(notice)
                }

                TidePrimary(
                    label = if (busy) "正在登录…" else "登录",
                    modifier = Modifier.fillMaxWidth().padding(top = 2.dp),
                    enabled = isReadyToVerifyCode(code, busy),
                    act = ::verifyAndLogin,
                )

                TideNotice(
                    tone = Tint.Field,
                    icon = R.drawable.fubiao_mail,
                    title = "验证码 10 分钟内有效",
                    detail = "连续输错 5 次会自动作废。没收到？看看垃圾箱；如果是第一次登录，请返回核对是否填了有效的邀请码。",
                )
            }
        }
        if (showPrivacy) {
            PrivacyPolicySheet(app, serverBaseUrl = serverAddress) { showPrivacy = false }
        }
    }
}

@Composable
private fun AntiEnumerationCopy(email: String) {
    val c = tones
    val trimmed = email.trim()
    val text = buildAnnotatedString {
        append("如果 ")
        withStyle(SpanStyle(color = c.ink, fontWeight = FontWeight.SemiBold)) {
            append(trimmed.ifBlank { "这个邮箱" })
        }
        append(" 可以登录，6 位验证码已经发出。")
    }
    androidx.compose.material3.Text(
        text = text,
        style = sayStyle(14.5f, c.sub, line = 22f / 14.5f),
    )
}

@Composable
private fun LoginNoticeCard(notice: LoginErrorNotice) {
    val icon = if (notice.tone == Tint.Error) R.drawable.fubiao_alert else R.drawable.fubiao_history
    TideNotice(
        tone = notice.tone,
        icon = icon,
        title = notice.title,
        detail = notice.detail,
        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
    )
}

@Composable
private fun IconLink(
    icon: Int,
    label: String,
    color: Color,
    enabled: Boolean,
    act: () -> Unit,
) {
    val tint = if (enabled) color else tones.sub
    Row(
        Modifier
            .clip(RoundedCornerShape(12.dp))
            .tideClick(enabled = enabled, action = act)
            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(painterResource(icon), null, Modifier.size(16.dp), tint = tint)
        Say(label, 14.5f, color = tint, strong = true, line = 22f / 14.5f)
    }
}

/**
 * 6 位数字验证码输入控件：
 * - 底层透明 BasicTextField 承接数字键盘、粘贴与读屏语义；
 * - 表层 6 个圆角方格统一使用四边同色同宽描边（绝不使用单边色条）。
 */
@Composable
private fun OtpCodeInput(
    value: String,
    onValueChange: (String) -> Unit,
    invalid: Boolean,
    enabled: Boolean,
    focusRequester: FocusRequester,
    onDone: () -> Unit,
) {
    val c = tones
    var focused by remember { mutableStateOf(false) }
    val digits = normalizeOtpCode(value)
    val activeSlot = digits.length.coerceAtMost(LOGIN_OTP_LENGTH - 1)

    Box(
        Modifier
            .fillMaxWidth()
            .clickable(remember { MutableInteractionSource() }, null, enabled = enabled) {
                runCatching { focusRequester.requestFocus() }
            },
    ) {
        Row(
            Modifier.fillMaxWidth().clearAndSetSemantics {},
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for (index in 0 until LOGIN_OTP_LENGTH) {
                val ch = digits.getOrNull(index)?.toString().orEmpty()
                val isCurrent = focused && index == activeSlot
                val shape = RoundedCornerShape(14.dp)
                val bg = if (isCurrent && !invalid) c.raised else c.field
                val borderModifier = when {
                    invalid -> Modifier.border(1.5.dp, c.rust, shape)
                    isCurrent -> Modifier.border(2.dp, c.teal, shape)
                    else -> Modifier
                }
                Box(
                    Modifier
                        .weight(1f)
                        .heightIn(min = 52.dp)
                        .clip(shape)
                        .background(bg)
                        .then(borderModifier),
                    contentAlignment = Alignment.Center,
                ) {
                    if (ch.isNotEmpty()) {
                        Num(ch, 22f, color = c.ink, weight = FontWeight.SemiBold, lineHeight = 26f)
                    }
                }
            }
        }

        BasicTextField(
            value = digits,
            onValueChange = onValueChange,
            modifier = Modifier
                .matchParentSize()
                .focusRequester(focusRequester)
                .onFocusChanged { focused = it.isFocused }
                .semantics { contentDescription = "6 位验证码" },
            enabled = enabled,
            singleLine = true,
            textStyle = sayStyle(22f, Color.Transparent, line = 26f / 22f),
            cursorBrush = SolidColor(Color.Transparent),
            keyboardOptions = KeyboardOptions(
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Number,
                imeAction = ImeAction.Done,
            ),
            keyboardActions = KeyboardActions(onDone = { onDone() }),
            decorationBox = { inner -> Box(Modifier.fillMaxSize()) { inner() } },
        )
    }
}

/**
 * 登录前已有本机内容归属确认弹层（挂在进程级 SpaceManager 状态流上，跨越界面重建不丢）。
 * 绝不自动合并或上传；仅当用户明确点击「放进这个账号」时才执行幂等移入。
 */
@Composable
internal fun LocalImportConfirmSheet(
    app: AppState,
    pending: PendingLocalImport,
) {
    val c = tones
    var migrating by remember(pending.target) { mutableStateOf(false) }
    var fetchedEmail by remember(pending.target) { mutableStateOf<String?>(null) }
    var errorMessage by remember(pending.target) { mutableStateOf("") }

    val cachedEmail = remember(pending.target, app.data.revision) {
        app.network.cachedAccount()?.email
    }
    LaunchedEffect(pending.target) {
        if (pending.emailHint.isNullOrBlank() && cachedEmail.isNullOrBlank()) {
            fetchedEmail = runCatching { app.network.fetchAccount().email }.getOrNull()
        }
    }
    val displayEmail = pending.emailHint?.ifBlank { null }
        ?: cachedEmail?.ifBlank { null }
        ?: fetchedEmail?.ifBlank { null }
        ?: "已登录账号"

    fun keepLocal() {
        if (migrating) return
        SpaceManager.clearPendingLocalImport(app.context)
    }

    fun moveToAccount() {
        if (migrating) return
        migrating = true
        errorMessage = ""
        app.scope.launch {
            val result = runCatching {
                kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                    SpaceManager.migrateDefaultToAccount(app.context, pending.target)
                }
            }
            result.onSuccess { outcome ->
                val (ok, message) = localImportResultToast(outcome)
                if (ok) {
                    SpaceManager.clearPendingLocalImport(app.context)
                    app.sync()
                    app.say(message, act = null)
                } else {
                    errorMessage = message
                    app.warn(message)
                    migrating = false
                }
            }.onFailure { failure ->
                errorMessage = Protocol.redactSensitive(failure.message.orEmpty())
                    .ifBlank { "没能移入，本机内容仍保留在原处。" }
                migrating = false
            }
        }
    }

    TideSheet(
        title = localImportSheetTitle(pending),
        close = ::keepLocal,
        dismissible = false,
    ) {
        Say(localImportSheetDetail(pending), 14.5f, color = c.sub, line = 22f / 14.5f)
        TintCard(Tint.Field) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(painterResource(R.drawable.fubiao_user), null, Modifier.size(17.dp), tint = c.teal)
                Say("当前登录：$displayEmail", 13.5f, color = c.ink, strong = true, line = 20f / 13.5f)
            }
        }
        if (errorMessage.isNotBlank()) {
            Say(
                errorMessage,
                13.5f,
                Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                color = c.rust,
                line = 20f / 13.5f,
            )
        }
        TidePair(
            secondary = "先留在本机",
            primary = if (migrating) "正在移入…" else "放进这个账号",
            onSecondary = ::keepLocal,
            onPrimary = ::moveToAccount,
            modifier = Modifier.padding(top = 6.dp),
            enabled = !migrating,
            secondaryEnabled = !migrating,
        )
        Say(
            localImportKeepNote(pending),
            12.5f,
            Modifier.fillMaxWidth(),
            color = c.sub,
            line = 18f / 12.5f,
            align = TextAlign.Center,
        )
    }
}
