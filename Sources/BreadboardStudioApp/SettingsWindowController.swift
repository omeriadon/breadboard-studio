import AppKit
import CircuitCanvas
import CircuitCore

private enum SettingsTab: String, CaseIterable {
    case general = "General"
    case appearance = "Appearance"
    case canvas = "Canvas & Grid"
    case wiring = "Wiring"
    case simulation = "Simulation"
    case export = "Export"

    var systemImage: String {
        switch self {
        case .general:    return "gearshape"
        case .appearance: return "paintpalette"
        case .canvas:     return "grid"
        case .wiring:     return "point.topleft.down.curvedto.point.bottomright.up"
        case .simulation: return "waveform.path.ecg"
        case .export:     return "square.and.arrow.up"
        }
    }
}

/// The `⌘,` window: a source list beside one inset preference pane per tab.
@MainActor
final class SettingsWindowController: NSWindowController {
    init(settings: StudioSettings) {
        let detail = SettingsDetailController(settings: settings)
        let sidebar = SettingsSidebarController { detail.select($0) }

        let split = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.canCollapse = false
        sidebarItem.minimumThickness = 190
        sidebarItem.maximumThickness = 190
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: detail))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = split
        window.setContentSize(NSSize(width: 760, height: 540))
        window.title = "Settings"
        window.toolbar = NSToolbar(identifier: "SettingsToolbar")
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

// MARK: - Sidebar

