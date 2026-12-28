package app.fubiao.mobile

import app.fubiao.mobile.sunset.connectFailure
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol as OkProtocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * 覆盖多用户第 3 期第一步核心约束的 JVM 单元测试：
 * 空间隔离、默认空间兼容升级、原子指针中断、在途请求隔离、协议登录/认领/核对、
 * storage_full 不堵后续条目、新错误码、日志脱敏、退出/删除与默认空间移入。
 */
class AccountIsolationAndProtocolTest {
    @get:Rule
    val temp = TemporaryFolder()

    private class TestTokenVault : TokenVault {
        private var token = ""
        private var baseUrl = ""
        private var serverId = ""
        private var deviceId = ""
        private var accountId = ""

        override fun readToken(): String = token
        override fun write(token: String, baseUrl: String, serverId: String, deviceId: String, accountId: String) {
            this.token = token
            this.baseUrl = baseUrl
            this.serverId = serverId
            this.deviceId = deviceId
            this.accountId = accountId
        }

        override fun writeMetadata(baseUrl: String, serverId: String, deviceId: String, accountId: String) {
            this.baseUrl = baseUrl
            this.serverId = serverId
            this.deviceId = deviceId
            this.accountId = accountId
        }

        override fun baseUrl(): String = baseUrl
        override fun serverId(): String = serverId
        override fun deviceId(): String = deviceId
        override fun accountId(): String = accountId
        override fun clearToken() { token = "" }
        override fun wipeAll() {
            token = ""; baseUrl = ""; serverId = ""; deviceId = ""; accountId = ""
        }
    }

    private class TestAuxiliaryPrefs : SpaceAuxiliaryPrefs {
        val recordings = LinkedHashMap<String, String>()
        val readingDrafts = LinkedHashMap<String, String>()
        var deleted = false

        override fun pendingRecordingEntries(): Map<String, String> = LinkedHashMap(recordings)
        override fun putRecordingEntries(entries: Map<String, String>) {
            entries.forEach { (k, v) -> recordings.putIfAbsent(k, v) }
        }

        override fun clearRecordingEntries() { recordings.clear() }
        override fun readingDraftEntries(): Map<String, String> = LinkedHashMap(readingDrafts)
        override fun putReadingDraftEntries(entries: Map<String, String>) {
            entries.forEach { (k, v) -> readingDrafts.putIfAbsent(k, v) }
        }

        override fun clearReadingDraftEntries() { readingDrafts.clear() }
        override fun deleteAllPrefs() {
            recordings.clear()
            readingDrafts.clear()
            deleted = true
        }
    }

    internal class TestSpaceData(
        override val space: AccountSpace,
        private val layout: SpaceLayout,
    ) : SpaceData {
        private val recordsMap = LinkedHashMap<String, JSONObject>()
        private val outboxList = ArrayList<Pending>()
        private val metaMap = LinkedHashMap<String, String>()
        private val conflictsMap = LinkedHashMap<String, JSONObject>()
        private val deliveredSet = LinkedHashSet<Pair<String, String>>()
        val confirmedIds = CopyOnWriteArrayList<String>()

        @Synchronized
        override fun records(): List<JSONObject> = recordsMap.values.map { it.copy() }
            .sortedByDescending { epoch(it.captureTime()) }

        @Synchronized
        override fun record(id: String): JSONObject? = recordsMap[id]?.copy()

        @Synchronized
        override fun pending(): List<Pending> = outboxList.map { it.copy(payload = it.payload.copy()) }

        @Synchronized
        override fun activePending(): List<Pending> = pending().filter { get("pending_error:${it.id}").isBlank() }

        @Synchronized
        override fun conflict(id: String): JSONObject? = conflictsMap[id]?.copy()

        @Synchronized
        override fun conflictIds(): Set<String> = conflictsMap.keys.toSet()

        @Synchronized
        override fun get(key: String): String = metaMap[key].orEmpty()

        @Synchronized
        override fun set(key: String, value: String) { metaMap[key] = value }

        @Synchronized
        override fun setAll(entries: Map<String, String>) { metaMap.putAll(entries) }

        @Synchronized
        override fun deleteMeta(key: String) { metaMap.remove(key) }

        @Synchronized
        override fun allMetadata(): Map<String, String> = LinkedHashMap(metaMap)

        @Synchronized
        override fun allDelivered(): List<Pair<String, String>> = deliveredSet.toList()

        override fun <T> atomicRead(block: () -> T): T = synchronized(this) { block() }

        @Synchronized
        override fun uploadHeld(id: String): Boolean {
            val until = get("upload_hold:$id")
            if (until.isEmpty()) return false
            if (uploadHoldActive(until, System.currentTimeMillis())) return true
            metaMap.remove("upload_hold:$id")
            return false
        }

        @Synchronized
        override fun local(record: JSONObject) {
            recordsMap[record.str("id")] = record.copy()
        }

        @Synchronized
        fun enqueueCreate(record: JSONObject): String {
            val id = uuid()
            recordsMap[record.str("id")] = record.copy()
            outboxList.add(Pending(id, record.str("id"), "create", record.copy(), ""))
            return id
        }

        @Synchronized
        override fun action(kind: String, target: String, payload: JSONObject, local: JSONObject?): String {
            val id = uuid()
            if (local != null) recordsMap[target] = local.copy()
            outboxList.add(Pending(id, target, kind, payload.copy(), ""))
            return id
        }

        @Synchronized
        override fun freeze(op: Pending, request: JSONObject) {
            val idx = outboxList.indexOfFirst { it.id == op.id }
            if (idx >= 0) outboxList[idx] = outboxList[idx].copy(payload = request.copy())
        }

        @Synchronized
        override fun failure(op: Pending, message: String, conflict: JSONObject?) {
            val idx = outboxList.indexOfFirst { it.id == op.id }
            if (idx >= 0) outboxList[idx] = outboxList[idx].copy(error = message)
            if (conflict != null) conflictsMap[op.target] = conflict.copy()
        }

        @Synchronized
        override fun acknowledge(
            op: Pending,
            remote: JSONObject?,
            mergedFrom: String,
            sentVersion: Long,
            patchedFields: Set<String>,
        ) {
            outboxList.removeAll { it.id == op.id }
            if (mergedFrom.isNotEmpty() && mergedFrom == op.target && op.kind == "create") {
                recordsMap.remove(mergedFrom)
                outboxList.removeAll { it.target == mergedFrom }
                metaMap["redirect:$mergedFrom"] = remote?.str("id").orEmpty()
            }
            if (remote != null && remote.str("id").isNotEmpty()) {
                recordsMap[remote.str("id")] = remote.copy()
            }
        }

        @Synchronized
        override fun acknowledgeReminder(op: Pending, remote: JSONObject, sentVersion: Long) {
            outboxList.removeAll { it.id == op.id }
            val current = recordsMap[op.target] ?: return
            recordsMap[op.target] = Protocol.applyReminder(current.copy(), remote)
        }

        @Synchronized
        override fun remoteDeleted(id: String) {
            recordsMap.remove(id)
            outboxList.removeAll { it.target == id }
            conflictsMap.remove(id)
        }

        @Synchronized
        override fun pull(changes: List<JSONObject>, cursor: String) {
            for (change in changes) {
                val id = change.str("entity_id")
                val type = change.str("entity_type")
                val data = change.optJSONObject("data")
                if (type == "item" && (change.str("op") == "delete" || data?.str("deleted_at").orEmpty().isNotEmpty())) {
                    remoteDeleted(id)
                    continue
                }
                if (data == null) continue
                when (type) {
                    "item" -> if (id.isNotBlank()) recordsMap[id] = Protocol.item(data)
                    "message" -> metaMap["message:${data.str("item_id")}:$id"] = data.toString()
                    "question", "settings" -> metaMap["$type:$id"] = data.toString()
                    "reminder" -> {
                        val itemId = data.str("item_id")
                        recordsMap[itemId]?.let { recordsMap[itemId] = Protocol.applyReminder(it.copy(), data) }
                    }
                }
            }
            metaMap["cursor"] = cursor
        }

        @Synchronized
        override fun resetCursor() {
            val dirty = outboxList.map { it.target }.toSet()
            recordsMap.keys.toList().filter { it !in dirty && (recordsMap[it]?.optLong("version") ?: 0L) != 0L }
                .forEach { recordsMap.remove(it) }
            metaMap["cursor"] = ""
        }

        @Synchronized
        override fun applyReminderConflict(target: String, remote: JSONObject, draft: JSONObject?) {
            outboxList.removeAll { it.target == target && it.kind in listOf("reminder", "task", "delivery") }
            recordsMap[target] = remote.copy()
            if (draft != null) conflictsMap[target] = draft.copy()
        }

        @Synchronized
        override fun applyVoiceProposalResponse(op: Pending, proposal: JSONObject, target: JSONObject?) {
            outboxList.removeAll { it.id == op.id }
            if (target != null) recordsMap[target.str("id")] = target.copy()
        }

        @Synchronized
        override fun applyVoiceProposalConflict(
            op: Pending,
            proposalId: String,
            refreshedProposal: JSONObject?,
            refreshedTarget: JSONObject?,
            message: String,
        ) {
            outboxList.removeAll { it.id == op.id }
            if (refreshedTarget != null) recordsMap[refreshedTarget.str("id")] = refreshedTarget.copy()
        }

        @Synchronized
        override fun delivered(id: String, revision: String): Boolean = (id to revision) in deliveredSet

        @Synchronized
        override fun markDelivered(id: String, revision: String) { deliveredSet.add(id to revision) }

        override fun notifyConfirmed(operationId: String) { confirmedIds.add(operationId) }

        @Synchronized
        override fun quickDraft(): QuickDraft = QuickDraft.decode(get("quick_draft"))

        @Synchronized
        override fun saveQuickDraft(draft: QuickDraft) { set("quick_draft", draft.encode()) }

        override fun audio(id: String): File = File(layout.audioDir.apply { mkdirs() }, "$id.m4a")
        override fun attachment(id: String): File = File(layout.attachmentsDir.apply { mkdirs() }, id)
        override fun thumbnail(id: String): File = File(layout.thumbnailsDir.apply { mkdirs() }, "$id.jpg")
        override fun attachmentFile(id: String): File = attachment(id).takeIf { it.isFile } ?: audio(id)

        @Synchronized
        override fun importUserData(
            records: List<JSONObject>,
            pending: List<Pending>,
            conflicts: Map<String, JSONObject>,
            delivered: List<Pair<String, String>>,
            metadata: Map<String, String>,
            sourceQuickDraft: QuickDraft?,
        ): ImportedCounts {
            var recordsImported = 0
            var pendingImported = 0
            var draftMigrated = false
            for (item in records) {
                val id = item.str("id")
                if (id.isNotBlank() && id !in recordsMap) {
                    recordsMap[id] = item.copy()
                    recordsImported++
                }
            }
            val existingOps = outboxList.mapTo(hashSetOf()) { it.id }
            for (op in pending) {
                if (op.id !in existingOps) {
                    outboxList.add(op.copy(payload = op.payload.copy()))
                    existingOps.add(op.id)
                    pendingImported++
                }
            }
            for ((id, payload) in conflicts) {
                if (id !in conflictsMap) conflictsMap[id] = payload.copy()
            }
            deliveredSet.addAll(delivered)
            for ((k, v) in metadata) {
                if (get(k).isBlank() && v.isNotBlank()) metaMap[k] = v
            }
            if (sourceQuickDraft != null && sourceQuickDraft != QuickDraft(generation = sourceQuickDraft.generation)) {
                val cur = quickDraft()
                if (cur == QuickDraft(generation = cur.generation)) {
                    saveQuickDraft(sourceQuickDraft.copy(generation = cur.generation + 1))
                    draftMigrated = true
                } else if (get("sunset_recovered:migrated_default").isBlank()) {
                    set("sunset_recovered:migrated_default", json("id" to "migrated_default", "draft" to sourceQuickDraft.encode()).toString())
                    draftMigrated = true
                }
            }
            set("migration_from_default", "committed")
            return ImportedCounts(recordsImported, pendingImported, draftMigrated)
        }

        @Synchronized
        override fun clearMigratedUserData() {
            recordsMap.clear()
            outboxList.clear()
            conflictsMap.clear()
            deliveredSet.clear()
            metaMap.keys.removeAll { key ->
                key in setOf("quick_draft", "recent_searches", "tide_seen_relations", "alarms", "sync_error") ||
                    key.startsWith("reply_draft:") || key.startsWith("local_message:") || key.startsWith("pending_error:") ||
                    key.startsWith("sunset_capture:") || key.startsWith("sunset_recovered:") || key.startsWith("alarm:")
            }
        }
    }

