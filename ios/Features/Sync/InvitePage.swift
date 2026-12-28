import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// 把另一台设备连进同一个资料库：出示一次性二维码，过期就换。
struct InvitePage: View {
    let model: SyncModel
    let connect: () -> Void

    @State private var invitation: PairingInvitation?
    @State private var asking = false
    @State private var showCode = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !model.paired {
                    TideState(glyph: .link, title: "先连上服务器", detail: "连上自己的服务器以后，才能把另一台设备也连进来。") {
                        TidePill(title: "连接服务器", action: connect)
                    }
                } else if let invitation {
                    if SyncText.isLoopback(invitation.uri) {
                        TideState(glyph: .link, title: "别的设备连不上这里",
                                  detail: "服务器地址只在本机可用。请在服务器上设置 SHIYE_PUBLIC_BASE_URL。") {
                            TidePill(title: "再试一次") { ask() }
                        }
                    } else {
                        shown(invitation)
                    }
                } else {
                    Text("用另一台设备扫一扫").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
                    Text("扫到的设备可以读写同一个资料库，只给你自己的设备看。").tideFont(13.5).foregroundStyle(Tide.sub)
                    if let problem = model.problem {
                        TideNotice(glyph: .close, title: problem, isError: true)
                    }
                    TidePill(title: asking ? "正在要配对码…" : "生成配对码", enabled: !asking, fullWidth: true) { ask() }
                        .accessibilityIdentifier("invite.create")
                }
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("连另一台设备")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.problem = nil }
    }

    private func ask() {
        guard !asking else { return }
        asking = true
        invitation = nil
        showCode = false
        Task {
            invitation = await model.invite()
            asking = false
        }
    }

    private func shown(_ invitation: PairingInvitation) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = invitation.expiresAt.timeIntervalSince(context.date)
            VStack(spacing: 12) {
                Text("在那台设备上打开浮标，选「连接服务器」。").tideFont(13.5).foregroundStyle(Tide.sub)
                ZStack {
                    // 二维码要黑字白底才认得出，夜里也一样。
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white)
                    if left <= 0 {
                        Text("过期了").tideFont(20, .semibold).foregroundStyle(.black)
                    } else if scenePhase != .active {
                        // 切到后台时的系统快照里不留码。
                        Text("回到浮标查看").tideFont(15).foregroundStyle(.black)
                    } else if let image = Self.code(invitation.uri.absoluteString) {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .padding(24)
                            .accessibilityLabel("配对二维码")
                    }
                }
                .frame(maxWidth: 260)
                .aspectRatio(1, contentMode: .fit)
                if left <= 0 {
                    Text("这个码用不了了").tideFont(16, .semibold).foregroundStyle(Tide.ink)
                    TidePill(title: "换一个新的", fullWidth: true) { ask() }
                } else {
                    Text("还剩 \(SyncText.countdown(left))").tideFont(16, .semibold).foregroundStyle(Tide.ink)
                    Text("只能用一次，过期后可以换码").tideFont(13.5).foregroundStyle(Tide.sub)
                    if showCode && scenePhase == .active {
                        Text(invitation.code).tideFont(20, .semibold).foregroundStyle(Tide.ink).textSelection(.enabled)
                    } else {
                        TidePill(title: "查看手填配对码", primary: false) { showCode = true }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private static func code(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
