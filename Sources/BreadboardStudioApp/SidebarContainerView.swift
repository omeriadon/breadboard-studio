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
/// On macOS 26 and later this hosts a SwiftUI view using `.safeAreaBar(edge: .top/.bottom)`
/// and `.scrollEdgeEffectStyle(.soft, for: .all)`, so the scroll view extends behind the
/// bars with native Liquid Glass progressive blur while receiving the exact bar heights as
/// safe-area insets. Earlier systems use `.safeAreaInset` with `.ultraThinMaterial`.
final class ScrollEdgeBarsView: FlippedView {
    private let hostingView: NSHostingView<ScrollEdgeBarsContentView>

    init(scroll: NSScrollView, top: NSView, bottom: NSView? = nil) {
        scroll.setContentHuggingPriority(.init(1), for: .horizontal)
        scroll.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
        hostingView = NSHostingView(
            rootView: ScrollEdgeBarsContentView(scroll: scroll, top: top, bottom: bottom)
        )
        hostingView.sizingOptions = []
        super.init(frame: .zero)
        UI.pin(hostingView, to: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

private struct ScrollEdgeBarsContentView: View {
    let scroll: NSScrollView
    let top: NSView
    let bottom: NSView?

    @State private var measuredSafeArea = EdgeInsets()

    var body: some View {
        if #available(macOS 26.0, *) {
            modernBody
        } else {
            legacyBody
        }
    }

    @available(macOS 26.0, *)
    @ViewBuilder
    private var modernBody: some View {
        if let bottom {
            scrollContent
                .safeAreaBar(edge: .top, spacing: 0) {
                    EmbeddedBarView(bar: top)
                        .background(alignment: .top) {
                            SidebarEdgeHazeView(edge: .top)
                                .ignoresSafeArea(.all, edges: .top)
                        }
                }
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    EmbeddedBarView(bar: bottom)
                        .background(alignment: .bottom) {
                            SidebarEdgeHazeView(edge: .bottom)
                                .ignoresSafeArea(.all, edges: .bottom)
                        }
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            scrollContent
                .safeAreaBar(edge: .top, spacing: 0) {
                    EmbeddedBarView(bar: top)
                        .background(alignment: .top) {
                            SidebarEdgeHazeView(edge: .top)
                                .ignoresSafeArea(.all, edges: .top)
                        }
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
        }
    }

    @ViewBuilder
    private var legacyBody: some View {
        if let bottom {
            scrollContent
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        EmbeddedBarView(bar: top)
                        Divider()
                    }
                    .background(.ultraThinMaterial)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 0) {
                        Divider()
                        EmbeddedBarView(bar: bottom)
                    }
                    .background(.ultraThinMaterial)
                }
        } else {
            scrollContent
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        EmbeddedBarView(bar: top)
                        Divider()
                    }
                    .background(.ultraThinMaterial)
                }
        }
    }

    private var scrollContent: some View {
        EmbeddedScrollView(scrollView: scroll, safeAreaInsets: measuredSafeArea)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.all)
            .overlay {
                GeometryReader { proxy in
                    Color.clear
                        .allowsHitTesting(false)
                        .onAppear { measuredSafeArea = proxy.safeAreaInsets }
                        .onChange(of: proxy.safeAreaInsets) { _, newValue in
                            measuredSafeArea = newValue
                        }
                }
            }
    }
}

/// Progressive blur backdrop for sidebar top/bottom bars, so scrolled AppKit `NSScrollView`
/// rows blur smoothly beneath the floating tab strip and pinned controls.
private struct SidebarEdgeHazeView: NSViewRepresentable {
    enum Edge { case top, bottom }
    let edge: Edge

    func makeNSView(context: Context) -> SidebarEdgeHazeNSView {
        SidebarEdgeHazeNSView(isTop: edge == .top)
    }

    func updateNSView(_ nsView: SidebarEdgeHazeNSView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarEdgeHazeNSView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}

private final class SidebarEdgeHazeNSView: NSView {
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

private struct EmbeddedScrollView: NSViewRepresentable {
    let scrollView: NSScrollView
    let safeAreaInsets: EdgeInsets

    func makeNSView(context: Context) -> NSScrollView {
        scrollView.automaticallyAdjustsContentInsets = true
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let base = nsView.superview?.safeAreaInsets ?? NSEdgeInsetsZero
        let desired = NSEdgeInsets(
            top: max(0, safeAreaInsets.top - base.top),
            left: max(0, safeAreaInsets.leading - base.left),
            bottom: max(0, safeAreaInsets.bottom - base.bottom),
            right: max(0, safeAreaInsets.trailing - base.right)
        )
        if !insetsEqual(nsView.additionalSafeAreaInsets, desired) {
            nsView.additionalSafeAreaInsets = desired
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? nsView.fittingSize.width,
            height: proposal.height ?? nsView.fittingSize.height
        )
    }

    private func insetsEqual(_ a: NSEdgeInsets, _ b: NSEdgeInsets) -> Bool {
        abs(a.top - b.top) < 0.5
            && abs(a.left - b.left) < 0.5
            && abs(a.bottom - b.bottom) < 0.5
            && abs(a.right - b.right) < 0.5
    }
}

/// Hosts an AppKit bar view inside SwiftUI, sizing it to the proposed width and its
/// Auto Layout fitting height so pinned controls never stretch or clip.
private struct EmbeddedBarView: NSViewRepresentable {
    let bar: NSView

    func makeNSView(context: Context) -> BarHostView {
        BarHostView(bar: bar)
    }

    func updateNSView(_ nsView: BarHostView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BarHostView, context: Context) -> CGSize? {
        let width = proposal.width ?? nsView.fittingSize.width
        guard width > 0 else { return nsView.fittingSize }
        return nsView.measuredSize(forWidth: width)
    }
}

private final class BarHostView: FlippedView {
    private let widthConstraint: NSLayoutConstraint
    private var lastMeasuredHeight: CGFloat = -1

    init(bar: NSView) {
        widthConstraint = bar.widthAnchor.constraint(equalToConstant: 240)
        widthConstraint.priority = .init(999)
        super.init(frame: .zero)
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func measuredSize(forWidth width: CGFloat) -> CGSize {
        widthConstraint.constant = width
        widthConstraint.isActive = true
        let size = fittingSize
        widthConstraint.isActive = false
        let height = ceil(size.height)
        lastMeasuredHeight = height
        return CGSize(width: width, height: height)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let previous = lastMeasuredHeight
        let current = ceil(fittingSize.height)
        if previous >= 0, abs(current - previous) > 0.5 {
            lastMeasuredHeight = current
            invalidateIntrinsicContentSize()
        }
    }
}

/// A scroll view that stays at the top while its bar insets settle, and on pre-macOS 26
/// fades content out where it passes under those bars.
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
