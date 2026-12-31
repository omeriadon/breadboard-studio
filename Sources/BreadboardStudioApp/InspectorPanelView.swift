import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine

/// The floating inspector, laid out as a native properties form: a fixed header above
/// scrolling `NSGridView` sections separated by hairlines.
@MainActor
final class InspectorPanelView: FlippedView, ScrollEdgeExtending {
    private let viewModel: StudioViewModel
    private let titleLabel = UI.label("", size: 13, weight: .bold)
    private let subtitleLabel = UI.label("", size: 11, color: .secondaryLabelColor)
    private let actions = UI.stack([], spacing: 2)
    private let body_ = UI.stack([], .vertical, spacing: 0)
    private var scroll: NSScrollView!
    private var form = InspectorGridForm()
    private var builtKey = ""

    private static let devBoards: Set<String> = ["raspberry_pi_4", "raspberry_pi_pico", "arduino_uno_r3", "esp32_devkit"]

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)
        if #available(macOS 26.0, *) { prefersCompactControlSizeMetrics = true }

        // Size to the text, so the spacer beside the titles cannot squeeze them.
        for label in [titleLabel, subtitleLabel] {
            label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        }
        let titles = UI.stack([titleLabel, subtitleLabel], .vertical, spacing: 1)
        titles.setContentHuggingPriority(.init(1), for: .horizontal)
        actions.setHuggingPriority(.required, for: .horizontal)
        let header = UI.stack([titles, UI.spacer(), actions], insets: NSEdgeInsets(top: 0, left: StudioMetrics.panelHorizontal, bottom: 0, right: StudioMetrics.spaceMD))
        header.heightAnchor.constraint(equalToConstant: StudioMetrics.panelHeaderHeight).isActive = true

        scroll = UI.scroll(body_)
        UI.pin(ScrollEdgeBarsView(scroll: scroll, top: header), to: self)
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
        } else if let label = viewModel.singleSelectedLabel {
            parts += ["label", label.id.uuidString]
        } else if let netLabel = viewModel.singleSelectedNetLabel {
            parts += ["netLabel", netLabel.id.uuidString]
        } else if !selection.isEmpty {
            parts += ["multi", "\(selection.componentIDs.count),\(selection.breadboardIDs.count),\(selection.wireIDs.count),\(selection.labelIDs.count),\(selection.netLabelIDs.count)"]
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

        form = InspectorGridForm()
        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        body_.arrangedSubviews.forEach { $0.removeFromSuperview() }

        if let component = viewModel.singleSelectedComponent {
            buildComponent(component)
        } else if let board = viewModel.singleSelectedBreadboard {
            buildBreadboard(board)
        } else if let wire = viewModel.singleSelectedWire {
            buildWire(wire)
        } else if let label = viewModel.singleSelectedLabel {
            buildLabel(label)
        } else if let netLabel = viewModel.singleSelectedNetLabel {
            buildNetLabel(netLabel)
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
            // The new content's height first, so the clip view does not clamp the position.
            scroll.layoutSubtreeIfNeeded()
            scroll.scrollToTop()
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
        button.controlSize = .small
        if destructive { button.hasDestructiveAction = true }
        actions.addArrangedSubview(button)
    }

    /// Actions on the selected parts themselves.
    private func packageButton(savingComponent id: UUID? = nil) {
        form.section {
            if let id {
                let save = form.button("Save Part", symbol: "bookmark") { [weak viewModel] in
                    viewModel?.savePart(componentID: id)
                }
                save.toolTip = "Keep this part with its settings, in the Saved Parts tab"
                form.full(save)
            }
            let button = form.button("Package as Custom IC…", symbol: "shippingbox") { [weak viewModel] in
                viewModel?.showCreateICSheet = true
            }
            button.bezelColor = StudioTheme.accent
            form.full(button)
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
            form.row("Label", field)
            form.onUpdate { field.refresh(current().label) }
            if let summary = descriptor?.summary, !summary.isEmpty { form.note(summary) }
        }

        form.section(viewModel.isSimulating ? "Telemetry" : "Electrical") {
            if viewModel.isSimulating {
                form.value("Voltage") { EngineeringFormatter.format(telemetry().voltageDrop, unit: "V") }
                form.value("Current") { EngineeringFormatter.format(telemetry().current, unit: "A") }
                form.value("Power") { EngineeringFormatter.format(telemetry().power, unit: "W") }
                let temperature = UI.label("", digits: true)
                temperature.isSelectable = true
                let temperatureRow = form.row("Junction Temp", temperature)
                form.onUpdate {
                    let reading = viewModel.snapshot.temperatureLabel(for: id)
                    temperature.stringValue = reading ?? ""
                    temperatureRow.isHidden = reading == nil
                }
                if descriptor?.symbolKind == .led {
                    let bar = NSProgressIndicator()
                    bar.isIndeterminate = false
                    bar.maxValue = 1
                    bar.controlSize = .small
                    bar.setAccessibilityLabel("Brightness")
                    let percent = UI.label("", digits: true)
                    percent.alignment = .right
                    percent.widthAnchor.constraint(equalToConstant: 34).isActive = true
                    form.row("Brightness", UI.stack([bar, percent], spacing: 6), alignment: .center)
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
                form.note("Switch to Simulate (⌘P) for live readings.", size: 11)
            }

            let status = UI.label("", weight: .semibold, color: .systemRed)
            let statusRow = form.row("Status", status)
            form.onUpdate { [weak self] in
                var problems: [String] = []
                let isBlown = self?.isBlown(id) == true
                if isBlown { problems.append("Blown Fuse") }
                if telemetry().isOvercurrent { problems.append("⚠ Overcurrent") }
                if let failure = viewModel.isSimulating ? viewModel.snapshot.failureLabel(for: id) : nil,
                   !(isBlown && viewModel.snapshot.componentFailureStates[id] == .blown) {
                    problems.append(failure)
                }
                status.stringValue = problems.joined(separator: " · ")
                statusRow.isHidden = problems.isEmpty
            }

            if isBlown(id) {
                let reset = form.button("Reset Fuse") {
                    viewModel.handleInteractiveToggle(componentID: id, pinID: "blown")
                }
                form.row("", reset, fills: false)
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
        packageButton(savingComponent: id)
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
            field.setAccessibilityLabel(spec.label)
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
            let unitLabel = UI.label(unit, size: 11, color: .secondaryLabelColor)
            unitLabel.widthAnchor.constraint(equalToConstant: 22).isActive = true
            form.row(spec.label, UI.stack([field, unitLabel, stepper], spacing: 4), alignment: .center)
            form.onUpdate {
                field.refresh(Self.format(number()))
                stepper.doubleValue = number()
            }

        case .slider(let low, let high, let unit):
            func number() -> Double { value().doubleValue ?? spec.defaultValue.doubleValue ?? 0.5 }
            let slider = ActionSlider(value: number(), range: low...max(low, high)) { set(.double($0), undo: false) }
            slider.onBegin = { viewModel.beginUndoGroup() }
            slider.setAccessibilityLabel(spec.label)
            let readout = UI.label("", digits: true)
            readout.alignment = .right
            readout.widthAnchor.constraint(equalToConstant: 46).isActive = true
            slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            form.row(spec.label, UI.stack([slider, readout], spacing: 4), alignment: .center)
            form.onUpdate {
                if !slider.isTracking { slider.doubleValue = number() }
                readout.stringValue = Self.readout(number(), unit: unit)
            }

        case .toggle:
            func isOn() -> Bool { value().boolValue ?? spec.defaultValue.boolValue ?? false }
            let toggle = ActionSwitch(isOn: isOn()) { set(.bool($0)) }
            toggle.controlSize = .small
            toggle.setAccessibilityLabel(spec.label)
            form.row(spec.label, toggle, alignment: .center, fills: false)
            form.onUpdate { toggle.state = isOn() ? .on : .off }

        case .picker(let options):
            func choice() -> String { value().stringValue ?? spec.defaultValue.stringValue ?? options.first ?? "" }
            let popUp = ChoicePopUp(options, selected: choice(), title: { $0 }) { set(.string($0)) }
            popUp.controlSize = .small
            popUp.setAccessibilityLabel(spec.label)
            form.row(spec.label, popUp)
            form.onUpdate { popUp.select(choice()) }

        case .text:
            func text() -> String { value().stringValue ?? "" }
            let field = CommitField(text(), placeholder: spec.label) { set(.string($0)) }
            field.setAccessibilityLabel(spec.label)
            form.row(spec.label, field)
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
            form.full(UI.label(spec.label, color: .secondaryLabelColor))
            form.full(editor.scroll)
            let problems = UI.wrapping("", color: .systemOrange)
            problems.isSelectable = true
            let problemsRow = form.full(problems)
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
                problemsRow.isHidden = found.isEmpty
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
            let grid = NSGridView()
            grid.rowSpacing = 4
            grid.columnSpacing = 8
            grid.rowAlignment = .firstBaseline
            for pin in pins {
                let key = "mode_\(pin.id)"
                let control = NSSegmentedControl()
                control.segmentCount = modes.count
                control.trackingMode = .selectOne
                control.controlSize = .mini
                control.font = .systemFont(ofSize: 9)
                for (segment, mode) in modes.enumerated() {
                    control.setLabel(mode.1, forSegment: segment)
                    control.setWidth(22, forSegment: segment)
                    control.setToolTip("\(pin.label): \(mode.2)", forSegment: segment)
                }
                control.setAccessibilityLabel("\(pin.label) mode")
                control.setContentHuggingPriority(.required, for: .horizontal)
                let target = SegmentTarget { segment in
                    viewModel.updateComponentProperty(componentID: componentID, key: key, value: .string(modes[segment].0))
                }
                control.target = target
                control.action = #selector(SegmentTarget.fire(_:))

                let name = UI.label(pin.label, mono: true)
                name.toolTip = pin.label
                name.setContentCompressionResistancePriority(.required, for: .horizontal)
                let voltage = UI.label("", mono: true)
                voltage.alignment = .right
                let views: [NSView] = viewModel.isSimulating ? [name, control, voltage] : [name, control]
                grid.addRow(with: views)
                // Pins the last column to the trailing edge whatever the inspector's width.
                views[views.count - 1].trailingAnchor.constraint(equalTo: grid.trailingAnchor).isActive = true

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
            }
            if grid.numberOfColumns > 1 {
                grid.column(at: 0).xPlacement = .leading
                grid.column(at: 0).width = 48
                grid.column(at: grid.numberOfColumns - 1).xPlacement = .trailing
            }
            form.add(grid)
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
            form.row("Label", field)
            form.onUpdate { field.refresh(current().label) }
            form.value("Type") { initial.kind.shortName }
            form.value("Tie-Points") { "\(initial.spec.holes.count)" }
        }
        form.section("Appearance") {
            let finish = ChoicePopUp(StudioSettings.finishes, selected: initial.colorTheme, title: { $0 }) {
                viewModel.updateBreadboard(id: id, colorTheme: $0)
            }
            finish.controlSize = .small
            form.row("Finish", finish)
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
            form.row("Net Label", field)
            form.onUpdate { field.refresh(current().label) }
        }

        form.section(viewModel.isSimulating ? "Telemetry" : "Electrical") {
            if viewModel.isSimulating {
                form.value("Voltage") { EngineeringFormatter.format(viewModel.snapshot.wireTelemetry[id]?.voltage ?? 0, unit: "V") }
                form.value("Current") { EngineeringFormatter.format(viewModel.snapshot.wireTelemetry[id]?.current ?? 0, unit: "A") }
            } else {
                form.note("Switch to Simulate (⌘P) for live readings.", size: 11)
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
            form.row("Color", grid, alignment: .top, fills: false)

            let routing = ChoicePopUp(WireRoutingStyle.allCases.map { $0 }, selected: initial.routingStyle, title: \.rawValue) {
                viewModel.updateWire(id: id, routingStyle: $0)
                viewModel.setSetting(\.wireRoutingStyle, $0)
            }
            routing.controlSize = .small
            form.row("Routing", routing)
            form.onUpdate { routing.select(current().routingStyle) }
        }
    }

    // MARK: - Label

    /// `RRGGBB` choices beside the theme's own text color.
    private static let labelColors: [(name: String, hex: String?)] = [
        ("Theme Default", nil), ("Red", "FF3B30"), ("Orange", "FF9500"), ("Yellow", "FFCC00"),
        ("Green", "34C759"), ("Blue", "007AFF"), ("Purple", "AF52DE"), ("Gray", "8E8E93"),
    ]

    private func buildLabel(_ initial: CanvasLabel) {
        let viewModel = viewModel
        let id = initial.id
        func current() -> CanvasLabel { viewModel.document.label(id: id) ?? initial }

        header({ "Label" }, { "Text annotation" })
        headerButton("Delete Label (⌘⌫)", "trash", destructive: true) { viewModel.deleteSelected() }

        form.section("Label") {
            let text = CommitField(initial.text, placeholder: "Text") {
                viewModel.updateLabel(id: id, text: $0)
            }
            form.row("Text", text)
            form.onUpdate { text.refresh(current().text) }

            let size = CommitField("", placeholder: "Font Size")
            size.alignment = .right
            size.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            let stepper = ActionStepper(value: initial.fontSize, range: 6...96, step: 1) {
                viewModel.updateLabel(id: id, fontSize: $0)
            }
            size.onCommit = { entry in
                if let parsed = Double(entry.trimmingCharacters(in: .whitespacesAndNewlines)), parsed.isFinite {
                    viewModel.updateLabel(id: id, fontSize: parsed)
                }
                // Snap back to the stored value if the entry was clamped or unreadable.
                size.refresh("")
                size.stringValue = Self.format(current().fontSize)
                size.refresh(size.stringValue)
            }
            form.row("Font Size", UI.stack([size, stepper], spacing: 4), alignment: .center)
            form.onUpdate {
                size.refresh(Self.format(current().fontSize))
                stepper.doubleValue = current().fontSize
            }

            let swatches = Self.labelColors.map { choice -> ActionButton in
                let button = ActionButton("", handler: {
                    viewModel.updateLabel(id: id, colorHex: .some(choice.hex))
                })
                button.isBordered = false
                button.image = Self.labelSwatch(choice.hex)
                button.imagePosition = .imageOnly
                button.toolTip = choice.name
                button.setAccessibilityLabel(choice.name)
                button.wantsLayer = true
                button.layer?.cornerRadius = 10
                button.translatesAutoresizingMaskIntoConstraints = false
                button.widthAnchor.constraint(equalToConstant: 20).isActive = true
                button.heightAnchor.constraint(equalToConstant: 20).isActive = true
                form.onUpdate {
                    button.layer?.borderWidth = current().colorHex == choice.hex ? 1.5 : 0
                    button.layer?.borderColor = NSColor.labelColor.cgColor
                }
                return button
            }
            let grid = NSGridView(views: [Array(swatches.prefix(4)), Array(swatches.suffix(4))])
            grid.rowSpacing = 4
            grid.columnSpacing = 4
            form.row("Color", grid, alignment: .top, fills: false)
        }
    }

    /// `nil` draws as the current text color.
    private static func labelSwatch(_ hex: String?) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            let fill = hex.map { CanvasTheme.color(fromHex: $0, fallback: NSColor.labelColor.cgColor) }
            (fill.flatMap { NSColor(cgColor: $0) } ?? .labelColor).setFill()
            circle.fill()
            NSColor.separatorColor.setStroke()
            circle.stroke()
            return true
        }
    }

    // MARK: - Net Label

    private func buildNetLabel(_ initial: NetLabel) {
        let viewModel = viewModel
        let id = initial.id
        func current() -> NetLabel { viewModel.document.netLabel(id: id) ?? initial }

        header({ "Net Label" }, { current().isGround ? NetLabelStyle.ground.title : current().style.title })
        headerButton("Delete Net Label (⌘⌫)", "trash", destructive: true) { viewModel.deleteSelected() }

        form.section("Net Label") {
            let name = CommitField(initial.name, placeholder: "Net Name")
            name.onEdit = { viewModel.updateNetLabel(id: id, name: $0) }
            // An emptied field snaps back to the last name the label had.
            name.onCommit = { [weak name] text in
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name?.stringValue = current().name }
            }
            form.row("Name", name)
            form.onUpdate { name.refresh(current().name) }

            let style = ChoicePopUp(NetLabelStyle.allCases, selected: initial.style, title: \.title) {
                viewModel.updateNetLabel(id: id, style: $0)
            }
            style.controlSize = .small
            style.setAccessibilityLabel("Style")
            form.row("Style", style)
            form.onUpdate { style.select(current().style) }

            form.value("Position") { "X \(current().position.x), Y \(current().position.y)" }
            form.note("Labels with the same name are connected. GND and 0 are always ground.")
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
            form.value("Labels") { "\(viewModel.selection.labelIDs.count)" }
            form.value("Net Labels") { "\(viewModel.selection.netLabelIDs.count)" }
        }

        if viewModel.canAlignSelection {
            form.section("Align & Distribute") {
                let all = ComponentAlignment.allCases
                for (title, alignments) in [("Horizontal", Array(all.prefix(3))), ("Vertical", Array(all.suffix(3)))] {
                    let control = NSSegmentedControl()
                    control.segmentCount = alignments.count
                    control.trackingMode = .momentary
                    control.segmentDistribution = .fillEqually
                    control.controlSize = .small
                    for (segment, alignment) in alignments.enumerated() {
                        control.setImage(StudioTheme.symbol(alignment.systemImage, size: 11, description: alignment.title), forSegment: segment)
                        control.setToolTip(alignment.title, forSegment: segment)
                    }
                    control.setAccessibilityLabel("Align \(title)")
                    let target = SegmentTarget { viewModel.alignSelected(alignments[$0]) }
                    control.target = target
                    control.action = #selector(SegmentTarget.fire(_:))
                    form.row(title, control, alignment: .center)
                    form.onUpdate { _ = target }
                }
                let buttons = [
                    form.button("Horizontal", symbol: "distribute.horizontal") { viewModel.distributeSelected(horizontally: true) },
                    form.button("Vertical", symbol: "distribute.vertical") { viewModel.distributeSelected(horizontally: false) },
                ]
                buttons[0].toolTip = "Distribute Horizontally"
                buttons[1].toolTip = "Distribute Vertically"
                buttons[0].setAccessibilityLabel("Distribute Horizontally")
                buttons[1].setAccessibilityLabel("Distribute Vertically")
                buttons.forEach { $0.isEnabled = viewModel.canDistributeSelection }
                form.full(UI.label("Distribute", color: .secondaryLabelColor))
                form.buttonGrid([buttons])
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
            title.setAccessibilityLabel("Circuit Title")
            form.row("Title", title)
            form.onUpdate { title.refresh(viewModel.document.title) }
        }

        // Its own section, so the editor gets the panel's full width.
        form.section("Notes") {
            let notes = NotesView(text: viewModel.document.notes) { viewModel.updateDocumentMetadata(notes: $0) }
            form.full(notes.framed())
            form.onUpdate { notes.refresh(viewModel.document.notes) }
        }

        form.section("Statistics") {
            form.value("Components") { "\(viewModel.document.components.count)" }
            form.value("Breadboards") { "\(viewModel.document.breadboards.count)" }
            form.value("Wires") { "\(viewModel.document.wires.count)" }
            form.value("Power") { EngineeringFormatter.format(viewModel.snapshot.totalPowerWatts, unit: "W") }
            form.value("Custom ICs") { "\(viewModel.document.subcircuits.count)" }
            form.value("Solver") { viewModel.snapshot.isConverged ? "● Converged" : "○ Approximated" }
        }

        form.section("Export") {
            form.buttonGrid([
                [form.button("PNG") { viewModel.exportPNG() }, form.button("PDF") { viewModel.exportPDF() }],
                [form.button("SVG") { viewModel.exportSVG() }, form.button("SPICE") { viewModel.exportSPICE() }],
            ])
            let analyzer = form.button("Circuit Analyzer…", symbol: "chart.xyaxis.line") { viewModel.showCircuitAnalyzer() }
            analyzer.bezelColor = StudioTheme.accent
            form.full(analyzer)
        }
    }
}

/// Accumulates one inspector: sections plus the closures that keep them current. The panel
/// rebuilds only when the selection's shape changes, so typing and dragging are never
/// interrupted by a refresh.
@MainActor
private final class InspectorGridForm {
    final class RowHandle {
        fileprivate var applyHidden: (Bool) -> Void = { _ in }
        var isHidden = false { didSet { applyHidden(isHidden) } }
    }

    private enum Entry {
        case pair(title: NSView, control: NSView, alignment: NSGridCell.Placement?, fills: Bool, handle: RowHandle)
        case full(NSView, handle: RowHandle)
    }

    private(set) var sections: [NSView] = []
    private var updaters: [() -> Void] = []
    private var entries: [Entry] = []

    private static let labelWidth: CGFloat = 86

    func onUpdate(_ updater: @escaping () -> Void) {
        updaters.append(updater)
        updater()
    }

    func update() {
        updaters.forEach { $0() }
    }

    /// An Xcode-style section: hairline above (except the first), bold title, then a form grid.
    func section(_ title: String? = nil, detail: String? = nil, _ build: () -> Void) {
        if !sections.isEmpty { sections.append(UI.divider()) }

        entries = []
        build()

        var views: [NSView] = []
        if let title {
            views.append(UI.sectionHeader(title, detail: detail))
        }
        if !entries.isEmpty {
            let hasPairs = entries.contains {
                if case .pair = $0 { return true }
                return false
            }
            if hasPairs {
                let grid = NSGridView(numberOfColumns: 2, rows: 0)
                grid.columnSpacing = 8
                grid.rowSpacing = 6
                grid.rowAlignment = .firstBaseline
                grid.column(at: 0).xPlacement = .trailing
                grid.column(at: 0).width = Self.labelWidth
                grid.column(at: 1).xPlacement = .fill
                for entry in entries {
                    switch entry {
                    case .pair(let titleView, let control, let alignment, let fills, let handle):
                        let row = grid.addRow(with: [titleView, control])
                        if let alignment {
                            row.rowAlignment = .none
                            row.yPlacement = alignment
                        }
                        if !fills { row.cell(at: 1).xPlacement = .leading }
                        handle.applyHidden = { row.isHidden = $0 }
                        row.isHidden = handle.isHidden
                    case .full(let view, let handle):
                        let row = grid.addRow(with: [view])
                        row.rowAlignment = .none
                        row.mergeCells(in: NSRange(location: 0, length: 2))
                        row.cell(at: 0).xPlacement = .fill
                        handle.applyHidden = { row.isHidden = $0 }
                        row.isHidden = handle.isHidden
                    }
                }
                views.append(grid)
            } else {
                // Full-width-only sections skip the 2-column NSGridView so an unpopulated
                // second column can never collapse the section (and panel) to labelWidth.
                var fullViews: [NSView] = []
                for entry in entries {
                    if case .full(let view, let handle) = entry {
                        handle.applyHidden = { view.isHidden = $0 }
                        view.isHidden = handle.isHidden
                        fullViews.append(view)
                    }
                }
                views.append(UI.column(fullViews, spacing: 6))
            }
        }
        entries = []
        sections.append(UI.column(views, spacing: StudioMetrics.spaceMD, insets: StudioMetrics.sectionInsets))
    }

    /// A trailing-aligned label beside its control. Views without a text baseline pass
    /// `.center` or `.top`; `fills: false` keeps a control at its natural width.
    @discardableResult
    func row(_ label: String, _ control: NSView, alignment: NSGridCell.Placement? = nil, fills: Bool = true) -> RowHandle {
        let title = UI.label(label, color: .secondaryLabelColor)
        title.alignment = .right
        title.toolTip = label.isEmpty ? nil : label
        // Long property names take a second line rather than truncating.
        title.cell?.wraps = true
        title.lineBreakMode = .byWordWrapping
        title.maximumNumberOfLines = 2
        title.preferredMaxLayoutWidth = Self.labelWidth
        prepare(control)
        let handle = RowHandle()
        entries.append(.pair(title: title, control: control, alignment: alignment, fills: fills, handle: handle))
        return handle
    }

    /// A view spanning both columns.
    @discardableResult
    func full(_ view: NSView) -> RowHandle {
        prepare(view)
        let handle = RowHandle()
        entries.append(.full(view, handle: handle))
        return handle
    }

    func add(_ view: NSView) {
        full(view)
    }

    func value(_ label: String, _ text: @escaping () -> String) {
        let field = UI.label("", digits: true)
        field.isSelectable = true
        row(label, field)
        onUpdate { field.stringValue = text() }
    }

    func note(_ text: String, size: CGFloat = 10.5) {
        full(UI.wrapping(text, size: size))
    }

    func button(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> ActionButton {
        let button = ActionButton(title, symbol: symbol, handler: action)
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        return button
    }

    /// Equal-width columns of push buttons.
    func buttonGrid(_ rows: [[NSButton]]) {
        let buttons = NSGridView(views: rows)
        buttons.rowSpacing = 6
        buttons.columnSpacing = 8
        let all = rows.flatMap { $0 }
        for column in 0..<buttons.numberOfColumns { buttons.column(at: column).xPlacement = .fill }
        full(buttons)
        if let first = all.first {
            NSLayoutConstraint.activate(all.dropFirst().map { $0.widthAnchor.constraint(equalTo: first.widthAnchor) })
        }
    }

    /// Lets the control column, not the content, decide each control's width.
    private func prepare(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        scroll.heightAnchor.constraint(equalToConstant: isMonospaced ? 140 : 110).isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
    }

    /// The editor in a rounded border. `NSBox` follows appearance changes by itself.
    func framed() -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = StudioMetrics.controlRadius
        box.borderWidth = StudioMetrics.hairlineWidth
        box.borderColor = StudioMetrics.cardStrokeColor
        box.fillColor = .textBackgroundColor
        box.contentViewMargins = .zero

        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        textView?.drawsBackground = false
        textView?.textContainerInset = NSSize(width: 2, height: 5)

        let content = NSView()
        box.contentView = content
        UI.pin(scroll, to: content, insets: NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))
        return box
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
