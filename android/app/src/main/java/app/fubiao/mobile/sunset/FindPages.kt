package app.fubiao.mobile.sunset

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.fubiao.mobile.*
import app.fubiao.mobile.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

private val Side = 20.dp
private val LinkFlush = Modifier.offset(x = (-8).dp)

private const val FindHint = "找一页，或问一句"

/** 看起来像搜索框的入口，点一下打开搜索页。 */
@Composable
private fun SearchLookAlike(hint: String, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val shape = RoundedCornerShape(16.dp)
    Row(
        modifier.heightIn(min = 52.dp).clip(shape).tideClick(base = tones.field, action = onClick)
            .padding(horizontal = 14.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Icon(Icons.Outlined.Search, null, Modifier.size(20.dp), tint = tones.teal)
        Say(hint, 15f, color = tones.hint, line = 22f / 15f)
    }
}

/**
 * 路由 `search` 和 `ask…` 都进这里：找一页和问一句是同一页，问过的那一句是回答页。
 */
@Composable
internal fun FindPage(app: AppState, route: String) {
    val rest = route.substringAfter(':', "")
    val parsed = remember(route) {
        findRoute(route, { cached(app.store, "question:$it").str("question") }) { app.store.get("question:$it").isNotBlank() }
    }
    when (parsed) {
        is FindRoute.Answer -> AnswerPage(app, route, parsed.id, null)
        is FindRoute.Box -> FindBoxPage(app, route, null, JSONObject(), parsed.prefill)
        is FindRoute.Scoped -> {
            val ticket = remember(route) { cached(app.store, "sunset_ask_scope:${parsed.ticket}") }
            // 进来时定一次：发出问题后这一页会换成回答，不在原地变样。
            val answered = remember(route) { scopedAnswer(ticket, app.store.get(draftKey(route))) }
            if (answered.isNotBlank()) AnswerPage(app, route, answered, parsed.ticket)
            else FindBoxPage(app, route, parsed.ticket, ticket, ticket.str("prefill"))
        }
    }
}

/**
 * 找一页：打字只搜索，点「问浮标」才生成回答。带着 [ticketId] 时只问那几页。
 */
@Composable
private fun FindBoxPage(app: AppState, route: String, ticketId: String?, ticket: JSONObject, prefill: String) {
    val now = rememberNow()
    val zone = ZoneId.systemDefault()
    val data = app.data
    val focus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current

    val returned = remember(route) { app.returning }
    val draftKey = draftKey(route)
    val writer = remember(app, draftKey) { TalkDraftWriter(app, draftKey) }
    val view = remember(route) {
        val key = route to app.stack.size
        val views = app.askVisits.finds
        // 上次留在框里的字全选着：接着打字就换掉，不会接在后面。带范围的问题照旧接着写。
        fun fresh() = app.store.get(draftKey).let { left ->
            FindView(openingText(left, prefill), selected = ticketId == null && left.isNotBlank())
        }
        if (returned) views.getOrPut(key, ::fresh) else fresh().also { views[key] = it }
    }
    val frozen = remember(ticketId, ticket) { if (ticketId == null) null else ticketScope(ticket) }
    var recent by remember { mutableStateOf(emptyList<String>()) }
    var waitingForRemote by remember { mutableStateOf("") }
    var remoteProblem by remember { mutableStateOf("") }

    val trimmed = view.text.trim()
    // 带着范围时框里写的是问题，不拿去搜。
    val query = if (frozen == null) trimmed else ""
    val messagesByItem by produceState(emptyMap(), data.revision) {
        value = withContext(Dispatchers.IO) { loadMessagesByItem(app.store, data.queue) }
    }
    val serverHits = view.remote.second.takeIf { view.remote.first == query && data.paired && app.online }.orEmpty()
    LaunchedEffect(query, data.revision, messagesByItem, serverHits) {
        val hits = withContext(Dispatchers.Default) {
            val remoteRecords = serverHits.mapNotNull { hit ->
                val id = hit.str("item_id")
                data.record(id)?.takeIf { it.str("deleted_at").isBlank() }?.let { id to it }
            }.toMap()
            val local = localSearch(data.records, messagesByItem, query, now, zone) { coroutineContext.ensureActive() }
            mergeSearchHits(serverHits, local, remoteRecords, now, zone)
        }
        view.displayed = query to hits
    }
    val mergedHits = view.displayed.second.takeIf { view.displayed.first == query }.orEmpty()
    val searching = query.isNotBlank() && (waitingForRemote == query || view.displayed.first != query)
    val remoteError = if (remoteProblem == query && query.isNotBlank()) "服务器搜索暂时连不上，先显示本机结果" else ""
    // 服务端在查。本机已经有结果时只在框里转圈，不占列表的行，免得结果在手指下挪动。
    // 本机查完确实一条没有，才在列表里写一行。
    val asking = query.isNotEmpty() && waitingForRemote == query
    val nothingYet = view.displayed.first == query && mergedHits.isEmpty()
    val spinning = asking && !nothingYet

    LaunchedEffect(Unit) {
        recent = withContext(Dispatchers.IO) { decodeRecentSearches(app.store.get("recent_searches")) }
    }
    val asked by produceState(emptyList<JSONObject>(), data.revision) {
        value = withContext(Dispatchers.IO) { app.store.readPrefix("question:").sortedByDescending { it.str("created_at") }.take(20) }
    }
    // 草稿写入不发数据版本，空框每次露出来时重读。
    val unsent by produceState(emptyList<UnsentAsk>(), data.revision, query.isEmpty(), app.route) {
        value = if (frozen != null) emptyList() else withContext(Dispatchers.IO) { app.store.unsentScoped() }
    }
    val recentWriter = remember(app) { TalkDraftWriter(app, "recent_searches") }
    fun recordRecent(term: String) {
        val next = prependRecentSearch(recent, term)
        if (next != recent) {
            recent = next
            recentWriter.edit(JSONArray(next).toString(), immediately = true)
        }
    }

    fun clearRecent() {
        recent = emptyList()
        recentWriter.edit("[]", immediately = true)
    }

    fun edit(value: TextFieldValue) {
        val changed = value.text != view.text
        view.field = value
        if (changed) {
            view.problem = ""
            // 带范围的草稿马上落盘：返回后「没问出去的」要读得到。
            writer.edit(value.text, immediately = frozen != null)
        }
    }

    fun fill(words: String) = edit(TextFieldValue(words, TextRange(words.length)))

    fun openHit(hit: SearchHit) {
        if (query.isNotEmpty()) recordRecent(query)
        if (hit.itemId.isNotBlank()) {
            // 这句话当搜索用过了，下次进来是空框；返回时它还在。
            if (frozen == null) writer.edit("", immediately = true)
            when {
                hit.paragraphId.isNotBlank() -> app.go("snapshot:${hit.itemId}/${hit.snapshotId}|${hit.paragraphId}")
                hit.messageId.isNotBlank() -> app.go("talk:${hit.itemId}")
                else -> app.go("detail:${hit.itemId}")
            }
        } else {
            app.say(hit.externalRef.ifBlank { "这条来自外部知识库，尚未缓存到本机" }, act = null)
        }
    }

    val dictation = rememberAskDictation()
    BackHandler(dictation.listening) { dictation.cancel() }
    LaunchedEffect(app.route) { if (app.route != route) dictation.cancel() }

    val knowledgeCaps = remember(data.revision) { cached(app.store, "capabilities").objects("knowledge") }
    val canReadKnowledge = data.paired && knowledgeCaps.any { it.optBoolean("readable") }
    val canAsk = trimmed.isNotEmpty() && frozen?.usable != false

    fun ask() {
        val raw = view.text
        if (raw.isBlank()) return
        dictation.cancel()
        if (!data.paired) {
            focusManager.clearFocus()
            view.needsServer = true
            return
        }
        if (frozen?.usable == false) return
        val id = uuid()
        val body = runCatching { scopedQuestion(id, raw.trim(), frozen, view.includeKnowledge && canReadKnowledge, zone.id) }
            .getOrElse { view.problem = it.message.orEmpty(); return }
        if (!view.once.start()) return
        view.problem = ""
        focusManager.clearFocus()
        app.scope.launch {
            val saved = writer.flush(raw) && app.saveQuestion(body, ticketId, draftKey, raw).isSuccess
            // 存好了不解锁：转场里这一页还点得到，第二下不能再存一问。下次进这一页时解锁。
            if (!saved) {
                view.once.finish()
                view.problem = "问题还在，没能保存，请再试一次。"
            } else {
                view.includeKnowledge = false
                // 带范围的那一页用完就换掉，返回直接回到搜索结果。
                if (app.route == route) if (ticketId != null) app.swap("ask:$id") else app.go("ask:$id")
            }
        }
    }

    /** 「翻着这几页回答我」：先把这批结果定下来，照实写清几页，再由用户点「问浮标」。 */
    fun askThese() {
        if (!data.paired) {
            focusManager.clearFocus()
            view.needsServer = true
            return
        }
        val synced = data.alive.filter { it.optLong("version") > 0 }.mapTo(hashSetOf()) { it.str("id") }
        val scope = freezeAskScope(mergedHits, synced)
        if (!scope.usable) {
            view.problem = scope.label
            return
        }
        if (!view.once.start()) return
        val text = trimmed
        recordRecent(text)
        focusManager.clearFocus()
        app.scope.launch {
            app.write { openScope(scope, text) }
                .onSuccess { if (app.route == route) app.go("ask:scope-$it") }
                .onFailure {
                    view.once.finish()
                    view.problem = "这次没能存下搜索范围，请再试一次。"
                }
        }
    }

    LaunchedEffect(Unit) {
        view.once.finish()
        if (!returned) focus.requestFocus()
    }

    LaunchedEffect(query, data.paired, app.online) {
        remoteProblem = ""
        waitingForRemote = ""
        // 返回这一页时刚才的服务端结果还在，不再查一遍。
        if (query.isEmpty() || !data.paired || !app.online || view.remote.first == query) return@LaunchedEffect
        waitingForRemote = query
        try {
            delay(260)
            val hits = app.network.get("/search?q=${Network.encode(query)}&mode=hybrid&archived=all&limit=20").objects("hits")
            if (view.text.trim() == query) view.remote = query to hits
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            if (view.text.trim() == query) remoteProblem = query
        } finally {
            if (waitingForRemote == query) waitingForRemote = ""
        }
    }

    val askPill: LazyListScope.() -> Unit = {
        item("ask-all") {
            TideSoft("问浮标", Modifier.padding(horizontal = Side).padding(bottom = 4.dp), icon = R.drawable.sunset_sparkle, act = ::ask)
        }
    }

    TideScaffold(app, header = {
        Row(Modifier.fillMaxWidth().padding(start = 4.dp, end = 12.dp, top = 6.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically) {
            BackArrow(tint = tones.teal)
            FindField(
                view.field, ::edit, focus, spinning,
                hint = if (frozen == null) FindHint else "想问这几页什么？",
                onSearch = if (frozen != null) null else ({
                    focusManager.clearFocus()
                    if (query.isNotEmpty()) recordRecent(query)
                }),
                listening = dictation.listening,
                onMic = if (dictation.language == null) null else ({
                    when {
                        dictation.listening -> dictation.finish()
                        !dictation.permissionGranted -> dictation.requestPermission()
                        else -> dictation.begin { words -> if (app.route == route) fill(view.text + words) }
                    }
                }),
                onClear = { dictation.cancel(); fill("") },
                modifier = Modifier.weight(1f)
            )
        }
    }, dock = {
        // 要说的话贴着键盘，出现和消失不挪动结果的位置。
        Column(Modifier.fillMaxWidth().padding(horizontal = Side)) {
            val note = Modifier.padding(vertical = 6.dp)
            frozen?.let { Say(it.label, 13.5f, note, color = tones.sub, line = 20f / 13.5f) }
            if (dictation.listening) Say("正在听，再点话筒结束", 13.5f,
                note.semantics { liveRegion = LiveRegionMode.Polite }, color = tones.teal, line = 20f / 13.5f)
            else if (dictation.problem.isNotBlank()) Say(dictation.problem, 13.5f, note, color = tones.rust, line = 20f / 13.5f)
            val problem = view.problem.ifBlank { writer.error }
            if (problem.isNotBlank()) Say(problem, 13.5f, note, color = tones.rust, line = 20f / 13.5f)
            if (view.needsServer && !data.paired) {
                Say("问浮标要先连接服务器，现在只能搜本机记录。", 13.5f, note, color = tones.rust, line = 20f / 13.5f)
                TideLink("连接服务器", LinkFlush, arrow = true) { app.go("scan") }
            }
        }
    }) {
        LazyColumn(
            state = view.list,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(top = 4.dp, bottom = 16.dp)
        ) {
            // 开关在列表顶上，不占框上面的高度；从打第一个字起就在，不会在结果之后插进来。
            val knowledge: LazyListScope.() -> Unit = {
                if (canReadKnowledge && trimmed.isNotEmpty()) item("knowledge") {
                    KnowledgeSwitch(view.includeKnowledge) { view.includeKnowledge = it }
                }
            }
            if (frozen != null) {
                if (canAsk) askPill()
                knowledge()
                item("scope-head") { ListLabel("要翻的这几页") }
                val (rows, missing) = scopeRows(frozen) { id ->
                    data.record(id)?.takeIf { it.str("deleted_at").isBlank() }?.let(::rowTitle)
                }
                items(rows, key = { "scope:${it.id}" }) { row ->
                    val record = data.record(row.id)
                    SearchResultRow(app, SearchHit(row.id, row.id, row.title, "", kind = Kind.from(record?.str("type").orEmpty())),
                        record, "", now, zone) {
                        if (row.local) app.go("detail:${row.id}")
                        else {
                            app.sync()
                            app.say("这一页还没下到这台手机，提问时照样会查它", act = null)
                        }
                    }
                }
                if (missing > 0) item("scope-missing") {
                    Say("有 $missing 页还没下到这台手机，也会一起查", 13.5f,
                        Modifier.padding(horizontal = Side, vertical = 10.dp), color = tones.sub, line = 20f / 13.5f)
                }
            } else if (query.isEmpty()) {
                if (unsent.isNotEmpty()) {
                    item("unsent-head") { ListLabel("没问出去的") }
                    items(unsent, key = { "unsent:${it.ticket}" }) { draft ->
                        AskedRow(draft.text, "只查这 ${draft.pages} 页") { focusManager.clearFocus(); app.go("ask:scope-${draft.ticket}") }
                    }
                }
                if (recent.isNotEmpty()) {
                    item("recent-head") {
                        Row(Modifier.fillMaxWidth().padding(end = Side - 8.dp), verticalAlignment = Alignment.CenterVertically) {
                            ListLabel("最近搜过", Modifier.weight(1f).alignByBaseline())
                            TideLink("清掉", Modifier.alignByBaseline(), color = tones.sub, act = ::clearRecent)
                        }
                    }
                    item("recent") {
                        @OptIn(ExperimentalLayoutApi::class)
                        FlowRow(Modifier.fillMaxWidth().padding(horizontal = Side),
                            horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            recent.forEach { term ->
                                TideSoft(term) {
                                    fill(term)
                                    focusManager.clearFocus()
                                    recordRecent(term)
                                }
                            }
                        }
                    }
                }
                if (asked.isNotEmpty()) {
                    item("asked-head") { ListLabel("问过的") }
                    items(asked, key = { "asked:${it.str("id")}" }) { row ->
                        val qId = row.str("id")
                        val state = askedState(row.str("status"), row.optBoolean("grounded"),
                            data.queue.any { it.target == qId && it.kind == "question" })
                        val whenText = row.str("created_at").takeIf { it.isNotBlank() }?.let { spokenDay(it, now, zone) }.orEmpty()
                        AskedRow(row.str("question"), listOf(whenText, state).filter { it.isNotBlank() }.joinToString("，")) {
                            focusManager.clearFocus()
                            app.go("ask:$qId")
                        }
                    }
                }
                item("search-status-idle") {
                    SearchIdleNote(
                        hasRecords = data.alive.isNotEmpty(),
                        paired = data.paired,
                        online = app.online,
                        onConnect = { app.go("scan") }
                    )
                }
            } else {
                val scopeMessage = when {
                    !data.paired -> "未连接服务器，只搜这台手机里的记录"
                    !app.online -> "现在离线，只显示这台手机里的记录"
                    remoteError.isNotBlank() -> remoteError
                    asking && nothingYet -> "正在向服务器查找…"
                    mergedHits.isNotEmpty() -> "找到 ${mergedHits.size} 条记录"
                    else -> ""
                }
                val empty = mergedHits.isEmpty() && !searching
                // 没有结果时，空状态里自带「问浮标」。
                if (!empty && canAsk) askPill()
                // 这一项一直在：服务端结果回来重排时，列表靠它停在最上面。
                // 没话可说时只占 1 dp，不留空行；高度为 0 的项会被列表跳过去，钉不住。
                item("search-scope") {
                    Box(Modifier.fillMaxWidth().heightIn(min = if (scopeMessage.isBlank()) 1.dp else 36.dp)
                        .padding(horizontal = Side), contentAlignment = Alignment.CenterStart) {
                        if (scopeMessage.isNotBlank()) Say(scopeMessage, 13.5f,
                            color = if (remoteError.isNotBlank()) tones.rust else tones.sub, line = 20f / 13.5f)
                    }
                }
                knowledge()

                if (empty) {
                    item("search-empty") {
                        TideState(R.drawable.fubiao_search, "没找到含“$trimmed”的记录", when {
                            !data.paired -> "未连接服务器，只查了这台手机里的记录。连上服务器后还能按意思找，也能问浮标。"
                            !app.online -> "离线时只能查手机上存好的记录。连上网再试试，或者换个词。"
                            else -> "换个说法再搜，也可以直接拿这句话问浮标，让它翻翻旧记录。"
                        }, Modifier.padding(horizontal = Side).padding(top = 16.dp)) {
                            TidePrimary("问浮标", act = ::ask)
                        }
                    }
                } else {
                    itemsIndexed(mergedHits, key = { _, hit -> hit.key }) { index, hit ->
                        Box(Modifier.animateItem(fadeInSpec = tween(200, delayMillis = AskTiming.Stagger * index.coerceAtMost(5)),
                            placementSpec = tween(200, easing = EaseIO))) {
                            SearchResultRow(app, hit, data.record(hit.itemId), trimmed, now, zone) { openHit(hit) }
                        }
                    }
                    // 一条都还没有时，「翻着这几页」无页可翻，点了也没反应。
                    if (mergedHits.isNotEmpty()) item("search-ask-card") {
                        val synced = data.alive.filter { it.optLong("version") > 0 }.mapTo(hashSetOf()) { it.str("id") }
                        SearchToAskCard(
                            scope = freezeAskScope(mergedHits, synced).label,
                            modifier = Modifier.padding(horizontal = Side).padding(top = 20.dp),
                            onClick = ::askThese
                        )
                    }
                }
            }
        }
    }
}

/** 列表里分段的小字。 */
@Composable
private fun ListLabel(text: String, modifier: Modifier = Modifier) =
    Say(text, 12.5f, modifier.padding(horizontal = Side).padding(top = 14.dp, bottom = 6.dp).semantics { heading() },
        color = tones.sub, line = 18f / 12.5f)

/** 列表摘要的行数倍数：字放大后行数跟着翻倍，看得到的字不变少。 */
@Composable
private fun roomy() = if (LocalDensity.current.fontScale > 1.3f) 2 else 1

/** 问过的、没问出去的：一句话加状态。 */
@Composable
private fun AskedRow(text: String, note: String, onClick: () -> Unit) {
    Column(Modifier.fillMaxWidth().tideClick(action = onClick).heightIn(min = 48.dp).padding(horizontal = Side, vertical = 10.dp)) {
        Words(text, 16f, color = tones.ink, medium = true, lines = 2 * roomy(), line = 23f / 16f)
        Say(note, 12.5f, Modifier.padding(top = 2.dp), color = tones.sub, line = 18f / 12.5f)
    }
}

@Composable
private fun KnowledgeSwitch(checked: Boolean, change: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().toggleable(value = checked, role = Role.Switch, onValueChange = change)
            .heightIn(min = 48.dp).padding(horizontal = Side),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Say("问的时候也查知识库", 15f, Modifier.weight(1f), line = 22f / 15f)
        TideSwitchTrack(checked)
    }
}

/** 一行的框：放大镜或进度、文字、清空、话筒。 */
@Composable
private fun FindField(
    value: TextFieldValue, onChange: (TextFieldValue) -> Unit, focus: FocusRequester, busy: Boolean, hint: String,
    onSearch: (() -> Unit)?, listening: Boolean, onMic: (() -> Unit)?, onClear: () -> Unit, modifier: Modifier
) {
    val focusManager = LocalFocusManager.current
    BasicTextField(
        value = value,
        onValueChange = onChange,
        modifier = modifier.focusRequester(focus).semantics { contentDescription = hint },
        singleLine = true,
        textStyle = sayStyle(16.5f, tones.ink, line = 1.4f),
        cursorBrush = SolidColor(tones.teal),
        keyboardOptions = KeyboardOptions(imeAction = if (onSearch != null) ImeAction.Search else ImeAction.Done),
        keyboardActions = KeyboardActions(onSearch = { onSearch?.invoke() }, onDone = { focusManager.clearFocus() }),
        decorationBox = { inner ->
            Row(
                Modifier.fillMaxWidth().heightIn(min = 52.dp)
                    .clip(RoundedCornerShape(16.dp))
                    .background(tones.field)
                    .padding(start = 14.dp, end = 2.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                SearchMark(busy)
                Box(Modifier.weight(1f).padding(start = 8.dp, top = 8.dp, bottom = 8.dp, end = 4.dp)) {
                    if (value.text.isEmpty()) Say(hint, 15f, color = tones.hint, lines = 1, line = 22f / 15f)
                    inner()
                }
                if (value.text.isNotEmpty()) IconAct(Icons.Outlined.Close, "清空", tint = tones.sub, act = onClear)
                if (onMic != null) IconAct(painterResource(R.drawable.sunset_mic), if (listening) "结束听写" else "听写",
                    Modifier.clip(CircleShape).background(if (listening) tones.mint else Color.Transparent),
                    tint = tones.teal, act = onMic)
                if (value.text.isEmpty() && onMic == null) Spacer(Modifier.width(12.dp))
            }
        }
    )
}

/**
 * 搜索框开头的放大镜；服务端在查时换成一样大的进度圈，系统关了动画就画一段不动的弧。
 * 节点一直在，只在查的时候带上说明，读屏在内容变化时念一句。
 */
@Composable
private fun SearchMark(busy: Boolean) {
    val tint = tones.teal
    val still by produceState(true) { value = motionOff() }
    Box(Modifier.size(20.dp).semantics(mergeDescendants = true) {
        liveRegion = LiveRegionMode.Polite
        if (busy) contentDescription = "正在向服务器查找"
    }, contentAlignment = Alignment.Center) {
        // 进度圈自带的百分比读出来没有意义。
        val quiet = Modifier.size(20.dp).clearAndSetSemantics {}
        when {
            !busy -> Icon(Icons.Outlined.Search, null, Modifier.size(20.dp), tint = tint)
            still -> CircularProgressIndicator(progress = { .72f }, modifier = quiet, color = tint,
                strokeWidth = 2.dp, trackColor = tint.copy(alpha = .22f))
            else -> CircularProgressIndicator(quiet, color = tint, strokeWidth = 2.dp)
        }
    }
}

@Composable
private fun SearchIdleNote(hasRecords: Boolean, paired: Boolean, online: Boolean, onConnect: () -> Unit) {
    val page = Modifier.fillMaxWidth().padding(horizontal = Side).padding(top = 24.dp)
    when {
        !hasRecords -> TideState(R.drawable.fubiao_search, "先收几页，再来这里找", "收下的链接、想法和待办，都能在这里搜到。", page)
        !paired -> Column(page, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Say("现在只搜这台手机里的记录", 15f, strong = true, line = 22f / 15f)
            Say("标题、正文和备注都能马上找到。连接服务器后，还能按意思搜，也能问浮标。", 13.5f, color = tones.sub, line = 20f / 13.5f)
            TideLink("连接服务器", LinkFlush, arrow = true, act = onConnect)
        }
        !online -> Say("现在离线，可以先搜这台手机里存好的记录。", 13.5f, page, color = tones.sub, line = 20f / 13.5f)
    }
}

/** 搜索结果复用浮标列表行 [HomeRecordRow]，保留关键词高亮、摘要、大字翻倍行数与待办建议时间文案。 */
@Composable
private fun SearchResultRow(
    app: AppState,
    hit: SearchHit,
    record: JSONObject?,
    query: String,
    now: Instant,
    zone: ZoneId,
    onClick: () -> Unit,
) {
    val rowModel = remember(hit, record, now.epochSecond / 60L) {
        val meta = if (hit.meta.text.isNotBlank()) hit.meta else RowNote(hit.subtitle)
        val nonAudioAtts = record?.objects("attachments").orEmpty().filter { it.str("kind") != "audio" }
        val imageAtts = nonAudioAtts.filter { it.str("kind") == "image" }
        val fileAtts = nonAudioAtts.filter { it.str("kind") == "file" }
        val thumbId = imageAtts.firstOrNull()?.str("id").orEmpty()
        val firstFile = fileAtts.firstOrNull()?.str("filename")?.trim().orEmpty()
            .ifBlank { if (fileAtts.isNotEmpty()) "附件" else "" }
        val voiceDur = record?.optLong("voice_duration") ?: 0L
        val voiceLabel = if (record?.str("audio_id").orEmpty().isNotBlank() && voiceDur > 0L) formatVoiceDuration(voiceDur) else ""
        val taskState: TaskVisualState? = if (hit.kind == Kind.task) {
            when {
                hit.done -> TaskVisualState.Done
                record?.str("reminder_state") == "cancelled" -> TaskVisualState.Cancelled
                record?.str("reminder_state") == "proposed" -> TaskVisualState.Proposed
                record?.str("reminder_state") == "scheduled" -> {
                    val at = instantOf(record.str("remind_at"))
                    if (at != null && !at.isAfter(now)) TaskVisualState.Overdue else TaskVisualState.Scheduled
                }
                else -> TaskVisualState.Undated
            }
        } else null
        val a11y = rowAccessibilityText(
            kind = hit.kind,
            title = hit.title,
            note = meta.text,
            done = hit.done,
            excerpt = hit.excerpt,
            category = hit.category,
            judgements = hit.judgements,
        )
        ListRowModel(
            id = hit.itemId,
            kind = hit.kind,
            title = hit.title,
            excerpt = hit.excerpt,
            meta = meta,
            category = hit.category,
            judgements = hit.judgements,
            judgementSummary = articleJudgementSummary(hit.judgements),
            done = hit.done,
            canComplete = false,
            canReopen = false,
            accessibility = a11y,
            taskState = taskState,
            voiceDurationLabel = voiceLabel,
            thumbAttachmentId = thumbId,
            imageCount = imageAtts.size,
            firstFileName = firstFile,
            fileCount = fileAtts.size,
        )
    }
    val shortTime = remember(record, now.epochSecond / 60L) {
        record?.let { homeRowShortTime(it, now, zone) }.orEmpty()
    }
    val mult = roomy()
    HomeRecordRow(
        row = rowModel,
        record = record,
        app = app,
        shortTime = shortTime,
        showDivider = true,
        highlightQuery = query,
        lineMultiplier = mult,
        excerptMaxLines = (if (hit.kind == Kind.note) 2 else 1) * mult,
        onOpen = onClick,
        // 还没到这台手机的结果没有可做的事。
        onMore = record?.let { found -> { anchor -> app.rowMenu = RowMenuTarget(found.str("id"), anchor) } },
    )
}

@Composable
private fun SearchToAskCard(scope: String, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val c = tones
    Column(
        modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).tideClick(base = c.mint, action = onClick).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(painterResource(R.drawable.sunset_sparkle), null, Modifier.size(18.dp), tint = c.teal)
            SectionTitle("向我的记录提问")
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f)) {
                Say("翻着这几页回答我", 15f, strong = true, line = 22f / 15f)
                Say(scope, 13.5f, color = c.sub, line = 20f / 13.5f)
            }
            Box(Modifier.size(40.dp).background(c.fill, CircleShape), contentAlignment = Alignment.Center) {
                Icon(painterResource(R.drawable.fubiao_up), null, Modifier.size(20.dp), tint = c.onFill)
            }
        }
    }
}

