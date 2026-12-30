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
            content.addSubview(holder)
            NSLayoutConstraint.activate([
                holder.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: StudioMetrics.spaceSM),
                holder.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                holder.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                holder.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
            holders.append(holder)
            if let page { UI.pin(page, to: holder) }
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
        UI.pin(view, to: holders[index])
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
