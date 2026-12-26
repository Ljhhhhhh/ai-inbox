package app.fubiao.mobile.sunset

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.*
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import app.fubiao.mobile.*
import org.json.JSONArray
import org.json.JSONObject
import java.util.WeakHashMap

internal const val MaxAskItems = 100

internal data class AskScope(val ids: List<String>, val excluded: Int, val titles: Map<String, String> = emptyMap()) {
    val usable get() = ids.size in 1..MaxAskItems
    val label get() = when {
        ids.size > MaxAskItems -> "命中超过 100 页。请缩小搜索范围后再问。"
        ids.isEmpty() -> "这批结果还没有可供服务器查阅的记录。"
        excluded > 0 -> "只查这 ${ids.size} 页，另有 $excluded 条结果暂不可引用。"
        else -> "只查这 ${ids.size} 页搜索结果。"
    }
}

internal fun freezeAskScope(hits: List<SearchHit>, synced: Set<String>): AskScope {
    val eligible = hits.filter { hit ->
        hit.itemId.isNotBlank() && (hit.fromServer || hit.itemId in synced)
    }
    // 只在服务端命中的页本机还没有，标题跟着范围记下，确认时照样看得见。
    val titles = buildMap { eligible.forEach { putIfAbsent(it.itemId, it.title) } }
    return AskScope(eligible.map { it.itemId }.distinct(), hits.size - eligible.size, titles)
}

internal fun scopedQuestion(id: String, text: String, scope: AskScope?, knowledge: Boolean, zone: String): JSONObject {
    check(scope == null || scope.usable) { scope?.label.orEmpty() }
    require(text.length in 1..2000 && !containsNullCharacter(text)) { "问题需为 1 到 2000 字，且不能含空字符。" }
    return json("id" to id, "question" to text, "item_ids" to scope?.let { JSONArray(it.ids) },
        "include_knowledge" to knowledge, "timezone" to zone)
}

internal suspend fun AppState.saveQuestion(body: JSONObject, scopeTicket: String?, draftKey: String, draft: String): Result<Unit> = write {
    val id = body.str("id")
    val key = "question:$id"
    if (get(key).isBlank()) {
        network.queue("POST", "/questions", body, id, "question")
        setAll(mapOf(key to body.copy().put("status", "queued").put("created_at", now()).toString(), "last_question" to id))
        if (get(draftKey) == draft) set(draftKey, "")
        // 从「翻着这几页」问出去的，框里那句原话也算发出了。
        if (scopeTicket != null && get(AskDraftPrefix).trim() == draft.trim()) set(AskDraftPrefix, "")
        if (scopeTicket != null) {
            val scopeKey = "sunset_ask_scope:$scopeTicket"
            set(scopeKey, cached(this, scopeKey).put("active_id", id).toString())
            // 服务端的回执里没有范围，换个问法时靠它找回。
            set("sunset_ask_scope_of:$id", scopeTicket)
        }
    }
}

internal suspend fun AppState.retrySavedQuestion(id: String): Result<Unit> = write {
    val key = "question:$id"
    val existing = cached(this, key)
    if (pending().any { it.kind == "question" && it.target == id }) return@write
    check(existing.str("status") in setOf("failed", "cancelled", "invalidated")) { "这条问题现在不能重试。" }
    network.queue("POST", "/questions/$id/retry", JSONObject(), id, "question")
    set(key, existing.put("status", "queued").put("error", JSONObject.NULL).toString())
}

internal const val AskDraftPrefix = "sunset_ask_draft:"

/** `search…` 和 `ask…` 各种旧路由该打开什么。 */
internal sealed interface FindRoute {
    data class Box(val prefill: String) : FindRoute
    data class Scoped(val ticket: String) : FindRoute
    data class Answer(val id: String) : FindRoute
}

