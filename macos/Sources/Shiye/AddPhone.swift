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

    /// 深色码、白底。系统生成的图只带一格静区，显示时四周再补白边。
    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        let tint = CIFilter.falseColor()
        tint.inputImage = filter.outputImage
        tint.color0 = CIColor(red: 0x13 / 255, green: 0x2F / 255, blue: 0x37 / 255)
        tint.color1 = .white
        guard let output = tint.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// 设置里就地展开二维码，不弹窗。
struct AddPhoneCard: View {
    @ObservedObject var store: Store
    var title = "把手机连上来"
    var subtitle = "用手机上的浮标扫码，连同一台服务器"
    var embedded = false
    @State private var invite: PairingInvite?
    @State private var code = ""
    @State private var expires: Date?
    @State private var loading = false
    @State private var problem: String?

    private var shown: Bool { invite != nil }

    var body: some View {
        let rows = VStack(spacing: 0) {
            HStack(spacing: 12) {
                LineIcon(.phone, size: 20).foregroundStyle(Palette.teal)
                SettingsLabel(title, subtitle)
                ActionButton(title: loading ? "生成中…" : shown ? "收起" : "显示二维码", face: shown ? .quiet : .mint,
                             height: .small) {
                    if shown { invite = nil } else { Task { await request() } }
                }
                .disabled(loading || store.api == nil)
                .accessibilityIdentifier("add-phone")
            }
            .groupedRow(first: !embedded)

            if let problem {
                HStack(spacing: 8) {
                    FailureLabel(problem, size: 12)
                    Spacer(minLength: 8)
                    ActionButton(title: "再试一次", height: .small) { Task { await request() } }
                        .disabled(loading || store.api == nil)
                }
                .groupedRow()
            }

            if let invite {
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    details(invite, expired: expires.map { context.date >= $0 } ?? false)
                }
                .groupedRow()
            }
        }
        Group {
            if embedded {
                rows
            } else {
                rows.rowGroup()
            }
        }
        #if DEBUG
        .onAppear {
            if let board = SetBoard.current.invite { (invite, code, expires) = (board.invite, board.code, board.expires) }
            problem = SetBoard.current.inviteProblem
        }
        #endif
    }

    private func details(_ invite: PairingInvite, expired: Bool) -> some View {
        HStack(alignment: .top, spacing: 16) {
            if !expired, case .code(let payload) = invite, let image = PairingInvite.qrImage(payload) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 176, height: 176)
                    .padding(14)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("配对二维码")
            }
            VStack(alignment: .leading, spacing: 6) {
                if expired {
                    FailureLabel("这个配对码过期了", size: 13)
                } else if case .unreachable(let reason) = invite {
                    FailureLabel(reason, size: 13)
                } else {
                    Text("用手机扫这个码").font(.ui(15, .semibold))
                    Text("打开手机上的浮标，点「扫码连接服务器」。")
                        .font(.ui(13)).foregroundStyle(Palette.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !expired {
                    Text("配对码 \(code)")
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                    if let expires {
                        Text("\(expires.formatted(date: .omitted, time: .shortened)) 前有效，只能用一次")
                            .font(.ui(12)).foregroundStyle(Palette.sub)
                    }
                }
                ActionButton(title: loading ? "生成中…" : "换一个码", icon: .sync, height: .small) {
                    Task { await request() }
                }
                .disabled(loading || store.api == nil)
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }

    private func request() async {
        guard !loading, let api = store.api else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let result = try await api.request("POST", "/pairing/codes")
            guard store.api?.token == api.token, store.api?.base == api.base else { return }
            guard let value = result.string("code"), let uri = result.string("pairing_uri"),
                  let expiration = result.date("expires_at") else {
                throw ClientFailure(message: "服务器没有返回配对码。")
            }
            code = value
            expires = expiration
            invite = .make(serverURI: uri, code: value, ownBase: api.base.absoluteString)
        } catch {
            guard store.api?.token == api.token, store.api?.base == api.base else { return }
            let detail = SecretRedaction.sanitize(error.localizedDescription, secrets: [api.token])
            problem = "没有拿到配对码。\(detail)"
        }
    }
}
