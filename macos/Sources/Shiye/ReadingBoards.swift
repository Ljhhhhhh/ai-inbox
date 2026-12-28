#if DEBUG
import AppKit

/// `SHIYE_BOARD=read-<名字>`：阅读和记录页的各种情况。只在隔离样例里写入。
extension Store {
    static let readingBoards = ["summary", "original", "extracting", "failed", "chat", "chat-failed", "chat-empty",
                                "idea", "note-edit", "files", "conflict", "long", "original-image",
                                "original-description", "original-ocr", "chat-citation", "extracting-analysis"]

    func showReadingBoard(_ name: String) {
        guard fixture else { return }
        let now = Date()
        var article = Entry(kind: .article, title: "海边摄影，试试把快门放慢", originalText: "https://example.com/slow-shutter", source: .wechat)
        article.sourceUrl = URL(string: article.originalText)
        article.siteName = "潮汐摄影笔记"
        article.bookmarked = false
        article.snapshotId = "board"
        article.extractionState = "succeeded"
        article.captureNotes = ["下次去东边那片礁石滩试试。"]
        article.paragraphs = [
            Paragraph(id: "h1", title: "日落后的窗口", text: "日落后的窗口", kind: "heading"),
            Paragraph(id: "p1", title: "日落后的窗口", text: "日落后二十到四十分钟，天空还留着颜色，光线已经弱到能开半秒。这段时间不长，构图要提前定好。", kind: "paragraph"),
            Paragraph(id: "p2", title: "日落后的窗口", text: "等到你觉得天黑了，相机看到的颜色才刚刚开始。", kind: "quote"),
            Paragraph(id: "p3", title: "日落后的窗口", text: "快门 1/2 秒\n光圈 f/11\nISO 100", kind: "code"),
            Paragraph(id: "p4", title: "日落后的窗口", text: "先拍一张看高光有没有溢出，再决定要不要收光圈。\n- 脚架压低\n- 挂上包，海风里更稳", kind: "paragraph"),
            Paragraph(id: "h2", title: "图 1", text: "图 1", kind: "heading"),
            Paragraph(id: "p5", title: "图 1", text: "画面描述：傍晚的灯塔和拍成雾状的海浪。", kind: "paragraph")
        ]
        article.reading = Reading(
            judgment: "值得读", reason: "", summary: "想把海浪拍成雾，关键在减光。日落前后一小时光线够弱，不加滤镜也能到半秒；再亮就要用减光镜。先定构图，再从半秒往上试，比一开始就拍三十秒更容易出片。",
            recommendations: [], category: "摄影",
            keyPoints: ["半秒留得住浪的形状，八秒以上才会成雾。", "脚架压低，挂上包，海风里比升高更稳。", "先对焦再装减光镜，装上以后关掉自动对焦。"],
            assessments: [
                Assessment(dimension: "knowledge", label: "知识增量", level: "high", levelLabel: "干货多", reason: "给了每档快门对应的效果，能直接照着试"),
                Assessment(dimension: "credibility", label: "可信度", level: "medium", levelLabel: "中", reason: "经验来自作者自己，没有对照样片"),
                Assessment(dimension: "clickbait", label: "标题党", level: "low", levelLabel: "低", reason: "标题和内容一致")
            ])

        var idea = Entry(kind: .idea, title: "周末把阳台的花架挪到东边，上午晒得到太阳，薄荷应该能活。",
                         originalText: "周末把阳台的花架挪到东边，上午晒得到太阳，薄荷应该能活。", source: .voice)
        var note = Entry(kind: .article, title: "东边阳台上午九点到十二点有直射光", originalText: "东边阳台记录", source: .web)
        note.paragraphs = [Paragraph(id: "1", title: "阳台", text: "东边阳台上午九点到十二点有直射光，薄荷和罗勒都能长。")]
        note.createdAt = now.addingTimeInterval(-86400 * 130)

        var entry = article
        var tab = DetailTab.reading
        var anchor: String?
        var citationAnchor: String?
        var extra: [Entry] = []
        switch name {
        case "original":
            tab = .snapshot
            anchor = "p1"
        case "original-image", "original-description", "original-ocr":
            entry.paragraphs.append(Paragraph(id: "p6", title: "图 1",
                text: "画面描述：灯塔旁有一块说明牌。\n图中文字：海风摄影示范。"
                    + String(repeating: "先拍一张，看浪有没有过曝。", count: 13), kind: "paragraph"))
            citationAnchor = name == "original-image" ? "h2" : name == "original-description" ? "p5" : "p6"
        case "extracting", "extracting-analysis":
            // 仅演示已连接的状态。地址与设置不匹配，不能创建 API 客户端。
            credentials = Credentials(token: "board", server: "https://shiye.example.invalid")
            entry.reading = nil
            if name == "extracting" {
                entry.paragraphs = []
                entry.snapshotId = nil
                entry.extractionState = "pending"
            }
            entry.processingPending = true
        case "failed":
            entry.reading = nil
            entry.paragraphs = []
            entry.snapshotId = nil
            entry.extractionState = "failed"
            entry.processingError = "这个网站要登录才能看。链接已保存。"
        case "chat", "chat-failed":
            tab = .discussion
            entry.messages = [
                Message(role: .user, text: "没有减光镜，手机能拍出雾的效果吗？", skill: .general),
                Message(role: .assistant, text: "可以试两种办法。一是等日落后二十分钟，夜景模式会把快门拉到一两秒；二是连拍后用软件叠加，效果接近长曝光。\n\n文章没有提到手机，第二种是推断，先拿一段浪试一次再决定。",
                        skill: .general, citations: [Citation(entryId: entry.id, paragraphId: "p1", title: "日落后的窗口", source: "公众号", quote: "日落后二十到四十分钟")]),
                Message(role: .user, text: "那礁石滩几点去合适？", skill: .general)
            ]
            if name == "chat-failed" {
                entry.messages.append(Message(role: .assistant, text: "", skill: .general, status: "failed", error: "服务器这次没有回应，你的问题还在。"))
            }
        case "chat-empty":
            tab = .discussion
            DetailDrafts.shared.replies[entry.id] = nil
        case "chat-citation":
            let selected = Message(role: .assistant, text: "被引用的对话：没有滤镜时先试半秒。", skill: .general)
            entry.messages = (1...8).map { Message(role: .user, text: "拍海浪时怎么安排第 \($0) 档？", skill: .general) }
            entry.messages.insert(selected, at: 4)
            citationAnchor = "message-\(selected.id.wire)"
        case "idea":
            entry = idea
            extra = [note]
            updateSettings { $0.skippedAssociationUntil = nil }
        case "note-edit":
            idea.kind = .note
            idea.source = .text
            idea.originalText = "净水器滤芯型号 PF-05，半年一换"
            idea.title = idea.originalText
            entry = idea
            DetailDrafts.shared.edits[entry.id] = "净水器滤芯型号 PF-05，半年一换。\n上次更换：六月。"
        case "files":
            idea.kind = .note
            idea.source = .text
            idea.originalText = "净水器滤芯型号 PF-05，半年一换"
            idea.title = idea.originalText
            idea.attachments = boardAttachments()
            entry = idea
        case "conflict":
            entry = Entry(kind: .note, title: "滤芯型号 PF-05，半年一换", originalText: "滤芯型号 PF-05，半年一换", source: .text)
        case "long":
            entry.title = "海边摄影，试试把快门放慢：从半秒开始，一直到三十秒，每一档分别会拍出什么样的浪，以及风大的时候脚架应该怎么摆"
            if var reading = entry.reading {
                reading.summary = String(repeating: reading.summary, count: 3)
                reading.keyPoints = (reading.keyPoints ?? []) + (reading.keyPoints ?? [])
                entry.reading = reading
            }
            entry.author = "一位名字特别长的海边摄影爱好者与长期观察者"
        default:
            break
        }
        entry.createdAt = now
        transaction { db in
            db.entries = [entry] + extra
            db.intents = []
            db.failedIntents = []
            db.conflicts = [:]
            if name == "conflict" {
                var server = entry
                server.title = "滤芯型号 PF-06，一年一换"
                server.originalText = server.title
                server.version = 3
                db.remoteEntries = [server]
                db.entries = [server]
                db.conflicts[entry.id.wire] = entry
                db.conflictPatches = [entry.id.wire: WireRequest(method: "PATCH", path: "/items/\(entry.id.wire)",
                    body: Data(#"{"title":"滤芯型号 PF-05，半年一换","base_version":2}"#.utf8))]
            }
        }
        if let citationAnchor {
            openDetailCitation(Citation(entryId: entry.id, paragraphId: citationAnchor,
                                       title: entry.displayTitle, source: "样例", quote: ""), returnTo: .seek)
        } else {
            open(entry.id, tab: tab, anchor: anchor)
        }
    }

    private func boardAttachments() -> [Attachment] {
        var result: [Attachment] = []
        for (index, color) in [NSColor.systemTeal, .systemOrange, .systemBlue].enumerated() {
            let image = NSImage(size: NSSize(width: 400, height: 260), flipped: false) { rect in
                color.setFill()
                rect.fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: 150, y: 90, width: 90, height: 90)).fill()
                return true
            }
            if let tiff = image.tiffRepresentation, let data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
               let saved = try? MediaImport.saveBlob(data: data, kind: "image", filename: "礁石滩\(index + 1).png", mimeType: "image/png", into: self) {
                result.append(saved)
            }
        }
        if let file = try? MediaImport.saveBlob(data: Data(repeating: 37, count: 2_100_000), kind: "file", filename: "安装说明.pdf",
                                                mimeType: "application/pdf", into: self) {
            result.append(file)
        }
        return result
    }
}
#endif
