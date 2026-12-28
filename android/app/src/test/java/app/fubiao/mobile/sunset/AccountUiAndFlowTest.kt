package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.time.ZoneId

class AccountUiAndFlowTest {
    @get:Rule
    val temp = TemporaryFolder()

    private val shanghai = ZoneId.of("Asia/Shanghai")

    private fun account(
        plan: String = "体验",
        email: String? = "lin@example.com",
        usedModel: Int = 18,
        limitModel: Int = 100,
        usedSocial: Int = 2,
        limitSocial: Int = 5,
        usedTranscribe: Int = 12,
        limitTranscribe: Int = 60,
        usedStorage: Long = 128L * 1024 * 1024,
        limitStorage: Long = 1024L * 1024 * 1024,
        monthlyAllowanceUsedUp: Boolean = false,
        servicePaused: Boolean = false,
        dailyResetsAt: String = "2026-12-26T16:00:00Z",
        monthlyResetsAt: String = "2026-12-31T16:00:00Z",
    ) = AccountInfo(
        accountId = "acc-1",
        email = email,
        plan = plan,
        limits = AccountAmounts(limitModel, limitSocial, limitTranscribe, limitStorage),
        used = AccountAmounts(usedModel, usedSocial, usedTranscribe, usedStorage),
        dailyResetsAt = dailyResetsAt,
        monthlyResetsAt = monthlyResetsAt,
        monthlyAllowanceUsedUp = monthlyAllowanceUsedUp,
        servicePaused = servicePaused,
        raw = JSONObject(),
    )

    private fun apiError(status: Int, code: String, message: String = "", retryAfter: Long = 0L) =
        ApiError(status, json("error" to json("code" to code, "message" to message)), retryAfter)

    @Test
    fun loginRouteAndHostedServerFieldVisibility() {
        assertEquals("login", landing("login"))
        assertTrue(shouldShowServerFieldByDefault(""))
        assertFalse(shouldShowServerFieldByDefault("https://fubiao.example.com"))
        assertEquals("https://buoy.plusdoit.com", DEFAULT_HOSTED_SERVER_URL)
        assertFalse(shouldShowServerFieldByDefault())
        assertEquals("https://buoy.plusdoit.com", initialLoginServerAddress())
        assertEquals("https://custom.example.com", initialLoginServerAddress("https://fubiao.example.com", " https://custom.example.com "))
        assertEquals("https://fubiao.example.com", initialLoginServerAddress("https://fubiao.example.com", ""))
    }

    @Test
    fun loginValidationAndOtpNormalization() {
        assertTrue(isValidServerAddressInput("https://fubiao.example.com"))
        assertTrue(isValidServerAddressInput("https://fubiao.example.com/"))
        assertTrue(isValidServerAddressInput("http://10.0.2.2:18741"))
        assertTrue(isValidServerAddressInput("http://127.0.0.1:18741"))
        assertFalse(isValidServerAddressInput("http://example.com"))
        assertFalse(isValidServerAddressInput("https://example.com/sub"))
        assertFalse(isValidServerAddressInput("https://user:pass@example.com"))
        assertFalse(isValidServerAddressInput(""))

        assertTrue(isValidEmailAddress("lin@example.com"))
        assertFalse(isValidEmailAddress("lin"))
        assertFalse(isValidEmailAddress("lin@"))
        assertFalse(isValidEmailAddress("lin@example"))
        assertFalse(isValidEmailAddress("a b@example.com"))

        assertEquals("482917", normalizeOtpCode("482-917"))
        assertEquals("482917", normalizeOtpCode("验证码 482917999"))
        assertTrue(isReadyToSendCode("https://fubiao.example.com", "lin@example.com", busy = false))
        assertFalse(isReadyToSendCode("https://fubiao.example.com", "lin@example.com", busy = true))
        assertFalse(isReadyToSendCode("", "lin@example.com", busy = false))
        assertTrue(isReadyToVerifyCode("482917", busy = false))
        assertFalse(isReadyToVerifyCode("48291", busy = false))
        assertFalse(isReadyToVerifyCode("482917", busy = true))
    }

