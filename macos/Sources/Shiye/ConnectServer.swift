import AppKit
import SwiftUI

/// 设置里的连接步骤：地址、配对码、完成。会话失效后重新配对也用它。
struct ConnectServerCard: View {
    static let pairCommand = "docker compose exec api shiye pair-code"
    static let guide = URL(string: "https://github.com/Ljhhhhhh/ai-inbox#%E5%BF%AB%E9%80%9F%E5%BC%80%E5%A7%8B")!

    @ObservedObject var session: AccountSession
    @ObservedObject var store: Store
    var onSwitchToEmail: (() -> Void)?
    @State private var server: String
    @State private var code = ""
    @State private var deviceName: String
    @State private var editingName = false
    @State private var copied = false
    @State private var pairingDeviceId = UUID()

    init(session: AccountSession, store: Store, onSwitchToEmail: (() -> Void)? = nil) {
        self.session = session
        self.store = store
        self.onSwitchToEmail = onSwitchToEmail
        _server = State(initialValue: Self.initialServer(store.library.settings))
        _deviceName = State(initialValue: store.fixture ? "验收 Mac" : Self.defaultDeviceName)
    }

    static var defaultDeviceName: String {
        let name = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Mac" : name
    }

    /// 从没连过时留空；连过或试过的地址原样带出。
    static func initialServer(_ settings: Settings) -> String {
        settings.serverId == nil && settings.deviceId == nil && settings.server == Settings.localServer ? "" : settings.server
    }

