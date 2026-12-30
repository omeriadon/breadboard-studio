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

private extension LibraryItem {
    @MainActor
    func place(in viewModel: StudioViewModel) {
        switch self {
        case .breadboard(let kind):
            viewModel.addBreadboard(kind: kind)
        case .component(let descriptor):
            viewModel.addComponent(typeID: descriptor.typeID)
        }
    }
}

/// One table row of the library.
private enum RowItem {
    case spacer(CGFloat)
    case sectionHeader(id: String, title: String, count: Int, expanded: Bool, divided: Bool)
    case item(LibraryItem)
    case customBoardButton
    case note(String)

    var placeable: LibraryItem? {
        if case .item(let item) = self { item } else { nil }
    }
}

/// The floating component library: search, collapsible categories, click or drag to place.
@MainActor
final class ComponentLibraryPanelView: FlippedView, ScrollEdgeExtending, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let viewModel: StudioViewModel
    private let search = NSSearchField()
    private let countLabel = UI.label("", size: 10, weight: .semibold, color: .secondaryLabelColor, mono: true)
    private let headerIcon = UI.image("cpu", size: 13, color: .labelColor)
    private let table = LibraryTableView()
    private var rows: [RowItem] = []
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
        let column = NSTableColumn(identifier: .init("library"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.onWidthChange = { [weak self] in self?.noteWrappedRowHeights() }
        table.setAccessibilityLabel("Component list")

        let scroll = EdgeScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        UI.pin(ScrollEdgeBarsView(scroll: scroll, top: top, bottom: footer), to: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var query: String {
        search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func controlTextDidChange(_ notification: Notification) { update() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Return places the first match.
        guard selector == #selector(NSResponder.insertNewline(_:)), !query.isEmpty,
              let first = rows.lazy.compactMap(\.placeable).first else { return false }
        first.place(in: viewModel)
        return true
    }

    func update() {
        let custom = viewModel.document.subcircuits.map { $0.makeDescriptor() }
        templatesButton.bezelColor = StudioTheme.accent
        countLabel.stringValue = "\(ComponentCatalog.shared.allDescriptors.count + custom.count)"

        let key = contentKey(custom: custom)
        guard key != builtKey else { return }
        builtKey = key
        rows = makeRows(custom: custom)
        table.reloadData()
    }

    private func contentKey(custom: [ComponentDescriptor]) -> String {
        [
            query,
            collapsed.sorted().joined(separator: ","),
            StudioTheme.accent.description,
            viewModel.favoriteComponentIDs.joined(separator: ","),
            viewModel.recentComponentIDs.joined(separator: ","),
        ].joined(separator: "|") + custom.map { "\($0.typeID)\($0.displayName)" }.joined()
    }

    private func makeRows(custom: [ComponentDescriptor]) -> [RowItem] {
        var rows: [RowItem] = []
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
                section("favorites_recent", "Favorites & Recent", quickItems, into: &rows)
            }
        }

        let boards = BreadboardKind.allCases.filter {
            $0 != .custom && matches([$0.displayName, $0.shortName, "breadboard", "protoboard"])
        }
        section("breadboards", "Breadboards", boards.map { .breadboard($0) }, into: &rows)
        if !boards.isEmpty, !query.isEmpty || !collapsed.contains("breadboards") {
            rows.append(.customBoardButton)
        }

        for category in categories {
            let items = ComponentCatalog.shared.descriptors(in: category).filter {
                matches([$0.displayName, $0.typeID, $0.summary, category.rawValue])
            }
            section(category.rawValue, category.rawValue, items.map { .component($0) }, into: &rows)
        }

        let ics = custom.filter { matches([$0.displayName, $0.summary, "custom"]) }
        section("custom_ics", "Custom ICs", ics.map { .component($0) },
                emptyNote: query.isEmpty ? "Select parts and choose “Package as Custom IC…” to build reusable chips." : nil,
                into: &rows)

        if rows.isEmpty {
            rows.append(.note("No parts match “\(search.stringValue)”."))
        }

        // The list's 8pt padding; every row already ends in the 1pt row gap.
        rows.insert(.spacer(Self.listInset), at: 0)
        rows.append(.spacer(Self.listInset - Self.rowGap))
        return rows
    }

    private func section(
        _ id: String,
        _ title: String,
        _ items: [LibraryItem],
        emptyNote: String? = nil,
        into rows: inout [RowItem]
    ) {
        guard !items.isEmpty || emptyNote != nil else { return }
        // Searching always shows the matches.
        let expanded = !query.isEmpty || !collapsed.contains(id)
        rows.append(.sectionHeader(id: id, title: title, count: items.count, expanded: expanded, divided: !rows.isEmpty))
        guard expanded else { return }
        if items.isEmpty, let emptyNote {
            rows.append(.note(emptyNote))
        }
        rows.append(contentsOf: items.map { .item($0) })
    }

    /// Collapses or expands one section in place, leaving every other row's view alone.
    private func toggleSection(_ id: String) {
        // Anything else that changed is brought in first, so only this section differs below.
        update()
        // Searching shows every match, so there is nothing to toggle on screen.
        let searching = !query.isEmpty
        if collapsed.remove(id) == nil { collapsed.insert(id) }
        let custom = viewModel.document.subcircuits.map { $0.makeDescriptor() }
        builtKey = contentKey(custom: custom)
        let updated = makeRows(custom: custom)
        guard !searching,
              let old = Self.body(of: id, in: rows),
              let new = Self.body(of: id, in: updated) else { return }

        rows = updated
        table.beginUpdates()
        table.removeRows(at: IndexSet(integersIn: old.rows), withAnimation: .effectFade)
        table.insertRows(at: IndexSet(integersIn: new.rows), withAnimation: .effectFade)
        table.endUpdates()

        if let cell = table.view(atColumn: 0, row: new.header, makeIfNecessary: false) as? LibraryCell<SectionHeaderView>,
           case .sectionHeader(_, let title, let count, let expanded, _) = updated[new.header] {
            cell.content.setExpanded(expanded, title: title, count: count)
        }
    }

    /// A section's header row and the rows belonging to it.
    private static func body(of id: String, in rows: [RowItem]) -> (header: Int, rows: Range<Int>)? {
        guard let header = rows.firstIndex(where: {
            if case .sectionHeader(let found, _, _, _, _) = $0 { found == id } else { false }
        }) else { return nil }
        let end = rows[(header + 1)...].firstIndex {
            switch $0 {
            case .sectionHeader, .spacer: true
            default: false
            }
        } ?? rows.endIndex
        return (header, (header + 1)..<end)
    }

    // MARK: - Table

    private static let listInset: CGFloat = 8
    private static let rowGap: CGFloat = 1

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let height: CGFloat
        switch rows[row] {
        case .spacer(let space):
            return space
        case .sectionHeader(_, _, _, _, let divided):
            height = SectionHeaderView.height(divided: divided)
        case .item:
            height = LibraryRowView.height
        case .customBoardButton:
            height = ButtonCell.height
        case .note(let text):
            height = NoteCell.height(of: text, width: tableView.bounds.width - Self.listInset * 2)
        }
        return height + Self.rowGap
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .spacer:
            return nil
        case .sectionHeader(let id, let title, let count, let expanded, let divided):
            let cell = reusedCell("header") { LibraryCell(content: SectionHeaderView()) }
            cell.content.configure(title: title, count: count, expanded: expanded, divided: divided) { [weak self] in
                self?.toggleSection(id)
            }
            return cell
        case .item(let item):
            let cell = reusedCell("item") { LibraryCell(content: LibraryRowView()) }
            cell.content.configure(item: item, viewModel: viewModel) { [weak self] in
                self?.update()
            }
            return cell
        case .customBoardButton:
            return reusedCell("customBoard") { [weak viewModel] in
                ButtonCell { viewModel?.showCustomBreadboardSheet = true }
            }
        case .note(let text):
            let cell = reusedCell("note") { NoteCell() }
            cell.text = text
            return cell
        }
    }

    private func reusedCell<Cell: NSTableCellView>(_ identifier: String, make: () -> Cell) -> Cell {
        let id = NSUserInterfaceItemIdentifier(identifier)
        if let cell = table.makeView(withIdentifier: id, owner: nil) as? Cell { return cell }
        let cell = make()
        cell.identifier = id
        return cell
    }

    /// Notes wrap, so their height follows the sidebar's width.
    private func noteWrappedRowHeights() {
        let wrapped = IndexSet(rows.indices.filter { if case .note = rows[$0] { true } else { false } })
        if !wrapped.isEmpty { table.noteHeightOfRows(withIndexesChanged: wrapped) }
    }
}

