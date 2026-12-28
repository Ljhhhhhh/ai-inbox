import SwiftUI
import UIKit

/// 纸面顶部的类型行。当前项下面一道两折小潮线，跟着左右滑动移动。
struct HomeTypeTabs: View {
    @Binding var selected: HomeTab
    let position: PagerPosition
    @State private var centers: [HomeTab: CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(HomeTab.allCases, id: \.self) { tab in
                        Button { selected = tab } label: {
                            Text(tab.title)
                                .tideFont(17, tab == selected ? .semibold : .regular)
                                .foregroundStyle(tab == selected ? Tide.ink : Tide.sub)
                                .padding(.horizontal, 8)
                                .padding(.top, 8)
                                .padding(.bottom, 12)
                                .frame(minWidth: 48, minHeight: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("tabs")).midX } action: { centers[tab] = $0 }
                        .accessibilityAddTraits(tab == selected ? .isSelected : [])
                        .accessibilityIdentifier("home.tab.\(tab.rawValue)")
                        .id(tab)
                    }
                }
                .padding(.horizontal, 12)
                .coordinateSpace(name: "tabs")
                .overlay(alignment: .topLeading) { TideUnderline(position: position, centers: centers) }
            }
            .accessibilityIdentifier("home.tabs")
            .onChange(of: selected) { _, tab in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { reader.scrollTo(tab) }
            }
        }
    }
}

private struct TideUnderline: View {
    let position: PagerPosition
    let centers: [HomeTab: CGFloat]