private final class SettingsSidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let onSelect: (SettingsTab) -> Void
    private let table = NSTableView()

    init(onSelect: @escaping (SettingsTab) -> Void) {
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("tab")))
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .medium
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Settings Sections")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        view = scroll
        table.reloadData()
        table.selectRowIndexes([0], byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { SettingsTab.allCases.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let tab = SettingsTab.allCases[row]
        let cell = NSTableCellView()
        let icon = NSImageView(image: StudioTheme.symbol(tab.systemImage, size: 13))
        let label = NSTextField(labelWithString: tab.rawValue)
        cell.imageView = icon
        cell.textField = label
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        UI.pin(UI.stack([icon, label], spacing: 6), to: cell, insets: NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard SettingsTab.allCases.indices.contains(table.selectedRow) else { return }
        onSelect(SettingsTab.allCases[table.selectedRow])
    }
}

// MARK: - Detail

private final class SettingsDetailController: NSViewController {
    private let settings: StudioSettings
    private var tab = SettingsTab.general
    private let form = UI.stack([], .vertical, spacing: 18, insets: NSEdgeInsets(top: 8, left: 20, bottom: 20, right: 20))
    private var scroll: NSScrollView!
    private var observer: Coalescer?
    private var updaters: [() -> Void] = []
    private var groupRows: [NSView] = []

    init(settings: StudioSettings) {
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        scroll = UI.scroll(form)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let content = FlippedView()
        content.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        view = content
        observer = Coalescer([settings.objectWillChange]) { [weak self] in self?.update() }
        select(tab)
    }

    func select(_ newTab: SettingsTab) {
        tab = newTab
        guard isViewLoaded else { return }
        view.window?.makeFirstResponder(nil)
        view.window?.title = newTab.rawValue
        updaters = []
        form.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buildTab()
        update()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func update() {
        updaters.forEach { $0() }
    }

    private func confirmReset() {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Reset all settings to their defaults?"
        alert.addButton(withTitle: "Reset All Settings").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn else { return }
                self?.settings.resetToDefaults()
                self?.update()
            }
        }
    }

    // MARK: - Form Building

    private func add(_ view: NSView) {
        form.addArrangedSubview(view)
        UI.fill(view, in: form)
    }

    private func group(_ title: String, _ build: () -> Void) {
        groupRows = []
        build()
        var views: [NSView] = []
        for (index, row) in groupRows.enumerated() {
            if index > 0 { views.append(UI.divider()) }
            views.append(row)
        }
        let box = BoxView(fill: NSColor.labelColor.withAlphaComponent(0.04),
                          stroke: NSColor.labelColor.withAlphaComponent(0.08), radius: StudioTheme.cardRadius)
        UI.pin(UI.column(views, spacing: 8, insets: NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)), to: box)
        add(UI.column([UI.label(title, size: 13, weight: .semibold), box], spacing: 6))
    }

    private func row(_ title: String, _ control: NSView, _ updater: @escaping () -> Void) {
        control.setAccessibilityLabel(title)
        let stack = UI.stack([UI.label(title, size: 13), UI.spacer(), control], spacing: 10)
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        groupRows.append(stack)
        updaters.append(updater)
    }

    private func toggle(_ title: String, _ path: ReferenceWritableKeyPath<StudioSettings, Bool>) {
        let settings = settings
        let control = ActionSwitch(isOn: settings[keyPath: path]) { settings[keyPath: path] = $0 }
        control.controlSize = .small
        row(title, control) { control.state = settings[keyPath: path] ? .on : .off }
    }

    private func popUp<Value: Equatable>(
        _ title: String,
        _ path: ReferenceWritableKeyPath<StudioSettings, Value>,
        _ values: [Value],
        _ name: (Value) -> String
    ) {
        let settings = settings
        let control = ChoicePopUp(values, selected: settings[keyPath: path], title: name) { settings[keyPath: path] = $0 }
        row(title, control) { control.select(settings[keyPath: path]) }
    }

    private func choice<Choice: SettingChoice>(_ title: String, _ path: ReferenceWritableKeyPath<StudioSettings, Choice>) {
        popUp(title, path, Array(Choice.allCases), \.title)
    }

    private func slider(
        _ title: String,
        _ path: ReferenceWritableKeyPath<StudioSettings, Double>,
        _ range: ClosedRange<Double>,
        step: Double,
        format: String
    ) {
        let settings = settings
        let control = ActionSlider(value: settings[keyPath: path], range: range) {
            // Rounding here keeps the track free of tick marks.
            settings[keyPath: path] = ($0 / step).rounded() * step
        }
        control.translatesAutoresizingMaskIntoConstraints = false
        control.widthAnchor.constraint(equalToConstant: 180).isActive = true
        let readout = UI.label("", size: 12, digits: true)
        readout.alignment = .right
        readout.translatesAutoresizingMaskIntoConstraints = false
        readout.widthAnchor.constraint(equalToConstant: 56).isActive = true
        row(title, UI.stack([control, readout])) {
            if !control.isTracking { control.doubleValue = settings[keyPath: path] }
            readout.stringValue = String(format: format, settings[keyPath: path])
        }
    }

    private func themePicker() {
        let settings = settings
        let cards = CanvasThemePreset.allCases.map { preset in
            let card = ThemeSwatchCard(preset: preset)
            card.onClick = { settings.themePreset = preset }
            updaters.append { card.isSelected = settings.themePreset == preset }
            return card
        }
        let rows = stride(from: 0, to: cards.count, by: 3).map { start -> NSView in
            var views: [NSView] = Array(cards[start..<min(start + 3, cards.count)])
            while views.count < 3 { views.append(NSView()) }
            let row = UI.stack(views, spacing: 12, alignment: .height)
            row.distribution = .fillEqually
            row.heightAnchor.constraint(equalToConstant: 112).isActive = true
            return row
        }
        add(UI.column([UI.label("Visual Theme", size: 13, weight: .semibold)] + rows, spacing: 10))
    }

    private func buildTab() {
        switch tab {
        case .general:
            group("Behavior") {
                toggle("Confirm before deleting breadboards with parts", \.confirmBreadboardDelete)
                toggle("Show toast notifications", \.showToasts)
                toggle("Auto-zoom to fit on template load", \.zoomToFitOnLoad)
            }
            let reset = ActionButton("Reset to Defaults…") { [weak self] in self?.confirmReset() }
            add(UI.stack([UI.spacer(), reset]))
        case .appearance:
            themePicker()
            group("Interface") {
                choice("Appearance", \.theme)
                choice("Accent color", \.accent)
            }
            group("Circuit") {
                popUp("Default breadboard finish", \.breadboardFinish, StudioSettings.finishes) { $0 }
                popUp("Component rendering", \.renderStyle, ComponentRenderStyle.allCases.map { $0 }, \.displayName)
            }
        case .canvas:
            group("Grid") {
                popUp("Grid style", \.gridStyle, CanvasGridStyle.allCases.map { $0 }, \.displayName)
                popUp("Major grid interval", \.majorGridInterval, [4, 5, 8, 10]) { "\($0)" }
                toggle("Snap to grid by default", \.snapToGrid)
                toggle("Show mini-map", \.showMiniMap)
                toggle("Full-screen crosshair cursor", \.showFullCrosshair)
            }
            group("Labels & Hover") {
                toggle("Show pin labels", \.showPinLabels)
                toggle("Show reference designators", \.showReferenceDesignators)
                toggle("Show component values", \.showComponentValues)
                toggle("Show floating hover tooltips", \.showHoverTooltips)
                toggle("Highlight connected net on hover", \.highlightConnectedNet)
            }
            group("Zoom") {
                slider("Zoom sensitivity", \.zoomSensitivity, 0.5...2.0, step: 0.1, format: "%.1f×")
                toggle("Invert scroll-wheel zoom", \.invertScrollZoom)
            }
        case .wiring:
            group("Behavior") {
                toggle("Auto-wire from nodes in Select mode", \.autoWireOnNodeClick)
            }
            group("New Wires") {
                popUp("Routing style", \.wireRoutingStyle, WireRoutingStyle.allCases.map { $0 }, \.rawValue)
                popUp("Wire color", \.wireColor, WireColor.allCases.map { $0 }, \.rawValue)
                slider("Stroke thickness", \.wireThickness, 1.5...4.5, step: 0.1, format: "%.1f pt")
            }
        case .simulation:
            group("Solver") {
                slider("Default simulation speed", \.defaultSimulationSpeed, 0.25...2.0, step: 0.25, format: "%.2f×")
            }
            group("Simulate Mode Overlays") {
                toggle("Show animated current flow", \.showCurrentFlow)
                slider("Current flow speed", \.currentFlowSpeed, 0.5...2.5, step: 0.1, format: "%.1f×")
                toggle("Show voltage heat-map", \.showVoltageColors)
            }
        case .export:
            group("Images") {
                popUp("Default PNG scale", \.exportScale, [1, 2, 3, 4]) { "\($0)×" }
                toggle("Include grid", \.exportIncludesGrid)
                toggle("Include simulation overlays", \.exportIncludesSimulation)
            }
            group("Bill of Materials") {
                choice("Default BOM format", \.bomFormat)
            }
        }
    }
}