// MARK: - Cells

private final class LibraryTableView: NSTableView {
    var onWidthChange: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed {
            sizeLastColumnToFit()
            onWidthChange?()
        }
    }

    /// Lets clicks and drags reach the row views and their buttons directly.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

/// A cell that lays its subviews out by hand, inside the list's side padding and above the row gap.
private class PaddedCell: NSTableCellView {
    override var isFlipped: Bool { true }

    var contentBounds: NSRect {
        NSRect(x: 8, y: 0, width: max(0, bounds.width - 16), height: max(0, bounds.height - 1))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }
}

private final class LibraryCell<Content: NSView>: PaddedCell {
    let content: Content

    init(content: Content) {
        self.content = content
        super.init(frame: .zero)
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        content.frame = contentBounds
    }
}

private final class ButtonCell: PaddedCell {
    private let button: ActionButton

    private static func makeButton(_ handler: @escaping () -> Void) -> ActionButton {
        let button = ActionButton("Custom Breadboard…", symbol: "plus", handler: handler)
        button.controlSize = .small
        button.bezelColor = nil
        button.contentTintColor = .labelColor
        return button
    }

    static let height: CGFloat = makeButton {}.intrinsicContentSize.height + StudioMetrics.spaceXS * 2

    init(handler: @escaping () -> Void) {
        button = Self.makeButton(handler)
        super.init(frame: .zero)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        button.frame = button.frame(forAlignmentRect: contentBounds.insetBy(dx: StudioMetrics.spaceXS, dy: StudioMetrics.spaceXS))
    }
}

