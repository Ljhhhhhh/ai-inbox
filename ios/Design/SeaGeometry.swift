import CoreGraphics

// 海景的几何和首页海面的高矮。只有算数，逻辑测试直接编译这个文件。

enum SeaGeometry {
    static let paperTopDesignY: CGFloat = 346
    static let horizonDesignY: CGFloat = 282

    /// 灯塔尖的设计稿 y，和岬角缩放时不动的点（右岸水线）。
    static let towerTopDesignY: CGFloat = 144
    static let coastAnchor = CGPoint(x: 412, y: 283)
    static let sunCenter = CGPoint(x: 281, y: 209)
    static let moonCenter = CGPoint(x: 288, y: 197)

    /// 画布再宽（Duo 内屏）就不按宽度放大了：画按手机那么宽、靠右放，左边空出来的海面镜像接上，
    /// 灯塔和日头才露得全。门槛高过最大的 iPhone（440）和 Duo 外屏（466），它们的画法不变。
    static let widestFitted: CGFloat = 480
    static let wideArtWidth: CGFloat = 390

    /// 画布里那幅画占多宽。
    static func artWidth(_ width: CGFloat) -> CGFloat { width > widestFitted ? wideArtWidth : width }

    /// 那幅画的左边缘。内屏的状态图标和返回键竖在右侧，画让开系统占的这一条 `side`，不被它们压住。
    static func artOrigin(_ width: CGFloat, side: CGFloat) -> CGFloat {
        width > widestFitted ? width - wideArtWidth - max(0, side) : 0
    }

    /// 矮海面上灯塔会顶进右上角按钮：让岬角、灯塔、日月一起贴着右岸缩小，灯塔尖停在 `clearTop` 以下。
    /// 放得下时是 1，和安卓同一张画。
    static func coastScale(height: CGFloat, width: CGFloat, clearTop: CGFloat) -> CGFloat {
        let scale = artWidth(width) / 412
        guard scale > 0 else { return 1 }
        let anchorY = height - (390 - coastAnchor.y) * scale
        let room = (anchorY - clearTop) / scale
        return min(1, max(0.5, room / (coastAnchor.y - towerTopDesignY)))
    }

    /// 定高的海景往两边加宽 `bleed` 后画按比例变大：画布加高这么多再从底下裁掉，天和日头留在原处。
    /// `width` 是加宽以后的整个画布；宽屏上画不再变大，也就不用加高。
    static func bleedDepth(_ bleed: CGFloat, width: CGFloat) -> CGFloat { width > widestFitted ? 0 : bleed * 390 / 412 }

    /// 让设计稿 y=346 正好落在 `paperTop` 上的海景容器高度。
    static func height(paperTop: CGFloat, width: CGFloat) -> CGFloat {
        paperTop + artWidth(width) * (390 - paperTopDesignY) / 412
    }
}

/// 首页海面的高矮和帆船去留。纵向都从安全区顶算起，单位 pt。
enum SeaLayout {
    /// 有要紧事和没事时纸面上沿的基准（同安卓的 291 / 206 减 36 状态栏）。
    static let tall: CGFloat = 255
    static let quiet: CGFloat = 170
    /// 矮海面时海景多往下垫在纸面后面这么多，同安卓。
    static let quietExtra: CGFloat = 28
    static let boatTopDesignY: CGFloat = 273
    /// 帆船不画时停到屏幕左边外面的位移（设计稿单位）。
    static let boatAway: CGFloat = -170
    static let topBar: CGFloat = 52

    /// 帆船不画时的位移（pt）。
    static func boatHidden(width: CGFloat, side: CGFloat) -> CGFloat {
        boatAway * SeaGeometry.artWidth(width) / 412 - SeaGeometry.artOrigin(width, side: side)
    }

    /// 纸面上沿。`headlineBottom` 是海面文字块实测的下沿：有事时纸面不压到按钮，宽屏上画按比例变高，
    /// 纸面也跟着下移到灯塔整个露在顶栏下面；没事时整段字停在海平线以上，灯塔缩小而不撑高海面。
    static func rest(quiet isQuiet: Bool, headlineBottom: CGFloat, width: CGFloat) -> CGFloat {
        let scale = SeaGeometry.artWidth(width) / 412
        let seaBand = (SeaGeometry.paperTopDesignY - SeaGeometry.horizonDesignY) * scale
        let lighthouse = topBar + (SeaGeometry.paperTopDesignY - SeaGeometry.towerTopDesignY) * scale
        let needed = isQuiet ? headlineBottom + 4 + seaBand - quietExtra : max(headlineBottom + 14, lighthouse)
        return max(isQuiet ? quiet : tall, needed).rounded(.up)
    }

    /// 帆船只在空白首页和「都完成了」时画；「都完成了」里字或撤销按钮伸到桅杆那么低时也不画。
    static func showsBoat(blank: Bool, justDone: Bool, headlineBottom: CGFloat, rest: CGFloat, width: CGFloat) -> Bool {
        if blank { return true }
        let boatTop = rest - (SeaGeometry.paperTopDesignY - boatTopDesignY) * SeaGeometry.artWidth(width) / 412
        return justDone && headlineBottom <= boatTop
    }
}
