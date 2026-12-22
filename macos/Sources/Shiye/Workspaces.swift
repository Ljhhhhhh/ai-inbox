import AppKit
import SwiftUI

struct ReviewView: View {
    @ObservedObject var store: Store

    var body: some View {
        VStack(spacing: 0) {
            PageTitle(title: "今日回顾", caption: Date().formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_Hans"))))
            ScrollView {
                VStack(alignment: .leading, spacing: 25) {
                    let due = store.reviewEntries.filter { $0.reminder?.status == .scheduled }
                    ForEach(due) { entry in
                        HStack {
                            Text("已到期").fontWeight(.semibold).foregroundStyle(Palette.orange)
                            ActionButton(title: entry.title, icon: "arrow.right") { store.open(entry.id) }
                        }
                    }
                    let remote = store.remoteReview
                    ForEach(Array(remote.enumerated()), id: \.element.id) { index, card in
                        reviewRow(index + 1) {
                            Text(reviewTitle(card.kind)).fontWeight(.semibold)
                            if let insight = card.insight { Text(insight).font(Palette.title(24)).lineSpacing(5) }
                            Text(card.reason).foregroundStyle(Palette.muted)
                            ForEach(card.items) { citation in
                                HStack {
                                    Text(citation.title).font(Palette.title(21))
                                    Spacer()
                                    ActionButton(title: card.kind.hasSuffix("_task") ? "补时间" : citation.paragraphId == nil ? "打开记录" : "查看原文", face: .solid) {
                                        store.open(citation.entryId, tab: citation.paragraphId == nil ? .reading : .snapshot, anchor: citation.paragraphId)
                                    }
                                }
                            }
                            HStack {
                                ActionButton(title: "明天再看") { store.actOnReview(card, action: "snooze") }
                                ActionButton(title: "略过", face: .quiet) { store.actOnReview(card, action: "dismiss") }
                            }
                        }
                    }
                    let association = store.association
                    let limit = (association == nil ? 3 : 2) - remote.count
                    let cards = Array(store.localReviewCards.prefix(max(0, limit)))
                    Group {
                        ForEach(Array(cards.enumerated()), id: \.element.id) { index, entry in
                            reviewRow(remote.count + index + 1) {
                                Text(entry.reminder?.status == .proposed ? "时间待确认" : "还没有日期").fontWeight(.semibold)
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(entry.title).font(Palette.title(24))
                                    Spacer()
                                    ActionButton(title: "补时间", face: .solid) { store.open(entry.id) }
                                    ActionButton(title: "明天再看") { store.snoozeReview(entry) }
                                }
                                Text(entry.originalText).foregroundStyle(Palette.muted).textSelection(.enabled)
                            }
                        }
                        if let (idea, article, evidence) = association {
                            reviewRow(cards.count + 1) {
                                Text("关联发现").fontWeight(.semibold)
                                Text(idea.title).font(Palette.title(24))
                                Text("这条想法与《\(article.title)》的原文共享线索。").foregroundStyle(Palette.muted)
                                Text(evidence.quote).font(Palette.sans()).lineSpacing(4).textSelection(.enabled)
                                HStack {
                                    ActionButton(title: "打开语音想法") { store.open(idea.id) }
                                    ActionButton(title: "查看原文段落") { store.open(article.id, tab: .snapshot, anchor: evidence.paragraphId) }
                                    Spacer()
                                    ActionButton(title: "略过这条关联", face: .quiet) { store.skipAssociation() }
                                }
                            }
                        } else if due.isEmpty && remote.isEmpty && cards.isEmpty {
                            EmptyPanel(title: store.library.settings.showReview ? "今天没有新的回顾" : "回顾已关闭",
                                       detail: "到期和无日期事项会在这里出现。")
                        }
                    }
                }
                .padding(.horizontal, 35).padding(.vertical, 32)
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity)
            }
        }.task { await store.loadReview() }
    }

    private func reviewTitle(_ kind: String) -> String {
        switch kind {
        case "relation": "关联发现"
        case "unconfirmed_task": "时间待确认"
        case "undated_task": "还没有日期"
        default: "值得重读"
        }
    }

    private func reviewRow<Content: View>(_ index: Int, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 24) {
            Text(String(format: "%02d", index)).font(Palette.title(31)).foregroundStyle(Palette.orange).frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 15, content: content).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 26)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
    }
}

