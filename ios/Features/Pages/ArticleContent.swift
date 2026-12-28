import SwiftUI

extension SyncModel {
    /// 需要服务器的动作；同步层没实现时相关入口都不出现。
    var assistant: (any InboxAssistant)? { service as? any InboxAssistant }
}

/// 文章页的上半部分：来源、标题、读到哪一步、提炼、要点和判断，照安卓 ArticlePage。
struct ArticleContent: View {
    let model: HomeModel
    let item: InboxItem
    let detail: RecordDetail
    let sync: SyncModel?
    let open: (HomeRoute) -> Void
    /// 提炼露出来了，页面据此记已读。
    let summaryShown: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var relation: RecordAnalysis.Relation?
    @State private var problem: String?
    @State private var working = false

    private var reading: Reading {
        Reading(detail: detail, paired: sync?.paired ?? false, online: sync?.status?.block != .offline)
    }

    private var sourceURL: URL? {
        if let url = detail.source?.url { return url }
        guard let link = HomeText.link(in: item.text), let url = URL(string: link),
              url.scheme == "http" || url.scheme == "https" else { return nil }
        return url
    }

    private var bodyAvailable: Bool {
        detail.snapshot?.paragraphs.isEmpty == false || (reading.hasBody && detail.synced)
    }

    var body: some View {
        let reading = reading
        VStack(alignment: .leading, spacing: 14) {
            head
            Text(HomeList.title(of: item))
                .tideFont(22, .semibold).foregroundStyle(Tide.ink).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("detail.title")
            if bodyAvailable {
                TidePill(title: "看原文", glyph: .book, primary: false) { open(.snapshot(item.id)) }
                    .accessibilityIdentifier("article.original")
            } else if let url = sourceURL, reading.state != .noBody {
                TidePill(title: "打开原文", glyph: .link, primary: false) { openURL(url) }
            }
            if let title = reading.statusTitle { status(title, reading) }
            if reading.state == .ready, let analysis = detail.analysis {
                summary(analysis)
                if reading.partial { supplementRow }
            }
        }
        .sheet(item: $relation) { relationSheet($0) }
    }

