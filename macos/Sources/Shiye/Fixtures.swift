import AppKit
import SwiftUI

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

    /// 主窗口画板的名字。日期全部相对 `now` 的当天给出，什么时刻跑都是同一种状态。
    static let boards = ["due", "alldone", "nodue", "overdue", "todo", "article", "empty", "bookmarks",
                         "small", "collapsed", "offline", "long", "many"]

    static func board(_ name: String, now: Date = Date(), calendar: Calendar = .current) -> [Entry] {
        let start = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: start) ?? start
        let lastMinute = calendar.date(bySettingHour: 23, minute: 59, second: 0, of: start) ?? now
        // 今天还没到的提醒：离现在几小时，但不跨到明天
        func later(_ hours: Double) -> Date { ReminderPick.minute(min(now.addingTimeInterval(hours * 3600), lastMinute)) }
        func today(_ fraction: Double) -> Date { start.addingTimeInterval(now.timeIntervalSince(start) * fraction) }
        func before(_ hour: Int, _ minute: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: yesterday) ?? yesterday
        }
        func make(_ kind: Kind, _ title: String, _ text: String, _ created: Date) -> Entry {
            var entry = Entry(kind: kind, title: title, originalText: text)
            entry.createdAt = created
            return entry
        }
        func task(_ title: String, _ date: Date, _ created: Date) -> Entry {
            var entry = make(.task, title, title, created)
            entry.reminder = Reminder(status: .scheduled, date: date)
            return entry
        }
        func article(_ title: String, _ summary: String, _ category: String, _ mark: Assessment, _ created: Date) -> Entry {
            var entry = make(.article, title, summary, created)
            entry.paragraphs = [Paragraph(id: "1", title: "正文", text: summary)]
            entry.reading = Reading(judgment: mark.levelLabel, reason: mark.reason, summary: summary, recommendations: [],
                                    oneLine: summary, category: category, assessments: [mark])
            entry.sourceUrl = URL(string: "https://example.com/reading")
            return entry
        }
        let worth = Assessment(dimension: "knowledge", label: "知识量", level: "high", levelLabel: "值得读", reason: "步骤写得具体。")
        let skim = Assessment(dimension: "clickbait", label: "标题", level: "high", levelLabel: "可以略读", reason: "开头铺垫较长。")

        var call = task("给王老师回电话", later(2), today(0.5))
        var shirt = task("取干洗的衬衫", later(3), today(0.9))
        var photo = article("海边摄影，试试把快门放慢", "慢门要减光，先从半秒试起", "摄影", worth, today(0.7))
        photo.read = false
        var idea = make(.idea, "周末把阳台的花架挪到东边", "周末把阳台的花架挪到东边\n上午晒得到太阳，薄荷应该能活", today(0.6))
        var lighthouse = article("灯塔看守人的一天", "最后一座有人值守的灯塔，仍在手写天气记录", "人物", skim, before(21, 6))
        lighthouse.bookmarked = true
        let filter = make(.note, "净水器滤芯型号 PF-05，半年一换", "净水器滤芯型号 PF-05，半年一换", before(19, 30))
        var roads = article("为什么老城区的路总是弯的", "路跟着旧河道和地界走", "城市", worth, before(12, 15))
        roads.read = false

        var list = [call, shirt, photo, idea, lighthouse, filter, roads]
        switch name {
        case "nodue":
            call.reminder?.date = calendar.date(byAdding: .day, value: 1, to: later(2))
            shirt.reminder?.date = calendar.date(byAdding: .day, value: 3, to: later(3))
            list = [call, shirt, photo, idea, lighthouse, filter, roads]
        case "overdue":
            call.reminder?.date = before(16, 30)
            var proposed = task("给花市打电话订土", later(4), today(0.4))
            proposed.reminder?.status = .proposed
            var failed = make(.article, "潮汐表怎么看", "https://example.com/tide", before(10, 0))
            failed.sourceUrl = URL(string: failed.originalText)
            failed.processingError = "只收到了链接，正文不可读。"
            list = [call, shirt, proposed, photo, idea, failed, filter]
        case "empty":
            list = [photo, filter].map { entry in
                var archived = entry
                archived.archived = true
                return archived
            }
        case "long":
            call.title = "给王老师回电话，顺便确认下周三家长会的时间、地点，还有要不要带上学期的成绩单和那本借阅册"
            photo.title = "一篇标题特别长的文章：在海边拍慢门照片时，减光镜、三脚架和快门线到底哪一样不能省，以及没有它们时的替代办法"
            idea.originalText = String(repeating: "阳台花架", count: 30)
            var link = make(.article, "https://example.com/a/very/long/path/that/never/breaks/because/it/has/no/spaces/at/all",
                            "https://example.com/a", today(0.95))
            link.sourceUrl = URL(string: link.title)
            list = [call, shirt, link, photo, idea, lighthouse, filter]
        case "many":
            list = [call, shirt] + (0..<2000).map { index in
                let created = now.addingTimeInterval(Double(-index) * 5400)
                return index % 3 == 0
                    ? article("第 \(index + 1) 篇样例文章", "用来检查长列表滚动是否顺畅", "样例", worth, created)
                    : make(index % 3 == 1 ? .idea : .note, "第 \(index + 1) 条样例记录", "用来检查长列表滚动是否顺畅", created)
            }
        default:
            break
        }
        return list
    }
}