    @Test
    fun antiEnumerationAndResendCooldownCopy() {
        assertEquals(
            "如果 lin@example.com 可以登录，6 位验证码已经发出。",
            antiEnumerationMessage(" lin@example.com "),
        )
        assertEquals("58 秒后可重新发送", formatResendLabel(58))
        assertEquals("重新发送", formatResendLabel(0))
        assertEquals(45, resendCountdownAfterError(apiError(429, "rate_limited", retryAfter = 45)))
        assertNull(resendCountdownAfterError(apiError(429, "rate_limited", retryAfter = 0)))
        assertNull(resendCountdownAfterError(apiError(403, "login_failed")))
    }

    @Test
    fun loginErrorMappingRedactsSensitiveData() {
        val failed = describeLoginError(apiError(403, "login_failed", "bad code 482917 for lin@example.com"))
        assertEquals(Tint.Error, failed.tone)
        assertEquals("验证码不对，或已经过期", failed.title)
        assertFalse("482917" in failed.detail)
        assertFalse("lin@example.com" in failed.detail)

        val limited = describeLoginError(apiError(429, "rate_limited", retryAfter = 45))
        assertEquals(Tint.Warn, limited.tone)
        assertTrue("45 秒" in limited.detail)

        val upgrade = describeLoginError(apiError(409, "client_upgrade_required"))
        assertEquals(Tint.Warn, upgrade.tone)
        assertTrue(upgrade.isUpgradeRequired)
        assertEquals("请先更新浮标再登录", upgrade.title)

        val unsupported = describeLoginError(apiError(503, "capability_unavailable"))
        assertEquals("这台服务器不支持邮箱登录", unsupported.title)

        val offline = describeLoginError(IOException("timeout"))
        assertEquals("连不上这台服务器", offline.title)

        val leaky = describeLoginError(
            IllegalStateException("token shy_secret_123456 email lin@example.com invite FB-INV-9999 code 654321"),
            email = "lin@example.com",
            inviteCode = "FB-INV-9999",
            code = "654321",
        )
        assertFalse("shy_secret_123456" in leaky.detail)
        assertFalse("lin@example.com" in leaky.detail)
        assertFalse("FB-INV-9999" in leaky.detail)
        assertFalse("654321" in leaky.detail)
    }

    @Test
    fun quotaFormattingAndAlertsHideCosts() {
        assertEquals("体验", formatPlanLabel("体验"))
        assertEquals("标准", formatPlanLabel(" "))
        assertEquals("0 B", formatStorageBytes(0))
        assertEquals("512 B", formatStorageBytes(512))
        assertEquals("2 KB", formatStorageBytes(2048))
        assertEquals("128 MB", formatStorageBytes(128L * 1024 * 1024))
        assertEquals("1 GB", formatStorageBytes(1024L * 1024 * 1024))
        assertEquals("1.5 GB", formatStorageBytes(1536L * 1024 * 1024))

        val items = buildQuotaItems(account())
        assertEquals(4, items.size)
        assertEquals("18 / 100 次", items[0].valueText)
        assertEquals("2 / 5 次", items[1].valueText)
        assertEquals("12 / 60 分钟", items[2].valueText)
        assertEquals("128 MB / 1 GB", items[3].valueText)
        assertTrue(items.none { it.exhausted })
        assertTrue(items.none { "$" in it.valueText || "美元" in it.valueText || "元" in it.valueText })
        assertNull(buildQuotaAlert(account(), shanghai))

        val paused = buildQuotaAlert(account(servicePaused = true), shanghai)!!
        assertEquals("服务本月暂停智能处理", paused.title)
        assertTrue("1 月 1 日 00:00" in paused.detail)
        assertTrue("收录、全文搜索和提醒照常" in paused.detail)

        val monthly = buildQuotaAlert(account(monthlyAllowanceUsedUp = true), shanghai)!!
        assertEquals("本月智能处理额度已用完", monthly.title)
        assertTrue("收录、全文搜索和提醒照常" in monthly.detail)

        val modelFull = buildQuotaAlert(account(usedModel = 100, limitModel = 100), shanghai)!!
        assertEquals("今日模型调用已用完", modelFull.title)
        assertTrue("12 月 27 日 00:00" in modelFull.detail)

        val storageFull = buildQuotaAlert(account(usedStorage = 1024L * 1024 * 1024, limitStorage = 1024L * 1024 * 1024), shanghai)!!
        assertEquals("附件空间已用完", storageFull.title)
        assertTrue("文字和链接仍可正常收录" in storageFull.detail)
    }

