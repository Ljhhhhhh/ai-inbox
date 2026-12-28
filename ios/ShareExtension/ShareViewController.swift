import SwiftUI
import UIKit

final class ShareViewController: UIViewController {
    private var session: ShareSession?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        do {
            let session = ShareSession(handoff: try ShareHandoff.configured(),
                                       providers: items.flatMap { $0.attachments ?? [] },
                                       title: items.lazy.compactMap { $0.attributedTitle?.string }.first,
                                       contentText: items.lazy.compactMap { $0.attributedContentText?.string }.first)
            self.session = session
            show(SharePanel(session: session,
                            finish: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) },
                            cancel: { [weak self] in self?.cancel() }))
        } catch {
            show(UnavailablePanel(message: error.localizedDescription, close: { [weak self] in self?.cancel() }))
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 下拉关掉面板等于取消：零写入，暂存清掉。已经收下的不受影响。
        session?.cancel()
    }

    private func cancel() {
        session?.cancel()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func show(_ panel: some View) {
        let host = UIHostingController(rootView: panel)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct UnavailablePanel: View {
    let message: String
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            SurfSky()
            VStack(alignment: .leading, spacing: 12) {
                Text("收进浮标").tideFont(20, .semibold).foregroundStyle(Tide.ink)
                Text(message).tideFont(15).foregroundStyle(Tide.rust)
                TidePill(title: "关闭", primary: false, minHeight: 50, fullWidth: true, action: close)
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { Tide.raised.ignoresSafeArea(edges: .bottom) }
        }
    }
}