    private inner class TestHarness(private val client: OkHttpClient = OkHttpClient()) {
        val filesDir = temp.newFolder("files_${uuid().take(6)}")
        val cacheDir = temp.newFolder("cache_${uuid().take(6)}")
        val pointer = ActiveSpacePointer(File(filesDir, ActiveSpacePointer.FILE_NAME))
        val dataMap = LinkedHashMap<AccountSpace, TestSpaceData>()
        val vaultMap = LinkedHashMap<AccountSpace, TestTokenVault>()
        val auxMap = LinkedHashMap<AccountSpace, TestAuxiliaryPrefs>()
        val deletedSpaces = LinkedHashSet<String>()
        val cancelledWork = CopyOnWriteArrayList<AccountSpace>()
        val scheduledWork = CopyOnWriteArrayList<AccountSpace>()
        val clearedReminders = CopyOnWriteArrayList<AccountSpace>()
        val refreshedReminders = CopyOnWriteArrayList<AccountSpace>()
        val tempCachesCleared = AtomicInteger(0)
        val inMemoryReset = AtomicInteger(0)
        val widgetRefreshed = AtomicInteger(0)

        fun dataFor(space: AccountSpace): TestSpaceData = synchronized(this) {
            dataMap.getOrPut(space) { TestSpaceData(space, SpaceLayout(space, filesDir, cacheDir)) }
        }

        fun vaultFor(space: AccountSpace): TestTokenVault = synchronized(this) {
            vaultMap.getOrPut(space) { TestTokenVault() }
        }

        fun auxFor(space: AccountSpace): TestAuxiliaryPrefs = synchronized(this) {
            auxMap.getOrPut(space) { TestAuxiliaryPrefs() }
        }

        val hooks = object : SpaceSystemHooks {
            override fun cancelWork(space: AccountSpace) { cancelledWork.add(space) }
            override fun scheduleWork(space: AccountSpace) { scheduledWork.add(space) }
            override fun clearRemindersAndNotifications(space: AccountSpace) { clearedReminders.add(space) }
            override fun refreshReminders(space: AccountSpace) { refreshedReminders.add(space) }
            override fun clearTransientCaches() { tempCachesCleared.incrementAndGet() }
            override fun resetInMemoryState() { inMemoryReset.incrementAndGet() }
            override fun refreshWidget() { widgetRefreshed.incrementAndGet() }
            override fun closeAndDeleteDatabase(space: AccountSpace) { synchronized(this@TestHarness) { dataMap.remove(space) } }
            override fun markSpaceDeleted(space: AccountSpace) { synchronized(this@TestHarness) { deletedSpaces.add(space.spaceId) } }
            override fun unmarkSpaceDeleted(space: AccountSpace) { synchronized(this@TestHarness) { deletedSpaces.remove(space.spaceId) } }
        }

        val controller = SpaceController(
            filesDir = filesDir,
            cacheDir = cacheDir,
            pointer = pointer,
            dataFor = ::dataFor,
            vaultFor = ::vaultFor,
            auxPrefsFor = ::auxFor,
            hooks = hooks,
        )

        val runtime = object : NetworkRuntime {
            override fun dataFor(space: AccountSpace): SpaceData = this@TestHarness.dataFor(space)
            override fun vaultFor(space: AccountSpace): TokenVault = this@TestHarness.vaultFor(space)
            override fun activeSpace(): AccountSpace = controller.activeSpace()
            override fun isSpaceDeleted(space: AccountSpace): Boolean = synchronized(this@TestHarness) { space.spaceId in deletedSpaces }
            override fun activateSpace(space: AccountSpace) { controller.switchTo(space) }
            override fun refreshReminders(space: AccountSpace) {
                if (isSpaceActive(space)) refreshedReminders.add(space)
            }
            override fun canNotify(): Boolean = true
            override fun deviceName(): String = "TestPixel"
            override fun appVersion(): String = "1.1.0-test"
            override fun timezone(): String = "Asia/Shanghai"
        }

        fun network(space: AccountSpace = controller.activeSpace()): Network =
            Network(space = space, data = dataFor(space), vault = vaultFor(space), runtime = runtime, client = client)
    }

