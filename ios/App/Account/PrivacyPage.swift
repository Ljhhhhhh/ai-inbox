#if os(iOS)
import SwiftUI

/// 隐私政策。正文随安装包带着（仓库里的 docs/privacy-policy.md），离线也能读；占位符原样保留。
struct PrivacyPage: View {
    /// 托管服务的网页版地址；不给就用默认服务。
    let web: URL?

    private enum Block {
        case heading(String), bullet(String), text(String)
    }

    private var blocks: [Block] {
        guard let url = Bundle.main.url(forResource: "privacy-policy", withExtension: "md"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            return [.text("这个安装包里没有找到隐私政策正文，请打开网页版。")]
        }
        return source.split(whereSeparator: \.isNewline).compactMap { line in
            if line.hasPrefix("# ") { return nil }  // 标题就是页面标题
            if line.hasPrefix("## ") { return .heading(String(line.dropFirst(3))) }
            if line.hasPrefix("- ") { return .bullet(String(line.dropFirst(2))) }
            return .text(String(line))
        }
    }

    private var webURL: URL {
        web ?? URL(string: HostedService.defaultAddress)!.appendingPathComponent("privacy")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .heading(let title):
                        Text(title).tideFont(15.5, .semibold).foregroundStyle(Tide.ink)
                            .padding(.top, 8)
                            .accessibilityAddTraits(.isHeader)
                    case .bullet(let line):
                        Text(markdown("• " + line)).tideFont(14).foregroundStyle(Tide.body)
                    case .text(let line):
                        Text(markdown(line)).tideFont(14).foregroundStyle(Tide.body)
                    }
                }
                Link(destination: webURL) { AccountLink("在浏览器打开网页版") }
                    .accessibilityIdentifier("privacy.web")
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tideColumn()
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("隐私政策")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func markdown(_ line: String) -> AttributedString {
        (try? AttributedString(markdown: line)) ?? AttributedString(line)
    }
}

/// 设置页「关于」里的一行。
struct PrivacyRow: View {
    @ObservedObject private var model = AccountModel.shared

    var body: some View {
        NavigationLink {
            PrivacyPage(web: model.account?.privacyURL)
        } label: {
            HStack {
                Text("隐私政策").tideFont(16).foregroundStyle(Tide.ink)
                Spacer()
                Text("查看").tideFont(14).foregroundStyle(Tide.sub)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.privacy")
        Tide.line.frame(height: 1).padding(.leading, 16)
    }
}
#endif
