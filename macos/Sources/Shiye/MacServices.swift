import AppKit
import AVFoundation
import Carbon
import Security
import Speech
import SwiftUI
import UserNotifications

struct Credentials: Codable {
    let token: String
    let server: String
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

@MainActor
final class VoiceCapture: ObservableObject {
    @Published var audioId: UUID?
    @Published var recording = false
    @Published var transcribing = false
    @Published var status: String?
    @Published var playing = false
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var turn = UUID()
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

    func start() async {
        guard audioId == nil, !recording else { return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            status = "麦克风权限未开启。可以键入文字，或在系统设置中授权。"
            return
        }
        guard audioId == nil, !recording else { return }
        let id = UUID()
        do {
            let recorder = try AVAudioRecorder(url: store.audioURL(id), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
            ])
            guard recorder.record(forDuration: 1800) else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
            audioId = id
            recording = true
            status = "正在录音"
        } catch { status = "无法录音。\(error.localizedDescription)" }
    }

    func finishRecording() {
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
                            completion(result.bestTranscription.formattedString)
                            self.transcribing = false
                            self.status = "可以修改转写。"
                        } else if let error {
                            self.transcribing = false
                            self.status = "转写失败，录音已保留。\(error.localizedDescription)"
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
    }

    func clear(removeRecording: Bool) {
        turn = UUID()
        recognition?.cancel()
        recorder?.stop()
        player?.stop()
        if removeRecording, let id = audioId { try? FileManager.default.removeItem(at: store.audioURL(id)) }
        audioId = nil
        status = nil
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