// MARK: - `SHIYE_BOARD=set-…`：设置、连接、添加手机和首次使用

#if DEBUG
extension Fixtures {
    /// 只改本次进程的内存状态和隔离目录，不联网、不碰钥匙串。`set-parts` 返回要换上的画板。
    @MainActor static func settingsBoard(_ board: String, store: Store) -> NSView? {
        store.nextAutomaticSync = .distantFuture
        let server = "https://shiye.example.invalid"
        func paired() {
            let now = Date()
            _ = store.transaction {
                $0.settings.server = server
                $0.settings.serverId = "board"
                $0.settings.deviceId = UUID()
                $0.settings.isPrimary = true
                $0.settings.localNotifications = true
                $0.settings.lastSync = now.addingTimeInterval(-240)
            }
            store.credentials = Credentials(token: "board", server: server)
            store.capabilities = ServerCapabilities(["ai": ["available": true, "provider": "example", "model": "demo-model",
                "inference_location": "你的服务器", "data_sent": "当前这条记录的正文和你的追问。"]])
        }
        func open(_ tab: Store.SettingsTab) { store.openSettingsOverlay(tab: tab) }

        switch board {
        case "set-sync": paired(); open(.sync)
        case "set-sync-bottom": paired(); SetBoard.current.bottom = true; open(.sync)
        case "set-queue":
            paired()
            _ = store.transaction { library in
                let entries = library.entries
                library.intents = [Intent(action: .upsert, entryId: entries[1].id, previous: entries[1]),
                                   Intent(action: .reply, entryId: entries[1].id)]
                library.failedIntents = [Intent(action: .upsert, entryId: entries[0].id, error: "服务器说标题太长")]
            }
            SetBoard.current.queue = true
            open(.sync)
        case "set-disconnect": paired(); SetBoard.current.disconnect = true; open(.sync)
        case "set-phone", "set-phone-expired", "set-phone-failed":
            paired()
            let link = "shiye://pair?base_url=https%3A%2F%2Fshiye.example.invalid&code=DEMO-0000"
            if board == "set-phone-failed" {
                SetBoard.current.inviteProblem = "没有拿到配对码。未能连接到服务器。"
            } else {
                let expires = Date().addingTimeInterval(board == "set-phone" ? 600 : -1)
                SetBoard.current.invite = (.code(link), "DEMO-0000", expires)
            }
            SetBoard.current.bottom = true
            open(.sync)
        case "set-general": open(.general)
        case "set-shortcut": store.hotKeyReady = true; SetBoard.current.shortcutEditing = true; open(.general)
        case "set-shortcut-failed": store.hotKeyReady = true; SetBoard.current.shortcutFailed = true; open(.general)
        case "set-judgment", "set-judgment-dirty", "set-judgment-conflict", "set-judgment-invalid", "set-unsaved",
             "set-judgment-bottom":
            paired()
            let saved = judgmentConfig()
            var draft = saved
            if board == "set-judgment-dirty" || board == "set-unsaved" || board == "set-judgment-bottom" {
                draft.dimensions[1].description += "基本一致为低。"
                SetBoard.current.judgmentExpanded = draft.dimensions[1].id
            }
            if board == "set-judgment-invalid" {
                draft.dimensions[0].name = ""
                SetBoard.current.judgmentExpanded = draft.dimensions[0].id
            }
            if board == "set-judgment-conflict" { SetBoard.current.judgmentNotice = .changedElsewhere }
            SetBoard.current.judgment = (saved, draft)
            SetBoard.current.unsavedDialog = board == "set-unsaved"
            SetBoard.current.bottom = board == "set-judgment-bottom"
            open(.judgment)
        case "set-judgment-offline": open(.judgment)
        case "set-reminders", "set-reminders-empty":
            paired()
            if board == "set-reminders" {
                func excerpt(_ text: String, _ status: String, _ write: String?, _ place: String) -> Excerpt {
                    Excerpt(text: text, citations: [], target: .obsidian, destination: place,
                            status: status, writeStatus: write)
                }
                _ = store.transaction {
                    $0.excerpts = [excerpt("半秒留得住浪的形状，八秒以上才会成雾", "synced", "written", "摄影笔记"),
                                   excerpt("老式气压计先看指针方向", "failed", "failed", "摄影笔记"),
                                   excerpt("街道顺着旧水系长出来", "needs_preview", "conflict", "城市笔记")]
                }
                SetBoard.current.notificationsAllowed = true
            }
            open(.reminders)
        case "set-connect":
            store.connectMode = .selfHosted
            open(.sync)
        case "set-connect-ready", "set-connect-address", "set-connect-unreachable", "set-connect-code", "set-connect-bound":
            store.connectMode = .selfHosted
            _ = store.transaction { $0.settings.server = server }
            SetBoard.current.pairingCode = "DEMO-0000"
            let failure: (Int, String)? = switch board {
            case "set-connect-address": (1, "请输入 HTTPS 服务地址，本机测试可用 http://127.0.0.1:18741。")
            case "set-connect-unreachable": (1, "未能找到使用指定主机名的服务器。")
            case "set-connect-code": (2, "配对码无效或已过期，请重新生成。")
            case "set-connect-bound": (1, "这个资料库已绑定另一台服务器。请为新服务器使用独立资料目录。")
            default: nil
            }
            if let failure {
                store.pairingStep = failure.0
                store.pairingError = "没有连上。" + failure.1
                SetBoard.current.bottom = failure.0 == 2
            }
            open(.sync)
        case "set-connect-expired":
            paired()
            store.connectMode = .selfHosted
            store.authBlocked = true
            open(.sync)
        case "set-email", "set-email-code", "set-email-code-error":
            store.connectMode = .email
            var flow = EmailLoginFlow(serverURL: server)
            if board != "set-email" {
                flow.email = settingsExampleEmail
                flow.markCodeSent(cooldown: 42)
                flow.updateCode("123456")
            }
            if board == "set-email-code-error" {
                flow.error = EmailLoginError(title: "没有连上", detail: settingsLongError)
            }
            SetBoard.current.emailLogin = flow
            open(.sync)
        case "set-account", "set-account-export", "set-account-signout", "set-account-signout-long",
             "set-account-delete", "set-account-delete-error":
            paired()
            SetBoard.current.hostedAccount = true
            store.accountInfo = AccountInfo([
                "account_id": "00000000-0000-4000-8000-000000000001",
                "email": settingsExampleEmail,
                "plan": "体验",
                "limits": ["daily_model_calls": 50, "daily_social_calls": 20,
                           "monthly_transcribe_minutes": 60, "storage_bytes": 1_000_000_000],
                "used": ["daily_model_calls": 50, "daily_social_calls": 3,
                         "monthly_transcribe_minutes": 22, "storage_bytes": 52_000_000],
            ])
            SetBoard.current.bottom = board == "set-account-export"
            if board == "set-account-signout" { SetBoard.current.signOut = .confirmClean }
            if board == "set-account-signout-long" {
                SetBoard.current.signOut = .unverifiablePending(reason: settingsLongError)
            }
            if board == "set-account-delete" || board == "set-account-delete-error" {
                var flow = AccountDeleteFlow(boundEmail: settingsExampleEmail)
                if board == "set-account-delete-error" {
                    flow.emailText = settingsExampleEmail
                    flow.confirmText = AccountDeleteFlow.confirmPhrase
                    flow.error = settingsLongError
                }
                SetBoard.current.accountDelete = flow
            }
            open(.sync)
        case "set-welcome":
            _ = store.transaction { $0.entries = []; $0.settings.onboarding = Onboarding() }
        case "set-steps":
            _ = store.transaction { $0.settings.onboarding = Onboarding(welcomeSeen: true, firstCaptured: true) }
        case "set-parts":
            let view = NSHostingView(rootView: SettingsParts(config: judgmentConfig()))
            view.sizingOptions = []
            return view
        default: break
        }
        return nil
    }