    private data class MockReply(val status: Int, val body: String)

    private fun mockClient(handler: (Request, ByteArray) -> MockReply): OkHttpClient =
        OkHttpClient.Builder().addInterceptor { chain ->
            val req = chain.request()
            val buf = Buffer()
            req.body?.writeTo(buf)
            val reply = handler(req, buf.readByteArray())
            Response.Builder()
                .request(req)
                .protocol(OkProtocol.HTTP_1_1)
                .code(reply.status)
                .message("HTTP ${reply.status}")
                .body(reply.body.toResponseBody("application/json; charset=utf-8".toMediaType()))
                .build()
        }.build()

    private fun makeServerItem(id: String, text: String, attIds: List<String> = emptyList()): JSONObject = json(
        "id" to id,
        "version" to 1,
        "type" to "idea",
        "type_source" to "auto",
        "title" to text.take(20).ifBlank { "记录" },
        "raw_text" to text,
        "body_text" to text,
        "note" to "",
        "capture_notes" to JSONArray(),
        "capture_mode" to "save_only",
        "source" to json("kind" to "text", "url" to null),
        "archived" to false,
        "bookmarked" to false,
        "read" to false,
        "processing" to json("stage" to null, "state" to "idle", "attempts" to 0, "error" to null),
        "extraction" to json("state" to "not_applicable", "coverage" to "none"),
        "attachments" to JSONArray().apply {
            attIds.forEach { put(json("id" to it, "kind" to "image", "state" to "ready")) }
        },
        "conflicts" to JSONArray(),
        "captured_at" to now(),
        "timezone" to "Asia/Shanghai",
        "created_at" to now(),
        "updated_at" to now(),
        "deleted_at" to null,
    )

    @Test
    fun legacyUpgradeDefaultsToDefaultSpaceAndKeepsExactLegacyPaths() {
        val filesDir = temp.newFolder("legacy_files")
        val cacheDir = temp.newFolder("legacy_cache")
        val pointer = ActiveSpacePointer(File(filesDir, ActiveSpacePointer.FILE_NAME))
        assertEquals(AccountSpace.Default, pointer.read())

        val defaultLayout = SpaceLayout(AccountSpace.Default, filesDir, cacheDir)
        assertEquals("fubiao.db", defaultLayout.databaseName)
        assertEquals(File(filesDir, "audio"), defaultLayout.audioDir)
        assertEquals(File(filesDir, "attachments"), defaultLayout.attachmentsDir)
        assertEquals(File(cacheDir, "thumbnails"), defaultLayout.thumbnailsDir)
        assertEquals("paired_device", defaultLayout.tokenPrefsName)
        assertEquals("app.fubiao.mobile.device", defaultLayout.keyAlias)
        assertEquals("sunset", defaultLayout.recordingsPrefsName)
        assertEquals("reading_drafts", defaultLayout.readingDraftsPrefsName)

        val account = AccountSpace.Account("7b0f1234-5678-9abc-def0-1234567890ab")
        val acctLayout = SpaceLayout(account, filesDir, cacheDir)
        assertEquals("fubiao_account_7b0f1234-5678-9abc-def0-1234567890ab.db", acctLayout.databaseName)
        assertEquals(File(filesDir, "spaces/7b0f1234-5678-9abc-def0-1234567890ab/audio"), acctLayout.audioDir)
        assertEquals(File(filesDir, "spaces/7b0f1234-5678-9abc-def0-1234567890ab/attachments"), acctLayout.attachmentsDir)
        assertEquals(File(cacheDir, "spaces/7b0f1234-5678-9abc-def0-1234567890ab/thumbnails"), acctLayout.thumbnailsDir)
        assertEquals("paired_device_account_7b0f1234-5678-9abc-def0-1234567890ab", acctLayout.tokenPrefsName)
        assertEquals("app.fubiao.mobile.device.7b0f1234-5678-9abc-def0-1234567890ab", acctLayout.keyAlias)
        assertEquals("sunset_account_7b0f1234-5678-9abc-def0-1234567890ab", acctLayout.recordingsPrefsName)
        assertEquals("reading_drafts_account_7b0f1234-5678-9abc-def0-1234567890ab", acctLayout.readingDraftsPrefsName)

        assertThrows(IllegalArgumentException::class.java) { AccountSpace.Account("../escape") }
        assertThrows(IllegalArgumentException::class.java) { AccountSpace.Account("a/b") }
        assertThrows(IllegalArgumentException::class.java) { AccountSpace.Account("") }
    }

    @Test
    fun singleUserPairingOmitsAccountIsolationAndUsesDefaultSpace() = runBlocking {
        val claimRequests = CopyOnWriteArrayList<JSONObject>()
        val client = mockClient { req, bytes ->
            val path = req.url.encodedPath
            when {
                req.method == "GET" && path == "/v1/health" ->
                    MockReply(200, json("status" to "ok", "server_id" to "single-srv-1", "version" to "1.0.0").toString())
                req.method == "POST" && path == "/v1/pairing/claim" -> {
                    val body = JSONObject(bytes.decodeToString())
                    claimRequests.add(body)
                    if (body.has("account_isolation")) {
                        MockReply(422, json("error" to json("code" to "validation_error", "message" to "unknown field")).toString())
                    } else {
                        MockReply(
                            201,
                            json(
                                "token" to "shy_single_token",
                                "server_id" to "single-srv-1",
                                "account_id" to JSONObject.NULL,
                                "device" to json("id" to body.str("device_id"), "is_primary_reminder" to true),
                            ).toString(),
                        )
                    }
                }
                else -> MockReply(404, "{}")
            }
        }
        val harness = TestHarness(client)
        val baseUrl = "https://single.example.com"
        val health = harness.network().fetchHealth(baseUrl)
        assertEquals(LoginMethod.Pairing, health.loginMethod)
        val space = harness.network().pair(baseUrl, "PAIR-1234")
        assertEquals(AccountSpace.Default, space)
        assertEquals(AccountSpace.Default, harness.controller.activeSpace())
        assertEquals(1, claimRequests.size)
        assertFalse("单人服务绝不能发送 account_isolation 字段", claimRequests.single().has("account_isolation"))
        assertEquals("shy_single_token", harness.vaultFor(AccountSpace.Default).readToken())
        assertEquals("", harness.vaultFor(AccountSpace.Default).accountId())
    }

