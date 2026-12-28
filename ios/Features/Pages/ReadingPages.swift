import SwiftUI

/// 内容判断的全部理由和依据。
struct JudgePage: View {
    let model: HomeModel
    let id: UUID
    var sync: SyncModel?
    @State private var detail: RecordDetail?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let item = model.item(id), item.title != nil {
                    Text(HomeList.title(of: item)).tideFont(17).foregroundStyle(Tide.sub)
                        .padding(.bottom, 12)
                }
                Text("内容判断").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
                if loaded { marks }
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("内容判断")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.reads) {
            detail = await model.detail(id)
            loaded = true
        }
    }

    @ViewBuilder private var marks: some View {
        let stale = detail?.analysisStale == true
        let analysis = detail?.analysis
        if let analysis, !stale, !analysis.assessments.isEmpty {
            ForEach(analysis.assessments) { mark in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 12) {
                        Text(mark.label).tideFont(15).foregroundStyle(Tide.sub)
                        Spacer(minLength: 8)
                        Mark(mark: mark)
                    }
                    Text(mark.reason.isEmpty ? "这项判断没有附理由。" : mark.reason)
                        .tideFont(16).foregroundStyle(mark.reason.isEmpty ? Tide.sub : Tide.ink)
                }
                .padding(.top, 24)
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(analysis.coverage == "full" ? "按设置里的标准，根据取得的正文判断。"
                     : analysis.coverage == "partial" ? "按设置里的标准，只根据读到的部分判断。"
                     : "这次判断没有提供正文范围。")
                if !analysis.limitations.isEmpty { Text(analysis.limitations) }
            }
            .tideFont(14).foregroundStyle(Tide.sub)
            .padding(.top, 36)
        } else {
            Text(stale ? "正文已更新，旧判断需要重新提炼。" : "目前没有可用的内容判断。")
                .tideFont(15).foregroundStyle(Tide.sub).padding(.top, 12)
        }
    }
}

/// 存在手机上的原文。没有就去服务器取一次，取不到照实说。
struct SnapshotPage: View {
    let model: HomeModel
    let id: UUID
    var sync: SyncModel?
    /// 从查找或出处进来时要停的那一段。
    var paragraph: String?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var detail: RecordDetail?
    @State private var loading = false
    @State private var failure: String?