/** [questionText] 读本机存下的问题原话。换个问法只在路由里带编号，原话不当路由解。 */
internal fun findRoute(route: String, questionText: (String) -> String = { "" }, stored: (String) -> Boolean): FindRoute {
    val rest = route.substringAfter(':', "")
    return when {
        route.substringBefore(':') == "reask" -> FindRoute.Box(questionText(rest))
        route.substringBefore(':') == "search" -> FindRoute.Box(rest)
        rest.startsWith("scope-") -> FindRoute.Scoped(rest.removePrefix("scope-"))
        isQuestionId(rest, rest.isNotBlank() && stored(rest)) -> FindRoute.Answer(rest)
        else -> FindRoute.Box(rest)
    }
}

/** 草稿键是 [AskDraftPrefix] 加路由冒号后面那段；换个问法另起一格，不和回答页的旧草稿混。 */
internal fun draftKey(route: String): String =
    AskDraftPrefix + (if (route.substringBefore(':') == "reask") "reask-" else "") + route.substringAfter(':', "")

/** 框里一开始写什么：没发出去的草稿优先。 */
internal fun openingText(draft: String, prefill: String) = draft.ifBlank { prefill }

/** 带范围的旧路由该显示的回答；还有草稿或还没问过时是空串，打开框。 */
internal fun scopedAnswer(ticket: JSONObject, draft: String): String = if (draft.isBlank()) ticket.str("active_id") else ""

/** 存下的范围。读不出来是一个空范围，问不出去，绝不悄悄放宽成全部记录。 */
internal fun ticketScope(ticket: JSONObject): AskScope {
    val ids = ticket.optJSONArray("ids")
    val titles = ticket.optJSONObject("titles")
    return AskScope(List(ids?.length() ?: 0) { ids!!.getString(it) }, ticket.optInt("excluded"),
        titles?.keys()?.asSequence()?.associateWith { titles.getString(it) }.orEmpty())
}

/** 带范围确认列表的一行。[local] 为假时这一页还没下到本机，只有冻结的标题。 */
internal data class ScopeRow(val id: String, val title: String, val local: Boolean)

/** 列出要翻的页：本机内容优先，其次冻结的标题；都没有的只计数。行数加计数总等于发出去的页数。 */
internal fun scopeRows(scope: AskScope, localTitle: (String) -> String?): Pair<List<ScopeRow>, Int> {
    val rows = scope.ids.mapNotNull { id ->
        val local = localTitle(id)
        val title = local ?: scope.titles[id]?.takeIf { it.isNotBlank() }
        title?.let { ScopeRow(id, it, local != null) }
    }
    return rows to scope.ids.size - rows.size
}

/** 可以接着用的票据：打开仍是那一页框、搜索词和页号集合都没变。有草稿的优先，其次最新的。 */
internal fun reusableTicket(tickets: Map<String, JSONObject>, drafts: Map<String, String>, ids: List<String>, prefill: String): String? =
    tickets.filter { (id, ticket) ->
        scopedAnswer(ticket, drafts[id].orEmpty()).isBlank() && ticket.str("prefill") == prefill &&
            ticketScope(ticket).ids.toSet() == ids.toSet()
    }.entries.maxWithOrNull(compareBy({ !drafts[it.key].isNullOrBlank() }, { it.value.str("at") }))?.key

/** 没问出去的带范围问题。清空了或问出去了（草稿随之清掉）就不在其中。 */
internal data class UnsentAsk(val ticket: String, val text: String, val pages: Int)

internal fun unsentAsks(tickets: Map<String, JSONObject>, drafts: Map<String, String>): List<UnsentAsk> =
    drafts.filterValues { it.isNotBlank() }
        // 票据读不出来的不列：点开也问不了，更不能当成问全部记录。
        .mapNotNull { (id, text) -> tickets[id]?.let { UnsentAsk(id, text, ticketScope(it).ids.size) } }
        .sortedByDescending { tickets.getValue(it.ticket).str("at") }

/** 前缀下的全部键值，键去掉前缀。 */
private fun Store.entries(prefix: String): Map<String, String> =
    readableDatabase.rawQuery("SELECT key, value FROM metadata WHERE key LIKE ?", arrayOf("$prefix%")).use { cursor ->
        buildMap { while (cursor.moveToNext()) put(cursor.getString(0).removePrefix(prefix), cursor.getString(1)) }
    }

