import AVFoundation
import SwiftUI
import UIKit

/// 连上自己的服务器：扫码或手填 → 核对地址 → 决定要不要发送记录。配对确认前不上传任何东西。
struct ConnectPage: View {
    let model: SyncModel
    let done: () -> Void

    @State private var manual = false
    @State private var address = ""
    @State private var code = ""
    @State private var preview: PairingPreview?
    @State private var checking = false
    /// 连上以后转到授权这一步。
    @State private var connected = false
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var cameraBroken = false
    @State private var lastScanned = ""
    /// 刚刚说过「不是这台」的码，还对着它时不再弹出来。
    @State private var declined = ""
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if connected {
                    consent
                } else if let preview {
                    PairingConfirmView(model: model, preview: preview, cancel: cancelPreview) {
                        code = ""
                        self.preview = nil
                        connected = true
                    }
                } else if manual || !QRScanner.packaged {
                    manualForm
                } else {
                    scanner
                }
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("连接服务器")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.problem = nil }
        .onDisappear { model.cancelPreview() }
        // 从系统设置返回后重新读一次权限。
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { camera = AVCaptureDevice.authorizationStatus(for: .video) }
        }
    }

    private func cancelPreview() {
        model.cancelPreview()
        preview = nil
        declined = lastScanned
    }

    private func problemText(_ text: String) -> some View {
        Text(text).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
            .accessibilityAddTraits(.updatesFrequently)
    }

    // MARK: 扫码

    @ViewBuilder private var scanner: some View {
        if camera == .authorized && !cameraBroken {
            QRScanner(found: scanned, failed: { cameraBroken = true })
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Tide.teal, lineWidth: 3))
                .accessibilityLabel("相机取景框，对准二维码")
            Text("对准 Mac 上的二维码").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
            Text("在 Mac 上打开「设置 → 添加手机」。画面只用来认二维码，不保存，也不上传。")
                .tideFont(13.5).foregroundStyle(Tide.sub)
            if checking { ProgressView("正在核对服务器") }
        } else {
            let denied = camera == .denied || camera == .restricted
            TideState(glyph: .link,
                      title: cameraBroken ? "相机打不开" : denied ? "没有相机权限" : "扫码需要相机权限",
                      detail: "在 Mac 上打开「设置 → 添加手机」。画面只用来认二维码，不保存，也不上传。")
            if !cameraBroken {
                if denied {
                    TidePill(title: "去系统设置打开", fullWidth: true) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } else {
                    TidePill(title: "打开相机", fullWidth: true) {
                        Task {
                            _ = await AVCaptureDevice.requestAccess(for: .video)
                            camera = AVCaptureDevice.authorizationStatus(for: .video)
                        }
                    }
                }
            }
        }
        if let problem = model.problem { problemText(problem) }
        TidePill(title: "手动填地址和配对码", primary: false, fullWidth: true) {
            model.cancelPreview()
            manual = true
        }
        .accessibilityIdentifier("connect.manual")
    }

    private func scanned(_ text: String) {
        guard !checking, preview == nil, text != declined else { return }
        lastScanned = text
        checking = true
        Task {
            preview = await model.preview(scanned: text)
            checking = false
        }
    }

    // MARK: 手填

    @ViewBuilder private var manualForm: some View {
        field("服务器地址") {
            TextField("https://example.com", text: $address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("connect.address")
        }
        field("配对码") {
            SecureField("配对码", text: $code)
                // 一次性码：不让系统在进确认页时弹「保存密码？」。
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("connect.code")
        }
        Text("在 Mac 的「设置 → 添加手机」里拿配对码，或在服务器上运行 shiye pair-code。")
            .tideFont(13.5).foregroundStyle(Tide.sub)
        if let problem = model.problem { problemText(problem) }
        TidePill(title: checking ? "正在核对…" : "下一步", enabled: ready, fullWidth: true) {
            checking = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            Task {
                // 输入框还带着配对码就离开这一页，系统会弹「保存密码？」挡住确认页；先清空、让界面走一帧。失败时保留输入。
                if let next = await model.preview(address: address, code: code) {
                    code = ""
                    await Task.yield()
                    preview = next
                }
                checking = false
            }
        }
        .accessibilityIdentifier("connect.next")
        if QRScanner.packaged {
            TidePill(title: "改用扫码", primary: false, fullWidth: true) {
                model.cancelPreview()
                manual = false
            }
        }
    }

    private var ready: Bool {
        !checking && !address.trimmingCharacters(in: .whitespaces).isEmpty && !code.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func field(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).tideFont(12.5).foregroundStyle(Tide.sub)
            content()
                .tideFont(16.5)
                .foregroundStyle(Tide.ink)
                .tint(Tide.teal)
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Tide.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    // MARK: 授权

    @ViewBuilder private var consent: some View {
        let waiting = model.status.map(SyncText.waitingCount) ?? 0
        Text("连上了。要把记录发到这台服务器吗？").tideFont(20, .semibold).foregroundStyle(Tide.ink)
            .accessibilityAddTraits(.isHeader)
        ConsentFacts(waiting: waiting)
        if let problem = model.problem { problemText(problem) }
        TidePill(title: model.work == nil ? "允许发送" : "正在处理…", enabled: model.work == nil, fullWidth: true) {
            Task { if await model.authorize(.allowStorageOnly) { done() } }
        }
        .accessibilityIdentifier("connect.allow")
        TidePill(title: "先不发", primary: false, enabled: model.work == nil, fullWidth: true) {
            Task { if await model.authorize(.declined) { done() } }
        }
        .accessibilityIdentifier("connect.decline")
    }
}

/// 授权前要讲清的几句，设置页复用。
struct ConsentFacts: View {
    let waiting: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if waiting > 0 { Text("这台手机有 \(waiting) 页待传，以后记的也会发过去。").tideFont(15).foregroundStyle(Tide.body) }
            Text("发过去只为在你的设备之间同步。服务器能保证「只存着、不分析」时才会发。")
                .tideFont(15).foregroundStyle(Tide.body)
            Text("可以随时在设置里停止发送。已经发过去的不会因此删掉。").tideFont(13.5).foregroundStyle(Tide.sub)
        }
    }
}