    @Test
    fun multiUserAccountModeKeepsSingleUserUntouched() {
        assertFalse(isMultiUserAccountSpace(AccountSpace.Default, paired = false))
        assertFalse(isMultiUserAccountSpace(AccountSpace.Default, paired = true))
        assertFalse(isMultiUserAccountSpace(AccountSpace.Account("acc-1"), paired = false))
        assertTrue(isMultiUserAccountSpace(AccountSpace.Account("acc-1"), paired = true))
    }

    @Test
    fun signOutBranchingHandlesCleanAndUnsentCases() {
        val acc = AccountSpace.Account("acc-1")
        val clean = UnsentSummary(acc, 0, 0, 0, 0, hasDrafts = false)
        assertEquals(SignOutMode.Clean, signOutMode(clean))

        val unsent = UnsentSummary(acc, 3, 2, 0, 1, hasDrafts = false)
        assertEquals(SignOutMode.HasUnsent, signOutMode(unsent))
        assertEquals(3, signOutUnsentCount(unsent))
        assertEquals("还有 3 条没传上去", signOutUnsentTitle(unsent))
        val detail = signOutUnsentDetail(unsent)
        assertTrue("1 段录音" in detail)
        assertTrue("2 条记录" in detail)
        assertTrue("换别人登录也看不到" in detail)

        val conflictOnly = UnsentSummary(acc, 0, 0, 2, 0, hasDrafts = false)
        assertEquals(SignOutMode.HasUnsent, signOutMode(conflictOnly))
        assertEquals(2, signOutUnsentCount(conflictOnly))
        assertEquals("还有 2 处改动待确认", signOutUnsentTitle(conflictOnly))
    }

    @Test
    fun localImportPureLogicCoversAllGuards() {
        val acc = AccountSpace.Account("acc-1")
        val alive = json("id" to "r1")
        val deleted = json("id" to "r2", "deleted_at" to "2026-12-26T00:00:00Z")

        val prompt = computePendingLocalImport(
            previous = AccountSpace.Default,
            target = acc,
            defaultBoundToServer = false,
            records = listOf(alive, deleted),
            recordingCount = 2,
            hasDrafts = false,
            emailHint = " lin@example.com ",
        )!!
        assertEquals(acc, prompt.target)
        assertEquals(1, prompt.recordCount)
        assertEquals(2, prompt.recordingCount)
        assertEquals(3, prompt.totalCount)
        assertEquals("lin@example.com", prompt.emailHint)
        assertEquals("把本机的 3 条放进这个账号吗？", localImportSheetTitle(prompt))
        assertTrue("不会自动上传" in localImportSheetDetail(prompt))

        // 已绑定服务器、非默认空间切换、只有已删除记录或空设备都不弹确认
        assertNull(computePendingLocalImport(AccountSpace.Default, acc, true, listOf(alive), 0))
        assertNull(computePendingLocalImport(AccountSpace.Account("acc-0"), acc, false, listOf(alive), 0))
        assertNull(computePendingLocalImport(AccountSpace.Default, AccountSpace.Default, false, listOf(alive), 0))
        assertNull(computePendingLocalImport(AccountSpace.Default, acc, false, listOf(deleted), 0))

        val draftOnly = computePendingLocalImport(AccountSpace.Default, acc, false, emptyList(), 0, hasDrafts = true)!!
        assertEquals("把本机的草稿放进这个账号吗？", localImportSheetTitle(draftOnly))
        assertTrue("这些草稿仅留本机" in localImportKeepNote(draftOnly))
        assertTrue(localImportKeepNote(prompt).length <= 28)
    }

