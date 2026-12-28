import AVFoundation
import SwiftUI
import UIKit

extension Microphone {
    static var system: Microphone {
        Microphone(
            declared: Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil,
            access: {
                switch AVAudioApplication.shared.recordPermission {
                case .granted: .granted
                case .denied: .denied
                default: .undetermined
                }
            },
            request: { await AVAudioApplication.requestRecordPermission() })
    }
}

@MainActor private func buzz(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
    UIImpactFeedbackGenerator(style: style).impactOccurred()
}

/// 点一下是 `onTap`；按住超过 150 毫秒开始录，手指怎么走交给录音器判定。
/// `immediate` 给麦克风按钮：手指一碰就开麦，220 毫秒只用来分清点一下（接着录）和按住（松手收下）。
/// 手势挂在原地，面板盖上来也不会打断。
private struct HoldToRecord: ViewModifier {
    let recorder: VoiceRecorder
    let immediate: Bool
    let onTap: () -> Void

    private enum Phase { case idle, waiting, pressing, holding, spent }

    @State private var phase = Phase.idle
    @State private var timer: Task<Void, Never>?
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            // 手指一落下就有回应，不用等到开录。
            .opacity(touching ? 0.6 : 1)
            .scaleEffect(touching && !reduceMotion ? 0.95 : 1)
            .animation(.easeOut(duration: 0.1), value: touching)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($touching) { _, state, _ in state = true }
                .onChanged { value in
                    switch phase {
                    case .idle where immediate:
                        guard recorder.start(.hold) else {
                            phase = .spent
                            break
                        }
                        // 手指一落下就震：等麦克风开好再震，会觉得按了没反应。开好后 `live` 再震一次。
                        buzz(.light)
                        phase = .pressing
                        timer = Task {
                            try? await Task.sleep(for: .milliseconds(220))
                            if !Task.isCancelled, phase == .pressing { phase = .holding }
                        }
                    case .idle:
                        phase = .waiting
                        timer = Task {
                            try? await Task.sleep(for: .milliseconds(150))
                            guard !Task.isCancelled, phase == .waiting else { return }
                            if recorder.start(.hold) {
                                phase = .holding
                                buzz(.medium)
                            } else {
                                phase = .spent
                            }
                        }
                    case .waiting:
                        // 划走了就不是点，也不是按住。
                        if abs(value.translation.width) > 24 || abs(value.translation.height) > 24 {
                            timer?.cancel()
                            phase = .spent
                        }
                    case .pressing:
                        // 刚按下就划走：是误碰，不留。
                        if abs(value.translation.width) > 24 || abs(value.translation.height) > 24 {
                            timer?.cancel()
                            phase = .spent
                            recorder.end(.cancel)
                        }
                    case .holding:
                        if recorder.drag(left: -value.translation.width, up: -value.translation.height) { buzz(.light) }
                    case .spent:
                        break
                    }
                }
                .onEnded { _ in
                    timer?.cancel()
                    if phase == .waiting { onTap() }
                    if phase == .pressing { recorder.latch() }
                    if phase == .holding {
                        recorder.release()
                        buzz(.light)
                    }
                    phase = .idle
                })
            // 麦克风真开起来时震一下：可以说了。
            .onChange(of: recorder.session?.live == true) { _, live in if live && immediate { buzz(.medium) } }
            // 系统打断手势时没有 onEnded：照当时的选择收下，不丢。
            .onChange(of: touching) { _, value in
                guard !value else { return }
                Task {
                    guard !touching, phase != .idle else { return }
                    timer?.cancel()
                    if phase == .holding { recorder.keep() }
                    if phase == .pressing { recorder.end(.cancel) }
                    phase = .idle
                }
            }
    }
}

extension View {
    func holdToRecord(_ recorder: VoiceRecorder, immediate: Bool = false, onTap: @escaping () -> Void) -> some View {
        modifier(HoldToRecord(recorder: recorder, immediate: immediate, onTap: onTap))
    }
}

/// 录音面板：按住时只看不点，点开录的有三个按钮。
struct VoicePanel: View {
    let recorder: VoiceRecorder
    let session: VoiceRecorder.Session
    /// 只存着的原因；能选或没连服务器时是 nil。
    var storageReason: String?
    /// 录完直接发到对话，不收成记录。
    var sends = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState(for: .voiceOver) private var readingExplanation: Bool

    private var gesture: VoiceGesture { session.gesture }
    private var held: Bool { session.mode == .hold }

