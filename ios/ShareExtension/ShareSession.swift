import Combine
import Foundation

/// 「收进浮标」面板的状态。只读提供者、只写交接目录，不碰数据库、钥匙串和网络。
@MainActor
final class ShareSession: ObservableObject {
    struct Row: Identifiable {
        let id = UUID()
        var name: String
        var result: Result<SharePiece, ShareSkip>?  // nil 是还在读
    }

    enum Phase: Equatable {
        case editing, saving
        case saved(accepted: Int, skipped: Int)
        case cancelled
    }

    static let kinds: [InboxKind] = [.idea, .article, .task, .note]

    let handoff: ShareHandoff
    let submission = UUID()
    let paired: Bool
    @Published private(set) var rows: [Row] = []
    @Published var note = ""
    @Published var selectedKind: InboxKind?
    @Published var think = true
    @Published private(set) var phase = Phase.editing
    @Published private(set) var error: String?
    private(set) var title: String?
    private let providers: [NSItemProvider]
    private let caption: String?
    private let capturedAt: Date
    private let cancellation = ShareCancel()
    private var loading = false

    /// `contentText` 是来源随内容附带的一段话：有链接时当标题，什么附件都没有时它就是内容。
    init(handoff: ShareHandoff, providers: [NSItemProvider], title: String? = nil, contentText: String? = nil,
         capturedAt: Date = Date()) {
        self.handoff = handoff
        self.providers = providers
        self.capturedAt = capturedAt
        paired = handoff.paired
        let content = contentText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let heading = [title, contentText].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        self.title = heading.map { String($0.prefix(500)) }
        caption = providers.isEmpty || content.isEmpty || content.count > ShareHandoff.maxTextLength ? nil : contentText
        if providers.isEmpty, !content.isEmpty {
            let piece: Result<SharePiece, ShareSkip> = content.count > ShareHandoff.maxTextLength ? .failure(.textTooLong)
                : ShareHandoff.isWebLink(content) && !content.contains(where: \.isWhitespace) ? .success(.link(content))
                : .success(.text(contentText!))
            rows = [Row(name: "文字", result: piece)]
        } else {
            rows = providers.enumerated().map { index, provider in
                let name = provider.suggestedName.flatMap { $0.isEmpty ? nil : $0 } ?? "第 \(index + 1) 件"
                return Row(name: name, result: index < ShareHandoff.maxItems ? nil : .failure(.tooMany))
            }
        }
    }

    /// 一件一件读，内存和磁盘占用不叠加。
    func load() async {
        guard !loading else { return }
        loading = true
        let intake = ShareIntake(handoff: handoff, submission: submission, cancel: cancellation)
        var textLength = 0
        for index in rows.indices where rows[index].result == nil {
            var result = await intake.read(providers[index])
            guard !cancellation.isCancelled else { return }
            if case let .success(piece) = result {
                switch piece {
                case let .text(value), let .link(value):
                    textLength += value.count + 2
                    if textLength > ShareHandoff.maxTextLength { result = .failure(.textTooLong) }
                case let .file(file):
                    rows[index].name = file.filename
                }
            }
            rows[index].result = result
        }
    }

    // MARK: - 面板要显示的

    var reading: Bool { rows.contains { $0.result == nil } }
    private var pieces: [SharePiece] { rows.compactMap { try? $0.result?.get() } }
    var texts: [String] {
        let texts: [String] = pieces.compactMap { if case let .text(value) = $0 { value } else { nil } }
        // 有的来源把正文放在随附文字里，附件只有原件：这段话也要收下。文件名不算正文。
        guard texts.isEmpty, links.isEmpty, let caption, !files.isEmpty else { return texts }
        let value = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = files.flatMap { [$0.filename, ($0.filename as NSString).deletingPathExtension] }
        return names.contains(value) ? [] : [caption]
    }
    var links: [String] { pieces.compactMap { if case let .link(value) = $0 { value } else { nil } } }
    var files: [ShareItemFile] { pieces.compactMap { if case let .file(value) = $0 { value } else { nil } } }
    var skipped: [(name: String, reason: ShareSkip)] {
        rows.compactMap { row in
            if case let .failure(reason) = row.result { (row.name, reason) } else { nil }
        }
    }
    var acceptedCount: Int { pieces.count }

    private var composed: ShareManifest {
        var manifest = ShareManifest(id: submission, library: handoff.library, capturedAt: capturedAt,
                                     texts: texts, links: links, files: files)
        manifest.title = title
        manifest.selectedKind = selectedKind?.rawValue
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        manifest.note = trimmed.isEmpty ? nil : trimmed
        manifest.reflection = paired ? (think ? CaptureReflection.requestReflection : .saveOnly).rawValue : nil
        return manifest
    }

    /// 选中的胶囊就是主应用会记下的类型：没手选时用同一条识别规则。
    var kind: InboxKind {
        if let selectedKind { return selectedKind }
        let attachments = files.map {
            InboxAttachment(id: $0.id, kind: InboxAttachmentKind(rawValue: $0.kind) ?? .file, filename: $0.filename,
                            mimeType: $0.mimeType, byteCount: $0.byteCount, sha256: $0.sha256, durationMilliseconds: nil)
        }
        return CaptureKind.resolve(InboxDraft(text: composed.composedText, attachments: attachments))
    }

    /// 全部读完、至少有一件能收才可以收。
    var canSave: Bool { phase == .editing && !reading && !pieces.isEmpty }
    /// 一件都收不了。
    var blocked: Bool { !reading && pieces.isEmpty }

    var buttonTitle: String {
        if phase == .saving { return "正在收下" }
        guard !reading, !skipped.isEmpty, !pieces.isEmpty else { return "收下" }
        if files.isEmpty { return links.isEmpty ? "只收文字" : "只收能读的 \(pieces.count) 件" }
        return "只收能读的 \(pieces.count) 件"
    }

    var blockedMessage: String {
        guard let first = skipped.first else { return "这次分享里没有能收下的内容。" }
        return skipped.count == 1 ? "没存成：\(first.reason.message)。" : "没存成：\(skipped.count) 件都收不了。"
    }

    // MARK: - 动作

    /// 返回时要么已经原子进了 committed，要么留在面板里并说明原因。
    func save() async {
        guard canSave else { return }
        phase = .saving
        error = nil
        let manifest = composed
        let accepted = pieces.count
        let handoff = handoff
        do {
            try await Task.detached { try handoff.commit(manifest) }.value
            phase = .saved(accepted: accepted, skipped: skipped.count)
        } catch {
            phase = .editing
            self.error = switch error as? HandoffError {
            case .textTooLong?: "文字超过 20 万字，收不下。"
            case .invalid?: "读进来的内容不见了，请取消后重新分享一次。"
            default: "手机没能写下来，请检查可用空间。"
            }
        }
    }

    /// 零写入：不提交任何东西，暂存一并清掉。
    func cancel() {
        guard phase == .editing else { return }
        phase = .cancelled
        cancellation.cancel()
        handoff.discard(submission)
    }
}