    private static let settingsExampleEmail = "long-account-address-for-macos-acceptance@synthetic-fixture.example.invalid"
    private static let settingsLongError = "暂时无法从服务器核对账号状态。请保留这台 Mac 上的资料与草稿，待网络恢复后重新核对，再决定是否继续操作。"
        + "如果刚切换过网络，连接可能还未恢复。请稍后重试。"

    private static func judgmentConfig() -> JudgmentConfig {
        let levels = ["低", "中", "高"]
        func dimension(_ id: String, _ name: String, _ text: String, _ better: Bool) -> [String: Any] {
            ["id": id, "name": name, "description": text, "higher_is_better": better, "levels": levels]
        }
        return JudgmentConfig(["version": 1, "assessment_dimensions": [
            dimension("gain", "知识增量", "给出读者未必知道的事实、方法或角度", true),
            dimension("bait", "标题党", "标题夸大、隐瞒关键条件或与正文不符时为高；", false),
            dimension("trust", "可信度", "有没有来源、数据和可核对的依据", true),
        ], "categories": ["技术", "摄影", "城市", "人物", "家庭", "其他"],
           "category_notes": ["摄影": "拍摄方法、器材和修图"]])!
    }
}

/// 浮层里的内容截不到主窗口里，单独摆出来。
private struct SettingsParts: View {
    let config: JudgmentConfig

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            CategoryEditor(name: .constant("摄影"), note: .constant("拍摄方法、器材和修图"), supportsNotes: true,
                           duplicate: false, delete: {}, done: {})
            NewCategoryEditor(name: .constant("摄影"), note: .constant(""), supportsNotes: true,
                              duplicate: true, cancel: {}, add: {})
            WelcomeHeading(onSea: false)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.paper)
    }
}
#endif