    @Test
    fun taskRowDoesNotDuplicateDiscussionRoundsAndWideQuietHeaderClearsSearchIcon() {
        val task = JSONObject()
            .put("id", "task-1")
            .put("type", "task")
            .put("title", "测试待办")
            .put("raw_text", "测试待办")
            .put("captured_at", "2026-12-26T08:00:00Z")
            .put("reminder_state", "scheduled")
            .put("remind_at", "2026-12-27T07:00:00Z")
        val row = buildRowModel(
            record = task,
            now = java.time.Instant.parse("2026-12-26T10:00:00Z"),
            zone = ZoneId.of("Asia/Shanghai"),
            paired = true,
            sync = RecordSync.Synced,
            rounds = 2,
        )
        assertEquals(2, row.discussionRounds)
        assertFalse("聊过" in row.meta.text)

        assertEquals(206f, quietPaperTopDp(androidx.compose.ui.unit.Dp(347f), androidx.compose.ui.unit.Dp(36f)).value, 0.01f)
        val wideWidth = 411.4f
        val statusTop = 24f
        val paperTop = quietPaperTopDp(androidx.compose.ui.unit.Dp(wideWidth), androidx.compose.ui.unit.Dp(statusTop)).value
        val scale = wideWidth / SeaPaths.Width
        val seaHeight = seaHeightForPaperTop(androidx.compose.ui.unit.Dp(paperTop), androidx.compose.ui.unit.Dp(wideWidth)).value + 28f
        val spireY = (seaHeight - SeaPaths.Height * scale) + 144.5f * scale
        val searchIconBottomY = statusTop + 26f + 11f
        assertTrue("灯塔塔顶 ($spireY dp) 应低于顶栏搜索图标底边 ($searchIconBottomY dp)", spireY > searchIconBottomY)
    }

    @Test
    fun spaceControllerPreservesPendingLocalImportAcrossSwitchAndNeverAutoMerges() {
        val filesDir = temp.newFolder("files")
        val cacheDir = temp.newFolder("cache")
        val pointer = ActiveSpacePointer(File(filesDir, ActiveSpacePointer.FILE_NAME))
        val stores = HashMap<AccountSpace, AccountIsolationAndProtocolTest.TestSpaceData>()
        val vaults = HashMap<AccountSpace, FakeVault>()
        val aux = HashMap<AccountSpace, FakeAux>()
        val hooks = object : SpaceSystemHooks {
            override fun cancelWork(space: AccountSpace) {}
            override fun scheduleWork(space: AccountSpace) {}
            override fun clearRemindersAndNotifications(space: AccountSpace) {}
            override fun refreshReminders(space: AccountSpace) {}
            override fun clearTransientCaches() {}
            override fun resetInMemoryState() {}
            override fun refreshWidget() {}
            override fun closeAndDeleteDatabase(space: AccountSpace) {}
            override fun markSpaceDeleted(space: AccountSpace) {}
            override fun unmarkSpaceDeleted(space: AccountSpace) {}
        }

        fun dataFor(space: AccountSpace) = stores.getOrPut(space) {
            AccountIsolationAndProtocolTest.TestSpaceData(space, SpaceLayout(space, filesDir, cacheDir))
        }
        fun vaultFor(space: AccountSpace) = vaults.getOrPut(space) { FakeVault() }
        fun auxFor(space: AccountSpace) = aux.getOrPut(space) { FakeAux() }

        val controller = SpaceController(filesDir, cacheDir, pointer, ::dataFor, ::vaultFor, ::auxFor, hooks)
        dataFor(AccountSpace.Default).local(json("id" to "local-1", "title" to "本地想法", "original_text" to "本地想法"))
        val accA = AccountSpace.Account("acc-a")

        // 账号不匹配的 emailHint 不会泄露到目标账号
        controller.noteLoginEmailHint("acc-other", "wrong@example.com")
        controller.switchTo(accA)
        val pending = controller.pendingLocalImport()!!
        assertEquals(accA, pending.target)
        assertEquals(1, pending.recordCount)
        assertNull(pending.emailHint)
        // 绝不自动合并到账号空间
        assertTrue(dataFor(accA).records().isEmpty())
        assertEquals(1, dataFor(AccountSpace.Default).records().size)

        // 退出并回到默认空间时自动清掉针对旧账号的待确认状态
        controller.deactivateCurrentSpace(clearCredentials = true)
        assertNull(controller.pendingLocalImport())

        // 匹配的 emailHint 随切换进入待确认状态，且不会自动合并
        controller.noteLoginEmailHint("acc-a", "lin@example.com")
        controller.switchTo(accA)
        assertEquals("lin@example.com", controller.pendingLocalImport()?.emailHint)
        controller.clearPendingLocalImport()
        assertNull(controller.pendingLocalImport())
    }

