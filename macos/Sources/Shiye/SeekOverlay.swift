import SwiftUI

/// 服务端问过的一句。
struct AskedQuestion: Identifiable, Equatable {
    let id: UUID
    let text: String
    let date: Date
}

/// 列表行右边和「问过的」里的时间。
enum SeekTime {
    static func label(_ date: Date, now: Date = Date(), calendar: Calendar = TodoTime.calendar(TimeZone.current.identifier),
                      withDay: Bool = false) -> String {
        let clock = TodoTime.format(date, "HH:mm", calendar)
        if calendar.isDate(date, inSameDayAs: now) { return withDay ? "今天 " + clock : clock }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return withDay ? "昨天 " + clock : "昨天"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return TodoTime.format(date, sameYear ? "M 月 d 日" : "yyyy 年 M 月 d 日", calendar)
    }
}

/// 命中的字变色加粗。
enum SeekHighlight {
    static func text(_ value: String, query: String) -> AttributedString {
        var result = AttributedString(value)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return result }
        for term in [trimmed] + LocalSearch.tokens(trimmed).sorted() {
            var from = value.startIndex
            while let range = value.range(of: term, options: .caseInsensitive, range: from..<value.endIndex) {
                if let marked = Range(range, in: result) {
                    result[marked].foregroundColor = Palette.teal
                    result[marked].font = .ui(14, .bold)
                }
                from = range.upperBound
            }
        }
        return result
    }
}

/// 索问面板。⌘F 打开；打字先找本机，要问模型得按 ⌘⏎。
struct SeekOverlayView: View {
    @ObservedObject var store: Store
    @State private var query = ""
    @State private var includeKnowledge = false
    @State private var selected = 0
    @State private var showHistory = false
    /// 这次搜索或提问没做完的原因。
    @State private var failure: String?
    /// 「接着问」限定在这些记录里。
    @State private var followUp: [UUID]?
    @State private var copied = false
    @State private var appeared = false
    @State private var contentHeight: CGFloat = 0
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Pick {
        case hit(Citation, Entry?)
        /// 到服务器上找，不问模型。
        case server
        case ask
        case asked(AskedQuestion)
        /// 这次打开应用以来搜过的。
        case searched(String)
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var blank: Bool { trimmed.isEmpty }
    /// 输入框里的内容就是上次提交的那一次。
    private var current: Bool { trimmed == store.searchQuery }
    private var answer: StandingAnswer? { current && !blank ? store.searchAnswer : nil }
    private var connected: Bool { store.api != nil }

    private func alive(_ citation: Citation) -> Bool {
        store.library.entries.first { $0.id == citation.entryId }.map { !$0.deleted } ?? connected
    }

    private var evidence: [Citation] {
        (answer?.citations ?? []).filter(alive)
    }

    private var closestEvidence: Citation? {
        guard connected, let answer, answer.failed != true, evidence.isEmpty else { return nil }
        return store.searchHits.first(where: alive)
    }

    private var liveHits: [Citation] {
        // 改了输入就不再沿用上次提交的结果。
        if current && !store.searchHits.isEmpty { return store.searchHits.filter(alive) }
        return blank ? [] : LocalSearch.citations(for: trimmed, entries: store.entries)
    }

    private var recent: [Entry] {
        Array(store.entries.sorted { $0.createdAt > $1.createdAt }.prefix(3))
    }

    private func entry(_ id: UUID) -> Entry? { store.entries.first { $0.id == id } }

    private var picks: [Pick] {
        if showHistory { return store.askedQuestions.map(Pick.asked) + searched.map(Pick.searched) }
        if answer != nil {
            let sources = closestEvidence.map { [$0] } ?? evidence
            return sources.map { .hit($0, entry($0.entryId)) }
        }
        if blank {
            return recent.map { item in
                .hit(Citation(entryId: item.id, paragraphId: nil, title: item.displayTitle, source: item.source.label,
                              quote: ""), item)
            }
        }
        var result = liveHits.map { Pick.hit($0, entry($0.entryId)) }
        if connected && !store.asking {
            if !current { result.append(.server) }
            result.append(.ask)
        }
        return result
    }

    /// 问过的不在「刚搜过的」里再列一遍。
    private var searched: [String] {
        store.recentSeekQueries.filter { text in !store.askedQuestions.contains { $0.text == text } }
    }

    private var index: Int { min(selected, max(0, picks.count - 1)) }

    var body: some View {
        GeometryReader { geo in
            let top: CGFloat = geo.size.height < 700 ? 60 : 92
            ZStack(alignment: .top) {
                Palette.scrim
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                    .accessibilityHidden(true)
                sheet(maxHeight: max(320, geo.size.height - top - 32))
                    .frame(width: min(640, geo.size.width - 80))
                    .padding(.top, top)
                    .offset(y: appeared || reduceMotion ? 0 : -10)
                    .animation(reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.22), value: appeared)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onExitCommand { if showHistory { showHistory = false } else { close() } }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .task {
            query = store.seekDraft ?? store.searchQuery
            store.seekDraft = nil
            appeared = true
            focused = true
            #if DEBUG
            applyBoard()
            #endif
            await store.loadQuestionHistory()
        }
        .onChange(of: query) {
            selected = 0
            copied = false
            if !blank { showHistory = false }
        }
    }

    private func sheet(maxHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    content
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                        .paperScrollbars()
                }
                .onChange(of: selected) { proxy.scrollTo(index) }
            }
            // 面板贴着内容长高，装不下时才滚动。
            .frame(height: min(contentHeight, maxHeight - 100))
            footer
        }
        .background(Palette.paper, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Palette.popEdge, lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: Palette.shadow, radius: 17, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("索问")
    }

