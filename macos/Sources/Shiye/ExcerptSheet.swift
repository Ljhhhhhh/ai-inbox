import SwiftUI

/// 写入知识库走到哪一步了。只按本机记下的事实说。
enum ExcerptProgress: Equatable {
    /// 确认已记在本机，还没交给服务器。
    case queued
    case writing
    case written
    case failed(String)
    /// 服务器没收下这次确认，要重新核对。
    case rejected(String)
    /// 目标库里那份改过了，没有覆盖。
    case conflict

    static func of(_ stored: Excerpt?, pending: Bool) -> ExcerptProgress {
        guard let stored else { return .queued }
        if stored.writeStatus == "conflict" { return .conflict }
        if stored.status == "needs_preview" { return .rejected(stored.error ?? "需要重新核对。") }
        if stored.writeStatus == "failed" || stored.status == "failed" || stored.status == "partial" {
            return .failed(stored.error ?? "目标库没有收下。")
        }
        if stored.writeStatus == "written" || stored.status == "synced" { return .written }
        return pending ? .queued : .writing
    }
}

/// 精选到知识库：选内容和地方，看清会改什么，确认后才写。
struct ExcerptView: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var item: Excerpt
    @State private var step = Step.choose
    @State private var comparing = false
    @State private var approvedText: String?
    @State private var approvedTarget: KnowledgeTarget?

    enum Step { case choose, preview, status }

    init(store: Store, initial: Excerpt, step: Step = .choose) {
        self.store = store
        _item = State(initialValue: initial)
        _step = State(initialValue: step)
        if step == .preview {
            _approvedText = State(initialValue: initial.text)
            _approvedTarget = State(initialValue: initial.target)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch step {
            case .choose: choose
            case .preview: preview
            case .status: status
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 440)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .interactiveDismissDisabled()
    }

    private var ready: Bool {
        approvedText == item.text && approvedTarget == item.target && item.hash != nil && item.error == nil && item.version != nil
    }

    private var titles: [String] {
        var seen = Set<String>()
        return item.citations.map(\.title).filter { seen.insert($0).inserted }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.ui(18, .semibold)).accessibilityAddTraits(.isHeader)
    }

    /// 去掉差异格式自带的文件名和行号，只留内容；隔开的两处之间放省略号。
    static func changedLines(_ diff: String) -> [Substring] {
        var lines = diff.split(separator: "\n", omittingEmptySubsequences: false)[...]
        if lines.first?.hasPrefix("--- ") == true, lines.dropFirst().first?.hasPrefix("+++ ") == true { lines = lines.dropFirst(2) }
        if lines.first?.hasPrefix("@@") == true { lines = lines.dropFirst() }
        if lines.last?.isEmpty == true { lines = lines.dropLast() }
        return lines.map { $0.hasPrefix("@@") ? "…" : $0 }
    }

    // MARK: - 第一步

    @ViewBuilder private var choose: some View {
        title("精选到知识库")
        TextEditor(text: $item.text)
            .font(.writing(14))
            .lineSpacing(5)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(height: 108)
            .background(Palette.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityLabel("拟写入的摘录")
            .padding(.top, 12)
        Text(titles.count == 1 ? "来自「\(titles[0])」" : "来自 \(titles.count) 条记录：" + titles.joined(separator: "、"))
            .font(.ui(12)).foregroundStyle(Palette.sub).lineLimit(2)
            .padding(.top, 6)
        Text("写到哪里").font(.ui(13.5, .semibold)).padding(.top, 16).padding(.bottom, 8)
        VStack(spacing: 0) {
            ForEach(Array(KnowledgeTarget.allCases.enumerated()), id: \.element) { index, target in
                targetRow(target, first: index == 0)
            }
        }
        .rowGroup()
        if store.api == nil {
            HStack(spacing: 10) {
                Text("连接服务器后，才能看到会改什么，再写进知识库。")
                    .font(.ui(12.5)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                ActionButton(title: "连接服务器", height: .small) {
                    dismiss()
                    store.openSettingsOverlay(tab: .sync)
                }
            }
            .padding(.top, 12)
        }
        if let error = item.error { FailureLabel(error, size: 12).padding(.top, 10) }
        HStack(spacing: 8) {
            Spacer()
            ActionButton(title: "取消", face: .quiet) { if store.cancelExcerpt(item) { dismiss() } }
                .keyboardShortcut(.cancelAction)
                .disabled(comparing)
            ActionButton(title: comparing ? "正在读取差异" : "看看会改什么", face: .solid, action: compare)
                .disabled(comparing || item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.top, 18)
    }

    private func targetRow(_ target: KnowledgeTarget, first: Bool) -> some View {
        let capability = store.capabilities?.knowledge.first { $0.target == target }
        let writable = capability?.available ?? true
        let selected = item.target == target
        return Button { item.target = target } label: {
            HStack(spacing: 12) {
                LineIcon(writable ? .lib : .lock, size: 18).foregroundStyle(writable ? Palette.teal : Palette.hint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(target.label).font(.ui(13.5)).foregroundStyle(writable ? Palette.ink : Palette.hint)
                    if selected, let location = capability?.location {
                        Text(location).font(.ui(12)).foregroundStyle(Palette.sub).lineLimit(1)
                    }
                    if selected, !writable {
                        Text(capability?.reason ?? "该目标当前不可写入。").font(.ui(12)).foregroundStyle(Palette.rust)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if !writable { Text("现在写不进去").font(.ui(12)).foregroundStyle(Palette.hint) }
                if selected { LineIcon(.tick, size: 18, weight: 2.2).foregroundStyle(Palette.teal) }
            }
            .groupedRow(first: first)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 10)))
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func compare() {
        comparing = true
        let requested = item
        Task {
            let result = await store.prepareExcerpt(requested)
            item = result
            approvedText = requested.text
            approvedTarget = requested.target
            comparing = false
            if ready && result.preview != nil { step = .preview }
        }
    }

    // MARK: - 第二步

    @ViewBuilder private var preview: some View {
        title("会加上这一段")
        Text(item.destination ?? item.target.label)
            .font(.ui(12)).foregroundStyle(Palette.sub).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(Self.changedLines(item.preview ?? "").enumerated()),
                        id: \.offset) { _, line in
                    let added = line.hasPrefix("+")
                    Text(line.isEmpty ? " " : String(line))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(added ? Palette.ink : Palette.sub)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(added ? Palette.taskTile : .clear, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .textSelection(.enabled)
            .padding(10)
            .paperScrollbars()
        }
        .frame(height: 170)
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.top, 12)
        Text("只写入摘录和来源。现在还没有写进去。").font(.ui(12)).foregroundStyle(Palette.sub).padding(.top, 8)
        if let error = store.saveFailure ?? store.storageError { FailureLabel(error, size: 12).padding(.top, 8) }
        HStack(spacing: 8) {
            Spacer()
            ActionButton(title: "上一步", face: .quiet) { step = .choose }.keyboardShortcut(.cancelAction)
            ActionButton(title: "确认写入", face: .solid) {
                if store.confirm(item) {
                    step = .status
                    Task { await store.sync() }
                }
            }
            .disabled(!ready)
        }
        .padding(.top, 18)
    }

    // MARK: - 写入结果

    @ViewBuilder private var status: some View {
        let stored = store.library.excerpts.first { $0.id == item.id }
        let progress = ExcerptProgress.of(stored, pending: store.library.intents.contains { $0.excerpt?.id == item.id })
        let shown = stored ?? item
        switch progress {
        case .queued:
            title("记下了，还没写进去")
            line("确认已记在这台 Mac，连上服务器后写入。可在设置里查看。")
        case .writing:
            title("正在写入")
            line("已经交给服务器。可以先关掉，写入状态在设置里。")
        case .written:
            title("已写入")
            line(shown.destination ?? shown.target.label)
        case .failed(let reason):
            title("没写进去")
            FailureLabel(reason).padding(.top, 10)
        case .rejected(let reason):
            title("没写进去")
            FailureLabel(reason).padding(.top, 10)
        case .conflict:
            title("那边改过了，没有覆盖")
            line("目标库里那份在预览之后变过。重新核对一次再写。")
        }
        HStack(spacing: 8) {
            Spacer()
            ActionButton(title: "关闭", face: .quiet) { dismiss() }.keyboardShortcut(.cancelAction)
            switch progress {
            case .failed:
                ActionButton(title: "再试一次", face: .solid) { Task { await store.retryExcerpt(shown) } }
            case .rejected, .conflict:
                ActionButton(title: "重新核对", face: .solid) {
                    item = shown
                    approvedText = nil
                    step = .choose
                }
            case .queued, .writing, .written:
                EmptyView()
            }
        }
        .padding(.top, 18)
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.ui(13.5)).foregroundStyle(Palette.body).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
    }
}