struct SearchView: View {
    @ObservedObject var store: Store
    @State private var query = ""
    @State private var includeKnowledge = false
    @FocusState private var focused: Bool

    var body: some View {
        let answer = store.searchAnswer
        let evidence = (answer?.citations ?? store.searchHits).filter { cite in
            store.library.entries.first { $0.id == cite.entryId }.map { !$0.deleted } ?? (store.api != nil)
        }
        VStack(spacing: 0) {
            PageTitle(title: "搜索与问答")
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 23) {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(Palette.green)
                            TextField("搜索记录，或点「问资料库」提问…", text: $query)
                                .textFieldStyle(.plain).focused($focused).onSubmit { search(answer: false) }
                                .accessibilityIdentifier("search-query")
                            ActionButton(title: "搜索", icon: "arrow.right", face: .quiet) { search(answer: false) }
                                .labelStyle(.iconOnly).disabled(blank || store.asking)
                        }
                        .padding(11).background(Palette.parchment, in: RoundedRectangle(cornerRadius: 12))
                        if store.api != nil {
                            Toggle("本次问答也查找外部知识库", isOn: $includeKnowledge)
                                .pointer().disabled(store.asking)
                        }
                        HStack {
                            ActionButton(title: "搜索记录", face: .line) { search(answer: false) }.disabled(blank || store.asking)
                            ActionButton(title: "问资料库", face: .solid) { search(answer: true) }.disabled(blank || store.asking)
                            if store.api != nil {
                                ActionButton(title: "查找知识库", face: .line) {
                                    Task { await store.retrieve(query, answer: false, externalKnowledge: true) }
                                }.disabled(blank || store.asking)
                                PaperMenu(title: "问答历史") {
                                    if store.remoteQuestionIds.isEmpty { Text("暂无历史") }
                                    ForEach(store.remoteQuestionIds, id: \.self) { id in
                                        Button("问答 " + String(id.wire.prefix(8))) {
                                            Task { await store.openQuestion(id); query = store.searchQuery }
                                        }
                                    }
                                }
                            }
                        }
                        if store.asking {
                            ProgressView("正在查找依据…").controlSize(.small)
                        }
                        if let answer {
                            Text(answer.text).font(Palette.title(24)).lineSpacing(7).textSelection(.enabled)
                            ForEach(Array((answer.points ?? []).enumerated()), id: \.offset) { _, point in
                                Text(point).lineSpacing(4).textSelection(.enabled)
                            }
                            Rectangle().fill(Palette.line).frame(height: 1)
                            HStack {
                                Text(answer.scope ?? "找到 \(evidence.count) 个片段。").font(Palette.sans(13)).foregroundStyle(Palette.muted)
                                Spacer()
                                if store.api == nil {
                                    ActionButton(title: "去配对", face: .line) { store.navigate(.settings) }
                                }
                            }
                            if store.api == nil && !evidence.isEmpty {
                                ForEach(evidence) { citation in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(citation.source + " · " + citation.title).font(Palette.title(17))
                                        Text(citation.quote).font(Palette.sans(13.5)).foregroundStyle(Palette.muted).lineSpacing(5)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 10))
                                }
                            }
                            ActionButton(title: "精选到知识库", face: .solid) {
                                let text = answer.questionId == nil ? evidence.map(\.quote).joined(separator: "\n\n") : answer.text
                                store.stageExcerpt(text: text, citations: evidence, questionId: answer.questionId)
                            }.disabled(evidence.isEmpty)
                        } else if store.searchedKnowledge && !store.asking {
                            Text(store.knowledgeMatches.isEmpty ? "没有找到匹配的知识片段。" : "找到 \(store.knowledgeMatches.count) 个知识片段。")
                                .font(Palette.title(23))
                            ForEach(store.knowledgeMatches) { result in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(result.title).font(Palette.title(18))
                                    Text(result.target.label + " · " + result.path).font(Palette.sans(12)).foregroundStyle(Palette.muted)
                                    Text(result.snippet).textSelection(.enabled)
                                }
                            }
                            ForEach(store.knowledgeUnavailable, id: \.self) { reason in
                                Text(reason).foregroundStyle(Palette.muted)
                            }
                        } else if !store.searchQuery.isEmpty && !store.asking {
                            Text(evidence.isEmpty ? "没有找到匹配的记录。" : "找到 \(evidence.count) 个本机匹配片段。")
                                .font(Palette.title(23))
                            ForEach(evidence) { citation in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(citation.source).font(Palette.sans(11.5)).foregroundStyle(Palette.muted)
                                    Text(citation.title).font(Palette.title(18))
                                    Text(citation.quote).font(Palette.sans(13.5)).lineSpacing(5).textSelection(.enabled)
                                    ActionButton(title: "打开记录", icon: "arrow.right", face: .quiet) {
                                        let tab: Store.DetailTab = citation.paragraphId?.hasPrefix("message-") == true ? .discussion : citation.paragraphId == nil ? .reading : .snapshot
                                        store.open(citation.entryId, tab: tab, anchor: citation.paragraphId)
                                    }
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }.padding(28).frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 19) {
                        Text("原始依据").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                        if evidence.isEmpty && (answer?.knowledge ?? []).isEmpty {
                            Text("引用会显示在这里。").font(Palette.sans(13)).foregroundStyle(Palette.muted)
                        }
                        ForEach(evidence) { citation in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(citation.source).font(Palette.sans(11)).foregroundStyle(Palette.muted)
                                Text(citation.title).font(Palette.title(18))
                                Text(citation.quote).font(Palette.sans(13)).lineSpacing(5).textSelection(.enabled)
                                ActionButton(title: "打开记录", icon: "arrow.right", face: .quiet) {
                                    // 提炼和附件引用没有段落位置，打开记录本身，不跳到空的原文页
                                    let tab: Store.DetailTab = citation.paragraphId?.hasPrefix("message-") == true ? .discussion : citation.paragraphId == nil ? .reading : .snapshot
                                    if store.entries.contains(where: { $0.id == citation.entryId }) {
                                        store.open(citation.entryId, tab: tab, anchor: citation.paragraphId)
                                    } else {
                                        Task {
                                            await store.sync()
                                            store.open(citation.entryId, tab: tab, anchor: citation.paragraphId)
                                        }
                                    }
                                }
                                Rectangle().fill(Palette.line).frame(height: 1)
                            }
                        }
                        ForEach(answer?.knowledge ?? []) { citation in
                            VStack(alignment: .leading, spacing: 10) {
                                Text("[\(citation.id)] \(citation.path)").font(Palette.sans(11))
                                    .foregroundStyle(Palette.muted).textSelection(.enabled)
                                Text(citation.title).font(Palette.title(18))
                                Text(citation.quote).font(Palette.sans(13)).lineSpacing(5).textSelection(.enabled)
                                Rectangle().fill(Palette.line).frame(height: 1)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
                }
                .frame(width: 300).background(Palette.parchment)
            }
        }
        .task {
            query = store.searchQuery
            focused = true
            await store.loadQuestionHistory()
        }
    }

    private var blank: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private func search(answer: Bool) {
        let useKnowledge = answer && includeKnowledge
        includeKnowledge = false
        Task { await store.retrieve(query, answer: answer, includeKnowledge: useKnowledge) }
    }
}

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
                    Text("当前仅本机模式：配对服务器后才可预览目标差异并写入外部知识库。")
                        .font(Palette.sans(12.5))
                        .foregroundStyle(Palette.orange)
                    Spacer()
                    ActionButton(title: "去配对", face: .line) {
                        dismiss()
                        store.navigate(.settings)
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
                ScrollView { Text(diff).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8) }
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
