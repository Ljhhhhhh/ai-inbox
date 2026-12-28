import AppKit

/// 改名后「拾页.app」可能还装着：两份同一个标识、同一个资料库，同时开着会一起写。
/// 只在正常启动时查；隔离运行（设了 `SHIYE_DATA_DIR`）用自己的资料库。
enum OtherCopy {
    /// 打开资料库之前要先退掉的进程。
    static func blocking(running: [pid_t], own: pid_t, environment: [String: String]) -> [pid_t] {
        environment["SHIYE_DATA_DIR"] != nil ? [] : running.filter { $0 != own }
    }

    /// 验收包没带隔离目录：多半是自动化工具在它退出后又把它拉起来了，不能让它打开真实资料库。
    static func wouldTouchRealLibrary(bundle: String?, environment: [String: String]) -> Bool {
        bundle == "com.shiye.macos.localtest" && environment["SHIYE_DATA_DIR"] == nil
    }

    /// 返回时只剩自己；用户选「先不打开」则直接退出。从不强制结束别人。
    @MainActor static func waitUntilAlone(environment: [String: String]) {
        guard environment["SHIYE_DATA_DIR"] == nil, let identifier = Bundle.main.bundleIdentifier else { return }
        var stuck = false
        while true {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                .filter { !$0.isTerminated }
            let ids = blocking(running: running.map(\.processIdentifier),
                               own: ProcessInfo.processInfo.processIdentifier, environment: environment)
            let others = running.filter { ids.contains($0.processIdentifier) }
            guard !others.isEmpty else { return }
            guard ask(stuck: stuck) else { exit(0) }
            others.forEach { $0.terminate() }
            // `isTerminated` 靠运行循环更新
            let deadline = Date().addingTimeInterval(5)
            while !others.allSatisfy(\.isTerminated), Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
            }
            stuck = !others.allSatisfy(\.isTerminated)
        }
    }

    @MainActor private static func ask(stuck: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = stuck ? "它还没有退出" : "另一份还开着"
        alert.informativeText = stuck
            ? "先到那一份里看看有没有没处理完的事，再试一次。"
            : "旧版「拾页」或另一个浮标正在用同一份资料。两份不能同时开。"
        alert.addButton(withTitle: stuck ? "再试一次" : "退出它，再打开浮标")
        alert.addButton(withTitle: "先不打开").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
}
