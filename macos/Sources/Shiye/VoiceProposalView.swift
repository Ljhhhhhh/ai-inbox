import AVFoundation
import SwiftUI

/// 待办详情页内联语音后续改动录制器：与全局录入草稿完全隔离，支持取消、失败保留与重试。
@MainActor
final class TaskFollowupRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published var isRecording = false
    @Published var hasPendingDraft = false
    @Published var errorMessage: String?
    @Published private(set) var boundTargetId: UUID?
    private var recorder: AVAudioRecorder?
    var tempURL: URL?
    private var permissionGeneration = UUID()
    private let requestAudioAccess: () async -> Bool
    private var startAttemptCount = 0

    init(requestAudioAccess: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }) {
        self.requestAudioAccess = requestAudioAccess
        super.init()
    }

    /// 切换目标或离开页面时取消尚未开始的授权请求，防止授权返回后隐形开录；已录内容与原目标保留不动。
    func cancelPendingAuthorization() {
        permissionGeneration = UUID()
        if !isRecording && !hasPendingDraft {
            boundTargetId = nil
            errorMessage = nil
        }
    }

    func toggle(store: Store, targetEntryId: UUID, onSaved: @escaping (UUID) -> Void) {
        if isRecording {
            finishAndSave(store: store, onSaved: onSaved)
        } else if hasPendingDraft {
            savePendingDraft(store: store, onSaved: onSaved)
        } else {
            Task { await start(targetEntryId: targetEntryId) }
        }
    }

    func start(targetEntryId: UUID) async {
        guard !isRecording, !hasPendingDraft else { return }
        errorMessage = nil
        let gen = UUID()
        permissionGeneration = gen
        boundTargetId = targetEntryId
        let allowed = await requestAudioAccess()
        // 授权等待期间若用户已取消、切换目标或离开页面，丢弃这次启动，避免隐形录音或错绑
        guard permissionGeneration == gen, boundTargetId == targetEntryId else { return }
        guard allowed else {
            boundTargetId = nil
            errorMessage = "麦克风权限未开启，请在系统设置中授权。"
            return
        }
        startAttemptCount += 1
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shiye-followup-\(UUID().uuidString).m4a")
        do {
            let rec = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
            rec.delegate = self
            guard rec.record(forDuration: 600) else {
                throw CocoaError(.fileWriteUnknown)
            }
            recorder = rec
            tempURL = url
            isRecording = true
        } catch {
            try? FileManager.default.removeItem(at: url)
            boundTargetId = nil
            errorMessage = "无法开始录音：\(error.localizedDescription)"
        }
    }

    var debugStartAttemptCount: Int { startAttemptCount }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            // 到达时长上限自动停止时，保留临时文件等待用户保存或取消，不丢内容
            guard self.isRecording else { return }
            self.recorder = nil
            self.isRecording = false
            self.hasPendingDraft = self.tempURL != nil
            if !flag {
                self.errorMessage = "录音中断，已保留当前文件，可重试保存或取消。"
            } else {
                self.errorMessage = "已达最长录音时长，请保存改动或取消。"
            }
        }
    }

    func cancel() {
        permissionGeneration = UUID()
        recorder?.stop()
        recorder = nil
        isRecording = false
        hasPendingDraft = false
        boundTargetId = nil
        if let url = tempURL {
            try? FileManager.default.removeItem(at: url)
        }
        tempURL = nil
        errorMessage = nil
    }

    /// 供 UI 与真实路径测试复用：先保留临时文件，仅在 Store.capture 成功后移交所有权。
    @discardableResult
    func finishAndSave(store: Store, onSaved: @escaping (UUID) -> Void) -> Bool {
        permissionGeneration = UUID()
        if let rec = recorder {
            rec.stop()
            recorder = nil
        }
        isRecording = false
        hasPendingDraft = tempURL != nil
        return savePendingDraft(store: store, onSaved: onSaved)
    }

    @discardableResult
    func savePendingDraft(store: Store, onSaved: @escaping (UUID) -> Void) -> Bool {
        guard let src = tempURL, let targetEntryId = boundTargetId,
              FileManager.default.fileExists(atPath: src.path) else {
            errorMessage = "没有可保存的录音。"
            return false
        }
        let audioId = UUID()
        let dst = store.audioURL(audioId)
        do {
            try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.removeItem(at: dst)
            }
            // 先拷贝再入库，失败时保留 src 以便用户回听与重试保存，绝不删文件
            try FileManager.default.copyItem(at: src, to: dst)
            // 必须是正常纯录音保存（keepBlankBody: false），不得产生额外 PATCH body_text:"" 阻止转写
            guard store.capture("", kind: nil, audioId: audioId, thoughtful: false,
                                keepBlankBody: false, contextItemId: targetEntryId) else {
                try? FileManager.default.removeItem(at: dst)
                hasPendingDraft = true
                errorMessage = "保存失败，录音已保留，请重试。"
                return false
            }
            try? FileManager.default.removeItem(at: src)
            tempURL = nil
            hasPendingDraft = false
            boundTargetId = nil
            errorMessage = nil
            Task { await store.sync() }
            if let created = store.entries.first(where: { $0.audioId == audioId }) {
                onSaved(created.id)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: dst)
            hasPendingDraft = true
            errorMessage = "保存失败，录音已保留，请重试：\(error.localizedDescription)"
            return false
        }
    }

    /// 供测试注入临时录音草稿。
    func stageDraftForTesting(url: URL, targetEntryId: UUID) {
        tempURL = url
        boundTargetId = targetEntryId
        hasPendingDraft = true
        isRecording = false
        errorMessage = nil
    }
}

