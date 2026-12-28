import SwiftUI

/// 内容判断维度：服务端 settings.assessment_dimensions 的一项。
struct JudgmentDimension: Identifiable, Equatable {
    var id: String
    var name: String
    var description: String
    var higherIsBetter: Bool
    var levels: [String]

    static func blank() -> JudgmentDimension {
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        return JudgmentDimension(id: "custom_\(suffix)", name: "", description: "", higherIsBetter: false,
                                 levels: ["低", "中", "高"])
    }

    var wire: JSON {
        ["id": id, "name": name.trimmed, "description": description.trimmed, "higher_is_better": higherIsBetter,
         "levels": levels.map(\.trimmed)]
    }

    init(id: String, name: String, description: String, higherIsBetter: Bool, levels: [String]) {
        self.id = id
        self.name = name
        self.description = description
        self.higherIsBetter = higherIsBetter
        self.levels = levels
    }

    init?(_ json: JSON) {
        guard let id = json.string("id"), let name = json.string("name"),
              let levels = json["levels"] as? [String], levels.count == 3 else { return nil }
        self.init(id: id, name: name, description: json.string("description") ?? "",
                  higherIsBetter: json["higher_is_better"] as? Bool ?? false, levels: levels)
    }
}

/// 分类及其说明。说明跟着行走，重命名和删除时自然同步。
struct JudgmentCategory: Identifiable, Equatable {
    var id = UUID()
    var name: String
    var note = ""
}

/// 判断维度与分类配置，修改时整组替换。
struct JudgmentConfig: Equatable {
    var version: Int
    var dimensions: [JudgmentDimension]
    var rows: [JudgmentCategory]
    /// 旧服务端不返回分类说明，此时不显示、也不提交。
    var supportsNotes: Bool

    var categories: [String] {
        get { rows.map(\.name) }
        set {
            var rest = rows
            rows = newValue.map { name in
                if let i = rest.firstIndex(where: { $0.name == name }) { return rest.remove(at: i) }
                return JudgmentCategory(name: name)
            }
        }
    }

    /// PATCH /settings 的请求体。
    var patch: JSON {
        var body: JSON = [
            "base_version": version,
            "assessment_dimensions": dimensions.map(\.wire),
            "categories": categories.map(\.trimmed),
        ]
        if supportsNotes {
            body["category_notes"] = Dictionary(rows.filter { !$0.note.trimmed.isEmpty }.map { ($0.name.trimmed, $0.note.trimmed) },
                                                uniquingKeysWith: { first, _ in first })
        }
        return body
    }

    init?(_ json: JSON) {
        guard let version = json["version"] as? Int else { return nil }
        self.version = version
        dimensions = json.objects("assessment_dimensions").compactMap(JudgmentDimension.init)
        let notes = json["category_notes"] as? [String: String]
        supportsNotes = notes != nil
        rows = (json["categories"] as? [String] ?? []).map { JudgmentCategory(name: $0, note: notes?[$0] ?? "") }
    }

