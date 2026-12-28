import Foundation

/// 阻尼弹簧，参数照安卓 SeaSprings。
struct SeaSpring {
    var value: Double
    var velocity: Double
    var target: Double
    let damping: Double
    let stiffness: Double

    static func paper(from value: Double, velocity: Double, to target: Double) -> SeaSpring {
        SeaSpring(value: value, velocity: velocity, target: target, damping: 0.92, stiffness: 340)
    }

    static func bounce(from value: Double, velocity: Double, to target: Double) -> SeaSpring {
        SeaSpring(value: value, velocity: velocity, target: target, damping: 0.80, stiffness: 420)
    }

    /// 走 `dt` 秒；停稳返回 false。
    mutating func advance(_ dt: Double) -> Bool {
        var left = min(dt, 0.064)
        let c = 2 * damping * stiffness.squareRoot()
        while left > 0 {
            let step = min(left, 0.004)
            velocity += (-(value - target) * stiffness - velocity * c) * step
            value += velocity * step
            left -= step
        }
        if abs(value - target) < 0.5 && abs(velocity) < 8 {
            value = target
            velocity = 0
            return false
        }
        return true
    }
}

/// 首页海景的收起状态，照安卓 SeaCollapseState。停靠只有展开、收起两种；过行程三分之一就自动走完。
/// `delta` 与 `velocity` 正数都是收起方向。
struct SeaCollapse {
    enum Mode: Equatable { case rest, drag, auto, bounce }

    static let commitFraction = 1.0 / 3
    static let slop = 12.0
    private static let maxVelocity = 6000.0

    private(set) var collapsed = false
    private(set) var offset = 0.0
    private(set) var maxOffset = 0.0
    private(set) var mode = Mode.rest
    private var spring: SeaSpring?
    private var dragFrom = 0.0
    /// 过线时还差的路程：同方向的位移先记在这里，多出来的交给列表。
    private var room = 0.0
    var reducedMotion = false

    var progress: Double { maxOffset > 0.5 ? min(max(offset / maxOffset, 0), 1) : 0 }
    var idle: Bool { mode == .rest }
    var animating: Bool { spring != nil }
    private var end: Double { collapsed ? maxOffset : 0 }
    private var lineSpan: Double { maxOffset * Self.commitFraction }
    private var distance: Double { collapsed ? maxOffset - offset : offset }

    mutating func setMax(_ value: Double) {
        let clean = max(value, 0)
        guard clean != maxOffset else { return }
        let first = maxOffset <= 0.5
        maxOffset = clean
        switch mode {
        case .rest: offset = end
        case .drag: offset = first ? end : min(max(offset, 0), clean)
        case .auto, .bounce:
            if var current = spring {
                current.target = end
                spring = current
            }
        }
    }

    /// 立即停到当前停靠端。
    mutating func snap() {
        spring = nil
        mode = .rest
        room = 0
        dragFrom = 0
        offset = end
    }

    mutating func gestureStart() { room = 0 }

    /// 手指推动 `delta`。返回吃掉的量（与 `delta` 同号）和这一下是否过线。
    mutating func drag(_ delta: Double, velocity: Double = 0) -> (consumed: Double, committed: Bool) {
        guard maxOffset > 0, delta != 0 else { return (0, false) }
        let towardCollapsed = delta > 0
        switch mode {
        case .auto:
            if towardCollapsed == collapsed {
                // 展开途中继续下拉整段吃掉；收起途中继续上推，走完剩下的路程后交给列表。
                if !collapsed { return (delta, false) }
                let used = min(delta, room)
                room -= used
                return (used, false)
            }
            // 反向拖：接住纸面，过线再折返。
            spring = nil
            room = 0
            mode = .drag
            dragFrom = max(0, distance)
        case .bounce:
            spring = nil
            mode = .drag
        case .rest:
            if towardCollapsed == collapsed {
                let used = towardCollapsed ? min(delta, room) : 0
                room -= used
                return (used, false)
            }
            room = 0
            dragFrom = 0
            mode = .drag
        case .drag:
            break
        }
        let next = min(max(offset + delta, 0), maxOffset)
        let used = next - offset
        offset = next
        let gone = distance
        dragFrom = min(dragFrom, max(0, gone))
        if gone >= lineSpan - 0.5 && gone - dragFrom >= min(Self.slop, lineSpan - 0.5) {
            commit(velocity)
            return (used, true)
        }
        return (used, false)
    }

