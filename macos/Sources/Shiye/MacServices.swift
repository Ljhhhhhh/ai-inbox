import AppKit
import AVFoundation
import Carbon
import Security
import Speech
import SwiftUI
import UserNotifications

struct Credentials: Codable, Equatable {
    let token: String
    let server: String
    /// 多用户账号空间绑定的账号编号；单人/旧版凭证为空。
    var accountId: String? = nil
}

enum CredentialStorage {
    static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.shiye.macos.pairing",
         kSecAttrAccount as String: id.uuidString.lowercased()]
    }

    static func save(_ credentials: Credentials, id: UUID, directory: URL?) throws {
        let data = try JSONEncoder().encode(credentials)
        if let directory {
            let file = directory.appendingPathComponent("device-auth.json")
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return
        }
        let selector = query(id)
        let changes = [kSecValueData as String: data]
        var result = SecItemUpdate(selector as CFDictionary, changes as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(selector.merging(changes) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
    }

    static func read(id: UUID, directory: URL?) throws -> Credentials? {
        if let directory {
            let file = directory.appendingPathComponent("device-auth.json")
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            return try JSONDecoder().decode(Credentials.self, from: Data(contentsOf: file))
        }
        var selector = query(id)
        selector[kSecReturnData as String] = true
        var data: CFTypeRef?
        let result = SecItemCopyMatching(selector as CFDictionary, &data)
        guard result != errSecItemNotFound else { return nil }
        guard result == errSecSuccess, let data = data as? Data else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
        return try JSONDecoder().decode(Credentials.self, from: data)
    }

    static func clear(id: UUID, directory: URL?) throws {
        if let directory {
            let file = directory.appendingPathComponent("device-auth.json")
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } else {
            let result = SecItemDelete(query(id) as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(result))
            }
        }
    }
}

final class GlobalShortcut {
    private var eventHandler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var previous: (UInt32, UInt32)?
    private var id: UInt32 = 0
    var pressed: (() -> Void)?

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == 0x53485945 else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(pointer).takeUnretainedValue()
            let pressedId = id.id
            DispatchQueue.main.async { if shortcut.id == pressedId { shortcut.pressed?() } }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    func configure(code: UInt32, modifiers: UInt32, enabled: Bool) -> Bool {
        guard eventHandler != nil else { return false }
        guard enabled else {
            if let registration { UnregisterEventHotKey(registration) }
            registration = nil
            previous = nil
            id &+= 1
            return true
        }
        if let previous, previous == (code, modifiers) { return true }
        let proposedId = id &+ 1
        let key = EventHotKeyID(signature: 0x53485945, id: proposedId)
        var replacement: EventHotKeyRef?
        guard RegisterEventHotKey(code, modifiers, key, GetApplicationEventTarget(),
                                  UInt32(kEventHotKeyExclusive), &replacement) == noErr else { return false }
        if let registration { UnregisterEventHotKey(registration) }
        registration = replacement
        id = proposedId
        previous = (code, modifiers)
        return true
    }

    static let keys: [(UInt32, String)] = [(49, "空格"), (40, "K"), (45, "N"), (15, "R"), (1, "S"), (17, "T"), (34, "I")]
    static let modifiers: [(UInt32, String)] = [(2048, "⌥"), (6400, "⌘⌃"), (2304, "⌘⌥"), (6144, "⌃⌥"), (2816, "⌘⌥⇧")]

    static func display(_ settings: Settings) -> String {
        guard settings.hotKeyEnabled else { return "" }
        let modifier = modifiers.first { $0.0 == settings.hotKeyModifiers }?.1 ?? ""
        let key = keys.first { $0.0 == settings.hotKeyCode }?.1 ?? ""
        return "\(modifier) \(key)"
    }
}

/// 录音时的真实音量和时长。单独观察，出声时只重画音量条和浮标。
@MainActor
final class VoiceMeter: ObservableObject {
    static let bars = 46
    /// 每格 0...1，最新的在末尾。
    @Published var levels = [CGFloat](repeating: 0, count: VoiceMeter.bars)
    @Published var seconds = 0

    func reset() {
        levels = [CGFloat](repeating: 0, count: Self.bars)
        seconds = 0
    }

    /// 分贝换成 0...1：-50 dB 以下当作安静。
    static func level(decibels: Float) -> CGFloat { CGFloat(min(max((decibels + 50) / 50, 0), 1)) }
}

enum VoiceIssue: Equatable {
    case microphoneDenied
    /// 转写没成；录音还在。
    case notHeard(title: String, detail: String?)
}

@MainActor
final class VoiceCapture: ObservableObject {
    @Published var audioId: UUID?
    @Published var recording = false
    @Published var transcribing = false
    @Published var status: String?
    @Published var playing = false
    @Published var issue: VoiceIssue?
    let meter = VoiceMeter()
    private var metering: Task<Void, Never>?
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var turn = UUID()
    private var pendingStart: UUID?
    private var playbackCheck: Task<Void, Never>?
    let store: Store

