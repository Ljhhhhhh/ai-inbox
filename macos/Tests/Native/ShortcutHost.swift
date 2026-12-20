import AppKit
import Carbon
import CoreGraphics

@MainActor
final class ShortcutHost: NSObject, NSApplicationDelegate {
    let directory: URL
    let bundle: URL
    let window = NSWindow(contentRect: NSRect(x: 120, y: 190, width: 380, height: 170),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let input = NSTextField()
    let child = Process()
    var occupied: EventHotKeyRef?
    static let hotkeyMarker: Int64 = 0x5348495945484F54
    var scopeTap: CFMachPort?

    init(directory: URL, bundle: URL) { self.directory = directory; self.bundle = bundle }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "拾页快捷键测试宿主"
        input.placeholderString = "合成测试输入"
        input.frame = NSRect(x: 24, y: 86, width: 330, height: 30)
        window.contentView?.addSubview(input)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(input)
        Task {
            let status: Int32
            do { try await run(); status = 0 }
            catch { print("Shortcut host: \(error.localizedDescription)"); status = 1 }
            if child.isRunning { child.terminate() }
            if let occupied { UnregisterEventHotKey(occupied) }
            if let scopeTap { CFMachPortInvalidate(scopeTap) }
            fflush(stdout)
            exit(status)
        }
    }

    func run() async throws {
        guard CGPreflightPostEventAccess(), CGPreflightListenEventAccess() else {
            throw ScenarioError("skipped: existing event-post or listen access is unavailable")
        }
        let keyEvents = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(keyEvents), callback: { _, _, event, _ in
                guard event.getIntegerValueField(.eventSourceUserData) == ShortcutHost.hotkeyMarker else { return Unmanaged.passUnretained(event) }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return nil }
                return Unmanaged.passUnretained(event)
            }, userInfo: nil), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            throw ScenarioError("skipped: cannot install scoped event filter")
        }
        scopeTap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        let result = RegisterEventHotKey(40, 2816, .init(signature: 0x53485948, id: 1),
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &occupied)
        guard result == noErr else { throw ScenarioError("test host could not claim conflict combination: \(result)") }
        child.executableURL = bundle.appendingPathComponent("Contents/MacOS/Shiye")
        var env = ProcessInfo.processInfo.environment
        env["SHIYE_DATA_DIR"] = directory.appendingPathComponent("profile").path
        env["SHIYE_LOCAL_ACCEPTANCE"] = "hotkey"
        env["SHIYE_ACCEPTANCE_CONTROL"] = directory.path
        env["SHIYE_TEST_HOTKEY"] = "1"
        child.environment = env
        try child.run()
        _ = try await awaitState("launch") { ($0["status"] as? String)?.isEmpty == false }
        try send("conflict")
        let conflict = try await awaitState("conflict") { $0["action"] as? String == "conflict" }
        guard conflict["code"] as? Int == 49, (conflict["status"] as? String)?.contains("无法注册") == true else {
            throw ScenarioError("conflict did not retain old key: \(conflict)")
        }
        try send("change")
        _ = try await awaitState("changed") { $0["code"] as? Int == 17 }
        print("Carbon registration: conflictRejected=true priorKeyPreserved=true changed=true")
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(input)
        guard await hostOwnsFocus() else { throw ScenarioError("test host could not acquire foreground focus") }
        print("Foreground was own application and text editor before hotkey")
        try send("stage-save")
        _ = try await awaitState("seeded") { $0["action"] as? String == "stage-save" }
        try postHotkey()
        var panel = try await awaitState("globally opened through Quartz and Carbon") { $0["panel_key"] as? Bool == true }
        print("Opened with key panel: appActive=\(panel["app_active"] ?? "?") hostFrontmost=\(isHostFrontmost)")
        guard isHostFrontmost else { throw ScenarioError("capture changed the foreground application") }
        try post(key: 36, flags: .maskCommand, to: child.processIdentifier)
        let saved = try await awaitState("saved and closed") { $0["saved"] as? Int == 1 && $0["panel"] as? Bool == false }
        guard saved["draft"] as? String == "", await hostOwnsFocus() else { throw ScenarioError("focus or draft after saving") }
        try send("stage-cancel")
        _ = try await awaitState("seeded cancellation") { $0["action"] as? String == "stage-cancel" }
        try postHotkey()
        panel = try await awaitState("reopened") { $0["panel_key"] as? Bool == true }
        guard panel["panel_key"] as? Bool == true, isHostFrontmost else { throw ScenarioError("second capture changed the foreground application") }
        try post(key: 53, flags: [], to: child.processIdentifier)
        let cancelled = try await awaitState("cancelled and closed") { $0["panel"] as? Bool == false }
        guard cancelled["saved"] as? Int == 1, (cancelled["draft"] as? String)?.contains("取消") == true,
              await hostOwnsFocus() else { throw ScenarioError("cancel wrote an entry, lost draft, or did not restore focus") }
        print("Cross-app capture: nonactivating=true saved=true cancelled=true focusedEditorRestored=true")
        try send("quit")
    }

    private var isHostFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    private func hostOwnsFocus() async -> Bool {
        for _ in 0..<30 {
            if isHostFrontmost && window.isKeyWindow && input.currentEditor() != nil { return true }
            try? await Task.sleep(for: .milliseconds(80))
        }
        return false
    }

    private func post(key: CGKeyCode, flags: CGEventFlags, to pid: pid_t) throws {
        guard isHostFrontmost,
              pid == ProcessInfo.processInfo.processIdentifier || (child.isRunning && pid == child.processIdentifier) else {
            throw ScenarioError("owned foreground context changed; no key events posted")
        }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
                throw ScenarioError("cannot create key event")
            }
            event.flags = flags
            event.postToPid(pid)
        }
    }

    private func postHotkey() throws {
        guard isHostFrontmost, window.isKeyWindow, input.currentEditor() != nil,
              let scopeTap, CGEvent.tapIsEnabled(tap: scopeTap) else {
            throw ScenarioError("host is not focused or filtering is unavailable; no global key events posted")
        }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 17, keyDown: down) else {
                throw ScenarioError("cannot create test hotkey chord")
            }
            event.flags = [.maskCommand, .maskAlternate, .maskShift]
            event.setIntegerValueField(.eventSourceUserData, value: Self.hotkeyMarker)
            event.post(tap: .cgSessionEventTap)
        }
    }

    private func send(_ command: String) throws {
        try Data(command.utf8).write(to: directory.appendingPathComponent("app-command"), options: .atomic)
    }

    private func awaitState(_ name: String, _ condition: ([String: Any]) -> Bool) async throws -> [String: Any] {
        for _ in 0..<40 {
            if let data = try? Data(contentsOf: directory.appendingPathComponent("app-state.json")),
               let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any], condition(state) { return state }
            try await Task.sleep(for: .milliseconds(85))
        }
        throw ScenarioError("timed out waiting for \(name)")
    }
}

struct ScenarioError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

@main
struct Main {
    @MainActor static func main() {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let bundle = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let app = NSApplication.shared
        let controller = ShortcutHost(directory: root, bundle: bundle)
        app.setActivationPolicy(.regular)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}
