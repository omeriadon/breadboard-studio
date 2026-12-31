import AppKit
import Haze
import SwiftUI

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
    /// The strip's equal gaps above and beside it, which keep its ends concentric with ours.
    private var stripMargins: [NSLayoutConstraint] = []

    init(_ pages: [(symbol: String, title: String, view: NSView?)]) {
        self.pages = pages.map(\.view)
        strip = SidebarTabStrip(pages.map { ($0.symbol, $0.title) })
        let content = FlippedView()
        // Concentric with the window's corners, which the sidebar sits 6 points inside.
        glass = StudioTheme.glass(content, radius: WindowCorners.radius - 6, interactive: false)
        super.init(frame: .zero)

        strip.onSelect = { [weak self] index in self?.showPage(index) }
        strip.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(strip)
        // Spans the sidebar at low priority, so one collapsed to zero width stays satisfiable.
        strip.setContentHuggingPriority(.init(1), for: .horizontal)
        strip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stripMargins = [
            strip.topAnchor.constraint(equalTo: content.topAnchor),
            strip.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: strip.trailingAnchor),
        ]
        stripMargins.dropFirst().forEach { $0.priority = .defaultHigh }
        NSLayoutConstraint.activate(stripMargins + [strip.centerXAnchor.constraint(equalTo: content.centerXAnchor)])
        updateStripMargins()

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

    /// Concentric curves: the gap is the difference between the two radii.
    private func updateStripMargins() {
        let gap = max(StudioMetrics.spaceXS, glass.cornerRadius - strip.capsuleHeight / 2)
        stripMargins.forEach { $0.constant = gap }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard #available(macOS 26.0, *) else { return }
        let inset = stripMargins[0].constant + strip.capsuleHeight + StudioMetrics.spaceSM
        for holder in holders where holder.additionalSafeAreaInsets.top != inset {
            holder.additionalSafeAreaInsets.top = inset
        }
    }

    /// Selects a page as if its tab had been clicked.
    func select(_ index: Int) {
        guard holders.indices.contains(index), index != selectedPage else { return }
        strip.select(index)
    }

    // MARK: - Events

    // The canvas runs underneath, so the whole sidebar takes the pointer: without this,
    // the glass lets clicks, drags and scrolls on empty areas through to the board.

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let hit = super.hitTest(point) { return hit }
        return !isHidden && frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}
    override func smartMagnify(with event: NSEvent) {}
    override func rotate(with event: NSEvent) {}

    private func showPage(_ selected: Int) {
        if pages[selected] == nil, let view = makePage?(selected) {
            setPage(view, at: selected)
        }
        for (index, holder) in holders.enumerated() {
            holder.isHidden = index != selected
        }
        onSelectPage?(selected)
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
        controlSize = .large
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

    /// The height of the drawn capsule, without the alignment margins around it.
    var capsuleHeight: CGFloat { intrinsicContentSize.height }

    func select(_ index: Int) {
        selectedSegment = index
        choose()
    }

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
/// The scroll view fills the whole view, so content runs behind the bars and anything above
/// them (the tab strip, seen as safe area). Its content insets are the bars' inner edges:
/// content at rest is fully readable, and what scrolls past them fades and blurs out, reaching
/// nothing at the outer edge.
final class ScrollEdgeBarsView: FlippedView {
    private let scroll: NSScrollView
    private let top: NSView
    private let bottom: NSView?
    private let topHaze = SidebarEdgeHazeView(isTop: true)
    private let bottomHaze = SidebarEdgeHazeView(isTop: false)

    init(scroll: NSScrollView, top: NSView, bottom: NSView? = nil) {
        self.scroll = scroll
        self.top = top
        self.bottom = bottom
        super.init(frame: .zero)
        scroll.automaticallyAdjustsContentInsets = false
        UI.pin(scroll, to: self)
        addSubview(topHaze)
        addSubview(bottomHaze)

        for bar in [top, bottom].compactMap({ $0 }) {
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bar)
            let trailing = bar.trailingAnchor.constraint(equalTo: trailingAnchor)
            // Gives way while the sidebar is collapsed to nothing.
            trailing.priority = .init(999)
            NSLayoutConstraint.activate([bar.leadingAnchor.constraint(equalTo: leadingAnchor), trailing])
            bar.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(barFrameChanged), name: NSView.frameDidChangeNotification, object: bar
            )
        }
        top.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor).isActive = true
        bottom?.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func barFrameChanged() {
        needsLayout = true
        applyInsets()
    }

    override func layout() {
        super.layout()
        applyInsets()
    }

    private func applyInsets() {
        let topInset = max(0, top.frame.maxY)
        let bottomInset = bottom.map { max(0, bounds.height - $0.frame.minY) } ?? 0
        topHaze.frame = NSRect(x: 0, y: 0, width: bounds.width, height: topInset)
        bottomHaze.frame = NSRect(x: 0, y: bounds.height - bottomInset, width: bounds.width, height: bottomInset)
        let insets = scroll.contentInsets
        if abs(insets.top - topInset) > 0.5 || abs(insets.bottom - bottomInset) > 0.5 {
            scroll.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
            scroll.tile()
        }
    }

    /// Rows that have faded out above or below the bars cannot be clicked.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        let y = convert(point, from: superview).y
        let insets = scroll.contentInsets
        let faded = y < insets.top || y > bounds.height - insets.bottom
        return faded && hit.isDescendant(of: scroll) && !(hit is NSScroller) ? self : hit
    }
}

