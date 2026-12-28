import SwiftUI

/// 一个问题的回答。编号出处能回到记录、段落或消息；依据不足时只说查到什么、还缺什么。
struct AnswerPage: View {
    let model: HomeModel
    var sync: SyncModel?
    var player: AudioPlayer?
    let id: UUID
    let open: (HomeRoute) -> Void
    let replace: (HomeRoute) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var question: AskedQuestion?
    @State private var loaded = false
    @State private var selected: Int?
    @State private var working = false
    @State private var confirming = false
    @State private var todo: UUID?
    /// 重试以后重新跟着看。
    @State private var attempt = 0

    private var gate: ServerGate { ServerGate.of(sync?.status) }
    private var todoKey: String { "ask.todo." + id.uuidString }

    var body: some View {
        ScrollView {
            if let question {
                content(question)
            } else if loaded {
                TideState(glyph: .search, title: "这个问题不在了", detail: "它可能已经删掉。返回查找页看看其他的。")
                    .padding(Tide.pageMargin)
            }
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("回答")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if question != nil {
                Button("删除") { confirming = true }.accessibilityIdentifier("answer.delete")
            }
        }
        .confirmationDialog("删掉这个问题和回答？记录不受影响。", isPresented: $confirming, titleVisibility: .visible) {
            Button("删掉", role: .destructive) { remove() }
            Button("留着", role: .cancel) {}
        }
        .pageToast(model)
        .onAppear { todo = model.local.string(forKey: todoKey).flatMap(UUID.init) }
        .task(id: attempt) { await follow() }
    }

    // MARK: 取回答

    private func reload() async {
        question = (try? await sync?.assistant?.questions())?.first { $0.id == id }
        loaded = true
    }

    /// 先给手机上有的；再向服务器取。还没答完就隔一会再看，离开页面即停。
    private func follow() async {
        await reload()
        guard let assistant = sync?.assistant else { return }
        while !Task.isCancelled {
            if question?.status == "waiting" { await sync?.syncQuietly() }
            if gate.canSearchOnline { _ = try? await assistant.refreshQuestion(id) }
            await reload()
            guard let status = question?.status, AskText.stillRunning(status) else { return }
            try? await Task.sleep(for: .seconds(gate == .ready ? 3 : 10))
            await sync?.refresh()
        }
    }

    // MARK: 页面

