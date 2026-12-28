import AppKit
import SwiftUI
import XCTest
@testable import Shiye

/// 随手记的按键归属和录音状态。窗口只建不上屏。
final class CaptureTests: XCTestCase {
    private final class Calls {
        var submitted = 0
        var cancelled = 0
        var receipt = false
    }

    @MainActor
    private func editor(_ calls: Calls, page: Bool = false) throws -> (CaptureEditorBridge.BridgeView, NSTextView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        let bridge = CaptureEditorBridge.BridgeView(frame: scroll.frame)
        bridge.handlers = CaptureEditorBridge(onSubmit: { calls.submitted += 1 }, onPasteImage: { _ in false },
                                              onCancel: { calls.cancelled += 1 },
                                              onActivity: { defer { calls.receipt = false }; return calls.receipt }, page: page)
        window.contentView?.addSubview(scroll)
        window.contentView?.addSubview(bridge)
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertFalse(window.isVisible)
        return (bridge, text, window)
    }

    @MainActor
    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        let characters = code == 53 ? "\u{1b}" : code == 36 ? "\r" : "a"
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, characters: characters,
                                              charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// 组字中的回车、Esc 归输入法：不收下，也不收起。
    @MainActor
    func testReturnAndEscapeBelongToTheInputMethodWhileComposing() throws {
        for page in [false, true] {
            let calls = Calls()
            let (bridge, text, window) = try editor(calls, page: page)
            text.setMarkedText("shou", selectedRange: NSRange(location: 4, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(text.hasMarkedText())
            for code: UInt16 in [36, 53] {
                XCTAssertNotNil(bridge.handle(try key(code, in: window)))
            }
            XCTAssertNotNil(bridge.handle(try key(36, .command, in: window)))
            XCTAssertEqual(calls.submitted, 0)
            XCTAssertEqual(calls.cancelled, 0)

            text.unmarkText()
            XCTAssertNil(bridge.handle(try key(36, in: window)))
            XCTAssertNil(bridge.handle(try key(36, .command, in: window)))
            XCTAssertNotNil(bridge.handle(try key(36, .shift, in: window)))
            XCTAssertNil(bridge.handle(try key(53, in: window)))
            XCTAssertEqual(calls.submitted, 2)
            XCTAssertEqual(calls.cancelled, 1)
        }
    }

    /// 回执还挂着时：打字留给下一条，回车只是回到空白框，Esc 才收起。
    @MainActor
    func testKeysDuringTheReceiptKeepThePanelForTheNextRecord() throws {
        let calls = Calls()
        let (bridge, _, window) = try editor(calls)
        calls.receipt = true
        XCTAssertNotNil(bridge.handle(try key(0, in: window)))
        calls.receipt = true
        XCTAssertNil(bridge.handle(try key(36, in: window)))
        XCTAssertEqual(calls.submitted, 0)
        XCTAssertEqual(calls.cancelled, 0)
        calls.receipt = true
        XCTAssertNil(bridge.handle(try key(53, in: window)))
        XCTAssertEqual(calls.cancelled, 1)
    }

    /// 转写状态的提示随录音一起清掉，录音文件只在明确拿掉时删除。
    @MainActor
    func testClearingKeepsTheFileUnlessAskedToRemove() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory, isolated: true)
        let voice = VoiceCapture(store: store)
        let id = UUID()
        try FileManager.default.createDirectory(at: store.audioURL(id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: store.audioURL(id))
        voice.audioId = id
        voice.issue = .notHeard(title: "这次没听清，录音留着", detail: nil)
        voice.finishRecording()
        XCTAssertEqual(voice.audioId, id)
        voice.clear(removeRecording: false)
        XCTAssertNil(voice.issue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(id).path))
        // 重启后没收下的录音还认得回来
        XCTAssertEqual(VoiceCapture(store: store).audioId, id)
        XCTAssertEqual(VoiceMeter.level(decibels: -160), 0)
        XCTAssertEqual(VoiceMeter.level(decibels: -25), 0.5)
        XCTAssertEqual(VoiceMeter.level(decibels: 3), 1)
    }

