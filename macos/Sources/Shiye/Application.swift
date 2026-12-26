import AppKit
import Combine
import SwiftUI
import UserNotifications

@main
struct ShiyeApplication {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppController()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class QuickPanel: NSPanel {
    var cancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { cancel?() }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let store: Store
    let voice: VoiceCapture
    let captureDraft = CaptureDraft()
    let shortcut = GlobalShortcut()
    let environment = ProcessInfo.processInfo.environment
    var mainWindow: NSWindow?
    var panel: QuickPanel?
    var capturePanelTopLeft: NSPoint?
    var statusItem: NSStatusItem?
    private var dueDot: DueDotView?
    private var libraryChanges: AnyCancellable?
    var syncTimer: Timer?
    var captureWasExternal = false
    private weak var hiddenTitlebar: NSWindow?
    private var suppressTitlebar = false

    override init() {
        let env = ProcessInfo.processInfo.environment
        let provided = env["SHIYE_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let defaultDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shiye", isDirectory: true)
        let fixture = provided != nil && env["SHIYE_FIXTURES"] == "1"
        store = Store(directory: provided ?? defaultDirectory, fixture: fixture, isolated: provided != nil)
        voice = VoiceCapture(store: store)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = store.library.settings.resolvedThemeMode.nsAppearance
        installMenu()
        installStatusItem()
        shortcut.pressed = { [weak self] in self?.toggleCapture() }
        let settings = store.library.settings
        if !store.isolated || environment["SHIYE_TEST_HOTKEY"] == "1" || store.fixture {
            let registered = shortcut.configure(code: settings.hotKeyCode, modifiers: settings.hotKeyModifiers,
                                                enabled: settings.hotKeyEnabled)
            store.hotKeyReady = registered && settings.hotKeyEnabled
            store.hotKeyStatus = registered ? (settings.hotKeyEnabled ? "全局快捷键可用。" : "全局快捷键已关闭。")
                : "此组合无法注册。可在同步与设置中改键。"
        }
        if !store.isolated {
            let center = UNUserNotificationCenter.current()
            center.delegate = store.notifications
            store.notifications.delivered = { [weak self] key in
                Task { await self?.store.reportDelivered(key) }
            }
        }
        showMain()
        applyTestBoard()
        runCaptureSmokeTest()
        runNativePairSmokeTest()
        runLocalAcceptance()
        syncTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.store.tick()
                self.updateStatusItem()
                await self.store.sync(automatic: true)
                await self.store.reloadReviewIfStale(minimumGap: 600)
            }
        }
        Task {
            await store.sync(automatic: true)
            await store.refreshNotifications()
            if store.route == .inbox, store.api != nil {
                await store.loadReview()
                showDailyReview()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMain()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        store.tick()
        updateStatusItem()
        Task {
            await store.sync(automatic: true)
            await store.refreshNotifications()
            await store.reloadReviewIfStale(minimumGap: 60)
        }
    }

    @objc func showMain() {
        if mainWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 780),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "拾页"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            // 空的 unified 工具栏让系统把红绿灯在 52pt 头部内垂直居中。
            window.titlebarSeparatorStyle = .none
            window.toolbarStyle = .unified
            window.toolbar = NSToolbar()
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 960, height: 560)
            window.backgroundColor = Palette.nsPaper
            window.delegate = self
            let main = NSHostingController(rootView: MainView(store: store, draft: captureDraft, voice: voice, capture: { [weak self] in
                self?.toggleComposer()
            }, tryPanel: { [weak self] in
                self?.showCapturePanel()
            }, saveShortcut: { [weak self] code, modifiers, enabled in
                self?.applyShortcut(code, modifiers, enabled)
            }))
            // 尺寸由窗口决定：避免工具栏安全区被叠加进最小高度。
            main.sizingOptions = []
            window.contentViewController = main
            window.setContentSize(NSSize(width: 1280, height: 780))
            window.center()
            mainWindow = window
        }
        if panel?.isVisible == true { hideCapture() }
        // 隔离测试可在后台打开窗口，不抢用户正在用的应用。
        if store.isolated && environment["SHIYE_BACKGROUND"] == "1" {
            mainWindow?.orderBack(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            mainWindow?.makeKeyAndOrderFront(nil)
        }
        showDailyReview()
    }

    private func showDailyReview() {
        guard !store.fixture, store.route == .inbox, mainWindow?.isVisible == true,
              store.library.settings.showReview,
              !Calendar.current.isDateInToday(store.library.settings.reviewOpenedAt ?? .distantPast) else { return }
        guard store.reviewCount > 0 else { return }
        store.navigate(.review)
        store.updateSettings { $0.reviewOpenedAt = Date() }
    }

    /// 快捷键、菜单与菜单栏图标：拾页在前台时用主窗口右栏，否则弹出浮窗。
    @objc func toggleCapture() {
        if panel?.isVisible == true { hideCapture(); return }
        if NSApp.isActive, let window = mainWindow, window.isVisible, !window.isMiniaturized {
            window.makeKeyAndOrderFront(nil)
            toggleComposer()
            return
        }
        showCapturePanel()
    }

    func toggleComposer() {
        if store.composing && !store.showSeekOverlay && !store.showSettingsOverlay {
            store.endComposing()
        } else {
            if panel?.isVisible == true { hideCapture() }
            store.compose()
        }
    }

    func showCapturePanel() {
        if panel == nil {
            let panel = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 220),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isMovable = true
            panel.isMovableByWindowBackground = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.isFloatingPanel = true
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.delegate = self
            panel.cancel = { [weak self] in self?.hideCapture() }
            self.panel = panel
        }
        captureWasExternal = !NSApp.isActive
        let view = CaptureView(store: store, voice: voice, draft: captureDraft, close: { [weak self] in self?.hideCapture() },
                               showInbox: { [weak self] in self?.showMain() })
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line.opacity(0.9), lineWidth: 1))
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = .preferredContentSize
        panel?.contentViewController = hosting
        let size = hosting.view.fittingSize
        if let savedTopLeft = capturePanelTopLeft,
           let targetScreen = NSScreen.screens.first(where: { $0.visibleFrame.contains(NSPoint(x: savedTopLeft.x + 20, y: savedTopLeft.y - 20)) }) {
            let vf = targetScreen.visibleFrame
            let x = min(max(savedTopLeft.x, vf.minX + 8), vf.maxX - size.width - 8)
            let y = min(max(savedTopLeft.y - size.height, vf.minY + 8), vf.maxY - size.height - 8)
            panel?.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        } else {
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            if let frame = screen?.visibleFrame {
                panel?.setFrame(NSRect(x: frame.maxX - size.width - 24, y: frame.maxY - size.height - 18,
                                       width: size.width, height: size.height), display: true)
            }
        }
        panel?.makeKeyAndOrderFront(nil)
    }

    // 全屏时让系统自动隐藏标题栏与工具栏（连同红绿灯），否则用户设置为常显菜单栏时会盖住头部。
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        window === mainWindow ? [.fullScreen, .autoHideDock, .autoHideMenuBar, .autoHideToolbar] : proposed
    }

    // 菜单栏在全屏里常显时，系统会忽略自动隐藏，标题栏子窗口常驻并盖住头部，只能自行隐藏。
    // 此时退出全屏仍可用菜单栏「窗口」里的全屏项；菜单栏自动隐藏时交给系统处理。
    func windowDidEnterFullScreen(_ notification: Notification) {
        // 过渡动画刚结束时 AppKit 还会改写透明度，稍后再开始。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, mainWindow?.styleMask.contains(.fullScreen) == true else { return }
            suppressTitlebar = true
            hideFullScreenTitlebar()
        }
    }

    // 切走再切回等时机系统会重新显示标题栏，随窗口更新校正。
    func windowDidUpdate(_ notification: Notification) {
        if suppressTitlebar && notification.object as? NSWindow === mainWindow { hideFullScreenTitlebar() }
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        suppressTitlebar = false
        hiddenTitlebar?.alphaValue = 1
        hiddenTitlebar?.ignoresMouseEvents = false
        hiddenTitlebar = nil
    }

    private func hideFullScreenTitlebar() {
        guard !NSApp.currentSystemPresentationOptions.contains(.autoHideMenuBar),
              let window = mainWindow, let bar = window.standardWindowButton(.closeButton)?.window, bar !== window,
              bar.alphaValue != 0 || !bar.ignoresMouseEvents else { return }
        bar.alphaValue = 0
        bar.ignoresMouseEvents = true
        hiddenTitlebar = bar
    }

    // 书写页里录音时关掉主窗口：视图仍在，需要在这里结束录音。
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === mainWindow, panel?.isVisible != true, voice.recording {
            voice.finishRecording()
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard let moved = notification.object as? QuickPanel, moved === panel, moved.isVisible else { return }
        capturePanelTopLeft = NSPoint(x: moved.frame.minX, y: moved.frame.maxY)
    }

    func hideCapture() {
        panel?.orderOut(nil)
        if voice.recording { voice.finishRecording() }
        if !captureWasExternal && mainWindow?.isVisible == true { mainWindow?.makeKey() }
    }

    func applyShortcut(_ code: UInt32, _ modifiers: UInt32, _ enabled: Bool) {
        guard shortcut.configure(code: code, modifiers: modifiers, enabled: enabled) else {
            store.hotKeyStatus = "此组合无法注册，可能已被占用。原快捷键已保留。"
            return
        }
        store.updateSettings {
            $0.hotKeyCode = code
            $0.hotKeyModifiers = modifiers
            $0.hotKeyEnabled = enabled
        }
        store.hotKeyReady = enabled
        store.hotKeyStatus = enabled ? "全局快捷键已更新。" : "全局快捷键已关闭。"
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let url = Bundle.main.url(forResource: "Menu-Mark", withExtension: "svg"),
               let mark = NSImage(contentsOf: url) {
                mark.size = NSSize(width: 17, height: 17)
                mark.isTemplate = true
                button.image = mark
            } else {
                button.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: "拾页")
            }
            button.target = self
            button.action = #selector(toggleCapture)
            button.toolTip = "拾页 · 随手记"
            button.setAccessibilityLabel("拾页随手记")
            button.addCursorRect(button.bounds, cursor: .pointingHand)
            let dot = DueDotView(frame: NSRect(x: button.bounds.midX + 3, y: 0, width: 8, height: 8))
            dot.frame.origin.y = button.isFlipped ? button.bounds.midY - 10 : button.bounds.midY + 2
            dot.autoresizingMask = [.minXMargin, .maxXMargin]
            button.addSubview(dot)
            dueDot = dot
        }
        statusItem = item
        updateStatusItem()
        // $library 在赋值前发出，排到下一轮再读
        libraryChanges = store.$library.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatusItem() }
        }
    }

    private func updateStatusItem() {
        let count = store.dueTaskCount()
        dueDot?.isHidden = count == 0
        let due = "\(count) 件待办到期"
        statusItem?.button?.toolTip = count == 0 ? "拾页 · 随手记" : due
        statusItem?.button?.setAccessibilityLabel(count == 0 ? "拾页随手记" : "拾页，" + due)
    }

    /// 菜单「记录」作用的对象：主窗口正在显示的那一条。
    private var menuRecord: Entry? {
        guard let window = mainWindow, window.isKeyWindow, window.attachedSheet == nil, !store.composing,
              store.route != .review, !store.showSeekOverlay, !store.showSettingsOverlay else { return nil }
        return store.current
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copyRecordContent):
            return menuRecord != nil
        case #selector(archiveRecord):
            item.title = menuRecord?.archived == true ? "移回收件箱" : "归档"
            return menuRecord != nil
        case #selector(toggleRecordRead):
            item.title = menuRecord?.read == false ? "标为已读" : "标为未读"
            return menuRecord?.canToggleRead == true
        default: return true
        }
    }

    @objc func copyRecordContent() {
        guard let entry = menuRecord else { return }
        store.copyContent(entry)
    }

    @objc func archiveRecord() {
        guard let entry = menuRecord else { return }
        store.archive(entry)
        Task { await store.sync() }
    }

    @objc func toggleRecordRead() {
        guard let entry = menuRecord else { return }
        store.setRead(entry, entry.read == false)
        Task { await store.sync() }
    }

    func installMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "拾页")
        add("关于拾页", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), to: appMenu)
        appMenu.addItem(.separator())
        add("同步与设置…", action: #selector(openSettings), key: ",", to: appMenu, target: self)
        add("隐藏拾页", action: #selector(NSApplication.hide(_:)), key: "h", to: appMenu)
        appMenu.addItem(.separator())
        add("退出拾页", action: #selector(NSApplication.terminate(_:)), key: "q", to: appMenu)
        appItem.submenu = appMenu
        menu.addItem(appItem)

        let fileItem = NSMenuItem()
        let file = NSMenu(title: "文件")
        add("随手记", action: #selector(toggleCapture), key: "n", to: file, target: self)
        add("打开收件箱", action: #selector(openInbox), key: "1", to: file, target: self)
        add("关闭窗口", action: #selector(NSWindow.performClose(_:)), key: "w", to: file)
        fileItem.submenu = file
        menu.addItem(fileItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        for (title, selector, key) in [
            ("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"),
            ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")
        ] { add(title, action: NSSelectorFromString(selector), key: key, to: edit) }
        editItem.submenu = edit
        menu.addItem(editItem)

        let viewItem = NSMenuItem()
        let view = NSMenu(title: "显示")
        add("索问", action: #selector(openSearch), key: "f", to: view, target: self)
        add("今日回顾", action: #selector(openReview), key: "2", to: view, target: self)
        add("已归档记录", action: #selector(openArchive), key: "3", to: view, target: self)
        add("书签", action: #selector(openBookmarks), key: "4", to: view, target: self)
        viewItem.submenu = view
        menu.addItem(viewItem)

        let recordItem = NSMenuItem()
        let record = NSMenu(title: "记录")
        add("复制内容", action: #selector(copyRecordContent), key: "c", to: record, target: self)
        record.items.last?.keyEquivalentModifierMask = [.command, .shift]
        add("归档", action: #selector(archiveRecord), key: "e", to: record, target: self)
        add("标为未读", action: #selector(toggleRecordRead), key: "u", to: record, target: self)
        record.items.last?.keyEquivalentModifierMask = [.command, .shift]
        recordItem.submenu = record
        menu.addItem(recordItem)

        let windowItem = NSMenuItem()
        let windows = NSMenu(title: "窗口")
        add("最小化", action: #selector(NSWindow.performMiniaturize(_:)), key: "m", to: windows)
        add("缩放", action: #selector(NSWindow.performZoom(_:)), to: windows)
        windowItem.submenu = windows
        menu.addItem(windowItem)
        NSApp.windowsMenu = windows
        NSApp.mainMenu = menu
    }

    private func add(_ title: String, action: Selector, key: String = "", to menu: NSMenu, target: AnyObject? = nil) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        menu.addItem(item)
    }

    @objc func openSettings() { showMain(); store.navigate(.settings) }
    @objc func openSearch() { showMain(); store.navigate(.search) }
    @objc func openReview() { showMain(); store.navigate(.review) }
    @objc func openInbox() { showMain(); store.navigate(.inbox) }
    @objc func openArchive() { showMain(); store.navigate(.archive) }
    @objc func openBookmarks() { showMain(); store.navigate(.bookmarks) }

    private func runNativePairSmokeTest() {
        guard store.fixture, let server = environment["SHIYE_NATIVE_PAIR_SERVER"],
              let file = environment["SHIYE_NATIVE_PAIR_CODE_FILE"],
              let code = try? String(contentsOfFile: file, encoding: .utf8),
              let firstLine = code.split(separator: "\n").first else { return }
        Task {
            let original = "签名应用端到端合成收录 " + UUID().wire
            _ = store.capture(original, kind: .note, audioId: nil, thoughtful: false)
            await store.pair(server: server, code: String(firstLine), deviceName: "Mac 签名应用隔离验收")
            for _ in 0..<50 {
                if store.library.settings.lastSync != nil { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            let loaded = Store(directory: store.directory)
            let uploaded = loaded.entries.contains { $0.originalText == original && $0.version > 0 }
            print("Native sync: paired=\(loaded.credentials != nil) serverReceipt=\(loaded.library.settings.lastSync != nil) recordUploaded=\(uploaded)")
            NSApp.terminate(nil)
        }
    }

    private func runCaptureSmokeTest() {
        guard store.fixture, environment["SHIYE_KEYBOARD_SMOKE"] == "1" else { return }
        let note = "原生快捷收录 · 隔离样例"
        let count = store.entries.count
        let registered = store.hotKeyStatus
        captureDraft.text = note
        Task {
            NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<20 {
                if NSApp.isActive { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            showCapturePanel()
            guard let panel else { NSApp.terminate(nil); return }
            for _ in 0..<15 {
                if panel.isKeyWindow { break }
                panel.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36) else { NSApp.terminate(nil); return }
            let wasKey = panel.isKeyWindow
            NSApp.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(350))
            let reopened = Store(directory: store.directory)
            let saved = reopened.entries.contains { $0.originalText == note } && reopened.entries.count == count + 1
            print("Quick capture: panelKey=\(wasKey) saved=\(saved) closed=\(!panel.isVisible) shortcut=\(registered)")
            NSApp.terminate(nil)
        }
    }

    private func applyTestBoard() {
        guard store.fixture, let board = environment["SHIYE_BOARD"] else { return }
        if board == "13", let entry = store.entries.first(where: { $0.kind == .idea }) {
            store.open(entry.id, tab: .discussion)
        }
        if board == "14" { store.navigate(.review) }
        if board == "15" {
            store.navigate(.search)
            store.searchQuery = "夜班交接要核对哪些信息？"
            let cites = LocalSearch.citations(for: "夜班交接", entries: store.entries)
            store.searchHits = cites
            store.searchAnswer = StandingAnswer(text: "先记录，再核对三件事", citations: cites,
                scope: "本次读取 \(cites.count) 个片段。",
                points: ["推论 · 建议先用语音记录异常，再请班长核对发生了什么、谁负责、何时复查。"])
        }
        if board == "16" {
            store.openSettingsOverlay(tab: .sync)
        }
        if board == "17" {
            store.openSettingsOverlay(tab: .general)
        }
        if board == "12" {
            captureDraft.text = "能不能让班长说一段话，自动整理出夜班交接清单？最后再由本人核对。"
            showCapturePanel()
        }
        if let destination = environment["SHIYE_BOARD_OUTPUT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
                self?.captureFrame(board: board, directory: URL(fileURLWithPath: destination, isDirectory: true))
            }
        }
    }

    private func captureFrame(board: String, directory: URL) {
        guard let view = (board == "12" ? panel : mainWindow)?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard let image = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: image)
        if let png = image.representation(using: .png, properties: [:]) {
            try? png.write(to: directory.appendingPathComponent("macos-\(board).png"), options: .atomic)
        }
        if environment["SHIYE_BOARD_EXIT"] == "1" { NSApp.terminate(nil) }
    }
}

/// 菜单栏图标右上角的小橙点。底图仍是模板图，深浅色菜单栏各自着色。
final class DueDotView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        Palette.nsDue.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75)).fill()
    }
}
