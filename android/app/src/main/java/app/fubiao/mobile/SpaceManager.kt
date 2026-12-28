package app.fubiao.mobile

import android.content.Context
import app.fubiao.mobile.sunset.ShareImport
import app.fubiao.mobile.sunset.clearReadVisits
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong

/** 某个空间尚未上传到服务器的内容汇总。只读统计，不修改任何状态。 */
data class UnsentSummary(
    val space: AccountSpace,
    val pendingOperations: Int,
    val pendingRecords: Int,
    val conflicts: Int,
    val pendingRecordings: Int,
    val hasDrafts: Boolean,
) {
    val totalUnsentItems: Int get() = pendingRecords + pendingRecordings
    val hasUnsent: Boolean get() = pendingOperations > 0 || conflicts > 0 || pendingRecordings > 0
}

/** 删除某个空间的结果。存在未传内容且调用方未明确确认时，拒绝删除并返回待传统计。 */
sealed interface DeleteSpaceResult {
    data object Deleted : DeleteSpaceResult
    data class RequiresConfirmation(val unsent: UnsentSummary) : DeleteSpaceResult
}

/** 将默认空间中未绑定服务器的本机内容移入某账号空间的结果。 */
sealed interface MigrationResult {
    data class Completed(
        val recordsMigrated: Int,
        val pendingMigrated: Int,
        val attachmentsCopied: Int,
        val audioCopied: Int,
        val recordingsMigrated: Int,
        val draftsMigrated: Boolean,
    ) : MigrationResult

    data class Rejected(val reason: String) : MigrationResult
}

/** 登录后等待用户明确确认归属的默认空间本机内容摘要（绝不自动合并）。 */
data class PendingLocalImport(
    val target: AccountSpace.Account,
    val recordCount: Int,
    val recordingCount: Int,
    val hasDrafts: Boolean = false,
    val emailHint: String? = null,
) {
    val totalCount: Int get() = recordCount + recordingCount
}

/**
 * 纯逻辑判断：从默认空间切入账号空间时，若默认空间未绑定服务器且存在本机内容，
 * 返回待确认摘要供新空间界面弹出归属确认；否则返回 null。
 */
internal fun computePendingLocalImport(
    previous: AccountSpace,
    target: AccountSpace,
    defaultBoundToServer: Boolean,
    records: List<JSONObject>,
    recordingCount: Int,
    hasDrafts: Boolean = false,
    emailHint: String? = null,
): PendingLocalImport? {
    if (previous != AccountSpace.Default) return null
    if (target !is AccountSpace.Account) return null
    if (defaultBoundToServer) return null
    val aliveRecords = records.count { it.str("deleted_at").isBlank() }
    if (aliveRecords == 0 && recordingCount == 0 && !hasDrafts) return null
    return PendingLocalImport(
        target = target,
        recordCount = aliveRecords,
        recordingCount = recordingCount,
        hasDrafts = hasDrafts,
        emailHint = emailHint?.trim()?.takeIf { it.isNotEmpty() },
    )
}

/** 当前活动空间的只读会话快照，[generation] 每次切换递增以重建整棵界面状态树。 */
class SpaceSession internal constructor(
    val space: AccountSpace,
    val generation: Long,
    val store: Store,
    val network: Network,
)

internal enum class MigrationPhase {
    AfterFilesCopied,
    AfterDatabaseCommitted,
    AfterAuxiliaryPrefsCopied,
    AfterSourceCleaned,
}

internal interface SpaceSystemHooks {
    fun cancelWork(space: AccountSpace)
    fun scheduleWork(space: AccountSpace)
    fun clearRemindersAndNotifications(space: AccountSpace)
    fun refreshReminders(space: AccountSpace)
    fun clearTransientCaches()
    fun resetInMemoryState()
    fun refreshWidget()
    fun closeAndDeleteDatabase(space: AccountSpace)
    fun markSpaceDeleted(space: AccountSpace)
    fun unmarkSpaceDeleted(space: AccountSpace)
}

/**
 * 账号空间隔离、切换、退出、删除与默认空间移入的核心编排器。
 * 不直接依赖 Android 框架类，便于在 JVM 单元测试与真实本地服务端联调中复用完全相同的逻辑。
 */
