import SwiftUI

/// 设置页里的「服务器处理」：列清交给谁、发出什么，用户同意了才算。
struct ProcessingSection: View {
    let sync: SyncModel
    let status: SyncStatus
    let offer: ProcessingOffer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if status.processingChanged {
                TideNotice(glyph: .history, title: "服务器的处理方式变了，上传已暂停。请重新核对。", isError: true)
            } else {
                Text(status.processingAllowed ? "已允许处理。之后记的会按下面这样处理。"
                     : "现在只存着。允许以后，之后记的会按下面这样处理。")
                    .tideFont(14, .semibold).foregroundStyle(Tide.ink)
                    .accessibilityIdentifier("settings.processing.status")
            }
            ForEach(offer.providers) { ProviderFacts(provider: $0) }
            if status.processingAllowed && !status.processingChanged {
                TidePill(title: "改回只存着", primary: false, enabled: sync.work == nil, fullWidth: true) {
                    Task { _ = await sync.authorize(.allowStorageOnly) }
                }
                .accessibilityIdentifier("settings.processing.storageOnly")
            } else {
                TidePill(title: "允许处理", enabled: sync.work == nil, fullWidth: true) {
                    Task { _ = await sync.allowProcessing(offer) }
                }
                .accessibilityIdentifier("settings.processing.allow")
                if status.processingChanged {
                    TidePill(title: "改回只存着", primary: false, enabled: sync.work == nil, fullWidth: true) {
                        Task { _ = await sync.authorize(.allowStorageOnly) }
                    }
                }
            }
            Text("改回只存着，或停止发送，都会撤回这项同意。").tideFont(12.5).foregroundStyle(Tide.sub)
        }
        .padding(14)
        .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct ProviderFacts: View {
    let provider: ProcessingProvider

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(SyncText.purposeName(provider.purpose)).tideFont(15, .semibold).foregroundStyle(Tide.ink)
            ForEach(SyncText.providerLines(provider), id: \.self) { Text($0).tideFont(13).foregroundStyle(Tide.sub) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 详情里的处理状态：只存着的说明原因；当前同意有效时可以单条交给服务器。
struct ItemProcessing: View {
    let item: InboxItem
    let sync: SyncModel
    @State private var confirming = false

    var body: some View {
        if let status = sync.status, status.connection != nil,
           item.processing == .storageOnly || item.processing == .needsConfirmation {
            let ready = status.processingAllowed && !status.processingChanged && status.processingOffer != nil
            VStack(alignment: .leading, spacing: 8) {
                Text(item.processing == .needsConfirmation ? "处理方式变过，这条等你确认，还没交给服务器处理。"
                     : "这条只存着，服务器不会分析。")
                    .tideFont(13.5).foregroundStyle(Tide.sub)
                if ready, let offer = status.processingOffer {
                    ForEach(offer.providers) { ProviderFacts(provider: $0) }
                    TidePill(title: "允许处理这一条", primary: false, enabled: sync.work == nil) { confirming = true }
                        .accessibilityIdentifier("detail.allow")
                        .alert("把这一条交给上面列出的服务处理？", isPresented: $confirming) {
                            Button("允许处理") { Task { _ = await sync.allowProcessing(itemID: item.id) } }
                            Button("先不要", role: .cancel) {}
                        }
                } else {
                    Text("要处理得先到设置里核对并允许。").tideFont(13).foregroundStyle(Tide.sub)
                }
                if let problem = sync.problem {
                    Text(problem).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
