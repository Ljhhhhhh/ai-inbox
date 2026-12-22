import AppKit
import SwiftUI

/// 设置里的连接步骤：地址、配对码、完成。会话失效后重新配对也用它。
struct ConnectServerCard: View {
    static let pairCommand = "docker compose exec api shiye pair-code"
    static let guide = URL(string: "https://github.com/Ljhhhhhh/ai-inbox#%E5%BF%AB%E9%80%9F%E5%BC%80%E5%A7%8B")!

    @ObservedObject var store: Store
    @State private var server: String
    @State private var code = ""
    @State private var deviceName = Self.defaultDeviceName
    @State private var editingName = false
    @State private var copied = false

    init(store: Store) {
        self.store = store
        _server = State(initialValue: Self.initialServer(store.library.settings))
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
        !store.syncing && ![server, code].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var intro: String {
        if store.authBlocked { return "这台 Mac 的登录已失效。用新的配对码重新连接即可，本机内容都还在。" }
        if store.everPaired { return "已断开服务器。用新的配对码可以重新连接，本机内容都还在。" }
        return "连接自己的服务器后，可以在多台设备间同步。不连接也能一直在这台 Mac 上使用。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(store.everPaired ? "重新连接服务器" : "连接服务器")
                    .font(Palette.title(18).weight(.bold))
                    .foregroundStyle(Palette.green)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if store.authBlocked {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                    }
                    Text(intro)
                        .font(Palette.sans(12.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(store.authBlocked ? Palette.rust : Palette.muted)
            }

            step(1, "填写服务器地址") {
                HStack(spacing: 10) {
                    TextField("https://inbox.example.com", text: $server)
                        .textFieldStyle(.roundedBorder)
                        .font(Palette.sans(13))
                        .accessibilityLabel("服务器地址")
                        .accessibilityIdentifier("server-url")
                    smallButton("服务器就在这台 Mac 上") { server = Settings.localServer }
                }
            }

            step(2, "填写一次性配对码") {
                Text("在服务器上运行这条命令，会得到一个配对码：")
                    .font(Palette.sans(12.5))
                    .foregroundStyle(Palette.muted)
                HStack(spacing: 8) {
                    Text(Self.pairCommand)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    smallButton(copied ? "已复制" : "复制", icon: copied ? "checkmark" : "doc.on.doc", action: copyCommand)
                        .accessibilityLabel(copied ? "命令已复制" : "复制命令")
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .padding(.vertical, 6)
                .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                SecureField("例如 ABCD-1234", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .font(Palette.sans(13))
                    .frame(maxWidth: 220)
                    .onSubmit(connect)
                    .accessibilityLabel("一次性配对码")
                    .accessibilityIdentifier("pairing-code")
            }

            step(3, "完成") {
                HStack(spacing: 8) {
                    if editingName {
                        TextField("设备名称", text: $deviceName)
                            .textFieldStyle(.roundedBorder)
                            .font(Palette.sans(13))
                            .frame(maxWidth: 220)
                            .accessibilityIdentifier("device-name")
                    } else {
                        Text("这台设备会显示为「\(deviceName)」")
                            .font(Palette.sans(12.5))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                        Button("修改") { editingName = true }
                            .buttonStyle(.plain)
                            .font(Palette.sans(12.5).weight(.medium))
                            .foregroundStyle(Palette.green)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                            .pointer()
                            .accessibilityLabel("修改设备名称")
                    }
                    Spacer(minLength: 8)
                    ActionButton(title: store.syncing ? "正在连接…" : "连接", face: .solid, action: connect)
                        .disabled(!ready)
                        .accessibilityIdentifier("pair-connect")
                }
                if let error = store.pairingError {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                        Text(error)
                            .font(Palette.sans(12.5))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Palette.rust)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Palette.warm, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.warmBorder, lineWidth: 1))
                    .accessibilityIdentifier("pairing-error")
                }
            }

            Link(destination: Self.guide) {
                HStack(spacing: 5) {
                    Text("还没有服务器？看部署说明")
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .font(Palette.sans(12.5).weight(.medium))
                .foregroundStyle(Palette.green)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .pointer()
            .padding(.leading, 34)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line.opacity(0.9), lineWidth: 1))
    }

    private func step<Content: View>(_ number: Int, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(Palette.sans(12).weight(.semibold))
                .foregroundStyle(Palette.green)
                .frame(width: 22, height: 22)
                .background(Palette.selected, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 9) {
                Text(title)
                    .font(Palette.sans(13.5).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                    .frame(minHeight: 22)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func smallButton(_ title: String, icon: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 10.5, weight: .medium)) }
                Text(title).font(Palette.sans(12).weight(.medium))
            }
            .fixedSize()
            .foregroundStyle(Palette.green)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointer()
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
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { await store.pair(server: server, code: code, deviceName: name.isEmpty ? Self.defaultDeviceName : name) }
    }
}
