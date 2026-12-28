import SwiftUI
import UIKit

/// 两边改得不一样：看过哪一版就对哪一版做决定；选好之前两版都留着。
struct ConflictPage: View {
    let model: HomeModel
    let sync: SyncModel
    let id: UUID
    let close: () -> Void

    @State private var shown: SyncConflict?
    @State private var keepLocal = true
    @State private var merging = false
    @State private var mergedText = ""
    @State private var changed = false

    private var live: SyncConflict? { sync.status?.conflicts.first { $0.id == id } }
    private var busy: Bool { sync.work != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let live {
                    content(shown ?? live)
                } else {
                    Text(sync.status == nil ? "正在核对两版" : "这一页没有要选的了")
                        .tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
                }
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("选一版")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(sync.work == .resolving)
        .task {
            sync.problem = nil
            await sync.refresh()
            if shown == nil { shown = live }
        }
        .onChange(of: live) { _, next in
            guard let next, next != shown else { return }
            // 版本换了：让用户重新看过再选；合稿里已经打的字保留。
            changed = shown != nil
            shown = next
        }
    }

    @ViewBuilder private func content(_ conflict: SyncConflict) -> some View {
        Text(merging ? "合在一起改" : conflict.serverDeleted ? "这页在别处删掉了" : "这页两边改得不一样")
            .tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
        if changed {
            TideNotice(glyph: .history, title: "版本刚有变化，请重新核对两版。")
        }
        if merging {
            mergeForm(conflict)
        } else if conflict.serverDeleted {
            deleted(conflict)
        } else if let serverText = conflict.serverText {
            version("这台手机", text: conflict.localText, selected: keepLocal) { keepLocal = true }
            version("服务器上", text: serverText, selected: !keepLocal) { keepLocal = false }
            let outcome = keepLocal ? "服务器上那版会被手机上的换掉。" : "手机上这版改动会移出待传。要留着就先拷贝。"
            Text("选好之前，两版都留着。\n\(outcome)").tideFont(13.5).foregroundStyle(Tide.sub)
            if !keepLocal { copyButton(conflict.localText) }
            TidePill(title: keepLocal ? "用手机上的" : "用服务器上的", enabled: !busy, fullWidth: true) {
                resolve(conflict, keepLocal ? .keepLocal : .keepServer, keepLocal ? "用了手机上的" : "用了服务器上的")
            }
            .accessibilityIdentifier("conflict.confirm")
            TidePill(title: "合在一起改", primary: false, enabled: !busy, fullWidth: true) {
                if mergedText.isEmpty { mergedText = SyncText.merged(conflict) }
                merging = true
            }
        } else {
            Text("还没拿到服务器上的那一版，先同步一次才能比较。").tideFont(15).foregroundStyle(Tide.sub)
            version("这台手机", text: conflict.localText, selected: false, choose: nil)
            TidePill(title: busy ? "正在同步…" : "现在同步一次", enabled: !busy && sync.canSend, fullWidth: true) {
                Task { await sync.syncNow() }
            }
        }
        if let problem = sync.problem {
            Text(problem).tideFont(13.5).foregroundStyle(Tide.rust)
        }
    }

    /// 别处删掉了：手机上没传的内容另建一条留下，或者随删除丢掉。
    @ViewBuilder private func deleted(_ conflict: SyncConflict) -> some View {
        let typed = conflict.typed ?? ""
        Text("手机上还有没传的内容，没法再传到原来那条。").tideFont(15).foregroundStyle(Tide.rust)
        version("这台手机", text: conflict.localText, selected: false, choose: nil)
        if !conflict.files.isEmpty {
            Text("记录的 \(conflict.files.count) 个附件在这台手机上，保留时一起带过去：\(names(conflict.files))")
                .tideFont(13.5).foregroundStyle(Tide.sub)
        }
        if !conflict.missingFiles.isEmpty {
            Text("有 \(conflict.missingFiles.count) 个附件这台手机上没有原件，保留后带不过去：\(names(conflict.missingFiles))")
                .tideFont(13.5).foregroundStyle(Tide.rust)
                .accessibilityIdentifier("conflict.missing")
        }
        if !typed.isEmpty {
            version("对话里还没发的话", text: typed, selected: false, choose: nil)
        }
        if !conflict.typedFiles.isEmpty {
            Text("对话里还有 \(conflict.typedFiles.count) 个没发的附件：\(names(conflict.typedFiles))")
                .tideFont(13.5).foregroundStyle(Tide.sub)
        }
        copyButton([conflict.localText, typed].filter { !$0.isEmpty }.joined(separator: "\n\n"))
        Text("保留会另建一条新记录，附件重新上传；没发的话放在它的对话里，不会自动发出。按删除处理后，上面的文字和手机上的附件原件都会删掉。")
            .tideFont(13.5).foregroundStyle(Tide.sub)
        TidePill(title: "保留本机版本", enabled: !busy, fullWidth: true) { resolve(conflict, .keepLocal, "已另建一条新记录") }
            .accessibilityIdentifier("conflict.keep")
        TidePill(title: "知道了，按删除处理", primary: false, enabled: !busy, fullWidth: true) {
            resolve(conflict, .keepServer, "已按删除处理")
        }
        .accessibilityIdentifier("conflict.delete")
    }

    private func names(_ files: [InboxAttachment]) -> String {
        files.map(\.filename).joined(separator: "、")
    }

    private func mergeForm(_ conflict: SyncConflict) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("合在一起的正文", text: $mergedText, axis: .vertical)
                .tideFont(16.5)
                .foregroundStyle(Tide.ink)
                .tint(Tide.teal)
                .lineLimit(4...14)
                .padding(14)
                .background(Tide.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityIdentifier("conflict.merged")
            Text("存好之前，两版都留着。").tideFont(13.5).foregroundStyle(Tide.sub)
            TidePill(title: "存这一版",
                     enabled: !busy && !mergedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, fullWidth: true) {
                resolve(conflict, .merge(mergedText), "合稿已存在手机里")
            }
            TidePill(title: "先不合", primary: false, enabled: !busy, fullWidth: true) { merging = false }
        }
    }

    @ViewBuilder private func version(_ who: String, text: String, selected: Bool, choose: (() -> Void)?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let card = VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if choose != nil {
                    Circle().stroke(selected ? Tide.teal : Tide.sub, lineWidth: 2)
                        .overlay(Circle().fill(selected ? Tide.teal : .clear).padding(5))
                        .frame(width: 18, height: 18)
                }
                Text(who).tideFont(14.5, .semibold).foregroundStyle(Tide.ink)
            }
            Text(text.isEmpty ? "（空着）" : text).tideFont(15).foregroundStyle(Tide.body)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .background(selected ? Tide.mint : Tide.field, in: shape)
        // 选中态四边同色描边。
        .overlay(shape.stroke(selected ? Tide.teal : .clear, lineWidth: 2))
        // 没得选时只是给人看的内容，不做成灰掉的按钮。
        if let choose {
            Button(action: choose) { card }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            card.accessibilityElement(children: .combine)
        }
    }

    private func copyButton(_ text: String) -> some View {
        TidePill(title: "拷贝手机上的文字", primary: false) {
            UIPasteboard.general.string = text
            model.announce("已拷贝")
        }
    }

    private func resolve(_ conflict: SyncConflict, _ choice: SyncConflictChoice, _ result: String) {
        changed = false
        Task {
            if await sync.resolve(conflict, choosing: choice) {
                model.announce(result)
                close()
            }
        }
    }
}
