import SwiftUI
import UIKit

/// 分页位置单独观察，横滑时只有类型行的小潮线跟着重画。
@MainActor
@Observable
final class PagerPosition {
    var value: CGFloat = 0
}

/// 首页外面要问列表的几件事。
@MainActor
final class PagerProxy {
    fileprivate weak var coordinator: HomePager.Coordinator?

    /// 当前页某条记录图标底板的中心（窗口坐标）；那一行不在屏幕上时返回 nil。
    func tileCenter(of id: UUID) -> CGPoint? { coordinator?.tileCenter(of: id) }
    func scrollToTop() { coordinator?.scrollToTop() }

    #if ACCEPTANCE
    func hasVisibleRow(_ id: UUID) -> Bool { coordinator?.hasVisibleRow(id) == true }
    #endif
}

/// 五类列表左右分页。每页一张表，各自记住滚动位置；竖滑先经过海景收放。
/// 用 UIKit 是因为 SwiftUI 拿不到滚动位移，没法把同一下手指分给海景、下拉搜索和列表。
struct HomePager: UIViewRepresentable {
    var listings: [HomeListing]
    @Binding var selected: HomeTab
    var hiddenRow: UUID?
    /// 收起态输入条占掉的高度。
    var bottomClearance: CGFloat
    let sea: SeaController
    let position: PagerPosition
    let proxy: PagerProxy
    let onOpen: (UUID) -> Void
    let onComplete: (UUID) -> Void
    let onToggleDone: () -> Void
    var player: AudioPlayer?
    var onPlay: (UUID) -> Void = { _ in }
    var accessibilityCovered = false
    var onMore: (UUID, CGRect?) -> Void = { _, _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PagerView {
        let view = PagerView()
        view.delegate = context.coordinator
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: PagerView, context: Context) {
        view.accessibilityElementsHidden = accessibilityCovered
        context.coordinator.update(self, animated: !context.transaction.disablesAnimations)
    }

    final class PagerView: UIScrollView {
        var pages: [UIView] = []
        var onLayout: (() -> Void)?
        private var laidOutSize = CGSize.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            isPagingEnabled = true
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            scrollsToTop = false
            bounces = false
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != laidOutSize, bounds.width > 0 else { return }
            let page = laidOutSize.width > 0 ? (contentOffset.x / laidOutSize.width).rounded() : nil
            laidOutSize = bounds.size
            for (index, view) in pages.enumerated() {
                view.frame = CGRect(x: CGFloat(index) * bounds.width, y: 0, width: bounds.width, height: bounds.height)
            }
            contentSize = CGSize(width: CGFloat(pages.count) * bounds.width, height: bounds.height)
            if let page { contentOffset.x = page * bounds.width }
            onLayout?()
        }
    }

    enum EntryID: Hashable {
        case header(String)
        case row(UUID)
        case empty
    }

    /// 后面紧跟着记录行的那些条目，它们下面画分隔线。整页一次算好：逐行去找下一条，一万条时刷新一次要比较上亿次。
    static func followedByRow(_ order: [EntryID]) -> Set<EntryID> {
        var result: Set<EntryID> = []
        for (id, next) in zip(order, order.dropFirst()) {
            if case .row = next { result.insert(id) }
        }
        return result
    }

