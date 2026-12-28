import Foundation
import Observation

/// 配对与同步的界面状态。所有改状态的请求按发出顺序编号，晚到的旧回应不盖住新结果。
@MainActor
@Observable
final class SyncModel {
    enum Work: Equatable { case syncing, authorizing, pairing, resolving }

    let service: any PairingSync
    /// 本机记录可能变了（同步、解决冲突之后）。
    @ObservationIgnored var onRecordsChanged: (() async -> Void)?

    private(set) var status: SyncStatus?
    private(set) var statusFailed = false
    private(set) var work: Work?
    var problem: String?

    @ObservationIgnored private var issued = 0
    @ObservationIgnored private var applied = 0
    /// 取消或改了地址以后，之前那次预览的回应作废。
    @ObservationIgnored private var previewGeneration = 0

    init(service: any PairingSync) {
        self.service = service
    }

    var paired: Bool { status?.connection != nil }

    /// 配对过、授权过、没有身份类阻塞时才主动发送。
    var canSend: Bool {
        guard let status, status.connection != nil, status.authorization == .allowStorageOnly else { return false }
        switch status.block {
        case .needsPairing, .differentLibrary, .unsupportedProtection, .declined, .needsApproval: return false
        case .offline, .serverUnavailable, nil: return true
        }
    }

    private func ticket() -> Int {
        issued += 1
        return issued
    }

    private func accept(_ next: SyncStatus, _ ticket: Int) {
        guard ticket > applied else { return }
        applied = ticket
        status = next
        statusFailed = false
    }

    func refresh() async {
        let number = ticket()
        do {
            accept(try await service.status(), number)
        } catch {
            if number > applied { statusFailed = true }
        }
    }

    /// 改状态的请求一次只做一件；结束后再读一次最新状态。
    private func perform(_ kind: Work, failure: String, _ request: () async throws -> SyncStatus) async -> Bool {
        guard work == nil else { return false }
        work = kind
        problem = nil
        let number = ticket()
        var succeeded = true
        do {
            accept(try await request(), number)
        } catch is CancellationError {
            succeeded = false
        } catch {
            problem = Self.describe(error, fallback: failure)
            succeeded = false
        }
        await refresh()
        work = nil
        return succeeded
    }

    /// 手动同步。返回给用户看的一句结果。
    @discardableResult
    func syncNow() async -> String? {
        let done = await perform(.syncing, failure: "这次没同步成。内容都还在手机里。") { try await service.syncNow() }
        await onRecordsChanged?()
        guard done else { return nil }
        if let status, status.block == nil, status.conflicts.isEmpty, status.pending.isEmpty { return "同步过了" }
        return nil
    }

    /// 撤销期过后的静默发送，失败只体现在状态里。
    func syncQuietly() async {
        guard canSend, work == nil else { return }
        let number = ticket()
        if let next = try? await service.syncNow() { accept(next, number) }
        await refresh()
        await onRecordsChanged?()
    }

    func authorize(_ choice: SyncAuthorization) async -> Bool {
        let done = await perform(.authorizing, failure: "这个选择没有存上，请再试一次。") {
            try await service.setAuthorization(choice)
        }
        if done, choice == .allowStorageOnly { await syncNow() }
        return done
    }

    // MARK: 处理授权

    func allowProcessing(_ offer: ProcessingOffer) async -> Bool {
        let done = await perform(.authorizing, failure: "这个选择没有存上，请再试一次。") {
            try await service.allowProcessing(offer)
        }
        if done { await syncNow() }
        return done
    }

    func allowProcessing(itemID: UUID) async -> Bool {
        let done = await perform(.authorizing, failure: "没能交给服务器处理，请再试一次。") {
            try await service.allowProcessing(itemID: itemID)
        }
        if done { await syncNow() }
        return done
    }

    // MARK: 对已同步记录的选择

    /// 先存在本机再发，离线也能选；做完重读记录，界面按记录上的状态说话。
    func act(_ choose: (any PairingSync) async throws -> Void) async -> Bool {
        let done = await perform(.resolving, failure: "这个选择没有存上，请再试一次。") {
            try await choose(service)
            return try await service.status()
        }
        await onRecordsChanged?()
        if done { await syncQuietly() }
        return done
    }

    // MARK: 配对

    func cancelPreview() {
        previewGeneration += 1
        problem = nil
    }

    private func preview(_ request: () async throws -> PairingPreview) async -> PairingPreview? {
        previewGeneration += 1
        let generation = previewGeneration
        problem = nil
        do {
            let preview = try await request()
            return generation == previewGeneration ? preview : nil
        } catch {
            if generation == previewGeneration {
                problem = Self.describe(error, fallback: "连不上这台服务器。检查地址、配对码和网络。")
            }
            return nil
        }
    }

    func preview(address: String, code: String) async -> PairingPreview? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        return await preview { try await service.previewPairing(address: address, code: code) }
    }

    /// 只认浮标服务端出示的配对链接。
    static func pairingURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "shiye", url.host?.lowercased() == "pair" else { return nil }
        return url
    }

    func preview(scanned text: String) async -> PairingPreview? {
        guard let url = Self.pairingURL(text) else {
            problem = "这不是浮标的配对二维码。"
            return nil
        }
        return await preview { try await service.previewPairing(uri: url) }
    }

    func confirm(_ preview: PairingPreview, deviceName: String, enableReminders: Bool) async -> Bool {
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return await perform(.pairing, failure: "没连上。配对码可能过期或用过了，换一个再试。") {
            try await service.confirmPairing(preview, deviceName: name.isEmpty ? "iPhone" : name,
                                             enableReminders: enableReminders)
        }
    }

    // MARK: 冲突

    /// 只对用户实际看到的那一版做决定；版本已经变了就不动。
    func resolve(_ conflict: SyncConflict, choosing choice: SyncConflictChoice) async -> Bool {
        await refresh()
        guard status?.conflicts.contains(conflict) == true else {
            problem = "版本有变化，请重新核对两版。"
            return false
        }
        let done = await perform(.resolving, failure: "没能保存，两版都还在。再试一次。") {
            try await service.resolve(conflict, choosing: choice)
        }
        await onRecordsChanged?()
        guard done else { return false }
        if status?.conflicts.contains(where: { $0.id == conflict.id }) == true {
            problem = "这处还没处理完，两版都还在。"
            return false
        }
        // 别处删掉后保留下来的是一条新记录，没有别的地方催它发送。另起任务，页面不等附件传完。
        Task { await syncQuietly() }
        return true
    }

    func invite() async -> PairingInvitation? {
        problem = nil
        do {
            return try await service.invite()
        } catch {
            problem = Self.describe(error, fallback: "连不上服务器，拿不到配对码。")
            return nil
        }
    }

    /// 服务层给了中文说明就用它的，否则用这里按场景写的一句。
    static func describe(_ error: Error, fallback: String) -> String {
        if let text = (error as? LocalizedError)?.errorDescription,
           text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            return text
        }
        return fallback
    }
}
