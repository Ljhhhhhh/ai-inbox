import SwiftUI

/// 放进知识库前看一眼：内容、写到哪儿、文件会怎么改。点「放进去」之前什么都不写。
struct CurationPage: View {
    let model: HomeModel
    var sync: SyncModel?
    let open: (HomeRoute) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var session: CurationSession
    @State private var editing = false
    @State private var diffOpen = false
    @State private var withdrawing = false

    init(model: HomeModel, sync: SyncModel?, source: CurationSource, open: @escaping (HomeRoute) -> Void) {
        self.model = model
        self.sync = sync
        self.open = open
        _session = State(initialValue: CurationSession(source: source, assistant: sync?.assistant, defaults: model.local))
    }

    private var gate: ServerGate { ServerGate.of(sync?.status) }
    private var item: InboxItem? { session.source.itemID.flatMap(model.item) }
    private var storedOnly: Bool { item?.processing == .storageOnly || item?.processing == .needsConfirmation }
    private var notice: String? { CurationText.notice(gate, storedOnly: storedOnly) }
    /// 只读缓存可以看，发请求要连得上。
    private var connected: Bool { notice == nil }
    /// 有草稿或读到了目标，才有东西可选可点。
    private var actionable: Bool { session.draft != nil || connected && session.targets != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(CurationText.title(session.draft?.status)).tideFont(22, .semibold).foregroundStyle(Tide.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("curate.title")
                noticeBlock
                content
                if actionable {
                    targetList
                    preview
                }
                // 连不上的原因上面已经说了，不再叠一条报错。
                if let problem = session.problem, connected {
                    Text(problem).tideFont(13.5).foregroundStyle(Tide.rust).padding(.top, 10)
                        .accessibilityIdentifier("curate.problem")
                }
                if actionable {
                    actions
                } else if connected && session.loaded {
                    TidePill(title: "再读一次", primary: false) { Task { await session.load() } }
                        .padding(.top, 14)
                        .accessibilityIdentifier("curate.reload")
                }
            }
            .padding(Tide.pageMargin)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("知识库")
        .navigationBarTitleDisplayMode(.inline)
        .pageToast(model)
        .task(id: connected) { await session.load() }
        .task(id: session.draft?.status) {
            while !Task.isCancelled && CurationText.running(session.draft?.status) {
                try? await Task.sleep(for: .seconds(2.5))
                if Task.isCancelled { return }
                await session.refresh()
            }
        }
        .confirmationDialog("撤回知识库里的副本？在知识库里改过的文件会保留。", isPresented: $withdrawing,
                            titleVisibility: .visible) {
            Button("撤回副本", role: .destructive) { Task { await session.withdraw() } }
            Button("先留着", role: .cancel) {}
        }
    }

    @ViewBuilder private var noticeBlock: some View {
        if let notice {
            VStack(alignment: .leading, spacing: 8) {
                Text(notice).tideFont(14).foregroundStyle(Tide.body).accessibilityIdentifier("curate.notice")
                if storedOnly {
                    TidePill(title: "回记录里看看", primary: false) { dismiss() }
                } else if gate == .unpaired || gate == .reconnect, sync != nil {
                    TidePill(title: "连接服务器", primary: false) { open(.connect) }
                } else if gate == .notAuthorized {
                    TidePill(title: "去设置", primary: false) { open(.settings) }
                }
            }
            .padding(.top, 12)
        }
    }

    // MARK: 内容

    @ViewBuilder private var content: some View {
        if let draft = session.draft {
            if editing && session.changeable {
                VStack(alignment: .leading, spacing: 8) {
                    field("标题", Binding(get: { session.title }, set: { session.edit(title: $0) }), id: "curate.name")
                    field("要写入的内容", Binding(get: { session.text }, set: { session.edit(text: $0) }), id: "curate.text")
                    link("看修改后的内容") { editing = false }
                }
                .padding(.top, 16)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    let title = session.changeable ? session.title : draft.title
                    if !title.isEmpty { Text(title).tideFont(20, .medium).foregroundStyle(Tide.ink) }
                    Text(session.changeable ? session.text : draft.text).tideFont(16).foregroundStyle(Tide.body)
                        .lineSpacing(5).textSelection(.enabled)
                        .accessibilityIdentifier("curate.body")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                // 自己的原话放薄荷卡，别处摘来的放雾灰卡。
                .background(userWords ? Tide.mint : Tide.field,
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.top, 16)
                if session.changeable {
                    link("改几个字") { editing = true }.accessibilityIdentifier("curate.edit")
                }
            }
        } else if session.loaded && connected && session.targets != nil {
            Text("先选写到哪儿。服务器把要写的内容摘出来给你看，这一步不写任何文件。")
                .tideFont(15).foregroundStyle(Tide.body).padding(.top, 14)
        }
    }

    private var userWords: Bool {
        if case .record = session.source { return item.map { $0.kind != .article } ?? false }
        return false
    }