    /// 一页：表格、数据源和第一行（海面那条）。
    final class Page {
        let table = UITableView(frame: .zero, style: .plain)
        var source: UITableViewDiffableDataSource<Int, EntryID>!
        var entries: [EntryID: HomeEntry] = [:]
        var order: [EntryID] = []
        var divided: Set<EntryID> = []
        var listing: HomeListing?
        var hidden: UUID?
        let seaHeader = UIView()
        var seaContent: (UIView & UIContentView)?
        var seaNatural: CGFloat = 0
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate, UITableViewDelegate {
        private var parent: HomePager
        private weak var pager: PagerView?
        private var pages: [Page] = []
        private var applying = false
        private var lastTranslation: CGFloat = 0
        private var listY: CGFloat = 0
        /// 这次手势已经自动展开过海景：剩下的位移丢掉，松手再拉才进搜索。
        private var expandedThisGesture = false
        /// 已经翻到（或正在翻向）的页；刷新不会把进行中的翻页重新开始。
        private var pagedTo: Int?

        init(_ parent: HomePager) { self.parent = parent }

        func attach(to view: PagerView) {
            pager = view
            parent.proxy.coordinator = self
            for tab in HomeTab.allCases {
                let page = makePage(tab)
                pages.append(page)
                view.addSubview(page.table)
            }
            view.pages = pages.map(\.table)
            view.onLayout = { [weak self] in
                guard let self, let pager = self.pager else { return }
                self.pagedTo = self.parent.selected.rawValue
                pager.contentOffset.x = CGFloat(self.parent.selected.rawValue) * pager.bounds.width
                self.pages.indices.forEach { self.measureSeaRow($0) }
                self.seaChanged()
            }
            parent.sea.onChange = { [weak self] in self?.seaChanged() }
        }

        private func makePage(_ tab: HomeTab) -> Page {
            let page = Page()
            let table = page.table
            table.delegate = self
            table.backgroundColor = Tide.paperUI
            table.separatorStyle = .none
            table.alwaysBounceVertical = true
            table.contentInsetAdjustmentBehavior = .never
            table.showsVerticalScrollIndicator = true
            table.keyboardDismissMode = .onDrag
            table.sectionHeaderTopPadding = 0
            table.estimatedRowHeight = 66
            table.rowHeight = UITableView.automaticDimension
            table.accessibilityIdentifier = "home.list.\(tab.rawValue)"
            table.register(UITableViewCell.self, forCellReuseIdentifier: "entry")
            page.seaHeader.clipsToBounds = true
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(longPressed))
            longPress.minimumPressDuration = 0.34
            table.addGestureRecognizer(longPress)
            page.source = UITableViewDiffableDataSource<Int, EntryID>(tableView: table) { [weak self, weak page] table, path, id in
                let cell = table.dequeueReusableCell(withIdentifier: "entry", for: path)
                if let self, let page { self.configure(cell, id: id, page: page, tab: tab) }
                return cell
            }
            page.source.defaultRowAnimation = .fade
            return page
        }

        private func configure(_ cell: UITableViewCell, id: EntryID, page: Page, tab: HomeTab) {
            // 透明背景配置在分组标题格上实测仍是纯白，直接给格子纸面色。
            cell.backgroundColor = Tide.paperUI
            let highlight = UIView()
            highlight.backgroundColor = UIColor.label.withAlphaComponent(0.06)
            cell.selectedBackgroundView = highlight
            switch page.entries[id] {
            case .row(let row):
                cell.selectionStyle = .default
                // 下一条是分组标题时不画分隔线。
                cell.contentConfiguration = rowConfiguration(row, divider: page.divided.contains(id),
                                                             hidden: parent.hiddenRow == row.id)
            case .header(let title, let collapsed):
                cell.selectionStyle = .none
                cell.contentConfiguration = UIHostingConfiguration { [weak self] in
                    HomeHeaderView(title: title, collapsed: collapsed) { self?.parent.onToggleDone() }
                }.margins(.all, 0).minSize(width: 0, height: 0)
            case nil:
                cell.selectionStyle = .none
                let besideSea = page.listing?.sea != nil
                cell.contentConfiguration = UIHostingConfiguration { HomeEmptyTab(tab: tab, besideSea: besideSea) }
                    .margins(.all, 0)
            }
        }

        private func rowConfiguration(_ row: HomeRow, divider: Bool, hidden: Bool) -> UIContentConfiguration {
            UIHostingConfiguration { [weak self] in
                HomeRowView(row: row, divider: divider, hidden: hidden, player: self?.parent.player,
                            onPlay: { self?.parent.onPlay(row.id) },
                            onComplete: { self?.parent.onComplete(row.id) },
                            onMore: { self?.parent.onMore(row.id, nil) },
                            onOpen: { self?.parent.onOpen(row.id) })
            }.margins(.all, 0).minSize(width: 0, height: 0)
        }

