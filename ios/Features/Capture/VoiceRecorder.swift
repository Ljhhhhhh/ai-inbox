import Foundation
import Observation

/// 这条语音能不能选「主动思考」。
enum ReflectionAccess: Equatable {
    /// 没连服务器：没有这个选择，也不多说。
    case unconnected
    case available
    /// 连着服务器但只存着：说明原因，不放点了没用的开关。
    case storageOnly(String)

    static func of(_ status: SyncStatus?) -> ReflectionAccess {
        guard let status, status.connection != nil else { return .unconnected }
        if status.authorization == .allowStorageOnly, status.processingAllowed, !status.processingChanged { return .available }
        return .storageOnly(status.processingChanged ? "服务器的处理方式变了，核对前只存着" : "还没允许服务器处理，这条只存着")
    }
}

/// 按住说话的手势判定，以按下的位置为起点，同安卓。
struct VoiceGesture: Equatable {
    enum Intent: Equatable { case think, saveOnly, cancel }

    static let enterLeft: CGFloat = 60
    static let leaveLeft: CGFloat = 40
    static let cancelUp: CGFloat = 84

    var offersChoice = true
    private(set) var saveOnly = false
    private(set) var cancelling = false

    /// 返回状态是否变了（变一次轻震一下）。
    mutating func drag(left: CGFloat, up: CGFloat) -> Bool {
        let before = (saveOnly, cancelling)
        // 斜着滑偏左的算「只存着」：宁可多留一条，也不误丢录音。
        cancelling = up >= Self.cancelUp && up >= left
        if !cancelling && offersChoice {
            if left >= Self.enterLeft { saveOnly = true } else if left <= Self.leaveLeft { saveOnly = false }
        }
        return before != (saveOnly, cancelling)
    }

    /// 松手时的结果。
    var released: Intent { cancelling ? .cancel : kept }
    /// 手势被打断、退到后台：照当时的选择收下，不丢。
    var kept: Intent { saveOnly ? .saveOnly : .think }
}

/// 麦克风权限。换成假的就能在没有话筒的地方测。
struct Microphone {
    enum Access { case undetermined, granted, denied }

    /// 安装包里写了用途说明才能申请，否则系统直接结束应用。
    var declared: Bool
    var access: () -> Access
    var request: () async -> Bool
}

/// 一次录音从起手到收下。录音本身在 `InboxCaptureMedia` 里。
@MainActor
@Observable
final class VoiceRecorder {
    enum Mode: Equatable { case hold, tap }

    struct Session: Equatable {
        var mode: Mode
        var gesture: VoiceGesture
        /// 麦克风真的开起来了。之前界面不能说「正在听」。
        var live = false
        var elapsed: TimeInterval = 0
        var levels = [Float](repeating: 0, count: 40)
    }

    /// 录音键以外的浮层。
    enum Prompt: String, Identifiable {
        case prepare, explain, denied
        var id: String { rawValue }
    }

    private(set) var session: Session?
    var prompt: Prompt?

    private let model: HomeModel
    let microphone: Microphone
    private let interval: Duration
    /// 录下来的交给别处（发到对话）时用；为 nil 就收成一条记录。`released`：是用户松手或点了发送，不是被打断。
    @ObservationIgnored private let deliver: ((InboxAttachment, _ released: Bool) async -> Void)?
    @ObservationIgnored private var recordingID: UUID?
    /// 麦克风还没开起来就松手了：开起来以后照这个办。
    @ObservationIgnored private var early: (intent: VoiceGesture.Intent, released: Bool)?
    @ObservationIgnored private var starting = false
    @ObservationIgnored private(set) var monitor: Task<Void, Never>?
    @ObservationIgnored private(set) var closing: Task<Void, Never>?

    init(model: HomeModel, microphone: Microphone, interval: Duration = .milliseconds(80),
         deliver: ((InboxAttachment, Bool) async -> Void)? = nil) {
        self.model = model
        self.microphone = microphone
        self.interval = interval
        self.deliver = deliver
    }

    var isAvailable: Bool { model.media != nil && microphone.declared }
    var recording: Bool { session != nil }