    private func field(_ label: String, _ value: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).tideFont(12.5).foregroundStyle(Tide.sub)
            TextField(label, text: value, axis: .vertical)
                .tideFont(16)
                .foregroundStyle(Tide.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Tide.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityIdentifier(id)
        }
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).tideFont(14.5, .medium).foregroundStyle(Tide.teal).frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }

    // MARK: 写到哪儿

    @ViewBuilder private var targetList: some View {
        if let targets = session.targets {
            Text("写到").tideFont(13, .semibold).foregroundStyle(Tide.teal)
                .padding(.top, 20).padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            if targets.isEmpty {
                Text("服务器上还没连接知识库。").tideFont(15).foregroundStyle(Tide.body)
                    .accessibilityIdentifier("curate.none")
            } else {
                TideGroup {
                    ForEach(Array(targets.enumerated()), id: \.element.id) { index, target in
                        if index > 0 { Tide.line.frame(height: 1).padding(.leading, 16) }
                        row(target)
                    }
                }
            }
        }
    }

    private func row(_ target: KnowledgeTargetInfo) -> some View {
        let write = session.draft?.writes.first { $0.target == target.target }
        let chosen = session.selected.contains(target.target)
        let path = write?.reference
            ?? (session.previewed && chosen ? session.draft?.previews.first { $0.target == target.target }?.path : nil)
        let detail = path ?? (!target.writable ? target.reason ?? "还没连接" : target.location ?? "")
        let state = write.flatMap { !session.changeable || $0.errorMessage != nil ? $0 : nil }
        let label =
            HStack(alignment: .top, spacing: 12) {
                Circle().fill(chosen ? Tide.teal : Tide.grab).frame(width: 9, height: 9).padding(.top, 7)
                VStack(alignment: .leading, spacing: 3) {
                    Text(target.label).tideFont(15, .medium).foregroundStyle(Tide.ink)
                    if !detail.isEmpty { Text(detail).tideFont(13.5).foregroundStyle(Tide.sub) }
                    if let state {
                        Text(CurationText.write(state)).tideFont(13.5)
                            .foregroundStyle(["failed", "conflict"].contains(state.status) ? Tide.rust : Tide.sub)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .contentShape(Rectangle())
        // 确认过以后只是结果，不做成按不动的钮，免得整行发灰看不清。
        return Group {
            if session.changeable {
                Button { session.choose(target.target, !chosen) } label: { label }
                    .buttonStyle(.plain)
                    .disabled(!target.writable || session.working)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
            } else {
                label.accessibilityElement(children: .combine)
            }
        }
        .accessibilityIdentifier("curate.target." + target.target)
    }

    @ViewBuilder private var preview: some View {
        if session.previewed, let draft = session.draft {
            link(diffOpen ? "收起预览" : "看来源和文件预览") { diffOpen.toggle() }
                .accessibilityIdentifier("curate.diffToggle")
            if diffOpen {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(draft.sources.enumerated()), id: \.offset) { _, source in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.title.isEmpty ? "来源记录" : source.title).tideFont(14.5, .medium)
                                .foregroundStyle(Tide.ink)
                            if !source.quote.isEmpty { Text(source.quote).tideFont(14.5).foregroundStyle(Tide.body) }
                        }
                    }
                    ForEach(draft.previews.filter { session.selected.contains($0.target) }, id: \.target) { one in
                        VStack(alignment: .leading, spacing: 6) {
                            if let path = one.path { Text(path).tideFont(13.5, .semibold).foregroundStyle(Tide.ink) }
                            Text(one.diff.flatMap { $0.isEmpty ? nil : $0 } ?? "没有文件变更可预览。")
                                .tideFont(13).foregroundStyle(Tide.sub).textSelection(.enabled)
                                .accessibilityIdentifier("curate.diff")
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                }
            }
        } else if let draft = session.draft, session.changeable {
            ForEach(draft.previews.filter { $0.errorMessage != nil }, id: \.target) { one in
                Text(one.errorMessage ?? "").tideFont(13.5).foregroundStyle(Tide.rust).padding(.top, 8)
            }
        }
    }

    // MARK: 动作

    @ViewBuilder private var actions: some View {
        if session.changeable {
            HStack(spacing: 10) {
                TidePill(title: "先不放", primary: false, enabled: !session.working, fullWidth: true) {
                    Task {
                        await session.drop()
                        dismiss()
                    }
                }
                .accessibilityIdentifier("curate.drop")
                TidePill(title: session.working ? "正在处理…" : session.previewed ? "放进去" : "核对写入预览",
                         enabled: connected && session.canWrite && !session.working && !editing, fullWidth: true) {
                    Task { if session.previewed { await session.confirm() } else { await session.preview() } }
                }
                .accessibilityIdentifier("curate.primary")
            }
            .padding(.top, 22)
            if connected {
                Text(session.loaded && session.targets != nil && !session.canWrite
                     ? "先选一处能写入的知识库。" : "点「放进去」之前，什么都不会写。")
                    .tideFont(13.5).foregroundStyle(Tide.sub).padding(.top, 12)
            }
        } else if let draft = session.draft {
            if let progress = CurationText.progress(draft.status) {
                Text(progress).tideFont(15)
                    .foregroundStyle(["failed", "partial"].contains(draft.status) ? Tide.rust : Tide.sub)
                    .padding(.top, 16)
                    .accessibilityIdentifier("curate.progress")
            }
            VStack(spacing: 10) {
                if CurationText.canRetry(draft) {
                    TidePill(title: "重试没写成的", enabled: connected && !session.working, fullWidth: true) {
                        Task { await session.retry() }
                    }
                    .accessibilityIdentifier("curate.retry")
                }
                if CurationText.canWithdraw(draft) {
                    TidePill(title: "撤回已写入的副本", primary: false, enabled: connected && !session.working,
                             fullWidth: true) { withdrawing = true }
                        .accessibilityIdentifier("curate.withdraw")
                }
                if draft.status == "withdrawn" {
                    TidePill(title: "再放一次", primary: false, fullWidth: true) { session.startOver() }
                        .accessibilityIdentifier("curate.again")
                }
            }
            .padding(.top, 12)
        }
    }
}