        func update(_ next: HomePager, animated: Bool) {
            let clearanceChanged = parent.bottomClearance != next.bottomClearance
            parent = next
            guard let pager else { return }
            for (index, page) in pages.enumerated() {
                page.table.accessibilityElementsHidden = index != next.selected.rawValue
                apply(next.listings[index], to: index, page: page, animated: animated && index == next.selected.rawValue)
            }
            let target = CGFloat(next.selected.rawValue) * pager.bounds.width
            if pager.bounds.width > 0, !pager.isDragging, !pager.isDecelerating, pagedTo != next.selected.rawValue {
                pagedTo = next.selected.rawValue
                if abs(pager.contentOffset.x - target) > 1 {
                    next.sea.snap()
                    pager.setContentOffset(CGPoint(x: target, y: 0), animated: !UIAccessibility.isReduceMotionEnabled)
                    if UIAccessibility.isReduceMotionEnabled { next.position.value = CGFloat(next.selected.rawValue) }
                }
            }
            if clearanceChanged { seaChanged() }
        }

        private func apply(_ listing: HomeListing, to index: Int, page: Page, animated: Bool) {
            guard page.listing != listing || page.hidden != parent.hiddenRow else { return }
            let old = page.entries
            let oldOrder = page.order
            let oldDivided = page.divided
            let oldHidden = page.hidden
            page.listing = listing
            page.hidden = parent.hiddenRow

            var order: [EntryID] = []
            var entries: [EntryID: HomeEntry] = [:]
            var seen: Set<EntryID> = []
            for entry in listing.entries {
                var id: EntryID
                switch entry {
                case .row(let row): id = .row(row.id)
                case .header(let title, _): id = .header(title)
                }
                guard seen.insert(id).inserted else { continue }
                order.append(id)
                entries[id] = entry
            }
            // 只剩海面那件时也要说一句：展开时它不在列表里，下面会整片空白。
            if listing.entries.isEmpty { order = [.empty] }
            page.order = order
            page.entries = entries
            page.divided = HomePager.followedByRow(order)

            var snapshot = NSDiffableDataSourceSnapshot<Int, EntryID>()
            snapshot.appendSections([0])
            snapshot.appendItems(order)
            let kept = Set(oldOrder)
            // 内容变了、分隔线要变或露出状态变了的行重新配置。
            let changed = order.filter { id in
                guard kept.contains(id) else { return false }
                if old[id] != entries[id] || id == .empty { return true }
                if case .row(let rowID) = id, (rowID == oldHidden) != (rowID == page.hidden) { return true }
                return oldDivided.contains(id) != page.divided.contains(id)
            }
            snapshot.reconfigureItems(changed)
            let anchor = scrollAnchor(page)
            page.source.apply(snapshot, animatingDifferences: anchor == nil && animated && page.table.window != nil
                              && !oldOrder.isEmpty && !UIAccessibility.isReduceMotionEnabled)
            updateSeaRow(index)
            if let anchor { restore(anchor, on: page) }
        }

        /// 滚离顶部时记下最上面那条和它露在屏幕上的位置。
        private func scrollAnchor(_ page: Page) -> (id: EntryID, offset: CGFloat)? {
            let table = page.table
            guard table.window != nil, table.contentOffset.y > 1 else { return nil }
            for path in table.indexPathsForVisibleRows ?? [] {
                guard let id = page.source.itemIdentifier(for: path), case .row = id, page.order.contains(id) else { continue }
                return (id, table.rectForRow(at: path).minY - table.contentOffset.y)
            }
            return nil
        }

        private func restore(_ anchor: (id: EntryID, offset: CGFloat), on page: Page) {
            page.table.layoutIfNeeded()
            guard let path = page.source.indexPath(for: anchor.id) else { return }
            applying = true
            page.table.contentOffset.y = max(0, page.table.rectForRow(at: path).minY - anchor.offset)
            applying = false
        }

        // MARK: 海面那条落进来的第一行

