package app.fubiao.mobile

import androidx.test.platform.app.InstrumentationRegistry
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
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import java.time.Instant
import java.util.concurrent.CopyOnWriteArrayList

/**
 * 别处删掉了记录，本机还有没传的内容。用真实的 Store 和 SQLite，服务端由拦截器假扮。
 * 每个用例各用一个账号空间，互不串。
 */
class RemoteDeletionTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val spaces = mutableListOf<AccountSpace.Account>()

    @After fun cleanUp() {
        for (space in spaces) {
            Store.closeAndRemove(space)
            context.deleteDatabase(SpaceLayout.of(context, space).databaseName)
        }
    }

    private fun newSpace() = AccountSpace.Account(uuid()).also { spaces.add(it) }

    private fun open(space: AccountSpace = newSpace()) = Store.of(context, space)

    private fun serverItem(id: String, text: String, type: String = "idea") = json(
        "id" to id, "version" to 1, "type" to type, "type_source" to "auto", "title" to "标题", "raw_text" to text,
        "body_text" to text, "note" to "", "capture_notes" to JSONArray(), "capture_mode" to "save_only",
        "source" to json("kind" to "text", "url" to null), "archived" to false, "bookmarked" to false, "read" to false,
        "processing" to json("stage" to null, "state" to "idle"), "attachments" to JSONArray(),
        "captured_at" to now(), "timezone" to "Asia/Shanghai", "updated_at" to now(), "deleted_at" to null,
    )

    /** 已经同步过的一页：本机有，没有待传。 */
    private fun Store.synced(text: String = "原文", type: String = "idea"): String {
        val id = uuid()
        local(Protocol.item(serverItem(id, text, type)))
        return id
    }

    private fun Store.editBody(id: String, text: String) = save(checkNotNull(record(id)).put("body_text", text))

    private fun Store.deletedElsewhere(id: String) =
        pull(listOf(json("entity_id" to id, "entity_type" to "item", "op" to "delete")), "c-delete")

    /** 和服务器一样：旧编号的写请求回 410，新建照收。 */
    private fun accepting(gone: String) = FakeServer { request ->
        val path = request.url.encodedPath.removePrefix("/v1")
        when {
            request.method == "POST" && path == "/items" -> {
                val sent = JSONObject(Buffer().also { request.body!!.writeTo(it) }.readUtf8())
                201 to json("result" to "created", "item" to serverItem(sent.getString("id"), sent.optString("text"))).toString()
            }
            path.startsWith("/attachments/") -> 200 to """{"state":"ready"}"""
            request.method != "GET" && gone !in path && gone.isNotEmpty() -> 200 to "{}"
            else -> null
        }
    }

    private fun attachment(store: Store, text: String?): JSONObject {
        val id = uuid()
        if (text != null) store.attachment(id).writeText(text)
        return json("id" to id, "kind" to "file", "filename" to "$id.txt", "mime_type" to "text/plain",
            "byte_size" to 3, "sha256" to "", "state" to "ready")
    }

    private fun reopen(store: Store): Store {
        val space = store.space
        Store.closeAndRemove(space)
        return Store.of(context, space)
    }

    /** 只记下写请求；默认对写操作回 410，同步流为空。 */
    private class FakeServer(
        val reply: (Request) -> Pair<Int, String>? = { null },
    ) {
        val writes = CopyOnWriteArrayList<String>()

        val client: OkHttpClient = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            val path = request.url.encodedPath.removePrefix("/v1")
            // 每次同步末尾的设备上报不是记录的写入。
            if (request.method != "GET" && !path.startsWith("/devices")) {
                val body = Buffer().also { request.body?.writeTo(it) }.readUtf8()
                writes.add("${request.method} $path $body")
            }
            val (status, text) = reply(request) ?: when {
                path == "/sync/changes" -> 200 to """{"changes":[],"next_cursor":"c","has_more":false}"""
                path == "/account" -> 503 to """{"error":{"code":"capability_unavailable","message":"无"}}"""
                request.method == "GET" -> 404 to """{"error":{"code":"not_found","message":"无"}}"""
                else -> 410 to """{"error":{"code":"item_deleted","message":"这条记录已删除。"}}"""
            }
            Response.Builder().request(request).protocol(OkProtocol.HTTP_1_1).code(status).message("HTTP $status")
                .body(text.toResponseBody("application/json".toMediaType())).build()
        }.build()
    }

    private fun network(store: Store, server: FakeServer): Network {
        val space = store.space as AccountSpace.Account
        val vault = object : TokenVault {
            override fun readToken() = "token"
            override fun write(token: String, baseUrl: String, serverId: String, deviceId: String, accountId: String) = Unit
            override fun writeMetadata(baseUrl: String, serverId: String, deviceId: String, accountId: String) = Unit
            override fun baseUrl() = "http://127.0.0.1:1"
            override fun serverId() = "server"
            override fun deviceId() = "device"
            override fun accountId() = space.accountId
            override fun clearToken() = Unit
            override fun wipeAll() = Unit
        }
        val runtime = object : NetworkRuntime {
            override fun dataFor(space: AccountSpace) = store.asSpaceData()
            override fun vaultFor(space: AccountSpace) = vault
            override fun activeSpace(): AccountSpace = space
            override fun activateSpace(space: AccountSpace) = Unit
            override fun refreshReminders(space: AccountSpace) = Unit
            override fun canNotify() = false
            override fun deviceName() = "test"
            override fun appVersion() = "test"
            override fun timezone() = "Asia/Shanghai"
        }
        return Network(space, store.asSpaceData(), vault, runtime, store, server.client)
    }

    private fun sync(store: Store, server: FakeServer) = runBlocking { network(store, server).sync(manual = true) }

    private fun assertHeld(store: Store, id: String, body: String) {
        assertEquals("改过的话还在", body, store.record(id)?.str("body_text"))
        assertNotNull("等用户选", store.conflict(id))
    }

    @Test fun pulledDeletionKeepsAnUnsentEdit() {
        val store = open()
        val id = store.synced()
        store.editBody(id, "离线改过的正文")

        store.deletedElsewhere(id)

        assertHeld(store, id, "离线改过的正文")
    }

    @Test fun refusedPushKeepsAnUnsentEdit() {
        val store = open()
        val id = store.synced()
        store.editBody(id, "离线改过的正文")
        val server = FakeServer()

        sync(store, server)

        assertHeld(store, id, "离线改过的正文")
        assertEquals(1, server.writes.size)
    }

    @Test fun reminderRejectionThatFindsTheRecordDeletedKeepsAnUnsentEdit() {
        val store = open()
        val id = store.synced(type = "task")
        val at = Instant.now().plusSeconds(3600).toString()
        store.action("reminder", id, json("base_version" to 0, "remind_at" to at, "timezone" to "Asia/Shanghai"),
            checkNotNull(store.record(id)).put("reminder_state", "scheduled").put("remind_at", at))
        val server = FakeServer { request ->
            val path = request.url.encodedPath
            when {
                request.method == "PUT" -> 409 to """{"error":{"code":"version_conflict","message":"改过了"}}"""
                path == "/v1/items/$id" -> 200 to serverItem(id, "原文", "task").put("deleted_at", now()).toString()
                else -> null
            }
        }

        sync(store, server)

        assertNotNull("定下的时间还在", store.record(id)?.str("remind_at")?.takeIf { it == at })
        assertNotNull(store.conflict(id))
    }

    @Test fun heldPageSurvivesRepeatedSyncAndReopening() {
        var store = open()
        val id = store.synced()
        store.editBody(id, "离线改过的正文")
        val server = FakeServer()
        sync(store, server)
        val first = checkNotNull(store.conflict(id)).toString()

        sync(store, server)
        store.deletedElsewhere(id)
        store = reopen(store)
        sync(store, server)
        store.resetCursor()

        assertHeld(store, id, "离线改过的正文")
        assertEquals(first, store.conflict(id).toString())
        assertTrue("藏起来，不在列表里", store.record(id)!!.str("deleted_at").isNotBlank())
        assertEquals("旧编号只试过那一次", 1, server.writes.size)
    }

    @Test fun nothingWritesToTheOldIdWhileUndecided() {
        val store = open()
        val id = store.synced(type = "task")
        store.editBody(id, "改过")
        store.deletedElsewhere(id)

        store.action("task", id, json("status" to "done"))
        store.action("item_flag", id, json("bookmarked" to true))
        store.editBody(id, "又改了")
        val server = FakeServer()
        sync(store, server)

        assertEquals(emptyList<String>(), server.writes.toList())
        assertNotNull(store.conflict(id))
        assertTrue("旧页面存下来也不露面", store.record(id)!!.str("deleted_at").isNotBlank())
    }

    @Test fun keepingUploadsOneNewRecordAndNeverRevivesTheOldId() {
        var store = open()
        val id = store.synced()
        store.editBody(id, "离线改过的正文")
        store.local(store.record(id)!!.put("bookmarked", true))
        store.deletedElsewhere(id)

        val kept = checkNotNull(store.resolveDeletion(id, keep = true))
        assertNull("第二次什么也不做", store.resolveDeletion(id, keep = true))
        store.resolveConflict(id, false)
        store = reopen(store)
        val server = accepting(gone = id)
        sync(store, server)
        sync(store, server)

        assertNotEquals(id, kept.id)
        assertNull(store.record(id))
        assertNull(store.conflict(id))
        assertEquals("离线改过的正文", store.record(kept.id)!!.str("body_text"))
        assertEquals("", store.record(kept.id)!!.str("deleted_at"))
        assertEquals("看得见的标题跟过去", "标题", store.record(kept.id)!!.str("title"))
        assertEquals(1, server.writes.count { it.startsWith("POST /items ") })
        assertTrue(server.writes.none { id in it })
        assertTrue(server.writes.any { kept.id in it && "bookmarked" in it })
        assertEquals(1, store.records().size)
        assertTrue(store.pending().isEmpty())
    }

    @Test fun keepingCarriesAttachmentsDraftsAndReminderAndNamesWhatIsMissing() {
        val store = open()
        val id = store.synced(type = "task")
        val here = attachment(store, "原件")
        val gone = attachment(store, null)
        val at = Instant.now().plusSeconds(3600).toString()
        store.local(store.record(id)!!.put("attachments", JSONArray().put(here).put(gone))
            .put("reminder_state", "scheduled").put("remind_at", at))
        val typed = attachment(store, "草稿附件")
        store.set("sunset_talk_draft:$id", json("text" to "打了一半", "attachments" to JSONArray().put(typed)).toString())
        store.action("message", id, json("method" to "POST", "path" to "/items/$id/messages",
            "body" to json("id" to uuid(), "text" to "排着队的话", "attachments" to JSONArray())))
        val prefs = store.editDrafts()
        prefs.edit().putString("edit:$id:note", "没保存的备注").putString("edit:$id:base:note", "").commit()

        store.deletedElsewhere(id)
        val shown = checkNotNull(store.heldContent(id))
        assertEquals(listOf(here.str("filename")), shown.files)
        assertEquals(listOf(gone.str("filename")), shown.missing)
        assertEquals("排着队的话\n\n打了一半", shown.unsent)
        assertEquals(listOf(typed.str("filename")), shown.unsentFiles)
        assertTrue(shown.editing)

        val kept = checkNotNull(store.resolveDeletion(id, keep = true))

        assertEquals(listOf(gone.str("filename")), kept.missing)
        val copy = store.record(kept.id)!!
        val carried = copy.objects("attachments").single()
        assertNotEquals(here.str("id"), carried.str("id"))
        assertEquals("原件", store.attachment(carried.str("id")).readText())
        val draft = JSONObject(store.get("sunset_talk_draft:${kept.id}"))
        assertEquals("排着队的话\n\n打了一半", draft.str("text"))
        assertEquals("草稿附件", store.attachment(draft.objects("attachments").single().str("id")).readText())
        assertEquals("scheduled", copy.str("reminder_state"))
        assertEquals(listOf("create", "reminder"), store.pending().map { it.kind })
        assertTrue("没发的话不自动发", store.pending().none { it.kind == "message" })
        assertEquals("没保存的备注", prefs.getString("edit:${kept.id}:note", null))
        assertNull(prefs.getString("edit:$id:note", null))
        assertFalse(store.attachment(here.str("id")).exists())
        assertFalse(store.attachment(typed.str("id")).exists())
        assertEquals("", store.get("sunset_talk_draft:$id"))
    }

    @Test fun discardingRemovesWordsFilesAndQueue() {
        val store = open()
        val id = store.synced()
        val here = attachment(store, "原件")
        store.local(store.record(id)!!.put("attachments", JSONArray().put(here)))
        store.editBody(id, "不要了")
        store.set("sunset_talk_draft:$id", json("text" to "打了一半").toString())
        store.deletedElsewhere(id)

        assertNull(store.resolveDeletion(id, keep = false))
        val server = FakeServer()
        sync(store, server)

        assertNull(store.record(id))
        assertNull(store.conflict(id))
        assertTrue(store.pending().isEmpty())
        assertFalse(store.attachment(here.str("id")).exists())
        assertEquals("", store.get("sunset_talk_draft:$id"))
        assertEquals(emptyList<String>(), server.writes.toList())
    }

    @Test fun aChatDraftAloneIsHeld() {
        val store = open()
        val id = store.synced()
        store.set("sunset_talk_draft:$id", json("text" to "只打了字").toString())

        store.deletedElsewhere(id)

        assertNotNull(store.conflict(id))
        val kept = checkNotNull(store.resolveDeletion(id, keep = true))
        assertEquals("原文", store.record(kept.id)!!.str("body_text"))
        assertEquals("只打了字", JSONObject(store.get("sunset_talk_draft:${kept.id}")).str("text"))
    }

    /** 「放进知识库」页存下的编辑框。[edited] 是用户动过文字。 */
    private fun Store.knowledgeEditor(id: String, text: String, draft: String = "", edited: Boolean = true) =
        set("memory_editor:$id:", json("text" to text, "id" to draft, "edited" to edited).toString())

    @Test fun knowledgeWordsNotYetOnTheServerAreHeld() {
        val store = open()
        val id = store.synced()
        store.knowledgeEditor(id, "放进知识库前改的话")

        store.deletedElsewhere(id)

        assertNotNull("改过的话还没传，不能清掉", store.conflict(id))
        val shown = checkNotNull(store.heldContent(id))
        assertEquals("放进知识库前改的话", shown.knowledge)
        val kept = checkNotNull(store.resolveDeletion(id, keep = true))
        assertEquals("放进知识库前改的话", JSONObject(store.get("sunset_talk_draft:${kept.id}")).str("text"))
        assertEquals("", store.get("memory_editor:$id:"))
    }

    @Test fun knowledgeTextTheServerHasOrThatWasNeverEditedStillDeletes() {
        val store = open()
        val synced = store.synced()
        val untouched = store.synced()
        val draft = uuid()
        store.set("knowledge_draft:$draft", json("id" to draft, "text" to "服务器上已有").toString())
        store.knowledgeEditor(synced, "服务器上已有", draft = draft)
        store.knowledgeEditor(untouched, "原样没动的摘要", edited = false)

        store.deletedElsewhere(synced)
        store.deletedElsewhere(untouched)

        assertNull(store.record(synced))
        assertNull(store.record(untouched))
    }

    @Test fun organisingAloneStillDeletes() {
        val store = open()
        val id = store.synced()
        store.setItemFlag(id, ItemFlag.Bookmark, true)
        store.save(store.record(id)!!.put("archived", true))

        store.deletedElsewhere(id)

        assertNull(store.record(id))
        assertNull(store.conflict(id))
        assertTrue(store.pending().isEmpty())
    }

    @Test fun restoringElsewhereLiftsTheHoldButAnOldReplayDoesNot() {
        val store = open()
        val id = store.synced()
        store.editBody(id, "离线改过的正文")
        store.deletedElsewhere(id)
        val upsert = { version: Int ->
            json("entity_id" to id, "entity_type" to "item", "op" to "upsert",
                "data" to serverItem(id, "原文").put("version", version))
        }

        store.pull(listOf(upsert(1)), "old")
        assertNotNull(store.conflict(id))

        store.pull(listOf(upsert(3)), "restored")
        assertNull(store.conflict(id))
        assertHeldBody(store, id, "离线改过的正文")
        assertEquals("", store.record(id)!!.str("deleted_at"))
        assertEquals(listOf("record"), store.pending().map { it.kind })
    }

    @Test fun twoAccountsDoNotShareTheHold() {
        val mine = open()
        val other = open()
        val id = mine.synced()
        other.local(mine.record(id)!!)
        mine.editBody(id, "我的改动")
        other.editBody(id, "别人的改动")
        mine.deletedElsewhere(id)

        assertNull(other.conflict(id))
        assertEquals("", other.record(id)!!.str("deleted_at"))
        val kept = checkNotNull(mine.resolveDeletion(id, keep = true))
        assertEquals("我的改动", mine.record(kept.id)!!.str("body_text"))
        assertNull(other.record(kept.id))
        assertEquals("别人的改动", other.record(id)!!.str("body_text"))
        assertEquals(listOf("record"), other.pending().map { it.kind })
    }

    private fun assertHeldBody(store: Store, id: String, body: String) =
        assertEquals("改过的话还在", body, store.record(id)?.str("body_text"))
}