    init(store: Store) {
        self.store = store
        let used = Set(store.library.entries.compactMap(\.audioId))
        let files = (try? FileManager.default.contentsOfDirectory(at: store.directory.appendingPathComponent("Audio"),
                 includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        audioId = files.filter { $0.pathExtension == "m4a" }.sorted {
            let a = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let b = try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (a ?? .distantPast) > (b ?? .distantPast)
        }.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }.first { !used.contains($0) }
        if audioId != nil { status = "已恢复本机录音草稿。可回听、转写或补文字。" }
    }

    func start(authorize: () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }) async {
        guard store.isActiveSpace, audioId == nil, !recording, pendingStart == nil else { return }
        let attempt = UUID()
        pendingStart = attempt
        issue = nil
        let allowed = await authorize()
        guard pendingStart == attempt, store.isActiveSpace else { return }
        pendingStart = nil
        guard allowed else {
            status = "麦克风权限未开启。可以键入文字，或在系统设置中授权。"
            issue = .microphoneDenied
            return
        }
        guard audioId == nil, !recording else { return }
        let id = UUID()
        do {
            let recorder = try AVAudioRecorder(url: store.audioURL(id), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
            ])
            recorder.isMeteringEnabled = true
            guard recorder.record(forDuration: 1800) else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
            audioId = id
            recording = true
            status = "正在录音"
            startMetering()
        } catch {
            try? FileManager.default.removeItem(at: store.audioURL(id))
            status = "无法录音。\(error.localizedDescription)"
        }
    }

    func cancelPendingStart() { pendingStart = nil }

    private func startMetering() {
        meter.reset()
        metering = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self, let recorder = self.recorder else { return }
                // 录满 30 分钟时系统自己停了
                guard recorder.isRecording else { return self.finishRecording() }
                recorder.updateMeters()
                self.meter.levels = Array(self.meter.levels.dropFirst()) + [VoiceMeter.level(decibels: recorder.averagePower(forChannel: 0))]
                if self.meter.seconds != Int(recorder.currentTime) { self.meter.seconds = Int(recorder.currentTime) }
            }
        }
    }

    /// 收起随手记后，下次打开重新给出「说一句」：用户可能已经去系统设置里打开了权限。
    func forgetDeniedMicrophone() {
        guard issue == .microphoneDenied else { return }
        issue = nil
        status = nil
    }

    func finishRecording() {
        metering?.cancel()
        recorder?.stop()
        recorder = nil
        recording = false
        status = "录音已保留。"
    }

    func stop(_ completion: @escaping (String) -> Void) {
        finishRecording()
        transcribe(completion)
    }

    func transcribe(_ completion: @escaping (String) -> Void) {
        guard let id = audioId, !recording, !transcribing else { return }
        transcribing = true
        issue = nil
        let generation = UUID()
        turn = generation
        SFSpeechRecognizer.requestAuthorization { [weak self] authorization in
            Task { @MainActor in
                guard let self, self.turn == generation else { return }
                let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
                guard authorization == .authorized, let recognizer, recognizer.isAvailable,
                      recognizer.supportsOnDeviceRecognition else {
                    self.transcribing = false
                    self.status = "本机普通话转写不可用。录音已保留，可以回听或手动输入。"
                    self.issue = .notHeard(title: "这台 Mac 现在转不了文字", detail: "录音留着，可以回听，也可以自己打字。")
                    return
                }
                self.recognizer = recognizer
                let request = SFSpeechURLRecognitionRequest(url: self.store.audioURL(id))
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = false
                self.recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    Task { @MainActor in
                        guard let self, self.turn == generation else { return }
                        if let result, result.isFinal {
                            let text = result.bestTranscription.formattedString
                            completion(text)
                            self.transcribing = false
                            self.status = "可以修改转写。"
                            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.issue = .notHeard(title: "这次没听清，录音留着", detail: nil) }
                        } else if let error {
                            self.transcribing = false
                            self.status = "转写失败，录音已保留。\(error.localizedDescription)"
                            self.issue = .notHeard(title: "这次没听清，录音留着", detail: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    func togglePlayback() {
        guard let id = audioId, !recording else { return }
        if playing { player?.stop(); playing = false; return }
        do {
            player = try AVAudioPlayer(contentsOf: store.audioURL(id))
            playing = player?.play() == true
            playbackCheck?.cancel()
            playbackCheck = Task {
                while self.player?.isPlaying == true && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if !Task.isCancelled { self.playing = false }
            }
        } catch { status = "录音无法播放。\(error.localizedDescription)" }
    }

    func stopTranscription() {
        turn = UUID()
        recognition?.cancel()
        recognition = nil
        transcribing = false
        status = "转写已停止，录音已保留。"
        issue = nil
    }

    /// 切换账号空间前调用：如果正在录音，先安全落盘到原空间的 Audio 目录，不删文件；取消在途转写与回放。
    func prepareForSpaceSwitch() {
        cancelPendingStart()
        turn = UUID()
        metering?.cancel()
        recognition?.cancel()
        recognition = nil
        if recording {
            recorder?.stop()
            recorder = nil
            recording = false
        }
        playbackCheck?.cancel()
        player?.stop()
        player = nil
        playing = false
        transcribing = false
        audioId = nil
        status = nil
        issue = nil
    }

    func clear(removeRecording: Bool) {
        cancelPendingStart()
        turn = UUID()
        metering?.cancel()
        recognition?.cancel()
        recorder?.stop()
        player?.stop()
        if removeRecording, let id = audioId { try? FileManager.default.removeItem(at: store.audioURL(id)) }
        audioId = nil
        status = nil
        issue = nil
        recording = false
        transcribing = false
        playing = false
    }
}

@MainActor
protocol NotificationScheduling {
    func authorization() async -> UNAuthorizationStatus
    func pending() async -> [String]
    func delivered() async -> [String]
    func add(_ request: UNNotificationRequest) async throws
    func remove(_ identifiers: [String])
}

struct SystemNotifications: NotificationScheduling {
    let center: UNUserNotificationCenter

    func authorization() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }
    func pending() async -> [String] { await center.pendingNotificationRequests().map(\.identifier) }
    func delivered() async -> [String] { await center.deliveredNotifications().map { $0.request.identifier } }
    func add(_ request: UNNotificationRequest) async throws { try await center.add(request) }
    func remove(_ identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

final class ReminderNotifications: NSObject, UNUserNotificationCenterDelegate {
    var delivered: ((String) -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { self.delivered?(notification.request.identifier) }
        completionHandler([.banner, .sound])
    }
}
