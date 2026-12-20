import AppKit
import ApplicationServices

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2, let pid = Int32(args[0]), AXIsProcessTrusted(),
      NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.contains("shiye") == true else {
    exit(2)
}
let app = AXUIElementCreateApplication(pid)
if args[1] == "activate" {
    exit(NSRunningApplication(processIdentifier: pid)?.activate() == true ? 0 : 6)
}

func value(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, key as CFString, &result) == .success ? result : nil
}
func label(_ el: AXUIElement, _ key: String) -> String { value(el, key) as? String ?? "" }
func children(_ el: AXUIElement, _ key: String) -> [AXUIElement] { value(el, key) as? [AXUIElement] ?? [] }
func descend(_ el: AXUIElement, _ depth: Int = 0) -> [AXUIElement] {
    guard depth < 24 else { return [] }
    return [el] + children(el, "AXChildren").flatMap { descend($0, depth + 1) }
}

// Only this app's windows and its own menu bar extra; the system Apple menu stays out of dumps.
var windows = children(app, "AXWindows")
if windows.isEmpty {
    for key in ["AXFocusedWindow", "AXMainWindow"] {
        if let window = value(app, key), CFGetTypeID(window) == AXUIElementGetTypeID() {
            windows.append(window as! AXUIElement)
            break
        }
    }
}
let roots = windows + [value(app, "AXExtrasMenuBar")].compactMap { $0.map { $0 as! AXUIElement } }
let nodes = roots.flatMap { descend($0) }
let attrs = ["AXIdentifier", "AXTitle", "AXDescription", "AXValue"]
if args[1] == "dump" {
    for el in nodes {
        let role = label(el, "AXRole")
        let fields = (role == "AXTextField" || role == "AXStaticText" || role == "AXTextArea")
            ? Array(attrs.prefix(3)) + (label(el, "AXSubrole").contains("Secure") ? [] : ["AXValue"]) : Array(attrs.prefix(3))
        let entries = fields.map { label(el, $0).replacingOccurrences(of: "\n", with: " ") }.filter { !$0.isEmpty }
        var state: [String] = []
        if role == "AXButton", (value(el, "AXEnabled") as? Bool) == false { state.append("disabled") }
        if role == "AXTextField" || role == "AXTextArea" {
            state.append("chars=\(value(el, "AXNumberOfCharacters") as? Int ?? -1)")
            if (value(el, "AXFocused") as? Bool) == true { state.append("focused") }
        }
        if !entries.isEmpty { print(([role] + entries + state).joined(separator: "\t")) }
    }
    exit(0)
}
// Captures only this test app's windows. Never prompts: without permission it just exits 5.
if args[1] == "windows" {
    guard CGPreflightScreenCaptureAccess() else { exit(5) }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where w["kCGWindowOwnerPID"] as? Int32 == pid && (w["kCGWindowLayer"] as? Int) ?? 99 < 25 {
        print(w["kCGWindowNumber"] as? Int ?? 0)
    }
    exit(0)
}
// Closes a menu left open by AXPress; an open menu pauses the app's sync timer.
if args[1] == "esc" {
    for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)!.postToPid(pid) }
    exit(0)
}
guard args.count >= 3 else { exit(3) }
// Plain key codes to this process only, for menus whose items AX does not expose.
if args[1] == "press" {
    for code in args[2].split(separator: ",").compactMap({ UInt16($0) }) {
        for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!.postToPid(pid) }
        usleep(400_000)
    }
    exit(0)
}
if args[1] == "key", let key = UInt16(args[2]) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)!
        e.flags = .maskCommand
        e.postToPid(pid)
    }
    exit(0)
}
let text = args[2]
// Exact label first; otherwise a prefix, because list rows carry the whole card as their label.
let exact = nodes.filter { el in attrs.contains { label(el, $0) == text } }
let candidates = exact.isEmpty ? nodes.filter { el in attrs.contains { label(el, $0).hasPrefix(text) } } : exact
// Goes through the field editor, so SwiftUI bindings update without the app taking user focus.
// Setting AXValue alone only repaints the field and leaves the binding empty.
// SecureField ignores AXSelectedText; send one key event per character, to this process only.
if args[1] == "type" {
    let input = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)!
    for el in candidates {
        guard AXUIElementSetAttributeValue(el, "AXFocused" as CFString, kCFBooleanTrue) == .success else { continue }
        usleep(250_000)
        for unit in input.utf16 {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)!
                var one = unit
                event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &one)
                event.postToPid(pid)
                usleep(8_000)
            }
        }
        exit(0)
    }
    exit(4)
}
if args[1] == "insert" {
    let input = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)!
    for el in candidates {
        guard AXUIElementSetAttributeValue(el, "AXFocused" as CFString, kCFBooleanTrue) == .success else { continue }
        usleep(250_000)
        var all = CFRange(location: 0, length: (label(el, "AXValue") as NSString).length)
        if label(el, "AXSubrole").contains("Secure") { all = CFRange(location: 0, length: 0) }
        let range = AXValueCreate(.cfRange, &all)!
        _ = AXUIElementSetAttributeValue(el, "AXSelectedTextRange" as CFString, range)
        if AXUIElementSetAttributeValue(el, "AXSelectedText" as CFString, input as CFString) == .success { exit(0) }
    }
    exit(4)
}
// "menu" presses only menu items, so a same-named button in the window is not picked up.
if args[1] == "click" || args[1] == "menu" {
    for el in candidates where args[1] == "click" || label(el, "AXRole") == "AXMenuItem" {
        if AXUIElementPerformAction(el, "AXPress" as CFString) == .success { exit(0) }
    }
}
exit(4)
