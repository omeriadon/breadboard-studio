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
    private let headerIcon = UI.image("cpu", size: 13, color: .labelColor)
    private let list = UI.stack([], .vertical, spacing: 1, insets: NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8))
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

        let title = UI.label("Components", size: StudioMetrics.panelTitleSize, weight: .semibold)
        let header = UI.stack([headerIcon, title, UI.spacer(), countLabel], spacing: StudioMetrics.spaceMD)

        templatesButton = ActionButton("Starter Templates…", symbol: "sparkles.rectangle.stack.fill") { [weak viewModel] in
            viewModel?.showTemplatesSheet = true
        }
        templatesButton.controlSize = .regular

        let top = UI.column([header, search], spacing: StudioMetrics.spaceMD,
                            insets: NSEdgeInsets(top: StudioMetrics.panelVertical, left: StudioMetrics.panelHorizontal,
                                                 bottom: StudioMetrics.panelVertical, right: StudioMetrics.panelHorizontal))
        let footer = UI.column([templatesButton],
                               insets: NSEdgeInsets(top: StudioMetrics.spaceMD, left: StudioMetrics.panelHorizontal,
                                                    bottom: StudioMetrics.panelVertical, right: StudioMetrics.panelHorizontal))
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
        templatesButton.bezelColor = StudioTheme.accent
        countLabel.stringValue = "\(ComponentCatalog.shared.allDescriptors.count + custom.count)"

        let favorites = viewModel.favoriteComponentIDs
        let recents = viewModel.recentComponentIDs
        let key = [
            query,
            collapsed.sorted().joined(separator: ","),
            StudioTheme.accent.description,
            favorites.joined(separator: ","),
            recents.joined(separator: ","),
        ].joined(separator: "|") + custom.map { "\($0.typeID)\($0.displayName)" }.joined()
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

        // Favorites & Recent strip at the top (hidden when empty and when searching).
        if query.isEmpty {
            let customByID = Dictionary(uniqueKeysWithValues: custom.map { ($0.typeID, $0) })
            func resolve(_ typeID: String) -> ComponentDescriptor? {
                ComponentCatalog.shared.descriptor(for: typeID) ?? customByID[typeID]
            }
            var seen = Set<String>()
            var quickItems: [LibraryItem] = []
            for id in viewModel.favoriteComponentIDs {
                if seen.insert(id).inserted, let desc = resolve(id) {
                    quickItems.append(.component(desc))
                }
            }
            for id in viewModel.recentComponentIDs {
                if seen.insert(id).inserted, let desc = resolve(id) {
                    quickItems.append(.component(desc))
                }
            }
            if !quickItems.isEmpty {
                section("favorites_recent", "Favorites & Recent", quickItems)
            }
        }

        let boards = BreadboardKind.allCases.filter {
            $0 != .custom && matches([$0.displayName, $0.shortName, "breadboard", "protoboard"])
        }
        section("breadboards", "Breadboards", boards.map { .breadboard($0) })
        if !boards.isEmpty, !query.isEmpty || !collapsed.contains("breadboards") {
            let custom = ActionButton("Custom Breadboard…", symbol: "plus") { [weak viewModel] in
                viewModel?.showCustomBreadboardSheet = true
            }
            custom.controlSize = .small
            custom.bezelColor = nil
            custom.contentTintColor = .labelColor
            let holder = UI.column([custom], insets: NSEdgeInsets(top: StudioMetrics.spaceXS, left: StudioMetrics.spaceXS, bottom: StudioMetrics.spaceXS, right: StudioMetrics.spaceXS))
            add(holder)
        }

        for category in categories {
            let items = ComponentCatalog.shared.descriptors(in: category).filter {
                matches([$0.displayName, $0.typeID, $0.summary, category.rawValue])
            }
            section(category.rawValue, category.rawValue, items.map { .component($0) })
        }

        let ics = custom.filter { matches([$0.displayName, $0.summary, "custom"]) }
        section("custom_ics", "Custom ICs", ics.map { .component($0) },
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
        _ items: [LibraryItem],
        emptyNote: String? = nil
    ) {
        guard !items.isEmpty || emptyNote != nil else { return }
        // Searching always shows the matches.
        let expanded = !query.isEmpty || !collapsed.contains(id)
        let divided = !list.arrangedSubviews.isEmpty
        add(SectionHeaderView(title: title, count: items.count, expanded: expanded, divided: divided) { [weak self] in
            guard let self else { return }
            if collapsed.remove(id) == nil { collapsed.insert(id) }
            update()
        })
        guard expanded else { return }
        if items.isEmpty, let emptyNote {
            add(UI.wrapping(emptyNote, size: 11))
        }
        for item in items {
            add(LibraryRowView(item: item, viewModel: viewModel) { [weak self] in
                self?.update()
            })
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
    init(title: String, count: Int, expanded: Bool, divided: Bool, toggle: @escaping () -> Void) {
        super.init(frame: .zero)
        onClick = toggle
        let chevron = UI.image(expanded ? "chevron.down" : "chevron.right", size: 8, weight: .bold)
        chevron.widthAnchor.constraint(equalToConstant: 10).isActive = true
        let row = UI.stack([
            chevron,
            UI.label(title, size: StudioMetrics.sectionHeaderSize, weight: .semibold, color: .secondaryLabelColor),
            UI.spacer(),
            UI.label("\(count)", size: StudioMetrics.captionSize, color: .tertiaryLabelColor, mono: true),
        ], spacing: StudioMetrics.spaceSM)
        let content = divided
            ? UI.column([UI.divider(), row], spacing: 7, insets: NSEdgeInsets(top: 7, left: 0, bottom: 0, right: 0))
            : row
        UI.pin(content, to: self, insets: NSEdgeInsets(top: divided ? 0 : 4, left: 4, bottom: 5, right: 6))
        setAccessibilityLabel("\(title), \(count) items, \(expanded ? "expanded" : "collapsed")")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// The schematic symbol tile, redrawn when the appearance flips.
private final class SchematicThumbnailView: NSImageView {
    private let subject: SchematicThumbnailRenderer.Subject

    init(subject: SchematicThumbnailRenderer.Subject) {
        self.subject = subject
        super.init(frame: .zero)
        imageScaling = .scaleNone
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: SchematicThumbnailRenderer.size.width),
            heightAnchor.constraint(equalToConstant: SchematicThumbnailRenderer.size.height),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    private func refresh() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        image = SchematicThumbnailRenderer.image(for: subject, isDark: isDark)
    }
}

/// A part or board. A click places it immediately; a drag hands it to the canvas, which
/// draws its own to-scale preview.
private final class LibraryRowView: HoverRowView, NSDraggingSource {
    private let item: LibraryItem
    private weak var viewModel: StudioViewModel?
    private let plus = UI.image("plus.circle.fill", size: 12)
    private var starButton: ActionButton?
    private var isFavorite = false
    private var downPoint: NSPoint?
    private var dragging = false

    override var isHovered: Bool {
        didSet {
            plus.alphaValue = isHovered ? 1 : 0
            updateStarAppearance()
        }
    }

    init(item: LibraryItem, viewModel: StudioViewModel, onFavoritesChanged: (() -> Void)? = nil) {
        self.item = item
        self.viewModel = viewModel
        super.init(frame: .zero)

        let title: String, subtitle: String, help: String
        let subject: SchematicThumbnailRenderer.Subject
        let componentTypeID: String?
        switch item {
        case .breadboard(let kind):
            title = kind.shortName
            subtitle = "\(kind.spec.holes.count) tie-points · \(kind.spec.columns) columns"
            subject = .breadboard(kind)
            help = kind.displayName
            componentTypeID = nil
        case .component(let descriptor):
            title = descriptor.displayName
            subtitle = Self.hint(for: descriptor)
            subject = .component(typeID: descriptor.typeID, kind: descriptor.symbolKind)
            help = "\(descriptor.displayName) — \(descriptor.summary)"
            componentTypeID = descriptor.typeID
        }

        let titleLabel = UI.label(title, size: 12, weight: .bold)
        let subtitleLabel = UI.label(subtitle, size: 10.5, color: .secondaryLabelColor)
        for label in [titleLabel, subtitleLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let text = UI.stack([titleLabel, subtitleLabel], .vertical, spacing: 1)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        plus.contentTintColor = .secondaryLabelColor
        plus.alphaValue = 0
        let thumbnail = SchematicThumbnailView(subject: subject)

        var rowViews: [NSView] = [thumbnail, text]
        if let typeID = componentTypeID {
            isFavorite = viewModel.isFavoriteComponent(typeID)
            let star = ActionButton("", symbol: nil) { [weak self, weak viewModel] in
                guard let self, let viewModel else { return }
                self.isFavorite = viewModel.toggleFavoriteComponent(typeID)
                self.updateStarAppearance()
                onFavoritesChanged?()
            }
            star.isBordered = false
            star.imagePosition = .imageOnly
            star.setButtonType(.momentaryChange)
            star.translatesAutoresizingMaskIntoConstraints = false
            star.widthAnchor.constraint(equalToConstant: 18).isActive = true
            star.heightAnchor.constraint(equalToConstant: 18).isActive = true
            starButton = star
            updateStarAppearance()
            rowViews.append(star)
        }
        rowViews.append(plus)

        UI.pin(UI.stack(rowViews, spacing: 6), to: self, insets: NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 6))

        toolTip = "\(help)\nClick or drag onto the canvas."
        setAccessibilityLabel("Add \(title)")
        onClick = { [weak self] in self?.place() }
    }

    private func updateStarAppearance() {
        guard let star = starButton else { return }
        let symbolName = isFavorite ? "star.fill" : "star"
        let label = isFavorite ? "Remove from Favorites" : "Add to Favorites"
        star.image = StudioTheme.symbol(symbolName, size: 11, weight: .medium, description: label)
        star.contentTintColor = isFavorite ? .systemYellow : .secondaryLabelColor
        star.alphaValue = isFavorite ? 1.0 : (isHovered ? 0.7 : 0.0)
        star.toolTip = label
        star.setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The default value where a part has one that identifies it, else the first clause of its summary.
    private static func hint(for descriptor: ComponentDescriptor) -> String {
        let valueKeys = ["resistance": "Ω", "capacitance": "F", "inductance": "H", "voltage": "V"]
        for property in descriptor.properties {
            if let unit = valueKeys[property.key], let value = property.defaultValue.doubleValue {
                return EngineeringFormatter.format(value, unit: unit)
            }
        }
        var summary = descriptor.summary
        for separator in [". ", ": ", "; ", ", ", " (", " with "] {
            if let range = summary.range(of: separator) { summary = String(summary[..<range.lowerBound]) }
        }
        return summary.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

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