    @Test
    fun deleteAccountFormValidationAndErrorMapping() {
        assertFalse(isAccountDeleteReady("", "lin@example.com", "lin@example.com", busy = false))
        assertFalse(isAccountDeleteReady("删除账号", "lin@example.com", "lin@example.com", busy = false))
        assertFalse(isAccountDeleteReady("注销账号", "", "lin@example.com", busy = false))
        assertFalse(isAccountDeleteReady("注销账号", "other@example.com", "lin@example.com", busy = false))
        assertFalse(isAccountDeleteReady("注销账号", "lin@example.com", "lin@example.com", busy = true))
        assertTrue(isAccountDeleteReady(" 注销账号 ", " LIN@Example.com ", "lin@example.com", busy = false))

        assertTrue(isAccountDeleteReady("注销账号", "", null, busy = false))
        assertTrue(isAccountDeleteReady("注销账号", "", "   ", busy = false))
        assertFalse(isAccountDeleteReady("注销账号", "", null, busy = true))

        val badValidation = describeDeleteAccountError(
            apiError(400, "validation_error", "bad lin@example.com shy_tok"),
            email = "lin@example.com",
        )
        assertTrue("核对" in badValidation && "没有删除" in badValidation)
        assertFalse("lin@example.com" in badValidation)
        assertFalse("shy_tok" in badValidation)

        val unavail = describeDeleteAccountError(apiError(503, "capability_unavailable"))
        assertTrue("不支持自助注销" in unavail && "保留" in unavail)

        val unauth = describeDeleteAccountError(apiError(401, "unauthorized"))
        assertTrue("登录已失效" in unauth && "保留" in unauth)

        val offline = describeDeleteAccountError(IOException("timeout"))
        assertTrue("连不上服务器" in offline && "都还在" in offline)
    }

    @Test
    fun exportArchiveFilenameFormatsDateInZone() {
        val instant = java.time.Instant.parse("2026-12-26T16:30:00Z")
        assertEquals("fubiao-20261227.zip", exportArchiveFilename(instant, shanghai))
        assertEquals("fubiao-20261226.zip", exportArchiveFilename(instant, ZoneId.of("UTC")))
    }

