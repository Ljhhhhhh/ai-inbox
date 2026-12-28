import SwiftUI

/// 查找与索问的入口：本机结果先出，连得上服务器时再补联网结果；归档的也找得回来。
struct SearchPage: View {
    let model: HomeModel
    var sync: SyncModel?
    var player: AudioPlayer?
    let open: (HomeRoute) -> Void
    var more: (UUID, CGRect?) -> Void = { _, _ in }
    @State private var query = ""
    @State private var searching = false
    @State private var session = SearchSession()
    @State private var recent: [String] = []
    @State private var asked: [AskedQuestion] = []
    @State private var drafts: [AskDrafts.Draft] = []
    @State private var scopeProblem: String?
    @State private var narrowing = false

    private var gate: ServerGate { ServerGate.of(sync?.status) }

    private struct Key: Equatable {
        var query: String
        var reads: Int
        var gate: ServerGate
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if session.query.isEmpty { idle } else { results }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("search.scroll")
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("查找")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "找一页，或者问点什么")
        .onSubmit(of: .search) { remember() }
        .modifier(KeepBackWhileSearching())
        .pageToast(model)
        .task(id: Key(query: query, reads: model.reads, gate: gate)) { await run() }
        .onChange(of: query) { scopeProblem = nil }
        // 从提问页和回答页回来，历史和草稿要跟上。
        .onAppear { Task { await reloadIdle() } }
        .task {
            // 推入动画走完再抢焦点，键盘才弹得出来。
            guard query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(350))
            searching = true
        }
    }

    // MARK: 查

    /// 换了词这个任务就取消，旧词的回应进不来。
    private func run() async {
        session.start(query)
        let text = session.query
        guard !text.isEmpty else {
            await reloadIdle()
            return
        }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let local = await SearchPage.localHits(text, in: model)
        guard !Task.isCancelled else { return }
        session.takeLocal(local, for: text)
        guard gate.canSearchOnline, let assistant = sync?.assistant else { return }
        // 停笔一会再发，打字途中的半个词不送出去。
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        session.searching(for: text)
        let remote = try? await assistant.searchOnline(text)
        guard !Task.isCancelled else { return }
        session.takeRemote(remote, for: text)
    }

    static func localHits(_ text: String, in model: HomeModel) async -> [SearchHit] {
        if let records = model.records, let hits = try? await records.search(text) { return hits }
        // 被下一次输入取消的查找到此为止：下面是在主线程上扫全部记录，一万条时打字会卡住。
        guard !Task.isCancelled else { return [] }
        return HomeList.search(model.items + model.archived, query: text, dates: model.dates)
            .map { SearchHit(itemID: $0.id, title: $0.title, field: "title", snippet: "") }
    }

    private func reloadIdle() async {
        recent = (try? await model.records?.recentSearches()) ?? []
        asked = (try? await sync?.assistant?.questions()) ?? []
        let kept = AskDrafts(defaults: model.local)
        drafts = [kept.load(scoped: false), kept.load(scoped: true)].compactMap { $0 }
    }

    private func remember() {
        let text = SearchSession.trimmed(query)
        guard !text.isEmpty, let records = model.records else { return }
        Task { try? await records.addRecentSearch(text) }
    }

    // MARK: 还没输入

    @ViewBuilder private var idle: some View {
        VStack(alignment: .leading, spacing: 22) {
            if model.items.isEmpty && model.archived.isEmpty {
                TideState(glyph: .search, title: "先收几页，再来这里找", detail: "记下的内容都能按字找回来，归档的也在。")
            }
            if !recent.isEmpty {
                section("最近找过", action: ("清掉", {
                    Task {
                        try? await model.records?.clearRecentSearches()
                        await reloadIdle()
                    }
                })) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(recent, id: \.self) { word in
                                Button { query = word } label: {
                                    Text(word).tideFont(14).foregroundStyle(Tide.ink).lineLimit(1)
                                        .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 44)
                                }
                                .buttonStyle(TidePressStyle(base: Tide.field))
                                .accessibilityIdentifier("search.recent")
                            }
                        }
                    }
                }
            }
            ForEach(drafts, id: \.id) { draft in
                TideGroup {
                    TideRow(title: draft.text, action: { open(.ask(draft.scope, prefill: draft.text)) }) {
                        Text("没问出去").tideFont(13)
                    }
                }
                .accessibilityIdentifier("search.draft")
            }
            askCard(prefill: "", narrow: false)
            if !asked.isEmpty {
                section("问过的") {
                    TideGroup {
                        ForEach(Array(asked.prefix(20).enumerated()), id: \.element.id) { index, question in
                            TideRow(title: question.question, divider: index > 0, action: { open(.answer(question.id)) }) {
                                Text(AskText.historyState(question)).tideFont(13)
                            }
                            .accessibilityIdentifier("search.question")
                        }
                    }
                }
            }
        }
        .padding(Tide.pageMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 结果

    @ViewBuilder private var results: some View {
        let hits = session.hits
        if session.local == nil && hits.isEmpty {
            Text("正在找…").tideFont(13).foregroundStyle(Tide.sub)
                .padding(.horizontal, Tide.pageMargin).padding(.vertical, 8)
        } else {
            Text(session.status(gate)).tideFont(13).foregroundStyle(Tide.sub)
                .padding(.horizontal, Tide.pageMargin)
                .padding(.vertical, 8)
                .accessibilityIdentifier("search.status")
            if hits.isEmpty {
                let empty = AskText.searchEmpty(session.query, gate: gate, online: session.online)
                TideState(glyph: .search, title: empty.title, detail: empty.detail)
                    .padding(Tide.pageMargin)
            }
            ForEach(hits, id: \.itemID) { hit in
                let line = row(hit)
                SearchMenuRow(
                    row: line,
                    divider: hit.itemID != hits.last?.itemID,
                    player: player,
                    hasLocalItem: model.item(hit.itemID) != nil,
                    onPlay: { Task { await player?.play(itemID: line.id, in: model) } },
                    onComplete: { Task { await model.complete(line.id) } },
                    onMore: { anchor in more(line.id, anchor) },
                    onOpen: { show(hit) }
                )
            }
            askCard(prefill: session.query, narrow: !hits.isEmpty)
                .padding(Tide.pageMargin)
        }
    }

    private func row(_ hit: SearchHit) -> HomeRow {
        let item = model.item(hit.itemID)
        var row = item.map { HomeList.row($0, dates: model.dates) }
            ?? HomeRow(id: hit.itemID, kind: .note, title: hit.title.isEmpty ? "没有标题的一页" : hit.title, excerpt: "",
                       time: hit.capturedAt.map(model.dates.short) ?? "", done: false, due: false, isTodo: false, note: "")
        if let found = AskText.snippet(hit) { row.excerpt = found }
        if item?.archived ?? hit.archived { row.excerpt = row.excerpt.isEmpty ? "已归档" : "已归档 · " + row.excerpt }
        return row
    }

    private func show(_ hit: SearchHit) {
        remember()
        guard model.item(hit.itemID) != nil else {
            model.announce("这条记录还没到这台手机，同步后再打开")
            Task { await sync?.syncQuietly() }
            return
        }
        open(HomeRoute(item: hit.itemID, target: .of(paragraphID: hit.paragraphID, messageID: hit.messageID)))
    }

    // MARK: 问

    private func askCard(prefill: String, narrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("向我的记录提问").tideFont(16, .semibold).foregroundStyle(Tide.ink)
                .accessibilityAddTraits(.isHeader)
            Text(gate.askNotice ?? "浮标翻记录回答，并标出依据在哪一页。")
                .tideFont(13.5).foregroundStyle(Tide.sub)
            if gate.canAsk {
                if narrow {
                    TidePill(title: "只在这批结果里问", enabled: !narrowing, fullWidth: true) {
                        Task { await askResults(prefill) }
                    }
                    .accessibilityIdentifier("search.ask.scoped")
                    CardButton(title: "翻全部记录问") { askAll(prefill) }
                        .accessibilityIdentifier("search.ask")
                } else {
                    TidePill(title: "问浮标", fullWidth: true) { askAll(prefill) }
                        .accessibilityIdentifier("search.ask")
                }
            } else if sync != nil {
                // 现在问不了，直接给去处；写过没问出去的仍在上面。
                switch gate {
                case .unpaired, .reconnect:
                    CardButton(title: "连接服务器") { open(.connect) }.accessibilityIdentifier("search.ask.fix")
                default:
                    CardButton(title: "去设置") { open(.settings) }.accessibilityIdentifier("search.ask.fix")
                }
            }
            if let scopeProblem { Text(scopeProblem).tideFont(13).foregroundStyle(Tide.rust) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tide.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func askAll(_ prefill: String) {
        remember()
        open(.ask(.all, prefill: prefill))
    }

    /// 只把服务器上有、允许处理的记录放进范围。
    private func askResults(_ prefill: String) async {
        narrowing = true
        defer { narrowing = false }
        let hits = session.hits
        var candidates: [(id: UUID, usable: Bool)] = []
        if hits.count <= AskScope.limit {
            for hit in hits {
                let item = model.item(hit.itemID)
                var usable = item != nil && item?.processing != .storageOnly && item?.processing != .needsConfirmation
                if usable { usable = await model.detail(hit.itemID)?.synced == true }
                candidates.append((hit.itemID, usable))
            }
        } else {
            candidates = hits.map { ($0.itemID, false) }
        }
        let picked = AskScope.narrowed(to: candidates, query: session.query)
        scopeProblem = picked.problem
        guard let scope = picked.scope, prefill == session.query else { return }
        remember()
        open(.ask(scope, prefill: prefill))
    }

    private func section(_ title: String, action: (String, () -> Void)? = nil,
                         @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).tideFont(13, .semibold).foregroundStyle(Tide.sub).accessibilityAddTraits(.isHeader)
                Spacer()
                if let action {
                    Button(action: action.1) {
                        Text(action.0).tideFont(13.5, .semibold).foregroundStyle(Tide.teal)
                            .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(TidePressStyle())
                }
            }
            content()
        }
    }
}