        private func updateSeaRow(_ index: Int) {
            let page = pages[index]
            guard let row = page.listing?.sea else {
                page.seaContent?.removeFromSuperview()
                page.seaContent = nil
                page.seaNatural = 0
                page.table.tableHeaderView = nil
                return
            }
            let configuration = rowConfiguration(row, divider: true, hidden: false)
            if let content = page.seaContent {
                content.configuration = configuration
            } else {
                let content = configuration.makeContentView()
                page.seaContent = content
                page.seaHeader.addSubview(content)
            }
            measureSeaRow(index)
        }

        private func measureSeaRow(_ index: Int) {
            let page = pages[index]
            guard let content = page.seaContent, page.table.bounds.width > 0 else { return }
            let width = page.table.bounds.width
            let size = content.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                       withHorizontalFittingPriority: .required,
                                                       verticalFittingPriority: .fittingSizeLevel)
            page.seaNatural = ceil(size.height)
            content.frame = CGRect(x: 0, y: 0, width: width, height: page.seaNatural)
            applySeaHeight(page)
        }

        /// 展开时第一行高 0、读屏读不到；收起时长到整行。同一条只在海面或这里露一处。
        private func applySeaHeight(_ page: Page) {
            guard page.seaContent != nil else { return }
            let progress = CGFloat(parent.sea.progress)
            let height = page.seaNatural * progress
            let previous = page.table.tableHeaderView === page.seaHeader ? page.seaHeader.frame.height : 0
            let resting = progress >= 0.999
            page.seaHeader.alpha = resting || UIAccessibility.isReduceMotionEnabled ? progress : 0
            page.seaHeader.isUserInteractionEnabled = resting
            page.seaHeader.accessibilityElementsHidden = !resting
            // 高度是 0 时把内容摘下来：只设上一行或 isHidden 时，看不见的那行仍能被读到、点到别的行上。
            if let content = page.seaContent {
                if progress < 0.001 { content.removeFromSuperview() }
                else if content.superview == nil { page.seaHeader.addSubview(content) }
            }
            guard abs(previous - height) > 0.25 || page.table.tableHeaderView !== page.seaHeader else { return }
            let table = page.table
            let offset = table.contentOffset.y
            page.seaHeader.frame = CGRect(x: 0, y: 0, width: table.bounds.width, height: height)
            applying = true
            table.tableHeaderView = page.seaHeader
            // 没停在顶部的页保持原来看到的内容。
            table.contentOffset.y = offset > previous ? offset + (height - previous) : offset
            applying = false
        }

        private func seaChanged() {
            let sea = parent.sea
            let hidden = CGFloat(sea.collapse.maxOffset) - sea.offset
            for page in pages {
                applySeaHeight(page)
                let inset = parent.bottomClearance + max(hidden, 0)
                if abs(page.table.contentInset.bottom - inset) > 0.25 {
                    page.table.contentInset.bottom = inset
                    page.table.verticalScrollIndicatorInsets.bottom = inset
                }
            }
        }

        // MARK: 外面要问的

        private var current: Page? {
            pages.indices.contains(parent.selected.rawValue) ? pages[parent.selected.rawValue] : nil
        }

        func tileCenter(of id: UUID) -> CGPoint? {
            guard let page = current, let path = page.source.indexPath(for: .row(id)) else { return nil }
            page.table.layoutIfNeeded()
            let rect = page.table.rectForRow(at: path)
            let point = page.table.convert(CGPoint(x: Tide.pageMargin + 22, y: rect.minY + 33), to: nil)
            let visible = page.table.convert(page.table.bounds, to: nil)
            return visible.contains(point) ? point : nil
        }

        #if ACCEPTANCE
        func hasVisibleRow(_ id: UUID) -> Bool {
            guard let page = current, page.hidden != id, let path = page.source.indexPath(for: .row(id)) else { return false }
            return page.table.indexPathsForVisibleRows?.contains(path) == true && page.table.cellForRow(at: path)?.window != nil
        }
        #endif

        func scrollToTop() {
            guard let table = current?.table else { return }
            // 紧接着要量第一行的位置，直接到顶；这时写字面板还盖在上面。
            table.setContentOffset(.zero, animated: false)
        }

