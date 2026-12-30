import AppKit

/// A floating sidebar whose corners stay concentric with the window's, with a compact
/// icon tab strip over its pages. Hidden pages stay alive.
final class SidebarContainerView: NSView {
    private let glass: any GlassSurface
    private let strip: SidebarTabStrip
    private var pages: [NSView]
    private var holders: [NSView] = []
    var onSelectPage: ((Int) -> Void)?

    var selectedPage: Int { strip.selectedIndex }

    init(_ pages: [(symbol: String, title: String, view: NSView)]) {
        self.pages = pages.map(\.view)
        strip = SidebarTabStrip(pages.map { ($0.symbol, $0.title) })
        let content = FlippedView()
        // Without container-concentric layout, derive the radius from the window's.
        glass = StudioTheme.glass(content, radius: WindowCorners.radius - 6, interactive: false)
        super.init(frame: .zero)

        strip.onSelect = { [weak self] index in self?.showPage(index) }
        strip.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(strip)
        // Centred at its natural size, so a sidebar collapsed to zero width stays satisfiable.
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            strip.centerXAnchor.constraint(equalTo: content.centerXAnchor),
        ])

        for (index, page) in self.pages.enumerated() {
            let holder = FlippedView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            holder.isHidden = index != 0
            content.addSubview(holder)
            NSLayoutConstraint.activate([
                holder.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: 6),
                holder.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                holder.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                holder.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
            holders.append(holder)
            UI.pin(page, to: holder)
        }

        glass.autoresizingMask = [.width, .height]
        glass.frame = bounds
        addSubview(glass)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Replaces a page's view, e.g. when another document comes to the front.
    func setPage(_ view: NSView, at index: Int) {
        pages[index].removeFromSuperview()
        pages[index] = view
        UI.pin(view, to: holders[index])
    }

    private func showPage(_ selected: Int) {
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

/// A compact, centred strip of symbol-only tabs, in the manner of Xcode's inspector selector.
private final class SidebarTabStrip: NSStackView {
    private(set) var selectedIndex = 0
    var onSelect: ((Int) -> Void)?
    private var buttons: [SidebarTabButton] = []

    init(_ tabs: [(symbol: String, title: String)]) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 4
        buttons = tabs.enumerated().map { index, tab in
            let button = SidebarTabButton(symbol: tab.symbol, title: tab.title)
            button.tag = index
            button.target = self
            button.action = #selector(choose(_:))
            button.isSelected = index == 0
            addArrangedSubview(button)
            return button
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func choose(_ sender: NSButton) {
        guard sender.tag != selectedIndex else { return }
        selectedIndex = sender.tag
        for button in buttons { button.isSelected = button.tag == selectedIndex }
        onSelect?(selectedIndex)
    }
}

private final class SidebarTabButton: NSButton {
    var isSelected = false { didSet { refresh() } }
    private var isHovered = false { didSet { refresh() } }

    init(symbol: String, title: String) {
        super.init(frame: .zero)
        image = StudioTheme.symbol(symbol, size: 13, description: title)
        imagePosition = .imageOnly
        isBordered = false
        focusRingType = .none
        toolTip = title
        setAccessibilityLabel(title)
        setAccessibilityRole(.radioButton)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 34).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func refresh() {
        contentTintColor = isSelected ? StudioTheme.accent : .secondaryLabelColor
        setAccessibilityValue(isSelected)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected || isHovered {
            NSColor.labelColor.withAlphaComponent(isSelected ? 0.1 : 0.05).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
        super.draw(dirtyRect)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override var mouseDownCanMoveWindow: Bool { false }
}
