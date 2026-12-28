import SwiftUI

/// 没进任何记录的原件：收下，或者由用户决定不要。
struct RecoverySheet: View {
    let model: HomeModel
    let player: AudioPlayer
    let close: () -> Void
    @State private var discarding: CaptureRecovery?

    /// 首页提示条和这一页共用的叫法。
    static func title(_ values: [CaptureRecovery]) -> String {
        let voiceOnly = values.allSatisfy { $0.attachment.kind == .audio }
        if voiceOnly { return values.count == 1 ? "有一段录音没存成" : "有 \(values.count) 段录音没存成" }
        return "有 \(values.count) 件内容没存成"
    }

    private func heading(_ value: CaptureRecovery) -> String {
        switch value.origin {
        case .interruptedRecording: "录到一半被打断了"
        case .recording: "这段录音没收进记录"
        case .importFile: "这个附件原来的记录不在了"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("原件还留在这台手机上。").tideFont(13.5).foregroundStyle(Tide.sub)
                    ForEach(model.recovery) { value in
                        card(value)
                    }
                }
                .padding(Tide.pageMargin)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Tide.paper.ignoresSafeArea())
            .navigationTitle("没存成的内容")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("关闭", action: close).accessibilityIdentifier("recovery.close")
            }
            .pageToast(model)
        }
        // 用居中的提醒框：气泡样式的确认框不显示「继续留着」。
        .alert(discarding?.attachment.kind == .audio ? "放弃这段录音？" : "放弃这个附件？",
               isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
               presenting: discarding) { value in
            Button(value.attachment.kind == .audio ? "放弃录音" : "放弃附件", role: .destructive) {
                player.stop()
                Task { await model.discardRecovery(value) }
            }
            Button("继续留着", role: .cancel) {}
        } message: { _ in
            Text("放弃以后找不回来。")
        }
        .onDisappear { player.stop() }
        .onChange(of: model.recovery.isEmpty) { _, empty in
            if empty { close() }
        }
    }

    private func card(_ value: CaptureRecovery) -> some View {
        let audio = value.attachment.kind == .audio
        return VStack(alignment: .leading, spacing: 8) {
            Text(heading(value)).tideFont(15, .semibold).foregroundStyle(Tide.ink)
            if audio {
                AudioBar(player: player, attachment: value.attachment)
            } else {
                HStack(spacing: 12) {
                    AttachmentThumbnail(attachment: value.attachment, media: model.media)
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Text(value.attachment.filename).tideFont(14).foregroundStyle(Tide.body)
                }
            }
            HStack(spacing: 8) {
                TidePill(title: audio ? "再试一次" : "放回草稿") {
                    player.stop()
                    Task { await model.recover(value) }
                }
                .accessibilityIdentifier("recovery.retry")
                TidePill(title: "不要了", primary: false) { discarding = value }
                    .accessibilityIdentifier("recovery.discard")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