        // MARK: 表格

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            guard let page = pages.first(where: { $0.table === tableView }),
                  case .row(let id)? = page.source.itemIdentifier(for: indexPath) else { return }
            parent.onOpen(id)
        }

        /// 识别成功会取消按下中的点击，所以松手不会再进详情。
        @objc private func longPressed(_ press: UILongPressGestureRecognizer) {
            guard press.state == .began, let table = press.view as? UITableView,
                  let page = pages.first(where: { $0.table === table }) else { return }
            let point = press.location(in: table)
            let id: UUID
            let anchor: CGRect
            if let path = table.indexPathForRow(at: point), case .row(let row)? = page.source.itemIdentifier(for: path) {
                id = row
                table.deselectRow(at: path, animated: false)
                anchor = table.convert(table.rectForRow(at: path), to: nil)
            } else if table.tableHeaderView === page.seaHeader, page.seaHeader.isUserInteractionEnabled,
                      page.seaHeader.frame.contains(point), let row = page.listing?.sea?.id {
                id = row
                anchor = table.convert(page.seaHeader.frame, to: nil)
            } else {
                return
            }
            parent.onMore(id, anchor.height > 0 ? anchor : nil)
        }

        // MARK: 滚动

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            if scrollView === pager {
                parent.sea.snap()
                return
            }
            guard let table = scrollView as? UITableView else { return }
            lastTranslation = table.panGestureRecognizer.translation(in: nil).y
            listY = table.contentOffset.y
            expandedThisGesture = false
            parent.sea.gestureStart()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if scrollView === pager {
                guard scrollView.bounds.width > 0 else { return }
                parent.position.value = scrollView.contentOffset.x / scrollView.bounds.width
                return
            }
            guard !applying, let table = scrollView as? UITableView,
                  table.panGestureRecognizer.state == .changed else { return }
            let pan = table.panGestureRecognizer
            let translation = pan.translation(in: nil).y
            let delta = lastTranslation - translation
            lastTranslation = translation
            let sea = parent.sea
            let wasCollapsed = sea.collapsed
            let listMax = max(0, table.contentSize.height + table.contentInset.bottom - table.bounds.height)
            let split = sea.scroll(delta, velocity: -pan.velocity(in: nil).y, list: listY, listMax: listMax,
                                   canPull: !expandedThisGesture)
            if wasCollapsed && !sea.collapsed { expandedThisGesture = true }
            listY = split.list
            applying = true
            table.contentOffset.y = listY
            applying = false
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard scrollView !== pager else { return }
            if parent.sea.release(velocity: velocity.y * 1000) || expandedThisGesture {
                targetContentOffset.pointee = scrollView.contentOffset
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settlePager(scrollView) }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { settlePager(scrollView) }
        }

        private func settlePager(_ scrollView: UIScrollView) {
            guard scrollView === pager, scrollView.bounds.width > 0,
                  let tab = HomeTab(rawValue: Int((scrollView.contentOffset.x / scrollView.bounds.width).rounded())),
                  tab != parent.selected else { return }
            pagedTo = tab.rawValue
            parent.selected = tab
        }
    }
}

/// 某一类还没有内容。`besideSea`：这一类只有上面那件（海面上，或收起后的第一行）。
struct HomeEmptyTab: View {
    let tab: HomeTab
    var besideSea = false

    var body: some View {
        let (glyph, title, detail) = words
        TideState(glyph: glyph, title: title, detail: detail)
            .padding(.horizontal, Tide.pageMargin)
            .padding(.top, 24)
    }

    private var words: (TideGlyph, String, String) {
        if besideSea {
            return (tab == .task ? .task : .inbox, tab == .task ? "没有别的待办" : "没有别的记录",
                    "上面这件之外还没有，新记下的会排在这里。")
        }
        return switch tab {
        case .all: (.inbox, "这里还没有记录", "点底部输入条写一句，或贴个链接。")
        case .article: (.book, "还没有收过文章", "贴个链接，会排在这里。")
        case .idea: (.idea, "还没有记过想法", "直接写一句，先安静存着。")
        case .task: (.task, "没有待办", "说到时间或提醒的事，会归到待办里。")
        case .note: (.note, "还没有记过笔记", "随手记下的备忘，会排在这里。")
        }
    }
}
