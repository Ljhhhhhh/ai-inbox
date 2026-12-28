import SwiftUI

/// 还没传完的：按记录归拢，说清为什么还在手机里。
struct PendingPage: View {
    let model: HomeModel
    let sync: SyncModel
    let open: (HomeRoute) -> Void

    private struct Row: Identifiable {
        let id: UUID
        let items: [SyncPendingItem]
        let conflict: SyncConflict?
    }

    private var rows: [Row] {
        guard let status = sync.status else { return [] }
        var order: [UUID] = []
        for id in status.conflicts.map(\.itemID) + status.pending.map(\.itemID) where !order.contains(id) {
            order.append(id)
        }
        return order.map { id in
            Row(id: id, items: status.pending.filter { $0.itemID == id }, conflict: status.conflicts.first { $0.itemID == id })
        }
    }

    var body: some View {
        let rows = rows
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if let status = sync.status {
                    if rows.isEmpty {
                        let done = status.connection != nil && status.lastSyncedAt != nil && status.block == nil
                        TideState(glyph: done ? .tick : .inbox, title: done ? "都传完了" : "没有要传的",
                                  detail: status.connection == nil ? "还没连服务器，记录只存在这台手机上。"
                                      : status.lastSyncedAt.map { SyncText.syncedAgo($0, dates: model.dates) + "同步过。" }
                                      ?? "还没同步成功过。")
                    } else {
                        Text("还有 \(rows.count) 条没传完").tideFont(20, .semibold).foregroundStyle(Tide.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text(SyncText.pendingWhy(status)).tideFont(13.5).foregroundStyle(Tide.sub)
                        ForEach(rows) { row($0, status: status) }
                    }
                } else if sync.statusFailed {
                    TideState(glyph: .close, title: "读不出待传状态", detail: "记录没有被改动。") {
                        TidePill(title: "再试一次") { Task { await sync.refresh() } }
                    }
                } else {
                    ProgressView("正在读取")
                }
                if let problem = sync.problem {
                    Text(problem).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                }
                if sync.canSend {
                    TidePill(title: sync.work == .syncing ? "正在同步…" : "现在同步一次",
                             enabled: sync.work == nil, fullWidth: true) {
                        Task { if let result = await sync.syncNow() { model.announce(result) } }
                    }
                    .padding(.top, 8)
                    .accessibilityIdentifier("pending.sync")
                }
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .refreshable { await sync.refresh() }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("还没传完的")
        .navigationBarTitleDisplayMode(.inline)
        .pageToast(model)
        .task { await sync.refresh() }
    }

    private func row(_ row: Row, status: SyncStatus) -> some View {
        let item = model.item(row.id)
        let title = item.map(HomeList.title(of:))
            ?? row.conflict.flatMap { $0.localText.split(whereSeparator: \.isNewline).first.map(String.init) }
            ?? "已删除的记录"
        let intents = row.items.map(\.intent)
        var lines: [String] = []
        for line in intents.map(SyncText.pendingLine) where !lines.contains(line) { lines.append(line) }
        let reasons = row.items.compactMap { if case .rejected(let reason) = $0.state { reason } else { nil } }
        let route: HomeRoute? = row.conflict.map { .conflict($0.id) } ?? item.map { .detail($0.id) }

        return Button { route.map(open) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).tideFont(16, .medium).foregroundStyle(Tide.ink).lineLimit(2)
                    if let conflict = row.conflict {
                        Text(conflict.serverDeleted ? "这页在别处删掉了，点开决定留不留" : "两边改得不一样，点开选一版").tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                    }
                    ForEach(lines, id: \.self) { Text($0).tideFont(13.5).foregroundStyle(Tide.sub) }
                    ForEach(reasons, id: \.self) { Text($0).tideFont(13.5).foregroundStyle(Tide.rust) }
                    if status.connection != nil, let warning = SyncText.staleAlarmWarning(intents) {
                        Text(warning).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if route != nil {
                    TideIcon(.left, size: 14).rotationEffect(.degrees(180)).foregroundStyle(Tide.teal)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 54)
        }
        .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous)), base: Tide.field))
        .disabled(route == nil)
    }
}
