package app.fubiao.mobile

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

private val VALID_ACCOUNT_ID = Regex("^[a-z0-9][a-z0-9_-]{0,63}$")

/**
 * 本机资料空间的身份标识。
 * - [Default]：单人服务与未连服务器用户的默认空间，路径、文件名和密钥别名与旧版完全一致。
 * - [Account]：多用户服务的账号独立空间，按 `account_id` 完全隔离。
 */
sealed class AccountSpace {
    abstract val spaceId: String
    abstract val accountId: String?

    data object Default : AccountSpace() {
        override val spaceId: String = DEFAULT_SPACE_ID
        override val accountId: String? = null
    }

    data class Account(private val rawAccountId: String) : AccountSpace() {
        override val accountId: String = normalizeAccountId(rawAccountId)
        override val spaceId: String = "$ACCOUNT_SPACE_PREFIX$accountId"
    }

    companion object {
        const val DEFAULT_SPACE_ID = "default"
        const val ACCOUNT_SPACE_PREFIX = "account:"

        fun normalizeAccountId(raw: String): String {
            val normalized = raw.trim().lowercase()
            require(VALID_ACCOUNT_ID.matches(normalized)) { "账号标识格式无效。" }
            return normalized
        }

        fun fromId(raw: String?): AccountSpace {
            val value = raw?.trim().orEmpty()
            return when {
                value.isEmpty() || value == DEFAULT_SPACE_ID -> Default
                value.startsWith(ACCOUNT_SPACE_PREFIX) -> Account(value.removePrefix(ACCOUNT_SPACE_PREFIX))
                else -> throw IllegalArgumentException("无法识别的空间标识。")
            }
        }

        fun fromAccountId(raw: String?): AccountSpace =
            if (raw.isNullOrBlank()) Default else Account(raw)
    }
}

/**
 * 每个空间对应的本机持久化路径、SharedPreferences 名与 AndroidKeyStore 别名。
 * 默认空间保持原有名称不变，确保老版本升级无缝继承。
 */
internal data class SpaceLayout(
    val space: AccountSpace,
    val filesDir: File,
    val cacheDir: File,
) {
    val databaseName: String = when (space) {
        AccountSpace.Default -> DATABASE
        is AccountSpace.Account -> "fubiao_account_${space.accountId}.db"
    }

    val spaceFilesRoot: File? = when (space) {
        AccountSpace.Default -> null
        is AccountSpace.Account -> File(File(filesDir, "spaces"), space.accountId)
    }

    val spaceCacheRoot: File? = when (space) {
        AccountSpace.Default -> null
        is AccountSpace.Account -> File(File(cacheDir, "spaces"), space.accountId)
    }

    val audioDir: File = when (val root = spaceFilesRoot) {
        null -> File(filesDir, "audio")
        else -> File(root, "audio")
    }

    val attachmentsDir: File = when (val root = spaceFilesRoot) {
        null -> File(filesDir, "attachments")
        else -> File(root, "attachments")
    }

    val thumbnailsDir: File = when (val root = spaceCacheRoot) {
        null -> File(cacheDir, "thumbnails")
        else -> File(root, "thumbnails")
    }

    val tokenPrefsName: String = when (space) {
        AccountSpace.Default -> "paired_device"
        is AccountSpace.Account -> "paired_device_account_${space.accountId}"
    }

    val keyAlias: String = when (space) {
        AccountSpace.Default -> DEFAULT_KEY_ALIAS
        is AccountSpace.Account -> "$DEFAULT_KEY_ALIAS.${space.accountId}"
    }

    val recordingsPrefsName: String = when (space) {
        AccountSpace.Default -> "sunset"
        is AccountSpace.Account -> "sunset_account_${space.accountId}"
    }

    val readingDraftsPrefsName: String = when (space) {
        AccountSpace.Default -> "reading_drafts"
        is AccountSpace.Account -> "reading_drafts_account_${space.accountId}"
    }

    companion object {
        const val DEFAULT_KEY_ALIAS = "app.fubiao.mobile.device"

        fun of(context: Context, space: AccountSpace): SpaceLayout {
            val app = context.applicationContext ?: context
            return SpaceLayout(space, app.filesDir, app.cacheDir)
        }
    }
}

