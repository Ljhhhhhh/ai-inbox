#if os(iOS) && ACCEPTANCE
import Foundation

/// 合成的本机记录和缓存。系统审计从正常页面入口访问，无需等待处理或调用模型。
@MainActor enum AccessibilityFixture {
    static func seed() async throws {
        let library = try await LibraryHost.shared.library()
        let store = library.store
        let now = Date()
        let snapshotID = UUID()
        let article = RemoteItem(
            id: UUID(), version: 1, type: "article", bodyText: "城市花园的浇水记录", capturedAt: now,
            deletedAt: nil, archived: false, processingPolicy: nil, task: nil,
            title: "城市花园的浇水记录", source: .init(kind: "web", siteName: "园艺手册"),
            extraction: .init(state: "succeeded", coverage: "partial", snapshotId: snapshotID),
            analysis: .init(snapshotId: snapshotID, coverage: "partial", summary: "先看土壤，再决定是否浇水。",
                            keyPoints: ["雨后可以少浇一次。"], assessments: [
                                .init(dimension: "knowledge", label: "知识密度", level: "medium", levelLabel: "中",
                                      reason: "只举了一个例子，还需要核对其他季节。")
                            ]))
        try await store.adoptRemote(article)
        let snapshot = RemoteSnapshot(id: snapshotID, itemId: article.id, title: "城市花园的浇水记录",
                                      coverage: "partial", paragraphs: [
                                        .init(id: "garden-water", index: 0, sectionIndex: 0, kind: "text",
                                              text: "雨后检查土壤。如果土壤仍湿润，可以等一天再浇水。")
                                      ])
        try await store.cache(snapshot, "snapshot", id: snapshot.id.uuidString, parent: article.id)
        try await store.saveQuestion(.init(
            id: UUID(), question: "雨后还需要浇水吗？", status: "succeeded", grounded: true,
            answer: "先检查土壤湿度，再决定是否浇水。", gap: "资料没有说明冬天的浇水间隔。",
            citations: [.init(n: 1, itemId: article.id, title: article.title, field: "paragraph",
                              paragraphId: "garden-water", quote: "雨后检查土壤。")], createdAt: now))
        try await store.saveDraft(.init(id: UUID(), version: 1, status: "draft", title: "花园观察",
                                        text: "雨后先检查土壤湿度。", targets: [],
                                        sources: [.init(itemId: article.id, title: article.title)], updatedAt: now))
        try await store.saveMessages([
            .init(id: UUID(), itemId: article.id, seq: 1, role: "user", text: "还有哪些要观察？",
                  status: "succeeded", createdAt: now),
            .init(id: UUID(), itemId: article.id, seq: 2, role: "assistant", text: "可以记下气温与下雨时间。",
                  status: "succeeded", createdAt: now)
        ])
        AskDrafts(defaults: library.local).save(.init(text: "怎样记录每次浇水？"))
        try await store.addRecentSearch("城市花园")

        for (kind, title) in [(InboxKind.idea, "把花盆移到有晨光的地方"), (.task, "修好阳台的花架"),
                              (.note, "阳台新长出两片叶子")] {
            _ = try await store.apply(.capture(id: UUID(), draft: InboxDraft(text: title, selectedKind: kind)))
        }
        let conflictID = UUID()
        let old = RemoteItem(id: conflictID, version: 1, type: "note", bodyText: "盆栽观察",
                             capturedAt: now.addingTimeInterval(-86_400), deletedAt: nil, archived: false,
                             processingPolicy: nil, task: nil)
        try await store.adoptRemote(old)
        guard let item = try await store.load().items.first(where: { $0.id == conflictID }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let local = "盆栽观察，叶子还是绿色。"
        _ = try await store.apply(.edit(item: item, text: local))
        guard let pending = try await store.queuedIntents(itemID: conflictID).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        let remote = RemoteItem(id: conflictID, version: 2, type: "note", bodyText: "盆栽观察，发现了新叶。",
                                capturedAt: old.capturedAt, deletedAt: nil, archived: false, processingPolicy: nil, task: nil)
        try await store.rejectSync(pending, SyncIssue(message: "两边改得不一样", remoteID: conflictID,
                                                      conflictID: UUID(), localText: local), remote: remote)
    }
}
#endif
