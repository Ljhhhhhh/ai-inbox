import AVFoundation
import SwiftUI

/// 没写完的追问和没保存的正文。只在内存里，换条目、换页签都还在。
@MainActor
final class DetailDrafts: ObservableObject {
    static let shared = DetailDrafts()

    struct Reply: Codable, Equatable {
        var text = ""
        var attachments: [Attachment] = []
    }

    @Published var replies: [UUID: Reply] = [:]
    @Published var edits: [UUID: String] = [:]
    /// 从提问入口进对话时，让输入框拿到焦点。
    var focusComposer = false

    func reset() {
        replies = [:]
        edits = [:]
        focusComposer = false
    }
}

extension Store {
    /// 改想法或笔记的内容。原话 `originalText` 保持不动；标题原本取自首行时跟着更新。
    @discardableResult
    func saveContent(_ text: String, of id: UUID) -> Bool {
        guard var edited = entries.first(where: { $0.id == id }) else { return false }
        guard !text.unicodeScalars.contains(where: { $0.value == 0 }) else {
            notice = "内容含空字符 U+0000，请修正后保存。原输入仍在编辑框中。"
            return false
        }
        let old = edited.content
        guard text != old else { return true }
        func heading(_ value: String) -> String {
            String((value.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? "").prefix(72))
        }
        if edited.title == heading(old), !heading(text).isEmpty { edited.title = heading(text) }
        edited.bodyText = text
        return put(edited)
    }
}

extension DetailView {
    // MARK: - 想法和笔记