    @Test
    fun privacyPolicyContentAndChangedFilesRespectComplianceRules() {
        val policyText = buildString {
            appendLine(PRIVACY_POLICY_INTRO)
            for (section in PRIVACY_POLICY_SECTIONS) {
                appendLine(section.title)
                section.bullets.forEach { appendLine(it) }
            }
        }
        assertTrue(PRIVACY_POLICY_SECTIONS.size >= 6)
        for (required in listOf("境内存储", "隔离", "境内已备案的大模型", "提炼成功后立即丢弃原文", "保留原文正文", "portable.json", "自托管", "立即停用账号", "30 天")) {
            assertTrue("隐私政策正文缺少要点：$required", required in policyText)
        }
        val moneyRegex = Regex("""[$¥]|\d+\s*(元|美元|USD|RMB|CNY)|美元|人民币""")
        assertFalse("隐私政策正文不得出现费用金额", moneyRegex.containsMatchIn(policyText))
        assertFalse("隐私政策正文不得出现端到端加密承诺", "端到端" in policyText)
        assertFalse("隐私政策正文不得出现只有你能看到承诺", "只有你能看到" in policyText)
        assertFalse("隐私政策正文不得使用中点", "·" in policyText)

        // Kotlin 源码中的字符串插值会使用 $var / ${expr}，因此金额检查需匹配实际货币表达。
        val sourceMoneyRegex = Regex("""[$¥]\s*\d|\d+\s*(元|美元|USD|RMB|CNY)|美元|人民币""")
        val files = listOf(
            "src/main/java/app/fubiao/mobile/sunset/AccountLogic.kt",
            "src/main/java/app/fubiao/mobile/sunset/LoginPage.kt",
            "src/main/java/app/fubiao/mobile/sunset/SettingPages.kt",
        )
        for (path in files) {
            val text = File(path).readText()
            assertFalse("$path must not contain E2EE claim", "端到端" in text)
            assertFalse("$path must not contain only-you claim", "只有你能看到" in text)
            assertFalse("$path must not contain cost amount", sourceMoneyRegex.containsMatchIn(text))
            assertFalse("$path must not hardcode Color(0x", "Color(0x" in text)
            assertFalse("$path must not use middot", "·" in text)
            assertFalse("$path must not use single-edge border-left", "border-left" in text)
        }
    }

    @Test
    fun newLoginAndAccountFilesRespectCopyAndBorderRules() {
        val files = listOf(
            "src/main/java/app/fubiao/mobile/sunset/AccountLogic.kt",
            "src/main/java/app/fubiao/mobile/sunset/LoginPage.kt",
        )
        for (path in files) {
            val text = File(path).readText()
            assertFalse("$path must not contain E2EE claim", "端到端" in text)
            assertFalse("$path must not contain only-you claim", "只有你能看到" in text)
            assertFalse("$path must not hardcode Color(0x", "Color(0x" in text)
            assertFalse("$path must not use middot", "·" in text)
            assertFalse("$path must not use single-edge border-left", "border-left" in text)
        }
    }

    private class FakeVault : TokenVault {
        private var token = ""
        private var baseUrl = ""
        private var serverId = ""
        private var deviceId = ""
        private var accountId = ""
        override fun readToken() = token
        override fun write(token: String, baseUrl: String, serverId: String, deviceId: String, accountId: String) {
            this.token = token; this.baseUrl = baseUrl; this.serverId = serverId; this.deviceId = deviceId; this.accountId = accountId
        }
        override fun writeMetadata(baseUrl: String, serverId: String, deviceId: String, accountId: String) {
            this.baseUrl = baseUrl; this.serverId = serverId; this.deviceId = deviceId; this.accountId = accountId
        }
        override fun baseUrl() = baseUrl
        override fun serverId() = serverId
        override fun deviceId() = deviceId
        override fun accountId() = accountId
        override fun clearToken() { token = "" }
        override fun wipeAll() { token = ""; baseUrl = ""; serverId = ""; deviceId = ""; accountId = "" }
    }

    private class FakeAux : SpaceAuxiliaryPrefs {
        override fun pendingRecordingEntries() = emptyMap<String, String>()
        override fun putRecordingEntries(entries: Map<String, String>) {}
        override fun clearRecordingEntries() {}
        override fun readingDraftEntries() = emptyMap<String, String>()
        override fun putReadingDraftEntries(entries: Map<String, String>) {}
        override fun clearReadingDraftEntries() {}
        override fun deleteAllPrefs() {}
    }
}