/// Progressive blur over the content passing under a bar, strongest at the outer edge and
/// gone at the bar's inner edge.
private final class SidebarEdgeHazeView: NSView {
    private let haze: HazeEffectView<LinearGradientMaskProvider>

    init(isTop: Bool) {
        haze = HazeEffectView(
            maskProvider: LinearGradientMaskProvider(
                startPoint: isTop ? .top : .bottom,
                endPoint: isTop ? .bottom : .top,
                startOpacity: 1,
                endOpacity: 0
            ),
            variableBlur: VariableBlurEngine(maxBlurRadius: 10)
        )
        super.init(frame: .zero)
        haze.autoresizingMask = [.width, .height]
        haze.frame = bounds
        addSubview(haze)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A scroll view that stays at the top while its bar insets settle, and fades content out
/// where it passes under those bars.
final class EdgeScrollView: NSScrollView {
    /// How far inside a bar's inner edge the content is still partly visible.
    private static let fadeLength: CGFloat = 16
    private var pinnedTop: CGFloat = 0
    private let fade = CAGradientLayer()

    override func tile() {
        super.tile()
        let top = contentInsets.top
        if top != pinnedTop {
            let wasAtTop = contentView.bounds.minY <= 0.5 - pinnedTop
            pinnedTop = top
            if wasAtTop { scrollToTop() }
        }
        updateFade()
    }

    override func layout() {
        super.layout()
        updateFade()
    }

    private func updateFade() {
        let top = contentInsets.top
        let bottom = contentInsets.bottom
        let height = bounds.height
        guard top + bottom > 0, height > top + bottom else {
            if layer?.mask === fade { layer?.mask = nil }
            return
        }
        wantsLayer = true
        guard let layer else { return }

        // Distances from the top edge, with the opacity there so content dissolves cleanly
        // into the progressive blur behind the pinned top and bottom bars.
        var stops: [(y: CGFloat, alpha: CGFloat)] = []
        if top > 0 {
            stops += [(0, 0), (max(0, top - Self.fadeLength), 0.14), (top, 1)]
        } else {
            stops.append((0, 1))
        }
        if bottom > 0 {
            stops += [(height - bottom, 1), (min(height, height - bottom + Self.fadeLength), 0.14), (height, 0)]
        } else {
            stops.append((height, 1))
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let flipped = layer.contentsAreFlipped()
        fade.frame = layer.bounds
        fade.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        fade.locations = stops.map { NSNumber(value: Double($0.y / height)) }
        fade.colors = stops.map { CGColor(gray: 0, alpha: $0.alpha) }
        layer.mask = fade
        CATransaction.commit()
    }
}

extension NSScrollView {
    /// The first position, below any bar overlapping the top edge.
    func scrollToTop() {
        contentView.scroll(to: NSPoint(x: 0, y: -contentInsets.top))
        reflectScrolledClipView(contentView)
    }
}