/// 核对要连的服务器，并明确选本机提不提醒。
private struct PairingConfirmView: View {
    let model: SyncModel
    let preview: PairingPreview
    let cancel: () -> Void
    let connected: () -> Void

    @State private var deviceName = UIDevice.current.name
    @State private var reminders: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("连到这台服务器？").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
            Text(SyncText.shownAddress(preview.address)).tideFont(16.5, .semibold).foregroundStyle(Tide.teal)
                .textSelection(.enabled)
            if preview.address.scheme?.lowercased() == "http" {
                Text("这个地址没有加密，只在信得过的网络里用。").tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
            }
            Text("资料库标识 \(preview.serverID.uuidString.prefix(8))").tideFont(13).foregroundStyle(Tide.sub)
            if preview.waitingCount > 0 {
                Text("这台手机有 \(preview.waitingCount) 页待传。下一步由你决定要不要发。").tideFont(15).foregroundStyle(Tide.body)
            }
            Text("只连自己的服务器。").tideFont(15).foregroundStyle(Tide.body)

            VStack(alignment: .leading, spacing: 6) {
                Text("这台手机叫什么").tideFont(12.5).foregroundStyle(Tide.sub)
                TextField("iPhone", text: $deviceName)
                    .tideFont(16.5)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 52)
                    .background(Tide.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            Text("同步来的提醒，这台手机要响吗？").tideFont(14, .semibold).foregroundStyle(Tide.ink)
            TideChips(options: [Bool?.some(true), .some(false)], selected: reminders,
                      label: { $0 == true ? "要响" : "不响" }) { reminders = $0 }
            if let problem = model.problem {
                Text(problem).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
            }
            TidePill(title: model.work == .pairing ? "正在连…" : "连上",
                     enabled: reminders != nil && model.work == nil, fullWidth: true) {
                guard let reminders else { return }
                Task {
                    if await model.confirm(preview, deviceName: deviceName, enableReminders: reminders) { connected() }
                }
            }
            .accessibilityIdentifier("connect.confirm")
            TidePill(title: "不是这台", primary: false, enabled: model.work == nil, fullWidth: true, action: cancel)
        }
    }
}
