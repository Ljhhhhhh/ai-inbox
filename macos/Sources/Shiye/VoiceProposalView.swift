import AppKit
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
            Task { await start(targetEntryId: targetEntryId, in: store) }
        }
    }

    static func draftURL(for targetEntryId: UUID, in store: Store) -> URL {
        store.directory.appendingPathComponent("VoiceDrafts", isDirectory: true)
            .appendingPathComponent(targetEntryId.wire).appendingPathExtension("m4a")
    }

    func restorePendingDraft(for targetEntryId: UUID, in store: Store) {
        let url = Self.draftURL(for: targetEntryId, in: store)
        guard store.isActiveSpace, !isRecording, !hasPendingDraft,
              FileManager.default.fileExists(atPath: url.path) else { return }
        tempURL = url
        boundTargetId = targetEntryId
        hasPendingDraft = true
        errorMessage = "录音草稿已保留，可保存改动或取消。"
    }

    func start(targetEntryId: UUID, in store: Store) async {
        restorePendingDraft(for: targetEntryId, in: store)
        guard store.isActiveSpace, !isRecording, !hasPendingDraft else { return }
        errorMessage = nil
        let gen = UUID()
        permissionGeneration = gen
        boundTargetId = targetEntryId
        let allowed = await requestAudioAccess()
        // 授权等待期间若用户已取消、切换目标或离开页面，丢弃这次启动，避免隐形录音或错绑
        guard permissionGeneration == gen, boundTargetId == targetEntryId, store.isActiveSpace else { return }
        guard allowed else {
            boundTargetId = nil
            errorMessage = "麦克风权限未开启，请在系统设置中授权。"
            return
        }
        startAttemptCount += 1
        let url = Self.draftURL(for: targetEntryId, in: store)
        restorePendingDraft(for: targetEntryId, in: store)
        guard !hasPendingDraft else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let rec = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
            rec.delegate = self
            rec.isMeteringEnabled = true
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

    /// 正在录的时长和此刻的音量 0...1。
    func meter() -> (seconds: TimeInterval, level: Double) {
        guard let recorder else { return (0, 0) }
        recorder.updateMeters()
        let decibels = Double(recorder.averagePower(forChannel: 0))
        return (recorder.currentTime, min(1, max(0, (decibels + 50) / 50)))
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
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        if let url = tempURL {
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                // 文件已不存在，相当于取消成功。
            } catch {
                hasPendingDraft = true
                errorMessage = "还没能删除录音草稿，可再试一次。"
                return
            }
        }
        hasPendingDraft = false
        boundTargetId = nil
        tempURL = nil
        errorMessage = nil
    }

    /// 供 UI 与真实路径测试复用：先保留临时文件，仅在 Store.capture 成功后移交所有权。
    @discardableResult
    func finishAndSave(store: Store, onSaved: @escaping (UUID) -> Void) -> Bool {
        retainDraft()
        return savePendingDraft(store: store, onSaved: onSaved)
    }

    func retainDraft() {
        permissionGeneration = UUID()
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        hasPendingDraft = tempURL != nil
        if hasPendingDraft && errorMessage == nil {
            errorMessage = "录音草稿已保留，可保存改动或取消。"
        }
    }

    @discardableResult
    func savePendingDraft(store: Store, onSaved: @escaping (UUID) -> Void) -> Bool {
        guard store.isActiveSpace, let src = tempURL, let targetEntryId = boundTargetId,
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

/// 「说一句改这条待办」这一条的样子；状态由外面给。
struct VoiceBar: View {
    enum Phase: Equatable {
        case rest, recording, failed(String), waiting(String)
    }

    let phase: Phase
    var seconds: TimeInterval = 0
    var levels: [Double] = []
    var primary: () -> Void = {}
    var cancel: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            switch phase {
            case .rest:
                Button(action: primary) {
                    HStack {
                        Text("说一句，比如「改到明天下午三点」").font(.ui(13.5)).foregroundStyle(Palette.hint)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        round(.wave, fill: false)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .modifier(FocusRing(shape: Capsule(style: .circular)))
                .help("说一句改这条待办")
                .accessibilityLabel("说一句改这条待办")
            case .recording:
                Circle().fill(Palette.cancel).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)).font(.ui(13.5, .semibold))
                    .accessibilityLabel("正在录音，\(Int(seconds)) 秒")
                meterBars
                Spacer(minLength: 0)
                ActionButton(title: "取消", face: .quiet, height: .small, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(action: primary) { round(.stop, fill: true) }
                    .buttonStyle(.plain)
                    .pointer()
                    .modifier(FocusRing(shape: Capsule(style: .circular)))
                    .help("停止并保存改动")
                    .accessibilityLabel("停止并保存改动")
            case .failed(let message):
                LineIcon(.warn, size: 18, weight: 2).foregroundStyle(Palette.rust)
                Text(message).font(.ui(13.5)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                ActionButton(title: "取消", face: .quiet, height: .small, action: cancel)
                ActionButton(title: "再试一次", face: .text, height: .small, action: primary)
            case .waiting(let text):
                WaveSpinner(size: 16)
                Text(text).font(.ui(13.5)).foregroundStyle(Palette.sub)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 6)
        .frame(minHeight: 48)
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 24, style: .circular))
    }

    /// 高低是真实音量。
    private var meterBars: some View {
        HStack(spacing: 3) {
            ForEach(0..<24, id: \.self) { index in
                let level = index < 24 - levels.count ? 0 : levels[index - (24 - levels.count)]
                Capsule().fill(Palette.teal).frame(width: 3, height: 4 + 16 * level)
            }
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }

    private func round(_ icon: Icon, fill: Bool) -> some View {
        LineIcon(icon, size: 19, weight: 2)
            .foregroundStyle(fill ? Palette.onFill : Palette.teal)
            .frame(width: 44, height: 36)
            .background(fill ? Palette.fill : Palette.mint, in: Capsule(style: .circular))
    }
}

/// 待办详情页常驻语音后续入口（不占用全局草稿）。
struct TaskFollowupVoiceBar: View {
    @ObservedObject var store: Store
    let entry: Entry
    @StateObject private var recorder = TaskFollowupRecorder()
    @State private var seconds: TimeInterval = 0
    @State private var levels: [Double] = []

    private var phase: VoiceBar.Phase {
        if recorder.isRecording { return .recording }
        if recorder.hasPendingDraft { return .failed(recorder.errorMessage ?? "没存好，录音还留着") }
        return .rest
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VoiceBar(phase: phase, seconds: seconds, levels: levels) {
                recorder.toggle(store: store, targetEntryId: entry.id) { newId in
                    store.open(newId)
                }
            } cancel: {
                recorder.cancel()
            }
            .disabled(store.storageError != nil)
            // 还没进录音状态时的提示（权限、无法开始）
            if !recorder.hasPendingDraft, let error = recorder.errorMessage, !error.isEmpty {
                Text(error).font(.ui(12)).foregroundStyle(Palette.rust)
            }
        }
        .task(id: recorder.isRecording) {
            seconds = 0
            levels = []
            while recorder.isRecording && !Task.isCancelled {
                let now = recorder.meter()
                seconds = now.seconds
                levels = Array((levels + [now.level]).suffix(24))
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .onAppear { recorder.restorePendingDraft(for: entry.id, in: store) }
        .onChange(of: entry.id) { _, newId in
            // 切换待办时取消尚未开始的授权请求；已录或待保存草稿不删除且保留原目标
            recorder.cancelPendingAuthorization()
            if (recorder.isRecording || recorder.hasPendingDraft),
               let bound = recorder.boundTargetId, bound != newId {
                recorder.errorMessage = "当前录音仍绑定原待办，请先保存或取消。"
            } else {
                recorder.restorePendingDraft(for: newId, in: store)
            }
        }
        .onDisappear {
            recorder.cancelPendingAuthorization()
            recorder.retainDraft()
        }
        .onChange(of: store.isActiveSpace) { _, active in
            if !active {
                recorder.cancelPendingAuthorization()
                recorder.retainDraft()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            recorder.retainDraft()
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
    @ObservedObject var store: Store
    let entry: Entry
    let proposal: VoiceProposal
    let onOpenTarget: (UUID) -> Void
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

    private var calendar: Calendar {
        TodoTime.calendar(proposal.afterState?.timezone ?? proposal.beforeState?.timezone ?? entry.timezone)
    }

    private func time(_ date: Date?) -> String? {
        date.map { TodoTime.headline($0, now: Date(), calendar: calendar) }
    }

    private var heading: String {
        if isConflict { return "信息有变" }
        return switch proposal.action {
        case "reschedule": "要改这一条吗"
        case "complete": "说的是做完了吗"
        default: actionLabel
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if proposal.targetItemId == nil, !proposal.candidateTargets.isEmpty {
                candidates
            } else {
                Text(heading)
                    .font(.ui(14, .semibold))
                    .foregroundStyle(isConflict ? Palette.rust : Palette.teal)
                    .accessibilityAddTraits(.isHeader)
                Text(targetTitle).font(.ui(15, .semibold))
                change
                if let explanation {
                    Text(explanation).font(.ui(12)).foregroundStyle(Palette.sub)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if let pendingHint {
                    Text(pendingHint).font(.ui(12)).foregroundStyle(Palette.dueInk)
                } else if !hasServerPreview {
                    Text("等待服务器预览后再确认。").font(.ui(12)).foregroundStyle(Palette.sub)
                }
                buttons.padding(.top, 6)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1).allowsHitTesting(false) }
    }

    @ViewBuilder private var candidates: some View {
        Text("想改哪一件？").font(.ui(14, .semibold)).foregroundStyle(Palette.teal).accessibilityAddTraits(.isHeader)
        ForEach(proposal.candidateTargets) { candidate in
            Button {
                store.selectVoiceProposalTarget(sourceId: entry.id, proposal: proposal, targetId: candidate.itemId)
            } label: {
                HStack(spacing: 12) {
                    KindTile(kind: .task, size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(candidate.title).font(.ui(14, .medium)).foregroundStyle(Palette.ink)
                        Text(candidate.reminderAt.map { TodoTime.headline($0, now: Date(), calendar: TodoTime.calendar(entry.timezone)) } ?? "没定时间")
                            .font(.ui(12.5)).foregroundStyle(Palette.sub)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .pointer(disabled: isPendingSync)
            .disabled(isPendingSync)
        }
        ActionButton(title: "都不是，只留录音", face: .quiet, height: .small) {
            store.rejectVoiceProposal(sourceId: entry.id, proposalId: proposal.id, reason: "都不是，只留录音")
        }
        .padding(.leading, -11)
        if let pendingHint { Text(pendingHint).font(.ui(12)).foregroundStyle(Palette.dueInk) }
    }

    @ViewBuilder private var change: some View {
        switch proposal.action {
        case "reschedule", "confirm_reminder":
            HStack(spacing: 12) {
                let before = time(proposal.beforeState?.remindAt)
                if let before {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("现在").font(.ui(12)).foregroundStyle(Palette.sub)
                        Text(before).font(.ui(20, .medium)).foregroundStyle(Palette.sub).strikethrough()
                    }
                    .accessibilityElement(children: .combine)
                    LineIcon(.right, size: 18, weight: 2).foregroundStyle(Palette.teal).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(before == nil ? "提醒时间" : "改成").font(.ui(12)).foregroundStyle(Palette.sub)
                    Text(time(proposal.afterState?.remindAt) ?? "需要重新选时间").font(.ui(20, .medium))
                }
                .accessibilityElement(children: .combine)
            }
        case "append_note": body("追加：\(proposal.afterState?.noteText ?? proposal.excerpt)")
        case "cancel_reminder": body("取消当前提醒，待办仍保留。")
        case "complete": body("完成后将撤销关联提醒，原录音和补充会保留。")
        case "pause": body("暂停后停止关联提醒，需要时可重新打开。")
        case "drop": body("放弃后停止关联提醒，原录音和补充会保留。")
        case "reopen": body("改为待完成，旧提醒不会自动恢复。")
        default: EmptyView()
        }
    }

    private func body(_ text: String) -> some View {
        Text(text).font(.ui(13)).foregroundStyle(Palette.body).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var explanation: String? {
        if isConflict { return (proposal.reason ?? "") + "请看一眼最新时间再决定。" }
        guard proposal.action == "reschedule" || proposal.action == "confirm_reminder" else { return nil }
        let said = proposal.excerpt.isEmpty ? "" : "你说的是「\(proposal.excerpt)」。"
        let old = proposal.beforeState?.remindAt.map { TodoTime.format($0, "HH:mm", calendar) }
        return said + (old.map { "确认前仍按 \($0) 提醒。" } ?? "确认前不会安排提醒。")
    }

    private var pendingHint: String? {
        switch proposal.localPendingAction {
        case "apply": "已保存意图，待同步（旧提醒可能仍会响起）。"
        case "select": "正在获取最新预览，确认暂不可用。"
        case .some: "正在同步拒绝决定…"
        case nil: nil
        }
    }

    private var buttons: some View {
        let expired = (proposal.action == "reschedule" || proposal.action == "confirm_reminder")
            && ((proposal.afterState?.remindAt ?? .distantPast) <= Date() || proposal.needsTimeInput)
        return TagFlow(spacing: 8) {
            ActionButton(title: isConflict ? "重新核对" : confirmLabel,
                         icon: isConflict ? .sync : .tick, face: .solid) {
                if isConflict {
                    // 冲突态“重新核对”只打开最新预览，不直接写入；用户再次明确确认才提交
                    reviewedRevision = proposal.revision
                } else {
                    store.applyVoiceProposal(sourceId: entry.id, proposal: proposal)
                }
            }
            .pointer(disabled: !isConflict && (expired || isPendingSync || !hasServerPreview))
            .disabled(!isConflict && (expired || isPendingSync || !hasServerPreview))
            ActionButton(title: isConflict ? "保留最新" : (proposal.action == "complete" ? "还没做完" : "保持原样"), face: .quiet) {
                store.rejectVoiceProposal(sourceId: entry.id, proposalId: proposal.id, reason: "保持原样")
            }
            .pointer(disabled: isPendingSync)
            .disabled(isPendingSync)
            if let target = proposal.targetItemId, target != entry.id {
                ActionButton(title: "查看原待办", face: .quiet) { onOpenTarget(target) }
            }
        }
    }
}