private final class NoteCell: PaddedCell {
    private let label = UI.wrapping("", size: 11)
    private static let measure = UI.wrapping("", size: 11)

    var text = "" {
        didSet {
            label.stringValue = text
            needsLayout = true
        }
    }

    static func height(of text: String, width: CGFloat) -> CGFloat {
        measure.stringValue = text
        let bounds = NSRect(x: 0, y: 0, width: max(40, width + 4), height: .greatestFiniteMagnitude)
        return ceil(measure.cell?.cellSize(forBounds: bounds).height ?? 0)
    }

    init() {
        super.init(frame: .zero)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        label.frame = label.frame(forAlignmentRect: contentBounds)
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
    private let divider = UI.divider()
    private let chevron = NSImageView()
    private let titleLabel = SectionHeaderView.makeTitle()
    private let countLabel = SectionHeaderView.makeCount()
    private var isDivided = false

    private static let expandedChevron = StudioTheme.symbol("chevron.down", size: 8, weight: .bold)
    private static let collapsedChevron = StudioTheme.symbol("chevron.right", size: 8, weight: .bold)

    private static func makeTitle() -> NSTextField {
        UI.label("", size: StudioMetrics.sectionHeaderSize, weight: .semibold, color: .secondaryLabelColor)
    }

    private static func makeCount() -> NSTextField {
        UI.label("", size: StudioMetrics.captionSize, color: .tertiaryLabelColor, mono: true)
    }

    private static let lineHeight = max(makeTitle().intrinsicContentSize.height, makeCount().intrinsicContentSize.height)

    /// 4pt above the text (or 7 + hairline + 7 when divided) and 5pt below.
    static func height(divided: Bool) -> CGFloat {
        (divided ? 15 : 4) + lineHeight + 5
    }

    init() {
        super.init(frame: .zero)
        chevron.contentTintColor = .secondaryLabelColor
        for view in [divider, chevron, titleLabel, countLabel] as [NSView] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(title: String, count: Int, expanded: Bool, divided: Bool, toggle: @escaping () -> Void) {
        onClick = toggle
        isHovered = false
        isDivided = divided
        divider.isHidden = !divided
        titleLabel.stringValue = title
        countLabel.stringValue = "\(count)"
        setExpanded(expanded, title: title, count: count)
        needsLayout = true
    }

    func setExpanded(_ expanded: Bool, title: String, count: Int) {
        chevron.image = expanded ? Self.expandedChevron : Self.collapsedChevron
        setAccessibilityLabel("\(title), \(count) items, \(expanded ? "expanded" : "collapsed")")
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let y: CGFloat = isDivided ? 15 : 4
        let line = Self.lineHeight
        divider.frame = divider.frame(forAlignmentRect: NSRect(x: 4, y: 7, width: max(0, bounds.width - 10), height: 1))
        let chevronHeight = chevron.intrinsicContentSize.height
        chevron.frame = chevron.frame(forAlignmentRect: NSRect(x: 4, y: y + ((line - chevronHeight) / 2).rounded(), width: 10, height: chevronHeight))
        let countSize = countLabel.intrinsicContentSize
        let countX = bounds.width - 6 - countSize.width
        countLabel.frame = countLabel.frame(forAlignmentRect: NSRect(x: countX, y: y + ((line - countSize.height) / 2).rounded(), width: countSize.width, height: countSize.height))
        let titleHeight = titleLabel.intrinsicContentSize.height
        titleLabel.frame = titleLabel.frame(forAlignmentRect: NSRect(x: 20, y: y + ((line - titleHeight) / 2).rounded(), width: max(0, countX - 26), height: titleHeight))
    }
}

/// The schematic symbol tile, redrawn when the appearance flips.
private final class SchematicThumbnailView: NSImageView {
    var subject: SchematicThumbnailRenderer.Subject? {
        didSet { refresh() }
    }

    init() {
        super.init(frame: .zero)
        imageScaling = .scaleNone
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    /// A recycled row may have sat off-window while the appearance changed.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    private func refresh() {
        guard let subject else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        image = SchematicThumbnailRenderer.image(for: subject, isDark: isDark)
    }
}

/// A part or board. A click places it immediately; a drag hands it to the canvas, which
/// draws its own to-scale preview.
private final class LibraryRowView: HoverRowView, NSDraggingSource {
    /// The thumbnail plus 4pt above and below.
    static let height = SchematicThumbnailRenderer.size.height + 8

    private var item: LibraryItem?
    private weak var viewModel: StudioViewModel?
    private var onFavoritesChanged: (() -> Void)?
    private let thumbnail = SchematicThumbnailView()
    private let titleLabel = UI.label("", size: 12, weight: .bold)
    private let subtitleLabel = UI.label("", size: 10.5, color: .secondaryLabelColor)
    private let plus = UI.image("plus.circle.fill", size: 12)
    private let star = ActionButton("", symbol: nil) {}
    private var isFavorite = false
    private var downPoint: NSPoint?
    private var dragging = false

    override var isHovered: Bool {
        didSet {
            plus.alphaValue = isHovered ? 1 : 0
            updateStarAppearance()
        }
    }

    init() {
        super.init(frame: .zero)
        plus.contentTintColor = .secondaryLabelColor
        plus.alphaValue = 0
        star.isBordered = false
        star.imagePosition = .imageOnly
        star.setButtonType(.momentaryChange)
        star.handler = { [weak self] in self?.toggleFavorite() }
        for view in [thumbnail, titleLabel, subtitleLabel, star, plus] as [NSView] {
            addSubview(view)
        }
        onClick = { [weak self] in self?.place() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(item: LibraryItem, viewModel: StudioViewModel, onFavoritesChanged: @escaping () -> Void) {
        self.item = item
        self.viewModel = viewModel
        self.onFavoritesChanged = onFavoritesChanged
        downPoint = nil
        dragging = false

        let title: String, subtitle: String, help: String
        switch item {
        case .breadboard(let kind):
            title = kind.shortName
            subtitle = Self.hint(for: kind)
            thumbnail.subject = .breadboard(kind)
            help = kind.displayName
        case .component(let descriptor):
            title = descriptor.displayName
            subtitle = Self.hint(for: descriptor)
            thumbnail.subject = .component(typeID: descriptor.typeID, kind: descriptor.symbolKind)
            help = "\(descriptor.displayName) — \(descriptor.summary)"
        }
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle

        if case .component(let descriptor) = item {
            isFavorite = viewModel.isFavoriteComponent(descriptor.typeID)
            star.isHidden = false
        } else {
            isFavorite = false
            star.isHidden = true
        }
        // Also resets the plus and the star.
        isHovered = false

        toolTip = "\(help)\nClick or drag onto the canvas."
        setAccessibilityLabel("Add \(title)")
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = SchematicThumbnailRenderer.size
        thumbnail.frame = NSRect(x: 4, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)

        var trailing = bounds.width - 6
        let plusSize = plus.intrinsicContentSize
        trailing -= plusSize.width
        plus.frame = plus.frame(forAlignmentRect: NSRect(x: trailing, y: ((bounds.height - plusSize.height) / 2).rounded(), width: plusSize.width, height: plusSize.height))
        trailing -= 6
        if !star.isHidden {
            trailing -= 18
            star.frame = star.frame(forAlignmentRect: NSRect(x: trailing, y: ((bounds.height - 18) / 2).rounded(), width: 18, height: 18))
            trailing -= 6
        }

        let x = 4 + size.width + 6
        let width = max(0, trailing - x)
        let titleHeight = titleLabel.intrinsicContentSize.height
        let subtitleHeight = subtitleLabel.intrinsicContentSize.height
        let top = (bounds.height - titleHeight - 1 - subtitleHeight) / 2
        titleLabel.frame = titleLabel.frame(forAlignmentRect: NSRect(x: x, y: top, width: width, height: titleHeight))
        subtitleLabel.frame = subtitleLabel.frame(forAlignmentRect: NSRect(x: x, y: top + titleHeight + 1, width: width, height: subtitleHeight))
    }

    private func toggleFavorite() {
        guard case .component(let descriptor) = item, let viewModel else { return }
        isFavorite = viewModel.toggleFavoriteComponent(descriptor.typeID)
        updateStarAppearance()
        onFavoritesChanged?()
    }

    private func updateStarAppearance() {
        guard !star.isHidden else { return }
        let label = isFavorite ? "Remove from Favorites" : "Add to Favorites"
        star.image = isFavorite ? Self.filledStar : Self.emptyStar
        star.contentTintColor = isFavorite ? .systemYellow : .secondaryLabelColor
        star.alphaValue = isFavorite ? 1.0 : (isHovered ? 0.7 : 0.0)
        star.toolTip = label
        star.setAccessibilityLabel(label)
    }

    private static let filledStar = StudioTheme.symbol("star.fill", size: 11, description: "Remove from Favorites")
    private static let emptyStar = StudioTheme.symbol("star", size: 11, description: "Add to Favorites")

    private static var boardHints: [BreadboardKind: String] = [:]

    private static func hint(for kind: BreadboardKind) -> String {
        if let cached = boardHints[kind] { return cached }
        let hint = "\(kind.spec.holes.count) tie-points · \(kind.spec.columns) columns"
        boardHints[kind] = hint
        return hint
    }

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

    private func place() {
        guard let viewModel else { return }
        item?.place(in: viewModel)
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        dragging = false
    }

    override func mouseUp(with event: NSEvent) {
        if !dragging { super.mouseUp(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let downPoint, let item,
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