    // MARK: - 顶上

    private var header: some View {
        HStack(spacing: 12) {
            LineIcon(.search, size: 20, weight: 2).foregroundStyle(Palette.teal)
            TextField(followUp.map { "接着问这 \($0.count) 条记录" } ?? "找一条，或者问一句", text: $query)
                .textFieldStyle(.plain)
                .font(.ui(17))
                .focused($focused)
                .onSubmit { activate(index) }
                .accessibilityIdentifier("search-query")
            if !query.isEmpty {
                IconButton(icon: .close, help: "清空") {
                    query = ""
                    store.searchQuery = ""
                    store.searchAnswer = nil
                    store.searchHits = []
                    store.searchedKnowledge = false
                    failure = nil
                    focused = true
                }
            }
            Button { close() } label: {
                KeyCap("Esc").contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 5)))
            .pointer()
            .help("关闭索问")
            .accessibilityLabel("关闭索问")
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 54)
    }

    // MARK: - 中间

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let followUp, blank {
                HStack(spacing: 8) {
                    Text("下一句只在刚才引用的 \(followUp.count) 条记录里找")
                        .font(.ui(12)).foregroundStyle(Palette.sub)
                    ActionButton(title: "改问全部记录", face: .quiet, height: .small) { self.followUp = nil }
                }
                .padding(.horizontal, 12)
            }
            if showHistory {
                history
            } else {
                if store.asking { thinking }
                if let failure, current { failureCard(failure) }
                if let answer {
                    answerBlock(answer)
                } else if blank {
                    home
                } else {
                    results
                }
                if current && store.searchedKnowledge && !store.asking { knowledgeLookup }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.ui(12, .semibold))
            .foregroundStyle(Palette.sub)
            .padding(EdgeInsets(top: 14, leading: 12, bottom: 4, trailing: 12))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var home: some View {
        if store.entries.isEmpty {
            notice(icon: .tray, title: "还没有可搜的内容", detail: "先收几条，之后在这里搜索或提问。") {
                ActionButton(title: "记一条") { store.compose() }
            }
        } else {
            if !connected {
                notice(icon: .server, title: "现在可以找本机记录", detail: "连上服务器后，还能直接提问。") {
                    ActionButton(title: "连接服务器") { store.openSettingsOverlay(tab: .sync) }
                }
            }
            label("最近收下")
            rows
            if connected {
                label("可以这样问")
                FlowLine {
                    ForEach(SeekPrompts.questions(for: store.entries), id: \.self) { question in
                        // 只填入输入框，由用户决定是否提问。
                        Button(question) {
                            query = question
                            focused = true
                        }
                        .buttonStyle(ChipStyle())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder private var results: some View {
        if liveHits.isEmpty && !store.asking && !(current && store.searchedKnowledge) {
            notice(title: "没有找到「\(trimmed)」",
                   detail: connected ? "换个词试试，或者直接问一句。" : "换个关键词试试，或清空后看看最近收下的。") { EmptyView() }
        } else if !liveHits.isEmpty {
            label("找到 \(liveHits.count) 条")
        }
        rows
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(Array(picks.enumerated()), id: \.offset) { offset, pick in
                row(pick, offset: offset).id(offset)
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder private func row(_ pick: Pick, offset: Int) -> some View {
        switch pick {
        case .hit(let citation, let entry):
            SeekRow(selected: offset == index) {
                KindTile(kind: entry?.kind ?? .note, glyph: entry.map { $0.source == .voice ? .voice : $0.glyph })
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(SeekHighlight.text(citation.title, query: blank ? "" : trimmed))
                        .font(.ui(14, .medium)).foregroundStyle(Palette.ink).lineLimit(2)
                    if blank, let entry {
                        Text(SeekTime.label(entry.createdAt, withDay: true)).font(.ui(12.5)).foregroundStyle(Palette.sub)
                    } else if let quote = TitleEcho.distinct(citation.quote, from: citation.title) {
                        Text(SeekHighlight.text(quote, query: trimmed)).font(.ui(12.5)).foregroundStyle(Palette.sub).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !blank, let entry {
                    Text(SeekTime.label(entry.createdAt)).font(.ui(12)).foregroundStyle(Palette.sub)
                }
            } action: { activate(offset) }
            .accessibilityLabel([entry?.kind.label, citation.title].compactMap { $0 }.joined(separator: "，"))
        case .server:
            SeekRow(selected: offset == index) {
                tile(.server)
                Text("到服务器上找「\(trimmed)」").font(.ui(14, .medium)).foregroundStyle(Palette.ink).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } action: { activate(offset) }
        case .ask:
            SeekRow(selected: offset == index) {
                tile(.chat)
                Text("拿「\(trimmed)」问全部记录").font(.ui(14, .medium)).foregroundStyle(Palette.ink).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                KeyCap("⌘⏎")
            } action: { activate(offset) }
        case .asked(let item):
            historyRow(item.text, time: SeekTime.label(item.date), offset: offset)
        case .searched(let text):
            historyRow(text, time: nil, offset: offset)
        }
    }

    private func tile(_ icon: Icon) -> some View {
        LineIcon(icon, size: 19)
            .foregroundStyle(Palette.hint)
            .frame(width: 36, height: 36)
            .background(Palette.field, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var thinking: some View {
        HStack(alignment: .top, spacing: 10) {
            SwayingWave().padding(.top, 7)
            VStack(alignment: .leading, spacing: 2) {
                Text("正在翻你的记录").font(.ui(13.5)).foregroundStyle(Palette.ink)
                if connected {
                    Text("Esc 可以先离开，答好了会留在「问过的」里").font(.ui(12)).foregroundStyle(Palette.sub)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private func failureCard(_ message: String) -> some View {
        let waiting = message.hasPrefix("问答仍在处理")
        return notice(icon: .warn, title: waiting ? "还在处理" : "这次没有完成", detail: message) {
            if !waiting {
                ActionButton(title: "重试", icon: .sync) { submit(answer: true) }
            }
        }
    }

    /// 一段说明：标题、一句话、可选的按钮。
    private func notice(icon: Icon? = nil, title: String, detail: String,
                        @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let icon { LineIcon(icon, size: 18, weight: 2).foregroundStyle(Palette.teal).padding(.top, 2) }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.ui(14, .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                Text(detail).font(.ui(13)).foregroundStyle(Palette.body)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack(spacing: 8) { actions() }.padding(.top, 6)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
    }

    // MARK: - 回答

    @ViewBuilder private func answerBlock(_ answer: StandingAnswer) -> some View {
        let knowledge = answer.knowledge ?? []
        VStack(alignment: .leading, spacing: 0) {
            if !connected {
                notice(icon: .server, title: "现在可以找本机记录", detail: answer.text) {
                    ActionButton(title: "连接服务器") { store.openSettingsOverlay(tab: .sync) }
                }
            } else if answer.failed == true {
                notice(icon: .warn, title: "这次没有答上来", detail: answer.text) {
                    ActionButton(title: "重试", icon: .sync) { submit(answer: true) }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    let empty = evidence.isEmpty && knowledge.isEmpty
                    Text(empty ? "你的记录里没有能回答的内容" : store.searchQuery)
                        .font(.ui(18, .semibold)).foregroundStyle(Palette.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(answer.text)
                        .font(.ui(15.5)).lineSpacing(8).foregroundStyle(Palette.body)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array((answer.points ?? []).enumerated()), id: \.offset) { _, point in
                        self.point(point)
                    }
                    if let scope = answer.scope {
                        Text(scope).font(.ui(12)).foregroundStyle(Palette.sub).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }
            if !evidence.isEmpty {
                label(answer.questionId == nil ? "相关原句" : "依据这 \(evidence.count) 条记录")
                VStack(spacing: 6) {
                    ForEach(Array(evidence.enumerated()), id: \.element.id) { offset, citation in
                        source(citation, number: citation.n ?? offset + 1, selected: offset == index).id(offset)
                    }
                }
                .padding(.horizontal, 2)
            } else if let closest = closestEvidence {
                label("最接近的是这一条")
                source(closest, number: nil, selected: true).padding(.horizontal, 2).id(0)
            }
            if !knowledge.isEmpty {
                label("知识库里的 \(knowledge.count) 段")
                VStack(spacing: 6) {
                    ForEach(knowledge) { item in
                        knowledgeCard(item.quote, caption: ["[\(item.id)] \(item.title)", item.path])
                    }
                }
                .padding(.horizontal, 2)
            }
            answerActions(answer)
        }
    }

    /// 服务端给要点带了「原文」「推论」的前缀，分开摆。
    static func split(_ point: String) -> (tag: String?, text: String) {
        let parts = point.components(separatedBy: " · ")
        guard parts.count > 1, ["原文", "推论"].contains(parts[0]) else { return (nil, point) }
        return (parts[0], parts.dropFirst().joined(separator: " · "))
    }

    private func point(_ value: String) -> some View {
        let part = Self.split(value)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let tag = part.tag { Text(tag).font(.ui(12, .semibold)).foregroundStyle(Palette.teal) }
            Text(part.text)
                .font(.ui(13.5)).foregroundStyle(Palette.body).lineSpacing(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func source(_ citation: Citation, number: Int?, selected: Bool) -> some View {
        let item = entry(citation.entryId)
        return SeekRow(selected: selected, filled: true) {
            KindTile(kind: item?.kind ?? .note, glyph: item?.glyph, size: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(number.map { "[\($0)] \(citation.title)" } ?? citation.title)
                    .font(.ui(13.5, .medium)).foregroundStyle(Palette.ink).lineLimit(1)
                if let quote = TitleEcho.distinct(citation.quote, from: citation.title) {
                    Text("「\(quote)」").font(.ui(12)).foregroundStyle(Palette.sub).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            let tab = citation.detailTab(for: item?.kind ?? .article)
            Text(tab == .discussion ? "定位对话" : tab == .snapshot ? "定位原文" : "打开记录")
                .font(.ui(12)).foregroundStyle(Palette.teal)
            LineIcon(.right, size: 16, weight: 2).foregroundStyle(Palette.teal)
        } action: { open(citation) }
    }

    private func knowledgeCard(_ quote: String, caption: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(quote).font(.ui(13.5)).foregroundStyle(Palette.body).lineLimit(4).textSelection(.enabled)
            HStack(spacing: 10) {
                ForEach(caption, id: \.self) { Text($0).font(.ui(12)).foregroundStyle(Palette.sub).lineLimit(1) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var knowledgeLookup: some View {
        VStack(alignment: .leading, spacing: 6) {
            label(store.knowledgeMatches.isEmpty ? "知识库里没有匹配的内容" : "知识库里的 \(store.knowledgeMatches.count) 段")
            ForEach(store.knowledgeMatches) { result in
                knowledgeCard(result.snippet, caption: [result.title, result.target.label, result.path])
            }
            ForEach(store.knowledgeUnavailable, id: \.self) { reason in
                Text(reason).font(.ui(12)).foregroundStyle(Palette.sub).padding(.horizontal, 12)
            }
        }
    }

    @ViewBuilder private func answerActions(_ answer: StandingAnswer) -> some View {
        HStack(spacing: 2) {
            if connected && !evidence.isEmpty && answer.failed != true {
                ActionButton(title: "接着问", icon: .chat, face: .plain, height: .small) {
                    var seen = Set<UUID>()
                    followUp = evidence.map(\.entryId).filter { seen.insert($0).inserted }
                    query = ""
                    focused = true
                }
            }
            if answer.questionId != nil && answer.failed != true && !(evidence.isEmpty && (answer.knowledge ?? []).isEmpty) {
                ActionButton(title: copied ? "已复制" : "复制", icon: copied ? .tick : .copy, face: .quiet, height: .small) {
                    let points = (answer.points ?? []).map(Self.split).map { part in part.tag.map { "\($0)：\(part.text)" } ?? part.text }
                    ShareOut.copy(([answer.text] + points).joined(separator: "\n"))
                    copied = true
                }
            }
            if !evidence.isEmpty {
                ActionButton(title: "精选到知识库", icon: .lib, face: .quiet, height: .small) {
                    let text = answer.questionId == nil
                        ? evidence.map { $0.quote.isEmpty ? $0.title : $0.quote }.joined(separator: "\n\n") : answer.text
                    store.stageExcerpt(text: text, citations: evidence, questionId: answer.questionId)
                }
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 8)
    }

    // MARK: - 问过的

    @ViewBuilder private var history: some View {
        if store.askedQuestions.isEmpty && searched.isEmpty {
            notice(icon: .clock, title: "还没有问过", detail: "按 ⌘⏎ 问过的话会留在这里。") { EmptyView() }
        }
        let rows = Array(picks.enumerated())
        let asked = store.askedQuestions.count
        if asked > 0 {
            label("问过的")
            ForEach(rows.prefix(asked), id: \.offset) { offset, pick in row(pick, offset: offset).id(offset) }
        }
        if !searched.isEmpty {
            label("刚搜过的")
            ForEach(rows.dropFirst(asked), id: \.offset) { offset, pick in row(pick, offset: offset).id(offset) }
        }
    }

    private func historyRow(_ text: String, time: String?, offset: Int) -> some View {
        SeekRow(selected: offset == index, compact: true) {
            LineIcon(.clock, size: 16).foregroundStyle(Palette.teal)
            Text(text).font(.ui(13)).foregroundStyle(Palette.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if let time { Text(time).font(.ui(12)).foregroundStyle(Palette.sub) }
        } action: { activate(offset) }
    }

    // MARK: - 底下

    private var footer: some View {
        HStack(spacing: 16) {
            HStack(spacing: 4) { KeyCap("↑↓"); Text("选") }
            HStack(spacing: 4) { KeyCap("⏎"); Text("打开") }
            Button { submit(answer: true) } label: {
                HStack(spacing: 4) { KeyCap("⌘⏎"); Text(followUp == nil ? "问全部记录" : "接着问") }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 6)))
            .keyboardShortcut(.return, modifiers: .command)
            .pointer(disabled: blank || store.asking)
            Spacer()
            if connected {
                Toggle("也查知识库", isOn: $includeKnowledge).toggleStyle(.paperSwitch).disabled(store.asking)
            }
            ActionButton(title: "问过的", icon: .clock, face: .quiet, height: .small) {
                showHistory.toggle()
                if showHistory { Task { await store.loadQuestionHistory() } }
                selected = 0
                focused = true
            }
                .accessibilityAddTraits(showHistory ? .isSelected : [])
        }
        .font(.ui(12))
        .foregroundStyle(Palette.sub)
        .padding(.horizontal, 18)
        .frame(height: 44)
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
    }

    // MARK: - 动作

    private func move(_ step: Int) -> KeyPress.Result {
        guard !picks.isEmpty else { return .ignored }
        selected = min(max(index + step, 0), picks.count - 1)
        return .handled
    }

    private func activate(_ offset: Int) {
        guard picks.indices.contains(offset) else { return }
        selected = offset
        switch picks[offset] {
        case .hit(let citation, _): open(citation, fromRecent: blank && answer == nil)
        case .server: submit(answer: false)
        case .ask: submit(answer: true)
        case .asked(let item):
            Task {
                await store.openQuestion(item.id)
                query = store.searchQuery
                failure = nil
                showHistory = false
            }
        case .searched(let text):
            query = text
            showHistory = false
            focused = true
        }
    }

    private func submit(answer: Bool) {
        let question = trimmed
        guard !question.isEmpty, !store.asking else { return }
        store.recordRecentSeekQuery(question)
        let scope = answer ? followUp : nil
        let knowledge = answer && includeKnowledge
        failure = nil
        followUp = nil
        showHistory = false
        selected = 0
        Task {
            store.notice = nil
            await store.retrieve(question, answer: answer, includeKnowledge: knowledge, itemIds: scope)
            // 面板还开着就写在面板里；关了以后照旧走回执。
            guard store.showSeekOverlay, let notice = store.notice, !answer || store.searchAnswer == nil else { return }
            failure = notice
            store.notice = nil
        }
    }

    private func open(_ citation: Citation, fromRecent: Bool = false) {
        store.seekDraft = blank ? nil : trimmed
        if fromRecent { return store.open(citation.entryId, returnTo: .seek) }
        guard !store.openDetailCitation(citation, returnTo: .seek) else { return }
        let request = query
        Task {
            await store.sync()
            guard store.showSeekOverlay, query == request else { return }
            if !store.openDetailCitation(citation, returnTo: .seek) {
                failure = "这条引用在本机不可用。"
            }
        }
    }

    private func close() { store.showSeekOverlay = false }

    #if DEBUG
    private func applyBoard() {
        let board = SeekBoard.current
        showHistory = board.history
        failure = board.failure
        if let text = board.query { query = text }
        includeKnowledge = board.knowledge
    }
    #endif
}

#if DEBUG
/// 画板要直接摆出的面板状态。
@MainActor
struct SeekBoard {
    var query: String?
    var failure: String?
    var history = false
    var knowledge = false
    static var current = SeekBoard()
}
#endif

/// 面板里可选的一行。
private struct SeekRow<Content: View>: View {
    let selected: Bool
    var filled = false
    var compact = false
    @ViewBuilder let content: () -> Content
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 10 : filled ? 12 : 14, style: .continuous)
        Button(action: action) {
            HStack(spacing: filled ? 10 : 12, content: content)
                .padding(.horizontal, 12)
                .padding(.vertical, compact ? 6 : filled ? 8 : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Palette.mint : hovered ? Palette.hover : filled ? Palette.field : .clear, in: shape)
                // 选中不只靠底色：浅色里再加一圈描边。
                .overlay { if selected { shape.strokeBorder(Palette.teal.opacity(0.35), lineWidth: 1) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .modifier(FocusRing(shape: shape))
        .onHover { hovered = $0 }
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 正在翻记录时左右晃的一小段浪。
private struct SwayingWave: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            TabWave()
        } else {
            TabWave().phaseAnimator([-2.0, 2.0]) { wave, x in wave.offset(x: x) } animation: { _ in .easeInOut(duration: 0.7) }
        }
    }
}

/// 一行放不下就换行。
struct FlowLine: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = frames(width: width, subviews: subviews)
        return CGSize(width: proposal.width ?? (frames.map(\.maxX).max() ?? 0), height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var x = 0.0, y = 0.0, line = 0.0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += line + spacing; line = 0 }
            defer { x += size.width + spacing; line = max(line, size.height) }
            return CGRect(x: x, y: y, width: size.width, height: size.height)
        }
    }
}
