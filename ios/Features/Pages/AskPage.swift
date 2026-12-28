import SwiftUI

/// 写问题。草稿随打随存，离开再回来还在；发不出去时说清原因。
struct AskPage: View {
    let model: HomeModel
    var sync: SyncModel?
    let scope: AskScope
    var prefill = ""
    let open: (HomeRoute) -> Void
    /// 问出去以后换成回答页，返回时不再回到写问题这一步。
    let replace: (HomeRoute) -> Void
    @State private var draft: AskDrafts.Draft?
    @State private var canReadKnowledge = false
    @State private var sending = false
    @State private var problem: String?
    @FocusState private var writing: Bool

    private static let limit = 2000
    private var gate: ServerGate { ServerGate.of(sync?.status) }

    var body: some View {
        ScrollView {
            if let draft { form(draft) }
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("ask.scroll")
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("问浮标")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard draft == nil else { return }
            draft = AskDrafts(defaults: model.local).opening(scope, prefill: prefill)
            try? await Task.sleep(for: .milliseconds(350))
            writing = true
        }
        .task(id: gate) {
            guard gate == .ready, let assistant = sync?.assistant else { return }
            canReadKnowledge = (try? await assistant.knowledgeTargets())?.contains { $0.reason == nil } == true
        }
    }

    private func form(_ draft: AskDrafts.Draft) -> some View {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tooLong = text.unicodeScalars.count > Self.limit
        return VStack(alignment: .leading, spacing: 14) {
            TextField("想从记录里弄清什么", text: Binding(get: { self.draft?.text ?? "" }, set: edit), axis: .vertical)
                .lineLimit(3...10)
                .tideFont(17)
                .foregroundStyle(Tide.ink)
                .tint(Tide.teal)
                .focused($writing)
                .padding(14)
                .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityIdentifier("ask.text")
            Text(draft.scope.line).tideFont(13).foregroundStyle(Tide.sub).accessibilityIdentifier("ask.scope")
            if canReadKnowledge {
                Toggle(isOn: Binding(get: { self.draft?.includeKnowledge ?? false }, set: { value in
                    self.draft?.includeKnowledge = value
                    keep()
                })) {
                    Text("问的时候也查知识库").tideFont(15).foregroundStyle(Tide.ink)
                }
                .tint(Tide.fill)
            }
            if let notice = gate.askNotice {
                Text(notice).tideFont(13.5).foregroundStyle(Tide.rust).accessibilityIdentifier("ask.notice")
                action
            }
            if tooLong { Text("问题最多 \(Self.limit) 字。").tideFont(13).foregroundStyle(Tide.rust) }
            if let problem { Text(problem).tideFont(13.5).foregroundStyle(Tide.rust) }
            TidePill(title: sending ? "正在发出" : "问浮标", enabled: gate.canAsk && !text.isEmpty && !tooLong && !sending,
                     fullWidth: true) { send() }
                .accessibilityIdentifier("ask.send")
        }
        .padding(Tide.pageMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var action: some View {
        switch gate {
        case .unpaired, .reconnect:
            if sync != nil { TidePill(title: "连接服务器", primary: false) { open(.connect) } }
        case .notAuthorized, .noConsent, .blocked:
            TidePill(title: "去设置", primary: false) { open(.settings) }
        case .ready, .offline:
            EmptyView()
        }
    }

    private func edit(_ text: String) {
        guard var next = draft, next.text != text else { return }
        next.text = text
        // 改过的是另一个问题。
        next.id = UUID()
        draft = next
        problem = nil
        keep()
    }

    private func keep() {
        if let draft { AskDrafts(defaults: model.local).save(draft) }
    }

    private func send() {
        guard let draft, !sending, let assistant = sync?.assistant else { return }
        sending = true
        problem = nil
        // 先把这一版存下，发送途中离开也不丢。
        keep()
        Task {
            defer { sending = false }
            do {
                try await assistant.ask(draft.id, question: draft.text, itemIDs: draft.scope.ids,
                                        includeKnowledge: draft.includeKnowledge && canReadKnowledge)
            } catch {
                problem = (error as? LocalizedError)?.errorDescription ?? "没能发出去，问题还在。"
                await sync?.refresh()
                return
            }
            let drafts = AskDrafts(defaults: model.local)
            drafts.remember(scope: draft.scope, for: draft.id)
            drafts.clear(scoped: draft.scope.ids != nil)
            writing = false
            replace(.answer(draft.id))
        }
    }
}