    private var explanation: (title: String, detail: String) {
        if held && gesture.cancelling { return ("松手就不留这段录音", "滑回来继续录") }
        if sends {
            return (held ? "松手发到对话，上滑取消" : "说完点一下就发送", "发到这条记录的对话")
        }
        if !held {
            return gesture.offersChoice ? ("说完点一下就收下", "两个都会存好，只差要不要思考")
                : ("说完点一下就收下", storageReason ?? "录音先存在这台手机上")
        }
        guard gesture.offersChoice else { return ("松手收下，上滑取消", storageReason ?? "录音先存在这台手机上") }
        return gesture.saveOnly ? ("松手收下，只存着", "滑回去，又会主动思考")
            : ("松手收下，会主动思考", "左滑到「只存着」，这条就不多想")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle().fill(Tide.rust).frame(width: 9, height: 9)
                Text(held && gesture.cancelling ? "松开取消" : session.live ? "正在听" : "正在打开麦克风").tideFont(15, .semibold).foregroundStyle(Tide.ink)
                Spacer()
                Num(HomeList.duration(session.elapsed), size: 18).foregroundStyle(Tide.ink)
                    .accessibilityLabel("已录 \(Int(session.elapsed)) 秒")
            }
            waveform
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if gesture.offersChoice && !(held && (gesture.saveOnly || gesture.cancelling)) {
                        TideIcon(.spark, size: 15).foregroundStyle(Tide.teal)
                    }
                    Text(explanation.title).tideFont(15, .semibold)
                        .foregroundStyle(held && gesture.cancelling ? Tide.rust : Tide.ink)
                }
                Text(explanation.detail).tideFont(13.5).foregroundStyle(Tide.sub)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("voice.explanation")
            .accessibilityFocused($readingExplanation)
            if held { track } else { buttons }
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: Tide.paperRadius, topTrailingRadius: Tide.paperRadius, style: .continuous)
                .fill(Tide.raised)
                .shadow(color: .black.opacity(0.14), radius: 16, y: -2)
                .ignoresSafeArea(edges: [.bottom, .horizontal])
        )
        .dynamicTypeSize(...(held ? DynamicTypeSize.accessibility2 : .accessibility5))
        .allowsHitTesting(!held)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { recorder.end(.cancel) }
        .task {
            guard UIAccessibility.isVoiceOverRunning else { return }
            await Task.yield()
            if !Task.isCancelled { readingExplanation = true }
        }
        .onChange(of: explanation.title) { _, title in
            UIAccessibility.post(notification: .announcement, argument: title)
        }
    }

    private var waveform: some View {
        HStack(spacing: 3) {
            ForEach(Array(session.levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(held && gesture.cancelling ? Tide.rust.opacity(0.5) : Tide.teal)
                    // 说话时的振幅多在 0.3 以下，开方以后看得出起伏。
                    .frame(width: 4, height: 4 + min(1, CGFloat(level.squareRoot()) * 1.5) * 34)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 40)
        .accessibilityHidden(true)
    }

    private var track: some View {
        HStack(spacing: 10) {
            Text("↑ 上滑取消").tideFont(13.5).foregroundStyle(gesture.cancelling ? Tide.rust : Tide.sub)
                .opacity(gesture.cancelling ? 0.35 : 1)
            Spacer(minLength: 0)
            ZStack(alignment: gesture.saveOnly ? .leading : .trailing) {
                if gesture.offersChoice {
                    Capsule().fill(Tide.field).frame(width: 190, height: 72)
                    Text(gesture.saveOnly ? "想一想" : "只存着")
                        .tideFont(14, .medium)
                        .foregroundStyle(Tide.sub)
                        .padding(.horizontal, 26)
                        .frame(width: 190, height: 72, alignment: gesture.saveOnly ? .trailing : .leading)
                        .opacity(gesture.cancelling ? 0.35 : 1)
                }
                ZStack {
                    Circle().fill(Tide.mint)
                        .frame(width: 72, height: 72)
                        .scaleEffect(1 + min(0.22, CGFloat((session.levels.last ?? 0).squareRoot()) * 0.3))
                    Circle().fill(gesture.cancelling ? Tide.toastErr : Tide.fill).frame(width: 64, height: 64)
                    TideIcon(gesture.cancelling ? .cancel : gesture.saveOnly || !gesture.offersChoice ? .tick : .spark,
                             size: 26, weight: 2.2)
                        .foregroundStyle(Tide.onFill)
                }
                .frame(width: 72, height: 72)
            }
            .animation(.easeOut(duration: 0.16), value: gesture.saveOnly)
        }
        .frame(height: 88)
        .accessibilityHidden(true)
    }

    private var buttons: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Button { recorder.end(.cancel) } label: {
                Text("取消").tideFont(15, .medium).foregroundStyle(Tide.rust)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 56, minHeight: 52)
            }
            .buttonStyle(TidePressStyle())
            .accessibilityIdentifier("voice.cancel")
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if gesture.offersChoice {
                TidePill(title: "只存着", primary: false, minHeight: 52) { recorder.end(.saveOnly) }
                    .accessibilityIdentifier("voice.saveOnly")
                TidePill(title: "收下并思考", glyph: .spark, minHeight: 52) { recorder.end(.think) }
                    .accessibilityIdentifier("voice.think")
            } else {
                TidePill(title: sends ? "发送" : "收下", glyph: .tick, minHeight: 52) { recorder.end(.saveOnly) }
                    .accessibilityIdentifier("voice.save")
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// 开麦之前的说明：准备录音、第一次要权限、权限关着。
struct VoicePromptSheet: View {
    let recorder: VoiceRecorder
    /// 「改用打字」。
    let type: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let prompt = recorder.prompt ?? .prepare
        let title = switch prompt {
        case .prepare: "准备录音"
        case .explain: "需要麦克风权限"
        case .denied: "麦克风权限关着"
        }
        let detail = switch prompt {
        case .prepare: "点「开始录音」才会打开麦克风。录音先存在这台手机上。"
        case .explain: "开启后，按住说话就能录音。\n不方便开麦时，也可以直接打字。"
        case .denied: "去系统设置里打开麦克风，或者先写一句。"
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TideState(glyph: .mic, title: title, detail: detail)
                switch prompt {
                case .prepare:
                    TidePill(title: "开始录音", glyph: .mic, fullWidth: true) { recorder.start(.tap) }
                        .accessibilityIdentifier("voice.start")
                case .explain:
                    TidePill(title: "开启麦克风", fullWidth: true) { Task { await recorder.allow() } }
                        .accessibilityIdentifier("voice.allow")
                case .denied:
                    TidePill(title: "去设置", fullWidth: true) {
                        recorder.prompt = nil
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                TidePill(title: "改用打字", primary: false, fullWidth: true) {
                    recorder.prompt = nil
                    type()
                }
                .accessibilityIdentifier("voice.type")
            }
            .padding(Tide.pageMargin)
            .padding(.top, 6)
        }
        .background(Tide.raised.ignoresSafeArea())
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