    var body: some View {
        GeometryReader { proxy in
            let value = min(max(position.value, 0), CGFloat(HomeTab.allCases.count - 1))
            let left = HomeTab(rawValue: Int(value)) ?? .all
            let right = HomeTab(rawValue: min(Int(value) + 1, HomeTab.allCases.count - 1)) ?? left
            if let from = centers[left], let to = centers[right] {
                Path { path in
                    let x = from + (to - from) * (value - value.rounded(.down)) - 10
                    let y = proxy.size.height - 6
                    path.move(to: CGPoint(x: x, y: y))
                    path.addQuadCurve(to: CGPoint(x: x + 10, y: y), control: CGPoint(x: x + 5, y: y - 5))
                    path.addQuadCurve(to: CGPoint(x: x + 20, y: y), control: CGPoint(x: x + 15, y: y + 5))
                }
                .stroke(Tide.teal, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 列表到顶后继续下拉时露出的提示。
struct PullSearchBanner: View {
    let sea: SeaController

    var body: some View {
        let damped = sea.damped
        if damped > 2 {
            let ready = PullSearch.ready(sea.pull)
            HStack(spacing: 6) {
                TideIcon(.search, size: 14)
                Text(ready ? "松手查找" : "继续下拉查找").tideFont(13, ready ? .semibold : .regular).lineLimit(1)
            }
            .foregroundStyle(ready ? Tide.teal : Tide.sub)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(ready ? Tide.mint : Tide.field, in: Capsule())
            .opacity(min(max((damped / PullSearch.trigger - 0.1) / 0.5, 0), 1))
            .frame(maxWidth: .infinity)
            .frame(height: min(damped * 0.72, 64))
            .clipped()
            .accessibilityHidden(true)
        }
    }
}

enum ComposerFocus: Hashable { case write, attachments, voice }

/// 收起态输入条：高 58。整条点开写字；能录音时右端是声波键，按住它或中间都能录。
struct ComposerBar: View {
    let model: HomeModel
    var recorder: VoiceRecorder?
    let focus: AccessibilityFocusState<ComposerFocus?>.Binding
    let onOpen: () -> Void
    /// 左边的「＋」：点开写字面板并展开附件来处。
    var onAdd: () -> Void = {}

    private var draftLine: String {
        model.draft.text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            ?? HomeList.attachmentTitle(model.draft.attachments) ?? ""
    }

    private var voice: VoiceRecorder? { recorder.flatMap { $0.isAvailable ? $0 : nil } }

    var body: some View {
        let line = draftLine
        HStack(spacing: 4) {
            if model.media != nil {
                Button(action: onAdd) {
                    TideIcon(.plus, size: 22).foregroundStyle(Tide.teal).frame(width: 48, height: 46)
                }
                .buttonStyle(TidePressStyle(shape: AnyShape(Circle())))
                .accessibilityLabel("添加照片或文件")
                .accessibilityIdentifier("composer.add")
                .accessibilityFocused(focus, equals: .attachments)
            }
            input(line)
            key
        }
        .padding(.leading, model.media == nil ? 20 : 6)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 58)
        .background(Tide.raised, in: Capsule())
        .overlay(Capsule().stroke(Tide.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .disabled(model.phase != .ready)
    }

    @ViewBuilder private func input(_ line: String) -> some View {
        let text = Text(line.isEmpty ? "记一句，或贴链接" : line)
            .tideFont(15.5)
            .foregroundStyle(line.isEmpty ? Tide.hint : Tide.ink)
            .lineLimit(line.isEmpty ? 2 : 1)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        let label = line.isEmpty ? "记一句，或贴链接" : "没写完：\(line)。点一下接着写"
        if let voice {
            text.holdToRecord(voice, onTap: onOpen)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpen() }
                .accessibilityIdentifier("composer.open")
                .accessibilityFocused(focus, equals: .write)
        } else {
            Button(action: onOpen) { text.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityIdentifier("composer.open")
                .accessibilityFocused(focus, equals: .write)
        }
    }

    @ViewBuilder private var key: some View {
        let face = TideIcon(voice == nil ? .pen : .voice, size: 22)
            .foregroundStyle(Tide.onFill)
            .frame(width: 60, height: 46)
            .background(Tide.fill, in: Capsule())
        if let voice {
            face.holdToRecord(voice, immediate: true) { voice.start(.tap) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("录音记一条")
                .accessibilityHint("点一下开始录，按住说话松手收下")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { voice.start(.tap) }
                .accessibilityIdentifier("composer.voice")
                .accessibilityFocused(focus, equals: .voice)
        } else {
            Button(action: onOpen) { face }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
        }
    }
}

/// 回执。停 4 秒；开着读屏时停得更久，并给关闭按钮。
struct ToastView: View {
    let toast: HomeToast
    let onUndo: () -> Void
    let onClose: () -> Void
    /// 语音回执上的「不用想」「想一想」。
    var onChangeReflection: (() -> Void)?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isError = toast.action == .error
        let glyph: TideGlyph = isError ? .close : toast.reflection == .requestReflection ? .spark : .tick
        let choice = toast.reflection != nil && onChangeReflection != nil
        // 放大字号时按钮换到下一行。
        let stacked = choice && typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 2)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            HStack(spacing: 10) {
                TideIcon(glyph, size: 18, weight: 2.4).foregroundStyle(isError ? .white : Tide.toastAct)
                VStack(alignment: .leading, spacing: 2) {
                    Text(toast.title).tideFont(14.5, .semibold).foregroundStyle(.white)
                    if let detail = toast.detail {
                        Text(detail).tideFont(12.5).foregroundStyle(.white.opacity(0.86))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 6) {
                if choice, let onChangeReflection {
                    action(toast.reflection == .saveOnly ? "想一想" : "不用想", "toast.reflection", onChangeReflection)
                }
                if toast.undoID != nil { action("撤销", "toast.undo", onUndo) }
                if voiceOver || isError {
                    Button(action: onClose) {
                        TideIcon(.close, size: 16).foregroundStyle(.white).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭提示")
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 52)
        .background(isError ? Tide.toastErr : Tide.toast, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, 14)
        .accessibilityElement(children: .contain)
        .task(id: toast.id) {
            UIAccessibility.post(notification: .announcement,
                                 argument: [toast.title, toast.detail].compactMap { $0 }.joined(separator: "，"))
            // 带撤销的回执跟着撤销期走，读屏和推迟通知给的期限更长。
            let left = toast.undoUntil?.timeIntervalSinceNow ?? 0
            try? await Task.sleep(for: .seconds(max(voiceOver ? 20 : 4, min(left, 20))))
            if !Task.isCancelled { onClose() }
        }
    }

    private func action(_ title: String, _ identifier: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).tideFont(14.5, .semibold).foregroundStyle(Tide.toastAct)
                .frame(minWidth: 48, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// 收下以后飞进第一行的圆点，曲线照安卓 `flyDotFrameAt`。
struct FlyingDot: Equatable, Identifiable {
    let id = UUID()
    let from: CGPoint
    let to: CGPoint
    let start = Date()

    static let total = 0.62
    static let land = 0.53

    struct Frame { let center: CGPoint; let scale: CGFloat; let alpha: Double }

    func frame(at elapsed: TimeInterval) -> Frame {
        let ms = min(max(elapsed, 0), Self.total) * 1000
        func ease(_ t: Double) -> Double { 1 - pow(1 - t, 3) }
        func mix(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat { a + (b - a) * t }
        let lift: CGFloat = 40
        let top = CGPoint(x: mix(from.x, to.x, 0.14), y: min(from.y, to.y + lift) - lift)
        if ms <= 230 {
            let t = ease(ms / 230)
            return Frame(center: CGPoint(x: mix(from.x, top.x, t), y: mix(from.y, top.y, t)), scale: 1 - 0.18 * t, alpha: 1)
        }
        if ms <= 530 {
            let t = ease((ms - 230) / 300), inv = 1 - t
            let control = CGPoint(x: (top.x + to.x) / 2, y: min(top.y, to.y) - lift * 0.35)
            return Frame(center: CGPoint(x: inv * inv * top.x + 2 * inv * t * control.x + t * t * to.x,
                                         y: inv * inv * top.y + 2 * inv * t * control.y + t * t * to.y),
                         scale: 0.82 + 0.23 * t, alpha: 1)
        }
        let t = ease((ms - 530) / 90)
        return Frame(center: to, scale: 1.05 - 0.05 * t, alpha: 1 - t)
    }
}

struct FlyingDotView: View {
    let dot: FlyingDot
    let glyph: TideGlyph

    var body: some View {
        TimelineView(.animation) { timeline in
            let frame = dot.frame(at: timeline.date.timeIntervalSince(dot.start))
            TideIcon(glyph, size: 22)
                .foregroundStyle(Tide.onFill)
                .frame(width: 44, height: 44)
                .background(Tide.fill, in: Circle())
                .scaleEffect(frame.scale)
                .opacity(frame.alpha)
                .position(frame.center)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