private fun Store.scopeTickets() = entries("sunset_ask_scope:").mapValues { runCatching { JSONObject(it.value) }.getOrDefault(JSONObject()) }
private fun Store.scopeDrafts() = entries(AskDraftPrefix + "scope-")

internal fun Store.unsentScoped(): List<UnsentAsk> = unsentAsks(scopeTickets(), scopeDrafts())

/** 回答页上留过的草稿挪进框里：返回（框，旧键）的新值；框里另有没发出去的字时两边都不动。 */
internal fun movedDraft(box: String, left: String): Pair<String, String>? =
    if (left.isBlank() || box.isNotBlank()) null else left to ""

internal fun Store.adoptAnswerDraft(id: String) = sunsetTransaction {
    movedDraft(get(AskDraftPrefix), get(AskDraftPrefix + id))?.let { (box, left) ->
        setAll(mapOf(AskDraftPrefix to box, AskDraftPrefix + id to left))
    }
}

/** 存下范围，返回票据号。同一句、同一组页还没问出去时接着用原来那张，草稿跟着回来。 */
internal fun Store.openScope(scope: AskScope, prefill: String): String {
    val tickets = scopeTickets()
    val old = reusableTicket(tickets, scopeDrafts(), scope.ids, prefill)
    val id = old ?: uuid()
    val ticket = old?.let(tickets::get) ?: json("at" to now())
    set("sunset_ask_scope:$id", ticket.put("ids", JSONArray(scope.ids)).put("excluded", scope.excluded)
        .put("prefill", prefill).put("titles", JSONObject(scope.titles)).toString())
    return id
}

internal fun askedState(status: String, grounded: Boolean, unsent: Boolean) = when {
    unsent -> "等待发送"
    status == "succeeded" -> if (grounded) "有回答" else "依据不足"
    status == "failed" || status == "cancelled" -> "没答出来"
    status == "invalidated" -> "引用已失效"
    else -> "等待回答"
}

/** 一次只发一问：连点两下，第二下什么都不做。 */
internal class AskOnce {
    private var busy = false
    fun start(): Boolean = if (busy) false else true.also { busy = true }
    fun finish() { busy = false }
}

internal class FindView(initial: String, selected: Boolean = false) {
    var field by mutableStateOf(TextFieldValue(initial, TextRange(if (selected) 0 else initial.length, initial.length)))
    val text get() = field.text
    val list = LazyListState()
    var displayed by mutableStateOf("" to emptyList<SearchHit>())
    var remote by mutableStateOf("" to emptyList<JSONObject>())
    var includeKnowledge by mutableStateOf(false)
    var needsServer by mutableStateOf(false)
    var problem by mutableStateOf("")
    val once = AskOnce()
}

internal class AnswerView {
    var selectedCite by mutableIntStateOf(0)
    val scroll = ScrollState(0)
    var answer by mutableStateOf(JSONObject())
}

/** 只留还在导航栈上的页面状态：键是（路由，在栈里的深度），[trail] 是栈加当前页。 */
internal fun <T> MutableMap<Pair<String, Int>, T>.keepOnTrail(trail: List<String>) {
    keys.retainAll { (route, depth) -> trail.getOrNull(depth) == route }
}

internal class AskVisits {
    val finds = mutableMapOf<Pair<String, Int>, FindView>()
    val answers = mutableMapOf<Pair<String, Int>, AnswerView>()

    /** 返回要用的留着，弹掉和换掉的页丢掉。草稿另存在本机，不靠这里。 */
    fun keep(trail: List<String>) {
        finds.keepOnTrail(trail)
        answers.keepOnTrail(trail)
    }
}

private val visitsByApp = WeakHashMap<AppState, AskVisits>()
internal val AppState.askVisits: AskVisits get() = visitsByApp.getOrPut(this) { AskVisits() }
