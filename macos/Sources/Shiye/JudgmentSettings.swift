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

// MARK: - Upgraded Dual-State Judgment & Categories Settings (Page 25B)

struct JudgmentSettingsSection: View {
    enum SubTab { case dimensions, categories }

    @ObservedObject var store: Store
    @Binding var hasUnsavedChanges: Bool
    @State private var subTab: SubTab = .dimensions
    @State private var loaded: JudgmentConfig?
    @State private var draft: JudgmentConfig?
    @State private var expandedDimensionId: String?
    @State private var editingCategoryId: UUID?
    @State private var addingCategory = false
    @State private var newCategoryName = ""
    @State private var newCategoryNote = ""
    @State private var message: String?
    @State private var saving = false
    @State private var loading = false

    private var isDirty: Bool {
        loaded != nil && draft != nil && draft != loaded
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if store.api == nil {
                unpairedNotice
            } else if draft == nil {
                loadingNotice
            } else {
                VStack(spacing: 0) {
                    subTabHeader
                    ScrollView {
                        VStack(alignment: .leading, spacing: 11) {
                            if let message {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Palette.rust)
                                    Text(message)
                                        .font(Palette.sans(12))
                                        .foregroundStyle(Palette.rust)
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Palette.warm, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.warmBorder, lineWidth: 1))
                            }

                            if subTab == .dimensions {
                                dimensionsList
                            } else {
                                categoriesGrid
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, 8)
                        .padding(.bottom, isDirty ? 86 : 28)
                        .paperScrollbars()
                    }
                }

                if isDirty {
                    stickyUnsavedBar
                        .padding(.horizontal, 22)
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .animation(.snappy(duration: 0.18), value: isDirty)
        .animation(.easeInOut(duration: 0.16), value: expandedDimensionId)
        .onChange(of: isDirty) { _, dirty in
            hasUnsavedChanges = dirty
        }
        .onDisappear {
            hasUnsavedChanges = false
        }
        .task(id: store.api != nil) { await load() }
    }

    // MARK: - Sub-Tab Header

