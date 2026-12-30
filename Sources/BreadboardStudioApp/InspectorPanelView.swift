import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine

/// The floating inspector. A fixed header with compact actions sits above scrolling sections.
@MainActor
final class InspectorPanelView: FlippedView {
    private let viewModel: StudioViewModel
    private let titleLabel = UI.label("", size: 13, weight: .semibold)
    private let subtitleLabel = UI.label("", size: 10.5, color: .secondaryLabelColor)
    private let actions = UI.stack([], spacing: 2)
    private let body_ = UI.stack([], .vertical, spacing: 0)
    private var scroll: NSScrollView!
    private var form = InspectorForm()
    private var builtKey = ""

    private static let devBoards: Set<String> = ["raspberry_pi_4", "raspberry_pi_pico", "arduino_uno_r3", "esp32_devkit"]

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)

        // Size to the text, so the spacer beside the titles cannot squeeze them.
        for label in [titleLabel, subtitleLabel] {
            label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        }
        let titles = UI.stack([titleLabel, subtitleLabel], .vertical, spacing: 1)
        titles.setContentHuggingPriority(.init(1), for: .horizontal)
        actions.setHuggingPriority(.required, for: .horizontal)
        let header = UI.stack([titles, UI.spacer(), actions], insets: NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 8))
        header.heightAnchor.constraint(equalToConstant: 46).isActive = true

        scroll = UI.scroll(body_)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
        UI.pin(UI.column([header, UI.divider(), scroll], spacing: 0), to: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Building

    private var key: String {
        let selection = viewModel.selection
        var parts = [viewModel.isSimulating ? "sim" : "edit", StudioTheme.accent.description]
        if let component = viewModel.singleSelectedComponent {
            let descriptor = viewModel.document.descriptor(for: component.typeID)
            parts += ["component", component.id.uuidString, "\(descriptor?.properties.count ?? 0)", "\(isBlown(component.id))"]
        } else if let board = viewModel.singleSelectedBreadboard {
            parts += ["board", board.id.uuidString]
        } else if let wire = viewModel.singleSelectedWire {
            parts += ["wire", wire.id.uuidString]
        } else if !selection.isEmpty {
            parts += ["multi", "\(selection.componentIDs.count),\(selection.breadboardIDs.count),\(selection.wireIDs.count)"]
        } else {
            parts.append("overview")
        }
        return parts.joined(separator: "|")
    }

    func update() {
        let newKey = key
        guard newKey != builtKey else {
            form.update()
            return
        }
        // Keep the scroll position when only the mode or a detail changed.
        let identity = { (key: String) in key.split(separator: "|").dropFirst(2).prefix(2).joined() }
        let resetsScroll = identity(newKey) != identity(builtKey)
        // Commit any half-typed draft while its field still exists.
        if let editor = window?.firstResponder as? NSTextView, editor.isDescendant(of: self) {
            window?.makeFirstResponder(nil)
        }
        builtKey = key

        form = InspectorForm()
        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        body_.arrangedSubviews.forEach { $0.removeFromSuperview() }

        if let component = viewModel.singleSelectedComponent {
            buildComponent(component)
        } else if let board = viewModel.singleSelectedBreadboard {
            buildBreadboard(board)
        } else if let wire = viewModel.singleSelectedWire {
            buildWire(wire)
        } else if !viewModel.selection.isEmpty {
            buildMultiSelection()
        } else {
            buildOverview()
        }

        for section in form.sections {
            body_.addArrangedSubview(section)
            UI.fill(section, in: body_)
        }
        if resetsScroll {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private func header(_ title: @escaping () -> String, _ subtitle: @escaping () -> String) {
        form.onUpdate { [titleLabel, subtitleLabel] in
            titleLabel.stringValue = title()
            titleLabel.toolTip = titleLabel.stringValue
            subtitleLabel.stringValue = subtitle()
        }
    }

    private func headerButton(_ label: String, _ symbol: String, destructive: Bool = false, _ action: @escaping () -> Void) {
        let button = ActionButton.icon(symbol, label: label, handler: action)
        if destructive { button.hasDestructiveAction = true }
        actions.addArrangedSubview(button)
    }

    private func packageButton() {
        form.section {
            form.buttonRow([form.button("Package as Custom IC…", symbol: "shippingbox") { [weak viewModel] in
                viewModel?.showCreateICSheet = true
            }])
        }
    }

    private func isBlown(_ id: UUID) -> Bool {
        viewModel.snapshot.componentTelemetry[id]?.isBlown == true
            || viewModel.document.component(id: id)?.boolProperty("blown", default: false) == true
    }

    // MARK: - Component

    private func buildComponent(_ initial: ComponentInstance) {
        let viewModel = viewModel
        let id = initial.id
        let descriptor = viewModel.document.descriptor(for: initial.typeID)
        let isDevBoard = Self.devBoards.contains(initial.typeID)
        func current() -> ComponentInstance { viewModel.document.component(id: id) ?? initial }
        func telemetry() -> ComponentTelemetry { viewModel.snapshot.componentTelemetry[id] ?? ComponentTelemetry() }

        header({ descriptor?.displayName ?? initial.typeID }, { descriptor?.category.rawValue ?? "Component" })
        headerButton("Rotate Counter-Clockwise (⇧R)", "rotate.left") { viewModel.rotateSelected(clockwise: false) }
        headerButton("Rotate Clockwise (R)", "rotate.right") { viewModel.rotateSelected(clockwise: true) }
        headerButton("Delete Component (⌘⌫)", "trash", destructive: true) { viewModel.deleteSelected() }

        form.section("Identity") {
            let field = CommitField(initial.label, placeholder: "Label") {
                viewModel.updateComponentLabel(componentID: id, label: $0)
            }
            form.row("Label", [field])
            form.onUpdate { field.refresh(current().label) }
            if let summary = descriptor?.summary, !summary.isEmpty { form.note(summary) }
        }

        form.section("Electrical") {
            if viewModel.isSimulating {
                form.readouts([
                    ("Voltage", { EngineeringFormatter.format(telemetry().voltageDrop, unit: "V") }),
                    ("Current", { EngineeringFormatter.format(telemetry().current, unit: "A") }),
                    ("Power", { EngineeringFormatter.format(telemetry().power, unit: "W") }),
                ])
                if descriptor?.symbolKind == .led {
                    let bar = NSProgressIndicator()
                    bar.isIndeterminate = false
                    bar.maxValue = 1
                    bar.controlSize = .small
                    bar.translatesAutoresizingMaskIntoConstraints = false
                    bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
                    let percent = UI.label("", weight: .medium, digits: true)
                    form.row("Brightness", [bar, percent])
                    form.onUpdate {
                        let brightness = max(0, min(1, telemetry().brightness))
                        bar.doubleValue = brightness
                        percent.stringValue = "\(Int((brightness * 100).rounded()))%"
                    }
                }
                if initial.typeID == "dc_motor" {
                    form.value("Motor Speed") { "\(Int(abs(telemetry().motorRPM).rounded())) RPM" }
                }
                if initial.typeID == "servo_motor" {
                    form.value("Shaft Angle") { "\(Int(telemetry().servoAngle.rounded()))°" }
                }
                if initial.typeID == "buzzer" {
                    form.value("Buzzer") { telemetry().isActive ? "Active" : "Silent" }
                }
            } else {
                form.note("Enter Simulate mode (⌘P) for live readings")
            }

            let warning = UI.label("⚠ Overcurrent", weight: .semibold, color: .systemRed)
            form.add(warning)
            form.onUpdate { warning.isHidden = !telemetry().isOvercurrent }

            if isBlown(id) {
                let label = UI.label("Fuse blown", weight: .semibold, color: .systemRed)
                let reset = form.button("Reset Fuse") {
                    viewModel.handleInteractiveToggle(componentID: id, pinID: "blown")
                }
                form.add(UI.stack([label, UI.spacer(), reset]))
            }
        }

        if let descriptor {
            // Dev boards edit pin modes in the GPIO table below.
            let properties = descriptor.properties.filter { !(isDevBoard && $0.key.hasPrefix("mode_")) }
            if !properties.isEmpty {
                form.section("Properties") {
                    for spec in properties { propertyRow(spec, componentID: id) }
                }
            }
            if isDevBoard { gpioTable(descriptor, componentID: id) }
        }
        packageButton()
    }

    private func propertyRow(_ spec: PropertySpec, componentID: UUID) {
        let viewModel = viewModel
        func value() -> PropertyValue {
            viewModel.document.component(id: componentID)?.properties[spec.key] ?? spec.defaultValue
        }
        func set(_ newValue: PropertyValue, undo: Bool = true) {
            viewModel.updateComponentProperty(componentID: componentID, key: spec.key, value: newValue, recordUndo: undo)
        }

        switch spec.control {
        case .numeric(let low, let high, let step, let unit):
            let range = low...max(low, high)
            func number() -> Double { value().doubleValue ?? spec.defaultValue.doubleValue ?? 0 }
            func commit(_ raw: Double) {
                let clamped = min(max(raw, range.lowerBound), range.upperBound)
                if case .int = spec.defaultValue {
                    set(.int(Int(clamped.rounded())))
                } else {
                    set(.double(clamped))
                }
            }
            let field = CommitField("", placeholder: spec.label)
            field.alignment = .right
            field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            let stepper = ActionStepper(value: number(), range: range, step: step, handler: commit)
            field.onCommit = { text in
                if let parsed = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    commit(parsed)
                }
                // Snap back to the stored value if the entry was clamped or unreadable.
                field.refresh("")
                field.stringValue = Self.format(number())
                field.refresh(field.stringValue)
            }
            let unitLabel = UI.label(unit, size: 10, color: .secondaryLabelColor)
            unitLabel.translatesAutoresizingMaskIntoConstraints = false
            unitLabel.widthAnchor.constraint(equalToConstant: 28).isActive = true
            form.row(spec.label, [field, unitLabel, stepper])
            form.onUpdate {
                field.refresh(Self.format(number()))
                stepper.doubleValue = number()
            }

        case .slider(let low, let high, let unit):
            func number() -> Double { value().doubleValue ?? spec.defaultValue.doubleValue ?? 0.5 }
            let slider = ActionSlider(value: number(), range: low...max(low, high)) { set(.double($0), undo: false) }
            slider.onBegin = { viewModel.beginUndoGroup() }
            slider.setAccessibilityLabel(spec.label)
            let readout = UI.label("", weight: .medium, digits: true)
            readout.alignment = .right
            readout.translatesAutoresizingMaskIntoConstraints = false
            readout.widthAnchor.constraint(equalToConstant: 44).isActive = true
            slider.translatesAutoresizingMaskIntoConstraints = false
            slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
            form.row(spec.label, [slider, readout])
            form.onUpdate {
                if !slider.isTracking { slider.doubleValue = number() }
                readout.stringValue = Self.readout(number(), unit: unit)
            }

        case .toggle:
            func isOn() -> Bool { value().boolValue ?? spec.defaultValue.boolValue ?? false }
            let toggle = ActionSwitch(isOn: isOn()) { set(.bool($0)) }
            toggle.setAccessibilityLabel(spec.label)
            form.row(spec.label, [toggle])
            form.onUpdate { toggle.state = isOn() ? .on : .off }

        case .picker(let options):
            func choice() -> String { value().stringValue ?? spec.defaultValue.stringValue ?? options.first ?? "" }
            let popUp = ChoicePopUp(options, selected: choice(), title: { $0 }) { set(.string($0)) }
            popUp.controlSize = .small
            popUp.setAccessibilityLabel(spec.label)
            form.row(spec.label, [popUp])
            form.onUpdate { popUp.select(choice()) }

        case .text:
            func text() -> String { value().stringValue ?? "" }
            let field = CommitField(text(), placeholder: spec.label) { set(.string($0)) }
            form.row(spec.label, [field])
            form.onUpdate { field.refresh(text()) }

        case .code:
            func text() -> String { value().stringValue ?? "" }
            // One editing session undoes as one step.
            let editor = NotesView(
                text: text(),
                accessibilityLabel: spec.label,
                isMonospaced: true,
                onBegin: { viewModel.beginUndoGroup() }
            ) {
                set(.string($0), undo: false)
            }
            form.add(UI.label(spec.label, color: .secondaryLabelColor))
            form.add(editor.scroll)
            let problems = UI.wrapping("", color: .systemOrange)
            problems.isSelectable = true
            form.add(problems)
            var checked: String?
            // This closure also keeps the editor's delegate alive.
            form.onUpdate {
                editor.refresh(text())
                let source = text()
                guard source != checked,
                      let component = viewModel.document.component(id: componentID),
                      let descriptor = viewModel.document.descriptor(for: component.typeID) else { return }
                checked = source
                let found = BoardScriptEngine.problems(in: source, descriptor: descriptor)
                problems.stringValue = found.map { "⚠ \($0)" }.joined(separator: "\n")
                problems.isHidden = found.isEmpty
            }
        }
    }

    /// Percent sliders hold a 0–1 fraction. Temperatures take no SI prefix.
    private static func readout(_ value: Double, unit: String) -> String {
        switch unit {
        case "%":  return "\(Int((value * 100).rounded()))%"
        case "°C": return "\(Int(value.rounded())) °C"
        default:   return EngineeringFormatter.format(value, unit: unit)
        }
    }

    private static func format(_ value: Double) -> String {
        if abs(value) < 0.001 && value != 0 { return String(format: "%.6g", value) }
        if abs(value - value.rounded()) < 1e-9 { return String(format: "%.0f", value) }
        return String(format: "%.4g", value)
    }

    // MARK: - GPIO

    private func gpioTable(_ descriptor: ComponentDescriptor, componentID: UUID) {
        let viewModel = viewModel
        let pins = descriptor.pins.filter { $0.role == .gpio }
        let modes = [("LOW", "L", "Low"), ("HIGH", "H", "High"), ("BLINK", "B", "Blink"), ("INPUT", "I", "Input")]

        form.section("GPIO Pins", detail: "\(pins.count)") {
            let rows = pins.enumerated().map { index, pin -> NSView in
                let key = "mode_\(pin.id)"
                let control = NSSegmentedControl()
                control.segmentCount = modes.count
                control.trackingMode = .selectOne
                control.controlSize = .mini
                for (segment, mode) in modes.enumerated() {
                    control.setLabel(mode.1, forSegment: segment)
                    control.setWidth(22, forSegment: segment)
                    control.setToolTip("\(pin.label): \(mode.2)", forSegment: segment)
                }
                control.setAccessibilityLabel("\(pin.label) mode")
                let target = SegmentTarget { segment in
                    viewModel.updateComponentProperty(componentID: componentID, key: key, value: .string(modes[segment].0))
                }
                control.target = target
                control.action = #selector(SegmentTarget.fire(_:))

                let name = UI.label(pin.label, weight: .medium, mono: true)
                let voltage = UI.label("", size: 10.5, digits: true)
                voltage.alignment = .right
                voltage.translatesAutoresizingMaskIntoConstraints = false
                voltage.widthAnchor.constraint(equalToConstant: 34).isActive = true
                voltage.isHidden = !viewModel.isSimulating

                let stack = UI.stack([name, UI.spacer(), control, voltage], spacing: 8, insets: NSEdgeInsets(top: 2, left: 6, bottom: 2, right: 6))
                stack.heightAnchor.constraint(equalToConstant: 24).isActive = true
                let box = BoxView(fill: index.isMultiple(of: 2) ? NSColor.labelColor.withAlphaComponent(0.04) : nil)
                UI.pin(stack, to: box)

                form.onUpdate {
                    // The control holds its target weakly; this closure keeps it alive.
                    _ = target
                    let component = viewModel.document.component(id: componentID)
                    let fallback = descriptor.defaultPropertyMap[key]?.stringValue ?? "LOW"
                    let mode = component?.stringProperty(key, default: fallback) ?? fallback
                    control.selectedSegment = modes.firstIndex { $0.0 == mode } ?? 0
                    control.selectedSegmentBezelColor = mode == "HIGH" ? StudioTheme.accent
                        : mode == "BLINK" ? .systemOrange
                        : mode == "INPUT" ? .systemGreen : nil
                    let volts = viewModel.snapshot.componentTelemetry[componentID]?.pinVoltages[pin.id] ?? 0
                    voltage.stringValue = String(format: "%.1fV", volts)
                    voltage.textColor = volts > 1.6 ? .labelColor : .secondaryLabelColor
                }
                return box
            }
            form.add(UI.column(rows, spacing: 0))
            form.note("L low · H high · B blink · I input")
        }
    }

    // MARK: - Breadboard

    private func buildBreadboard(_ initial: BreadboardInstance) {
        let viewModel = viewModel
        let id = initial.id
        func current() -> BreadboardInstance { viewModel.document.breadboard(id: id) ?? initial }

        header({ initial.kind.shortName }, { "Breadboard" })
        headerButton("Delete Breadboard (⌘⌫)", "trash", destructive: true) { viewModel.deleteSelected() }

        form.section("Identity") {
            let field = CommitField(initial.label, placeholder: "Label") {
                viewModel.updateBreadboard(id: id, label: $0)
            }
            form.row("Label", [field])
            form.onUpdate { field.refresh(current().label) }
            form.value("Type") { initial.kind.shortName }
            form.value("Tie-Points") { "\(initial.spec.holes.count)" }
        }
        form.section("Appearance") {
            let finish = ChoicePopUp(StudioSettings.finishes, selected: initial.colorTheme, title: { $0 }) {
                viewModel.updateBreadboard(id: id, colorTheme: $0)
            }
            finish.controlSize = .small
            form.row("Finish", [finish])
            form.onUpdate { finish.select(current().colorTheme) }
        }
    }

    // MARK: - Wire

    private func buildWire(_ initial: Wire) {
        let viewModel = viewModel
        let id = initial.id
        func current() -> Wire { viewModel.document.wires.first { $0.id == id } ?? initial }

        header({ "Wire" }, { "\(current().color.rawValue) · \(current().routingStyle.rawValue)" })
        headerButton("Delete Wire (⌘⌫)", "trash", destructive: true) { viewModel.deleteSelected() }

        form.section("Identity") {
            let field = CommitField(initial.label, placeholder: "VCC, SDA, PWM…") {
                viewModel.updateWire(id: id, label: $0)
            }
            form.row("Net Label", [field])
            form.onUpdate { field.refresh(current().label) }
        }

        form.section("Electrical") {
            if viewModel.isSimulating {
                form.readouts([
                    ("Voltage", { EngineeringFormatter.format(viewModel.snapshot.wireTelemetry[id]?.voltage ?? 0, unit: "V") }),
                    ("Current", { EngineeringFormatter.format(viewModel.snapshot.wireTelemetry[id]?.current ?? 0, unit: "A") }),
                ])
            } else {
                form.note("Enter Simulate mode (⌘P) for live readings")
            }
        }

        form.section("Appearance") {
            let swatches = WireColor.allCases.map { color -> ActionButton in
                let button = ActionButton("", handler: {
                    viewModel.updateWire(id: id, color: color)
                    viewModel.setSetting(\.wireColor, color)
                })
                button.isBordered = false
                button.image = StudioTheme.swatch(color, diameter: 14)
                button.imagePosition = .imageOnly
                button.toolTip = color.rawValue
                button.setAccessibilityLabel(color.rawValue)
                button.wantsLayer = true
                button.layer?.cornerRadius = 10
                button.translatesAutoresizingMaskIntoConstraints = false
                button.widthAnchor.constraint(equalToConstant: 20).isActive = true
                button.heightAnchor.constraint(equalToConstant: 20).isActive = true
                form.onUpdate {
                    button.layer?.borderWidth = current().color == color ? 1.5 : 0
                    button.layer?.borderColor = NSColor.labelColor.cgColor
                }
                return button
            }
            let grid = NSGridView(views: stride(from: 0, to: swatches.count, by: 5).map { start in
                (start..<start + 5).map { $0 < swatches.count ? swatches[$0] : NSGridCell.emptyContentView }
            })
            grid.rowSpacing = 4
            grid.columnSpacing = 4
            form.row("Color", [grid], top: true)

            let routing = ChoicePopUp(WireRoutingStyle.allCases.map { $0 }, selected: initial.routingStyle, title: \.rawValue) {
                viewModel.updateWire(id: id, routingStyle: $0)
                viewModel.setSetting(\.wireRoutingStyle, $0)
            }
            routing.controlSize = .small
            form.row("Routing", [routing])
            form.onUpdate { routing.select(current().routingStyle) }
        }
    }

    // MARK: - Multiple Selection

    private func buildMultiSelection() {
        let viewModel = viewModel
        let selection = viewModel.selection

        header({ "\(viewModel.selection.totalCount) Items" }, { "Multiple selection" })
        headerButton("Rotate Clockwise (R)", "rotate.right") { viewModel.rotateSelected(clockwise: true) }
        headerButton("Duplicate (⌘D)", "plus.square.on.square") { viewModel.duplicateSelected() }
        headerButton("Delete Selection (⌘⌫)", "trash", destructive: true) { viewModel.deleteSelected() }

        form.section("Selection") {
            form.value("Components") { "\(viewModel.selection.componentIDs.count)" }
            form.value("Breadboards") { "\(viewModel.selection.breadboardIDs.count)" }
            form.value("Wires") { "\(viewModel.selection.wireIDs.count)" }
        }

        if viewModel.canAlignSelection {
            form.section("Align & Distribute") {
                form.buttonRow(ComponentAlignment.allCases.map { alignment in
                    let button = form.button("", symbol: alignment.systemImage) { viewModel.alignSelected(alignment) }
                    button.toolTip = alignment.title
                    button.setAccessibilityLabel(alignment.title)
                    return button
                })
                let buttons = [
                    form.button("Horizontally", symbol: "distribute.horizontal") { viewModel.distributeSelected(horizontally: true) },
                    form.button("Vertically", symbol: "distribute.vertical") { viewModel.distributeSelected(horizontally: false) },
                ]
                buttons[0].toolTip = "Distribute Horizontally"
                buttons[1].toolTip = "Distribute Vertically"
                buttons.forEach { $0.isEnabled = viewModel.canDistributeSelection }
                form.buttonRow(buttons)
            }
        }

        if !selection.componentIDs.isEmpty { packageButton() }
    }

    // MARK: - Overview

    private func buildOverview() {
        let viewModel = viewModel
        header({ "Circuit" }, { "Overview" })

        form.section("Identity") {
            let title = CommitField(viewModel.document.title, placeholder: "Circuit Title")
            title.onEdit = { viewModel.updateDocumentMetadata(title: $0) }
            form.row("Title", [title])
            form.onUpdate { title.refresh(viewModel.document.title) }

            let notes = NotesView(text: viewModel.document.notes) { viewModel.updateDocumentMetadata(notes: $0) }
            form.row("Notes", [notes.scroll], top: true)
            form.onUpdate { notes.refresh(viewModel.document.notes) }
        }

        form.section("Statistics") {
            form.readouts([
                ("Parts", { "\(viewModel.document.components.count)" }),
                ("Boards", { "\(viewModel.document.breadboards.count)" }),
                ("Wires", { "\(viewModel.document.wires.count)" }),
            ])
            form.value("Total Power") { EngineeringFormatter.format(viewModel.snapshot.totalPowerWatts, unit: "W") }
            form.value("Custom ICs") { "\(viewModel.document.subcircuits.count)" }
            form.value("Solver") { viewModel.snapshot.isConverged ? "● Converged" : "○ Approximated" }
        }

        form.section("Analysis") {
            form.buttonRow([form.button("Circuit Analyzer…", symbol: "chart.xyaxis.line") { viewModel.showCircuitAnalyzer() }])
        }

        form.section("Export") {
            form.buttonRow([form.button("View BOM & SPICE Netlist…") { viewModel.showEngineering(.bom) }])
            form.buttonRow([
                form.button("PNG") { viewModel.exportPNG() },
                form.button("PDF") { viewModel.exportPDF() },
            ])
            form.buttonRow([
                form.button("SVG") { viewModel.exportSVG() },
                form.button("SPICE") { viewModel.exportSPICE() },
            ])
            form.buttonRow([
                form.button("BOM MD") { viewModel.exportBOM(.markdown) },
                form.button("BOM CSV") { viewModel.exportBOM(.csv) },
            ])
        }
    }
}

@MainActor
private final class SegmentTarget: NSObject {
    private let handler: (Int) -> Void

    init(_ handler: @escaping (Int) -> Void) { self.handler = handler }

    @objc func fire(_ sender: NSSegmentedControl) {
        if sender.selectedSegment >= 0 { handler(sender.selectedSegment) }
    }
}

/// The multi-line notes editor.
@MainActor
private final class NotesView: NSObject, NSTextViewDelegate {
    let scroll = NSTextView.scrollableTextView()
    private let onEdit: (String) -> Void
    private let onBegin: () -> Void

    private var textView: NSTextView? { scroll.documentView as? NSTextView }

    init(text: String, accessibilityLabel: String = "Notes", isMonospaced: Bool = false, onBegin: @escaping () -> Void = {}, onEdit: @escaping (String) -> Void) {
        self.onEdit = onEdit
        self.onBegin = onBegin
        super.init()
        textView?.string = text
        textView?.font = isMonospaced ? .monospacedSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: 11)
        textView?.allowsUndo = true
        textView?.isRichText = false
        textView?.delegate = self
        textView?.setAccessibilityLabel(accessibilityLabel)
        if isMonospaced {
            // Code is not prose: no autocorrection or typographic substitutions.
            textView?.isAutomaticQuoteSubstitutionEnabled = false
            textView?.isAutomaticDashSubstitutionEnabled = false
            textView?.isAutomaticSpellingCorrectionEnabled = false
            textView?.isAutomaticTextReplacementEnabled = false
            textView?.isContinuousSpellCheckingEnabled = false
        }
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: isMonospaced ? 140 : 60).isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
    }

    func refresh(_ text: String) {
        guard let textView, textView.window?.firstResponder !== textView, textView.string != text else { return }
        textView.string = text
    }

    func textDidBeginEditing(_ notification: Notification) {
        onBegin()
    }

    func textDidChange(_ notification: Notification) {
        onEdit(textView?.string ?? "")
    }
}
