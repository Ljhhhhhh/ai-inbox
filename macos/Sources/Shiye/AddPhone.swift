import CoreImage.CIFilterBuiltins
import SwiftUI

/// 「添加手机」二维码里放什么。
enum PairingInvite: Equatable {
    case code(String)
    case unreachable(String)

    /// 手机只接受 HTTPS 地址（安卓模拟器访问宿主机的 10.0.2.2 例外）。
    private static func reachable(_ base: String) -> Bool {
        guard let url = URLComponents(string: base), let host = url.host, !host.isEmpty else { return false }
        if host == "10.0.2.2" { return url.scheme == "http" || url.scheme == "https" }
        return url.scheme == "https" && !["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    /// 服务端给出的地址手机能用时直接用；否则换成这台 Mac 正在连接的地址。
    static func make(serverURI: String, code: String, ownBase: String) -> PairingInvite {
        let given = URLComponents(string: serverURI)?.queryItems?.first { $0.name == "base_url" }?.value ?? ""
        if reachable(given) { return .code(serverURI) }
        guard reachable(ownBase) else {
            return .unreachable("手机只能连接 HTTPS 地址。请为服务器配置 HTTPS，并把 SHIYE_PUBLIC_BASE_URL 设为手机能访问的地址。")
        }
        var link = URLComponents()
        link.scheme = "shiye"
        link.host = "pair"
        // 查询值里的 : / + & 都编码，安卓按表单规则解码。
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        link.percentEncodedQueryItems = [("base_url", ownBase), ("code", code)].map {
            URLQueryItem(name: $0.0, value: $0.1.addingPercentEncoding(withAllowedCharacters: safe))
        }
        return .code(link.string ?? serverURI)
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// 设置里就地展开二维码，不弹窗。
struct AddPhoneCard: View {
    @ObservedObject var store: Store
    @State private var invite: PairingInvite?
    @State private var code = ""
    @State private var expires: Date?
    @State private var loading = false
    @State private var problem: String?

    private var shown: Bool { invite != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Palette.selected)
                        .frame(width: 40, height: 40)
                    Image(systemName: "iphone")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Palette.green)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("添加手机")
                        .font(Palette.sans(15).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text("用手机上的拾页扫码，连接同一台服务器")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 8)
                Button {
                    if shown { invite = nil } else { Task { await request() } }
                } label: {
                    Text(loading ? "生成中…" : shown ? "收起" : "显示二维码")
                        .font(Palette.sans(12).weight(.medium))
                        .foregroundStyle(Palette.green)
                        .padding(.horizontal, 11)
                        .frame(height: 29)
                        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .pointer(disabled: loading || store.api == nil)
                .disabled(loading || store.api == nil)
                .accessibilityIdentifier("add-phone")
            }

            if let problem {
                Text(problem)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.rust)
                    .textSelection(.enabled)
            }

            if let invite {
                HStack(alignment: .top, spacing: 18) {
                    if case .code(let payload) = invite, let image = PairingInvite.qrImage(payload) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 168, height: 168)
                            .padding(10)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityLabel("配对二维码")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        if case .unreachable(let reason) = invite {
                            Text(reason)
                                .font(Palette.sans(12))
                                .foregroundStyle(Palette.rust)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("在手机上打开拾页，点「扫码连接服务器」，对准这个二维码。")
                                .font(Palette.sans(12))
                                .foregroundStyle(Palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(code)
                            .font(.system(size: 20, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Palette.green)
                            .textSelection(.enabled)
                        if let expires {
                            Text("有效至 \(expires.formatted(date: .omitted, time: .shortened))，只能用一次")
                                .font(Palette.sans(11.5))
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Palette.elevated)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.line.opacity(0.9), lineWidth: 1))
        )
    }

    private func request() async {
        guard !loading, let api = store.api else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let result = try await api.request("POST", "/pairing/codes")
            guard let value = result.string("code"), let uri = result.string("pairing_uri") else {
                throw ClientFailure(message: "服务器没有返回配对码。")
            }
            code = value
            expires = result.string("expires_at").flatMap(API.parseDate)
            invite = .make(serverURI: uri, code: value, ownBase: store.library.settings.server)
        } catch { problem = "没有拿到配对码。\(error.localizedDescription)" }
    }
}
