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

struct JudgmentSettingsSection: View {
    @ObservedObject var store: Store
    @State private var loaded: JudgmentConfig?
    @State private var draft: JudgmentConfig?
    @State private var newCategory = ""
    @State private var message: String?
    @State private var saving = false
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("内容判断与分类")
                    .font(Palette.sans(12).weight(.semibold))
                    .foregroundStyle(Palette.muted)
                Spacer()
                if let message {
                    Text(message).font(Palette.sans(12)).foregroundStyle(Palette.orange)
                }
            }
            .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                if store.api == nil {
                    hint("配对服务器后可以设置判断维度和分类。")
                } else if draft == nil {
                    hint(loading ? "正在读取服务器设置…" : "暂时读不到服务器设置。")
                } else {
                    dimensionsEditor
                    divider
                    categoriesEditor
                    divider
                    footer
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Palette.index)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.line.opacity(0.9), lineWidth: 1))
            )
        }
        .task(id: store.api != nil) { await load() }
    }

    // MARK: - 维度

    private var dimensionsEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("判断维度").font(Palette.sans(14).weight(.medium)).foregroundStyle(Palette.ink)
                Text("每条内容提炼时都会按这些维度给出低 / 中 / 高三档判断。判断标准会原样交给模型，写得越具体越准。修改只影响之后的提炼。")
                    .font(Palette.sans(12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array((draft?.dimensions ?? []).enumerated()), id: \.element.id) { index, _ in
                dimensionCard(index)
            }
            Button {
                draft?.dimensions.append(.blank())
            } label: {
                Label("添加维度", systemImage: "plus")
                    .font(Palette.sans(12.5).weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.green)
            .disabled((draft?.dimensions.count ?? 0) >= 10)
            .pointer()
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private func dimensionCard(_ index: Int) -> some View {
        let binding = Binding<JudgmentDimension>(
            get: { draft?.dimensions[safe: index] ?? .blank() },
            set: { value in if draft?.dimensions.indices.contains(index) == true { draft?.dimensions[index] = value } }
        )
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("维度名称，如「标题党」", text: binding.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                Picker("", selection: binding.higherIsBetter) {
                    Text("越高越差").tag(false)
                    Text("越高越好").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                Spacer()
                Button {
                    move(index, by: -1)
                } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.plain).disabled(index == 0).help("上移")
                Button {
                    move(index, by: 1)
                } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.plain).disabled(index == (draft?.dimensions.count ?? 1) - 1).help("下移")
                Button {
                    draft?.dimensions.remove(at: index)
                } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundStyle(Palette.orange).help("删除这个维度")
                    .disabled((draft?.dimensions.count ?? 0) <= 1)
            }
            .foregroundStyle(Palette.muted)
            TextField("判断标准：什么情况算低、中、高", text: binding.description, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { level in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(["低", "中", "高"][level]).font(Palette.sans(11)).foregroundStyle(Palette.muted)
                        TextField("等级文案", text: Binding(
                            get: { binding.wrappedValue.levels[safe: level] ?? "" },
                            set: { value in
                                var d = binding.wrappedValue
                                if d.levels.indices.contains(level) { d.levels[level] = value }
                                binding.wrappedValue = d
                            }))
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
        }
        .padding(12)
        .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 10))
    }

    private func move(_ index: Int, by offset: Int) {
        guard var dims = draft?.dimensions, dims.indices.contains(index + offset) else { return }
        dims.swapAt(index, index + offset)
        draft?.dimensions = dims
    }

    // MARK: - 分类

    private var categoriesEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("分类").font(Palette.sans(14).weight(.medium)).foregroundStyle(Palette.ink)
                Text("每条内容归入其中一类。说明会告诉模型这个分类收什么，写得越具体分得越准。最后一个分类用来兜底，只有其他分类都不合适时才用。")
                    .font(Palette.sans(12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array((draft?.rows ?? []).enumerated()), id: \.element.id) { index, row in
                categoryRow(row.id, isFallback: index == (draft?.rows.count ?? 0) - 1)
            }
            HStack(spacing: 8) {
                TextField("新分类名称", text: $newCategory)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .onSubmit(addCategory)
                Button("添加分类", action: addCategory)
                    .disabled(newCategory.trimmed.isEmpty || (draft?.categories.count ?? 0) >= 30)
                Text("新分类会插在兜底分类之前。").font(Palette.sans(11.5)).foregroundStyle(Palette.muted)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private func categoryRow(_ id: UUID, isFallback: Bool) -> some View {
        // 按行 ID 绑定，删除后正在编辑的输入框不会写到别的分类上
        func binding(_ key: WritableKeyPath<JudgmentCategory, String>) -> Binding<String> {
            Binding(get: { draft?.rows.first { $0.id == id }?[keyPath: key] ?? "" },
                    set: { value in
                        if let i = draft?.rows.firstIndex(where: { $0.id == id }) { draft?.rows[i][keyPath: key] = value }
                    })
        }
        return HStack(alignment: .top, spacing: 8) {
            TextField("分类名称", text: binding(\.name))
                .textFieldStyle(.roundedBorder)
                .frame(width: 130)
            if draft?.supportsNotes == true {
                TextField("说明：这个分类收录什么（可留空，最多 100 字）", text: binding(\.note), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
            }
            Text(isFallback ? "兜底" : "").font(Palette.sans(10.5)).foregroundStyle(Palette.muted)
                .frame(width: 26).padding(.top, 4)
            Button {
                draft?.rows.removeAll { $0.id == id }
            } label: { Image(systemName: "trash") }
                .buttonStyle(.plain).foregroundStyle(Palette.orange).padding(.top, 3)
                .disabled((draft?.rows.count ?? 0) <= 1)
                .help("删除分类")
        }
    }

    private func addCategory() {
        let name = newCategory.trimmed
        guard !name.isEmpty, var cats = draft?.categories else { return }
        guard !cats.contains(name) else { message = "已经有「\(name)」这个分类。"; return }
        cats.insert(name, at: max(cats.count - 1, 0))
        draft?.categories = cats
        newCategory = ""
        message = nil
    }

    // MARK: - 保存

    private var footer: some View {
        HStack(spacing: 10) {
            if let problem = draft?.problem {
                Text(problem).font(Palette.sans(12)).foregroundStyle(Palette.orange)
            } else if draft != loaded {
                Text("有未保存的修改。").font(Palette.sans(12)).foregroundStyle(Palette.muted)
            }
            Spacer()
            Button("撤销修改") { draft = loaded; message = nil }
                .disabled(draft == loaded || saving)
            Button(saving ? "正在保存…" : "保存") { Task { await save() } }
                .buttonStyle(.borderedProminent)
                .tint(Palette.green)
                .disabled(draft == loaded || draft?.problem != nil || saving)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private func load() async {
        guard let api = store.api else { loaded = nil; draft = nil; return }
        loading = true
        defer { loading = false }
        do {
            let config = JudgmentConfig(try await api.request("GET", "/settings"))
            loaded = config
            draft = config
        } catch {
            message = "读取设置失败。\(error.localizedDescription)"
        }
    }

    private func save() async {
        guard let api = store.api, let draft, draft.problem == nil else { return }
        saving = true
        defer { saving = false }
        do {
            let result = try await api.request("PATCH", "/settings", draft.patch, id: UUID())
            let config = JudgmentConfig(result)
            loaded = config
            self.draft = config
            message = nil
        } catch {
            message = "保存失败。\(error.localizedDescription)"
            if "\(error.localizedDescription)".contains("另一台设备") {
                await load()
                message = "设置已在另一台设备上修改，已载入最新版本，请重新编辑。"
            }
        }
    }

    // MARK: - 小部件

    private func hint(_ text: String) -> some View {
        Text(text).font(Palette.sans(12.5)).foregroundStyle(Palette.muted)
            .padding(.horizontal, 18).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var divider: some View {
        Rectangle().fill(Palette.line.opacity(0.65)).frame(height: 1).padding(.horizontal, 18)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
