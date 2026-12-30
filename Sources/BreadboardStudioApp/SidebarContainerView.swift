import AppKit

/// A floating sidebar whose corners stay concentric with the window's, with a compact
/// icon tab strip over its pages. A page without a view is made when first selected; once
/// made, hidden pages stay alive.
final class SidebarContainerView: NSView {
    private let glass: any GlassSurface
    private let strip: SidebarTabStrip
    private var pages: [NSView?]
    private var holders: [NSView] = []
    var onSelectPage: ((Int) -> Void)?
    /// Supplies a page that was left `nil`.
    var makePage: ((Int) -> NSView)?

    var selectedPage: Int { strip.selectedIndex }

    init(_ pages: [(symbol: String, title: String, view: NSView?)]) {
        self.pages = pages.map(\.view)
        strip = SidebarTabStrip(pages.map { ($0.symbol, $0.title) })
        let content = FlippedView()
        // Without container-concentric layout, derive the radius from the window's.
        glass = StudioTheme.glass(content, radius: WindowCorners.radius - 6, interactive: false)
        super.init(frame: .zero)

        strip.onSelect = { [weak self] index in self?.showPage(index) }
        strip.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(strip)
        // Spans the sidebar at low priority, so one collapsed to zero width stays satisfiable.
        strip.setContentHuggingPriority(.init(1), for: .horizontal)
        strip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let fill = [
            strip.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: StudioMetrics.panelHorizontal),
            strip.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -StudioMetrics.panelHorizontal),
        ]
        fill.forEach { $0.priority = .defaultLow }
        NSLayoutConstraint.activate(fill + [
            strip.topAnchor.constraint(equalTo: content.topAnchor, constant: StudioMetrics.spaceMD),
            strip.centerXAnchor.constraint(equalTo: content.centerXAnchor),
        ])

        for (index, page) in self.pages.enumerated() {
            let holder = FlippedView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            holder.isHidden = index != 0
            // Under the strip, so pages can scroll behind it without covering it.
            content.addSubview(holder, positioned: .below, relativeTo: strip)
            NSLayoutConstraint.activate([
                holder.topAnchor.constraint(equalTo: content.topAnchor),
                holder.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                holder.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                holder.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
            holders.append(holder)
            if let page { install(page, in: holder) }
        }

        glass.autoresizingMask = [.width, .height]
        glass.frame = bounds
        addSubview(glass)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Replaces a page's view, e.g. when another document comes to the front.
    func setPage(_ view: NSView, at index: Int) {
        pages[index]?.removeFromSuperview()
        pages[index] = view
        install(view, in: holders[index])
    }

    /// A page with native edge bars fills the sidebar and scrolls behind the strip, which it
    /// sees as safe area. Any other page starts below the strip.
    private func install(_ page: NSView, in holder: NSView) {
        var extendsBehindStrip = false
        if #available(macOS 26.0, *) { extendsBehindStrip = page is ScrollEdgeExtending }
        page.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(page)
        NSLayoutConstraint.activate([
            extendsBehindStrip
                ? page.topAnchor.constraint(equalTo: holder.topAnchor)
                : page.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: StudioMetrics.spaceSM),
            page.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
    }

    override func layout() {
        super.layout()
        guard #available(macOS 26.0, *) else { return }
        let inset = StudioMetrics.spaceMD + strip.intrinsicContentSize.height + StudioMetrics.spaceSM
        for holder in holders where holder.additionalSafeAreaInsets.top != inset {
            holder.additionalSafeAreaInsets.top = inset
        }
    }

    private func showPage(_ selected: Int) {
        if pages[selected] == nil, let view = makePage?(selected) {
            setPage(view, at: selected)
        }
        for (index, holder) in holders.enumerated() {
            holder.isHidden = index != selected
        }
        onSelectPage?(selected)
    }

    @available(macOS 27.0, *)
    override var cornerConfiguration: NSViewCornerConfiguration? {
        .uniformCorners(radius: .containerConcentric(StudioTheme.panelRadius))
    }

    @available(macOS 27.0, *)
    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        glass.cornerRadius = effectiveCornerRadii?.topLeft ?? StudioTheme.panelRadius
    }
}

/// The native segmented control, symbol-only, which draws as Liquid Glass on macOS 26 and later.
private final class SidebarTabStrip: NSSegmentedControl {
    var selectedIndex: Int { max(selectedSegment, 0) }
    var onSelect: ((Int) -> Void)?
    private var shownIndex = 0

    init(_ tabs: [(symbol: String, title: String)]) {
        super.init(frame: .zero)
        segmentCount = tabs.count
        trackingMode = .selectOne
        segmentStyle = .automatic
        segmentDistribution = .fillEqually
        controlSize = .regular
        selectedSegmentBezelColor = nil
        if #available(macOS 26.0, *) {
            borderShape = .capsule
        }
        if #available(macOS 27.0, *) {
            role = .tabs
        }
        for (index, tab) in tabs.enumerated() {
            let image = StudioTheme.symbol(tab.symbol, size: 13, weight: .medium, description: tab.title)
            setImage(image, forSegment: index)
            setToolTip(tab.title, forSegment: index)
        }
        selectedSegment = 0
        target = self
        action = #selector(choose)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func choose() {
        guard selectedIndex != shownIndex else { return }
        shownIndex = selectedIndex
        onSelect?(shownIndex)
    }
}