    private mutating func commit(_ velocity: Double) {
        collapsed.toggle()
        if reducedMotion {
            let left = abs(end - offset)
            snap()
            room = left
            return
        }
        mode = .auto
        room = abs(end - offset)
        dragFrom = 0
        let speed = min(max(velocity, -Self.maxVelocity), Self.maxVelocity)
        spring = .paper(from: offset, velocity: speed, to: end)
    }

    /// 松手：没过线就带着手指速度弹回停靠端。返回是否在弹回。
    @discardableResult
    mutating func release(velocity: Double = 0) -> Bool {
        guard mode == .drag else { return false }
        if reducedMotion || abs(offset - end) < 0.5 {
            snap()
            return false
        }
        mode = .bounce
        spring = .bounce(from: offset, velocity: min(max(velocity, -Self.maxVelocity), Self.maxVelocity), to: end)
        return true
    }

    /// 走一帧；返回是否还在动。
    @discardableResult
    mutating func advance(_ dt: Double) -> Bool {
        guard var current = spring else { return false }
        if current.advance(dt) {
            spring = current
            offset = min(max(current.value, 0), maxOffset)
            return true
        }
        spring = nil
        mode = .rest
        room = 0
        dragFrom = 0
        offset = end
        return false
    }

    /// 无手势时直接切换停靠端（读屏动作用）。
    mutating func settle(collapsed target: Bool) {
        collapsed = target
        snap()
    }
}

/// 列表到顶且海景展开后继续下拉进搜索。
enum PullSearch {
    static let trigger = 68.0
    static let max = 108.0

    static func damped(_ raw: Double) -> Double {
        raw <= 0 ? 0 : min(max * (1 - exp(-raw / 120)), max)
    }

    static func ready(_ raw: Double) -> Bool { damped(raw) >= trigger }
}

/// 一次竖向手指位移怎么分给下拉搜索、海景和列表。
struct SeaScrollSplit: Equatable {
    /// 列表顶部往下的偏移，0 是顶。
    var list: Double
    /// 下拉搜索的原始距离。
    var pull: Double
    var committed = false

    /// `delta` 正数是手指上推。`listMax` 是列表能滚到的最远处。
    static func apply(_ delta: Double, velocity: Double, sea: inout SeaCollapse, list: Double, pull: Double,
                      listMax: Double, canPull: Bool) -> SeaScrollSplit {
        var out = SeaScrollSplit(list: list, pull: pull)
        var rest = delta

        // 1. 先收回已经拉出的下拉距离。
        if rest > 0 && out.pull > 0 {
            let used = min(rest, out.pull)
            out.pull -= used
            rest -= used
        }
        guard rest != 0 else { return out }

        if rest > 0 {
            // 2. 上推先给海景，余下的滚列表。
            let step = sea.drag(rest, velocity: velocity)
            out.committed = step.committed
            rest -= step.consumed
            if step.committed { return out }
        } else if sea.mode == .drag || (sea.mode == .auto && !sea.collapsed) {
            // 3. 海景正在跟手或正在展开，抢在列表前面。
            let step = sea.drag(rest, velocity: velocity)
            out.committed = step.committed
            return out
        }

        if rest > 0 {
            var next = out.list + rest
            // 滚过底部越拽越沉。
            if next > listMax { next = max(out.list, listMax) + (next - max(out.list, listMax)) * 0.4 }
            out.list = next
            return out
        }

        // 4. 下滑先滚到顶。
        let scrolled = min(-rest, max(out.list, 0))
        out.list -= scrolled
        rest += scrolled
        guard rest < 0 else { return out }

        // 5. 到顶后放出海景。
        if sea.collapsed || sea.offset > 0 {
            let step = sea.drag(rest, velocity: velocity)
            out.committed = step.committed
            return out
        }
        // 6. 海景全开后继续下拉才进搜索。
        if canPull { out.pull = min(out.pull - rest, 320) }
        return out
    }
}