    @State private var placed = false
    /// 最上面那一段。往回写就滚到那里。
    @State private var top: String?
    @State private var resumed = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let detail { content(detail) }
                }
                .scrollTargetLayout()
                .padding([.horizontal, .bottom], Tide.pageMargin)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollPosition(id: $top, anchor: .top)
            .task(id: detail?.snapshot?.id) {
                guard !placed, let snapshot = detail?.snapshot, !snapshot.paragraphs.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                placed = true
                if let paragraph {
                    if snapshot.paragraphs.contains(where: { $0.id == paragraph }) {
                        proxy.scrollTo(paragraph, anchor: .center)
                    }
                } else if let last = ReadingPosition.resume(model.local.string(forKey: ReadingPosition.key(id)), in: snapshot) {
                    top = last
                    resumed = true
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if resumed {
                HStack(spacing: 12) {
                    Text("接着上次读到的地方").tideFont(14).foregroundStyle(Tide.sub)
                        .accessibilityIdentifier("snapshot.resumed")
                    TidePill(title: "从头看", primary: false) {
                        resumed = false
                        withAnimation { top = Self.head }
                    }
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(Tide.paper)
            }
        }
        .onDisappear(perform: keepPlace)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { keepPlace() }
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("原文")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.reads) { detail = await model.detail(id) }
        .task { await load() }
    }

    private static let head = "snapshot.head"

    /// 离开或退到后台时记下位置。从查找、出处跳进来只是看一段，不改上次读到哪。
    private func keepPlace() {
        guard paragraph == nil, placed, let snapshot = detail?.snapshot, !snapshot.paragraphs.isEmpty else { return }
        let value = ReadingPosition.value(top, in: snapshot)
        model.local.set(value, forKey: ReadingPosition.key(id))
        guard value != nil, let top, let records = model.records else { return }
        Task { try? await records.saveReadPosition(id, paragraph: top) }
    }

    @ViewBuilder private func content(_ detail: RecordDetail) -> some View {
        let paragraphs = detail.snapshot?.paragraphs ?? []
        // 顶部留白算在页头里：惰性列表滚回页头时有几点误差，留白能盖住，标题不会钻到导航栏下。
        VStack(alignment: .leading, spacing: 14) { heading(detail) }
            .padding(.top, Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(Self.head)
        ForEach(paragraphs) { paragraph in
            let heading = paragraph.kind == "heading"
            let marked = paragraph.id == self.paragraph
            Text(paragraph.text)
                .tideFont(heading ? 19 : 16.5, heading ? .semibold : .regular)
                .foregroundStyle(heading ? Tide.ink : Tide.body)
                .lineSpacing(5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(marked ? 10 : 0)
                .background(marked ? Tide.mint : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .id(paragraph.id)
                .accessibilityAddTraits(heading ? .isHeader : [])
                .accessibilityIdentifier(marked ? "snapshot.marked" : "snapshot.paragraph")
        }
    }

    @ViewBuilder private func heading(_ detail: RecordDetail) -> some View {
        let snapshot = detail.snapshot
        Text(snapshot?.title ?? HomeList.title(of: detail.item))
            .tideFont(22, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("snapshot.title")
        let source = Reading.sourceLine(detail.source)
        if !source.isEmpty { Text(source).tideFont(14).foregroundStyle(Tide.sub) }
        if snapshot?.manual == true {
            Text("下面是你自己补充的正文。").tideFont(14).foregroundStyle(Tide.sub)
        }
        if snapshot?.coverage == "partial" {
            Text(snapshot?.coverageNote ?? Reading.partialDefault).tideFont(14).foregroundStyle(Tide.rust)
        }
        if let url = snapshot?.url ?? detail.source?.url {
            TidePill(title: "打开原文", glyph: .link, primary: false) { openURL(url) }
        }
        let paragraphs = snapshot?.paragraphs ?? []
        if paragraphs.isEmpty {
            Text(emptyReason(detail)).tideFont(14).foregroundStyle(Tide.sub).accessibilityIdentifier("snapshot.empty")
            if failure != nil {
                TidePill(title: "再试一次", primary: false, enabled: !loading) { Task { await load() } }
            }
        }
        if let target = self.paragraph, !paragraphs.isEmpty, !paragraphs.contains(where: { $0.id == target }) {
            Text("引用的那一段在这份原文里找不到了，原文可能更新过。").tideFont(14).foregroundStyle(Tide.rust)
        }
    }

    private func emptyReason(_ detail: RecordDetail) -> String {
        if loading { return "正在取原文" }
        let gate = ServerGate.of(sync?.status)
        return ReadingPosition.missing(gate,
                                       storedOnly: detail.item.processing == .storageOnly
                                           || detail.item.processing == .needsConfirmation,
                                       failure: failure,
                                       hasLink: detail.snapshot?.url != nil || detail.source?.url != nil)
    }

    private func load() async {
        guard !loading, sync?.paired == true, let assistant = sync?.assistant else { return }
        if await model.detail(id)?.snapshot != nil { return }
        loading = true
        defer { loading = false }
        do {
            try await assistant.refresh(id)
            failure = nil
        } catch {
            failure = "暂时读不到这份原文。"
        }
        await model.refreshItems()
    }
}

/// 自己补上读不到的正文。没存上时草稿留着。
struct ManualPage: View {
    let model: HomeModel
    let id: UUID
    var sync: SyncModel?
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var partial: Bool
    @State private var error: String?
    @State private var saving = false

    init(model: HomeModel, id: UUID, sync: SyncModel?) {
        self.model = model
        self.id = id
        self.sync = sync
        _text = State(initialValue: model.local.string(forKey: Self.key(id)) ?? "")
        _partial = State(initialValue: model.local.bool(forKey: Self.key(id) + ".partial"))
    }

    private static func key(_ id: UUID) -> String { "manual.draft.\(id.uuidString)" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let item = model.item(id) {
                    Text(HomeList.title(of: item)).tideFont(20, .semibold).foregroundStyle(Tide.ink)
                }
                TextField("粘贴或输入正文", text: $text,
                          prompt: Text("粘贴或输入正文").foregroundStyle(Tide.hint), axis: .vertical)
                    .lineLimit(6...)
                    .tideFont(16.5)
                    .foregroundStyle(Tide.ink)
                    .tint(Tide.teal)
                    .padding(12)
                    .background(Tide.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityIdentifier("manual.text")
                Text("正文范围").tideFont(12.5, .semibold).foregroundStyle(Tide.teal)
                TideChips(options: [false, true], selected: partial, label: { $0 ? "部分正文" : "全部正文" }) {
                    partial = $0
                }
                .accessibilityIdentifier("manual.range")
                Text(error ?? "先存在本机，再交给服务器提炼。")
                    .tideFont(14).foregroundStyle(error == nil ? Tide.sub : Tide.rust)
                    .accessibilityIdentifier("manual.note")
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TidePill(title: "保存正文",
                     enabled: !saving && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                     fullWidth: true, action: save)
                .accessibilityIdentifier("manual.save")
                .padding(.horizontal, Tide.pageMargin)
                .padding(.vertical, 8)
                .background(Tide.paper)
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("补充正文")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: text) {
            model.local.set(text, forKey: Self.key(id))
            error = nil
        }
        .onChange(of: partial) { model.local.set(partial, forKey: Self.key(id) + ".partial") }
    }

    private func save() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.contains("\0") {
            error = "正文含有空字符，请改好再存。"
            return
        }
        if body.unicodeScalars.count > 500_000 {
            error = "正文超过 50 万字，请分段后再存。"
            return
        }
        guard let assistant = sync?.assistant else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await assistant.supplementContent(id, title: nil, text: body, partial: partial)
                model.local.removeObject(forKey: Self.key(id))
                model.local.removeObject(forKey: Self.key(id) + ".partial")
                await sync?.refresh()
                await model.refreshItems()
                model.announce("正文已存本机")
                dismiss()
            } catch {
                self.error = SyncModel.describe(error, fallback: "没能保存正文，草稿还在。")
            }
        }
    }
}