extension HomeRoute {
    /// 消息进对话，段落进原文，其余进记录。
    init(item: UUID, target: HitTarget) {
        self = switch target {
        case .record: .detail(item)
        case .paragraph(let id): .snapshot(item, paragraph: id)
        case .message(let id): .talk(item, message: id)
        }
    }
}

/// 一进查找页就激活搜索框，系统默认会连返回键一起藏掉，要点两下才能回首页。
private struct KeepBackWhileSearching: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.1, *) {
            content.searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            content
        }
    }
}

/// 记下每一条搜索结果在窗口里的位置，长按时让浮起记录卡从原位弹起。
private struct SearchMenuRow: View {
    let row: HomeRow
    let divider: Bool
    let player: AudioPlayer?
    let hasLocalItem: Bool
    let onPlay: () -> Void
    let onComplete: () -> Void
    let onMore: (CGRect?) -> Void
    let onOpen: () -> Void
    @State private var frame = CGRect.zero

    var body: some View {
        HomeRowView(
            row: row,
            divider: divider,
            hidden: false,
            player: player,
            onPlay: onPlay,
            onComplete: hasLocalItem ? onComplete : nil,
            // 还没到这台手机的结果没有可做的事。
            onMore: hasLocalItem ? { onMore(frame.height > 0 ? frame : nil) } : nil,
            onOpen: onOpen
        )
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onTapGesture { onOpen() }
        .onLongPressGesture(minimumDuration: 0.34) {
            if hasLocalItem { onMore(frame.height > 0 ? frame : nil) }
        }
    }
}