/// 待办详情页常驻语音后续入口（不占用全局草稿）。
struct TaskFollowupVoiceBar: View {
    let entry: Entry
    @EnvironmentObject private var store: Store
    @StateObject private var recorder = TaskFollowupRecorder()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ActionButton(
                    title: recorder.isRecording ? "停止并保存改动"
                        : recorder.hasPendingDraft ? "重试保存改动" : "说一句改这条待办",
                    face: (recorder.isRecording || recorder.hasPendingDraft) ? .solid : .line
                ) {
                    recorder.toggle(store: store, targetEntryId: entry.id) { newId in
                        store.open(newId)
                    }
                }
                if recorder.isRecording || recorder.hasPendingDraft {
                    ActionButton(title: "取消", face: .quiet) {
                        recorder.cancel()
                    }
                }
            }
            if let err = recorder.errorMessage, !err.isEmpty {
                Text(err)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.rust)
            }
        }
        .onChange(of: entry.id) { _, newId in
            // 切换待办时取消尚未开始的授权请求；已录或待保存草稿不删除且保留原目标
            recorder.cancelPendingAuthorization()
            if (recorder.isRecording || recorder.hasPendingDraft),
               let bound = recorder.boundTargetId, bound != newId {
                recorder.errorMessage = "当前录音仍绑定原待办，请先保存或取消。"
            }
        }
        .onDisappear {
            // 离开页面时同样取消尚未开始的授权请求，防止授权返回后隐形录音
            recorder.cancelPendingAuthorization()
        }
    }
}

/// 判断建议是否处于真正的版本/状态冲突态，避免把一般提示当冲突。
func isVoiceProposalConflictReason(_ reason: String?) -> Bool {
    guard let r = reason, !r.isEmpty else { return false }
    return r.contains("另一台设备")
        || r.contains("目标待办已完成或放弃")
        || r.contains("来源正文已修改或清空")
        || r.contains("来源转写已更新")
        || r.contains("版本冲突")
        || r.contains("建议或目标待办")
}

/// 第二期语音后续维护建议卡片（参考 Shiye-Voice-3.png 右侧）。
/// 遵守 macOS 光标规范与无单边圆角边框规范。
struct VoiceProposalCard: View {
    let entry: Entry
    let proposal: VoiceProposal
    let onOpenTarget: (UUID) -> Void
    @EnvironmentObject private var store: Store
    @State private var reviewedRevision: Int?

    private var isConflict: Bool {
        isVoiceProposalConflictReason(proposal.reason) && reviewedRevision != proposal.revision
    }

    private var isPendingSync: Bool { proposal.localPendingAction != nil }
    private var hasServerPreview: Bool { proposal.beforeState != nil && (proposal.targetVersion ?? 0) > 0 }

    private var targetTitle: String {
        guard let tid = proposal.targetItemId else { return "原待办" }
        return store.entries.first(where: { $0.id == tid })?.displayTitle ?? "原待办"
    }

    private var actionLabel: String {
        switch proposal.action {
        case "reschedule": "改提醒时间"
        case "confirm_reminder": "确认提醒"
        case "cancel_reminder": "取消提醒"
        case "complete": "确认进度"
        case "pause": "暂停待办"
        case "drop": "放弃待办"
        case "reopen": "重新打开"
        case "append_note": "追加说明"
        default: "待确认改动"
        }
    }