    @Test
    fun switchAccountAIsolatesAllDataDraftsAttachmentsRemindersAndRestoresOnReturn() = runBlocking {
        val accountA = AccountSpace.Account("11111111-1111-4111-8111-111111111111")
        val accountB = AccountSpace.Account("22222222-2222-4222-8222-222222222222")
        val uploadedByToken = LinkedHashMap<String, MutableList<String>>()
        val baseUrl = "https://multi.example.com"

        val client = mockClient { req, bytes ->
            val auth = req.header("Authorization").orEmpty()
            val path = req.url.encodedPath
            when {
                req.method == "GET" && path == "/v1/health" ->
                    MockReply(200, json("status" to "ok", "server_id" to "mu-srv", "login_method" to "email").toString())
                req.method == "GET" && path == "/v1/account" -> {
                    val acctId = if (auth == "Bearer shy_token_a") accountA.accountId else accountB.accountId
                    MockReply(
                        200,
                        json(
                            "account_id" to acctId, "email" to "$acctId@example.test", "plan" to "体验",
                            "limits" to json("daily_model_calls" to 100, "daily_social_calls" to 5, "monthly_transcribe_minutes" to 60, "storage_bytes" to 1073741824L),
                            "used" to json("daily_model_calls" to 0, "daily_social_calls" to 0, "monthly_transcribe_minutes" to 0, "storage_bytes" to 0L),
                            "daily_resets_at" to "2026-12-27T16:00:00Z", "monthly_resets_at" to "2026-12-31T16:00:00Z",
                            "monthly_allowance_used_up" to false, "service_paused" to false,
                        ).toString(),
                    )
                }
                req.method == "POST" && path == "/v1/items" -> {
                    val body = JSONObject(bytes.decodeToString())
                    synchronized(uploadedByToken) {
                        uploadedByToken.getOrPut(auth) { mutableListOf() }.add(body.str("id"))
                    }
                    MockReply(201, json("result" to "created", "item" to makeServerItem(body.str("id"), body.str("text"))).toString())
                }
                req.method == "GET" && path.startsWith("/v1/attachments/") -> {
                    val attId = path.removePrefix("/v1/attachments/")
                    MockReply(200, json("id" to attId, "state" to "pending", "uploaded_bytes" to 0).toString())
                }
                req.method == "PATCH" && path.startsWith("/v1/attachments/") ->
                    MockReply(200, json("uploaded_bytes" to bytes.size, "state" to "ready").toString())
                req.method == "GET" && path == "/v1/sync/changes" ->
                    MockReply(200, json("changes" to JSONArray(), "next_cursor" to "c1", "has_more" to false).toString())
                req.method == "GET" && path == "/v1/devices" ->
                    MockReply(200, json("devices" to JSONArray()).toString())
                req.method == "PATCH" && path == "/v1/devices/me" ->
                    MockReply(200, json("id" to "d1", "is_primary_reminder" to true).toString())
                req.method == "GET" && path == "/v1/capabilities" ->
                    MockReply(200, json().toString())
                req.method == "GET" && path == "/v1/review/today" ->
                    MockReply(200, json("due" to JSONArray(), "cards" to JSONArray()).toString())
                else -> MockReply(404, "{}")
            }
        }

        val harness = TestHarness(client)
        harness.vaultFor(accountA).write("shy_token_a", baseUrl, "mu-srv", uuid(), accountA.accountId)
        harness.dataFor(accountA).setAll(mapOf("base_url" to baseUrl, "server_id" to "mu-srv", "account_id" to accountA.accountId))
        harness.vaultFor(accountB).write("shy_token_b", baseUrl, "mu-srv", uuid(), accountB.accountId)
        harness.dataFor(accountB).setAll(mapOf("base_url" to baseUrl, "server_id" to "mu-srv", "account_id" to accountB.accountId))
        harness.controller.switchTo(accountA)

        // 甲有未传记录、附件、草稿、未存成录音、提醒。
        val attIdA = uuid()
        val attFileA = harness.dataFor(accountA).attachment(attIdA)
        attFileA.writeBytes("account-a-photo".toByteArray())
        val attDraft = DraftAttachment(attIdA, "image", "a.jpg", "image/jpeg", attFileA.length(), "0".repeat(64))
        val recA = Capture.record("甲的未传待办", "", "", false, Kind.task, listOf(attDraft))
            .put("reminder_state", "scheduled")
            .put("remind_at", "2040-01-01T08:00:00Z")
        harness.dataFor(accountA).enqueueCreate(recA)
        harness.dataFor(accountA).saveQuickDraft(QuickDraft(text = "甲的草稿"))
        harness.auxFor(accountA).readingDrafts["edit:a:note"] = "甲的编辑草稿"
        val audioA = uuid()
        harness.dataFor(accountA).audio(audioA).writeBytes("audio-a".toByteArray())
        harness.auxFor(accountA).recordings["voice:$audioA"] = json("audio" to audioA, "duration" to 2000, "route" to "home").toString()

        // 切换到乙。
        harness.controller.switchTo(accountB)
        assertEquals(accountB, harness.controller.activeSpace())
        assertTrue(accountA in harness.cancelledWork)
        assertTrue(accountA in harness.clearedReminders)
        assertTrue(harness.tempCachesCleared.get() >= 1)
        assertTrue(harness.inMemoryReset.get() >= 1)
        assertTrue(harness.widgetRefreshed.get() >= 1)

        // 乙的空间里没有任何甲的数据、草稿、附件、提醒或后台任务资格。
        assertTrue(harness.dataFor(accountB).records().isEmpty())
        assertTrue(harness.dataFor(accountB).pending().isEmpty())
        assertEquals("", harness.dataFor(accountB).quickDraft().text)
        assertTrue(harness.auxFor(accountB).readingDraftEntries().isEmpty())
        assertTrue(harness.auxFor(accountB).pendingRecordingEntries().isEmpty())
        assertFalse(harness.dataFor(accountB).attachment(attIdA).exists())
        assertFalse(SyncWorker.shouldRunForSpace(accountA.spaceId, accountB))
        assertFalse(Reminders.shouldHandleSpace(accountA.spaceId, accountB))
        assertTrue(Reminders.shouldWithdrawNotification(accountA.spaceId, "2040-01-01T08:00:00Z", accountB, null))

        // 乙收录并同步：乙的上传请求里不包含甲的记录。
        val recB = Capture.record("乙的记录", "", "", false, Kind.idea)
        harness.dataFor(accountB).enqueueCreate(recB)
        assertTrue(harness.network(accountB).sync(manual = true))
        assertEquals(listOf(recB.str("id")), uploadedByToken["Bearer shy_token_b"])
        assertNull(uploadedByToken["Bearer shy_token_a"])

        // 换回甲：甲的未传内容、附件和草稿都还在，并且能正常传上去。
        harness.controller.switchTo(accountA)
        assertEquals(1, harness.dataFor(accountA).pending().size)
        assertEquals("甲的草稿", harness.dataFor(accountA).quickDraft().text)
        assertTrue(harness.dataFor(accountA).attachment(attIdA).isFile)
        assertTrue(harness.network(accountA).sync(manual = true))
        assertEquals(listOf(recA.str("id")), uploadedByToken["Bearer shy_token_a"])
        assertTrue(harness.dataFor(accountA).pending().isEmpty())
        assertEquals(1, harness.dataFor(accountB).records().size)
        assertEquals(recB.str("id"), harness.dataFor(accountB).records().single().str("id"))
    }