    private var subTabHeader: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                subTabButton(.dimensions, title: "判断维度 · \(draft?.dimensions.count ?? 0)")
                subTabButton(.categories, title: "内容分类 · \(draft?.rows.count ?? 0)")
            }
            .padding(3)
            .background(Palette.sidebar, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            Spacer()

            Text(subTab == .dimensions ? "点击卡片展开编辑 · 最多 10 项" : "双列藏书签 · 最多 30 项")
                .font(Palette.sans(11.5))
                .foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 28)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private func subTabButton(_ tab: SubTab, title: String) -> some View {
        let active = subTab == tab
        return Button {
            subTab = tab
        } label: {
            Text(title)
                .font(Palette.sans(12.5).weight(active ? .semibold : .medium))
                .foregroundStyle(active ? Palette.green : Palette.muted)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(active ? Palette.elevated : .clear)
                        .shadow(color: active ? Color.black.opacity(0.06) : .clear, radius: 2, y: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointer()
    }

    // MARK: - Dimensions (Dual-State Paper Cards: Browse vs Single-Card Accordion Edit)

    private var dimensionsList: some View {
        let count = draft?.dimensions.count ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array((draft?.dimensions ?? []).enumerated()), id: \.element.id) { index, dim in
                if expandedDimensionId == dim.id {
                    expandedDimensionCard(index: index, total: count)
                } else {
                    collapsedDimensionCard(dim: dim, index: index)
                }
            }

            Button {
                let fresh = JudgmentDimension.blank()
                draft?.dimensions.append(fresh)
                expandedDimensionId = fresh.id
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                    Text("添加判断维度（当前 \(count) / 10）")
                        .font(Palette.sans(12.5).weight(.medium))
                }
                .foregroundStyle(count >= 10 ? Palette.muted : Palette.green)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .pointer(disabled: count >= 10)
        }
    }

    private func collapsedDimensionCard(dim: JudgmentDimension, index: Int) -> some View {
        Button {
            expandedDimensionId = dim.id
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(String(format: "%02d", index + 1))
                        .font(Palette.title(12.5))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 20, alignment: .leading)

                    Text(dim.name.isEmpty ? "未命名维度" : dim.name)
                        .font(Palette.sans(13.5).weight(.semibold))
                        .foregroundStyle(Palette.ink)

                    directionBadge(higherIsBetter: dim.higherIsBetter)

                    levelScalePreview(levels: dim.levels, higherIsBetter: dim.higherIsBetter)

                    Spacer(minLength: 6)

                    Text("编辑")
                        .font(Palette.sans(11.5).weight(.medium))
                        .foregroundStyle(Palette.green)
                }

                Text(dim.description.isEmpty ? "未填写判断标准，点击展开补充…" : dim.description)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .padding(.leading, 28)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.index, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.line.opacity(0.9), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointer()
    }

    private func expandedDimensionCard(index: Int, total: Int) -> some View {
        let binding = Binding<JudgmentDimension>(
            get: { draft?.dimensions[safe: index] ?? .blank() },
            set: { value in if draft?.dimensions.indices.contains(index) == true { draft?.dimensions[index] = value } }
        )
        let descCount = binding.wrappedValue.description.trimmed.count

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(String(format: "%02d", index + 1))
                    .font(Palette.title(13))
                    .foregroundStyle(Palette.green)
                    .frame(width: 20, alignment: .leading)

                TextField("维度名称，如「标题党」", text: binding.name)
                    .textFieldStyle(.plain)
                    .font(Palette.sans(13).weight(.semibold))
                    .padding(.horizontal, 10)
                    .frame(width: 146, height: 30)
                    .background(Palette.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))

                // Semantic Direction Segmented Control
                HStack(spacing: 2) {
                    directionToggleButton(label: "越高越差", icon: "arrow.down", active: !binding.wrappedValue.higherIsBetter, warm: true) {
                        binding.higherIsBetter.wrappedValue = false
                    }
                    directionToggleButton(label: "越高越好", icon: "arrow.up", active: binding.wrappedValue.higherIsBetter, warm: false) {
                        binding.higherIsBetter.wrappedValue = true
                    }
                }
                .padding(2)
                .background(Palette.sidebar, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Spacer(minLength: 6)

                HStack(spacing: 5) {
                    iconChip("chevron.up", disabled: index == 0, destructive: false, help: "上移") { move(index, by: -1) }
                    iconChip("chevron.down", disabled: index >= total - 1, destructive: false, help: "下移") { move(index, by: 1) }
                    iconChip("trash", disabled: total <= 1, destructive: true, help: "删除维度") {
                        let removedId = draft?.dimensions[safe: index]?.id
                        draft?.dimensions.remove(at: index)
                        if expandedDimensionId == removedId { expandedDimensionId = nil }
                    }
                    Button("收起") { expandedDimensionId = nil }
                        .buttonStyle(.plain)
                        .font(Palette.sans(11.5).weight(.semibold))
                        .foregroundStyle(Palette.green)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(Palette.selected, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .pointer()
                }
            }

            // Full readable multi-line 300-char standard editor (NEVER single-line truncated!)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("判断标准（原样交给模型，写清低 / 中 / 高边界）")
                        .font(Palette.sans(11.5).weight(.medium))
                        .foregroundStyle(Palette.muted)
                    Spacer()
                    Text("\(descCount) / 300")
                        .font(Palette.sans(11))
                        .monospacedDigit()
                        .foregroundStyle(descCount > 280 ? Palette.badgeOrange : Palette.muted)
                }

                TextEditor(text: binding.description)
                    .font(Palette.sans(12.5))
                    .foregroundStyle(Palette.ink)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 74, maxHeight: 112)
                    .background(Palette.paper, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.green.opacity(0.65), lineWidth: 1))
            }

            // 3-Column Level Labels with semantic dots
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { level in
                    let dotColor: Color = {
                        if binding.wrappedValue.higherIsBetter {
                            return level == 0 ? Palette.muted : Palette.green
                        } else {
                            return level == 0 ? Palette.green : level == 1 ? Palette.muted : Palette.rust
                        }
                    }()
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Circle().fill(dotColor).frame(width: 6, height: 6)
                            Text(["低档文案", "中档文案", "高档文案"][level])
                                .font(Palette.sans(11))
                                .foregroundStyle(Palette.muted)
                        }
                        TextField("≤ 8 字", text: Binding(
                            get: { binding.wrappedValue.levels[safe: level] ?? "" },
                            set: { value in
                                var d = binding.wrappedValue
                                if d.levels.indices.contains(level) { d.levels[level] = value }
                                binding.wrappedValue = d
                            }
                        ))
                        .textFieldStyle(.plain)
                        .font(Palette.sans(12.5))
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Palette.elevated)
                .shadow(color: Color.black.opacity(0.08), radius: 14, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Palette.green, lineWidth: 1.5)
        )
    }

    private func directionBadge(higherIsBetter: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: higherIsBetter ? "arrow.up" : "arrow.down")
                .font(.system(size: 9.5, weight: .bold))
            Text(higherIsBetter ? "越高越好" : "越高越差")
                .font(Palette.sans(10.5).weight(.medium))
        }
        .foregroundStyle(higherIsBetter ? Palette.green : Palette.rust)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(higherIsBetter ? Palette.selected : Palette.warm, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(higherIsBetter ? Palette.green.opacity(0.22) : Palette.warmBorder, lineWidth: 1)
        )
    }

    private func levelScalePreview(levels: [String], higherIsBetter: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<min(3, levels.count), id: \.self) { idx in
                if idx > 0 {
                    Text("→")
                        .font(Palette.sans(10))
                        .foregroundStyle(Palette.muted.opacity(0.55))
                }
                let style: (bg: Color, fg: Color) = {
                    if higherIsBetter {
                        if idx == 0 { return (Palette.sidebar, Palette.muted) }
                        if idx == 1 { return (Palette.selected, Palette.green) }
                        return (Palette.green.opacity(0.14), Palette.green)
                    } else {
                        if idx == 0 { return (Palette.selected, Palette.green) }
                        if idx == 1 { return (Palette.sidebar, Palette.muted) }
                        return (Palette.warm, Palette.rust)
                    }
                }()
                Text(levels[idx].isEmpty ? ["低", "中", "高"][idx] : levels[idx])
                    .font(Palette.sans(10.5).weight(idx == 2 ? .semibold : .medium))
                    .foregroundStyle(style.fg)
                    .padding(.horizontal, 6)
                    .frame(height: 19)
                    .background(style.bg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .lineLimit(1)
            }
        }
    }

    private func directionToggleButton(label: String, icon: String, active: Bool, warm: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(Palette.sans(11.5).weight(active ? .semibold : .regular))
            }
            .foregroundStyle(active ? (warm ? Palette.rust : Palette.green) : Palette.muted)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(active ? (warm ? Palette.warm : Palette.selected) : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(active ? (warm ? Palette.warmBorder : Palette.green.opacity(0.28)) : .clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointer()
    }

    private func iconChip(_ systemName: String, disabled: Bool, destructive: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(disabled ? Palette.muted.opacity(0.4) : destructive ? Palette.rust : Palette.muted)
                .frame(width: 24, height: 24)
                .background(destructive && !disabled ? Palette.warm : Palette.paper, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointer(disabled: disabled)
        .help(help)
    }

    private func move(_ index: Int, by offset: Int) {
        guard var dims = draft?.dimensions, dims.indices.contains(index + offset) else { return }
        dims.swapAt(index, index + offset)
        draft?.dimensions = dims
    }

    // MARK: - Categories (2-Column Bookplate Grid + Anchored Popover + Protected Fallback)

    private var categoriesGrid: some View {
        let rows = draft?.rows ?? []
        let regularRows = rows.count > 1 ? Array(rows.dropLast()) : []
        let fallbackRow = rows.last

        return VStack(alignment: .leading, spacing: 12) {
            Text("每条内容归入其中一类。点击任意藏书签可编辑名称与说明；最后一个分类锁定为「兜底」，新分类会自动插在兜底之前。")
                .font(Palette.sans(12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 11), GridItem(.flexible(), spacing: 11)], spacing: 10) {
                ForEach(regularRows) { row in
                    categoryBookplateCard(row: row, isFallback: false)
                }

                // Dashed `+ 添加分类` explicitly placed BEFORE the locked fallback card!
                Button {
                    newCategoryName = ""
                    newCategoryNote = ""
                    addingCategory = true
                } label: {
                    VStack(spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                            Text("添加分类")
                                .font(Palette.sans(12.5).weight(.semibold))
                        }
                        .foregroundStyle((draft?.rows.count ?? 0) >= 30 ? Palette.muted : Palette.green)
                        Text("自动插在「兜底」之前")
                            .font(Palette.sans(11))
                            .foregroundStyle(Palette.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 66)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .pointer(disabled: (draft?.rows.count ?? 0) >= 30)
                .popover(isPresented: $addingCategory, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                    addCategoryPopover
                }

                if let fallbackRow {
                    categoryBookplateCard(row: fallbackRow, isFallback: true)
                }
            }
        }
    }

    private func categoryBookplateCard(row: JudgmentCategory, isFallback: Bool) -> some View {
        let isEditing = editingCategoryId == row.id
        return Button {
            editingCategoryId = row.id
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if !isFallback {
                        Circle()
                            .fill(isEditing ? Palette.green : Palette.green.opacity(0.45))
                            .frame(width: 6, height: 6)
                    }
                    Text(row.name.isEmpty ? "未命名分类" : row.name)
                        .font(Palette.sans(13).weight(.semibold))
                        .foregroundStyle(isEditing ? Palette.green : Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isFallback {
                        HStack(spacing: 3) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                            Text("兜底")
                                .font(Palette.sans(10.5).weight(.medium))
                        }
                        .foregroundStyle(Palette.muted)
                        .padding(.horizontal, 6)
                        .frame(height: 19)
                        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                    } else if isEditing {
                        Text("编辑中")
                            .font(Palette.sans(10.5).weight(.semibold))
                            .foregroundStyle(Palette.green)
                    }
                }

                if draft?.supportsNotes == true {
                    Text(row.note.trimmed.isEmpty
                         ? (isFallback ? "其他分类不合适时自动归入" : "未设说明（点击补充）")
                         : row.note)
                        .font(Palette.sans(11.5))
                        .foregroundStyle(row.note.trimmed.isEmpty ? Palette.muted.opacity(0.75) : Palette.muted)
                        .lineLimit(1)
                } else if isFallback {
                    Text("其他分类不合适时自动归入")
                        .font(Palette.sans(11.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isFallback ? Palette.sidebar.opacity(0.6) : isEditing ? Palette.elevated : Palette.index)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isEditing ? Palette.green : Palette.line, lineWidth: isEditing ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointer()
        .popover(
            isPresented: Binding(
                get: { editingCategoryId == row.id },
                set: { if !$0 && editingCategoryId == row.id { editingCategoryId = nil } }
            ),
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .bottom
        ) {
            categoryEditPopover(id: row.id, isFallback: isFallback)
        }
    }

    private func categoryEditPopover(id: UUID, isFallback: Bool) -> some View {
        func binding(_ key: WritableKeyPath<JudgmentCategory, String>) -> Binding<String> {
            Binding(
                get: { draft?.rows.first { $0.id == id }?[keyPath: key] ?? "" },
                set: { value in
                    if let i = draft?.rows.firstIndex(where: { $0.id == id }) { draft?.rows[i][keyPath: key] = value }
                }
            )
        }
        let noteCount = binding(\.note).wrappedValue.trimmed.unicodeScalars.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isFallback ? "编辑兜底分类" : "编辑分类")
                    .font(Palette.sans(12.5).weight(.semibold))
                    .foregroundStyle(Palette.green)
                Spacer()
                if draft?.supportsNotes == true {
                    Text("说明 \(noteCount) / 100 字")
                        .font(Palette.sans(11))
                        .foregroundStyle(noteCount > 100 ? Palette.rust : Palette.muted)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("分类名称（1–16 字）").font(Palette.sans(11)).foregroundStyle(Palette.muted)
                TextField("分类名称", text: binding(\.name))
                    .textFieldStyle(.roundedBorder)
            }

            if draft?.supportsNotes == true {
                VStack(alignment: .leading, spacing: 4) {
                    Text("归类说明（选填，告诉模型此分类收什么）").font(Palette.sans(11)).foregroundStyle(Palette.muted)
                    TextEditor(text: binding(\.note))
                        .font(Palette.sans(12.5))
                        .scrollContentBackground(.hidden)
                        .padding(7)
                        .frame(height: 68)
                        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                }
            }

            HStack {
                if !isFallback && (draft?.rows.count ?? 0) > 1 {
                    Button("删除此分类") {
                        editingCategoryId = nil
                        draft?.rows.removeAll { $0.id == id }
                    }
                    .buttonStyle(.plain)
                    .font(Palette.sans(12).weight(.medium))
                    .foregroundStyle(Palette.rust)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .pointer()
                }
                Spacer()
                Button("完成") { editingCategoryId = nil }
                    .buttonStyle(.plain)
                    .font(Palette.sans(12).weight(.semibold))
                    .foregroundStyle(Palette.onGreen)
                    .padding(.horizontal, 12)
                    .frame(height: 27)
                    .background(Palette.green, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .pointer()
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(Palette.elevated)
    }

    private var addCategoryPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("添加分类（插在兜底之前）")
                .font(Palette.sans(12.5).weight(.semibold))
                .foregroundStyle(Palette.green)

            TextField("新分类名称（1–16 字）", text: $newCategoryName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commitNewCategory)

            if draft?.supportsNotes == true {
                TextField("归类说明（选填，最多 100 字）", text: $newCategoryNote)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitNewCategory)
            }

            HStack {
                Spacer()
                Button("取消") { addingCategory = false }
                    .buttonStyle(.plain)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .pointer()
                Button("添加") { commitNewCategory() }
                    .buttonStyle(.plain)
                    .font(Palette.sans(12).weight(.semibold))
                    .foregroundStyle(Palette.onGreen)
                    .padding(.horizontal, 12)
                    .frame(height: 27)
                    .background(Palette.green, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .pointer(disabled: newCategoryName.trimmed.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 300)
        .background(Palette.elevated)
    }

    private func commitNewCategory() {
        let name = newCategoryName.trimmed
        guard !name.isEmpty, var rows = draft?.rows else { return }
        guard !rows.contains(where: { $0.name.trimmed == name }) else {
            message = "已经有「\(name)」这个分类。"
            addingCategory = false
            return
        }
        let item = JudgmentCategory(name: name, note: newCategoryNote.trimmed)
        rows.insert(item, at: max(rows.count - 1, 0))
        draft?.rows = rows
        newCategoryName = ""
        newCategoryNote = ""
        message = nil
        addingCategory = false
    }

    // MARK: - Floating Sticky Unsaved Action Bar

    private var stickyUnsavedBar: some View {
        let problem = draft?.problem
        return HStack(spacing: 0) {
            HStack(spacing: 10) {
                if let problem {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.rust)
                    Text(problem)
                        .font(Palette.sans(12.5).weight(.semibold))
                        .foregroundStyle(Palette.rust)
                        .lineLimit(1)
                } else {
                    Circle().fill(Palette.orange).frame(width: 7, height: 7)
                    Text("有未保存的修改")
                        .font(Palette.sans(12.5).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text("· 仅影响之后的提炼")
                        .font(Palette.sans(11.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    draft = loaded
                    message = nil
                    expandedDimensionId = nil
                } label: {
                    Text("撤销修改")
                        .font(Palette.sans(12).weight(.medium))
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .pointer(disabled: saving)

                Button {
                    Task { await save() }
                } label: {
                    HStack(spacing: 5) {
                        Text(saving ? "保存中…" : "保存配置")
                            .font(Palette.sans(12).weight(.semibold))
                        if !saving {
                            Text("⌘S")
                                .font(.system(size: 10.5, weight: .medium))
                                .opacity(0.75)
                        }
                    }
                    .foregroundStyle(Palette.onGreen)
                    .padding(.horizontal, 13)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(problem != nil || saving ? Palette.muted.opacity(0.45) : Palette.green)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("s", modifiers: .command)
                .pointer(disabled: problem != nil || saving)
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 52)
        .background(
            LinearGradient(colors: [Palette.elevated, Palette.unsavedFade], startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Palette.orange.opacity(0.42), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .shadow(color: Color.black.opacity(0.14), radius: 18, y: 8)
    }

    // MARK: - Empty / Loading Notices

    private var unpairedNotice: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(Palette.green.opacity(0.75))
            Text("配对个人服务器后可自定义判断维度与分类")
                .font(Palette.title(18))
                .foregroundStyle(Palette.green)
            Text("判断规则保存在个人服务器上，Mac 与 Android 共用同一套提炼标准。")
                .font(Palette.sans(12.5))
                .foregroundStyle(Palette.muted)
            ActionButton(title: "前往同步与设备配对", face: .solid) {
                store.settingsTab = .sync
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var loadingNotice: some View {
        VStack(spacing: 10) {
            if loading {
                ProgressView().controlSize(.small)
                Text("正在读取服务器配置…")
                    .font(Palette.sans(13))
                    .foregroundStyle(Palette.muted)
            } else {
                FailureLabel(message ?? "暂时读不到服务器设置。", size: 13)
                ActionButton(title: "重新读取", face: .line) {
                    Task { await load() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    // MARK: - Networking

    private func load() async {
        guard let api = store.api else { loaded = nil; draft = nil; return }
        loading = true
        defer { loading = false }
        do {
            let config = JudgmentConfig(try await api.request("GET", "/settings"))
            loaded = config
            draft = config
            message = nil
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
            store.notice = "判断与分类配置已保存。"
        } catch {
            message = "保存失败。\(error.localizedDescription)"
            if "\(error.localizedDescription)".contains("另一台设备") {
                await load()
                message = "设置已在另一台设备上修改，已载入最新版本，请重新编辑。"
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