    /// 与服务端校验规则一致，返回第一条问题；没有问题返回 nil。
    var problem: String? {
        if dimensions.isEmpty { return "至少保留一个判断维度。" }
        if dimensions.count > 10 { return "判断维度最多 10 个。" }
        for d in dimensions {
            let name = d.name.trimmed
            if name.isEmpty { return "有维度还没填名称。" }
            if name.count > 12 { return "维度名称「\(name)」超过 12 个字。" }
            if d.description.trimmed.count > 300 { return "「\(name)」的判断标准超过 300 字。" }
            if d.levels.contains(where: { $0.trimmed.isEmpty }) { return "「\(name)」的等级文案不能为空。" }
            if d.levels.contains(where: { $0.trimmed.count > 8 }) { return "「\(name)」的等级文案每项最多 8 个字。" }
        }
        let cats = categories.map(\.trimmed)
        if cats.isEmpty { return "至少保留一个分类。" }
        if cats.count > 30 { return "分类最多 30 个。" }
        if cats.contains(where: { $0.isEmpty || $0.count > 16 }) { return "分类名称需为 1 到 16 个字。" }
        if Set(cats).count != cats.count { return "分类不能重复。" }
        if let long = rows.first(where: { $0.note.trimmed.unicodeScalars.count > 100 }) {
            return "「\(long.name.trimmed)」的分类说明超过 100 字。"
        }
        return nil
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - 设置页

/// 页面上方的提示：别处改过、没保存上。
struct JudgmentNotice: Equatable {
    var title: String
    var detail: String

    static let changedElsewhere = JudgmentNotice(title: "别的设备刚改过这些设置", detail: "已经换成最新的，请重新改一次")
}

struct JudgmentSettingsSection: View {
    @ObservedObject var store: Store
    @Binding var hasUnsavedChanges: Bool
    @State private var loaded: JudgmentConfig?
    @State private var draft: JudgmentConfig?
    @State private var expandedDimensionId: String?
    @State private var editingCategoryId: UUID?
    @State private var addingCategory = false
    @State private var newCategoryName = ""
    @State private var newCategoryNote = ""
    @State private var notice: JudgmentNotice?
    @State private var saving = false
    @State private var loading = false

    private var isDirty: Bool {
        loaded != nil && draft != nil && draft != loaded
    }

    var body: some View {
        Group {
            if store.api == nil {
                unpairedNotice
            } else if let draft {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if let notice { noticeRow(notice).padding(.top, 8) }
                            dimensions(draft)
                            categories(draft)
                        }
                        .padding(.horizontal, 28)
                        .padding(.bottom, 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .paperScrollbars()
                    }
                    .defaultScrollAnchor(SetBoard.current.bottom ? .bottom : .top)
                    .disabled(saving)
                    if isDirty { unsavedBar.padding(.horizontal, 24).padding(.vertical, 12) }
                }
            } else {
                loadingNotice
            }
        }
        .onChange(of: isDirty) { _, dirty in
            hasUnsavedChanges = dirty
        }
        .onAppear {
            #if DEBUG
            let board = SetBoard.current
            if let judgment = board.judgment {
                loaded = judgment.loaded
                draft = judgment.draft
                expandedDimensionId = board.judgmentExpanded
                notice = board.judgmentNotice
                hasUnsavedChanges = isDirty
            }
            #endif
        }
        .onDisappear {
            hasUnsavedChanges = false
        }
        .task(id: store.api != nil) { await load() }
    }

    private func noticeRow(_ notice: JudgmentNotice) -> some View {
        HStack(spacing: 10) {
            LineIcon(.warn, size: 18, weight: 2).foregroundStyle(Palette.rust)
            SettingsLabel(notice.title, notice.detail).textSelection(.enabled)
        }
        .card(.warn)
        .accessibilityElement(children: .combine)
    }

    // MARK: 判断维度

    @ViewBuilder
    private func dimensions(_ config: JudgmentConfig) -> some View {
        SettingsHeading("判断什么", "最多 10 个，按顺序显示在提炼里")
        VStack(spacing: 0) {
            ForEach(Array(config.dimensions.enumerated()), id: \.element.id) { index, dimension in
                dimensionRow(dimension, index: index, total: config.dimensions.count)
                    .groupedRow(first: index == 0)
            }
        }
        .rowGroup()
        ActionButton(title: "加一个判断", icon: .plus, face: .plain, height: .small) {
            let fresh = JudgmentDimension.blank()
            draft?.dimensions.append(fresh)
            expandedDimensionId = fresh.id
        }
        .disabled(config.dimensions.count >= 10)
        .padding(.top, 8)
        .padding(.leading, -4)
    }