    @MainActor
    func testUnsentDraftAutosavesAndRestoresTextAndAttachments() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = AccountSession(rootDirectory: directory, detailDrafts: DetailDrafts())
        let text = " 换行前\n繁體中文與表情 🛟 "
        session.captureDraft.updateText(text)
        session.captureDraft.chosenKind = .task
        session.captureDraft.reminder = .manual(Date(timeIntervalSince1970: 1_900_000_000))
        let attached = try MediaImport.saveBlob(data: Data([1, 2, 3]), kind: "file", filename: "样例.txt",
                                               mimeType: "text/plain", into: session.store)
        session.captureDraft.attachments = [attached]
        let expected = session.captureDraft.snapshot()

        let file = SpaceDrafts.fileURL(in: directory)
        for _ in 0..<30 where !FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let reopened = AccountSession(rootDirectory: directory, detailDrafts: DetailDrafts())
        XCTAssertEqual(reopened.captureDraft.snapshot(), expected)
        XCTAssertTrue(reopened.store.entries.isEmpty)
        XCTAssertEqual(try Data(contentsOf: reopened.store.attachmentURL(attached.id)), Data([1, 2, 3]))
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
    }

    @MainActor
    func testDroppedFileIsRestoredAsAnUnsentAttachment() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = AccountSession(rootDirectory: directory, detailDrafts: DetailDrafts())
        let source = directory.appendingPathComponent("拖入的样例.txt")
        let contents = Data("这是隔离的拖放样例。".utf8)
        try contents.write(to: source)
        let added = expectation(description: "收到拖放文件")
        XCTAssertTrue(MediaImport.handleDrop(providers: [NSItemProvider(object: source as NSURL)],
                                             into: session.store, maxRemaining: 1) { attachments in
            session.captureDraft.attachments = attachments
            added.fulfill()
        })
        await fulfillment(of: [added], timeout: 3)
        try session.persistDrafts()
        let reopened = AccountSession(rootDirectory: directory, detailDrafts: DetailDrafts())
        let file = try XCTUnwrap(reopened.captureDraft.attachments.first)
        XCTAssertEqual(file.filename, source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: reopened.store.attachmentURL(file.id)), contents)
        XCTAssertTrue(reopened.store.entries.isEmpty)
    }

    @MainActor
    func testPreviouslySavedLinkKeepsNewAttachmentsInANote() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory, isolated: true)
        let link = "https://example.com/attachment"
        XCTAssertTrue(store.capture(link, kind: .article, audioId: nil, thoughtful: false))
        let file = try MediaImport.saveBlob(data: Data([1]), kind: "file", filename: "样例.txt",
                                           mimeType: "text/plain", into: store)
        XCTAssertTrue(store.capture(link, kind: .article, audioId: nil, attachments: [file], thoughtful: false))
        XCTAssertEqual(store.entries.filter { $0.kind == .note }.first?.attachments, [file])
        XCTAssertEqual(store.entries.filter { $0.kind == .article }.count, 1)
        XCTAssertEqual(store.captureCount, 2)
    }

    @MainActor
    func testDraftSaveFailurePreservesInputAndOldDiskCopyUntilRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = AccountSession(rootDirectory: directory, detailDrafts: DetailDrafts())
        session.captureDraft.updateText("先写一行")
        try session.persistDrafts()
        session.captureDraft.updateText("先写一行\n续写第二行")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        XCTAssertThrowsError(try session.persistDrafts())
        XCTAssertTrue(session.captureDraft.persistenceFailed)
        XCTAssertEqual(SpaceDrafts.read(in: directory).capture.text, "先写一行")
        do {
            try await session.switchTo(.account(UUID().wire))
            XCTFail("写不进旧账号草稿时不能切走")
        } catch {
            XCTAssertEqual(session.activeSpace, .default)
            XCTAssertTrue(session.store.isActiveSpace)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try session.persistDrafts()
        XCTAssertFalse(session.captureDraft.persistenceFailed)
        XCTAssertEqual(SpaceDrafts.read(in: directory).capture.text, session.captureDraft.text)
    }

    @MainActor
    func testSwitchingAndDeletingSpacesDoesNotLeakOrRecreateDrafts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = AccountSession(rootDirectory: directory, detailDrafts: DetailDrafts())
        let account = AccountSpaceID.account(UUID().wire)
        session.captureDraft.updateText("默认空间的草稿")
        try await session.switchTo(account)
        XCTAssertTrue(session.captureDraft.text.isEmpty)
        session.captureDraft.updateText("账号里的草稿")
        try await session.switchTo(.default)
        XCTAssertEqual(session.captureDraft.text, "默认空间的草稿")
        try await session.switchTo(account)
        XCTAssertEqual(session.captureDraft.text, "账号里的草稿")
        let oldEditor = session.captureDraft
        oldEditor.updateText("还没来得及自动保存")
        try await session.deleteSpace(account, confirmPendingUploads: true)
        oldEditor.updateText("关闭前排队的回调")
        oldEditor.flush?()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(session.captureDraft.text, "默认空间的草稿")
        XCTAssertFalse(FileManager.default.fileExists(atPath: account.directory(under: directory).path))
    }

    @MainActor
    func testLeavingBeforeMicrophoneAuthorizationSettlesDiscardsTheCallback() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = AccountSession(rootDirectory: directory, detailDrafts: DetailDrafts())
        let oldVoice = session.voice
        var reply: CheckedContinuation<Bool, Never>?
        let task = Task { await oldVoice.start { await withCheckedContinuation { reply = $0 } } }
        for _ in 0..<30 where reply == nil { try await Task.sleep(for: .milliseconds(10)) }
        let callback = try XCTUnwrap(reply)
        do {
            var switched = false
            defer { callback.resume(returning: switched) }
            try await session.switchTo(.account(UUID().wire))
            switched = true
        }
        await task.value
        XCTAssertNil(oldVoice.audioId)
        XCTAssertFalse(oldVoice.recording)
        XCTAssertNil(oldVoice.status)
        XCTAssertNil(session.voice.audioId)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Audio").path).isEmpty)
    }

    /// 浮窗里按回车：先写进本机，回执停 1.4 秒后才关；写不进去时字还在、不关。
    @MainActor
    func testPanelClosesOnlyAfterTheLocalSave() async throws {
        for writable in [true, false] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            addTeardownBlock {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
                try? FileManager.default.removeItem(at: directory)
            }
            let session = AccountSession(rootDirectory: directory, detailDrafts: DetailDrafts())
            let store = session.store
            let draft = session.captureDraft
            draft.updateText("浮窗里记一句")
            try session.persistDrafts()
            var closed = 0
            let view = CaptureView(store: store, voice: VoiceCapture(store: store), draft: draft, animated: false,
                                   close: { closed += 1 }, showInbox: {})
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view)
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            func find(_ view: NSView) -> CaptureEditorBridge.BridgeView? {
                view as? CaptureEditorBridge.BridgeView ?? view.subviews.lazy.compactMap(find).first
            }
            let bridge = try XCTUnwrap(find(try XCTUnwrap(window.contentView)))
            if !writable { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path) }
            XCTAssertNil(bridge.handle(try key(36, in: window)))
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(store.entries.count, writable ? 1 : 0)
            XCTAssertEqual(draft.text, writable ? "" : "浮窗里记一句")
            XCTAssertEqual(SpaceDrafts.read(in: directory).capture.text, draft.text)
            XCTAssertEqual(closed, 0)
            try await Task.sleep(for: .milliseconds(2000))
            XCTAssertEqual(closed, writable ? 1 : 0)
            if !writable {
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
                XCTAssertNil(bridge.handle(try key(36, in: window)))
                XCTAssertEqual(store.entries.count, 1)
                XCTAssertTrue(SpaceDrafts.read(in: directory).isEmpty)
            }
            window.contentView = nil
        }
    }
}