    @Test
    fun midSwitchCrashLeavesAtomicPointerEitherOldOrNewNeverMixed() {
        val filesDir = temp.newFolder("crash_files")
        val pointerFile = File(filesDir, ActiveSpacePointer.FILE_NAME)
        val pointer = ActiveSpacePointer(pointerFile)
        val accountA = AccountSpace.Account("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
        val accountB = AccountSpace.Account("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")

        pointer.write(accountA)
        assertEquals(accountA, pointer.read())

        val halfWrittenTmp = File(filesDir, "${ActiveSpacePointer.FILE_NAME}.tmp.interrupted")
        halfWrittenTmp.writeText("""{"space_id":"account:${accountB.accountId}","partial":""")
        assertEquals(accountA, pointer.read())

        pointer.write(accountB)
        assertEquals(accountB, pointer.read())
    }

    @Test
    fun inFlightSyncDuringAccountSwitchWritesOnlyToOriginalSpaceNeverNewSpace() = runBlocking {
        val accountA = AccountSpace.Account("aaaaaaaa-1111-4111-8111-111111111111")
        val accountB = AccountSpace.Account("bbbbbbbb-2222-4222-8222-222222222222")
        val inFlightEntered = CountDownLatch(1)
        val allowResponse = CountDownLatch(1)
        val baseUrl = "https://multi.example.com"

        val client = mockClient { req, bytes ->
            val path = req.url.encodedPath
            when {
                req.method == "GET" && path == "/v1/account" ->
                    MockReply(
                        200,
                        json(
                            "account_id" to accountA.accountId, "email" to "a@example.test", "plan" to "体验",
                            "limits" to json("daily_model_calls" to 100, "daily_social_calls" to 5, "monthly_transcribe_minutes" to 60, "storage_bytes" to 1073741824L),
                            "used" to json("daily_model_calls" to 0, "daily_social_calls" to 0, "monthly_transcribe_minutes" to 0, "storage_bytes" to 0L),
                            "daily_resets_at" to "2026-12-27T16:00:00Z", "monthly_resets_at" to "2026-12-31T16:00:00Z",
                            "monthly_allowance_used_up" to false, "service_paused" to false,
                        ).toString(),
                    )
                req.method == "POST" && path == "/v1/items" -> {
                    val body = JSONObject(bytes.decodeToString())
                    inFlightEntered.countDown()
                    assertTrue(allowResponse.await(5, TimeUnit.SECONDS))
                    MockReply(201, json("result" to "created", "item" to makeServerItem(body.str("id"), body.str("text"))).toString())
                }
                else -> MockReply(200, json("changes" to JSONArray(), "next_cursor" to "c1", "has_more" to false).toString())
            }
        }

        val harness = TestHarness(client)
        harness.vaultFor(accountA).write("shy_a", baseUrl, "srv", uuid(), accountA.accountId)
        harness.dataFor(accountA).setAll(mapOf("base_url" to baseUrl, "server_id" to "srv", "account_id" to accountA.accountId))
        harness.vaultFor(accountB).write("shy_b", baseUrl, "srv", uuid(), accountB.accountId)
        harness.dataFor(accountB).setAll(mapOf("base_url" to baseUrl, "server_id" to "srv", "account_id" to accountB.accountId))
        harness.controller.switchTo(accountA)

        val recA1 = Capture.record("甲在途第1条", "", "", false, Kind.idea)
        val recA2 = Capture.record("甲在途第2条", "", "", false, Kind.idea)
        harness.dataFor(accountA).enqueueCreate(recA1)
        harness.dataFor(accountA).enqueueCreate(recA2)

        val netA = harness.network(accountA)
        val syncJob = async(Dispatchers.IO) { netA.sync(manual = true) }

        assertTrue(inFlightEntered.await(5, TimeUnit.SECONDS))
        harness.refreshedReminders.clear()
        harness.controller.switchTo(accountB)
        allowResponse.countDown()
        syncJob.await()

        assertTrue(harness.dataFor(accountB).records().isEmpty())
        assertTrue(harness.dataFor(accountB).pending().isEmpty())
        assertEquals(1, harness.dataFor(accountA).pending().size)
        assertEquals(recA2.str("id"), harness.dataFor(accountA).pending().single().target)
        assertFalse("切换后在途同步不得为旧空间刷新提醒", accountA in harness.refreshedReminders)
    }

    @Test
    fun claimAccountIdMismatchWithVerifyWritesNothingAndDoesNotSwitchSpace() = runBlocking {
        val verifyAccountId = "11111111-1111-4111-8111-111111111111"
        val wrongClaimAccountId = "99999999-9999-4999-8999-999999999999"
        val baseUrl = "https://multi.example.com"

        val client = mockClient { req, bytes ->
            val path = req.url.encodedPath
            when {
                req.method == "GET" && path == "/v1/health" ->
                    MockReply(200, json("status" to "ok", "server_id" to "mu-srv", "login_method" to "email").toString())
                req.method == "POST" && path == "/v1/auth/email/verify" ->
                    MockReply(
                        201,
                        json(
                            "code" to "K7QF-9M2X",
                            "expires_at" to "2026-12-26T08:00:00Z",
                            "pairing_uri" to "shiye://pair?base_url=https%3A%2F%2Fmulti.example.com&code=K7QF-9M2X",
                            "account_id" to verifyAccountId,
                        ).toString(),
                    )
                req.method == "POST" && path == "/v1/pairing/claim" -> {
                    val body = JSONObject(bytes.decodeToString())
                    assertTrue(body.optBoolean("account_isolation"))
                    MockReply(
                        201,
                        json(
                            "token" to "shy_mismatched_token",
                            "server_id" to "mu-srv",
                            "account_id" to wrongClaimAccountId,
                            "device" to json("id" to body.str("device_id")),
                        ).toString(),
                    )
                }
                else -> MockReply(404, "{}")
            }
        }

        val harness = TestHarness(client)
        val ex = try {
            harness.network().loginWithEmail(baseUrl, "user@example.test", "123456")
            null
        } catch (e: IllegalStateException) {
            e
        }
        assertNotNull(ex)
        assertEquals(AccountSpace.Default, harness.controller.activeSpace())
        assertEquals("", harness.vaultFor(AccountSpace.Account(verifyAccountId)).readToken())
        assertEquals("", harness.vaultFor(AccountSpace.Account(wrongClaimAccountId)).readToken())
        assertEquals("", harness.dataFor(AccountSpace.Account(verifyAccountId)).get("account_id"))
    }

    @Test
    fun boundSpaceRefusesSyncWithAnotherAccountsTokenBeforePushingAnyItem() = runBlocking {
        val accountA = AccountSpace.Account("11111111-1111-4111-8111-111111111111")
        val accountB = AccountSpace.Account("22222222-2222-4222-8222-222222222222")
        val pushedToServer = AtomicInteger(0)
        val baseUrl = "https://multi.example.com"

        val client = mockClient { req, _ ->
            val path = req.url.encodedPath
            when {
                req.method == "GET" && path == "/v1/account" ->
                    MockReply(
                        200,
                        json(
                            "account_id" to accountB.accountId, "email" to "b@example.test", "plan" to "体验",
                            "limits" to json("daily_model_calls" to 100, "daily_social_calls" to 5, "monthly_transcribe_minutes" to 60, "storage_bytes" to 1073741824L),
                            "used" to json("daily_model_calls" to 0, "daily_social_calls" to 0, "monthly_transcribe_minutes" to 0, "storage_bytes" to 0L),
                            "daily_resets_at" to "2026-12-27T16:00:00Z", "monthly_resets_at" to "2026-12-31T16:00:00Z",
                            "monthly_allowance_used_up" to false, "service_paused" to false,
                        ).toString(),
                    )
                req.method == "POST" && path == "/v1/items" -> {
                    pushedToServer.incrementAndGet()
                    MockReply(201, "{}")
                }
                else -> MockReply(404, "{}")
            }
        }

        val harness = TestHarness(client)
        harness.vaultFor(accountA).write("shy_wrong_b_token", baseUrl, "mu-srv", uuid(), accountA.accountId)
        harness.dataFor(accountA).setAll(mapOf("base_url" to baseUrl, "server_id" to "mu-srv", "account_id" to accountA.accountId))
        harness.controller.switchTo(accountA)
        harness.dataFor(accountA).enqueueCreate(Capture.record("甲的私密内容", "", "", false, Kind.idea))

        harness.network(accountA).sync(manual = true)
        assertEquals("账号不匹配时绝不能向服务端提交任何待传条目", 0, pushedToServer.get())
        assertEquals("发现令牌归属不一致应清除错误令牌", "", harness.vaultFor(accountA).readToken())
        assertEquals("甲的待传内容应保留在甲空间", 1, harness.dataFor(accountA).pending().size)
    }

    @Test
    fun storageFullKeepsOriginalDoesNotAutoRetryDoesNotBlockNextItemsAndRetriesAfterFreeingSpace() = runBlocking {
        val accountA = AccountSpace.Account("11111111-1111-4111-8111-111111111111")
        val storageFull = AtomicBoolean(true)
        val item1UploadAttempts = AtomicInteger(0)
        val createdIds = CopyOnWriteArrayList<String>()
        val baseUrl = "https://multi.example.com"

        val client = mockClient { req, bytes ->
            val path = req.url.encodedPath
            when {
                req.method == "GET" && path == "/v1/account" ->
                    MockReply(
                        200,
                        json(
                            "account_id" to accountA.accountId, "email" to "a@example.test", "plan" to "体验",
                            "limits" to json("daily_model_calls" to 100, "daily_social_calls" to 5, "monthly_transcribe_minutes" to 60, "storage_bytes" to 1024L),
                            "used" to json("daily_model_calls" to 0, "daily_social_calls" to 0, "monthly_transcribe_minutes" to 0, "storage_bytes" to 1024L),
                            "daily_resets_at" to "2026-12-27T16:00:00Z", "monthly_resets_at" to "2026-12-31T16:00:00Z",
                            "monthly_allowance_used_up" to false, "service_paused" to false,
                        ).toString(),
                    )
                req.method == "POST" && path == "/v1/items" -> {
                    val body = JSONObject(bytes.decodeToString())
                    val id = body.str("id")
                    val already = id in createdIds
                    if (!already) createdIds.add(id)
                    MockReply(
                        if (already) 200 else 201,
                        json("result" to if (already) "exists" else "created", "item" to makeServerItem(id, body.str("text"))).toString(),
                    )
                }
                req.method == "GET" && path.startsWith("/v1/attachments/") -> {
                    val attId = path.removePrefix("/v1/attachments/")
                    MockReply(200, json("id" to attId, "state" to "pending", "uploaded_bytes" to 0).toString())
                }
                req.method == "PATCH" && path.startsWith("/v1/attachments/") -> {
                    item1UploadAttempts.incrementAndGet()
                    if (storageFull.get()) {
                        MockReply(
                            413,
                            json(
                                "error" to json(
                                    "code" to "storage_full",
                                    "message" to "附件空间已用完，原件还在本机。清空回收站或删除不需要的附件后可以继续上传。",
                                    "retryable" to false,
                                )
                            ).toString(),
                        )
                    } else {
                        MockReply(200, json("uploaded_bytes" to bytes.size, "state" to "ready").toString())
                    }
                }
                req.method == "GET" && path == "/v1/sync/changes" ->
                    MockReply(200, json("changes" to JSONArray(), "next_cursor" to "c1", "has_more" to false).toString())
                req.method == "GET" && path == "/v1/devices" ->
                    MockReply(200, json("devices" to JSONArray()).toString())
                req.method == "PATCH" && path == "/v1/devices/me" ->
                    MockReply(200, json("id" to "d1", "is_primary_reminder" to true).toString())
                req.method == "GET" && path == "/v1/capabilities" ->
                    MockReply(200, json().toString())
                req.method == "GET" && path == "/v1/review/today" ->
                    MockReply(200, json("due" to JSONArray(), "cards" to JSONArray()).toString())
                else -> MockReply(404, "{}")
            }
        }

        val harness = TestHarness(client)
        harness.vaultFor(accountA).write("shy_a", baseUrl, "mu-srv", uuid(), accountA.accountId)
        harness.dataFor(accountA).setAll(mapOf("base_url" to baseUrl, "server_id" to "mu-srv", "account_id" to accountA.accountId))
        harness.controller.switchTo(accountA)

        val attId = uuid()
        val attFile = harness.dataFor(accountA).attachment(attId)
        attFile.writeBytes("big-image-payload".toByteArray())
        val att = DraftAttachment(attId, "image", "big.jpg", "image/jpeg", attFile.length(), "1".repeat(64))
        val item1 = Capture.record("带大图的一条", "", "", false, Kind.note, listOf(att))
        val item2 = Capture.record("后面的纯文字条目", "", "", false, Kind.idea)
        val op1 = harness.dataFor(accountA).enqueueCreate(item1)
        harness.dataFor(accountA).enqueueCreate(item2)

        val firstSyncOk = harness.network(accountA).sync(manual = false)
        assertTrue("非可重试错误不应触发 WorkManager 无限重试", firstSyncOk)
        assertTrue("原件文件必须留在本机", attFile.isFile && attFile.length() > 0)
        assertEquals("storage_full", harness.dataFor(accountA).get("pending_error:$op1"))
        assertTrue("item2 不应被 storage_full 堵住", item2.str("id") in createdIds)
        assertEquals(1, harness.dataFor(accountA).pending().size)
        assertEquals(item1.str("id"), harness.dataFor(accountA).pending().single().target)
        assertEquals(1, item1UploadAttempts.get())

        harness.network(accountA).sync(manual = false)
        assertEquals(1, item1UploadAttempts.get())

        storageFull.set(false)
        assertTrue(harness.network(accountA).sync(manual = true))
        assertEquals(2, item1UploadAttempts.get())
        assertTrue(harness.dataFor(accountA).pending().isEmpty())
        assertEquals("", harness.dataFor(accountA).get("pending_error:$op1"))
    }

    @Test
    fun newContractErrorCodesAndSensitiveRedactionWorkCorrectly() = runBlocking {
        val codes = listOf(
            "login_failed" to 403,
            "client_upgrade_required" to 409,
            "storage_full" to 413,
            "output_truncated" to 200,
            "ai_budget_exceeded" to 429,
            "provider_budget_exceeded" to 429,
            "transcription_budget_exceeded" to 429,
            "service_paused" to 503,
        )
        for ((code, status) in codes) {
            val apiErr = ApiError(status, json("error" to json("code" to code, "message" to "", "retryable" to true)))
            assertFalse("错误码 $code 不得自动重试", apiErr.retryable)
            assertTrue("错误码 $code 应有中文说明", apiErr.message.orEmpty().isNotBlank())
            assertTrue("connectFailure 应给出清晰中文提示", connectFailure(apiErr).isNotBlank())
        }

        val truncatedItem = Protocol.item(
            json(
                "id" to uuid(), "type" to "article", "title" to "超长文章",
                "processing" to json("state" to "failed", "error" to json("code" to "output_truncated", "message" to "", "retryable" to true)),
                "extraction" to json("state" to "failed", "coverage" to "none", "error_code" to "provider_budget_exceeded", "message" to ""),
                "transcription" to json("state" to "failed", "error" to json("code" to "transcription_budget_exceeded", "message" to "")),
            )
        )
        assertEquals("output_truncated", truncatedItem.str("processing_error_code"))
        assertFalse(truncatedItem.optBoolean("processing_retryable"))
        assertTrue(truncatedItem.str("processing_error").isNotBlank())
        assertEquals("provider_budget_exceeded", truncatedItem.str("extraction_error_code"))
        assertTrue(truncatedItem.str("extraction_error").isNotBlank())
        assertEquals("transcription_budget_exceeded", truncatedItem.str("transcript_error_code"))
        assertTrue(truncatedItem.str("transcript_error").isNotBlank())

        val secretEmail = "secret.person@company.example"
        val secretCode = "849201"
        val secretInvite = "INV-SECRET-9988"
        val secretToken = "shy_super_secret_device_token_12345"
        val client = mockClient { _, _ ->
            MockReply(
                403,
                json(
                    "error" to json(
                        "code" to "login_failed",
                        "message" to "bad login for $secretEmail code=$secretCode invite=$secretInvite Bearer $secretToken",
                        "retryable" to false,
                    )
                ).toString(),
            )
        }
        val harness = TestHarness(client)
        val thrown = try {
            harness.network().verifyEmailCode("https://multi.example.com", secretEmail, secretCode, secretInvite)
            null
        } catch (e: Exception) {
            e
        }
        assertNotNull(thrown)
        val msg = thrown!!.message.orEmpty()
        val shown = connectFailure(thrown)
        for (leaked in listOf(secretEmail, secretCode, secretInvite, secretToken)) {
            assertFalse("错误信息不能包含敏感值: $msg", leaked in msg)
            assertFalse("展示文案不能包含敏感值: $shown", leaked in shown)
        }
    }

    @Test
    fun logoutDeactivateAndDeleteRequireConfirmationForUnsentData() {
        val harness = TestHarness()
        val accountA = AccountSpace.Account("11111111-1111-4111-8111-111111111111")
        harness.vaultFor(accountA).write("shy_a", "https://example.com", "srv", uuid(), accountA.accountId)
        harness.controller.switchTo(accountA)

        val audioId = uuid()
        harness.dataFor(accountA).audio(audioId).writeBytes("voice".toByteArray())
        harness.auxFor(accountA).recordings["voice:$audioId"] = json("audio" to audioId, "duration" to 1200, "route" to "home").toString()
        harness.dataFor(accountA).enqueueCreate(Capture.record("未传内容", "", "", false, Kind.idea))
        harness.dataFor(accountA).saveQuickDraft(QuickDraft(text = "草稿"))

        val summary = harness.controller.countUnsent(accountA)
        assertEquals(1, summary.pendingOperations)
        assertEquals(1, summary.pendingRecords)
        assertEquals(1, summary.pendingRecordings)
        assertTrue(summary.hasDrafts)
        assertTrue(summary.hasUnsent)

        assertEquals(AccountSpace.Default, harness.controller.deactivateCurrentSpace())
        assertEquals(AccountSpace.Default, harness.controller.activeSpace())
        assertEquals(1, harness.dataFor(accountA).pending().size)
        assertTrue(harness.dataFor(accountA).audio(audioId).isFile)

        val denied = harness.controller.deleteSpace(accountA, confirmUnsent = false)
        assertTrue(denied is DeleteSpaceResult.RequiresConfirmation)
        assertEquals(1, harness.dataFor(accountA).pending().size)
        assertTrue(harness.dataFor(accountA).audio(audioId).isFile)

        val deleted = harness.controller.deleteSpace(accountA, confirmUnsent = true)
        assertEquals(DeleteSpaceResult.Deleted, deleted)
        assertFalse(harness.dataFor(accountA).audio(audioId).exists())
        assertEquals("", harness.vaultFor(accountA).readToken())
        assertTrue(harness.auxFor(accountA).deleted)

        assertThrows(IllegalArgumentException::class.java) {
            harness.controller.deleteSpace(AccountSpace.Default, confirmUnsent = true)
        }
    }

    @Test
    fun migrateDefaultToAccountRejectsBoundSingleUserAndRecoversFromInterruptionsIdempotently() {
        val boundHarness = TestHarness()
        val target = AccountSpace.Account("33333333-3333-4333-8333-333333333333")
        boundHarness.vaultFor(AccountSpace.Default).write("shy_single", "https://self.example.com", "single-srv", uuid())
        boundHarness.dataFor(AccountSpace.Default).enqueueCreate(Capture.record("单人记录", "", "", false, Kind.idea))
        val rejected = boundHarness.controller.migrateDefaultToAccount(target)
        assertTrue(rejected is MigrationResult.Rejected)
        assertEquals(1, boundHarness.dataFor(AccountSpace.Default).records().size)
        assertTrue(boundHarness.dataFor(target).records().isEmpty())

        val harness = TestHarness()
        val audioId = uuid()
        val attId = uuid()
        val audioBytes = "recorded-audio-bytes".toByteArray()
        val attBytes = "attached-photo-bytes".toByteArray()
        harness.dataFor(AccountSpace.Default).audio(audioId).writeBytes(audioBytes)
        harness.dataFor(AccountSpace.Default).attachment(attId).writeBytes(attBytes)
        val att = DraftAttachment(attId, "image", "pic.jpg", "image/jpeg", attBytes.size.toLong(), "2".repeat(64))
        val rec = Capture.record("未连网时记的一条", "", audioId, false, Kind.note, listOf(att))
        harness.dataFor(AccountSpace.Default).enqueueCreate(rec)
        harness.dataFor(AccountSpace.Default).saveQuickDraft(QuickDraft(text = "默认空间草稿"))
        harness.auxFor(AccountSpace.Default).readingDrafts["edit:x:note"] = "编辑页草稿"
        val lostAudio = uuid()
        harness.dataFor(AccountSpace.Default).audio(lostAudio).writeBytes("lost-voice".toByteArray())
        harness.auxFor(AccountSpace.Default).recordings["voice:$lostAudio"] = json("audio" to lostAudio, "duration" to 1500, "route" to "home").toString()

        assertThrows(RuntimeException::class.java) {
            harness.controller.migrateDefaultToAccount(target) { phase ->
                if (phase == MigrationPhase.AfterFilesCopied) throw RuntimeException("simulated kill after files")
            }
        }
        assertTrue(harness.dataFor(AccountSpace.Default).audio(audioId).isFile)
        assertTrue(harness.dataFor(target).audio(audioId).isFile)
        assertArrayEquals(attBytes, harness.dataFor(target).attachment(attId).readBytes())

        assertThrows(RuntimeException::class.java) {
            harness.controller.migrateDefaultToAccount(target) { phase ->
                if (phase == MigrationPhase.AfterDatabaseCommitted) throw RuntimeException("simulated kill after db")
            }
        }
        assertEquals(1, harness.dataFor(target).records().size)
        assertEquals(1, harness.dataFor(target).pending().size)

        val completed = harness.controller.migrateDefaultToAccount(target)
        assertTrue(completed is MigrationResult.Completed)
        assertEquals(1, harness.dataFor(target).records().size)
        assertEquals(1, harness.dataFor(target).pending().size)
        assertEquals("默认空间草稿", harness.dataFor(target).quickDraft().text)
        assertEquals("编辑页草稿", harness.auxFor(target).readingDraftEntries()["edit:x:note"])
        assertTrue(harness.auxFor(target).pendingRecordingEntries().containsKey("voice:$lostAudio"))
        assertArrayEquals(audioBytes, harness.dataFor(target).audio(audioId).readBytes())
        assertArrayEquals(attBytes, harness.dataFor(target).attachment(attId).readBytes())
        assertTrue(harness.dataFor(AccountSpace.Default).records().isEmpty())
        assertTrue(harness.dataFor(AccountSpace.Default).pending().isEmpty())
        assertFalse(harness.dataFor(AccountSpace.Default).audio(audioId).exists())
        assertFalse(harness.dataFor(AccountSpace.Default).attachment(attId).exists())

        val repeat = harness.controller.migrateDefaultToAccount(target) as MigrationResult.Completed
        assertEquals(0, repeat.recordsMigrated)
        assertEquals(0, repeat.pendingMigrated)
        assertEquals(1, harness.dataFor(target).records().size)
        assertEquals(1, harness.dataFor(target).pending().size)
    }

    private fun mockBinaryClient(
        handler: (Request, ByteArray) -> Triple<Int, String, ByteArray>,
    ): OkHttpClient = OkHttpClient.Builder().addInterceptor { chain ->
        val req = chain.request()
        val buf = Buffer()
        req.body?.writeTo(buf)
        val (status, contentType, bodyBytes) = handler(req, buf.readByteArray())
        Response.Builder()
            .request(req)
            .protocol(OkProtocol.HTTP_1_1)
            .code(status)
            .message("HTTP $status")
            .body(bodyBytes.toResponseBody(contentType.toMediaType()))
            .build()
    }.build()

    @Test
    fun exportArchiveStreamsValidZipAndRejectsNon200OrCorruptPayload() = runBlocking {
        val accountA = AccountSpace.Account("11111111-1111-4111-8111-111111111111")
        val baseUrl = "https://multi.example.com"
        val validZip = ByteArray(40 * 1024) { idx -> (idx % 251).toByte() }.apply {
            this[0] = 'P'.code.toByte()
            this[1] = 'K'.code.toByte()
            this[2] = 0x03
            this[3] = 0x04
        }
        val mode = AtomicInteger(0)
        val observedAuth = CopyOnWriteArrayList<String?>()
        val observedIdemp = CopyOnWriteArrayList<String?>()

        val client = mockBinaryClient { req, _ ->
            observedAuth.add(req.header("Authorization"))
            observedIdemp.add(req.header("Idempotency-Key"))
            when (mode.get()) {
                0 -> Triple(200, "application/zip", validZip)
                1 -> Triple(200, "application/zip", "NOT_A_ZIP_HEADER".encodeToByteArray())
                2 -> Triple(200, "text/html; charset=utf-8", "<html>oops</html>".encodeToByteArray())
                3 -> Triple(
                    500,
                    "application/json; charset=utf-8",
                    json("error" to json("code" to "internal_error", "message" to "boom lin@example.com shy_secret_123")).toString().encodeToByteArray(),
                )
                else -> Triple(
                    401,
                    "application/json; charset=utf-8",
                    json("error" to json("code" to "unauthorized", "message" to "expired")).toString().encodeToByteArray(),
                )
            }
        }

        val harness = TestHarness(client)
        harness.vaultFor(accountA).write("shy_export_tok", baseUrl, "mu-srv", uuid(), accountA.accountId)
        harness.dataFor(accountA).setAll(mapOf("base_url" to baseUrl, "server_id" to "mu-srv", "account_id" to accountA.accountId))
        harness.controller.switchTo(accountA)

        val out = java.io.ByteArrayOutputStream()
        val written = harness.network(accountA).exportArchive(out)
        assertEquals(validZip.size.toLong(), written)
        assertArrayEquals(validZip, out.toByteArray())
        assertEquals("Bearer shy_export_tok", observedAuth.single())
        assertNull("GET /v1/export 不应带 Idempotency-Key", observedIdemp.single())

        mode.set(1)
        val corruptOut = java.io.ByteArrayOutputStream()
        assertThrows(IllegalStateException::class.java) {
            runBlocking { harness.network(accountA).exportArchive(corruptOut) }
        }
        assertEquals(0, corruptOut.size())

        mode.set(2)
        assertThrows(IllegalStateException::class.java) {
            runBlocking { harness.network(accountA).exportArchive(java.io.ByteArrayOutputStream()) }
        }

        mode.set(3)
        val serverErr = try {
            harness.network(accountA).exportArchive(java.io.ByteArrayOutputStream())
            null
        } catch (e: ApiError) {
            e
        }
        assertNotNull(serverErr)
        assertEquals(500, serverErr!!.status)
        assertFalse("lin@example.com" in serverErr.message.orEmpty())
        assertFalse("shy_secret_123" in serverErr.message.orEmpty())
        assertEquals("shy_export_tok", harness.vaultFor(accountA).readToken())

        mode.set(4)
        val authErr = try {
            harness.network(accountA).exportArchive(java.io.ByteArrayOutputStream())
            null
        } catch (e: ApiError) {
            e
        }
        assertNotNull(authErr)
        assertEquals(401, authErr!!.status)
        assertEquals("", harness.vaultFor(accountA).readToken())
    }

    @Test
    fun deleteAccountSendsExpectedBodyWithoutIdempotencyKeyAndProtectsLocalDataOnFailure() = runBlocking {
        val accountA = AccountSpace.Account("11111111-1111-4111-8111-111111111111")
        val baseUrl = "https://multi.example.com"
        val mode = AtomicInteger(0)
        val seenRequests = CopyOnWriteArrayList<Pair<Request, JSONObject>>()

        val client = mockClient { req, bytes ->
            val body = runCatching { JSONObject(bytes.decodeToString()) }.getOrDefault(JSONObject())
            seenRequests.add(req to body)
            when (mode.get()) {
                0 -> MockReply(
                    400,
                    json("error" to json("code" to "validation_error", "message" to "mismatch lin@example.com shy_del_tok")).toString(),
                )
                1 -> MockReply(
                    503,
                    json("error" to json("code" to "capability_unavailable", "message" to "single user mode")).toString(),
                )
                2 -> MockReply(
                    200,
                    json("status" to "deleted", "account_id" to "99999999-9999-4999-8999-999999999999").toString(),
                )
                3 -> MockReply(
                    200,
                    json("status" to "pending", "account_id" to accountA.accountId).toString(),
                )
                4 -> MockReply(
                    200,
                    json("status" to "deleted", "account_id" to accountA.accountId.uppercase()).toString(),
                )
                else -> MockReply(
                    200,
                    json("status" to "deleted", "account_id" to accountA.accountId).toString(),
                )
            }
        }

        val harness = TestHarness(client)
        harness.vaultFor(accountA).write("shy_del_tok", baseUrl, "mu-srv", uuid(), accountA.accountId)
        harness.dataFor(accountA).setAll(mapOf("base_url" to baseUrl, "server_id" to "mu-srv", "account_id" to accountA.accountId))
        harness.controller.switchTo(accountA)
        harness.dataFor(accountA).enqueueCreate(Capture.record("待保留的本机记录", "", "", false, Kind.idea))

        // 400 validation_error: 脱敏且绝不删除本机空间
        mode.set(0)
        val badReq = try {
            harness.network(accountA).deleteAccount(confirm = "注销账号", email = "lin@example.com")
            null
        } catch (e: ApiError) {
            e
        }
        assertNotNull(badReq)
        assertEquals(400, badReq!!.status)
        assertFalse("lin@example.com" in badReq.message.orEmpty())
        assertFalse("shy_del_tok" in badReq.message.orEmpty())
        assertEquals(accountA, harness.controller.activeSpace())
        assertEquals(1, harness.dataFor(accountA).records().size)
        assertEquals("shy_del_tok", harness.vaultFor(accountA).readToken())

        val (firstReq, firstBody) = seenRequests.first()
        assertEquals("POST", firstReq.method)
        assertEquals("/v1/account/delete", firstReq.url.encodedPath)
        assertEquals("Bearer shy_del_tok", firstReq.header("Authorization"))
        assertNull("POST /v1/account/delete 不得发送 Idempotency-Key", firstReq.header("Idempotency-Key"))
        assertEquals("注销账号", firstBody.str("confirm"))
        assertEquals("lin@example.com", firstBody.str("email"))

        // 503 capability_unavailable: 保留本机数据
        mode.set(1)
        val unavail = try {
            harness.network(accountA).deleteAccount(confirm = "注销账号", email = null)
            null
        } catch (e: ApiError) {
            e
        }
        assertNotNull(unavail)
        assertEquals(503, unavail!!.status)
        assertFalse("email 为空时不应发送 email 字段", seenRequests.last().second.has("email"))
        assertEquals(1, harness.dataFor(accountA).records().size)

        // 200 但 account_id 不匹配: 抛异常且保留本机数据
        mode.set(2)
        assertThrows(IllegalStateException::class.java) {
            runBlocking { harness.network(accountA).deleteAccount(confirm = "注销账号", email = "lin@example.com") }
        }
        assertEquals(1, harness.dataFor(accountA).records().size)

        // 200 但 status != deleted: 抛异常且保留本机数据
        mode.set(3)
        assertThrows(IllegalStateException::class.java) {
            runBlocking { harness.network(accountA).deleteAccount(confirm = "注销账号", email = "lin@example.com") }
        }
        assertEquals(1, harness.dataFor(accountA).records().size)

        // 200 且 status == deleted, account_id 匹配（忽略大小写）-> 返回规范化 id，再删本机空间
        mode.set(4)
        val deletedId = harness.network(accountA).deleteAccount(confirm = "注销账号", email = "lin@example.com")
        assertEquals(accountA.accountId, deletedId)
        assertEquals(DeleteSpaceResult.Deleted, harness.controller.deleteSpace(accountA, confirmUnsent = true))
        assertEquals(AccountSpace.Default, harness.controller.activeSpace())
        assertEquals("", harness.vaultFor(accountA).readToken())
        assertTrue(harness.auxFor(accountA).deleted)
    }

    @Test
    fun privacyPolicyUrlNormalizesValidBasesAndRejectsInvalidOnes() {
        assertEquals("https://fubiao.example.com/privacy", Protocol.privacyPolicyUrl("https://fubiao.example.com"))
        assertEquals("https://fubiao.example.com/privacy", Protocol.privacyPolicyUrl(" https://fubiao.example.com/ "))
        assertEquals("http://10.0.2.2:18741/privacy", Protocol.privacyPolicyUrl("http://10.0.2.2:18741"))
        assertEquals("http://127.0.0.1:18741/privacy", Protocol.privacyPolicyUrl("http://127.0.0.1:18741/"))
        assertEquals("http://localhost:8080/privacy", Protocol.privacyPolicyUrl("http://localhost:8080"))

        assertNull(Protocol.privacyPolicyUrl(""))
        assertNull(Protocol.privacyPolicyUrl("   "))
        assertNull(Protocol.privacyPolicyUrl("http://example.com"))
        assertNull(Protocol.privacyPolicyUrl("https://example.com/sub"))
        assertNull(Protocol.privacyPolicyUrl("https://user:pass@example.com"))
        assertNull(Protocol.privacyPolicyUrl("https://example.com?a=1"))
        assertNull(Protocol.privacyPolicyUrl("https://example.com#sec"))
        assertNull(Protocol.privacyPolicyUrl("ftp://example.com"))
        assertNull(Protocol.privacyPolicyUrl("not a url"))
    }
}