    private var confirmLabel: String {
        switch proposal.action {
        case "reschedule": "确认改期"
        case "confirm_reminder": "确认提醒"
        case "cancel_reminder": "取消提醒"
        case "complete": "标为完成"
        case "pause": "暂停待办"
        case "drop": "确认放弃"
        case "reopen": "重新打开"
        case "append_note": "追加说明"
        default: "确认应用"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if proposal.targetItemId == nil, !proposal.candidateTargets.isEmpty {
                Text("想改哪一件？")
                    .font(Palette.title(18).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Text("找到 \(proposal.candidateTargets.count) 件相关待办")
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                ForEach(proposal.candidateTargets) { cand in
                    Button {
                        store.selectVoiceProposalTarget(sourceId: entry.id, proposal: proposal, targetId: cand.itemId)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cand.title)
                                    .font(Palette.sans(14).weight(.medium))
                                    .foregroundStyle(Palette.ink)
                                Text(cand.reminderAt.map { TodoTime.headline($0, now: Date(), calendar: TodoTime.calendar(entry.timezone)) } ?? "没定时间")
                                    .font(Palette.sans(12))
                                    .foregroundStyle(Palette.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.muted)
                        }
                        .padding(10)
                        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Palette.line, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .pointer()
                }
                Button {
                    store.rejectVoiceProposal(sourceId: entry.id, proposalId: proposal.id, reason: "都不是，只留录音")
                } label: {
                    Text("都不是，只留录音")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.muted)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
            } else {
                HStack {
                    Text(isConflict ? "信息有变 · \(proposal.reason ?? "")" : actionLabel)
                        .font(Palette.sans(12).weight(.medium))
                        .foregroundStyle(isConflict ? Palette.orange : Palette.green)
                    Spacer()
                    if let tid = proposal.targetItemId {
                        Button {
                            onOpenTarget(tid)
                        } label: {
                            Text("查看原待办")
                                .font(Palette.sans(12))
                                .foregroundStyle(Palette.green)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointer()
                    }
                }

                Text(targetTitle)
                    .font(Palette.title(17).weight(.semibold))
                    .foregroundStyle(Palette.ink)

                let cal = TodoTime.calendar(proposal.afterState?.timezone ?? proposal.beforeState?.timezone ?? entry.timezone)
                if proposal.action == "reschedule" || proposal.action == "confirm_reminder" {
                    let beforeText = proposal.beforeState?.remindAt.map { TodoTime.headline($0, now: Date(), calendar: cal) }
                    let afterText = proposal.afterState?.remindAt.map { TodoTime.headline($0, now: Date(), calendar: cal) }
                    Text(beforeText != nil && afterText != nil ? "\(beforeText!)  →  \(afterText!)" : (afterText ?? "需要重新选时间"))
                        .font(Palette.title(20).weight(.semibold))
                        .foregroundStyle(isConflict ? Palette.orange : Palette.ink)
                    Text(isConflict ? "请核对最新时间，再决定要不要改。" : "确认前仍按原提醒执行，交付要求不变。")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.muted)
                } else if proposal.action == "append_note" {
                    Text("追加：\(proposal.afterState?.noteText ?? proposal.excerpt)")
                        .font(Palette.sans(13))
                        .foregroundStyle(Palette.ink)
                } else if proposal.action == "cancel_reminder" {
                    Text("取消当前提醒，待办仍保留。")
                        .font(Palette.sans(13))
                        .foregroundStyle(Palette.ink)
                } else if proposal.action == "complete" {
                    Text("完成后将撤销关联提醒，原录音和补充会保留。")
                        .font(Palette.sans(13))
                        .foregroundStyle(Palette.ink)
                } else if proposal.action == "pause" {
                    Text("暂停后停止关联提醒，需要时可重新打开。")
                        .font(Palette.sans(13))
                        .foregroundStyle(Palette.ink)
                } else if proposal.action == "reopen" {
                    Text("改为待完成，旧提醒不会自动恢复。")
                        .font(Palette.sans(13))
                        .foregroundStyle(Palette.ink)
                }

                let expired = (proposal.action == "reschedule" || proposal.action == "confirm_reminder")
                    && ((proposal.afterState?.remindAt ?? .distantPast) <= Date() || proposal.needsTimeInput)

                if isPendingSync {
                    let hint = proposal.localPendingAction == "apply"
                        ? "已保存意图，待同步（旧提醒可能仍会响起）。"
                        : proposal.localPendingAction == "select"
                            ? "正在获取最新预览，确认暂不可用。"
                            : "正在同步拒绝决定…"
                    Text(hint)
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.orange)
                } else if !hasServerPreview {
                    Text("等待服务器预览后再确认。")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.muted)
                }

                HStack(spacing: 10) {
                    Spacer()
                    ActionButton(title: isConflict ? "保留最新" : (proposal.action == "complete" ? "还没做完" : "保持原样"), face: .quiet) {
                        store.rejectVoiceProposal(sourceId: entry.id, proposalId: proposal.id, reason: "保持原样")
                    }
                    .pointer(disabled: isPendingSync)
                    ActionButton(title: isConflict ? "重新核对" : confirmLabel, face: .solid) {
                        if isConflict {
                            // 冲突态“重新核对”只打开最新预览，不直接写入；用户再次明确确认才提交
                            reviewedRevision = proposal.revision
                        } else {
                            store.applyVoiceProposal(sourceId: entry.id, proposal: proposal)
                        }
                    }
                    .pointer(disabled: !isConflict && (expired || isPendingSync || !hasServerPreview))
                }
            }
        }
        .padding(16)
        .background(isConflict ? Palette.warm : Palette.selected.opacity(0.65),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(isConflict ? Palette.warmBorder : Palette.line, lineWidth: 1))
    }
}