/// A sidebar page built on `ScrollEdgeBarsView`, so its content can run behind the tab strip.
protocol ScrollEdgeExtending: NSView {}

/// A scrolling area with pinned bars above and below it.
///
/// On macOS 26 and later the bars are a split view item's top and bottom accessories, so the
/// scroll view fills the whole view, AppKit sets its content and scroller insets, and content
/// softens as it passes underneath. Earlier systems stack the three between hairlines.
final class ScrollEdgeBarsView: FlippedView {
    /// Owns the accessory controllers; only its view is in the hierarchy.
    private var splitController: NSViewController?

    init(scroll: NSScrollView, top: NSView, bottom: NSView? = nil) {
        super.init(frame: .zero)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)

        guard #available(macOS 26.0, *) else {
            var views = [top, UI.divider(), scroll]
            if let bottom { views += [UI.divider(), bottom] }
            UI.pin(UI.column(views, spacing: 0), to: self)
            return
        }

        func accessory(_ bar: NSView) -> NSSplitViewItemAccessoryViewController {
            bar.translatesAutoresizingMaskIntoConstraints = false
            let controller = NSSplitViewItemAccessoryViewController()
            controller.view = bar
            controller.automaticallyAppliesContentInsets = false
            if #available(macOS 26.1, *) { controller.preferredScrollEdgeEffectStyle = .soft }
            return controller
        }

        let content = NSViewController()
        content.view = scroll
        let item = NSSplitViewItem(viewController: content)
        item.addTopAlignedAccessoryViewController(accessory(top))
        if let bottom { item.addBottomAlignedAccessoryViewController(accessory(bottom)) }
        let split = NSSplitViewController()
        split.addSplitViewItem(item)
        splitController = split
        UI.pin(split.view, to: self)
        // Without this the split view takes its content's fitting width, not the sidebar's.
        if split.splitView !== split.view {
            split.splitView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                split.splitView.topAnchor.constraint(equalTo: split.view.topAnchor),
                split.splitView.bottomAnchor.constraint(equalTo: split.view.bottomAnchor),
                split.splitView.leadingAnchor.constraint(equalTo: split.view.leadingAnchor),
                split.splitView.trailingAnchor.constraint(equalTo: split.view.trailingAnchor),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

extension NSScrollView {
    /// The first position, below any bar overlapping the top edge.
    func scrollToTop() {
        contentView.scroll(to: NSPoint(x: 0, y: -contentInsets.top))
        reflectScrolledClipView(contentView)
    }
}