    private var head: some View {
        HStack(spacing: 10) {
            KindTile(glyph: .book, ink: Tide.readInk, background: Tide.readBG, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                let source = Reading.sourceLine(detail.source)
                Text(source.isEmpty ? "阅读" : source).tideFont(13.5).foregroundStyle(Tide.sub)
                Text(Reading.capturedWords(item.createdAt, dates: model.dates)).tideFont(12.5).foregroundStyle(Tide.sub)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func status(_ title: String, _ reading: Reading) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).tideFont(15, .semibold).foregroundStyle(reading.needsAttention ? Tide.rust : Tide.ink)
                if !reading.statusMessage.isEmpty { Text(reading.statusMessage).tideFont(13.5).foregroundStyle(Tide.body) }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(reading.needsAttention ? Tide.warn : Tide.field,
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("article.status")
            // 只读到部分时动作放在要点后面。
            if reading.canAct, let assistant = sync?.assistant, reading.state != .ready {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actions(reading, assistant) }
                    VStack(alignment: .leading, spacing: 10) { actions(reading, assistant) }
                }
            }
            if reading.state == .noBody, !bodyAvailable, let url = sourceURL {
                TidePill(title: "打开原文", glyph: .link, primary: false) { openURL(url) }
            }
            if let problem { Text(problem).tideFont(13.5, .semibold).foregroundStyle(Tide.rust) }
        }
    }

    @ViewBuilder private func actions(_ reading: Reading, _ assistant: any InboxAssistant) -> some View {
        TidePill(title: reading.state == .noBody ? "粘贴正文" : "补充正文", primary: reading.state == .noBody) {
            open(.manual(item.id))
        }
        .fixedSize()
        .accessibilityIdentifier("article.manual")
        if let stage = reading.retryStage {
            TidePill(title: "再试一次", primary: false, enabled: !working) { retry(stage, assistant) }
                .fixedSize()
                .accessibilityIdentifier("article.retry")
        }
    }

    private func retry(_ stage: String, _ assistant: any InboxAssistant) {
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                try await assistant.reprocess(item.id, stage: stage)
                model.announce("已排队，等服务器处理")
            } catch {
                problem = SyncModel.describe(error, fallback: "没能排队，请再试一次。")
            }
            await sync?.refresh()
            await model.refreshItems()
        }
    }

    // MARK: 提炼好了以后

    @ViewBuilder private func summary(_ analysis: RecordAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            heading("提炼")
            Text(analysis.summary).tideFont(16.5).foregroundStyle(Tide.body).lineSpacing(5).textSelection(.enabled)
                .onAppear(perform: summaryShown)
                .accessibilityIdentifier("article.summary")
        }
        if let relation = related(analysis) { relationCard(relation) }
        if !analysis.keyPoints.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                heading("要点")
                ForEach(Array(analysis.keyPoints.enumerated()), id: \.offset) { _, point in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle().fill(Tide.teal).frame(width: 5, height: 5).offset(y: -3)
                        Text(point).tideFont(16.5).foregroundStyle(Tide.body).textSelection(.enabled)
                    }
                }
            }
        }
        if !analysis.assessments.isEmpty { judgeCard(Array(analysis.assessments.prefix(3))) }
    }

    private func heading(_ text: String) -> some View {
        Text(text).tideFont(14.5, .semibold).foregroundStyle(Tide.teal).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var supplementRow: some View {
        if reading.canAct && sync?.assistant != nil {
            HStack(spacing: 10) {
                TidePill(title: "补充正文") { open(.manual(item.id)) }
                    .fixedSize()
                    .accessibilityIdentifier("article.manual")
                if let url = sourceURL { TidePill(title: "打开原文", primary: false) { openURL(url) }.fixedSize() }
            }
        }
    }

    private func judgeCard(_ marks: [RecordAnalysis.Assessment]) -> some View {
        Button { open(.judge(item.id)) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text("内容判断").tideFont(14.5, .semibold).foregroundStyle(Tide.teal)
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    ForEach(marks) { mark in
                        Mark(mark: mark).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous)),
                                    base: Tide.field))
        .accessibilityIdentifier("article.judge")
    }

    /// 只列还找得到的那条记录。
    private func related(_ analysis: RecordAnalysis) -> RecordAnalysis.Relation? {
        analysis.relations.first { $0.itemID != item.id && model.item($0.itemID) != nil }
    }

    private func relationCard(_ relation: RecordAnalysis.Relation) -> some View {
        let other = model.item(relation.itemID)
        return Button { self.relation = relation } label: {
            VStack(alignment: .leading, spacing: 4) {
                if let other { Text(lead(other)).tideFont(13.5).foregroundStyle(Tide.teal) }
                Text(other.map(HomeList.title(of:)) ?? relation.title).tideFont(16, .medium).foregroundStyle(Tide.ink)
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous)),
                                    base: Tide.mint))
        .accessibilityIdentifier("article.relation")
    }

    private func lead(_ other: InboxItem) -> String {
        let what = other.attachments.contains { $0.kind == .audio } ? "说的"
            : other.kind == .article ? "收的这篇" : other.kind == .task ? "记的待办" : "记的"
        let day = model.dates.spokenDay(other.createdAt)
        return "接得上你\(day.first?.isNumber == true ? " " : "")\(day)\(what)"
    }

    private func relationSheet(_ relation: RecordAnalysis.Relation) -> some View {
        let other = model.item(relation.itemID)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("为什么有关").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
                if !relation.reason.isEmpty { Text(relation.reason).tideFont(16.5).foregroundStyle(Tide.body) }
                if let other {
                    if !other.text.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            heading("你写过")
                            Text(other.text).tideFont(15).foregroundStyle(Tide.body).lineLimit(8)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Tide.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    TidePill(title: "打开这条记录", fullWidth: true) {
                        self.relation = nil
                        open(.detail(other.id))
                    }
                }
                TidePill(title: "先收起", primary: false, fullWidth: true) { self.relation = nil }
            }
            .padding(Tide.pageMargin)
            .padding(.top, 8)
        }
        .background(Tide.paper.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(Tide.paperRadius)
    }
}

extension RecordAnalysis.Relation: Identifiable {
    var id: UUID { itemID }
}

/// 一个判断等级：小圆点加文字，好坏不只靠颜色。
struct Mark: View {
    let mark: RecordAnalysis.Assessment

    var body: some View {
        let tone = Reading.tone(mark)
        let ink = tone > 0 ? Tide.teal : tone < 0 ? Tide.rust : Tide.body
        HStack(spacing: 6) {
            Circle().fill(ink).frame(width: 7, height: 7)
            Text(mark.levelLabel.isEmpty ? "未提供等级" : mark.levelLabel).tideFont(15, .medium).foregroundStyle(ink)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mark.label)：\(mark.levelLabel)")
    }
}