    private var ready: Bool {
        !busy && ![server, code].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var busy: Bool { store.syncing || session.authenticating }

    private var intro: String {
        if store.authBlocked { return "这台 Mac 的登录已失效。用新的配对码重新连接即可，本机内容都还在。" }
        if store.everPaired { return "已断开服务器。用新的配对码可以重新连接，本机内容都还在。" }
        return "连上后几台设备一起用。不连也能一直在这台 Mac 上用。"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(store.everPaired ? "重新连接服务器" : "连上自己的服务器")
                    .font(.ui(18, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let onSwitchToEmail {
                    ActionButton(title: "邮箱登录", icon: .mail, face: .quiet, height: .small, action: onSwitchToEmail)
                        .disabled(busy)
                        .accessibilityIdentifier("switch-to-email-login")
                }
            }
            if store.authBlocked {
                FailureLabel(intro, size: 13).padding(.top, 2)
            } else {
                Text(intro).font(.ui(13)).foregroundStyle(Palette.sub).padding(.top, 2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            step(1, "服务器地址") {
                SettingsField(prompt: "https://shiye.example.com", text: $server, invalid: failed(1))
                    .disabled(busy)
                    .accessibilityLabel("服务器地址")
                    .accessibilityIdentifier("server-url")
                ActionButton(title: "服务器就在这台 Mac 上", face: .plain, height: .small) { server = Settings.localServer }
                    .disabled(busy)
                    .padding(.leading, -11)
                errorBlock(1)
            }

            step(2, "配对码") {
                Text("在服务器上运行这条命令").font(.ui(12)).foregroundStyle(Palette.sub)
                HStack(spacing: 8) {
                    Text(Self.pairCommand)
                        .font(.system(size: 12, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    if copied { Text("已复制").font(.ui(12)).foregroundStyle(Palette.teal) }
                    IconButton(icon: copied ? .tick : .copy, help: copied ? "命令已复制" : "复制命令", action: copyCommand)
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .padding(.vertical, 2)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                SettingsField(prompt: "例如 ABCD-1234", text: $code, secure: true, invalid: failed(2))
                    .disabled(busy)
                    .onSubmit(connect)
                    .accessibilityLabel("一次性配对码")
                    .accessibilityIdentifier("pairing-code")
                errorBlock(2)
            }

            step(3, "连接", active: ready || busy) {
                if editingName {
                    SettingsField(prompt: "设备名称", text: $deviceName)
                        .disabled(busy)
                        .frame(maxWidth: 240)
                        .accessibilityLabel("设备名称")
                        .accessibilityIdentifier("device-name")
                } else {
                    HStack(spacing: 4) {
                        Text("这台设备会显示为「\(deviceName)」")
                            .font(.ui(12)).foregroundStyle(Palette.sub)
                            .lineLimit(1)
                        ActionButton(title: "改名", face: .plain, height: .small) { editingName = true }
                            .disabled(busy)
                            .accessibilityLabel("修改设备名称")
                    }
                }
                errorBlock(3)
            }

            HStack(spacing: 8) {
                Link(destination: Self.guide) {
                    HStack(spacing: 6) {
                        LineIcon(.ext, size: 16, weight: 2)
                        Text("还没有服务器？看部署说明")
                    }
                    .font(.ui(12.5, .medium))
                    .foregroundStyle(Palette.sub)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .pointer()
                Spacer()
                ActionButton(title: busy ? "正在连接…" : "连接", face: .solid, action: connect)
                    .disabled(!ready)
                    .accessibilityIdentifier("pair-connect")
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(shape.strokeBorder(Palette.stroke, lineWidth: 1))
        .onChange(of: server) { _, _ in pairingDeviceId = UUID() }
        .onChange(of: code) { _, _ in pairingDeviceId = UUID() }
        #if DEBUG
        .onAppear { if !SetBoard.current.pairingCode.isEmpty { code = SetBoard.current.pairingCode } }
        #endif
    }

    private func failed(_ number: Int) -> Bool {
        store.pairingError != nil && store.pairingStep == number
    }

    /// 错误写在对应那一步下面。
    @ViewBuilder
    private func errorBlock(_ number: Int) -> some View {
        if failed(number), let error = store.pairingError {
            let text = Self.errorText(step: number, message: error)
            HStack(alignment: .top, spacing: 10) {
                LineIcon(.warn, size: 18, weight: 2).foregroundStyle(Palette.rust)
                VStack(alignment: .leading, spacing: 1) {
                    Text(text.title).font(.ui(13, .semibold)).foregroundStyle(Palette.rust)
                    Text(text.detail).font(.ui(12)).foregroundStyle(Palette.sub)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pairing-error")
        }
    }

    static func errorText(step: Int, message: String) -> (title: String, detail: String) {
        if step == 2 { return ("配对码不对，或者已经用过了", "在服务器上再运行一次命令，拿个新的") }
        let detail = message.hasPrefix("没有连上。") ? String(message.dropFirst(5)) : message
        return (step == 1 ? "这个地址用不了" : "没有连上", detail)
    }

    private func step<Content: View>(_ number: Int, _ title: String, active: Bool = true,
                                     @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.ui(12.5, .semibold))
                .foregroundStyle(active ? Palette.onFill : Palette.hint)
                .frame(width: 24, height: 24)
                .background(active ? Palette.fill : Palette.field, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.ui(13.5, .semibold)).frame(minHeight: 24)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 12)
    }

    private func copyCommand() {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(Self.pairCommand, forType: .string)
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
    }

    private func connect() {
        guard ready else { return }
        let address = server
        let pairingCode = code
        let deviceId = pairingDeviceId
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            guard !busy, session.store === store else { return }
            store.pairingError = nil
            store.pairingStep = 1
            do {
                _ = try await session.completeLogin(server: address, pairingCode: pairingCode,
                                                    deviceName: name.isEmpty ? Self.defaultDeviceName : name,
                                                    pairingDeviceId: deviceId)
                if session.store === store { await store.sync() }
            } catch {
                guard session.store === store, store.isActiveSpace else { return }
                let detail = SecretRedaction.sanitize(error.localizedDescription, secrets: [pairingCode])
                if (error as? ServerFailure)?.code == "pairing_code_invalid" { store.pairingStep = 2 }
                store.pairingError = "没有连上。\(detail)"
            }
        }
    }
}
