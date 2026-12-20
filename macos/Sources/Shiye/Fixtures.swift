import Foundation

enum Fixtures {
    static func entries() -> [Entry] {
        let date = Date()
        var article = Entry(kind: .article, title: "让交接班少漏一件事", originalText: "车间交接手记", source: .wechat)
        article.paragraphs = [
            Paragraph(id: "1", title: "为什么容易漏", text: "夜班接班前，最费时的是核对那些还没结束的异常。"),
            Paragraph(id: "2", title: "未闭环的三件事", text: "每条写清三件事，发生了什么、谁负责、什么时候复查。夜班交接只保留还没闭环的事项。"),
            Paragraph(id: "3", title: "交班前复述", text: "离开前，让接班人用自己的话复述一次，找到双方理解不一致的地方。")
        ]
        article.reading = Reading(judgment: "值得选读", reason: "你在整理夜班交接表。第 2、3 段可以直接用上，开头的背景可以略过。",
                                  summary: "只交接未闭环的事项，写明负责人和复查点。离开前，让接班人用自己的话复述一次，找到双方理解不一致的地方。",
                                  recommendations: [
                                    Recommendation(paragraphId: "2", reason: "三个字段可以直接用在交接表上。"),
                                    Recommendation(paragraphId: "3", reason: "用一次复述找到责任人不明的事项。")
                                  ])
        article.sourceUrl = URL(string: "https://example.com/shift-handover")
        var idea = Entry(kind: .idea, title: "用语音做夜班交接", originalText: "能不能让班长说一段话，自动整理出夜班交接清单？最后再由本人核对。", source: .voice)
        idea.skill = .feasibility
        idea.messages = [
            Message(role: .assistant, text: "最近一次回拨，是为了确认哪条信息？", skill: .grillMe),
            Message(role: .user, text: "不知道谁负责复查停机设备。", skill: .grillMe),
            Message(role: .assistant, text: "先试一周。班长录完后，只核对负责人和复查时间。记下夜班回拨的次数，也记下人名识别错了几次。\n\n你想先在哪个班组试一次？", skill: .feasibility)
        ]
        var task = Entry.capture("明天下午提醒我核对试产清单。", kind: .task, audioId: nil)
        task.title = "核对试产清单"
        task.snoozedUntil = date.addingTimeInterval(24 * 3600)
        var repo = Entry(kind: .article, title: "Local Notes 离线笔记引擎", originalText: "离线收录和增量同步", source: .github)
        repo.paragraphs = [Paragraph(id: "1", title: "同步", text: "恢复网络后，按记录编号去重。")]
        repo.sourceUrl = URL(string: "https://github.com/example/local-notes")
        var undated = Entry(kind: .task, title: "整理供应商打样反馈", originalText: "看看哪些尺寸需要再确认。")
        undated.reminder = Reminder()
        var failed = Entry(kind: .article, title: "工位看板的五种布局", originalText: "https://example.com/unreadable", source: .web)
        failed.sourceUrl = URL(string: failed.originalText)
        failed.processingError = "只收到了链接。示例正文不可读。可以重试，也可以贴入正文。"
        var archived = Entry(kind: .note, title: "车间观察", originalText: "样例归档。")
        archived.archived = true
        return [article, idea, task, repo, undated, failed, archived].enumerated().map { index, entry in
            var dated = entry
            dated.createdAt = date.addingTimeInterval(Double(-index * 1800))
            return dated
        }
    }
}
