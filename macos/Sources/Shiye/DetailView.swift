import AppKit
import AVFoundation
import SwiftUI

struct DetailView: View {
    @ObservedObject var store: Store
    let entry: Entry
    @State private var reply = ""
    @State private var bodyDraft = ""
    @State private var partial = false
    @State private var showSupplement = false
    @State private var showCaptureCorrection = false
    @State private var correctedText = ""
    @State private var showDate = false
    @State private var showDelete = false
    @State private var reminderDate = Date()
    @State private var audio: AVAudioPlayer?
    @State private var playback = false

    var waitingForReply: Bool {
        store.isProcessing(entry.id) || entry.messages.contains { ["queued", "running"].contains($0.status ?? "") }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if store.tab != .discussion { sourceLine }
                        Text(entry.title).font(Palette.title(31)).foregroundStyle(Palette.green).textSelection(.enabled)
                        if store.tab == .discussion { sourceLine }
                        if let conflict = store.library.conflicts[entry.id.wire] {
                            conflictCard(conflict)
                        }
                        if let failure = store.library.failedIntents.first(where: { $0.entryId == entry.id && $0.action == .upsert && $0.previous == nil }) {
                            VStack(alignment: .leading, spacing: 9) {
                                Text(failure.error ?? "此条记录同步失败，原文仍在本机。").foregroundStyle(Palette.orange)
                                HStack {
                                    ActionButton(title: "复制本机原文", face: .line) { copy(entry.originalText) }
                                    if !store.library.remoteEntries.contains(where: { $0.id == entry.id }) {
                                        ActionButton(title: "修正后同步") {
                                            correctedText = entry.originalText.replacingOccurrences(of: "\0", with: "")
                                            showCaptureCorrection = true
                                        }
                                    }
                                }
                            }.padding(12).background(Palette.parchment, in: RoundedRectangle(cornerRadius: 8))
                        }
                        switch store.tab {
                        case .reading:
                            if entry.kind == .article { reading }
                            else {
                                original
                                if entry.kind == .task { reminder }
                                links
                            }
                        case .snapshot: snapshot
                        case .discussion: discussion
                        }
                    }
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(.horizontal, 31).padding(.vertical, 27)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .onChange(of: store.anchor) { _, _ in moveToAnchor(using: proxy) }
                .onChange(of: entry.paragraphs) { _, _ in moveToAnchor(using: proxy) }
                .onChange(of: store.tab) { _, _ in moveToAnchor(using: proxy) }
                .onChange(of: entry.messages.last?.id) { _, _ in
                    if store.tab == .discussion && store.anchor == nil { proxy.scrollTo("thread-end", anchor: .bottom) }
                }
                .onAppear {
                    moveToAnchor(using: proxy)
                    if store.tab == .discussion && store.anchor == nil {
                        DispatchQueue.main.async { proxy.scrollTo("thread-end", anchor: .bottom) }
                    }
                }
            }
            if store.tab == .discussion { composer }
        }
        .task(id: entry.snapshotId) { await store.loadDetails(entry.id) }
        .sheet(isPresented: $showSupplement) { manualSheet }
        .sheet(isPresented: $showCaptureCorrection) { correctionSheet }
        .sheet(isPresented: $showDate) { dateSheet }
        .confirmationDialog("删除这条记录？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除记录", role: .destructive) { store.delete(entry); Task { await store.sync() } }
            Button("取消", role: .cancel) {}
        } message: { Text("记录将从收件箱和检索中移除。已同步到外部知识库的副本保留。") }
        .onDisappear { audio?.stop() }
    }

    private func moveToAnchor(using proxy: ScrollViewProxy) {
        guard let anchor = store.anchor else { return }
        DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .center) }
    }

    private var header: some View {
        HStack(spacing: 18) {
            if entry.kind == .article || store.tab != .discussion {
                ForEach(Store.DetailTab.allCases, id: \.self) { tab in
                    Button(tab.rawValue) { store.anchor = nil; store.tab = tab }
                        .buttonStyle(PaperStyle(face: .tab, selected: tab == store.tab))
                        .accessibilityAddTraits(tab == store.tab ? .isSelected : [])
                }
            } else {
                Text("本条对话").font(Palette.sans(14).weight(.semibold))
                ActionButton(title: "回到记录", face: .quiet) { store.tab = .reading }
            }
            Spacer()
            if store.tab == .discussion {
                PaperMenu(title: "切换 Skill") {
                    ForEach([Skill.grillMe, .feasibility], id: \.self) { skill in
                        Button(skill.label) {
                            store.requestAnalysis(entry, skill: skill)
                            Task { await store.sync() }
                        }.disabled(waitingForReply)
                    }
                    Button("退出当前 Skill") { store.stopSkill(entry) }.disabled(entry.skill == .general)
                }
            } else {
                ActionButton(title: entry.bookmarked == true ? "取消书签" : "添加书签",
                             icon: entry.bookmarked == true ? "bookmark.fill" : "bookmark", face: .quiet) {
                    store.toggleBookmark(entry)
                    Task { await store.sync() }
                }.labelStyle(.iconOnly)
                PaperMenu(title: "记录操作") {
                    Button(entry.archived ? "恢复到收件箱" : "归档") { store.archive(entry); Task { await store.sync() } }
                    Menu("修正分类") {
                        ForEach(Kind.allCases, id: \.self) { kind in
                            Button(kind.label) { store.correctKind(entry, kind); Task { await store.sync() } }.disabled(kind == entry.kind)
                        }
                    }
                    Divider()
                    Button("删除记录…", role: .destructive) { showDelete = true }
                }
            }
        }.padding(.horizontal, 22).frame(height: 47)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
    }

    private var sourceLine: some View {
        HStack(spacing: 9) {
            if let site = entry.siteName { Text(site) }
            Text(entry.source.label)
            Text("·")
            Text(displayDate(entry.createdAt, timezone: entry.timezone))
            if store.isPending(entry.id) { Text("· 待同步").foregroundStyle(Palette.orange) }
            if entry.audioId != nil {
                ActionButton(title: playback ? "停止回听" : "回听录音", icon: playback ? "stop.fill" : "play.fill", face: .quiet) { play() }
            }
        }
        .font(Palette.sans(12))
        .foregroundStyle(Palette.muted)
    }

    private var original: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("原始记录").font(Palette.sans(14).weight(.semibold)).foregroundStyle(Palette.green)
            Text(entry.originalText.isEmpty ? "语音原件见上方回听。" : entry.originalText)
                .font(Palette.sans(16)).lineSpacing(5).textSelection(.enabled)
            if let original = entry.originalBeforeCorrection {
                ActionButton(title: "复制修正前的原始输入", face: .line) { copy(original) }
            }
            if let transcription = entry.bodyText, transcription != entry.originalText,
               transcription != entry.serverTranscription?.text, !transcription.isEmpty {
                Text("转写或整理后的文字").font(Palette.sans(13).weight(.semibold))
                Text(transcription).textSelection(.enabled)
            }
            if let speech = entry.serverTranscription {
                if let text = speech.text, !text.isEmpty {
                    Text(speech.provider.map { "服务器转写 · \($0)" } ?? "服务器转写")
                        .font(Palette.sans(13).weight(.semibold))
                    Text(text).textSelection(.enabled)
                } else if let error = speech.error {
                    Text("服务器转写 · \(error)").foregroundStyle(Palette.muted)
                } else if speech.state == "pending" {
                    Text("等待服务器转写").foregroundStyle(Palette.muted)
                }
            }
            if let notes = entry.captureNotes, !notes.isEmpty {
                Text("重复收录时的附言").font(Palette.sans(13).weight(.semibold))
                ForEach(Array(notes.enumerated()), id: \.offset) { _, note in Text(note).textSelection(.enabled) }
            }
        }
    }

    @ViewBuilder private var reading: some View {
        if let reading = entry.reading {
            VStack(alignment: .leading, spacing: 10) {
                Text(reading.judgment).font(Palette.sans(17).weight(.semibold))
                Text(reading.reason).font(Palette.sans(14)).lineSpacing(5).textSelection(.enabled)
            }.foregroundStyle(Palette.green).padding(.leading, 16)
                .overlay(alignment: .leading) { Rectangle().fill(Palette.orange).frame(width: 3) }
            if entry.coverage == "partial" {
                Text("仅读到部分正文。以下内容基于已取得的片段。").foregroundStyle(Palette.orange)
            }
            Rectangle().fill(Palette.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 10) {
                Text("内容提炼").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                Text(reading.summary).font(Palette.title(18)).lineSpacing(7).textSelection(.enabled)
            }
            if !reading.recommendations.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("推荐段落").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                    ForEach(Array(reading.recommendations.enumerated()), id: \.offset) { _, rec in
                        let paragraph = entry.paragraphs.first { $0.id == rec.paragraphId }
                        Button {
                            store.tab = .snapshot
                            store.anchor = rec.paragraphId
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                if let section = paragraph?.sectionIndex ?? Int(rec.paragraphId) {
                                    Text(String(format: "%02d", section)).font(Palette.title(16)).foregroundStyle(Palette.orange)
                                }
                                Text(paragraph?.title ?? "原文段落")
                                    .fontWeight(.semibold).frame(width: 124, alignment: .leading)
                                Text(rec.reason).foregroundStyle(Palette.muted)
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.right")
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(PaperStyle(face: .row))
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(entry.processingError ?? (entry.processingPending ? "等待取得正文与提炼结果。" : "当前只有已保存的原始内容。"))
                    .font(Palette.sans(15)).foregroundStyle(entry.processingError == nil ? Palette.muted : Palette.orange)
                HStack {
                    ActionButton(title: entry.snapshotId == nil ? "重新提取" : "重新提炼", face: .line) {
                        store.requestAnalysis(entry, skill: .general)
                        Task { await store.sync() }
                    }.disabled(store.isProcessing(entry.id))
                    ActionButton(title: "补录正文", face: .line) { bodyDraft = ""; showSupplement = true }
                    if entry.snapshotId != nil || !entry.paragraphs.isEmpty {
                        ActionButton(title: "阅读已取得的原文", face: .quiet) { store.tab = .snapshot }
                    }
                }
            }
        }
        if let notes = entry.captureNotes, !notes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("收录附言").fontWeight(.semibold)
                ForEach(Array(notes.enumerated()), id: \.offset) { _, note in Text(note).textSelection(.enabled) }
            }
        }
        links
    }

    private var links: some View {
        VStack(spacing: 15) {
            Rectangle().fill(Palette.line).frame(height: 1)
            HStack(spacing: 10) {
                if let url = entry.sourceUrl, ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                    ActionButton(title: "查看原文", icon: "arrow.up.right", face: .solid) { NSWorkspace.shared.open(url) }
                }
                ActionButton(title: "继续追问", face: entry.sourceUrl == nil ? .solid : .soft) { store.tab = .discussion }
                Spacer()
                ActionButton(title: "精选到知识库", face: .quiet) {
                    let paragraph = entry.paragraphs.first { $0.id == store.anchor } ?? entry.paragraphs.first
                    let text = paragraph?.text ?? entry.bodyText ?? entry.originalText
                    if !text.isEmpty {
                        store.stageExcerpt(text: text, citations: [Citation(entryId: entry.id, paragraphId: paragraph?.id,
                                                                        title: entry.title, source: entry.source.label, quote: text)])
                    }
                }.disabled(entry.paragraphs.isEmpty && entry.originalText.isEmpty)
            }
        }
    }

    @ViewBuilder private var snapshot: some View {
        if entry.kind != .article { original }
        else if entry.paragraphs.isEmpty {
            Text(entry.snapshotId != nil ? "此设备尚未缓存原文全文。" : "当前没有已取得的原文快照。")
                .foregroundStyle(Palette.muted)
            if entry.snapshotId != nil {
                ActionButton(title: "载入原文快照") { Task { await store.loadDetails(entry.id) } }
            }
            original
        } else {
            if entry.coverage == "partial" { Text("以下仅为已取得的部分正文。").foregroundStyle(Palette.orange) }
            ForEach(entry.paragraphs) { paragraph in
                VStack(alignment: .leading, spacing: 9) {
                    Text(paragraph.title).font(Palette.sans(13).weight(.semibold)).foregroundStyle(Palette.muted)
                    Text(paragraph.text).font(Palette.title(18)).lineSpacing(8).textSelection(.enabled)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(store.anchor == paragraph.id ? Palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .id(paragraph.id)
            }
        }
        links
    }

    private func conflictCard(_ conflict: Entry) -> some View {
        let reminderDraft = Store.isReminderDraft(conflict, server: entry)
        let summary = Store.reminderDraftSummary(conflict, server: entry)
        let redo = reminderDraft ? summary.redo : Store.recordDraftDiffers(conflict, server: entry) ? "重做本机修改" : nil
        return VStack(alignment: .leading, spacing: 9) {
            if reminderDraft {
                Text("提醒冲突（已按服务器状态更新提醒）")
                Text("本机离线草稿 · \(summary.draft)")
                Text("服务器当前状态 · \(summary.server)")
                if let message = conflict.reminderConflict { Text(message).foregroundStyle(Palette.muted) }
            } else {
                Text("这条记录在另一台设备上改过。")
                Text("本机修改 · \(conflict.kind.label) · \(conflict.archived ? "归档" : "收件箱")")
                Text("服务器版本 · \(entry.kind.label) · \(entry.archived ? "归档" : "收件箱")\(entry.kind == .task ? " · " + summary.server : "")")
            }
            HStack {
                ActionButton(title: "采用服务器版本") { store.resolve(entry.id, useLocal: false) }
                if let redo {
                    ActionButton(title: redo) { store.resolve(entry.id, useLocal: true); Task { await store.sync() } }
                }
            }
        }.padding(12).background(Palette.selected, in: RoundedRectangle(cornerRadius: 8))
    }

    private var reminder: some View {
        let status = entry.reminder?.status ?? .undated
        return VStack(alignment: .leading, spacing: 12) {
            Text(status == .proposed ? "待确认" : entry.statusLabel).font(Palette.sans(16).weight(.semibold))
                .foregroundStyle(status == .proposed ? Palette.orange : Palette.green)
            if let date = entry.reminder?.date {
                Text(displayDate(date, timezone: entry.reminder?.timezone ?? entry.timezone)).font(Palette.title(28))
                Text(entry.reminder?.timezone ?? entry.timezone).font(Palette.sans(12)).foregroundStyle(Palette.muted)
            }
            if status == .proposed {
                Text("确认后才会安排提醒。")
                HStack {
                    ActionButton(title: "确认时间", face: .solid) {
                        if let date = entry.reminder?.date { updateReminder(.scheduled, date: date) }
                    }.disabled((entry.reminder?.date ?? .distantPast) <= Date())
                    ActionButton(title: "换个时间") { proposeDate() }
                    ActionButton(title: "暂不设置", face: .quiet) { updateReminder(.undated) }
                }
            } else if status == .scheduled {
                if store.library.settings.serverId != nil &&
                    store.library.intents.contains(where: { $0.entryId == entry.id && Store.reminderChange($0) }) {
                    Text("时间已存本机，跨端安排等待同步。旧提醒仍可能响起。").foregroundStyle(Palette.orange)
                } else {
                    Text(planLabel).foregroundStyle(Palette.muted)
                }
                HStack {
                    ActionButton(title: "一小时后再提醒", face: .solid) { updateReminder(.scheduled, date: Date().addingTimeInterval(3600)) }
                    ActionButton(title: "指定时间") { proposeDate() }
                    ActionButton(title: "取消提醒", face: .quiet) { updateReminder(.undated) }
                }
            } else if status == .undated {
                ActionButton(title: "补时间", face: .solid) { proposeDate() }
            }
            if status != .completed {
                ActionButton(title: "标为完成", face: .line) { updateReminder(.completed) }
            }
            if let history = entry.reminder?.history, !history.isEmpty {
                Text("提醒记录").fontWeight(.semibold)
                ForEach(Array(history.enumerated()), id: \.offset) { _, line in Text(line).font(Palette.sans(12)).foregroundStyle(Palette.muted) }
            }
        }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 12))
    }

    private var planLabel: String {
        let local = Store.notificationKey(entry).flatMap { store.library.notifiedPlans[$0] }
        let state = store.library.settings.serverId == nil ? local : entry.reminder?.setupState
        return switch state {
        case "registered": "已设提醒"
        case "delivered": "设备已报告送达"
        case "permission_denied": "提醒设备未获通知权限，站内提醒可用。"
        case "failed": "设备登记失败，站内提醒可用。"
        case "missed": "设备未报告送达，原计划已到期。"
        default: store.library.settings.serverId == nil ? "站内时间已确认。" : "站内时间已确认，等待提醒设备登记。"
        }
    }

    private var discussion: some View {
        VStack(alignment: .leading, spacing: 20) {
            if entry.messages.isEmpty {
                Text(entry.skill == .general ? "可以围绕这条记录提问，或选择一个 Skill。" : "已选择 \(entry.skill.label)。")
                    .foregroundStyle(Palette.muted)
                if waitingForReply { Text("等待同步或生成。").foregroundStyle(Palette.muted) }
            }
            ForEach(entry.messages) { message in
                VStack(alignment: .leading, spacing: 10) {
                    Rectangle().fill(Palette.line).frame(height: 1)
                    Text(message.role == .user ? "我" : message.skill == .general ? "拾页" : message.skill.label)
                        .font(Palette.sans(12).weight(.semibold)).foregroundStyle(Palette.green)
                    Text(message.text.isEmpty ? message.status == "failed" ? "这次回复失败。" : "正在等待回复…" : message.text)
                        .font(Palette.sans(15)).lineSpacing(6).textSelection(.enabled)
                    if let error = message.error { Text(error).font(Palette.sans(12)).foregroundStyle(Palette.orange) }
                    ForEach(message.citations ?? []) { citation in
                        ActionButton(title: citation.source + " · " + citation.title, icon: "arrow.right", face: .quiet) {
                            store.open(citation.entryId, tab: .snapshot, anchor: citation.paragraphId)
                        }
                    }
                    if message.status == "failed" || message.status == "cancelled" {
                        ActionButton(title: "重试回复", face: .line) { store.retryMessage(message, entry: entry) }
                    }
                    if !message.text.isEmpty, message.role == .assistant, message.id == entry.messages.last?.id {
                        ActionButton(title: "精选这条回复", face: .quiet) {
                            store.stageExcerpt(text: message.text, citations: [Citation(entryId: entry.id,
                                paragraphId: "message-\(message.id.uuidString)", title: entry.title, source: "本条对话", quote: message.text)])
                        }
                    }
                }.id("message-\(message.id.uuidString)")
            }
            Color.clear.frame(height: 1).id("thread-end")
        }
    }

    private var composer: some View {
        HStack {
            TextField("继续这条讨论…", text: $reply, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...4)
                .accessibilityIdentifier("discussion-input")
            ActionButton(title: "发送追问", icon: "arrow.up", face: .solid) { sendReply() }
                .labelStyle(.iconOnly).keyboardShortcut(.return, modifiers: .command)
                .disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || waitingForReply)
        }
        .padding(10).background(Palette.selected, in: RoundedRectangle(cornerRadius: 15))
        .frame(maxWidth: 620).padding(.horizontal, 31).padding(.bottom, 21)
        .frame(maxWidth: .infinity)
    }

    private var correctionSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("修正本次收录").font(Palette.title(26))
            Text("修正前的原始输入会继续保留在本机。")
            TextEditor(text: $correctedText).font(Palette.sans()).frame(minHeight: 175).accessibilityLabel("修正后的内容")
            HStack {
                Spacer()
                ActionButton(title: "取消", face: .quiet) { showCaptureCorrection = false }.keyboardShortcut(.cancelAction)
                ActionButton(title: "保存修正并重试", face: .solid) {
                    if store.correctFailedCapture(entry, text: correctedText) {
                        showCaptureCorrection = false
                        Task { await store.sync() }
                    }
                }.disabled(correctedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                           correctedText.unicodeScalars.contains { $0.value == 0 })
            }
        }.padding(24).frame(width: 500).background(Palette.paper)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var manualSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("补录正文").font(Palette.title(26))
            Text("贴入可核查的原文。来源和原始输入会单独保存。")
            TextEditor(text: $bodyDraft).font(Palette.sans()).frame(minHeight: 180).accessibilityLabel("补录正文")
            Toggle("只有部分正文", isOn: $partial).pointer()
            HStack {
                Spacer()
                ActionButton(title: "取消", face: .quiet) { showSupplement = false }.keyboardShortcut(.cancelAction)
                ActionButton(title: "保存正文", face: .solid) {
                    if store.supplement(entry, with: bodyDraft, partial: partial) {
                        showSupplement = false
                        store.tab = .snapshot
                        Task { await store.sync() }
                    }
                }.disabled(bodyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 500).background(Palette.paper)
    }

    private var dateSheet: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("确认提醒时间").font(Palette.title(26))
            DatePicker("日期与时间", selection: $reminderDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                .accessibilityIdentifier("reminder-date")
            Text(TimeZone.current.identifier).foregroundStyle(Palette.muted)
            HStack {
                Spacer()
                ActionButton(title: "取消", face: .quiet) { showDate = false }.keyboardShortcut(.cancelAction)
                ActionButton(title: "确认时间", face: .solid) { updateReminder(.scheduled, date: reminderDate); showDate = false }
                    .disabled(reminderDate <= Date())
            }
        }.padding(24).frame(width: 390).background(Palette.paper)
    }

    private func proposeDate() {
        reminderDate = max(entry.reminder?.date ?? .distantPast, Date().addingTimeInterval(3600))
        showDate = true
    }

    private func updateReminder(_ status: Reminder.Status, date: Date? = nil) {
        store.setReminder(entry, status: status, date: date)
        Task { await store.sync() }
    }

    private func sendReply() {
        if store.reply(entry, text: reply) { reply = ""; Task { await store.sync() } }
    }

    private func play() {
        if audio?.isPlaying == true { audio?.stop(); playback = false; return }
        guard let id = entry.audioId else { return }
        Task {
            guard await store.downloadAudio(id) else { return }
            do {
                audio = try AVAudioPlayer(contentsOf: store.audioURL(id))
                playback = audio?.play() == true
                while audio?.isPlaying == true { try await Task.sleep(for: .milliseconds(200)) }
                playback = false
            } catch { store.notice = "回听失败。\(error.localizedDescription)" }
        }
    }
}