    /// 点一下或按住起手。没权限时出说明，返回 false。
    @discardableResult
    func start(_ mode: Mode) -> Bool {
        guard isAvailable, session == nil, !starting, model.phase == .ready, let media = model.media else { return false }
        #if ACCEPTANCE
        // 巡览只造可见的录音状态，不开麦也不写录音文件。
        let fake = ProcessInfo.processInfo.environment["FUBIAO_ACCESS_VOICE"]
        if fake == "1" {
            session = Session(mode: mode, gesture: VoiceGesture(offersChoice: false), live: true, elapsed: 3)
            return true
        }
        if fake == "store" {  // 商店截图：和正式录音一样给出两个收下方式，波形要看得出在录
            var shown = Session(mode: mode, gesture: VoiceGesture(offersChoice: model.reflectionAccess == .available),
                                live: true, elapsed: 12)
            shown.levels = shown.levels.indices.map { Float(0.02 + 0.2 * abs(sin(Double($0) * 0.7))) }
            session = shown
            return true
        }
        #endif
        switch microphone.access() {
        case .granted: break
        case .undetermined:
            prompt = .explain
            return false
        case .denied:
            prompt = .denied
            return false
        }
        prompt = nil
        // 发到对话的录音没有「只存着」可选。
        session = Session(mode: mode, gesture: VoiceGesture(offersChoice: deliver == nil && model.reflectionAccess == .available))
        early = nil
        starting = true
        monitor = Task { await run(media) }
        return true
    }

    /// 说明浮层里的「开启麦克风」：系统给了权限就切成点开式录音。
    func allow() async {
        prompt = nil
        if await microphone.request() {
            start(.tap)
        } else {
            prompt = .denied
        }
    }

    private func run(_ media: any InboxCaptureMedia) async {
        let id: UUID
        do {
            id = try await media.startRecording()
        } catch {
            starting = false
            session = nil
            early = nil
            model.reportMedia(error, fallback: "没能开始录音，请再试一次。")
            return
        }
        starting = false
        if let early {
            self.early = nil
            await close(id, early.intent, media: media, choice: false, released: early.released)
            return
        }
        recordingID = id
        session?.live = true
        while recordingID == id {
            let reading = await media.currentRecording()
            guard recordingID == id else { return }
            guard let reading, reading.id == id else {
                // 系统中断、已经封存：收回同一份录音。
                let intent = session?.gesture.kept ?? .think
                let choice = session?.gesture.offersChoice == true
                recordingID = nil
                session = nil
                await close(id, intent, media: media, choice: choice, released: false)
                return
            }
            session?.elapsed = reading.elapsed
            if var levels = session?.levels {
                levels.removeFirst()
                levels.append(reading.level)
                session?.levels = levels
            }
            try? await Task.sleep(for: interval)
        }
    }

    /// 返回状态是否变了。
    func drag(left: CGFloat, up: CGFloat) -> Bool {
        guard session?.mode == .hold else { return false }
        return session?.gesture.drag(left: left, up: up) ?? false
    }

    /// 按住模式松手。
    func release() {
        guard let session, session.mode == .hold else { return }
        end(session.gesture.released)
    }

    /// 按下就开了麦，很快抬手说明只是点了一下：转成点开式，接着录。
    func latch() { session?.mode = .tap }

    /// 手势被系统打断、离开页面、退到后台。
    func keep() {
        guard let session else { return }
        end(session.gesture.kept, released: false)
    }

    /// 点开录的按钮，以及读屏动作。
    func end(_ intent: VoiceGesture.Intent, released: Bool = true) {
        guard let current = session, let media = model.media else { return }
        session = nil
        guard let id = recordingID else {
            early = (intent, released)
            return
        }
        recordingID = nil
        closing = Task {
            await close(id, intent, media: media, choice: current.gesture.offersChoice, released: released)
        }
    }

    private func close(_ id: UUID, _ intent: VoiceGesture.Intent, media: any InboxCaptureMedia, choice: Bool,
                       released: Bool) async {
        if intent == .cancel {
            do {
                try await media.cancelRecording(id)
                model.announce("没有留下录音")
            } catch {
                model.reportMedia(error, fallback: "没能删掉这段录音。")
            }
            return
        }
        let reflection: CaptureReflection = choice && intent == .think ? .requestReflection : .saveOnly
        // 录音还没进记录之前，不当成「没存成」列出来。
        model.holdMedia(id)
        do {
            let attachment = try await media.finishRecording(id, reflection: reflection)
            if let deliver {
                await deliver(attachment, released)
                model.releaseMedia(id)
                await model.refreshRecovery()
            } else {
                await model.captureVoice(attachment, reflection: reflection)
            }
        } catch {
            model.releaseMedia(id)
            model.reportMedia(error, fallback: "这段录音没存成。")
            await model.refreshRecovery()
        }
    }

    /// 测试用：等录音走完。
    func settle() async {
        await monitor?.value
        await closing?.value
    }
}
