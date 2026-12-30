import AppKit
import CircuitCore

/// One electrical net as listed in the Outline & Nets tab.
struct OutlineNetEntry: Equatable, Sendable {
    let id: Int
    var name: String
    var pinCount: Int
    /// Preformatted live voltage, e.g. "5.00 V". `nil` outside Simulate mode.
    var voltage: String? = nil
}

extension NetLabelStyle {
    var title: String {
        switch self {
        case .local: return "Local"
        case .globalPower: return "Global Power"
        case .ground: return "Ground"
        }
    }
}

/// The Left Sidebar's **Outline & Nets** tab: a searchable list of everything on the canvas
/// and of the circuit's electrical nets.
@MainActor
final class OutlineNetsPanelView: FlippedView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    enum Section: Int {
        case parts, nets
    }

    private enum Target: Hashable {
        case header(String)
        case breadboard(UUID)
        case component(UUID)
        case label(UUID)
        case netLabel(UUID)
        case net(Int)
    }

    private struct Row: Equatable {
        var target: Target
        var title: String
        var subtitle = ""
        var trailing = ""
        var symbol = ""

        var isHeader: Bool {
            if case .header = target { return true }
            return false
        }
    }

    var onSelectComponent: ((UUID) -> Void)?
    var onSelectBreadboard: ((UUID) -> Void)?
    var onSelectLabel: ((UUID) -> Void)?
    var onSelectNet: ((Int) -> Void)?

    private let sectionControl = NSSegmentedControl(
        labels: ["Parts & Boards", "Electrical Nets"], trackingMode: .selectOne, target: nil, action: nil
    )
    private let search = NSSearchField()
    private let table = OutlineTableView()
    private let empty = UI.wrapping("", size: 11.5)

    private var document = CircuitDocument()
    private var nets: [OutlineNetEntry] = []
    private var rows: [Row] = []
    private var selection: Target?
    private var isSyncingSelection = false

    var section: Section {
        get { Section(rawValue: sectionControl.selectedSegment) ?? .parts }
        set {
            sectionControl.selectedSegment = newValue.rawValue
            rebuild()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        sectionControl.selectedSegment = Section.parts.rawValue
        sectionControl.segmentDistribution = .fillEqually
        sectionControl.controlSize = .small
        sectionControl.target = self
        sectionControl.action = #selector(sectionChanged)
        sectionControl.setAccessibilityLabel("Outline section")

        search.controlSize = .small
        search.font = .systemFont(ofSize: 11)
        search.delegate = self
        search.sendsSearchStringImmediately = true

        let column = NSTableColumn(identifier: .init("outline"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.onKeyboardSelection = { [weak self] in self?.activate(self?.table.selectedRow ?? -1) }
        table.setAccessibilityLabel("Circuit outline")

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        empty.alignment = .center

        for view in [sectionControl, search, scroll, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            sectionControl.topAnchor.constraint(equalTo: topAnchor, constant: StudioMetrics.panelVertical),
            sectionControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: StudioMetrics.panelHorizontal),
            sectionControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -StudioMetrics.panelHorizontal),
            search.topAnchor.constraint(equalTo: sectionControl.bottomAnchor, constant: StudioMetrics.spaceMD),
            search.leadingAnchor.constraint(equalTo: sectionControl.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: sectionControl.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: StudioMetrics.spaceSM),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 28),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: StudioMetrics.spaceXL),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -StudioMetrics.spaceXL),
        ])
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Input

    /// Refreshes both lists. Cheap to call repeatedly; unchanged rows are left alone.
    func update(document: CircuitDocument, nets: [OutlineNetEntry]) {
        self.document = document
        self.nets = nets
        rebuild()
    }

    /// Mirrors a selection made elsewhere (the canvas) without firing callbacks.
    func setSelection(id: UUID?) {
        guard let id else {
            if case .net = selection { return }
            selection = nil
            syncSelection(scrolling: false)
            return
        }
        if document.components.contains(where: { $0.id == id }) {
            selection = .component(id)
        } else if document.breadboards.contains(where: { $0.id == id }) {
            selection = .breadboard(id)
        } else if document.netLabels.contains(where: { $0.id == id }) {
            selection = .netLabel(id)
        } else {
            selection = .label(id)
        }
        syncSelection(scrolling: true)
    }

    /// Mirrors a highlighted net without firing callbacks.
    func setSelectedNet(_ net: Int?) {
        if let net {
            selection = .net(net)
        } else if case .net = selection {
            selection = nil
        }
        syncSelection(scrolling: net != nil)
    }

    // MARK: - Rows

    private func rebuild() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        search.placeholderString = section == .parts ? "Filter parts and boards" : "Filter nets"

        let updated = section == .parts ? partRows(query) : netRows(query)
        let isBlank = section == .parts
            ? document.breadboards.isEmpty && document.components.isEmpty && document.labels.isEmpty
                && document.netLabels.isEmpty
            : nets.isEmpty
        empty.isHidden = !updated.isEmpty
        if !updated.isEmpty {
            empty.stringValue = ""
        } else if !isBlank {
            empty.stringValue = "No matches"
        } else if section == .parts {
            empty.stringValue = "Nothing on the bench yet.\nDrag a breadboard or part onto the canvas."
        } else {
            empty.stringValue = "No electrical nets yet.\nConnect parts with wires or a breadboard."
        }

        guard updated != rows else { return }
        let sameShape = updated.map(\.target) == rows.map(\.target)
        rows = updated
        isSyncingSelection = true
        if sameShape {
            // Live voltages change often; keep scroll position and hover state.
            table.reloadData(forRowIndexes: IndexSet(rows.indices), columnIndexes: IndexSet(integer: 0))
        } else {
            table.reloadData()
        }
        isSyncingSelection = false
        syncSelection(scrolling: false)
    }

    private func partRows(_ query: String) -> [Row] {
        let boards = document.breadboards.map { board in
            Row(target: .breadboard(board.id), title: board.label, subtitle: board.kind.displayName,
                symbol: StudioTheme.breadboardSymbol)
        }
        let components = document.components
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            .map { component in
                let descriptor = document.descriptor(for: component.typeID)
                return Row(
                    target: .component(component.id),
                    title: component.label,
                    subtitle: descriptor?.displayName ?? component.typeID,
                    trailing: descriptor.map { Self.valueText(component, $0) } ?? "",
                    symbol: descriptor.map { StudioTheme.symbolName(for: $0.symbolKind) } ?? "questionmark.square.dashed"
                )
            }
        let labels = document.labels.map { label in
            Row(target: .label(label.id),
                title: label.text.replacingOccurrences(of: "\n", with: " "),
                symbol: "textformat")
        }

        let netLabels = document.netLabels
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { label in
                let style: NetLabelStyle = label.isGround ? .ground
                    : label.isGlobalPower ? .globalPower : label.style
                let symbol: String
                switch style {
                case .local: symbol = "tag"
                case .globalPower: symbol = "bolt.fill"
                case .ground: symbol = "arrow.down.to.line"
                }
                return Row(target: .netLabel(label.id),
                           title: label.normalizedName.isEmpty ? "?" : label.normalizedName,
                           subtitle: style.title, symbol: symbol)
            }

        let groups = [("Boards", boards), ("Components", components), ("Labels", labels), ("Net Labels", netLabels)]
        return groups.flatMap { name, group in
            let matches = group.filter { Self.matches($0, query) }
            guard !matches.isEmpty else { return [Row]() }
            return [Row(target: .header(name), title: name, trailing: "\(matches.count)")] + matches
        }
    }

    private func netRows(_ query: String) -> [Row] {
        nets.map { net in
            Row(target: .net(net.id), title: net.name,
                subtitle: net.pinCount == 1 ? "1 pin" : "\(net.pinCount) pins",
                trailing: net.voltage ?? "", symbol: "point.3.connected.trianglepath.dotted")
        }
        .filter { Self.matches($0, query) }
    }

    private static func matches(_ row: Row, _ query: String) -> Bool {
        query.isEmpty || [row.title, row.subtitle, row.trailing].contains { $0.localizedStandardContains(query) }
    }

    private static func valueText(_ component: ComponentInstance, _ descriptor: ComponentDescriptor) -> String {
        func value(_ key: String) -> PropertyValue? {
            component.properties[key] ?? descriptor.properties.first { $0.key == key }?.defaultValue
        }
        func format(_ key: String, _ unit: String) -> String {
            value(key)?.doubleValue.map { EngineeringFormatter.format($0, unit: unit) } ?? ""
        }

        switch descriptor.simulationModelID {
        case "resistor", "potentiometer", "buzzer", "dc_motor", "speaker": return format("resistance", "Ω")
        case "capacitor": return format("capacitance", "F")
        case "inductor": return format("inductance", "H")
        case "voltage_source": return format("voltage", "V")
        case "zener_diode": return format("zenerVoltage", "V")
        case "fuse": return format("maxCurrent", "A")
        case "thermistor": return format("nominalResistance", "Ω")
        case "lipo_pack": return value("cells")?.stringValue ?? ""
        case "led", "led_bar_graph": return value("color")?.stringValue ?? ""
        default: return ""
        }
    }

    // MARK: - Actions

    @objc private func sectionChanged() {
        rebuild()
    }

    func controlTextDidChange(_ notification: Notification) {
        rebuild()
    }

    @objc private func clicked() {
        activate(table.clickedRow)
    }

    private func activate(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        let target = rows[index].target
        switch target {
        case .header: return
        case .breadboard(let id): selection = target; onSelectBreadboard?(id)
        case .component(let id): selection = target; onSelectComponent?(id)
        case .label(let id): selection = target; onSelectLabel?(id)
        // `StudioViewModel.selection` files the ID under `netLabelIDs`.
        case .netLabel(let id): selection = target; onSelectLabel?(id)
        case .net(let net): selection = target; onSelectNet?(net)
        }
    }

    private func syncSelection(scrolling: Bool) {
        isSyncingSelection = true
        defer { isSyncingSelection = false }
        guard let index = rows.firstIndex(where: { $0.target == selection }) else {
            table.deselectAll(nil)
            return
        }
        guard table.selectedRow != index else { return }
        table.selectRowIndexes([index], byExtendingSelection: false)
        if scrolling { table.scrollRowToVisible(index) }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let item = rows[row]
        if item.isHeader { return 22 }
        return item.subtitle.isEmpty ? 26 : 34
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        !rows[row].isHeader
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        OutlineRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let cell = NSTableCellView()
        let content: NSStackView

        if item.isHeader {
            content = UI.sectionHeader(item.title, detail: item.trailing)
        } else {
            let icon = UI.image(item.symbol, size: 12)
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            let title = UI.label(item.title, size: 12, weight: .medium)
            var text: [NSView] = [title]
            if !item.subtitle.isEmpty {
                text.append(UI.label(item.subtitle, size: 10, color: .secondaryLabelColor))
            }
            let names = UI.stack(text, .vertical, spacing: 0)
            names.setHuggingPriority(.init(1), for: .horizontal)
            let trailing = UI.label(item.trailing, size: 11, color: .secondaryLabelColor, digits: true)
            trailing.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            trailing.setContentHuggingPriority(.required, for: .horizontal)
            content = UI.stack([icon, names, trailing], spacing: 7)
            cell.toolTip = [item.title, item.subtitle, item.trailing].filter { !$0.isEmpty }.joined(separator: " · ")
        }

        cell.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Clicks and arrow keys activate through their own paths; this only covers
        // selection changes from accessibility clients and type select.
        guard !isSyncingSelection, NSApp.currentEvent.map({ ![.leftMouseDown, .leftMouseUp, .leftMouseDragged, .keyDown].contains($0.type) }) ?? true else { return }
        activate(table.selectedRow)
    }
}

/// Reports selection moves made with the keyboard.
private final class OutlineTableView: NSTableView {
    var onKeyboardSelection: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let previous = selectedRow
        super.keyDown(with: event)
        if selectedRow != previous { onKeyboardSelection?() }
    }
}

/// A rounded accent selection with a fainter hover state.
private final class OutlineRowView: NSTableRowView {
    private var isHovered = false { didSet { needsDisplay = true } }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            isHovered = bounds.contains(point)
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isHovered, !isSelected, isSelectable else { return }
        fill(NSColor.labelColor.withAlphaComponent(0.06))
    }

    override func drawSelection(in dirtyRect: NSRect) {
        fill(StudioTheme.accent.withAlphaComponent(0.22))
    }

    /// Section headers (22 pt) are shorter than any item row and take no hover.
    private var isSelectable: Bool { bounds.height > 23 }

    private func fill(_ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 0),
                     xRadius: StudioTheme.controlRadius, yRadius: StudioTheme.controlRadius).fill()
    }
}