    private func content(_ question: AskedQuestion) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(question.question).tideFont(21, .semibold).foregroundStyle(Tide.ink)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            if let state = AskText.waiting(question, gate: gate) {
                waiting(question, state.title, state.detail)
            } else {
                answered(question)
            }
        }
        .padding(Tide.pageMargin)
        .padding(.bottom, 80)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func waiting(_ question: AskedQuestion, _ title: String, _ detail: String) -> some View {
        let status = question.status
        VStack(alignment: .leading, spacing: 10) {
            Text(title).tideFont(17, .semibold).foregroundStyle(Tide.ink).accessibilityIdentifier("answer.state")
            if !detail.isEmpty { Text(detail).tideFont(14).foregroundStyle(Tide.sub) }
            if AskText.stillRunning(status) && status != "waiting" && gate == .ready {
                ProgressView().tint(Tide.teal).padding(.top, 4)
            }
            if status == "failed" || status == "cancelled" {
                TidePill(title: "再试一次", enabled: gate.canAsk && !working, fullWidth: true) { retry() }
                    .accessibilityIdentifier("answer.retry")
                rephrase
            } else if status == "invalidated" {
                TidePill(title: "重新问一次", enabled: gate.canAsk && !working, fullWidth: true) { askAgain(question) }
                    .accessibilityIdentifier("answer.again")
                rephrase
            }
            if gate == .unpaired || gate == .reconnect, sync != nil {
                TidePill(title: "连接服务器", primary: false) { open(.connect) }
            } else if gate == .noConsent || gate == .notAuthorized {
                TidePill(title: "去设置", primary: false) { open(.settings) }
            }
        }
        .padding(.top, 22)
    }

    private var rephrase: some View {
        TidePill(title: "换个问法", primary: false, fullWidth: true) {
            open(.ask(AskDrafts(defaults: model.local).scope(for: id), prefill: question?.question ?? ""))
        }
        .accessibilityIdentifier("answer.rephrase")
    }

    @ViewBuilder private func answered(_ question: AskedQuestion) -> some View {
        if let scope = question.readScope, !scope.isEmpty {
            Text(scope).tideFont(13).foregroundStyle(Tide.sub).padding(.top, 8)
        }
        let grounded = question.grounded != false && !question.citations.isEmpty
        if grounded {
            if let answer = question.answer { words(answer, question, lead: true).padding(.top, 20) }
            card(question)
            let inferred = question.points.filter(\.isInference)
            if !inferred.isEmpty {
                heading("以下是浮标的推测")
                ForEach(Array(inferred.enumerated()), id: \.offset) { _, point in
                    Text(point.text).tideFont(16).foregroundStyle(Tide.body).lineSpacing(4)
                        .padding(.top, 6).textSelection(.enabled)
                }
            }
            if let gap = question.gap, !gap.isEmpty {
                heading("还缺的")
                Text(gap).tideFont(16).foregroundStyle(Tide.body).padding(.top, 6)
            }
            sources(question)
            if sync?.assistant != nil, question.status == "succeeded" {
                TidePill(title: "放进知识库", primary: false) { open(.curate(.answer(question.id))) }
                    .padding(.top, 20)
                    .accessibilityIdentifier("answer.curate")
            }
        } else {
            Text("记录里答不上来").tideFont(20, .semibold).foregroundStyle(Tide.ink)
                .padding(.top, 22)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("answer.state")
            if !question.citations.isEmpty {
                heading("查到的")
                if let answer = question.answer, !answer.isEmpty { words(answer, question, lead: false).padding(.top, 6) }
                card(question)
                sources(question)
            }
            heading("还缺的")
            Text(question.gap.flatMap { $0.isEmpty ? nil : $0 } ?? "现有记录里没有足够的依据。")
                .tideFont(16).foregroundStyle(Tide.body).padding(.top, 6)
                .accessibilityIdentifier("answer.gap")
            todoButton(question).padding(.top, 24)
        }
        rephrase.padding(.top, 14)
    }

    private func heading(_ text: String) -> some View {
        Text(text).tideFont(13, .semibold).foregroundStyle(Tide.teal)
            .padding(.top, 24)
            .accessibilityAddTraits(.isHeader)
    }

    /// 答案里的 [1] 做成能点的编号。
    private func words(_ answer: String, _ question: AskedQuestion, lead: Bool) -> some View {
        Text(Self.marked(answer, numbers: Set(question.citations.map(\.number))))
            .tideFont(lead ? 17.5 : 16, lead ? .medium : .regular)
            .foregroundStyle(lead ? Tide.ink : Tide.body)
            .tint(Tide.teal)
            .lineSpacing(6)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "fubiao-cite", let number = url.host.flatMap(Int.init) else { return .systemAction }
                selected = selected == number ? nil : number
                return .handled
            })
            .accessibilityIdentifier("answer.text")
    }

    static func marked(_ answer: String, numbers: Set<Int>) -> AttributedString {
        var out = AttributedString()
        var rest = Substring(answer)
        while let match = rest.firstMatch(of: #/\[(\d+)\]/#) {
            out += AttributedString(String(rest[..<match.range.lowerBound]))
            if let number = Int(match.1), numbers.contains(number) {
                var badge = AttributedString("\u{202F}\(number)\u{202F}")
                badge.link = URL(string: "fubiao-cite://\(number)")
                badge.backgroundColor = Tide.mint
                badge.inlinePresentationIntent = .stronglyEmphasized
                out += AttributedString("\u{2060}") + badge
            }
            rest = rest[match.range.upperBound...]
        }
        return out + AttributedString(String(rest))
    }

    /// 出处一排：正文里的编号小，这里的好按。
    private func sources(_ question: AskedQuestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("出处")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(question.citations, id: \.number) { citation in
                        let chosen = selected == citation.number
                        Button { selected = chosen ? nil : citation.number } label: {
                            Text("\(citation.number)").tideFont(13, .semibold)
                                .foregroundStyle(chosen ? Tide.onFill : Tide.teal)
                                .frame(minWidth: 26, minHeight: 26)
                                .background(chosen ? Tide.fill : Tide.mint, in: Circle())
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("出处 \(citation.number)，\(citation.title)")
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityIdentifier("answer.source.\(citation.number)")
                    }
                }
            }
        }
    }

    @ViewBuilder private func card(_ question: AskedQuestion) -> some View {
        if let citation = question.citations.first(where: { $0.number == selected }) {
            let item = citation.itemID.flatMap(model.item)
            VStack(alignment: .leading, spacing: 8) {
                Text("\(citation.number) · \(AskText.sourceLabel(citation))")
                    .tideFont(12.5, .semibold).foregroundStyle(Tide.teal)
                if !citation.quote.isEmpty {
                    let original = !citation.fromKnowledge && citation.field != "analysis"
                    Text(original ? "“\(citation.quote)”" : citation.quote)
                        .tideFont(15).foregroundStyle(Tide.body).textSelection(.enabled)
                        .accessibilityIdentifier("answer.quote")
                }
                let title = [citation.title, item.map { model.dates.headline($0.createdAt) + " 记的" } ?? ""]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                if !title.isEmpty { Text(title).tideFont(12.5).foregroundStyle(Tide.sub) }
                if let item {
                    let target = HitTarget.of(paragraphID: citation.paragraphID, messageID: citation.messageID)
                    if citation.field == "transcript", let player, item.attachments.contains(where: { $0.kind == .audio }) {
                        CardButton(title: "听原话") { Task { await player.play(itemID: item.id, in: model) } }
                    }
                    CardButton(title: target == .record ? "打开这页" : "看这一段") {
                        open(HomeRoute(item: item.id, target: target))
                    }
                    .accessibilityIdentifier("answer.open")
                } else if !citation.fromKnowledge {
                    Text("这条记录现在不在这台手机里。").tideFont(13).foregroundStyle(Tide.sub)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tide.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.top, 14)
        }
    }

    /// 点了才记，记过一次就改成去看它。
    @ViewBuilder private func todoButton(_ question: AskedQuestion) -> some View {
        if let todo, model.item(todo) != nil {
            TidePill(title: "看看这条待办", fullWidth: true) { open(.detail(todo)) }
        } else {
            TidePill(title: "记成待办", enabled: !working, fullWidth: true) {
                working = true
                let new = todo ?? UUID()
                todo = new
                model.local.set(new.uuidString, forKey: todoKey)
                Task {
                    await model.captureTask(id: new, text: AskText.todoTitle(question.question))
                    working = false
                }
            }
            .accessibilityIdentifier("answer.todo")
        }
    }

    // MARK: 动作

    private func retry() {
        perform("没能重试，问题还在。") { try await $0.retryQuestion(id) }
    }

    /// 旧答案已失效：用同样的范围问一个新的。
    private func askAgain(_ question: AskedQuestion) {
        let new = UUID()
        let scope = AskDrafts(defaults: model.local).scope(for: id)
        perform("没能重新问，请再试一次。") {
            try await $0.ask(new, question: question.question, itemIDs: scope.ids, includeKnowledge: false)
            await MainActor.run {
                AskDrafts(defaults: model.local).remember(scope: scope, for: new)
                replace(.answer(new))
            }
        }
    }

    private func remove() {
        perform("没能删掉，请再试一次。") {
            try await $0.deleteQuestion(id)
            await MainActor.run { dismiss() }
        }
    }

    private func perform(_ failure: String, _ work: @escaping @Sendable (any InboxAssistant) async throws -> Void) {
        guard !working, let assistant = sync?.assistant else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await work(assistant)
                selected = nil
                attempt += 1
            } catch {
                model.fail((error as? LocalizedError)?.errorDescription ?? failure)
            }
        }
    }
}

/// 薄荷底卡片里的次要按钮：垫纸色，免得和卡片糊在一起。
struct CardButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).tideFont(14.5, .medium).foregroundStyle(Tide.teal)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
        }
        .buttonStyle(TidePressStyle(base: Tide.paper))
    }
}
