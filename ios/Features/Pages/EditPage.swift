import SwiftUI

/// 改这一页：标题、记录文字、备注和类型。点「保存修改」才写进去。
struct EditPage: View {
    let model: HomeModel
    let id: UUID
    let reschedule: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EditDraft
    @State private var more = false
    @State private var error: String?
    @State private var saving = false
    @State private var conflicted: Conflict?

    private struct Conflict: Identifiable {
        let id = UUID()
        let fields: [EditDraft.Field]
    }

    init(model: HomeModel, id: UUID, reschedule: @escaping (UUID) -> Void) {
        self.model = model
        self.id = id
        self.reschedule = reschedule
        _draft = State(initialValue: EditDraft.load(id, from: model.local))
    }

    var body: some View {
        Group {
            if let item = model.item(id) {
                form(item)
            } else {
                ScrollView {
                    TideState(glyph: .inbox, title: "这条记录不在了", detail: "它可能刚被撤销或删除。返回首页看看其他内容。")
                        .padding(Tide.pageMargin)
                }
            }
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("改这一页")
        .navigationBarTitleDisplayMode(.inline)
        .pageToast(model)
    }

    private func form(_ item: InboxItem) -> some View {
        // 文章的记录文字多半只是一条链接，标题排在前面。
        let titleFirst = item.kind == .article
        let chosen = InboxKind(rawValue: draft.value(.kind, of: item)) ?? item.kind
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if titleFirst { field(.title, item, size: 20) }
                field(.body, item, size: 16.5)
                Text("这是").tideFont(12.5, .semibold).foregroundStyle(Tide.teal)
                TideChips(options: [InboxKind.idea, .article, .task, .note], selected: chosen, label: { $0.label }) {
                    draft.set(.kind, $0.rawValue, of: item)
                    draft.store(id, in: model.local)
                    error = nil
                }
                if item.kind == .task && item.reminderAt != nil && item.completedAt == nil && chosen != .task {
                    Text("改类型会取消这条待办的提醒。").tideFont(13.5).foregroundStyle(Tide.rust)
                }
                if chosen == .task && item.kind != .task {
                    Text("存好后它是一件待办，不会自动提醒。要提醒，打开它补个时间。").tideFont(13.5).foregroundStyle(Tide.sub)
                }
                if more {
                    if !titleFirst { field(.title, item, size: 16.5) }
                    field(.note, item, size: 16.5)
                } else {
                    TidePill(title: titleFirst ? "改备注" : "改标题和备注", primary: false) { more = true }
                        .accessibilityIdentifier("edit.more")
                }
                if let error {
                    Text(error).tideFont(14, .semibold).foregroundStyle(Tide.rust).accessibilityIdentifier("edit.error")
                }
            }
            .padding(.horizontal, Tide.pageMargin)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { bar(item, chosen: chosen) }
        .onAppear { more = more || draft.changed.contains(.note) || (!titleFirst && draft.changed.contains(.title)) }
        .sheet(item: $conflicted) { conflictSheet($0.fields, item: item) }
    }

    private func bar(_ item: InboxItem, chosen: InboxKind) -> some View {
        let open = item.completedAt == nil && !["paused", "dropped"].contains(item.taskStatus ?? "")
        return HStack(spacing: 10) {
            if item.kind == .task && chosen == .task && open {
                TidePill(title: item.reminderAt == nil ? "补个时间" : "换个时间", glyph: .clock, primary: false) {
                    reschedule(id)
                }
                .fixedSize()
            }
            TidePill(title: "保存修改", enabled: !saving && !draft.changed.isEmpty, fullWidth: true) {
                submit(item, confirmed: false)
            }
            .accessibilityIdentifier("edit.save")
        }
        .padding(.horizontal, Tide.pageMargin)
        .padding(.vertical, 8)
        .background(Tide.paper)
    }

    private func field(_ field: EditDraft.Field, _ item: InboxItem, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(field.label).tideFont(12.5, .semibold).foregroundStyle(Tide.teal).accessibilityHidden(true)
            TextField(field.label, text: Binding(get: { draft.value(field, of: item) }, set: {
                guard $0 != draft.value(field, of: item) else { return }
                draft.set(field, $0, of: item)
                draft.store(id, in: model.local)
                error = nil
            }), axis: .vertical)
            .tideFont(size, field == .title ? .semibold : .regular)
            .foregroundStyle(Tide.ink)
            .tint(Tide.teal)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(Tide.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityLabel(field.label)
            .accessibilityIdentifier("edit.\(field.rawValue)")
        }
    }

    private func conflictSheet(_ fields: [EditDraft.Field], item: InboxItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("这页在别处改过").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
                ForEach(fields, id: \.self) { field in
                    version("现在的\(field.label)", shown(EditDraft.current(field, of: item), field), Tide.field)
                    version("你的草稿", shown(draft.value(field, of: item), field), Tide.mint)
                }
                HStack(spacing: 10) {
                    TidePill(title: "先留着", primary: false, fullWidth: true) { conflicted = nil }
                    TidePill(title: "用这份草稿", fullWidth: true) {
                        conflicted = nil
                        submit(item, confirmed: true)
                    }
                    .accessibilityIdentifier("edit.overwrite")
                }
            }
            .padding(Tide.pageMargin)
            .padding(.top, 8)
        }
        .background(Tide.paper.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(Tide.paperRadius)
    }

    private func shown(_ value: String, _ field: EditDraft.Field) -> String {
        if value.isEmpty { return "（空白）" }
        return field == .kind ? InboxKind(rawValue: value)?.label ?? value : value
    }

    private func version(_ title: String, _ text: String, _ background: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).tideFont(12.5, .semibold).foregroundStyle(Tide.teal)
            Text(text).tideFont(15).foregroundStyle(Tide.body)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func submit(_ item: InboxItem, confirmed: Bool) {
        guard !saving else { return }
        let clashing = draft.conflicts(with: item)
        if !confirmed && !clashing.isEmpty {
            conflicted = Conflict(fields: clashing)
            return
        }
        let changes: RecordChanges
        do {
            changes = try draft.changes(to: item)
        } catch {
            self.error = error.localizedDescription
            return
        }
        saving = true
        Task {
            defer { saving = false }
            var saved = changes.isEmpty
            if !saved { saved = await model.save(id, changes) }
            if saved {
                EditDraft.clear(id, in: model.local)
                draft = EditDraft()
                dismiss()
            } else {
                error = "没能保存修改，草稿还在。"
            }
        }
    }
}