    @ViewBuilder var recordPage: some View {
        let content = entry.content
        VStack(alignment: .leading, spacing: 10) {
            recordMeta
            if drafts.edits[entry.id] == nil { headline(content) }
        }
        topCards
        if let id = entry.audioId { AudioBar(id: id, store: store, playback: playback) }
        if drafts.edits[entry.id] != nil {
            editor
        } else {
            TagFlow(spacing: 6) {
                ActionButton(title: "复制内容", icon: .copy, face: .plain, height: .small) { store.copyContent(entry) }
                ActionButton(title: "改内容", icon: .pen, face: .plain, height: .small) {
                    drafts.edits[entry.id] = content
                    // 等编辑框出来再给焦点；切换记录时带着旧草稿出现的编辑框不抢列表的方向键
                    Task { editorFocused = true }
                }
                    .disabled(readOnly)
                excerptButton
            }
            .padding(.leading, -11)
        }
        // 改过以后原话单独留着，看得出哪句是当时说的。
        if !entry.originalText.isEmpty && entry.originalText != content {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("原话")
                Text(entry.originalText).readingText().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        originalExtras(shown: content)
        connectionSection(title: entry.kind == .idea ? "接得上你以前记的" : "相关记录")
        thinkingSection
    }

    private var recordMeta: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(Palette.kind(entry.kind)).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(entry.kind.label)
            }
            Text(displayDate(entry.createdAt, timezone: entry.timezone))
            if entry.source == .voice { Text("说的") } else if entry.source != .text { Text(entry.source.label) }
            if let agent = entry.agentLabel { Text(agent) }
            if let pendingMark { Text(pendingMark) }
        }
        .font(.ui(12))
        .foregroundStyle(Palette.sub)
    }

    /// 原话最大。短内容直接作大字；长内容按正文排，标题和首句重复时不再单独写。
    @ViewBuilder private func headline(_ content: String) -> some View {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = String(entry.displayTitle.reversed().drop { $0 == "…" }.reversed())
        let repeats = text.hasPrefix(head)
        let short = !text.isEmpty && text.count <= 80 && !text.contains("\n")
        if !repeats || text.isEmpty {
            big(entry.displayTitle)
        }
        if text.isEmpty {
            Text(entry.audioId != nil ? "语音原件在下面回听。" : "附件在下面。").font(.ui(13.5)).foregroundStyle(Palette.sub)
        } else if short && repeats {
            big(text)
        } else {
            Text(text).readingText().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func big(_ text: String) -> some View {
        Text(text).font(.ui(20, .semibold)).lineSpacing(9)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var editor: some View {
        let text = Binding(get: { drafts.edits[entry.id] ?? "" }, set: { drafts.edits[entry.id] = $0 })
        let changed = text.wrappedValue != entry.content
        let blank = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: text)
                .font(.writing(15.5)).lineSpacing(8)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .padding(12)
                .frame(minHeight: 140, maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .focused($editorFocused)
                .accessibilityLabel("修改内容")
            if let editError { FailureLabel(editError, size: 12) }
            HStack(spacing: 8) {
                Text(changed ? "还没保存" : "没有改动").font(.ui(12)).foregroundStyle(Palette.sub)
                Spacer()
                ActionButton(title: "取消", face: .quiet) {
                    if changed { showDiscardEdit = true } else { drafts.edits[entry.id] = nil }
                }
                .keyboardShortcut(.cancelAction)
                ActionButton(title: "保存", face: .solid) { saveEdit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!changed || blank || readOnly)
                    .help(blank ? "内容不能为空" : "保存（⌘ 回车）")
            }
        }
    }

    /// 本机写成功才收起编辑框；失败时草稿原样留着。
    private func saveEdit() {
        guard let text = drafts.edits[entry.id] else { return }
        if store.saveContent(text, of: entry.id) {
            drafts.edits[entry.id] = nil
            editError = nil
            Task { await store.sync() }
        } else {
            editError = store.notice ?? "没有保存成功，内容还在框里。"
        }
    }

    // MARK: - 关联

    private struct Connection {
        let other: Entry
        let reason: String
        var insight: String?
        var citation: Citation?
        let dismissHelp: String
        let dismiss: () -> Void
    }

    /// 服务端回顾给出的关联优先；没配对时用本机找到的那一条。
    private var connection: Connection? {
        if let card = store.remoteReview.first(where: { card in
            card.kind == "relation" && card.items.contains { $0.entryId == entry.id }
        }), let item = card.items.first(where: { $0.entryId != entry.id }),
           let other = store.entries.first(where: { $0.id == item.entryId }) {
            return Connection(other: other, reason: card.reason, insight: card.insight, citation: item,
                              dismissHelp: "不再推荐这条关联") { store.actOnReview(card, action: "dismiss") }
        }
        if let (idea, article, evidence) = store.association, entry.id == idea.id || entry.id == article.id {
            let fromIdea = entry.id == idea.id
            return Connection(other: fromIdea ? article : idea, reason: "有相同的词：\(evidence.quote)",
                              citation: fromIdea ? evidence : nil,
                              dismissHelp: "一天内不再提示本机发现的关联") { store.skipAssociation() }
        }
        return nil
    }

    @ViewBuilder func connectionSection(title: String) -> some View {
        if let connection {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(title)
                HStack(spacing: 12) {
                    KindTile(kind: connection.other.kind)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(connection.other.displayTitle).font(.ui(13.5, .medium)).lineLimit(2)
                        Text(connection.reason).font(.ui(12)).foregroundStyle(Palette.sub).lineLimit(2)
                        if let insight = connection.insight {
                            Text("推论：\(insight)").font(.ui(12)).foregroundStyle(Palette.sub).lineLimit(3)
                        }
                    }
                    Spacer(minLength: 0)
                    ActionButton(title: "不相关", face: .quiet, height: .small) { connection.dismiss() }
                        .help(connection.dismissHelp)
                    IconButton(icon: .right, help: "打开这条记录") {
                        if let citation = connection.citation {
                            store.openDetailCitation(citation, returnTo: store.returnContext)
                        } else {
                            store.open(connection.other.id, returnTo: store.returnContext)
                        }
                    }
                }
                .card(.mint)
            }
        }
    }

    // MARK: - 帮你想过的结果

    @ViewBuilder private var thinkingSection: some View {
        let last = entry.messages.last { $0.role == .assistant }
        if let last, !last.text.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("帮你想过")
                Text(last.text).font(.ui(14)).lineSpacing(6).lineLimit(6).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ActionButton(title: "接着聊", icon: .chat, face: .plain, height: .small) { store.tab = .discussion }
                    .padding(.leading, -11)
            }
        } else if last?.status == "failed" {
            StateCard(icon: .warn, title: "没有想出来", detail: last?.error, tone: .err) {
                ActionButton(title: "去对话里重试", face: .mint, height: .small) { store.tab = .discussion }
            }
        } else if waitingForReply && (entry.captureMode == "think" || !entry.messages.isEmpty) {
            StateCard(title: "正在想", detail: "想好了会写在对话里。", tone: .field) {}
        } else if hasOfflineQueuedReply {
            StateCard(icon: .server, title: "连上服务器后再想", detail: "内容已存在这台 Mac。", tone: .field) {
                ActionButton(title: "连接服务器", face: .mint, height: .small) { store.openSettingsOverlay(tab: .sync) }
            }
        }
    }
}