// MARK: - Theme Swatch

/// A miniature canvas drawn in a theme's own colors.
private final class ThemeSwatchCard: HoverRowView {
    private let preset: CanvasThemePreset

    init(preset: CanvasThemePreset) {
        self.preset = preset
        super.init(frame: .zero)
        toolTip = preset.displayName
        setAccessibilityLabel("\(preset.displayName) theme")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func isAccessibilitySelected() -> Bool { isSelected }

    override func draw(_ dirtyRect: NSRect) {
        let colors = CanvasTheme.previewColors(for: preset)
        // Flipped view: y grows downwards.
        let canvas = NSRect(x: 3, y: 3, width: bounds.width - 6, height: bounds.height - 25)
        let outline = NSBezierPath(roundedRect: canvas, xRadius: StudioTheme.cardRadius, yRadius: StudioTheme.cardRadius)

        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        colors.background.setFill()
        canvas.fill()

        let grid = NSBezierPath()
        grid.lineWidth = 0.5
        for x in stride(from: canvas.minX + 10, to: canvas.maxX, by: 12) {
            grid.move(to: NSPoint(x: x, y: canvas.minY))
            grid.line(to: NSPoint(x: x, y: canvas.maxY))
        }
        for y in stride(from: canvas.minY + 10, to: canvas.maxY, by: 12) {
            grid.move(to: NSPoint(x: canvas.minX, y: y))
            grid.line(to: NSPoint(x: canvas.maxX, y: y))
        }
        colors.grid.setStroke()
        grid.stroke()

        let start = NSPoint(x: canvas.minX + 16, y: canvas.maxY - 22)
        let end = NSPoint(x: canvas.maxX - 16, y: canvas.minY + 34)
        let wire = NSBezierPath()
        wire.lineWidth = 2.5
        wire.lineJoinStyle = .round
        wire.lineCapStyle = .round
        wire.move(to: start)
        wire.line(to: NSPoint(x: canvas.midX, y: start.y))
        wire.line(to: NSPoint(x: canvas.midX, y: end.y))
        wire.line(to: end)
        colors.wire.setStroke()
        wire.stroke()
        colors.label.setFill()
        for point in [start, end] {
            NSBezierPath(ovalIn: NSRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)).fill()
        }

        colors.accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: canvas.minX + 10, y: canvas.minY + 9, width: 30, height: 6),
                     xRadius: 3, yRadius: 3).fill()
        NSGraphicsContext.restoreGraphicsState()

        (isSelected ? StudioTheme.accent : NSColor.labelColor.withAlphaComponent(isHovered ? 0.4 : 0.15)).setStroke()
        outline.lineWidth = isSelected ? 2.5 : 1
        outline.stroke()

        if isSelected {
            let badge = NSRect(x: canvas.maxX - 24, y: canvas.minY + 6, width: 18, height: 18)
            StudioTheme.accent.setFill()
            NSBezierPath(ovalIn: badge).fill()
            let check = NSBezierPath()
            check.lineWidth = 2
            check.lineCapStyle = .round
            check.move(to: NSPoint(x: badge.minX + 5, y: badge.midY))
            check.line(to: NSPoint(x: badge.midX - 1, y: badge.maxY - 5.5))
            check.line(to: NSPoint(x: badge.maxX - 4.5, y: badge.minY + 5.5))
            NSColor.white.setStroke()
            check.stroke()
        }

        let name = NSAttributedString(string: preset.displayName, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: isSelected ? .semibold : .regular),
            .foregroundColor: NSColor.labelColor,
        ])
        name.draw(at: NSPoint(x: bounds.midX - name.size().width / 2, y: bounds.maxY - 16))
    }
}