    private func dimensionRow(_ dimension: JudgmentDimension, index: Int, total: Int) -> some View {
        let open = expandedDimensionId == dimension.id
        let name = dimension.name.isEmpty ? "未命名维度" : dimension.name
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                expandedDimensionId = open ? nil : dimension.id
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 10) {
                            Text(name).font(.ui(13.5, .semibold)).foregroundStyle(Palette.ink)
                            Text(dimension.levels.joined(separator: "、")).font(.ui(12)).foregroundStyle(Palette.sub)
                        }
                        if !open {
                            Text(dimension.description.isEmpty ? "还没写判断标准" : dimension.description)
                                .font(.ui(12)).foregroundStyle(Palette.sub)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 6)
                    LineIcon(open ? .up : .down, size: 16, weight: 2).foregroundStyle(Palette.teal)
                }
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 8)))
            .pointer()
            .accessibilityLabel("\(name)，\(open ? "收起" : "展开编辑")")

            if open { dimensionEditor(index: index, total: total) }
        }
    }

    private func dimensionEditor(index: Int, total: Int) -> some View {
        let binding = Binding<JudgmentDimension>(
            get: { draft?.dimensions[safe: index] ?? .blank() },
            set: { value in if draft?.dimensions.indices.contains(index) == true { draft?.dimensions[index] = value } }
        )
        let value = binding.wrappedValue
        let descCount = value.description.trimmed.count
        let name = value.name.trimmed

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SettingsField(prompt: "维度名称，如「标题党」", text: binding.name, raised: true,
                              invalid: name.isEmpty || name.count > 12)
                    .frame(width: 170)
                Segmented(options: [(true, "越高越好"), (false, "越高越差")], selection: binding.higherIsBetter)
                Spacer(minLength: 0)
            }
            SettingsField(prompt: "判断标准，原样交给模型，写清低、中、高的边界", text: binding.description,
                          raised: true, invalid: descCount > 300, lines: 2...5)
            Text("\(descCount) / 300 字")
                .font(.ui(12)).monospacedDigit()
                .foregroundStyle(descCount > 300 ? Palette.rust : Palette.sub)
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { level in
                    let title = ["低档", "中档", "高档"][level]
                    let text = Binding(
                        get: { binding.wrappedValue.levels[safe: level] ?? "" },
                        set: { newValue in
                            if binding.wrappedValue.levels.indices.contains(level) { binding.wrappedValue.levels[level] = newValue }
                        })
                    let count = text.wrappedValue.trimmed.count
                    HStack(spacing: 6) {
                        Text(title).font(.ui(12)).foregroundStyle(Palette.sub).fixedSize()
                        SettingsField(prompt: "8 字以内", text: text, raised: true, invalid: count == 0 || count > 8)
                            .accessibilityLabel("\(title)文案")
                    }
                }
            }
            HStack(spacing: 4) {
                ActionButton(title: "上移", icon: .up, face: .plain, height: .small) { move(index, by: -1) }
                    .disabled(index == 0)
                ActionButton(title: "下移", icon: .down, face: .plain, height: .small) { move(index, by: 1) }
                    .disabled(index >= total - 1)
                Spacer()
                ActionButton(title: "删除", icon: .trash, face: .danger, height: .small) {
                    draft?.dimensions.remove(at: index)
                    expandedDimensionId = nil
                }
                .disabled(total <= 1)
                .help("删除维度")
            }
            .padding(.leading, -8)
        }
        .padding(.vertical, 8)
    }

    private func move(_ index: Int, by offset: Int) {
        guard var dims = draft?.dimensions, dims.indices.contains(index + offset) else { return }
        dims.swapAt(index, index + offset)
        draft?.dimensions = dims
    }

    // MARK: 分类

    @ViewBuilder
    private func categories(_ config: JudgmentConfig) -> some View {
        SettingsHeading("分到哪一类", "最多 30 类，都不合适时归到最后一类")
        ChipFlow(spacing: 8) {
            ForEach(config.rows) { row in
                categoryChip(row, isFallback: row.id == config.rows.last?.id)
            }
            ActionButton(title: "加一类", icon: .plus, face: .plain, height: .small) {
                newCategoryName = ""
                newCategoryNote = ""
                addingCategory = true
            }
            .disabled(config.rows.count >= 30)
            .popover(isPresented: $addingCategory, arrowEdge: .bottom) {
                NewCategoryEditor(name: $newCategoryName, note: $newCategoryNote, supportsNotes: config.supportsNotes,
                                  duplicate: config.categories.contains { $0.trimmed == newCategoryName.trimmed },
                                  cancel: { addingCategory = false }, add: commitNewCategory)
            }
        }
    }

    private func categoryChip(_ row: JudgmentCategory, isFallback: Bool) -> some View {
        let name = row.name.isEmpty ? "未命名分类" : row.name
        return Button {
            editingCategoryId = row.id
        } label: {
            HStack(spacing: 6) {
                if isFallback { LineIcon(.lock, size: 13, weight: 2) }
                Text(name).lineLimit(1)
            }
        }
        .buttonStyle(ChipStyle(selected: editingCategoryId == row.id))
        .help(row.note.trimmed.isEmpty ? (isFallback ? "其他分类不合适时自动归入" : "点击编辑") : row.note)
        .accessibilityLabel(isFallback ? "\(name)，兜底分类" : name)
        .popover(isPresented: Binding(
            get: { editingCategoryId == row.id },
            set: { if !$0 && editingCategoryId == row.id { editingCategoryId = nil } }
        ), arrowEdge: .bottom) {
            categoryEditor(id: row.id, isFallback: isFallback)
        }
    }

    private func categoryEditor(id: UUID, isFallback: Bool) -> some View {
        func binding(_ key: WritableKeyPath<JudgmentCategory, String>) -> Binding<String> {
            Binding(
                get: { draft?.rows.first { $0.id == id }?[keyPath: key] ?? "" },
                set: { value in
                    if let i = draft?.rows.firstIndex(where: { $0.id == id }) { draft?.rows[i][keyPath: key] = value }
                }
            )
        }
        let name = binding(\.name).wrappedValue.trimmed
        return CategoryEditor(
            name: binding(\.name), note: binding(\.note), supportsNotes: draft?.supportsNotes == true,
            duplicate: draft?.rows.contains { $0.id != id && $0.name.trimmed == name } == true,
            delete: isFallback || (draft?.rows.count ?? 0) <= 1 ? nil : {
                editingCategoryId = nil
                draft?.rows.removeAll { $0.id == id }
            },
            done: { editingCategoryId = nil })
    }

    private func commitNewCategory() {
        let name = newCategoryName.trimmed
        guard !name.isEmpty, var rows = draft?.rows, !rows.contains(where: { $0.name.trimmed == name }) else { return }
        rows.insert(JudgmentCategory(name: name, note: newCategoryNote.trimmed), at: max(rows.count - 1, 0))
        draft?.rows = rows
        newCategoryName = ""
        newCategoryNote = ""
        addingCategory = false
    }

    // MARK: 未保存

    private var unsavedBar: some View {
        let problem = draft?.problem
        return HStack(spacing: 8) {
            if let problem {
                FailureLabel(problem, size: 13)
            } else {
                Text("改了还没保存，只影响以后的提炼").font(.ui(13.5))
            }
            Spacer(minLength: 8)
            ActionButton(title: "撤销修改", face: .quiet) {
                draft = loaded
                notice = nil
                expandedDimensionId = nil
            }
            .disabled(saving)
            Button {
                Task { await save() }
            } label: {
                HStack(spacing: 6) {
                    Text(saving ? "保存中…" : "保存")
                    if !saving { KeyCap("⌘S") }
                }
                .fixedSize()
            }
            .buttonStyle(PaperStyle(face: .solid))
            .keyboardShortcut("s", modifiers: .command)
            .disabled(problem != nil || saving)
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(Palette.mint, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .environment(\.onTintedSurface, true)
    }

    // MARK: 没连服务器、读不到

    private var unpairedNotice: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("连上服务器后才能改").font(.ui(13.5, .semibold))
            Text("这些规则存在服务器上，手机和 Mac 用同一套。")
                .font(.ui(13)).foregroundStyle(Palette.body)
            ActionButton(title: "去连接", height: .small) { store.settingsTab = .sync }
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(.field)
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var loadingNotice: some View {
        VStack(spacing: 10) {
            if loading {
                ProgressView().controlSize(.small)
                Text("正在读取服务器配置…")
                    .font(.ui(13))
                    .foregroundStyle(Palette.sub)
            } else {
                FailureLabel(notice?.detail ?? "暂时读不到服务器设置。", size: 13)
                Text("读到之前不能修改。").font(.ui(12)).foregroundStyle(Palette.sub)
                ActionButton(title: "重新读取", face: .outlined) {
                    Task { await load() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    // MARK: - Networking

    private func load() async {
        #if DEBUG
        if SetBoard.current.judgment != nil { return }
        #endif
        guard !loading, let api = store.api else { return }
        loading = true
        defer { loading = false }
        do {
            let response = try await api.request("GET", "/settings")
            guard !Task.isCancelled, store.api?.token == api.token, store.api?.base == api.base else { return }
            let config = JudgmentConfig(response)
            let keepDraft = isDirty
            loaded = config
            if !keepDraft { draft = config; notice = nil }
        } catch {
            guard !Task.isCancelled, store.api?.token == api.token, store.api?.base == api.base else { return }
            notice = JudgmentNotice(title: "读取设置失败", detail: "读取设置失败。\(error.localizedDescription)")
        }
    }

    private func save() async {
        guard !saving, !loading, let api = store.api, let draft, draft.problem == nil else { return }
        saving = true
        defer { saving = false }
        do {
            let result = try await api.request("PATCH", "/settings", draft.patch, id: UUID())
            guard store.api?.token == api.token, store.api?.base == api.base else { return }
            let config = JudgmentConfig(result)
            loaded = config
            self.draft = config
            notice = nil
            store.notice = "判断与分类配置已保存。"
        } catch {
            guard store.api?.token == api.token, store.api?.base == api.base else { return }
            if let failure = error as? ServerFailure, failure.code == "version_conflict",
               let current = JudgmentConfig(failure.details.object("current")) {
                loaded = current
                self.draft = current
                notice = .changedElsewhere
            } else {
                notice = JudgmentNotice(title: "没有保存", detail: error.localizedDescription)
            }
        }
    }
}

// MARK: - 分类编辑浮层

struct CategoryEditor: View {
    @Binding var name: String
    @Binding var note: String
    let supportsNotes: Bool
    let duplicate: Bool
    /// 兜底分类不能删。
    let delete: (() -> Void)?
    let done: () -> Void

    var body: some View {
        CategoryForm(title: delete == nil ? "兜底分类" : "分类", name: $name, note: $note,
                     supportsNotes: supportsNotes, duplicate: duplicate, submit: done) {
            if let delete {
                ActionButton(title: "删除", icon: .trash, face: .danger, height: .small, action: delete)
            }
            Spacer()
            ActionButton(title: "好了", face: .solid, height: .small, action: done)
        }
    }
}

struct NewCategoryEditor: View {
    @Binding var name: String
    @Binding var note: String
    let supportsNotes: Bool
    let duplicate: Bool
    let cancel: () -> Void
    let add: () -> Void

    var body: some View {
        CategoryForm(title: "加一类，排在最后一类前面", name: $name, note: $note,
                     supportsNotes: supportsNotes, duplicate: duplicate, submit: add) {
            Spacer()
            ActionButton(title: "取消", face: .quiet, height: .small, action: cancel)
            ActionButton(title: "添加", face: .solid, height: .small, action: add)
                .disabled(name.trimmed.isEmpty || duplicate)
        }
    }
}

private struct CategoryForm<Actions: View>: View {
    let title: String
    @Binding var name: String
    @Binding var note: String
    let supportsNotes: Bool
    let duplicate: Bool
    let submit: () -> Void
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        let noteCount = note.trimmed.unicodeScalars.count
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.ui(13.5, .semibold))
            SettingsField(prompt: "分类名称，1 到 16 个字", text: $name,
                          invalid: duplicate || name.trimmed.count > 16)
                .onSubmit(submit)
                .accessibilityLabel("分类名称")
            if duplicate {
                FailureLabel("已经有「\(name.trimmed)」这一类了", size: 12)
            }
            if supportsNotes {
                SettingsField(prompt: "归类说明，选填，告诉模型这一类收什么", text: $note,
                              invalid: noteCount > 100, lines: 2...4)
                    .accessibilityLabel("归类说明")
                Text("\(noteCount) / 100 字")
                    .font(.ui(12))
                    .foregroundStyle(noteCount > 100 ? Palette.rust : Palette.sub)
            }
            HStack(spacing: 6, content: actions)
                .padding(.top, 4)
        }
        .padding(16)
        .frame(width: 300)
        .background(Palette.raised)
        .foregroundStyle(Palette.ink)
    }
}

/// 标签按内容宽度排，放不下换行。
private struct ChipFlow: Layout {
    let spacing: CGFloat

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, used: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += line + spacing
                line = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            used = max(used, x - spacing)
            line = max(line, size.height)
        }
        return (points, CGSize(width: used, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, arrange(subviews, width: bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
