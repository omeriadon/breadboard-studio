import AppKit
import CircuitCanvas
import CircuitCore

private enum SettingsTab: String, CaseIterable {
    case general = "General"
    case canvas = "Canvas & Grid"
    case wiring = "Wiring"
    case simulation = "Simulation"
    case appearance = "Appearance"
    case export = "Export"

    var systemImage: String {
        switch self {
        case .general:    return "gearshape"
        case .canvas:     return "grid"
        case .wiring:     return "point.topleft.down.curvedto.point.bottomright.up"
        case .simulation: return "waveform.path.ecg"
        case .appearance: return "paintpalette"
        case .export:     return "square.and.arrow.up"
        }
    }
}

/// The `⌘,` window: a custom glass sidebar beside one grouped form per tab.
@MainActor
final class SettingsWindowController: NSWindowController {
    private let settings: StudioSettings
    private var tab = SettingsTab.general
    private var sidebarRows: [SettingsTab: SettingsTabRow] = [:]
    private let form = UI.stack([], .vertical, spacing: 14, insets: NSEdgeInsets(top: 4, left: 6, bottom: 12, right: 6))
    private var scroll: NSScrollView!
    private var observer: Coalescer?
    private var updaters: [() -> Void] = []
    private var groupRows: [NSView] = []

    init(settings: StudioSettings) {
        self.settings = settings
        let window = StudioWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        window.center()
        observer = Coalescer([settings.objectWillChange]) { [weak self] in self?.update() }
        select(.general)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        let rows = SettingsTab.allCases.map { item -> SettingsTabRow in
            let row = SettingsTabRow(title: item.rawValue, symbol: item.systemImage)
            row.onClick = { [weak self] in self?.select(item) }
            sidebarRows[item] = row
            return row
        }
        let reset = ActionButton("Reset to Defaults") { [weak self] in self?.confirmReset() }
        reset.controlSize = .small
        let filler = NSView()
        filler.setContentHuggingPriority(.init(1), for: .vertical)
        let column = UI.column(rows as [NSView] + [filler, reset], spacing: 3, insets: NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8))
        let sidebarBody = FlippedView()
        UI.pin(column, to: sidebarBody)
        let sidebar = StudioTheme.glass(sidebarBody)
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.widthAnchor.constraint(equalToConstant: 176).isActive = true

        scroll = UI.scroll(form)
        let content = FlippedView()
        content.addSubview(sidebar)
        content.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let guide = content.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
        window?.contentView = content
    }

    private func select(_ newTab: SettingsTab) {
        window?.makeFirstResponder(nil)
        tab = newTab
        for (item, row) in sidebarRows { row.isSelected = item == newTab }
        updaters = []
        form.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buildTab()
        update()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func update() {
        updaters.forEach { $0() }
        sidebarRows.values.forEach { $0.needsDisplay = true }
    }

    private func confirmReset() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Reset all settings to their defaults?"
        alert.addButton(withTitle: "Reset All Settings").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.settings.resetToDefaults()
            self?.update()
        }
    }

    // MARK: - Form Building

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
        UI.pin(UI.column(views, spacing: 7, insets: NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)), to: box)
        let section = UI.column([UI.label(title, size: 12, weight: .semibold), box], spacing: 6)
        form.addArrangedSubview(section)
        UI.fill(section, in: form)
    }

    private func row(_ title: String, _ control: NSView, _ updater: @escaping () -> Void) {
        control.setAccessibilityLabel(title)
        let label = UI.label(title, size: 12)
        let stack = UI.stack([label, UI.spacer(), control], spacing: 10)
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

    private func buildTab() {
        switch tab {
        case .general:
            group("Startup") {
                choice("Startup circuit", \.startupCircuit)
                popUp("Default startup mode", \.defaultStartInSimulateMode, [false, true]) { $0 ? "Simulate Mode" : "Edit Mode" }
            }
            group("Behavior") {
                toggle("Confirm before deleting breadboards with parts", \.confirmBreadboardDelete)
                toggle("Show toast notifications", \.showToasts)
                toggle("Auto-zoom to fit on template load", \.zoomToFitOnLoad)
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
                popUp("Target simulation rate", \.simulationRate, [15, 30, 60]) { "\($0) Hz" }
                slider("Default simulation speed", \.defaultSimulationSpeed, 0.25...2.0, step: 0.25, format: "%.2f×")
            }
            group("Simulate Mode Overlays") {
                toggle("Show animated current flow", \.showCurrentFlow)
                slider("Current flow speed", \.currentFlowSpeed, 0.5...2.5, step: 0.1, format: "%.1f×")
                toggle("Show voltage heat-map", \.showVoltageColors)
                toggle("Overcurrent and burnout warnings", \.showOvercurrentWarnings)
                popUp("Oscilloscope history depth", \.scopeHistoryDepth, [200, 400, 800]) { "\($0) samples" }
            }
        case .appearance:
            group("Theme") {
                choice("Theme", \.theme)
                choice("Accent color", \.accent)
            }
            group("Circuit") {
                popUp("Default breadboard finish", \.breadboardFinish, StudioSettings.finishes) { $0 }
                popUp("Component rendering", \.renderStyle, ComponentRenderStyle.allCases.map { $0 }, \.displayName)
            }
            group("Sidebars") {
                slider("Library width", \.leftSidebarWidth, StudioSettings.leftWidthRange, step: 2, format: "%.0f pt")
                slider("Inspector width", \.rightSidebarWidth, StudioSettings.rightWidthRange, step: 2, format: "%.0f pt")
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

private final class SettingsTabRow: HoverRowView {
    private let label: NSTextField
    private let icon: NSImageView

    override var isSelected: Bool {
        didSet {
            label.textColor = isSelected ? .white : .labelColor
            icon.contentTintColor = isSelected ? .white : .secondaryLabelColor
        }
    }

    init(title: String, symbol: String) {
        label = UI.label(title, size: 12.5, weight: .medium)
        icon = UI.image(symbol, size: 12)
        super.init(frame: .zero)
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        UI.pin(UI.stack([icon, label, UI.spacer()], spacing: 7), to: self,
               insets: NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8))
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