/**
 * 回答页：问题、答案、缺什么、出处和记成待办。底下只有一个框，再问一句或找一页。
 * 每一问彼此独立，不做接着聊。[scopeTicket] 是旧路由带着的范围。
 */
@Composable
private fun AnswerPage(app: AppState, route: String, id: String, scopeTicket: String?) {
    val now = rememberNow()
    val zone = ZoneId.systemDefault()
    val data = app.data

    val returned = remember(route) { app.returning }
    val view = remember(route) {
        val key = route to app.stack.size
        val views = app.askVisits.answers
        if (returned) views.getOrPut(key) { AnswerView() } else AnswerView().also { views[key] = it }
    }
    var createdTodoId by rememberSaveable(id) { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    var savingTodo by remember { mutableStateOf(false) }
    var loaded by remember(id) { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    val player = rememberRecordingPlayer(app.recorder.recording)

    // 以前在这一页写到一半的话挪进框里，不丢。
    LaunchedEffect(id) { withContext(Dispatchers.IO) { sunsetStorageResult { app.store.adoptAnswerDraft(id) } } }
    LaunchedEffect(data.revision, id) {
        view.answer = withContext(Dispatchers.IO) { cached(app.store, "question:$id") }
        loaded = true
    }
    val current = view.answer
    val status = current.str("status")
    val inProgress = status in listOf("", "queued", "running")

    // 等待回答时在前台轻量轮询，拿到结果后写回本机缓存，无需等下一轮定期同步。
    LaunchedEffect(id, status, data.paired, app.online) {
        if (!inProgress || !data.paired || !app.online) return@LaunchedEffect
        var attempts = 0
        while (attempts < 45) {
            delay(if (attempts == 0) 900L else 1800L)
            attempts++
            if (app.data.pendingOf(id).any { it.kind == "question" }) continue
            val fetched = try {
                app.network.get("/questions/$id")
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
            if (fetched != null && fetched.str("id").isNotBlank()) {
                withContext(Dispatchers.IO) {
                    app.store.sunsetTransaction {
                        val saved = cached(app.store, "question:$id")
                        if (saved.str("status") in setOf("queued", "running")) {
                            app.store.set("question:$id", fetched.toString())
                        }
                    }
                }
                if (fetched.str("status") !in listOf("", "queued", "running")) break
            }
        }
    }

    fun retryQuestion() {
        if (!data.paired || sending) return
        sending = true
        error = ""
        app.scope.launch {
            app.retrySavedQuestion(id).onFailure { error = "没能存下重试，请再试一次。" }
            sending = false
        }
    }

    /** 换个问法：带着原话回到框里；原来只问那几页的，范围跟着走。 */
    fun rephrase() {
        val words = current.str("question")
        val asked = scopeTicket ?: app.store.get("sunset_ask_scope_of:$id")
        if (asked.isBlank()) {
            app.go("reask:$id")
            return
        }
        val narrowed = ticketScope(cached(app.store, "sunset_ask_scope:$asked"))
        app.scope.launch {
            app.write { openScope(narrowed, words) }
                .onSuccess { if (app.route == route) app.go("ask:scope-$it") }
                .onFailure { error = "这次没能存下搜索范围，请再试一次。" }
        }
    }

    fun createGapTodo(qText: String, gap: String) {
        if (savingTodo) return
        if (createdTodoId.isNotBlank()) {
            app.go("detail:$createdTodoId")
            return
        }
        val title = gapTodoTitle(qText)
        val record = Capture.record(text = title, suppliedTitle = title, audioId = "", think = false,
            chosen = Kind.task).apply { if (gap.isNotBlank()) put("note", gap) }
        savingTodo = true
        app.scope.launch {
            when (val saved = app.capture(record)) {
                is SunsetCaptureResult.Created -> {
                    createdTodoId = saved.id
                    app.say("待办已存本机，还没定时间", act = saved.undo?.let { token ->
                        { app.scope.launch {
                            app.undoCapture(token).onSuccess {
                                createdTodoId = ""
                                app.say("已撤销待办")
                            }.onFailure { app.warn("没能撤销，请再试一次。") }
                        } }
                    })
                }
                is SunsetCaptureResult.Merged -> error = "没有新建待办，请再试一次。"
                is SunsetCaptureResult.Failed -> error = saved.reason
            }
            savingTodo = false
        }
    }

    TidePage(app, "问浮标", app::back, dock = {
        SearchLookAlike("再问一句，或找一页", Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp)) { app.go("ask") }
    }) {
        Column(
            Modifier.fillMaxSize()
                .verticalScroll(view.scroll)
                .padding(horizontal = Side)
                .padding(top = 4.dp, bottom = 16.dp)
        ) {
            if (error.isNotBlank()) Say(error, 13.5f, color = tones.rust, line = 20f / 13.5f)
            if (current.str("id") == id) {
                AskResult(
                    app = app,
                    question = current,
                    now = now,
                    zone = zone,
                    selectedCite = view.selectedCite,
                    onSelectCite = { n -> view.selectedCite = if (view.selectedCite == n) 0 else n },
                    player = player,
                    createdTodoId = createdTodoId,
                    onCreateTodo = { createGapTodo(current.str("question"), current.str("gap")) },
                    onRephrase = ::rephrase,
                    onRetry = ::retryQuestion
                )
            } else if (loaded) {
                Say("这条问题在本机找不到了。", 16.5f)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ColumnScope.AskResult(
    app: AppState,
    question: JSONObject,
    now: Instant,
    zone: ZoneId,
    selectedCite: Int,
    onSelectCite: (Int) -> Unit,
    player: RecordingPlayer,
    createdTodoId: String,
    onCreateTodo: () -> Unit,
    onRephrase: () -> Unit,
    onRetry: () -> Unit
) {
    val id = question.str("id")
    val qText = question.str("question").ifBlank { "问浮标" }
    val status = question.str("status")
    val grounded = question.optBoolean("grounded", false)
    val answer = question.str("answer").trim()
    val gap = question.str("gap").trim()
    val citations = remember(question) { question.objects("citations") }
    val points = remember(question) { question.objects("points") }
    val inferences = remember(points) { points.filter { it.str("kind") == "inference" && it.str("text").isNotBlank() } }
    val scopeLine = remember(question) { askScopeLine(question) }
    // 问题还在本机待发队列里时，服务器并没有收到。
    val unsent = remember(app.data.revision, id) { app.data.queue.any { it.target == id && it.kind == "question" } }
    val pendingError = remember(app.data.revision, id) {
        app.data.queue.firstOrNull { it.target == id && it.error.isNotBlank() }?.error.orEmpty()
    }

    // 超过两行降一档。
    var long by remember(qText) { mutableStateOf(false) }
    Words(qText, if (long) 21f else 24f, Modifier.semantics { heading() }, color = tones.ink, medium = true,
        line = if (long) 31f / 21f else 34f / 24f, onLayout = { if (it.lineCount > 2) long = true })

    val statusText = when (status) {
        "", "queued", "running" -> when {
            !app.data.paired -> "问题已存本机，连接服务器后会自动回答"
            unsent -> "问题已存本机，等待发送"
            !app.online -> "现在离线，连上网后再取回答"
            else -> "正在翻以前的记录"
        }
        "succeeded" -> scopeLine
        "invalidated" -> "引用的记录有变动，旧答案已失效"
        "failed", "cancelled" -> "这次没能答出来"
        else -> scopeLine
    }
    if (statusText.isNotBlank()) {
        Say(
            statusText,
            13.5f,
            Modifier.padding(top = 12.dp),
            color = if (status in listOf("failed", "cancelled", "invalidated")) tones.rust else tones.sub,
            line = 20f / 13.5f
        )
    }

    if (pendingError.isNotBlank()) {
        Say(pendingError, 13.5f, Modifier.padding(top = 12.dp), color = tones.rust, line = 20f / 13.5f)
        TideLink("查看待传内容", LinkFlush, arrow = true) { app.go("pending") }
    }

    val body = Modifier.padding(top = 20.dp)
    when (status) {
        "", "queued", "running" -> {
            if (app.data.paired && app.online && !unsent) {
                LinearProgressIndicator(
                    modifier = Modifier.fillMaxWidth().padding(top = 24.dp).height(2.dp).clip(RoundedCornerShape(1.dp)),
                    color = tones.teal,
                    trackColor = tones.field
                )
                Say("不用一直等着，回答好了回来还在。", 13.5f, Modifier.padding(top = 14.dp), color = tones.sub, line = 20f / 13.5f)
            } else if (!app.data.paired) {
                TidePrimary("连接服务器", Modifier.fillMaxWidth().padding(top = 22.dp)) { app.go("scan") }
            }
        }

        "failed", "cancelled" -> {
            val detail = question.optJSONObject("error")?.str("message").orEmpty()
                .ifBlank { "服务器暂时没返回结果，可以再试一次。" }
            Say(detail, 16.5f, body, color = tones.body, line = 28f / 16.5f)
            TidePair("换个问法", if (app.data.paired) "再试一次" else "连接服务器", onRephrase,
                { if (app.data.paired) onRetry() else app.go("scan") }, Modifier.padding(top = 22.dp))
        }

        "invalidated" -> {
            Say("之前参考的记录已经删掉或变了，旧答案已清空。可以重新问一次。", 16.5f, body, color = tones.body, line = 28f / 16.5f)
            TidePair("换个问法", if (app.data.paired) "重新问一次" else "连接服务器", onRephrase,
                { if (app.data.paired) onRetry() else app.go("scan") }, Modifier.padding(top = 22.dp))
        }

        "succeeded" -> {
            val refersToClearedBody = citations.any { cite ->
                cite.str("field") in setOf("body", "transcript") &&
                    app.record(cite.str("item_id"))?.let { it.has("body_text") && recordWords(it).isBlank() } == true
            }
            if (refersToClearedBody) {
                Say("回答引用了已清空的正文。", 16.5f, body, color = tones.body)
                TideLink("换个问法", LinkFlush, act = onRephrase)
            } else if (grounded && citations.isNotEmpty()) {
                AskGroundedBody(
                    app = app,
                    questionId = id,
                    answer = answer,
                    citations = citations,
                    inferences = inferences,
                    now = now,
                    zone = zone,
                    selectedCite = selectedCite,
                    onSelectCite = onSelectCite,
                    player = player
                )
            } else {
                // 答不上来就明说，展示查到的和还缺的，用户点按钮才记成待办。
                Say("记录里答不上来", 20f, Modifier.padding(top = 24.dp).semantics { heading() }, strong = true, line = 1.5f)
                if (citations.isNotEmpty()) {
                    SectionTitle("查到的", Modifier.padding(top = 20.dp))
                    if (answer.isNotBlank()) {
                        AnswerText(answer, citations, selectedCite, onSelectCite, Modifier.padding(top = 6.dp))
                    }
                    CitationCard(app, citations, selectedCite, now, zone, player)
                }
                SectionTitle("还缺的", Modifier.padding(top = 24.dp))
                Say(gap.ifBlank { "现有记录里没有足够的依据。" }, 16.5f,
                    Modifier.padding(top = 6.dp), color = tones.body, line = 28f / 16.5f)
                val todoTitle = gapTodoTitle(qText)
                if (createdTodoId.isBlank() && todoTitle.length > 15)
                    Words(todoTitle, modifier = Modifier.padding(top = 12.dp), color = tones.ink)
                TidePrimary(when {
                    createdTodoId.isNotBlank() -> "看看这条待办"
                    todoTitle.length <= 15 -> "记成待办：${todoTitle.removePrefix("确认：")}"
                    else -> "记成待办"
                }, Modifier.fillMaxWidth().padding(top = 28.dp), act = onCreateTodo)
                TideLink("换个问法", Modifier.align(Alignment.CenterHorizontally), act = onRephrase)
                if (citations.isNotEmpty()) CitationStrip(citations, selectedCite, onSelectCite, Modifier.padding(top = 12.dp))
                if (!app.data.paired) ConnectHint(app)
            }
        }
    }
}

@Composable
private fun ConnectHint(app: AppState) {
    Say("还没连接服务器，连上后可继续问浮标", 13.5f, Modifier.padding(top = 20.dp), color = tones.sub, line = 20f / 13.5f)
    TideLink("连接服务器", LinkFlush, arrow = true) { app.go("scan") }
}

@Composable
private fun AskGroundedBody(
    app: AppState,
    questionId: String,
    answer: String,
    citations: List<JSONObject>,
    inferences: List<JSONObject>,
    now: Instant,
    zone: ZoneId,
    selectedCite: Int,
    onSelectCite: (Int) -> Unit,
    player: RecordingPlayer
) {
    if (answer.isNotBlank()) {
        val (main, rest) = answerLead(answer)
        AnswerText(main, citations, selectedCite, onSelectCite, Modifier.padding(top = 20.dp), lead = true)
        if (rest.isNotBlank()) AnswerText(rest, citations, selectedCite, onSelectCite, Modifier.padding(top = 4.dp))
    }
    CitationCard(app, citations, selectedCite, now, zone, player)
    if (inferences.isNotEmpty()) {
        SectionTitle("以下是浮标的推测", Modifier.padding(top = 24.dp))
        inferences.forEach { point ->
            Say(point.str("text"), 16.5f, Modifier.padding(top = 6.dp), color = tones.body, line = 28f / 16.5f)
        }
    }
    CitationStrip(citations, selectedCite, onSelectCite, Modifier.padding(top = 12.dp))
    if (!app.data.paired) ConnectHint(app)
    else if (citations.isNotEmpty()) TideSoft("放进知识库", Modifier.padding(top = 16.dp)) { app.go("memory:$questionId/question") }
}

@Composable
private fun AnswerText(answer: String, citations: List<JSONObject>, selected: Int, toggle: (Int) -> Unit,
                       modifier: Modifier = Modifier, lead: Boolean = false) {
    val refs = citations.mapIndexed { index, ref -> citationNumber(index, ref) to ref }.toMap()
    val styled = buildAnnotatedString {
        parseAnswerSegments(answer).forEach { segment ->
            when (segment) {
                is AnswerSegment.Text -> append(segment.value)
                is AnswerSegment.Cite -> if (segment.number in refs) {
                    append(" ")
                    appendInlineContent("cite:${segment.number}", "[${segment.number}]")
                }
            }
        }
    }
    val badges = refs.entries.associate { (n, ref) ->
        "cite:$n" to InlineTextContent(Placeholder(22.sp, 22.sp, PlaceholderVerticalAlign.TextCenter)) {
            CitationBadge(n, ref, n == selected, Modifier.fillMaxSize()) { toggle(n) }
        }
    }
    val style = sayStyle(if (lead) 18f else 16.5f, if (lead) tones.ink else tones.body, line = if (lead) 30f / 18f else 28f / 16.5f)
    Text(styled, modifier.fillMaxWidth(), style = if (lead) style.copy(fontWeight = FontWeight.SemiBold) else style,
        inlineContent = badges)
}

private fun citationNumber(index: Int, ref: JSONObject) = ref.optInt("n").takeIf { it > 0 } ?: index + 1

@Composable
private fun CitationBadge(n: Int, ref: JSONObject, selected: Boolean, modifier: Modifier, click: () -> Unit) {
    Box(modifier.clip(CircleShape).tideClick(action = click).semantics {
        contentDescription = "出处 $n，${ref.str("title").ifBlank { "查看原话" }}"
        stateDescription = if (selected) "已展开" else "未展开"
    }, contentAlignment = Alignment.Center) {
        // 圆按 sp 算，字放大时跟着长，数字不出圈。
        Box(Modifier.size(with(LocalDensity.current) { 22.sp.toDp() }).clip(CircleShape).background(if (selected) tones.fill else tones.mint),
            contentAlignment = Alignment.Center) {
            Say(n.toString(), 13f, color = if (selected) tones.onFill else tones.teal, strong = true, lines = 1,
                line = 18f / 13f)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CitationStrip(
    citations: List<JSONObject>,
    selectedCite: Int,
    onSelect: (Int) -> Unit,
    modifier: Modifier = Modifier
) {
    FlowRow(
        modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
        itemVerticalAlignment = Alignment.CenterVertically
    ) {
        Say("出处", 12.5f, Modifier.padding(end = 6.dp), color = tones.sub)
        citations.forEachIndexed { index, ref ->
            val n = citationNumber(index, ref)
            CitationBadge(n, ref, n == selectedCite, Modifier.size(48.dp)) { onSelect(n) }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CitationCard(
    app: AppState,
    citations: List<JSONObject>,
    selectedCite: Int,
    now: Instant,
    zone: ZoneId,
    player: RecordingPlayer
) {
    val active = remember(citations, selectedCite) {
        if (selectedCite <= 0) null
        else citations.withIndex().firstOrNull { (i, ref) -> citationNumber(i, ref) == selectedCite }?.value
    }
    var last by remember(citations) { mutableStateOf(active) }
    SideEffect { if (active != null) last = active }
    val rise = with(LocalDensity.current) { 14.dp.roundToPx() }
    AnimatedVisibility(visible = active != null,
        enter = fadeIn(tween(AskTiming.CitationFade, delayMillis = AskTiming.CitationStart)) +
            slideInVertically(tween(AskTiming.CitationDuration, delayMillis = AskTiming.CitationStart, easing = EaseIO)) { -rise } +
            expandVertically(tween(AskTiming.CitationDuration, delayMillis = AskTiming.CitationStart, easing = EaseIO), expandFrom = Alignment.Top),
        exit = fadeOut(tween(120)) + shrinkVertically(tween(200, easing = EaseIO), shrinkTowards = Alignment.Top)) {
        val ref = active ?: last ?: return@AnimatedVisibility
        val itemId = ref.str("item_id")
        val record = remember(app.data.revision, itemId) { if (itemId.isBlank()) null else app.record(itemId) }
        val quote = ref.str("quote").trim()
        val route = citationRoute(ref)
        val audioId = record?.str("audio_id").orEmpty()
        val timeNote = record?.let { rec ->
            val day = spokenDay(rec.captureTime(), now, zone)
            val hhmm = displayTime(rec.captureTime(), pattern = "HH:mm")
            val verb = if (audioId.isNotBlank()) "说的" else "记的"
            listOf(day, hhmm).filter { it.isNotBlank() }.joinToString(" ") + " $verb"
        } ?: ref.str("title").ifBlank { ref.str("external_ref") }

        TintCard(Tint.Mint, Modifier.padding(top = 16.dp)) {
            if (quote.isNotBlank()) {
                if (ref.str("field") == "analysis") {
                    Say("提炼", 12.5f, color = tones.sub)
                    Say(quote, 16.5f, line = 28f / 16.5f)
                } else Words(if (quote.startsWith("“")) quote else "“$quote”")
            }
            if (ref.str("title").isNotBlank() && record != null && !repeats(ref.str("title"), quote)) {
                Say(ref.str("title"), 13.5f, color = tones.sub, lines = 1, line = 20f / 13.5f)
            }
            FlowRow(Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                itemVerticalAlignment = Alignment.CenterVertically) {
                Say(timeNote, 12.5f, color = tones.sub, line = 18f / 12.5f)
                if (record != null && audioId.isNotBlank()) {
                    CompactVoicePlayer(app, record, player, caption = "听原话")
                }
                if (route != null) {
                    TideLink(if (ref.str("paragraph_id").isNotBlank()) "看这一段" else "打开这页", arrow = true) { app.go(route) }
                }
            }
        }
    }
}
