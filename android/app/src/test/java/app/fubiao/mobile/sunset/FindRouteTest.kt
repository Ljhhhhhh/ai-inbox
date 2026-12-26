package app.fubiao.mobile.sunset

import app.fubiao.mobile.json
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class FindRouteTest {
    private val uuid = "3f0c2a9e-5b1d-4c7a-9e51-2d6b8f4a1c00"

    private fun route(value: String, stored: Set<String> = emptySet()) = findRoute(value) { it in stored }

    @Test fun oldRoutesStillOpenSomethingSensible() {
        assertEquals(FindRoute.Box(""), route("search"))
        assertEquals(FindRoute.Box(""), route("ask"))
        assertEquals(FindRoute.Box("交接: 夜班"), route("search:交接: 夜班"))
        assertEquals(FindRoute.Box("夜班漏了什么？"), route("ask:夜班漏了什么？"))
        assertEquals(FindRoute.Answer(uuid), route("ask:$uuid"))
        assertEquals(FindRoute.Answer("q-1"), route("ask:q-1", setOf("q-1")))
        assertEquals(FindRoute.Scoped("t1"), route("ask:scope-t1"))
        // 搜索词长得像编号也还是搜索。
        assertEquals(FindRoute.Box(uuid), route("search:$uuid"))
    }

    @Test fun savedDraftsAreNotLost() {
        assertEquals("写到一半", openingText("写到一半", "原话"))
        assertEquals("原话", openingText("", "原话"))
        val asked = json("active_id" to "q1")
        assertEquals("q1", scopedAnswer(asked, ""))
        assertEquals("", scopedAnswer(asked, "又改了一句"))
        assertEquals("", scopedAnswer(JSONObject(), ""))
        assertEquals("旧话" to "", movedDraft("", "旧话"))
        assertNull(movedDraft("框里已有", "旧话"))
        assertNull(movedDraft("", ""))
    }

    @Test fun scopeIsNeverWidenedSilently() {
        val kept = ticketScope(json("ids" to JSONArray(listOf("a", "b")), "excluded" to 1))
        assertEquals(listOf("a", "b"), kept.ids)
        assertEquals(1, kept.excluded)
        assertEquals("a", scopedQuestion("q", "问", kept, false, "Asia/Taipei").getJSONArray("item_ids").getString(0))
        val lost = ticketScope(JSONObject())
        assertFalse(lost.usable)
        assertThrows(IllegalStateException::class.java) { scopedQuestion("q", "问", lost, false, "Asia/Taipei") }
    }

    @Test fun doubleTapAsksOnce() {
        val once = AskOnce()
        assertTrue(once.start())
        assertFalse(once.start())
        once.finish()
        assertTrue(once.start())
    }

    private fun ticket(vararg ids: String, prefill: String = "交接", active: String? = null, at: String = "1") =
        json("ids" to JSONArray(ids.toList()), "prefill" to prefill, "active_id" to active, "at" to at)

    @Test fun sameSearchAndSameIdsReopenTheUnaskedTicket() {
        val tickets = mapOf("old" to ticket("a", "b"), "asked" to ticket("a", "b", active = "q"), "newer" to ticket("a", "b", at = "2"))
        assertEquals("old", reusableTicket(tickets, mapOf("old" to "写到一半"), listOf("b", "a"), "交接"))
        assertEquals("newer", reusableTicket(tickets, emptyMap(), listOf("a", "b"), "交接"))
        assertNull(reusableTicket(tickets, emptyMap(), listOf("a", "b", "c"), "交接"))
        assertNull(reusableTicket(tickets, emptyMap(), listOf("a"), "交接"))
        assertNull(reusableTicket(tickets, emptyMap(), listOf("a", "b"), "夜班"))
        assertNull(reusableTicket(mapOf("asked" to tickets.getValue("asked")), emptyMap(), listOf("a", "b"), "交接"))
    }

    @Test fun unsentScopedDraftsAreListedUntilClearedOrAsked() {
        val tickets = mapOf("t1" to ticket("a", "b"), "t2" to ticket("a", at = "2"))
        val drafts = mapOf("t1" to "第一句", "t2" to "第二句", "lost" to "票据没了")
        assertEquals(listOf(UnsentAsk("t2", "第二句", 1), UnsentAsk("t1", "第一句", 2)), unsentAsks(tickets, drafts))
        // 清空和发出都把草稿键写成空串。
        assertTrue(unsentAsks(tickets, mapOf("t1" to "", "t2" to "  ")).isEmpty())
    }

    @Test fun frozenTitlesKeepServerOnlyPagesVisibleAndCounted() {
        val scope = freezeAskScope(listOf(
            SearchHit("remote:801", "801", "“服务端一页”", "", fromServer = true),
            SearchHit("remote:5", "5", "冻结时的标题", "", fromServer = true)
        ), emptySet())
        val stored = ticketScope(json("ids" to JSONArray(scope.ids), "titles" to JSONObject(scope.titles)))
        val (rows, missing) = scopeRows(stored) { if (it == "5") "本机现在的标题" else null }
        assertEquals(listOf(ScopeRow("801", "“服务端一页”", false), ScopeRow("5", "本机现在的标题", true)), rows)
        assertEquals(0, missing)
        val (oldRows, oldMissing) = scopeRows(ticketScope(ticket("801", "802", "5"))) { if (it == "5") "本机" else null }
        assertEquals(2, oldMissing)
        assertEquals(3, oldRows.size + oldMissing)
    }

    @Test fun questionTextIsNeverReadAsARoute() {
        for (text in listOf("scope-notaticket", uuid)) {
            val parsed = findRoute("reask:q-1", { if (it == "q-1") text else "" }) { true }
            assertEquals(FindRoute.Box(text), parsed)
        }
        assertEquals("sunset_ask_draft:reask-q-1", draftKey("reask:q-1"))
        assertEquals("sunset_ask_draft:scope-t", draftKey("ask:scope-t"))
        assertEquals("sunset_ask_draft:", draftKey("search"))
    }

    @Test fun onlyPagesStillOnTheStackKeepTheirState() {
        val states = mutableMapOf(("search" to 1) to 1, ("ask:q1" to 2) to 2, ("ask:q2" to 2) to 3, ("ask" to 3) to 4)
        states.keepOnTrail(listOf("library", "search", "ask:q2"))
        assertEquals(setOf("search" to 1, "ask:q2" to 2), states.keys)
        states.keepOnTrail(listOf("home"))
        assertTrue(states.isEmpty())
    }

    @Test fun historyRowSaysWhetherItLeftThePhone() {
        assertEquals("等待发送", askedState("queued", false, true))
        assertEquals("等待回答", askedState("running", false, false))
        assertEquals("依据不足", askedState("succeeded", false, false))
    }

    @Test
    fun leftoverWordsAreSelectedSoTypingReplacesThem() {
        assertEquals(0, FindView("交接", selected = true).field.selection.min)
        assertEquals(2, FindView("交接", selected = true).field.selection.max)
        assertEquals(2, FindView("交接").field.selection.min)
    }
}
