import Foundation

/// 一个空间的总开关。关上以后它的网络请求和通知登记都停下，在途的响应直接丢掉，
/// 待传的操作留在原空间，下次带着同一个操作编号重发。
final class SpaceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var shut: Bool

    init(closed: Bool = false) { shut = closed }

    var isClosed: Bool { lock.withLock { shut } }
    func close() { lock.withLock { shut = true } }
    func reopen() { lock.withLock { shut = false } }
    func check() throws { if isClosed { throw StoreError.closed } }
}

struct GatedTransport: SyncTransport {
    let inner: any SyncTransport
    let gate: SpaceGate

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let answer = try await exchange(request)
        return (answer.data, answer.status)
    }

    func exchange(_ request: URLRequest) async throws -> (data: Data, status: Int, retryAfter: Int?) {
        try gate.check()
        let answer = try await inner.exchange(request)
        try gate.check()
        return answer
    }

    func download(_ request: URLRequest, to destination: URL) async throws -> Int {
        try gate.check()
        let status = try await inner.download(request, to: destination)
        if gate.isClosed { try? FileManager.default.removeItem(at: destination) }
        try gate.check()
        return status
    }
}

struct GatedReminderCenter: ReminderCenter {
    let inner: any ReminderCenter
    let gate: SpaceGate

    func access(request: Bool) async throws -> ReminderAccess {
        try await inner.access(request: request && !gate.isClosed)
    }

    func inventory() async -> ReminderInventory {
        gate.isClosed ? .init(pending: [], delivered: []) : await inner.inventory()
    }

    func remove(pending: Set<String>, delivered: Set<String>) async {
        if !gate.isClosed { await inner.remove(pending: pending, delivered: delivered) }
    }

    func schedule(id: String, at date: Date) async throws {
        try gate.check()
        try await inner.schedule(id: id, at: date)
        // 登记到一半换了空间：系统刚收下的这一条也撤掉。
        if gate.isClosed {
            await inner.remove(pending: [id], delivered: [id])
            throw StoreError.closed
        }
    }
}
