#if os(iOS) && ACCEPTANCE
import Foundation

/// 商店截图用的虚构资料：一座阳台上的香草。全部当作服务器已有的记录写进来，不会上传，也不含任何人名、地址。
@MainActor enum StoreFixture {
    static func seed() async throws {
        let library = try await LibraryHost.shared.library()
        let store = library.store
        let calendar = Calendar.current
        let now = Date()
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        func at(_ day: Int, _ hour: Int) -> Date {
            let date = calendar.date(byAdding: .day, value: day, to: now)!
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date)!
        }
        func record(_ id: UUID, _ type: String, _ text: String, _ captured: Date) -> RemoteItem {
            RemoteItem(id: id, version: 1, type: type, bodyText: text, capturedAt: captured, deletedAt: nil,
                       archived: false, processingPolicy: nil, task: nil)
        }

        let noteID = UUID()
        let noteText = "阳台香草里的迷迭香叶尖有点发黄，可能是浇多了"
        try await store.adoptRemote(record(noteID, "note", noteText, ago(26)))

        let articleID = UUID(), snapshotID = UUID()
        let title = "阳台香草怎么过夏"
        let water = "清晨浇透一次，正午高温时不要浇水。表土两指深发干，再浇下一次。"
        var article = record(articleID, "article", "周末照这篇看看，哪几盆要挪到阴处", ago(3))
        article.title = title
        article.source = .init(kind: "web", siteName: "园艺手册")
        article.extraction = .init(state: "succeeded", coverage: "full", snapshotId: snapshotID)
        article.analysis = .init(
            snapshotId: snapshotID, coverage: "full",
            summary: "高温天先护住根部。浇水看土壤湿度，不看日历。",
            keyPoints: ["清晨浇透，正午不浇。", "表土两指深发干再浇。", "迷迭香和百里香怕涝，宁干一点。"],
            assessments: [  // 维度和等级文字照服务端默认设置
                .init(dimension: "clickbait", label: "标题党", level: "low", levelLabel: "标题相符",
                      reason: "标题问的事，正文答了。", higherIsBetter: false),
                .init(dimension: "advertorial", label: "软广", level: "low", levelLabel: "无推广",
                      reason: "没有推销商品或服务。", higherIsBetter: false),
                .init(dimension: "knowledge", label: "知识含量", level: "medium", levelLabel: "有些干货",
                      reason: "给了三种香草的做法，没有比较花盆材质。", higherIsBetter: true)
            ],
            relations: [.init(itemId: noteID, title: noteText, reason: "这篇说到迷迭香怕涝，和你记下的叶尖发黄是同一件事。")])
        try await store.adoptRemote(article)
        let snapshot = RemoteSnapshot(id: snapshotID, itemId: articleID, title: title, coverage: "full", paragraphs: [
            .init(id: "heat", index: 0, sectionIndex: 0, kind: "text", text: "盛夏的花盆升温很快，先给根部遮一遮。"),
            .init(id: "water", index: 1, sectionIndex: 0, kind: "text", text: water)
        ])
        try await store.cache(snapshot, "snapshot", id: snapshotID.uuidString, parent: articleID)

        func task(_ text: String, _ remindAt: Date, _ captured: Date) async throws {
            var item = record(UUID(), "task", text, captured)
            item.task = .init(status: "open", completedAt: nil, reminder: .init(
                id: UUID(), itemId: item.id, version: 1, planVersion: 1, status: "scheduled", remindAt: remindAt,
                deliveries: nil))
            try await store.adoptRemote(item)
        }
        try await task("给花店回电话", at(0, 18), ago(2))
        try await task("续借图书馆的两本书", at(1, 10), ago(5))

        try await store.adoptRemote(record(UUID(), "idea", "给香草做一张浇水记录表", ago(1)))
        try await store.adoptRemote(record(UUID(), "idea", "周末读完那篇讲潮汐的长文章", ago(30)))
        try await store.adoptRemote(record(UUID(), "note", "新买的花盆底部要多钻两个孔", ago(50)))

        try await store.saveQuestion(.init(
            id: UUID(), question: "阳台的香草夏天怎么浇水？", status: "succeeded", grounded: true,
            answer: "清晨浇透，正午不浇；表土两指深发干了再浇。迷迭香更怕涝，你记过它叶尖发黄，可以先停几天。",
            gap: "记录里没有连续阴雨天的做法。",
            citations: [
                .init(n: 1, itemId: articleID, title: title, field: "snapshot", paragraphId: "water", quote: water),
                .init(n: 2, itemId: noteID, title: noteText, field: "body", quote: noteText)
            ], createdAt: ago(0.5)))
        try await store.addRecentSearch("香草")
    }
}
#endif