/**
 * 当前活动空间指针：写临时文件 + fsync + 原子替换。
 * 切换中途进程被杀时，重启后要么停留在旧空间，要么已进入新空间，不会出现半写入或混用。
 */
internal class ActiveSpacePointer(private val pointerFile: File) {
    @Synchronized
    fun read(): AccountSpace {
        if (!pointerFile.isFile) return AccountSpace.Default
        val raw = runCatching { pointerFile.readText(Charsets.UTF_8) }.getOrDefault("")
        if (raw.isBlank()) return AccountSpace.Default
        val data = JSONObject(raw)
        val spaceId = data.str("space_id")
        return AccountSpace.fromId(spaceId)
    }

    @Synchronized
    fun write(space: AccountSpace) {
        val parent = pointerFile.parentFile ?: error("活动空间指针缺少父目录。")
        parent.mkdirs()
        val payload = json(
            "space_id" to space.spaceId,
            "account_id" to space.accountId,
            "updated_at" to now(),
        ).toString().toByteArray(Charsets.UTF_8)
        val temp = File(parent, "${pointerFile.name}.tmp.${uuid()}")
        try {
            FileOutputStream(temp).use { out ->
                out.write(payload)
                out.flush()
                out.fd.sync()
            }
            moveAtomically(temp, pointerFile)
        } catch (failure: Throwable) {
            runCatching { temp.delete() }
            throw failure
        }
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

    companion object {
        const val FILE_NAME = "active_space.json"

        fun of(context: Context): ActiveSpacePointer {
            val app = context.applicationContext ?: context
            return ActiveSpacePointer(File(app.filesDir, FILE_NAME))
        }
    }
}

/**
 * 归属于设备而非账号的偏好设置（如外观主题、分享图样式）。
 * 老版本存在默认空间 metadata 中的值会自动回退读取并沿用。
 */
internal object DevicePrefs {
    private const val PREFS_NAME = "fubiao_device_prefs"
    private const val KEY_THEME_MODE = "theme_mode"
    private const val KEY_SHARE_STYLE = "share_style"

    private val _themeMode = MutableStateFlow<ThemeMode?>(null)
    val themeMode: StateFlow<ThemeMode?> = _themeMode.asStateFlow()

    private fun prefs(context: Context) =
        (context.applicationContext ?: context).getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun readThemeMode(context: Context): ThemeMode {
        val p = prefs(context)
        val stored = p.getString(KEY_THEME_MODE, null)
        if (!stored.isNullOrBlank()) {
            val mode = ThemeMode.from(stored)
            _themeMode.value = mode
            return mode
        }
        val legacy = runCatching { Store.of(context, AccountSpace.Default).get(KEY_THEME_MODE) }.getOrDefault("")
        val resolved = ThemeMode.from(legacy)
        if (legacy.isNotBlank()) p.edit().putString(KEY_THEME_MODE, resolved.key).apply()
        _themeMode.value = resolved
        return resolved
    }

    fun writeThemeMode(context: Context, mode: ThemeMode) {
        prefs(context).edit().putString(KEY_THEME_MODE, mode.key).apply()
        _themeMode.value = mode
    }

    fun readShareStyle(context: Context): String {
        val p = prefs(context)
        val stored = p.getString(KEY_SHARE_STYLE, null)
        if (!stored.isNullOrBlank()) return stored
        val legacy = runCatching { Store.of(context, AccountSpace.Default).get(KEY_SHARE_STYLE) }.getOrDefault("")
        if (legacy.isNotBlank()) p.edit().putString(KEY_SHARE_STYLE, legacy).apply()
        return legacy
    }