/// 同一时间只放一段录音。
@MainActor
final class Playback: ObservableObject {
    @Published private(set) var current: UUID?
    @Published private(set) var playing = false
    @Published private(set) var position: TimeInterval = 0
    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?

    func toggle(_ id: UUID, store: Store) {
        if current == id, let player {
            if player.isPlaying {
                player.pause()
                playing = false
            } else if player.play() {
                playing = true
                tick()
            }
            return
        }
        stop()
        current = id
        Task {
            guard await store.downloadAudio(id), current == id else {
                if current == id { current = nil }
                return
            }
            do {
                let player = try AVAudioPlayer(contentsOf: store.audioURL(id))
                guard current == id, player.play() else { return }
                self.player = player
                playing = true
                tick()
            } catch {
                current = nil
                store.notice = "回听失败。\(error.localizedDescription)"
            }
        }
    }

    func stop() {
        ticker?.cancel()
        player?.stop()
        player = nil
        current = nil
        playing = false
        position = 0
    }

    private func tick() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while let self, let player = self.player, player.isPlaying, !Task.isCancelled {
                self.position = player.currentTime
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self, !Task.isCancelled, self.playing, self.player?.isPlaying == false else { return }
            self.playing = false
            self.position = 0
        }
    }
}

struct AudioBar: View {
    let id: UUID
    @ObservedObject var store: Store
    @ObservedObject var playback: Playback
    @State private var duration: TimeInterval?

    var body: some View {
        let active = playback.current == id
        let playing = active && playback.playing
        let position = active ? playback.position : 0
        HStack(spacing: 12) {
            Button { playback.toggle(id, store: store) } label: {
                LineIcon(playing ? .pause : .play)
                    .foregroundStyle(Palette.teal)
                    .frame(width: 38, height: 38)
                    .background(Palette.tintedMint, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .pointer()
            .modifier(FocusRing(shape: Circle()))
            .help(playing ? "暂停回听" : "回听录音")
            .accessibilityLabel(playing ? "暂停回听" : "回听录音")
            VStack(spacing: 5) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.muteBar)
                        Capsule().fill(Palette.teal)
                            .frame(width: geometry.size.width * min(1, position / max(duration ?? 0, 0.1)))
                    }
                }
                .frame(height: 4)
                HStack {
                    Text(position > 0 ? Self.clock(position) : "录音")
                    Spacer()
                    if let duration { Text(Self.clock(duration)) }
                }
                .font(.ui(12))
                .foregroundStyle(Palette.sub)
            }
        }
        .padding(.leading, 10).padding(.trailing, 14).padding(.vertical, 10)
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .task(id: "\(id) \(playing)") {
            // 时长只从已经在本机的文件读，不为显示时长去下载。
            duration = (try? AVAudioPlayer(contentsOf: store.audioURL(id)))?.duration ?? duration
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
