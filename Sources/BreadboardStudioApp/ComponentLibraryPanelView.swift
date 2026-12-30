import AppKit
import CircuitCore

/// What a library row places on the canvas.
private enum LibraryItem {
    case breadboard(BreadboardKind)
    case component(ComponentDescriptor)

    var payload: String {
        switch self {
        case .breadboard(let kind):     return "breadboard:\(kind.rawValue)"
        case .component(let descriptor): return "component:\(descriptor.typeID)"
        }
    }
}

/// The floating component library: search, collapsible categories, click or drag to place.
@MainActor
final class ComponentLibraryPanelView: FlippedView, NSSearchFieldDelegate {
    private let viewModel: StudioViewModel
    private let search = NSSearchField()
    private let countLabel = UI.label("", size: 10, weight: .semibold, color: .secondaryLabelColor, mono: true)
    private let headerIcon = UI.image("cpu.fill", size: 13)
    private let list = UI.stack([], .vertical, spacing: 2, insets: NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8))
    private var templatesButton: ActionButton!
    private var collapsed: Set<String> = []
    private var builtKey = ""

    private let categories: [ComponentCategory] = [.power, .passives, .diodesLEDs, .switches, .semiconductors, .boards, .outputs]

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)

        search.placeholderString = "Search parts, MCUs…"
        search.controlSize = .regular
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.setAccessibilityLabel("Search components")

        let title = UI.label("Components", size: 13, weight: .semibold)
        let header = UI.stack([headerIcon, title, UI.spacer(), countLabel], spacing: 8)

        templatesButton = ActionButton("Starter Templates…", symbol: "sparkles.rectangle.stack.fill") { [weak viewModel] in
            viewModel?.showTemplatesSheet = true
        }
        templatesButton.controlSize = .large

        let top = UI.column([header, search], spacing: 10, insets: NSEdgeInsets(top: 12, left: 12, bottom: 10, right: 12))
        let footer = UI.column([templatesButton], insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
        let scroll = UI.scroll(list)

        UI.pin(UI.column([top, UI.divider(), scroll, UI.divider(), footer], spacing: 0), to: self)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var query: String {
        search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func controlTextDidChange(_ notification: Notification) { update() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Return places the first match.
        guard selector == #selector(NSResponder.insertNewline(_:)), !query.isEmpty,
              let first = list.arrangedSubviews.lazy.compactMap({ $0 as? LibraryRowView }).first else { return false }
        first.place()
        return true
    }

    func update() {
        let custom = viewModel.document.subcircuits.map { $0.makeDescriptor() }
        headerIcon.contentTintColor = StudioTheme.accent
        templatesButton.bezelColor = StudioTheme.accent
        countLabel.stringValue = "\(ComponentCatalog.shared.allDescriptors.count + custom.count)"

        let key = [query, collapsed.sorted().joined(separator: ","), StudioTheme.accent.description]
            .joined(separator: "|") + custom.map { "\($0.typeID)\($0.displayName)" }.joined()
        guard key != builtKey else { return }
        builtKey = key
        rebuild(custom: custom)
    }

    private func rebuild(custom: [ComponentDescriptor]) {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let query = query

        func matches(_ fields: [String]) -> Bool {
            query.isEmpty || fields.contains { $0.lowercased().contains(query) }
        }

        let boards = BreadboardKind.allCases.filter {
            $0 != .custom && matches([$0.displayName, $0.shortName, "breadboard", "protoboard"])
        }
        section("breadboards", "Breadboards", StudioTheme.breadboardSymbol,
                StudioTheme.categoryTint(.breadboards), boards.map { .breadboard($0) })
        if !boards.isEmpty, !query.isEmpty || !collapsed.contains("breadboards") {
            let custom = ActionButton("Custom Breadboard…", symbol: "plus") { [weak viewModel] in
                viewModel?.showCustomBreadboardSheet = true
            }
            custom.bezelColor = nil
            custom.contentTintColor = StudioTheme.accent
            add(custom)
        }

        for category in categories {
            let items = ComponentCatalog.shared.descriptors(in: category).filter {
                matches([$0.displayName, $0.typeID, $0.summary, category.rawValue])
            }
            section(category.rawValue, category.rawValue, StudioTheme.categorySymbol(category),
                    StudioTheme.categoryTint(category), items.map { .component($0) })
        }

        let ics = custom.filter { matches([$0.displayName, $0.summary, "custom"]) }
        section("custom_ics", "Custom ICs", StudioTheme.categorySymbol(.customICs),
                StudioTheme.categoryTint(.customICs), ics.map { .component($0) },
                emptyNote: query.isEmpty ? "Select parts and choose “Package as Custom IC…” to build reusable chips." : nil)

        if list.arrangedSubviews.isEmpty {
            add(UI.wrapping("No parts match “\(search.stringValue)”.", size: 11))
        }
    }

    private func add(_ view: NSView) {
        list.addArrangedSubview(view)
        UI.fill(view, in: list)
    }

    private func section(
        _ id: String,
        _ title: String,
        _ symbol: String,
        _ tint: NSColor,
        _ items: [LibraryItem],
        emptyNote: String? = nil
    ) {
        guard !items.isEmpty || emptyNote != nil else { return }
        // Searching always shows the matches.
        let expanded = !query.isEmpty || !collapsed.contains(id)
        add(SectionHeaderView(title: title, symbol: symbol, tint: tint, count: items.count, expanded: expanded) { [weak self] in
            guard let self else { return }
            if collapsed.remove(id) == nil { collapsed.insert(id) }
            update()
        })
        guard expanded else { return }
        if items.isEmpty, let emptyNote {
            add(UI.wrapping(emptyNote, size: 11))
        }
        for item in items {
            add(LibraryRowView(item: item, viewModel: viewModel))
        }
    }
}

/// Base for clickable rows with a hover highlight.
class HoverRowView: FlippedView {
    var isHovered = false { didSet { needsDisplay = true } }
    var isSelected = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        // Rows scrolled under a still pointer get no exit event.
        if let window, isHovered {
            isHovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    /// Labels and icons inside the row never take the click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered || isSelected else { return }
        StudioTheme.accent.withAlphaComponent(isSelected ? 0.85 : 0.12).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: StudioTheme.controlRadius, yRadius: StudioTheme.controlRadius).fill()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

private final class SectionHeaderView: HoverRowView {
    init(title: String, symbol: String, tint: NSColor, count: Int, expanded: Bool, toggle: @escaping () -> Void) {
        super.init(frame: .zero)
        onClick = toggle
        let chevron = UI.image(expanded ? "chevron.down" : "chevron.right", size: 8, weight: .bold)
        chevron.widthAnchor.constraint(equalToConstant: 10).isActive = true
        let icon = UI.image(symbol, size: 11, color: tint, weight: .semibold)
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        let row = UI.stack([
            chevron, icon,
            UI.label(title.uppercased(), size: 10.5, weight: .semibold, color: .secondaryLabelColor),
            UI.spacer(),
            UI.label("\(count)", size: 10, color: .tertiaryLabelColor, mono: true),
        ], spacing: 6)
        UI.pin(row, to: self, insets: NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6))
        setAccessibilityLabel("\(title), \(count) items, \(expanded ? "expanded" : "collapsed")")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// A part or board. A click places it immediately; a drag hands it to the canvas, which
/// draws its own to-scale preview.
private final class LibraryRowView: HoverRowView, NSDraggingSource {
    private let item: LibraryItem
    private weak var viewModel: StudioViewModel?
    private let plus = UI.image("plus.circle.fill", size: 12)
    private var downPoint: NSPoint?
    private var dragging = false

    override var isHovered: Bool {
        didSet { plus.alphaValue = isHovered ? 1 : 0 }
    }

    init(item: LibraryItem, viewModel: StudioViewModel) {
        self.item = item
        self.viewModel = viewModel
        super.init(frame: .zero)

        let title: String, subtitle: String, symbol: String, tint: NSColor, help: String
        switch item {
        case .breadboard(let kind):
            title = kind.shortName
            subtitle = "\(kind.spec.holes.count) tie-points • \(kind.spec.columns) cols"
            symbol = StudioTheme.breadboardSymbol
            tint = StudioTheme.categoryTint(.breadboards)
            help = kind.displayName
        case .component(let descriptor):
            title = descriptor.displayName
            subtitle = descriptor.summary
            symbol = StudioTheme.symbolName(for: descriptor.symbolKind)
            tint = StudioTheme.tint(for: descriptor)
            help = "\(descriptor.displayName) — \(descriptor.summary)"
        }

        let badge = BoxView(fill: tint.withAlphaComponent(0.16))
        let icon = UI.image(symbol, size: 12, color: tint, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 28),
            badge.heightAnchor.constraint(equalToConstant: 28),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])

        let text = UI.stack([
            UI.label(title, size: 12, weight: .medium),
            UI.label(subtitle, size: 10, color: .secondaryLabelColor),
        ], .vertical, spacing: 1)
        text.setContentHuggingPriority(.init(1), for: .horizontal)

        plus.contentTintColor = StudioTheme.accent
        plus.alphaValue = 0
        UI.pin(UI.stack([badge, text, plus], spacing: 9), to: self, insets: NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6))

        toolTip = "\(help)\nClick or drag onto the canvas."
        setAccessibilityLabel("Add \(title)")
        onClick = { [weak self] in self?.place() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func place() {
        switch item {
        case .breadboard(let kind):
            viewModel?.addBreadboard(kind: kind)
        case .component(let descriptor):
            viewModel?.addComponent(typeID: descriptor.typeID)
        }
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        dragging = false
    }

    override func mouseUp(with event: NSEvent) {
        if !dragging { super.mouseUp(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let downPoint,
              hypot(event.locationInWindow.x - downPoint.x, event.locationInWindow.y - downPoint.y) > 4 else { return }
        dragging = true
        let pasteboard = NSPasteboardItem()
        pasteboard.setString(item.payload, forType: .string)
        let drag = NSDraggingItem(pasteboardWriter: pasteboard)
        // A 1×1 clear image, so nothing hides the canvas's centred preview.
        let clear = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
        drag.setDraggingFrame(NSRect(origin: convert(event.locationInWindow, from: nil), size: clear.size), contents: clear)
        let session = beginDraggingSession(with: [drag], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }
}