internal class SpaceController(
    private val filesDir: File,
    private val cacheDir: File,
    private val pointer: ActiveSpacePointer,
    private val dataFor: (AccountSpace) -> SpaceData,
    private val vaultFor: (AccountSpace) -> TokenVault,
    private val auxPrefsFor: (AccountSpace) -> SpaceAuxiliaryPrefs,
    private val hooks: SpaceSystemHooks,
) {
    private val switchLock = Any()

    @Volatile
    private var cachedActive: AccountSpace? = null

    @Volatile
    private var pendingImportState: PendingLocalImport? = null

    @Volatile
    private var pendingEmailHint: Pair<String, String>? = null

    fun activeSpace(): AccountSpace = cachedActive ?: synchronized(switchLock) {
        cachedActive ?: pointer.read().also { cachedActive = it }
    }

    fun pendingLocalImport(): PendingLocalImport? = pendingImportState

    fun clearPendingLocalImport() = synchronized(switchLock) {
        pendingImportState = null
    }

    fun noteLoginEmailHint(accountId: String, email: String) = synchronized(switchLock) {
        val normalized = runCatching { AccountSpace.normalizeAccountId(accountId) }.getOrNull() ?: return@synchronized
        val trimmed = email.trim()
        if (trimmed.isNotEmpty()) pendingEmailHint = normalized to trimmed
    }

    fun clearLoginEmailHint(accountId: String? = null) = synchronized(switchLock) {
        val current = pendingEmailHint ?: return@synchronized
        if (accountId == null || current.first == runCatching { AccountSpace.normalizeAccountId(accountId) }.getOrNull()) {
            pendingEmailHint = null
        }
    }

    fun layoutFor(space: AccountSpace): SpaceLayout = SpaceLayout(space, filesDir, cacheDir)

    /** 列出本机已存在的账号空间（不含默认空间）。 */
    fun listAccountSpaces(): List<AccountSpace.Account> {
        val spacesDir = File(filesDir, "spaces")
        if (!spacesDir.isDirectory) return emptyList()
        return spacesDir.listFiles()
            .orEmpty()
            .filter { it.isDirectory }
            .mapNotNull { dir -> runCatching { AccountSpace.Account(dir.name) }.getOrNull() }
            .sortedBy { it.accountId }
    }

    /**
     * 原子切换到目标空间：
     * 1. 撤销旧空间的后台任务、闹钟、通知与共享临时缓存；
     * 2. 原子写入活动空间指针（中途被杀只能停在旧空间或新空间）；
     * 3. 清理进程内残留状态，为新空间重新登记闹钟和后台同步。
     */
    fun switchTo(target: AccountSpace): AccountSpace = synchronized(switchLock) {
        hooks.unmarkSpaceDeleted(target)
        val previous = activeSpace()
        if (previous != target) {
            val nextImport = if (previous == AccountSpace.Default && target is AccountSpace.Account) {
                val defaultData = dataFor(AccountSpace.Default)
                val defaultVault = vaultFor(AccountSpace.Default)
                val defaultAux = auxPrefsFor(AccountSpace.Default)
                val emailHint = pendingEmailHint?.takeIf { it.first == target.accountId }?.second
                pendingEmailHint = null
                val quickDraft = defaultData.quickDraft()
                val hasDrafts = quickDraft != QuickDraft(generation = quickDraft.generation) ||
                    defaultAux.readingDraftEntries().isNotEmpty()
                computePendingLocalImport(
                    previous = previous,
                    target = target,
                    defaultBoundToServer = isDefaultBoundToServer(defaultData, defaultVault),
                    records = defaultData.records(),
                    recordingCount = countPendingRecordings(defaultData, defaultAux),
                    hasDrafts = hasDrafts,
                    emailHint = emailHint,
                )
            } else {
                pendingEmailHint = null
                null
            }
            hooks.cancelWork(previous)
            hooks.clearRemindersAndNotifications(previous)
            hooks.clearTransientCaches()
            pointer.write(target)
            cachedActive = target
            pendingImportState = nextImport
            hooks.resetInMemoryState()
            hooks.refreshWidget()
            hooks.refreshReminders(target)
            hooks.scheduleWork(target)
        } else {
            // 确保指针已落盘，避免首次切换前状态不一致。
            if (target != AccountSpace.Default) pointer.write(target)
            cachedActive = target
        }
        target
    }

    /** 统计指定空间尚未传完的内容数量（只读，不切换空间）。 */
    fun countUnsent(space: AccountSpace): UnsentSummary {
        val data = dataFor(space)
        val aux = auxPrefsFor(space)
        val pendingOps = data.pending()
        val conflictIds = data.conflictIds()
        val pendingRecordIds = (pendingOps.map { it.target } + conflictIds).distinct()
        val recordings = countPendingRecordings(data, aux)
        val quickDraft = data.quickDraft()
        val hasQuickDraft = quickDraft != QuickDraft(generation = quickDraft.generation)
        val hasReadingDrafts = aux.readingDraftEntries().isNotEmpty()
        return UnsentSummary(
            space = space,
            pendingOperations = pendingOps.size,
            pendingRecords = pendingRecordIds.size,
            conflicts = conflictIds.size,
            pendingRecordings = recordings,
            hasDrafts = hasQuickDraft || hasReadingDrafts,
        )
    }

    private fun countPendingRecordings(data: SpaceData, aux: SpaceAuxiliaryPrefs): Int =
        aux.pendingRecordingEntries().entries.count { (_, raw) ->
            val audioId = runCatching { JSONObject(raw).str("audio") }.getOrDefault("")
            if (audioId.isBlank()) return@count false
            val file = runCatching { data.audio(audioId) }.getOrNull()
            file != null && file.isFile && file.length() > 0L &&
                data.get("sunset_recorded:$audioId").isEmpty() &&
                data.get("sunset_capture:$audioId").isEmpty()
        }

    /**
     * 停用当前空间，回到默认空间，原空间所有本机数据原样保留。
     * 可选 [clearCredentials] 为 true 时同时清除原空间的本机令牌，下次需重新登录。
     */
    fun deactivateCurrentSpace(clearCredentials: Boolean = false): AccountSpace = synchronized(switchLock) {
        val current = activeSpace()
        if (current == AccountSpace.Default) return@synchronized AccountSpace.Default
        if (clearCredentials) {
            vaultFor(current).clearToken()
        }
        switchTo(AccountSpace.Default)
    }

    /**
     * 删除某个账号空间（默认空间禁止删除）。
     * 空间内仍有未传内容时，必须由调用方显式传入 `confirmUnsent = true` 才执行删除；否则原样保留并返回待传统计。
     */
    fun deleteSpace(space: AccountSpace, confirmUnsent: Boolean = false): DeleteSpaceResult = synchronized(switchLock) {
        require(space is AccountSpace.Account) { "默认空间不能删除。" }
        val unsent = countUnsent(space)
        if (unsent.hasUnsent && !confirmUnsent) {
            return@synchronized DeleteSpaceResult.RequiresConfirmation(unsent)
        }
        if (activeSpace() == space) {
            switchTo(AccountSpace.Default)
        }
        if (pendingImportState?.target == space) pendingImportState = null
        if (pendingEmailHint?.first == space.accountId) pendingEmailHint = null
        hooks.cancelWork(space)
        hooks.clearRemindersAndNotifications(space)
        hooks.markSpaceDeleted(space)
        hooks.closeAndDeleteDatabase(space)
        vaultFor(space).wipeAll()
        auxPrefsFor(space).deleteAllPrefs()
        val layout = layoutFor(space)
        layout.spaceFilesRoot?.deleteRecursively()
        layout.spaceCacheRoot?.deleteRecursively()
        DeleteSpaceResult.Deleted
    }

    /**
     * 将默认空间中未绑定服务器的本机内容移入目标账号空间。
     * - 默认空间已绑定单人服务器时直接拒绝；
     * - 采用「先逐件复制校验文件 → 单事务幂等写入目标库 → 复制附属草稿 → 校验后再清理默认空间」协议，
     *   任意阶段中断后重新调用都可恢复，不重复入库、不丢附件。
     */
    fun migrateDefaultToAccount(target: AccountSpace.Account): MigrationResult =
        migrateDefaultToAccount(target, onPhase = {})

    internal fun migrateDefaultToAccount(
        target: AccountSpace.Account,
        onPhase: (MigrationPhase) -> Unit,
    ): MigrationResult = synchronized(switchLock) {
        val defaultData = dataFor(AccountSpace.Default)
        val defaultVault = vaultFor(AccountSpace.Default)
        if (isDefaultBoundToServer(defaultData, defaultVault)) {
            return@synchronized MigrationResult.Rejected("默认空间已绑定服务器，不能将内容移入其他账号。")
        }

        val targetData = dataFor(target)
        val defaultLayout = layoutFor(AccountSpace.Default)
        val targetLayout = layoutFor(target)
        val defaultAux = auxPrefsFor(AccountSpace.Default)
        val targetAux = auxPrefsFor(target)

        // Phase 1: 先复制全部音频与附件到目标空间（写临时文件 + fsync + 原子替换，绝不先删源文件）。
        val audioCopied = copyDirectoryFiles(defaultLayout.audioDir, targetLayout.audioDir, ".m4a")
        val attachmentsCopied = copyDirectoryFiles(defaultLayout.attachmentsDir, targetLayout.attachmentsDir, "")
        onPhase(MigrationPhase.AfterFilesCopied)

        // Phase 2: 在目标库单事务内幂等导入记录、待传、冲突、已送达与用户草稿元数据。
        val sourceRecords = defaultData.records()
        val sourcePending = defaultData.pending()
        val sourceConflicts = defaultData.conflictIds().mapNotNull { id ->
            defaultData.conflict(id)?.let { id to it }
        }.toMap()
        val sourceDelivered = defaultData.allDelivered()
        val sourceMeta = defaultData.allMetadata().filterKeys(::isMigratableMetadataKey)
        val sourceQuickDraft = defaultData.quickDraft().takeIf { it != QuickDraft(generation = it.generation) }

        val imported = targetData.importUserData(
            records = sourceRecords,
            pending = sourcePending,
            conflicts = sourceConflicts,
            delivered = sourceDelivered,
            metadata = sourceMeta,
            sourceQuickDraft = sourceQuickDraft,
        )
        onPhase(MigrationPhase.AfterDatabaseCommitted)

        // Phase 3: 幂等复制未存成录音与编辑页草稿（不动设备级 voice_hint）。
        val recordings = defaultAux.pendingRecordingEntries()
        val readingDrafts = defaultAux.readingDraftEntries()
        targetAux.putRecordingEntries(recordings)
        targetAux.putReadingDraftEntries(readingDrafts)
        onPhase(MigrationPhase.AfterAuxiliaryPrefsCopied)

        // Phase 4: 校验目标已落盘后，清理默认空间中已迁走的用户数据与已校验存在的源文件。
        hooks.clearRemindersAndNotifications(AccountSpace.Default)
        defaultData.clearMigratedUserData()
        defaultAux.clearRecordingEntries()
        defaultAux.clearReadingDraftEntries()
        deleteVerifiedCopiedFiles(defaultLayout.audioDir, targetLayout.audioDir, ".m4a")
        deleteVerifiedCopiedFiles(defaultLayout.attachmentsDir, targetLayout.attachmentsDir, "")
        onPhase(MigrationPhase.AfterSourceCleaned)

        if (activeSpace() == target) {
            hooks.refreshReminders(target)
            hooks.scheduleWork(target)
        }
        MigrationResult.Completed(
            recordsMigrated = imported.recordsImported,
            pendingMigrated = imported.pendingImported,
            attachmentsCopied = attachmentsCopied,
            audioCopied = audioCopied,
            recordingsMigrated = recordings.size,
            draftsMigrated = imported.draftMigrated || readingDrafts.isNotEmpty(),
        )
    }

    private fun isDefaultBoundToServer(data: SpaceData, vault: TokenVault): Boolean =
        vault.readToken().isNotEmpty() ||
            vault.serverId().isNotBlank() ||
            vault.baseUrl().isNotBlank() ||
            data.get("server_id").isNotBlank() ||
            data.get("base_url").isNotBlank()

    private fun isMigratableMetadataKey(key: String): Boolean = when {
        key in setOf("recent_searches", "tide_seen_relations") -> true
        key.startsWith("reply_draft:") -> true
        key.startsWith("local_message:") -> true
        key.startsWith("memory_editor:") -> true
        key.startsWith("review_snooze:") -> true
        key.startsWith("upload_hold:") -> true
        key.startsWith("sunset_capture:") -> true
        key.startsWith("sunset_recovered:") -> true
        key.startsWith("sunset_task_undo:") -> true
        key.startsWith("sunset_recorded:") -> true
        key.startsWith("sunset_ask_draft:") -> true
        key.startsWith("sunset_ask_scope:") -> true
        key.startsWith("sunset_ask_scope_of:") -> true
        key.startsWith("pending_error:") -> true
        else -> false
    }

    private fun isValidMediaFilename(name: String, suffix: String): Boolean {
        if (suffix.isNotEmpty() && !name.endsWith(suffix)) return false
        val id = if (suffix.isEmpty()) name else name.removeSuffix(suffix)
        return runCatching { UUID.fromString(id).toString() == id }.getOrDefault(false)
    }

    private fun copyDirectoryFiles(srcDir: File, dstDir: File, suffix: String): Int {
        if (!srcDir.isDirectory) return 0
        val files = srcDir.listFiles().orEmpty().filter { it.isFile && isValidMediaFilename(it.name, suffix) }
        if (files.isEmpty()) return 0
        dstDir.mkdirs()
        var copied = 0
        for (src in files) {
            val dst = File(dstDir, src.name)
            if (dst.isFile && dst.length() == src.length() && sha256(dst) == sha256(src)) {
                continue
            }
            val tmp = File(dstDir, "${src.name}.migtmp.${uuid()}")
            try {
                src.inputStream().use { input ->
                    FileOutputStream(tmp).use { output ->
                        input.copyTo(output)
                        output.flush()
                        output.fd.sync()
                    }
                }
                moveAtomically(tmp, dst)
                copied++
            } catch (failure: Throwable) {
                runCatching { tmp.delete() }
                throw failure
            }
        }
        return copied
    }

    private fun deleteVerifiedCopiedFiles(srcDir: File, dstDir: File, suffix: String) {
        if (!srcDir.isDirectory) return
        val files = srcDir.listFiles().orEmpty().filter { it.isFile && isValidMediaFilename(it.name, suffix) }
        for (src in files) {
            val dst = File(dstDir, src.name)
            if (dst.isFile && dst.length() == src.length()) {
                src.delete()
            }
        }
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(16 * 1024)
            while (true) {
                val read = input.read(buf)
                if (read <= 0) break
                digest.update(buf, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun moveAtomically(source: File, target: File) {
        try {
            Files.move(
                source.toPath(),
                target.toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
        } catch (_: AtomicMoveNotSupportedException) {
            Files.move(source.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING)
        }
    }
}

/**
 * Android 进程级空间管理器：对外提供空间切换、未传统计、停用空间、删除空间和默认空间移入接口。
 */
object SpaceManager {
    private val generations = AtomicLong(1L)

    @Volatile
    private var controller: SpaceController? = null

    @Volatile
    private var sessions: MutableStateFlow<SpaceSession>? = null

    private val pendingLocalImport = MutableStateFlow<PendingLocalImport?>(null)
    private val pendingNotice = MutableStateFlow<String?>(null)

    fun postNotice(message: String) {
        pendingNotice.value = message.trim().takeIf { it.isNotEmpty() }
    }

    fun consumeNotice(): String? {
        val current = pendingNotice.value ?: return null
        pendingNotice.value = null
        return current
    }

    fun ensureInitialized(context: Context) {
        val app = context.applicationContext ?: context
        if (controller != null) return
        synchronized(this) {
            if (controller != null) return
            val created = SpaceController(
                filesDir = app.filesDir,
                cacheDir = app.cacheDir,
                pointer = ActiveSpacePointer.of(app),
                dataFor = { space -> Store.of(app, space).asSpaceData() },
                vaultFor = { space -> AndroidTokenVault(app, space) },
                auxPrefsFor = { space -> AndroidSpaceAuxiliaryPrefs(app, space) },
                hooks = AndroidSpaceSystemHooks(app),
            )
            controller = created
            Store.activeSpaceResolver = { created.activeSpace() }
            Network.spaceActivator = { ctx, target -> switchTo(ctx, target) }
            val initial = created.activeSpace()
            sessions = MutableStateFlow(buildSession(app, initial))
        }
    }

    fun activeSpace(context: Context): AccountSpace {
        ensureInitialized(context)
        return checkNotNull(controller).activeSpace()
    }

    fun sessionFlow(context: Context): StateFlow<SpaceSession> {
        ensureInitialized(context)
        return checkNotNull(sessions).asStateFlow()
    }

    fun currentSession(context: Context): SpaceSession = sessionFlow(context).value

    /** 进程级待确认归属的本机内容状态流：跨越 session.generation 界面重建而不丢失。 */
    fun pendingLocalImportFlow(context: Context): StateFlow<PendingLocalImport?> {
        ensureInitialized(context)
        return pendingLocalImport.asStateFlow()
    }

    fun clearPendingLocalImport(context: Context) {
        ensureInitialized(context)
        checkNotNull(controller).clearPendingLocalImport()
        pendingLocalImport.value = null
    }

    fun noteLoginEmailHint(accountId: String, email: String) {
        controller?.noteLoginEmailHint(accountId, email)
    }

    fun clearLoginEmailHint(accountId: String? = null) {
        controller?.clearLoginEmailHint(accountId)
    }

    fun listAccountSpaces(context: Context): List<AccountSpace.Account> {
        ensureInitialized(context)
        return checkNotNull(controller).listAccountSpaces()
    }

    fun switchTo(context: Context, target: AccountSpace): SpaceSession {
        val app = context.applicationContext ?: context
        ensureInitialized(app)
        val ctrl = checkNotNull(controller)
        val switched = ctrl.switchTo(target)
        // 先更新待确认归属状态再发布新会话，保证新账号空间首帧即可接手弹层。
        pendingLocalImport.value = ctrl.pendingLocalImport()
        val flow = checkNotNull(sessions)
        val current = flow.value
        if (current.space == switched) return current
        val next = buildSession(app, switched)
        flow.value = next
        return next
    }

    /** 列出某个空间还没传完的内容数量（只读，不修改任何状态）。 */
    fun countUnsent(context: Context, space: AccountSpace): UnsentSummary {
        ensureInitialized(context)
        return checkNotNull(controller).countUnsent(space)
    }

    /** 停用当前空间，回到默认空间，数据原样保留。 */
    fun deactivateCurrentSpace(context: Context, clearCredentials: Boolean = false): AccountSpace {
        val app = context.applicationContext ?: context
        ensureInitialized(app)
        val ctrl = checkNotNull(controller)
        val next = ctrl.deactivateCurrentSpace(clearCredentials)
        pendingLocalImport.value = ctrl.pendingLocalImport()
        val flow = checkNotNull(sessions)
        if (flow.value.space != next) {
            flow.value = buildSession(app, next)
        }
        return next
    }

    /**
     * 删除某个账号空间。仍有未传内容时必须由调用方传入 `confirmUnsent = true` 明确确认。
     * 本期不在任何界面或后台流程中自动调用。
     */
    fun deleteSpace(
        context: Context,
        space: AccountSpace,
        confirmUnsent: Boolean = false,
    ): DeleteSpaceResult {
        val app = context.applicationContext ?: context
        ensureInitialized(app)
        val ctrl = checkNotNull(controller)
        val result = ctrl.deleteSpace(space, confirmUnsent)
        pendingLocalImport.value = ctrl.pendingLocalImport()
        val flow = checkNotNull(sessions)
        val active = ctrl.activeSpace()
        if (flow.value.space != active) {
            flow.value = buildSession(app, active)
        }
        return result
    }

    /**
     * 把默认空间中未绑定服务器的内容移入指定账号空间。
     * 中断可恢复、重复执行不重复入库、不丢附件；默认空间已绑定单人服务器时拒绝。
     * 本期不自动调用。
     */
    fun migrateDefaultToAccount(context: Context, target: AccountSpace.Account): MigrationResult {
        ensureInitialized(context)
        return checkNotNull(controller).migrateDefaultToAccount(target)
    }

    private fun buildSession(app: Context, space: AccountSpace): SpaceSession = SpaceSession(
        space = space,
        generation = generations.incrementAndGet(),
        store = Store.of(app, space),
        network = Network.forSpace(app, space),
    )
}

private class AndroidSpaceSystemHooks(private val app: Context) : SpaceSystemHooks {
    override fun cancelWork(space: AccountSpace) {
        runCatching { SyncWorker.cancelForSpace(app, space) }
    }

    override fun scheduleWork(space: AccountSpace) {
        runCatching {
            SyncWorker.periodic(app, space)
            if (Network.forSpace(app, space).paired) SyncWorker.enqueue(app, space)
        }
    }

    override fun clearRemindersAndNotifications(space: AccountSpace) {
        runCatching { Reminders.clearForSpace(app, space) }
    }

    override fun refreshReminders(space: AccountSpace) {
        runCatching { Reminders.refresh(app, space) }
    }

    override fun clearTransientCaches() {
        for (dirName in listOf("camera", "open_attachments", "share")) {
            runCatching { File(app.cacheDir, dirName).deleteRecursively() }
        }
    }

    override fun resetInMemoryState() {
        runCatching { clearReadVisits() }
        runCatching { ShareImport.clearCompleted() }
    }

    override fun refreshWidget() {
        runCatching { Edition.resetWidget(app) }
    }

    override fun closeAndDeleteDatabase(space: AccountSpace) {
        Store.closeAndRemove(space)
        val dbName = SpaceLayout.of(app, space).databaseName
        runCatching { app.deleteDatabase(dbName) }
    }

    override fun markSpaceDeleted(space: AccountSpace) {
        Network.deletedSpaces.add(space.spaceId)
    }

    override fun unmarkSpaceDeleted(space: AccountSpace) {
        Network.deletedSpaces.remove(space.spaceId)
    }
}
