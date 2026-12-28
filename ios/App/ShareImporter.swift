import Foundation

/// 导入要用到的两步存储操作。
protocol ShareAccepting: Sendable {
    func hasImported(_ id: UUID) async throws -> Bool
    func acceptShare(id: UUID, draft: InboxDraft, capturedAt: Date) async throws
}

extension SQLiteInboxStore: ShareAccepting {}

struct ShareImportReport: Equatable, Sendable {
    var imported = 0
    var newer = 0
    var foreign = 0
    var damaged = 0
    var failed = 0
    var elsewhere = 0  // 分给别的本机空间的，原样留着

    var remaining: Int { newer + foreign + damaged + failed + elsewhere }

    /// 说清还有几份没进来、为什么。
    var message: String? {
        guard remaining > 0 else { return nil }
        var reasons: [String] = []
        if failed > 0 { reasons.append("\(failed) 份这次没存进去") }
        if newer > 0 { reasons.append("\(newer) 份来自更新版本，请更新浮标") }
        if foreign > 0 { reasons.append("\(foreign) 份属于另一个资料库") }
        if elsewhere > 0 { reasons.append("\(elsewhere) 份是在别的账号下分享的，回到那个账号会收进") }
        if damaged > 0 { reasons.append("\(damaged) 份不完整或读不了") }
        return "还有 \(remaining) 份分享没进来，原件已保留：" + reasons.joined(separator: "，") + "。"
    }
}

/// 分享交接件进主库的唯一入口。每一步都可以中断后重来：原件按固定编号幂等暂存，
/// 记录、待传和导入凭证在一个事务里提交，提交成功后才删交接件。
actor ShareImporter {
    private let handoff: ShareHandoff
    private let store: any ShareAccepting
    private let media: any InboxCaptureMedia
    private let space: String
    private var last: Task<ShareImportReport, Never>?

    init(handoff: ShareHandoff, store: any ShareAccepting, media: any InboxCaptureMedia, space: String = "default") {
        self.handoff = handoff
        self.store = store
        self.media = media
        self.space = space
    }

    /// 一次只跑一轮；进行中又被叫到，等这轮结束再看一遍。
    func run() async -> ShareImportReport {
        let previous = last
        let task = Task {
            _ = await previous?.value
            return await pass()
        }
        last = task
        return await task.value
    }

    private func pass() async -> ShareImportReport {
        handoff.cleanStaging()
        var report = ShareImportReport()
        let entries: [URL]
        do { entries = try handoff.entries() } catch {
            report.failed = 1
            return report
        }
        for directory in entries {
            do {
                // 先看凭证：上次已经提交、删到一半的交接件不能当坏件留着。
                if let id = UUID(uuidString: directory.lastPathComponent), try await store.hasImported(id) {
                    try handoff.remove(directory)
                    continue
                }
                switch try handoff.read(submissionAt: directory) {
                case .newer:
                    report.newer += 1
                    continue
                case let .legacy(envelope):
                    guard space == "default" else { report.elsewhere += 1; continue }
                    try await store.acceptShare(id: envelope.id, draft: InboxDraft(text: envelope.text),
                                                capturedAt: envelope.capturedAt)
                case let .current(manifest):
                    guard (manifest.space ?? "default") == space else { report.elsewhere += 1; continue }
                    let draft = try await draft(manifest, in: directory)
                    try await store.acceptShare(id: manifest.id, draft: draft, capturedAt: manifest.capturedAt)
                }
                report.imported += 1
                // 删不掉也不要紧：下一轮凭证还在，只删不写。
                try? handoff.remove(directory)
            } catch HandoffError.differentLibrary {
                report.foreign += 1
            } catch is HandoffError {
                report.damaged += 1
            } catch {
                report.failed += 1
            }
        }
        return report
    }

    private func draft(_ manifest: ShareManifest, in directory: URL) async throws -> InboxDraft {
        var attachments: [InboxAttachment] = []
        for file in manifest.files {
            let source = try handoff.verify(file, in: directory)
            let attachment = try await media.importFile(source, id: file.id,
                                                        kind: InboxAttachmentKind(rawValue: file.kind) ?? .file,
                                                        filename: file.filename, mimeType: file.mimeType)
            guard attachment.sha256 == file.sha256, attachment.byteCount == file.byteCount
            else { throw HandoffError.invalid }
            attachments.append(attachment)
        }
        let note = manifest.note.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        return InboxDraft(text: manifest.composedText,
                          selectedKind: manifest.selectedKind.flatMap(InboxKind.init(rawValue:)),
                          attachments: attachments,
                          reflection: manifest.reflection.flatMap(CaptureReflection.init(rawValue:)),
                          shareNote: note,
                          title: manifest.title)
    }
}