    fun writeShareStyle(context: Context, styleName: String) {
        prefs(context).edit().putString(KEY_SHARE_STYLE, styleName).apply()
    }
}

/**
 * 单个空间的凭据仓库接口，供生产（AndroidKeyStore + SharedPreferences）与 JVM 单测共用。
 */
internal interface TokenVault {
    fun readToken(): String
    fun write(token: String, baseUrl: String, serverId: String, deviceId: String, accountId: String = "")
    fun writeMetadata(baseUrl: String, serverId: String, deviceId: String, accountId: String = "")
    fun baseUrl(): String
    fun serverId(): String
    fun deviceId(): String
    fun accountId(): String
    fun clearToken()
    fun wipeAll()
}

internal class AndroidTokenVault(
    context: Context,
    private val space: AccountSpace,
) : TokenVault {
    private val appContext = context.applicationContext ?: context
    private val layout = SpaceLayout.of(appContext, space)
    private val preferences = appContext.getSharedPreferences(layout.tokenPrefsName, Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keys.getKey(layout.keyAlias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(
                KeyGenParameterSpec.Builder(
                    layout.keyAlias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                )
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build()
            )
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

    override fun readToken(): String = synchronized(AndroidTokenVault::class.java) {
        runCatching { open(key()) }.getOrElse {
            if (space != AccountSpace.Default) return ""
            runCatching {
                val token = open(OldNames.tokenKey() ?: return "")
                write(token, baseUrl(), serverId(), deviceId(), accountId())
                OldNames.forgetTokenKey()
                token
            }.getOrDefault("")
        }
    }

    override fun write(token: String, baseUrl: String, serverId: String, deviceId: String, accountId: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val parts = listOf(cipher.iv, cipher.doFinal(token.encodeToByteArray()))
        val editor = preferences.edit()
            .putString("sealed", parts.joinToString(":") { Base64.encodeToString(it, Base64.NO_WRAP) })
            .putString("base_url", baseUrl)
            .putString("server_id", serverId)
            .putString("device_id", deviceId)
        if (accountId.isNotBlank()) editor.putString("account_id", accountId)
        else editor.remove("account_id")
        check(editor.commit())
    }

    override fun writeMetadata(baseUrl: String, serverId: String, deviceId: String, accountId: String) {
        val editor = preferences.edit()
            .putString("base_url", baseUrl)
            .putString("server_id", serverId)
            .putString("device_id", deviceId)
        if (accountId.isNotBlank()) editor.putString("account_id", accountId)
        else editor.remove("account_id")
        check(editor.commit())
    }

    override fun baseUrl(): String = preferences.getString("base_url", "").orEmpty()
    override fun serverId(): String = preferences.getString("server_id", "").orEmpty()
    override fun deviceId(): String = preferences.getString("device_id", "").orEmpty()
    override fun accountId(): String = preferences.getString("account_id", "").orEmpty()

    override fun clearToken() {
        preferences.edit().remove("sealed").commit()
    }

    override fun wipeAll() {
        preferences.edit().clear().commit()
        if (space != AccountSpace.Default) {
            runCatching {
                val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                if (keys.containsAlias(layout.keyAlias)) keys.deleteEntry(layout.keyAlias)
            }
            runCatching { appContext.deleteSharedPreferences(layout.tokenPrefsName) }
        }
    }
}

/**
 * 单个空间的持久化数据抽象，由 Android [Store] 与 JVM 单测存储共同实现。
 */
internal interface SpaceData {
    val space: AccountSpace

    fun records(): List<JSONObject>
    fun record(id: String): JSONObject?
    fun pending(): List<Pending>
    fun activePending(): List<Pending>
    fun conflict(id: String): JSONObject?
    fun conflictIds(): Set<String>
    fun get(key: String): String
    fun set(key: String, value: String)
    fun setAll(entries: Map<String, String>)
    fun deleteMeta(key: String)
    fun allMetadata(): Map<String, String>
    fun allDelivered(): List<Pair<String, String>>

    fun <T> atomicRead(block: () -> T): T
    fun uploadHeld(id: String): Boolean
    fun local(record: JSONObject)
    fun action(kind: String, target: String, payload: JSONObject, local: JSONObject? = null): String
    fun freeze(op: Pending, request: JSONObject)
    fun failure(op: Pending, message: String, conflict: JSONObject? = null)
    fun acknowledge(
        op: Pending,
        remote: JSONObject? = null,
        mergedFrom: String = "",
        sentVersion: Long = 0L,
        patchedFields: Set<String> = emptySet(),
    )
    fun acknowledgeReminder(op: Pending, remote: JSONObject, sentVersion: Long)
    fun remoteDeleted(id: String)
    fun pull(changes: List<JSONObject>, cursor: String)
    fun resetCursor()
    fun applyReminderConflict(target: String, remote: JSONObject, draft: JSONObject?)
    fun applyVoiceProposalResponse(op: Pending, proposal: JSONObject, target: JSONObject? = null)
    fun applyVoiceProposalConflict(
        op: Pending,
        proposalId: String,
        refreshedProposal: JSONObject?,
        refreshedTarget: JSONObject?,
        message: String,
    )
    fun delivered(id: String, revision: String): Boolean
    fun markDelivered(id: String, revision: String)
    fun notifyConfirmed(operationId: String)

    fun quickDraft(): QuickDraft
    fun saveQuickDraft(draft: QuickDraft)

    fun audio(id: String): File
    fun attachment(id: String): File
    fun thumbnail(id: String): File
    fun attachmentFile(id: String): File

    /** 将默认空间的用户记录、待传、冲突、已送达与草稿原子导入本空间；重复执行幂等不重复。 */
    fun importUserData(
        records: List<JSONObject>,
        pending: List<Pending>,
        conflicts: Map<String, JSONObject>,
        delivered: List<Pair<String, String>>,
        metadata: Map<String, String>,
        sourceQuickDraft: QuickDraft?,
    ): ImportedCounts

    /** 清空默认空间中已迁走的用户内容，不动设备偏好与非用户状态。 */
    fun clearMigratedUserData()
}

internal data class ImportedCounts(
    val recordsImported: Int,
    val pendingImported: Int,
    val draftMigrated: Boolean,
)

/**
 * 未存成录音登记与编辑页草稿的轻量存储抽象，便于空间清理、统计、迁移与单测。
 */
internal interface SpaceAuxiliaryPrefs {
    fun pendingRecordingEntries(): Map<String, String>
    fun putRecordingEntries(entries: Map<String, String>)
    fun clearRecordingEntries()
    fun readingDraftEntries(): Map<String, String>
    fun putReadingDraftEntries(entries: Map<String, String>)
    fun clearReadingDraftEntries()
    fun deleteAllPrefs()
}

internal class AndroidSpaceAuxiliaryPrefs(
    context: Context,
    private val space: AccountSpace,
) : SpaceAuxiliaryPrefs {
    private val appContext = context.applicationContext ?: context
    private val layout = SpaceLayout.of(appContext, space)

    private fun recordingsPrefs() = appContext.getSharedPreferences(layout.recordingsPrefsName, Context.MODE_PRIVATE)
    private fun readingDraftsPrefs() = appContext.getSharedPreferences(layout.readingDraftsPrefsName, Context.MODE_PRIVATE)

    override fun pendingRecordingEntries(): Map<String, String> =
        recordingsPrefs().all.entries
            .filter { (key, value) -> (key.startsWith("voice:") || key == "lost_voice") && value is String }
            .associate { it.key to (it.value as String) }

    override fun putRecordingEntries(entries: Map<String, String>) {
        if (entries.isEmpty()) return
        val prefs = recordingsPrefs()
        val editor = prefs.edit()
        entries.forEach { (key, value) -> if (!prefs.contains(key)) editor.putString(key, value) }
        check(editor.commit())
    }

    override fun clearRecordingEntries() {
        val prefs = recordingsPrefs()
        val keys = prefs.all.keys.filter { it.startsWith("voice:") || it == "lost_voice" }
        if (keys.isEmpty()) return
        val editor = prefs.edit()
        keys.forEach { editor.remove(it) }
        check(editor.commit())
    }

    override fun readingDraftEntries(): Map<String, String> =
        readingDraftsPrefs().all.entries
            .filter { (_, value) -> value is String }
            .associate { it.key to (it.value as String) }

    override fun putReadingDraftEntries(entries: Map<String, String>) {
        if (entries.isEmpty()) return
        val prefs = readingDraftsPrefs()
        val editor = prefs.edit()
        entries.forEach { (key, value) -> if (!prefs.contains(key)) editor.putString(key, value) }
        check(editor.commit())
    }

    override fun clearReadingDraftEntries() {
        check(readingDraftsPrefs().edit().clear().commit())
    }

    override fun deleteAllPrefs() {
        if (space == AccountSpace.Default) return
        runCatching { clearRecordingEntries() }
        runCatching { clearReadingDraftEntries() }
        runCatching { appContext.deleteSharedPreferences(layout.recordingsPrefsName) }
        runCatching { appContext.deleteSharedPreferences(layout.readingDraftsPrefsName) }
    }
}
