import AppKit
import SwiftUI

// MARK: - Immersive Right-Pane Daily Review (`今日回顾`)

struct ReviewView: View {
    @ObservedObject var store: Store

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

            GeometryReader { pane in
            // 与下方 maxWidth 640、左右内边距 40 对应。
            let cardWidth = min(640, pane.size.width - 80)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    let due = store.reviewEntries.filter { $0.reminder?.status == .scheduled }
                    let remote = store.remoteReview
                    let association = store.association
                    let limit = (association == nil ? 3 : 2) - remote.count
                    let cards = Array(store.localReviewCards.prefix(max(0, limit)))
                    let totalCount = due.count + remote.count + cards.count + (association == nil ? 0 : 1)

                    HStack(alignment: .firstTextBaseline) {
                        Text("今日回顾")
                            .font(Palette.title(26))
                            .foregroundStyle(Palette.green)
                        Spacer()
                        if totalCount > 0 {
                            Text("\(totalCount) 项待理")
                                .font(Palette.sans(12.5))
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    .padding(.bottom, 4)

                    ForEach(Array(due.enumerated()), id: \.element.id) { index, entry in
                        let decor = ReviewDecor.plan(.leadingActions, cardWidth: cardWidth)
                        reviewCard(accent: Palette.orange, index: index + 1, label: "已到期", decor: decor) {
                            Text(entry.title)
                                .font(Palette.title(20))
                                .foregroundStyle(Palette.ink)
                                .padding(.trailing, decor.textInset)
                            if !entry.originalText.isEmpty {
                                Text(entry.originalText)
                                    .font(Palette.sans(13))
                                    .foregroundStyle(Palette.muted)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                                    .padding(.trailing, decor.textInset)
                            }
                            HStack(spacing: 8) {
                                ActionButton(title: "打开处理", icon: "arrow.up.right", face: .solid) {
                                    store.open(entry.id, returnTo: .review)
                                }
                            }
                            .padding(.top, 2)
                        }
                    }

                    ForEach(Array(remote.enumerated()), id: \.element.id) { index, card in
                        let isTask = card.kind.hasSuffix("_task")
                        reviewCard(
                            accent: isTask ? Palette.orange : Palette.green,
                            index: due.count + index + 1,
                            label: reviewTitle(card.kind),
                            decor: ReviewDecor.plan(.fullContent, cardWidth: cardWidth)
                        ) {
                            if let insight = card.insight {
                                Text(insight)
                                    .font(Palette.title(20))
                                    .foregroundStyle(Palette.ink)
                                    .lineSpacing(5)
                            }
                            Text(card.reason)
                                .font(Palette.sans(13))
                                .foregroundStyle(Palette.muted)
                                .lineSpacing(4)
                            ForEach(card.items) { citation in
                                HStack(spacing: 10) {
                                    Text(citation.title)
                                        .font(Palette.sans(13.5).weight(.semibold))
                                        .foregroundStyle(Palette.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    BorderedActionPill(
                                        title: isTask ? "补时间" : citation.paragraphId == nil ? "打开记录" : "查看原文",
                                        icon: "arrow.up.right",
                                        primary: isTask
                                    ) {
                                        store.open(
                                            citation.entryId,
                                            tab: citation.paragraphId == nil ? .reading : .snapshot,
                                            anchor: citation.paragraphId,
                                            returnTo: .review
                                        )
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.line.opacity(0.75), lineWidth: 1))
                            }
                            HStack(spacing: 10) {
                                BorderedActionPill(title: "明天再看", icon: nil, primary: false) {
                                    store.actOnReview(card, action: "snooze")
                                }
                                Button("略过") { store.actOnReview(card, action: "dismiss") }
                                    .buttonStyle(.plain)
                                    .font(Palette.sans(12))
                                    .foregroundStyle(Palette.muted)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                    .pointer()
                            }
                            .padding(.top, 2)
                        }
                    }

                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, entry in
                        let decor = ReviewDecor.plan(.leadingActions, cardWidth: cardWidth)
                        reviewCard(
                            accent: Palette.orange,
                            index: due.count + remote.count + index + 1,
                            label: entry.reminder?.status == .proposed ? "时间待确认" : "还没有日期",
                            decor: decor
                        ) {
                            Text(entry.title)
                                .font(Palette.title(20))
                                .foregroundStyle(Palette.ink)
                                .padding(.trailing, decor.textInset)
                            Text(entry.originalText)
                                .font(Palette.sans(13))
                                .foregroundStyle(Palette.muted)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .padding(.trailing, decor.textInset)
                            HStack(spacing: 10) {
                                BorderedActionPill(title: "补时间", icon: nil, primary: true) {
                                    store.open(entry.id, returnTo: .review)
                                }
                                BorderedActionPill(title: "明天再看", icon: nil, primary: false) {
                                    store.snoozeReview(entry)
                                }
                            }
                            .padding(.top, 2)
                        }
                    }

                    if let (idea, article, evidence) = association {
                        reviewCard(
                            accent: Palette.green,
                            index: due.count + remote.count + cards.count + 1,
                            label: "关联发现",
                            decor: ReviewDecor.plan(.noRoom, cardWidth: cardWidth)
                        ) {
                            Text(idea.title)
                                .font(Palette.title(20))
                                .foregroundStyle(Palette.ink)
                            Text("这条想法与《\(article.title)》的原文共享线索。")
                                .font(Palette.sans(13))
                                .foregroundStyle(Palette.muted)
                            Text(evidence.quote)
                                .font(Palette.sans(13.5))
                                .foregroundStyle(Palette.ink)
                                .lineSpacing(5)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .textSelection(.enabled)
                            HStack(spacing: 10) {
                                BorderedActionPill(title: "打开想法", icon: "arrow.up.right", primary: false) {
                                    store.open(idea.id, returnTo: .review)
                                }
                                BorderedActionPill(title: "查看原文段落", icon: "arrow.up.right", primary: false) {
                                    store.open(article.id, tab: .snapshot, anchor: evidence.paragraphId, returnTo: .review)
                                }
                                Spacer()
                                Button("略过这条关联") { store.skipAssociation() }
                                    .buttonStyle(.plain)
                                    .font(Palette.sans(12))
                                    .foregroundStyle(Palette.muted)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                    .pointer()
                            }
                            .padding(.top, 2)
                        }
                    } else if due.isEmpty && remote.isEmpty && cards.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 28, weight: .light))
                                .foregroundStyle(Palette.green.opacity(0.75))
                            Text(store.library.settings.showReview ? "今日案头已清，安心阅读吧。" : "每日回顾已关闭")
                                .font(Palette.title(22))
                                .foregroundStyle(Palette.green)
                            Text("到期事项、无日期任务与跨条关联发现会在这里出现。")
                                .font(Palette.sans(13))
                                .foregroundStyle(Palette.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 64)
                        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line.opacity(0.75), lineWidth: 1))
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 40)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity, alignment: .center)
                .paperScrollbars()
            }
            }
        }
        .background(Palette.paper)
        .task { await store.loadReview() }
    }

    private func reviewTitle(_ kind: String) -> String {
        switch kind {
        case "relation": "关联发现"
        case "unconfirmed_task": "时间待确认"
        case "undated_task": "还没有日期"
        default: "值得重读"
        }
    }

    private func reviewCard<Content: View>(
        accent: Color,
        index: Int,
        label: String,
        decor: ReviewDecor,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 6, height: 6)
                Text(String(format: "%02d · %@", index, label))
                    .font(Palette.sans(11.5).weight(.semibold))
                    .foregroundStyle(accent == Palette.orange ? Palette.rust : Palette.green)
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                if decor.gradient {
                    LinearGradient(colors: [Palette.elevated, Palette.cardFade], startPoint: .top, endPoint: .bottom)
                } else {
                    Palette.elevated
                }
                if let hills = decor.hills { DistantHills(size: hills, sun: decor.sun) }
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
        if !store.searchHits.isEmpty {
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

    private var blank: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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

                            if let answer = store.searchAnswer {
                                answerCard(answer)
                            }

                            if store.searchedKnowledge && !store.asking {
                                knowledgeResultsSection
                            }

                            if !liveHits.isEmpty {
                                relatedPagesSection(liveHits)
                            } else if !store.searchQuery.isEmpty && store.searchAnswer == nil && !store.searchedKnowledge && !store.asking {
                                VStack(spacing: 6) {
                                    Text("没有找到匹配的旧页")
                                        .font(Palette.title(18))
                                        .foregroundStyle(Palette.green)
                                    Text(store.api == nil ? "换个关键词再试。" : "可按 ⌘↵ 向资料库提问，或换个关键词再试。")
                                        .font(Palette.sans(12.5))
                                        .foregroundStyle(Palette.muted)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 26)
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
                            let text = answer.questionId == nil ? evidence.map(\.quote).joined(separator: "\n\n") : answer.text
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
                            quote: entry.listPreview ?? entry.subtitle
                        )
                        SeekResultRow(citation: citation, focused: idx == 0) {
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
                    .foregroundStyle(Palette.rust)
                    .padding(.horizontal, 6)
                    .frame(height: 19)
                    .background(Palette.warm, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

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
    let focused: Bool
    let action: () -> Void
    @State private var hovered = false

    private var highlighted: Bool { focused || hovered }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: citation.paragraphId == nil ? "lightbulb" : "book")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.green)
                        .frame(width: 26, height: 26)
                        .background(highlighted ? Palette.elevated : Palette.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))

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
                        Text(citation.quote)
                            .font(Palette.sans(12))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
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
                        .foregroundStyle(Palette.orange)
                    Spacer()
                    ActionButton(title: "连接服务器", face: .line) {
                        dismiss()
                        store.openSettingsOverlay(tab: .sync)
                    }
                }
                .padding(10)
                .background(Palette.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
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
                if !capability.available { Text(capability.reason ?? "该目标当前不可写入。").foregroundStyle(Palette.orange) }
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
            if let error = item.error { Text(error).foregroundStyle(Palette.orange).font(Palette.sans(12)) }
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
