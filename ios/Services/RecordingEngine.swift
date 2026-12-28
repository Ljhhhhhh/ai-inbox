import Foundation

struct RecordingReading: Sendable {
    let elapsed: TimeInterval
    let level: Float  // 0...1
}

protocol RecordingEngine: Sendable {
    func requestPermission() async -> Bool
    /// `interrupted` fires when a call, a lost input route or leaving the foreground ends capture.
    func start(writingTo file: URL, interrupted: @escaping @Sendable () -> Void) async throws
    /// nil once capture has stopped, including a system interruption.
    func reading() async -> RecordingReading?
    func stop() async
}

struct UnavailableRecordingEngine: RecordingEngine {
    func requestPermission() async -> Bool { true }
    func start(writingTo file: URL, interrupted: @escaping @Sendable () -> Void) async throws { throw CaptureMediaError.unavailable }
    func reading() async -> RecordingReading? { nil }
    func stop() async {}
}

#if os(iOS)
import AVFoundation
import UIKit

// ADTS AAC stays readable when the process dies mid-recording; an MPEG-4 container would not.
@MainActor
final class AppleRecordingEngine: RecordingEngine {
    private var recorder: AVAudioRecorder?
    private var observers: [NSObjectProtocol] = []
    private var generation = 0
    // 开关音频会话要几百毫秒，放在主线程会让录音面板和震动跟着卡住。串行保证开和关按调用顺序执行。
    private static let audio = DispatchQueue(label: "app.fubiao.recording", qos: .userInitiated)

    nonisolated init() {}

    func requestPermission() async -> Bool { await AVAudioApplication.requestRecordPermission() }

    func start(writingTo file: URL, interrupted: @escaping @Sendable () -> Void) async throws {
        generation += 1
        let mine = generation
        let next = try await withCheckedThrowingContinuation { done in
            Self.audio.async { done.resume(with: Result { try Self.open(file) }) }
        }
        // 开麦途中已经叫停：马上关掉，不能让麦克风一直开着。
        guard mine == generation else { return await Self.close(next) }
        recorder = next
        observe(interrupted)
        // 开麦途中退到后台时还没有监听：停下来，由轮询把录音封存。
        if UIApplication.shared.applicationState == .background { next.stop() }
    }

    private nonisolated static func open(_ file: URL) throws -> AVAudioRecorder {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        // 默认录音时系统不震动，按住、松手、取消的反馈就没了。
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
        let next = try AVAudioRecorder(url: file, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ])
        next.isMeteringEnabled = true
        guard next.record() else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw CaptureMediaError.unavailable
        }
        return next
    }

    private static func close(_ recorder: AVAudioRecorder?) async {
        await withCheckedContinuation { done in
            audio.async {
                recorder?.stop()
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                done.resume()
            }
        }
    }

    private func observe(_ interrupted: @escaping @Sendable () -> Void) {
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, when matches: @escaping @Sendable (Notification) -> Bool) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard matches(note) else { return }
                MainActor.assumeIsolated {
                    // Stopping finalizes the file before the service seals it.
                    self?.recorder?.stop()
                    interrupted()
                }
            })
        }
        watch(AVAudioSession.interruptionNotification) {
            $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
        }
        watch(AVAudioSession.routeChangeNotification) {
            $0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        }
        watch(AVAudioSession.mediaServicesWereResetNotification) { _ in true }
        watch(UIApplication.didEnterBackgroundNotification) { _ in true }
    }

    func reading() async -> RecordingReading? {
        guard let recorder, recorder.isRecording else { return nil }
        recorder.updateMeters()
        let level = pow(10, recorder.averagePower(forChannel: 0) / 20)
        return RecordingReading(elapsed: recorder.currentTime, level: min(1, max(0, level)))
    }

    func stop() async {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        generation += 1
        let current = recorder
        recorder = nil
        await Self.close(current)
    }
}
#endif
