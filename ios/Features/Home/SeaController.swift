import Observation
import QuartzCore
import SwiftUI
import UIKit

/// 收起状态的可观察外壳：手势喂进来，弹簧用显示链接走完。
@MainActor
@Observable
final class SeaController {
    private(set) var collapse = SeaCollapse()
    /// 下拉搜索的原始距离。
    private(set) var pull = 0.0

    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var proxy: SeaLinkProxy?
    @ObservationIgnored private var lastTime: CFTimeInterval = 0
    @ObservationIgnored private var pullReadySent = false
    /// 分页列表据此挪第一行和底部留白，不走 SwiftUI 刷新。
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onOpenSearch: (() -> Void)?
    /// 浮标按纸面速度歪一下。
    @ObservationIgnored var onPaperMove: ((CGFloat) -> Void)?

    var offset: CGFloat { collapse.offset }
    var progress: Double { collapse.progress }
    var collapsed: Bool { collapse.collapsed }
    var damped: CGFloat { PullSearch.damped(pull) }

    private func moved() {
        onChange?()
        onPaperMove?(offset)
    }

    private func changed() {
        moved()
        if collapse.animating { startLink() }
    }

    func setMax(_ value: CGFloat) {
        guard abs(Double(value) - collapse.maxOffset) > 0.5 else { return }
        collapse.setMax(value)
        changed()
    }

    func setReducedMotion(_ value: Bool) {
        guard value != collapse.reducedMotion else { return }
        collapse.reducedMotion = value
        if value { snap() }
    }

    func snap() {
        stopLink()
        collapse.snap()
        pull = 0
        moved()
    }

    func gestureStart() {
        collapse.gestureStart()
        pullReadySent = false
    }

    /// 列表里的一下竖向位移。
    func scroll(_ delta: Double, velocity: Double, list: Double, listMax: Double, canPull: Bool) -> SeaScrollSplit {
        let split = SeaScrollSplit.apply(delta, velocity: velocity, sea: &collapse, list: list, pull: pull,
                                         listMax: listMax, canPull: canPull)
        pull = split.pull
        if split.committed { haptic(.light) }
        if PullSearch.ready(pull) {
            if !pullReadySent {
                pullReadySent = true
                haptic(.medium)
            }
        } else {
            pullReadySent = false
        }
        changed()
        return split
    }

    /// 海面上直接拖（不经过列表）。
    func dragHeader(_ delta: Double, velocity: Double) {
        if collapse.drag(delta, velocity: velocity).committed { haptic(.light) }
        changed()
    }

    /// 松手。返回 true 表示这次手势的惯性不要再推列表。
    @discardableResult
    func release(velocity: Double) -> Bool {
        var swallow = false
        if collapse.mode == .drag {
            collapse.release(velocity: velocity)
            swallow = true
        }
        if pull > 0 {
            swallow = true
            let open = PullSearch.ready(pull)
            withAnimation(.easeOut(duration: 0.2)) { pull = 0 }
            if open { onOpenSearch?() }
        }
        changed()
        return swallow
    }

    /// 读屏和「回到顶部」这类无手势操作。
    func settle(collapsed: Bool) {
        stopLink()
        collapse.settle(collapsed: collapsed)
        moved()
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    private func startLink() {
        guard link == nil else { return }
        let proxy = SeaLinkProxy { [weak self] time in
            guard let self else { return false }
            self.tick(time)
            return true
        }
        let link = CADisplayLink(target: proxy, selector: #selector(SeaLinkProxy.step(_:)))
        link.add(to: .main, forMode: .common)
        self.proxy = proxy
        self.link = link
        lastTime = 0
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        proxy = nil
    }

    private func tick(_ time: CFTimeInterval) {
        // 第一帧就推进一步，过线那一刻不停顿。
        let elapsed = lastTime == 0 ? 1.0 / 60 : time - lastTime
        lastTime = time
        if !collapse.advance(elapsed) { stopLink() }
        moved()
    }
}

private final class SeaLinkProxy: NSObject {
    private let onFrame: @MainActor (CFTimeInterval) -> Bool
    init(_ onFrame: @escaping @MainActor (CFTimeInterval) -> Bool) { self.onFrame = onFrame }

    @objc func step(_ link: CADisplayLink) {
        let time = link.timestamp
        if !MainActor.assumeIsolated({ onFrame(time) }) { link.invalidate() }
    }
}
