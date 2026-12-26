import AppKit
import SwiftUI

// MARK: - Immersive Right-Pane Daily Review (`今日回顾`)

struct ReviewView: View {
    @ObservedObject var store: Store
    @StateObject private var completion = ReviewCompletion()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    store.navigate(.inbox)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("返回正在阅读")
                            .font(Palette.sans(12).weight(.medium))
                    }
                    .foregroundStyle(Palette.green)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Palette.selected, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Palette.line.opacity(0.65), lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .pointer()

                Spacer()

                Text(Date().formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_Hans"))))
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 28)
            .frame(height: HeaderMetrics.height)
            .background(HeaderDragRegion())
            .background(Palette.paper)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.line.opacity(0.75)).frame(height: 1) }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let sections = ReviewSection.build(entries: store.reviewEntries, local: store.localReviewCards,
                                                       remote: store.remoteReview, association: store.association)
                    let total = sections.reduce(0) { $0 + $1.items.count }

                    HStack(alignment: .firstTextBaseline) {
                        Text("今日回顾")
                            .font(Palette.title(26))
                            .foregroundStyle(Palette.green)
                        Spacer()
                        if total > 0 {
                            Text("\(total) 项待理")
                                .font(Palette.sans(12.5))
                                .foregroundStyle(Palette.muted)
                        }
                    }

                    ForEach(sections) { section in
                        sectionView(section)
                    }
                    if sections.isEmpty { clearedCard }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 40)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .center)
                .paperScrollbars()
            }
            // 同详情页：不裁剪的话，卡片会画到顶栏上。
            .clipped()
        }
        .background(Palette.paper)
        .task { await store.loadReview() }
        .onDisappear { completion.flush(in: store) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            completion.flush(in: store)
        }
    }

    private func accent(_ group: ReviewSection.Group) -> (dot: Color, text: Color) {
        switch group {
        case .due, .proposed: (Palette.orange, Palette.badgeOrange)
        case .undated: (Palette.kind(.task), Palette.kind(.task))
        case .reread, .relation: (Palette.green, Palette.green)
        }
    }

    private func sectionView(_ section: ReviewSection) -> some View {
        let colors = accent(section.group)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(colors.dot).frame(width: 6, height: 6)
                Text(section.group.title)
                    .font(Palette.sans(12).weight(.semibold))
                    .foregroundStyle(colors.text)
            }
            .padding(.horizontal, 2)
            .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Rectangle().fill(Palette.line.opacity(0.7)).frame(height: 1).padding(.horizontal, 14) }
                    itemView(item, group: section.group)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                }
            }
            .background(Palette.elevated, in: shape)
            .overlay(shape.strokeBorder(Palette.line.opacity(0.85), lineWidth: 1))
        }
    }

    @ViewBuilder
    private func itemView(_ item: ReviewSection.Item, group: ReviewSection.Group) -> some View {
        switch item {
        case .due(let entry):
            dueRow(entry)
        case .task(let entry):
            compactRow(title: entry.displayTitle,
                       detail: reviewDetail(entry.id, TitleEcho.distinct(entry.originalText, from: entry.displayTitle)),
                       open: { store.open(entry.id, returnTo: .review) }) {
                BorderedActionPill(title: "补时间", icon: nil, primary: true) { store.open(entry.id, returnTo: .review) }
                BorderedActionPill(title: "明天再看", icon: nil, primary: false) { store.snoozeReview(entry) }
            }
        case .remote(let card):
            if group == .undated || group == .proposed {
                remoteTaskRow(card)
            } else {
                remoteCard(card)
            }
        case .association(let idea, let article, let evidence):
            associationCard(idea: idea, article: article, evidence: evidence)
        }
    }

    private func agentLabel(_ id: UUID) -> String? {
        store.entries.first { $0.id == id }?.agentLabel
    }

    private func reviewDetail(_ id: UUID, _ detail: String?) -> String? {
        let parts = [agentLabel(id), detail].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 一到两行：左侧点开记录，右侧当场处理。
    private func compactRow<Actions: View>(
        title: String, detail: String?, lead: String? = nil, done: Bool = false,
        open: @escaping () -> Void, @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: 12) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(Palette.sans(14).weight(.semibold))
                        .foregroundStyle(done ? Palette.muted : Palette.ink)
                        .strikethrough(done)
                        .lineLimit(1)
                    if lead != nil || detail != nil {
                        HStack(spacing: 5) {
                            if let lead {
                                Text(lead).foregroundStyle(done ? Palette.green : Palette.badgeOrange).fixedSize()
                            }
                            if let detail {
                                Text((lead == nil ? "" : "· ") + detail).foregroundStyle(Palette.muted)
                            }
                        }
                        .font(Palette.sans(12))
                        .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
            HStack(spacing: 8, content: actions)
                .fixedSize()
        }
        .frame(minHeight: 36)
    }

    private func dueRow(_ entry: Entry) -> some View {
        let done = completion.pending.contains(entry.id)
        let timezone = entry.reminder?.timezone ?? entry.timezone
        let late = entry.reminder?.date.map {
            TodoTime.relative($0, now: Date(), calendar: TodoTime.calendar(timezone))
        }
        return compactRow(title: entry.displayTitle,
                          detail: reviewDetail(entry.id, done ? nil : TitleEcho.distinct(entry.originalText, from: entry.displayTitle)),
                          lead: done ? "已完成" : late, done: done,
                          open: { store.open(entry.id, returnTo: .review) }) {
            if done {
                BorderedActionPill(title: "撤销", icon: nil, primary: false) { completion.undo(entry.id) }
            } else {
                BorderedActionPill(title: "完成", icon: nil, primary: true) { completion.complete(entry.id, in: store) }
                BorderedActionPill(title: "一小时后", icon: nil, primary: false) {
                    store.setReminder(entry, status: .scheduled, date: Date().addingTimeInterval(3600))
                    Task { await store.sync() }
                }
            }
        }
    }

    private func openCitation(_ citation: Citation) {
        store.open(citation.entryId, tab: citation.paragraphId == nil ? .reading : .snapshot,
                   anchor: citation.paragraphId, returnTo: .review)
    }

    private func snoozeAndDismiss(_ card: ReviewCard) -> some View {
        HStack(spacing: 8) {
            BorderedActionPill(title: "明天再看", icon: nil, primary: false) {
                store.actOnReview(card, action: "snooze")
            }
            quietButton("略过") { store.actOnReview(card, action: "dismiss") }
        }
    }

    private func quietButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(Palette.sans(12))
            .foregroundStyle(Palette.muted)
            .padding(4)
            .contentShape(Rectangle())
            .pointer()
    }

    private func remoteTaskRow(_ card: ReviewCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(card.items) { citation in
                compactRow(title: citation.title,
                           detail: reviewDetail(citation.entryId,
                                                TitleEcho.distinct(card.insight ?? card.reason, from: citation.title)),
                           open: { openCitation(citation) }) {
                    BorderedActionPill(title: "补时间", icon: nil, primary: true) { openCitation(citation) }
                    snoozeAndDismiss(card)
                }
            }
        }
    }

    private func remoteCard(_ card: ReviewCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let insight = card.insight {
                Text(insight)
                    .font(Palette.title(16))
                    .foregroundStyle(Palette.ink)
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
            Text(card.reason)
                .font(Palette.sans(12.5))
                .foregroundStyle(Palette.muted)
                .lineSpacing(3)
            ForEach(card.items) { citation in
                HStack(spacing: 10) {
                    Text(citation.title)
                        .font(Palette.sans(13).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    if let agent = agentLabel(citation.entryId) {
                        Text(agent)
                            .font(Palette.sans(12))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    BorderedActionPill(title: citation.paragraphId == nil ? "打开记录" : "查看原文",
                                       icon: "arrow.up.right", primary: false) { openCitation(citation) }
                }
            }
            snoozeAndDismiss(card)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func associationCard(idea: Entry, article: Entry, evidence: Citation) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(idea.displayTitle)
                .font(Palette.sans(14).weight(.semibold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
            ForEach([idea, article].filter { $0.agentLabel != nil }) { entry in
                Text("《\(entry.displayTitle)》· \(entry.agentLabel ?? "")")
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
            Text("这条想法与《\(article.displayTitle)》的原文共享线索。")
                .font(Palette.sans(12))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
            Text(evidence.quote)
                .font(Palette.sans(13))
                .foregroundStyle(Palette.ink)
                .lineSpacing(4)
                .lineLimit(2)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .textSelection(.enabled)
            HStack(spacing: 8) {
                BorderedActionPill(title: "打开想法", icon: "arrow.up.right", primary: false) {
                    store.open(idea.id, returnTo: .review)
                }
                BorderedActionPill(title: "查看原文段落", icon: "arrow.up.right", primary: false) {
                    store.open(article.id, tab: .snapshot, anchor: evidence.paragraphId, returnTo: .review)
                }
                Spacer()
                quietButton("略过这条关联") { store.skipAssociation() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 只在全部清空时出现远山；文字下方留白给山影。
    private var clearedCard: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let on = store.library.settings.showReview
        return VStack(spacing: 10) {
            Text(on ? "今天都清了" : "每日回顾已关闭")
                .font(Palette.title(22))
                .foregroundStyle(Palette.green)
            Text("到期事项、无日期任务与跨条关联发现会在这里出现。")
                .font(Palette.sans(13))
                .foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
        .padding(.bottom, 92)
        .background {
            ZStack {
                LinearGradient(colors: [Palette.elevated, Palette.cardFade], startPoint: .top, endPoint: .bottom)
                DistantHills(size: CGSize(width: 260, height: 58), sunOffset: CGSize(width: 74, height: 62), sunSize: 13)
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(Palette.line.opacity(0.85), lineWidth: 1))
    }
}

// MARK: - Centered `索问` Editorial Overlay (Page 24B with Explicit Clickable Affordances)

struct SeekOverlayView: View {
    enum Mode: String, CaseIterable {
        case smart = "智能"
        case find = "找旧页"
        case ask = "问全库"
    }

    @ObservedObject var store: Store
    @State private var query = ""
    @State private var mode: Mode = .smart
    @State private var includeKnowledge = false
    @State private var selectedHitIndex = 0
    @FocusState private var focused: Bool

    private var evidence: [Citation] {
        let raw = store.searchAnswer?.citations ?? store.searchHits
        return raw.filter { cite in
            store.library.entries.first { $0.id == cite.entryId }.map { !$0.deleted } ?? (store.api != nil)
        }
    }

    private var liveHits: [Citation] {
        // 改了输入就不再沿用上次提交的结果。
        if current && !store.searchHits.isEmpty {
            return store.searchHits.filter { cite in
                store.library.entries.first { $0.id == cite.entryId }.map { !$0.deleted } ?? (store.api != nil)
            }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return LocalSearch.citations(for: trimmed, entries: store.entries)
        }
        return []
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var blank: Bool { trimmedQuery.isEmpty }
    /// 输入框里的内容就是上次提交的那一次。
    private var current: Bool { trimmedQuery == store.searchQuery }
    private var notFound: Bool {
        !blank && liveHits.isEmpty && !store.asking
            && !(current && (store.searchAnswer != nil || store.searchedKnowledge))
    }

    var body: some View {
        GeometryReader { geo in
            let sheetWidth = min(680, max(540, geo.size.width - 120))
            let maxSheetHeight = min(640, max(420, geo.size.height - 110))

            ZStack(alignment: .top) {
                Palette.veil
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { close() }

                VStack(spacing: 0) {
                    inputHeader
                    Rectangle().fill(Palette.line.opacity(0.8)).frame(height: 1)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if store.asking {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("正在索问并查找依据…")
                                        .font(Palette.sans(13))
                                        .foregroundStyle(Palette.muted)
                                }
                                .padding(.vertical, 6)
                            }

                            // 放在最前面，免得被上一次的回答挤到屏外。
                            if notFound { notFoundNotice }

                            if let answer = store.searchAnswer {
                                answerCard(answer)
                            }

                            if current && store.searchedKnowledge && !store.asking {
                                knowledgeResultsSection
                            }

                            if !liveHits.isEmpty {
                                relatedPagesSection(liveHits)
                            } else if blank && store.searchAnswer == nil {
                                emptySuggestions
                            }

                            if !store.recentSeekQueries.isEmpty {
                                recentQueriesStrip
                            }
                        }
                        .padding(20)
                        .paperScrollbars()
                    }
                    .frame(maxHeight: maxSheetHeight - 96)

                    Rectangle().fill(Palette.line.opacity(0.75)).frame(height: 1)
                    keyboardFooter
                }
                .frame(width: sheetWidth)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Palette.line, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: Color.black.opacity(0.18), radius: 36, y: 18)
                .padding(.top, 70)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onExitCommand { close() }
        .onKeyPress(.upArrow) {
            guard !liveHits.isEmpty else { return .ignored }
            selectedHitIndex = max(0, selectedHitIndex - 1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !liveHits.isEmpty else { return .ignored }
            selectedHitIndex = min(liveHits.count - 1, selectedHitIndex + 1)
            return .handled
        }
        .task {
            query = store.searchQuery
            focused = true
            await store.loadQuestionHistory()
        }
        .onChange(of: query) { _, _ in
            selectedHitIndex = 0
        }
    }

    private var notFoundNotice: some View {
        VStack(spacing: 6) {
            Text("没有找到「\(trimmedQuery)」")
                .font(Palette.title(18))
                .foregroundStyle(Palette.green)
                .lineLimit(2)
            Text(store.api == nil ? "换个关键词试试，或清空后看看近期收录。" : "换个关键词试试，或按 ⌘↵ 向资料库提问。")
                .font(Palette.sans(12.5))
                .foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
    }

    private var inputHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Palette.green)

            TextField("搜旧页，或向资料库提问…", text: $query)
                .textFieldStyle(.plain)
                .font(Palette.sans(14.5))
                .focused($focused)
                .onSubmit { submitQuery(forceAsk: false) }
                .accessibilityIdentifier("search-query")

            if !query.isEmpty {
                Button {
                    query = ""
                    store.searchQuery = ""
                    store.searchAnswer = nil
                    store.searchHits = []
                    store.searchedKnowledge = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.muted.opacity(0.75))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .help("清空")
            }

            HStack(spacing: 2) {
                ForEach(Mode.allCases, id: \.self) { m in
                    let active = mode == m
                    Button {
                        mode = m
                        if !blank && m == .ask {
                            submitQuery(forceAsk: true)
                        }
                    } label: {
                        Text(m.rawValue)
                            .font(Palette.sans(11.5).weight(active ? .semibold : .regular))
                            .foregroundStyle(active ? Palette.green : Palette.muted)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? Palette.elevated : .clear)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .pointer()
                }
            }
            .padding(3)
            .background(Palette.sidebar, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Button { close() } label: {
                Text("Esc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(Palette.paper, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .pointer()
            .help("关闭索问 (Esc)")
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
        .background(Palette.elevated)
    }

    private func answerCard(_ answer: StandingAnswer) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Palette.green)
                    Text("索问综合回答")
                        .font(Palette.sans(12.5).weight(.semibold))
                        .foregroundStyle(Palette.green)
                    Text("· " + (answer.scope ?? "读取 \(evidence.count) 条相关页"))
                        .font(Palette.sans(11.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                    Spacer()
                    if !evidence.isEmpty {
                        Button {
                            let text = answer.questionId == nil ? evidence.map { $0.quote.isEmpty ? $0.title : $0.quote }.joined(separator: "\n\n") : answer.text
                            store.stageExcerpt(text: text, citations: evidence, questionId: answer.questionId)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "bookmark")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("精选到知识库")
                                    .font(Palette.sans(11.5).weight(.semibold))
                            }
                            .foregroundStyle(Palette.green)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.green, lineWidth: 1))
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .pointer()
                    }
                }

                Text(answer.text)
                    .font(Palette.title(15.5))
                    .foregroundStyle(Palette.ink)
                    .lineSpacing(6)
                    .textSelection(.enabled)

                ForEach(Array((answer.points ?? []).enumerated()), id: \.offset) { _, point in
                    Text(point)
                        .font(Palette.sans(13))
                        .foregroundStyle(Palette.ink)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                }

                if store.api == nil {
                    HStack {
                        Text("连接服务器后可以跨记录提问。")
                            .font(Palette.sans(12))
                            .foregroundStyle(Palette.muted)
                        Spacer()
                        BorderedActionPill(title: "连接服务器", icon: "arrow.up.right", primary: false) {
                            store.openSettingsOverlay(tab: .sync)
                        }
                    }
                }

                if !evidence.isEmpty {
                    VStack(spacing: 7) {
                        ForEach(Array(evidence.enumerated()), id: \.element.id) { idx, citation in
                            SeekCitationStrip(index: idx + 1, citation: citation) {
                                openCitation(citation)
                            }
                        }
                    }
                    .padding(.top, 2)
                }

                if let knowledge = answer.knowledge, !knowledge.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("外部知识库依据")
                            .font(Palette.sans(11.5).weight(.semibold))
                            .foregroundStyle(Palette.muted)
                        ForEach(knowledge) { k in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("[\(k.id)] \(k.title) · \(k.path)")
                                    .font(Palette.sans(12).weight(.medium))
                                    .foregroundStyle(Palette.ink)
                                Text(k.quote)
                                    .font(Palette.sans(12))
                                    .foregroundStyle(Palette.muted)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(
            LinearGradient(stops: [.init(color: Palette.answerFade, location: 0), .init(color: Palette.elevated, location: 0.42)],
                           startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func relatedPagesSection(_ hits: [Citation]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("相关旧页（点击或回车打开）")
                    .font(Palette.sans(11.5).weight(.semibold))
                    .foregroundStyle(Palette.muted)
                Spacer()
                Text("点开后自动挂出「← 回到索问」")
                    .font(Palette.sans(11))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 2)

            ForEach(Array(hits.enumerated()), id: \.element.id) { idx, citation in
                SeekResultRow(
                    citation: citation,
                    entry: store.entries.first { $0.id == citation.entryId },
                    focused: idx == selectedHitIndex
                ) {
                    selectedHitIndex = idx
                    openCitation(citation)
                }
            }
        }
    }

    private var knowledgeResultsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(store.knowledgeMatches.isEmpty ? "没有找到匹配的外部知识片段。" : "外部知识库命中（\(store.knowledgeMatches.count)）")
                .font(Palette.sans(12.5).weight(.semibold))
                .foregroundStyle(Palette.green)
            ForEach(store.knowledgeMatches) { result in
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.title)
                        .font(Palette.sans(13.5).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text("\(result.target.label) · \(result.path)")
                        .font(Palette.sans(11.5))
                        .foregroundStyle(Palette.muted)
                    Text(result.snippet)
                        .font(Palette.sans(12.5))
                        .foregroundStyle(Palette.ink)
                        .textSelection(.enabled)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
            }
            ForEach(store.knowledgeUnavailable, id: \.self) { reason in
                Text(reason).font(Palette.sans(12)).foregroundStyle(Palette.muted)
            }
        }
    }

    private var emptySuggestions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.entries.isEmpty {
                seekHint("还没有可搜的内容", "先收几条，之后在这里搜索或提问。", action: "记一条") { store.compose() }
            } else if store.api == nil {
                seekHint("现在可以搜本机记录", "输入关键词就能找到。连接服务器后，还可以直接提问。", action: "连接服务器") {
                    store.openSettingsOverlay(tab: .sync)
                }
            } else {
                Text("可以这样问")
                    .font(Palette.sans(11.5).weight(.semibold))
                    .foregroundStyle(Palette.muted)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(SeekPrompts.questions(for: store.entries), id: \.self) { question in
                        // 只填入输入框，由用户决定是否提问。
                        BorderedActionPill(title: question, icon: "text.bubble", primary: false) {
                            query = question
                            focused = true
                        }
                    }
                }
            }
            if !store.entries.isEmpty {
                let recent = Array(store.entries.sorted { $0.createdAt > $1.createdAt }.prefix(3))
                VStack(alignment: .leading, spacing: 8) {
                    Text("近期收录")
                        .font(Palette.sans(11.5).weight(.semibold))
                        .foregroundStyle(Palette.muted)
                        .padding(.top, 4)
                    ForEach(Array(recent.enumerated()), id: \.element.id) { idx, entry in
                        let citation = Citation(
                            entryId: entry.id,
                            paragraphId: nil,
                            title: entry.displayTitle,
                            source: entry.source.label,
                            quote: TitleEcho.distinct(entry.listPreview ?? entry.subtitle, from: entry.displayTitle) ?? ""
                        )
                        SeekResultRow(citation: citation, entry: entry, focused: idx == 0) {
                            store.open(entry.id, returnTo: .seek)
                        }
                    }
                }
            }
        }
    }

    private func seekHint(_ title: String, _ detail: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(Palette.title(17).weight(.bold))
                    .foregroundStyle(Palette.green)
                Text(detail)
                    .font(Palette.sans(12.5))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            ActionButton(title: action, face: .line, action: perform)
                .fixedSize()
        }
        .padding(16)
        .background(LinearGradient(colors: [Palette.elevated, Palette.cardFade], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
    }

    private var recentQueriesStrip: some View {
        HStack(spacing: 8) {
            Text("近期索问")
                .font(Palette.sans(11.5))
                .foregroundStyle(Palette.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(store.recentSeekQueries, id: \.self) { item in
                        Button {
                            query = item
                            submitQuery(forceAsk: false)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Palette.muted)
                                Text(item)
                                    .font(Palette.sans(11.5))
                                    .foregroundStyle(Palette.ink)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 25)
                            .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .pointer()
                    }
                }
            }
        }
    }

    private var keyboardFooter: some View {
        HStack(spacing: 12) {
            Text("↑↓ 切换  ·  ↵ 提交/打开  ·  Esc 返回阅读")
                .font(Palette.sans(11.5))
                .foregroundStyle(Palette.muted)
            Spacer()
            if !blank {
                Button {
                    submitQuery(forceAsk: true)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("问全库")
                            .font(Palette.sans(11.5).weight(.semibold))
                    }
                    .foregroundStyle(Palette.onGreen)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Palette.green, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .pointer(disabled: store.asking)
            }
            if store.api != nil {
                Toggle("外部知识库", isOn: $includeKnowledge)
                    .toggleStyle(.checkbox)
                    .font(Palette.sans(11.5))
                    .foregroundStyle(Palette.muted)
                    .pointer(disabled: store.asking)

                if !store.remoteQuestionIds.isEmpty {
                    PaperMenu(title: "历史") {
                        ForEach(store.remoteQuestionIds, id: \.self) { id in
                            Button("问答 " + String(id.wire.prefix(8))) {
                                Task { await store.openQuestion(id); query = store.searchQuery }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 40)
        .background(Palette.sidebar.opacity(0.55))
    }

    private func submitQuery(forceAsk: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !store.asking else { return }
        store.recordRecentSeekQuery(trimmed)
        let shouldAsk: Bool
        if forceAsk || mode == .ask {
            shouldAsk = true
        } else if mode == .find {
            shouldAsk = false
        } else {
            let questionSignals = ["?", "？", "吗", "什么", "怎么", "如何", "为什么", "哪些", "区别", "总结", "对比"]
            shouldAsk = questionSignals.contains { trimmed.contains($0) }
        }
        let useExternal = shouldAsk && includeKnowledge
        Task { await store.retrieve(trimmed, answer: shouldAsk, includeKnowledge: useExternal) }
    }

    private func openCitation(_ citation: Citation) {
        let tab: Store.DetailTab = citation.paragraphId?.hasPrefix("message-") == true
            ? .discussion
            : citation.paragraphId == nil ? .reading : .snapshot
        if store.entries.contains(where: { $0.id == citation.entryId }) {
            store.open(citation.entryId, tab: tab, anchor: citation.paragraphId, returnTo: .seek)
        } else {
            Task {
                await store.sync()
                store.open(citation.entryId, tab: tab, anchor: citation.paragraphId, returnTo: .seek)
            }
        }
    }

    private func close() {
        store.showSeekOverlay = false
    }
}

/// 兼容旧引用名
typealias SearchView = SeekOverlayView

// MARK: - Explicit Clickable Components for Seek & Review

private struct SeekCitationStrip: View {
    let index: Int
    let citation: Citation
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text("[\(index)]")
                    .font(Palette.sans(11).weight(.semibold))
                    .foregroundStyle(Palette.green)
                    .padding(.horizontal, 6)
                    .frame(height: 19)
                    .background(Palette.selected, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

                Text(citation.title)
                    .font(Palette.sans(12).weight(.medium))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    Text(citation.paragraphId == nil ? "打开记录" : "定位原文")
                        .font(Palette.sans(11.5).weight(.medium))
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(Palette.green)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(hovered ? Palette.selected : Palette.elevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(hovered ? Palette.green : Palette.line, lineWidth: 1)
                )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(hovered ? Palette.selected.opacity(0.4) : Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(hovered ? Palette.green.opacity(0.5) : Palette.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
    }
}

private struct SeekResultRow: View {
    let citation: Citation
    /// 本机还没有这条记录时为空，按笔记样式显示。
    let entry: Entry?
    let focused: Bool
    let action: () -> Void
    @State private var hovered = false

    private var highlighted: Bool { focused || hovered }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                HStack(spacing: 10) {
                    KindTile(kind: entry?.kind ?? .note,
                             glyph: entry.map { $0.source == .voice ? .voice : $0.glyph }, size: 26)
                        .accessibilityElement()
                        .accessibilityLabel(entry?.kind.label ?? "记录")

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text(citation.title)
                                .font(Palette.sans(13).weight(.semibold))
                                .foregroundStyle(Palette.ink)
                                .lineLimit(1)
                            Text(citation.source)
                                .font(Palette.sans(11))
                                .foregroundStyle(Palette.muted)
                                .lineLimit(1)
                        }
                        if let quote = TitleEcho.distinct(citation.quote, from: citation.title) {
                            Text(quote)
                                .font(Palette.sans(12))
                                .foregroundStyle(Palette.muted)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 4) {
                        Text(highlighted ? "打开" : "查看")
                            .font(Palette.sans(11.5).weight(highlighted ? .semibold : .medium))
                        Image(systemName: highlighted ? "return" : "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(Palette.green)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(highlighted ? Palette.elevated : Palette.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(highlighted ? Palette.green : Palette.line, lineWidth: 1)
                    )
                }
                .padding(.vertical, 10)
                .padding(.leading, 12)
                .padding(.trailing, 12)
            }
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(
                        colors: highlighted ? [Palette.seekFadeTop, Palette.seekFadeBottom] : [Palette.elevated, Palette.elevated],
                        startPoint: .top, endPoint: .bottom))
                    .shadow(color: Color.black.opacity(highlighted ? 0.08 : 0.04), radius: highlighted ? 6 : 2, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(highlighted ? Palette.green.opacity(0.4) : Palette.line, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
    }
}

private struct BorderedActionPill: View {
    let title: String
    let icon: String?
    let primary: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(Palette.sans(12).weight(primary ? .semibold : .medium))
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                }
            }
            .foregroundStyle(primary ? Palette.onGreen : Palette.green)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(primary ? (hovered ? Palette.greenPressed : Palette.green) : (hovered ? Palette.selected : Palette.paper))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(primary ? .clear : Palette.line, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
    }
}

// MARK: - Curated Excerpt Preview Sheet (Unchanged behavior)

struct ExcerptView: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var item: Excerpt
    @State private var comparing = false
    @State private var approvedText: String?
    @State private var approvedTarget: KnowledgeTarget?

    init(store: Store, initial: Excerpt) {
        self.store = store
        _item = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("精选知识").font(Palette.title(29)).foregroundStyle(Palette.green)
            if store.api == nil {
                HStack(spacing: 10) {
                    Text("连接服务器后，才能预览差异并写入外部知识库。")
                        .font(Palette.sans(12.5))
                        .foregroundStyle(Palette.ink)
                    Spacer()
                    ActionButton(title: "连接服务器", face: .line) {
                        dismiss()
                        store.openSettingsOverlay(tab: .sync)
                    }
                }
                .padding(10)
                .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 8))
            }
            Text("拟写入的摘录").fontWeight(.semibold)
            TextEditor(text: $item.text).font(Palette.sans()).frame(height: 108).accessibilityLabel("拟写入的摘录")
            Text("来自 \(Set(item.citations.map(\.entryId)).count) 条记录 · " + item.citations.map(\.title).joined(separator: "、"))
                .font(Palette.sans(12)).foregroundStyle(Palette.muted).lineLimit(3)
            Picker("同步到哪里？", selection: $item.target) {
                ForEach(KnowledgeTarget.allCases, id: \.self) { target in Text(target.label).tag(target) }
            }.pickerStyle(.menu).pointer()
            if let capability = store.capabilities?.knowledge.first(where: { $0.target == item.target }) {
                if let location = capability.location { Text(location).foregroundStyle(Palette.muted) }
                if !capability.available { FailureLabel(capability.reason ?? "该目标当前不可写入。") }
            }
            if ready, let diff = item.preview {
                Text(item.destination ?? item.target.label).fontWeight(.semibold).textSelection(.enabled)
                ScrollView {
                    Text(diff).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        .paperScrollbars()
                }
                .frame(height: 122).background(Palette.parchment)
            }
            if let error = item.error { FailureLabel(error, size: 12) }
            Text("只写入摘录与来源。预览和取消不会写入目标库。").font(Palette.sans(12)).foregroundStyle(Palette.muted)
            HStack {
                Spacer()
                ActionButton(title: "取消", face: .quiet) {
                    if store.cancelExcerpt(item) { dismiss() }
                }.keyboardShortcut(.cancelAction).disabled(comparing)
                ActionButton(title: comparing ? "正在读取差异" : "预览目标差异") {
                    comparing = true
                    let requested = item
                    Task {
                        let result = await store.prepareExcerpt(requested)
                        item = result
                        approvedText = requested.text
                        approvedTarget = requested.target
                        comparing = false
                    }
                }.disabled(comparing || item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                ActionButton(title: "确认同步", face: .solid) {
                    if store.confirm(item) {
                        dismiss()
                        store.notice = "确认已保存。可在同步与设置中查看写入状态。"
                        Task { await store.sync() }
                    }
                }.disabled(!ready || comparing)
            }
        }.padding(24).frame(width: 545).background(Palette.paper).interactiveDismissDisabled()
    }

    private var ready: Bool { approvedText == item.text && approvedTarget == item.target && item.hash != nil && item.error == nil && item.version != nil }
}
