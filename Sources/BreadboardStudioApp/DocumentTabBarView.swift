import AppKit

/// What one document tab shows.
public struct DocumentTabItem: Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var isDirty: Bool
    public var isSimulating: Bool

    public init(id: UUID, title: String, isDirty: Bool = false, isSimulating: Bool = false) {
        self.id = id
        self.title = title
        self.isDirty = isDirty
        self.isSimulating = isSimulating
    }
}

/// The 30 pt document tab strip that sits under the window toolbar.
@MainActor
final class DocumentTabBarView: FlippedView {
    nonisolated static let height: CGFloat = 30
    private static let minTabWidth: CGFloat = 96
    private static let maxTabWidth: CGFloat = 200
    private static let spacing: CGFloat = 4

    var onSelectTab: ((UUID) -> Void)?
    var onCloseTab: ((UUID) -> Void)?
    var onNewTab: (() -> Void)?

    private let scroll = NSScrollView()
    private let strip = FlippedView()
    private var tabViews: [DocumentTabView] = []
    private var selectedID: UUID?
    private var needsReveal = false
    private lazy var newButton = ActionButton.icon("plus", label: "New Tab") { [weak self] in self?.onNewTab?() }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scroll.documentView = strip
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        addSubview(newButton)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: newButton.leadingAnchor, constant: -4),
            newButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            newButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Open documents")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.height)
    }

    func update(tabs: [DocumentTabItem], selectedID: UUID?) {
        let existing = Dictionary(tabViews.map { ($0.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        let orderChanged = tabs.map(\.id) != tabViews.map(\.item.id)
        needsReveal = needsReveal || orderChanged || self.selectedID != selectedID
        self.selectedID = selectedID

        tabViews = tabs.map { item in
            let view = existing[item.id] ?? makeTab(item)
            view.item = item
            view.isSelected = item.id == selectedID
            return view
        }
        if orderChanged {
            strip.subviews = tabViews
            needsLayout = true
        }
        if needsReveal { needsLayout = true }
    }

    private func makeTab(_ item: DocumentTabItem) -> DocumentTabView {
        let view = DocumentTabView(item: item)
        view.onSelect = { [weak self] id in self?.onSelectTab?(id) }
        view.onClose = { [weak self] id in self?.onCloseTab?(id) }
        return view
    }

    override func layout() {
        super.layout()
        let visible = scroll.contentSize
        let count = CGFloat(tabViews.count)
        let share = count > 0 ? (visible.width - Self.spacing * (count - 1)) / count : 0
        let width = min(max(share, Self.minTabWidth), Self.maxTabWidth).rounded(.down)
        var x: CGFloat = 0
        for view in tabViews {
            view.frame = NSRect(x: x, y: 3, width: width, height: Self.height - 6)
            x += width + Self.spacing
        }
        strip.frame = NSRect(x: 0, y: 0, width: max(visible.width, x - Self.spacing), height: visible.height)
        if needsReveal, visible.width > 0, let selected = tabViews.first(where: \.isSelected) {
            needsReveal = false
            strip.scrollToVisible(selected.frame)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

/// One tab: status dots, a truncating title and a close button.
@MainActor
private final class DocumentTabView: FlippedView {
    var item: DocumentTabItem { didSet { if item != oldValue { refresh() } } }
    var isSelected = false { didSet { if isSelected != oldValue { refresh() } } }
    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?

    private var isHovered = false { didSet { if isHovered != oldValue { refresh() } } }
    private let simulatingDot = UI.label("●", size: 7, color: .systemGreen)
    private let dirtyDot = UI.label("●", size: 9, color: .secondaryLabelColor)
    private let title = UI.label("", size: 11.5)
    private lazy var closeButton = ActionButton.icon("xmark", label: "Close Tab", size: 9) { [weak self] in
        guard let self else { return }
        self.onClose?(self.item.id)
    }

    init(item: DocumentTabItem) {
        self.item = item
        super.init(frame: .zero)
        simulatingDot.toolTip = "Simulating"
        dirtyDot.toolTip = "Unsaved changes"
        title.alignment = .center
        title.setContentHuggingPriority(.init(1), for: .horizontal)

        let content = UI.stack([simulatingDot, dirtyDot, title], spacing: 4)
        content.detachesHiddenViews = true
        addSubview(content)
        addSubview(closeButton)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            content.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -2),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func refresh() {
        title.stringValue = item.title
        title.font = .systemFont(ofSize: 11.5, weight: isSelected ? .medium : .regular)
        title.textColor = isSelected ? .labelColor : .secondaryLabelColor
        simulatingDot.isHidden = !item.isSimulating
        dirtyDot.isHidden = !item.isDirty
        closeButton.isHidden = !(isSelected || isHovered)
        toolTip = item.title

        var status = [item.title]
        if item.isDirty { status.append("unsaved changes") }
        if item.isSimulating { status.append("simulating") }
        setAccessibilityLabel(status.joined(separator: ", "))
        setAccessibilityValue(isSelected)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: StudioTheme.controlRadius, yRadius: StudioTheme.controlRadius)
        if isSelected {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
            path.stroke()
            StudioTheme.accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: 10, y: bounds.height - 2.5, width: max(0, bounds.width - 20), height: 2),
                         xRadius: 1, yRadius: 1).fill()
        } else if isHovered {
            NSColor.labelColor.withAlphaComponent(0.05).setFill()
            path.fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        if let window {
            isHovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    /// Labels and dots must not swallow clicks meant for the tab.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit.isDescendant(of: closeButton) ? hit : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        onSelect?(item.id)
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClose?(item.id)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?(item.id)
        return true
    }
}
