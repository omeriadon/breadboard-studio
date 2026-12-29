import CircuitCore
import CircuitEngine
import SwiftUI

public struct InspectorSidebarView: View {
    @ObservedObject var viewModel: StudioViewModel

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        // Each inspector owns its header and scroll view, so switching selection resets
        // scroll position and any half-typed draft.
        if let component = viewModel.singleSelectedComponent {
            ComponentInspector(viewModel: viewModel, simulationStore: viewModel.simulationStore, component: component)
                .id(component.id)
        } else if let breadboard = viewModel.singleSelectedBreadboard {
            BreadboardInspector(viewModel: viewModel, breadboard: breadboard)
                .id(breadboard.id)
        } else if let wire = viewModel.singleSelectedWire {
            WireInspector(viewModel: viewModel, simulationStore: viewModel.simulationStore, wire: wire)
                .id(wire.id)
        } else if !viewModel.selection.isEmpty {
            MultiSelectionInspector(viewModel: viewModel)
        } else {
            OverviewInspector(viewModel: viewModel, simulationStore: viewModel.simulationStore)
        }
    }
}

// MARK: - Component

private struct ComponentInspector: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore
    let component: ComponentInstance

    private static let devBoards: Set<String> = ["raspberry_pi_4", "raspberry_pi_pico", "arduino_uno_r3", "esp32_devkit"]

    private var descriptor: ComponentDescriptor? {
        viewModel.document.descriptor(for: component.typeID)
    }

    private var telemetry: ComponentTelemetry {
        simulationStore.snapshot.componentTelemetry[component.id] ?? ComponentTelemetry()
    }

    private var isDevBoard: Bool { Self.devBoards.contains(component.typeID) }

    var body: some View {
        InspectorScaffold(
            title: descriptor?.displayName ?? component.typeID,
            subtitle: descriptor?.category.rawValue ?? "Component"
        ) {
            HeaderButton("Rotate Counter-Clockwise (⇧⌘R)", systemImage: "rotate.left") {
                viewModel.rotateSelected(clockwise: false)
            }
            HeaderButton("Rotate Clockwise (⌘R)", systemImage: "rotate.right") {
                viewModel.rotateSelected(clockwise: true)
            }
            HeaderButton("Delete Component", systemImage: "trash", role: .destructive) {
                viewModel.deleteSelected()
            }
        } content: {
            InspectorSection("Identity") {
                InspectorRow("Label") {
                    CommitField("Label", value: component.label) {
                        viewModel.updateComponentLabel(componentID: component.id, label: $0)
                    }
                }
                if let summary = descriptor?.summary, !summary.isEmpty {
                    Footnote(summary)
                }
            }

            InspectorSection("Electrical") {
                electrical
            }

            if let descriptor {
                // Dev boards edit pin modes in the GPIO table below.
                let properties = descriptor.properties.filter { !(isDevBoard && $0.key.hasPrefix("mode_")) }
                if !properties.isEmpty {
                    InspectorSection("Properties") {
                        ForEach(properties) { spec in
                            PropertyRow(
                                spec: spec,
                                value: component.properties[spec.key] ?? spec.defaultValue,
                                onBeginEditing: { viewModel.beginUndoGroup() }
                            ) { newValue, recordUndo in
                                viewModel.updateComponentProperty(
                                    componentID: component.id,
                                    key: spec.key,
                                    value: newValue,
                                    recordUndo: recordUndo
                                )
                            }
                        }
                    }
                }

                if isDevBoard {
                    GPIOTable(
                        viewModel: viewModel,
                        component: component,
                        descriptor: descriptor,
                        telemetry: telemetry
                    )
                }
            }

            InspectorSection {
                Button {
                    viewModel.showCreateICSheet = true
                } label: {
                    Text("Package as Custom IC…").frame(maxWidth: .infinity)
                }
                .inspectorButtonStyle()
            }
        }
    }

    @ViewBuilder
    private var electrical: some View {
        let t = telemetry

        if viewModel.isSimulating {
            ReadoutStrip([
                ("Voltage", EngineeringFormatter.format(t.voltageDrop, unit: "V")),
                ("Current", EngineeringFormatter.format(t.current, unit: "A")),
                ("Power", EngineeringFormatter.format(t.power, unit: "W")),
            ])

            if descriptor?.symbolKind == .led {
                let brightness = max(0, min(1, t.brightness))
                InspectorRow("Brightness") {
                    ProgressView(value: brightness)
                        .tint(StudioTheme.ledDisplayColor(for: component.stringProperty("color", default: "Red")))
                    ValueText("\(Int((brightness * 100).rounded()))%")
                        .frame(width: 34, alignment: .trailing)
                }
            }
            if component.typeID == "dc_motor" {
                InspectorRow("Motor Speed") { ValueText("\(Int(abs(t.motorRPM).rounded())) RPM") }
            }
            if component.typeID == "servo_motor" {
                InspectorRow("Shaft Angle") { ValueText("\(Int(t.servoAngle.rounded()))°") }
            }
            if component.typeID == "buzzer" {
                InspectorRow("Buzzer") { ValueText(t.isActive ? "Active" : "Silent") }
            }
        } else {
            EditModeNote()
        }

        if t.isOvercurrent {
            Label("Overcurrent", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.red)
        }

        if t.isBlown || component.boolProperty("blown", default: false) {
            HStack {
                Label("Fuse blown", systemImage: "flame.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.red)
                Spacer()
                Button("Reset Fuse") {
                    viewModel.handleInteractiveToggle(componentID: component.id, pinID: "blown")
                }
                .inspectorButtonStyle()
            }
        }
    }
}

// MARK: - Property Controls

private struct PropertyRow: View {
    let spec: PropertySpec
    let value: PropertyValue
    let onBeginEditing: () -> Void
    let onChange: (PropertyValue, Bool) -> Void

    /// Percent sliders hold a 0–1 fraction. Temperatures take no SI prefix.
    private func readout(_ current: Double, unit: String) -> String {
        switch unit {
        case "%":
            return "\(Int((current * 100).rounded()))%"
        case "°C":
            return "\(Int(current.rounded())) °C"
        default:
            return EngineeringFormatter.format(current, unit: unit)
        }
    }

    var body: some View {
        InspectorRow(spec.label) {
            switch spec.control {
            case .numeric(let minVal, let maxVal, let step, let unit):
                NumericField(
                    label: spec.label,
                    value: value.doubleValue ?? spec.defaultValue.doubleValue ?? 0,
                    range: minVal...maxVal,
                    step: step,
                    unit: unit
                ) { newValue in
                    if case .int = spec.defaultValue {
                        onChange(.int(Int(newValue.rounded())), true)
                    } else {
                        onChange(.double(newValue), true)
                    }
                }

            case .slider(let minVal, let maxVal, let unit):
                let current = value.doubleValue ?? spec.defaultValue.doubleValue ?? 0.5
                Slider(
                    value: Binding(
                        get: { min(max(current, minVal), maxVal) },
                        set: { onChange(.double($0), false) }
                    ),
                    in: minVal...maxVal
                ) { editing in
                    if editing { onBeginEditing() }
                }
                .controlSize(.small)
                .accessibilityLabel(spec.label)
                ValueText(readout(current, unit: unit))
                    .frame(minWidth: 38, alignment: .trailing)

            case .toggle:
                let current = value.boolValue ?? spec.defaultValue.boolValue ?? false
                Toggle(spec.label, isOn: Binding(
                    get: { current },
                    set: { onChange(.bool($0), true) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)

            case .picker(let options):
                let current = value.stringValue ?? spec.defaultValue.stringValue ?? (options.first ?? "")
                Picker(spec.label, selection: Binding(
                    get: { current },
                    set: { onChange(.string($0), true) }
                )) {
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

            case .text:
                TextField(spec.label, text: Binding(
                    get: { value.stringValue ?? "" },
                    set: { onChange(.string($0), false) }
                ))
                .inspectorFieldStyle()
            }
        }
    }
}

private struct NumericField: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    let onCommit: (Double) -> Void

    @State private var text = ""

    var body: some View {
        HStack(spacing: 4) {
            TextField(label, text: $text)
                .inspectorFieldStyle()
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .onSubmit(commit)
            // Fixed width keeps every field in the column the same size.
            Text(unit)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 28, alignment: .leading)
            Stepper(label, value: Binding(
                get: { value },
                set: { onCommit(clamp($0)) }
            ), in: range, step: step)
            .labelsHidden()
            .controlSize(.small)
        }
        .onAppear { text = format(value) }
        .onChange(of: value) { _, newValue in text = format(newValue) }
    }

    private func clamp(_ v: Double) -> Double {
        min(max(v, range.lowerBound), range.upperBound)
    }

    private func commit() {
        guard let parsed = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            text = format(value)
            return
        }
        let clamped = clamp(parsed)
        text = format(clamped)
        onCommit(clamped)
    }

    private func format(_ v: Double) -> String {
        if abs(v) < 0.001 && v != 0 {
            return String(format: "%.6g", v)
        }
        if abs(v - v.rounded()) < 1e-9 {
            return String(format: "%.0f", v)
        }
        return String(format: "%.4g", v)
    }
}

// MARK: - GPIO Table

private struct GPIOTable: View {
    @ObservedObject var viewModel: StudioViewModel
    let component: ComponentInstance
    let descriptor: ComponentDescriptor
    let telemetry: ComponentTelemetry

    var body: some View {
        let pins = descriptor.pins.filter { $0.role == .gpio }
        InspectorSection("GPIO Pins", detail: "\(pins.count)") {
            VStack(spacing: 0) {
                ForEach(Array(pins.enumerated()), id: \.element.id) { index, pin in
                    row(pin)
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(index.isMultiple(of: 2) ? 0.04 : 0))
                        )
                }
            }
            .padding(.horizontal, -6)
            Footnote("L low · H high · B blink · I input")
        }
    }

    private func row(_ pin: PinDefinition) -> some View {
        let key = "mode_\(pin.id)"
        let mode = component.stringProperty(key, default: descriptor.defaultPropertyMap[key]?.stringValue ?? "LOW")
        let voltage = telemetry.pinVoltages[pin.id] ?? 0

        return HStack(spacing: 8) {
            Text(pin.label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            PinModeControl(pin: pin.label, selection: mode) {
                viewModel.updateComponentProperty(componentID: component.id, key: key, value: .string($0))
            }

            if viewModel.isSimulating {
                Text(String(format: "%.1fV", voltage))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(voltage > 1.6 ? .primary : .secondary)
                    .frame(width: 32, alignment: .trailing)
            }
        }
    }
}

/// Four-segment pin mode switch, narrow enough for the slimmest sidebar.
private struct PinModeControl: View {
    let pin: String
    let selection: String
    let onSelect: (String) -> Void

    private static let modes: [(value: String, letter: String, name: String, color: Color?)] = [
        ("LOW", "L", "Low", Color.gray),
        ("HIGH", "H", "High", nil),
        ("BLINK", "B", "Blink", Color.orange),
        ("INPUT", "I", "Input", Color.green),
    ]

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Self.modes, id: \.value) { mode in
                let selected = selection == mode.value
                Button {
                    onSelect(mode.value)
                } label: {
                    Text(mode.letter)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .frame(width: 22, height: 16)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(selected ? (mode.color ?? StudioTheme.xcodeBlue) : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(pin): \(mode.name)")
                .accessibilityLabel("\(pin) \(mode.name)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.07)))
    }
}

// MARK: - Breadboard

private struct BreadboardInspector: View {
    @ObservedObject var viewModel: StudioViewModel
    let breadboard: BreadboardInstance

    var body: some View {
        InspectorScaffold(title: breadboard.kind.shortName, subtitle: "Breadboard") {
            HeaderButton("Delete Breadboard", systemImage: "trash", role: .destructive) {
                viewModel.deleteSelected()
            }
        } content: {
            InspectorSection("Identity") {
                InspectorRow("Label") {
                    CommitField("Label", value: breadboard.label) {
                        viewModel.updateBreadboard(id: breadboard.id, label: $0)
                    }
                }
                InspectorRow("Type") { ValueText(breadboard.kind.shortName) }
                InspectorRow("Tie-Points") { ValueText("\(breadboard.spec.holes.count)") }
            }

            InspectorSection("Appearance") {
                InspectorRow("Finish") {
                    Picker("Finish", selection: Binding(
                        get: { breadboard.colorTheme },
                        set: { viewModel.updateBreadboard(id: breadboard.id, colorTheme: $0) }
                    )) {
                        ForEach(StudioSettings.finishes, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
    }
}

// MARK: - Wire

private struct WireInspector: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore
    let wire: Wire

    var body: some View {
        InspectorScaffold(title: "Wire", subtitle: "\(wire.color.rawValue) · \(wire.routingStyle.rawValue)") {
            HeaderButton("Delete Wire", systemImage: "trash", role: .destructive) {
                viewModel.deleteSelected()
            }
        } content: {
            InspectorSection("Identity") {
                InspectorRow("Net Label") {
                    CommitField("VCC, SDA, PWM…", value: wire.label) {
                        viewModel.updateWire(id: wire.id, label: $0)
                    }
                }
            }

            InspectorSection("Electrical") {
                if viewModel.isSimulating {
                    let telemetry = simulationStore.snapshot.wireTelemetry[wire.id]
                    ReadoutStrip([
                        ("Voltage", EngineeringFormatter.format(telemetry?.voltage ?? 0, unit: "V")),
                        ("Current", EngineeringFormatter.format(telemetry?.current ?? 0, unit: "A")),
                    ])
                } else {
                    EditModeNote()
                }
            }

            InspectorSection("Appearance") {
                InspectorRow("Color", alignment: .top) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(20), spacing: 4), count: 5), spacing: 4) {
                        ForEach(WireColor.allCases) { swatch($0) }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                InspectorRow("Routing") {
                    Picker("Routing", selection: Binding(
                        get: { wire.routingStyle },
                        set: {
                            viewModel.updateWire(id: wire.id, routingStyle: $0)
                            viewModel.setting(\.wireRoutingStyle).wrappedValue = $0
                        }
                    )) {
                        ForEach(WireRoutingStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
    }

    private func swatch(_ color: WireColor) -> some View {
        let selected = wire.color == color
        return Button {
            viewModel.updateWire(id: wire.id, color: color)
            viewModel.setting(\.wireColor).wrappedValue = color
        } label: {
            Circle()
                .fill(StudioTheme.wireColor(color))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                .frame(width: 14, height: 14)
                .frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(selected ? Color.primary : .clear, lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(color.rawValue)
        .accessibilityLabel(color.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Multiple Selection

private struct MultiSelectionInspector: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        let selection = viewModel.selection
        InspectorScaffold(title: "\(selection.totalCount) Items", subtitle: "Multiple selection") {
            HeaderButton("Rotate Clockwise (⌘R)", systemImage: "rotate.right") {
                viewModel.rotateSelected(clockwise: true)
            }
            HeaderButton("Duplicate (⌘D)", systemImage: "plus.square.on.square") {
                viewModel.duplicateSelected()
            }
            HeaderButton("Delete Selection", systemImage: "trash", role: .destructive) {
                viewModel.deleteSelected()
            }
        } content: {
            InspectorSection("Selection") {
                InspectorRow("Components") { ValueText("\(selection.componentIDs.count)") }
                InspectorRow("Breadboards") { ValueText("\(selection.breadboardIDs.count)") }
                InspectorRow("Wires") { ValueText("\(selection.wireIDs.count)") }
            }

            if !selection.componentIDs.isEmpty {
                InspectorSection {
                    Button {
                        viewModel.showCreateICSheet = true
                    } label: {
                        Text("Package as Custom IC…").frame(maxWidth: .infinity)
                    }
                    .inspectorButtonStyle()
                }
            }
        }
    }
}

// MARK: - Circuit Overview

private struct OverviewInspector: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore

    var body: some View {
        let document = viewModel.document
        let snapshot = simulationStore.snapshot
        InspectorScaffold(title: "Circuit", subtitle: "Overview") {
            EmptyView()
        } content: {
            InspectorSection("Identity") {
                InspectorRow("Title") {
                    TextField("Circuit Title", text: Binding(
                        get: { viewModel.document.title },
                        set: { viewModel.updateDocumentMetadata(title: $0) }
                    ))
                    .inspectorFieldStyle()
                }
                InspectorRow("Notes", alignment: .top) {
                    TextEditor(text: Binding(
                        get: { viewModel.document.notes },
                        set: { viewModel.updateDocumentMetadata(notes: $0) }
                    ))
                    .font(.system(size: 11))
                    .scrollContentBackground(.hidden)
                    .padding(.vertical, 4)
                    .frame(height: 60)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                            .allowsHitTesting(false)
                    )
                    .accessibilityLabel("Notes")
                }
            }

            InspectorSection("Statistics") {
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        metric("Components", "\(document.components.count)")
                        metric("Breadboards", "\(document.breadboards.count)")
                    }
                    GridRow {
                        metric("Wires", "\(document.wires.count)")
                        metric("Power", EngineeringFormatter.format(snapshot.totalPowerWatts, unit: "W"))
                    }
                }
                InspectorRow("Custom ICs") { ValueText("\(document.subcircuits.count)") }
                InspectorRow("Solver") {
                    Circle()
                        .fill(snapshot.isConverged ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    ValueText(snapshot.isConverged ? "Converged" : "Approximated")
                }
            }

            InspectorSection("Export") {
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        exportButton("PNG") { viewModel.exportPNG() }
                        exportButton("PDF") { viewModel.exportPDF() }
                    }
                    GridRow {
                        exportButton("SVG") { viewModel.exportSVG() }
                        exportButton("SPICE") { viewModel.exportSPICE() }
                    }
                    GridRow {
                        exportButton("BOM MD") { viewModel.exportBOM(.markdown) }
                        exportButton("BOM CSV") { viewModel.exportBOM(.csv) }
                    }
                }
            }
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
        .accessibilityElement(children: .combine)
    }

    private func exportButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .inspectorButtonStyle()
        .help("Export \(title)…")
    }
}

// MARK: - Building Blocks

/// Fixed header with compact actions above a scrolling stack of sections.
private struct InspectorScaffold<Actions: View, Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let actions: Actions
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .help(title)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack(spacing: 2) { actions }
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .frame(height: 46)

            Divider()

            ScrollView {
                VStack(spacing: 0) { content }
            }
        }
    }
}

private struct HeaderButton: View {
    let title: String
    let systemImage: String
    let role: ButtonRole?
    let action: () -> Void
    @State private var isHovered = false

    init(_ title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12))
                .foregroundStyle(role == .destructive && isHovered ? Color.red : Color.primary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// A titled block closed by a hairline. No card chrome: the sidebar is already a panel.
private struct InspectorSection<Content: View>: View {
    let title: String?
    let detail: String?
    @ViewBuilder let content: Content

    init(_ title: String? = nil, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                HStack {
                    Text(title.uppercased())
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let detail {
                        Text(detail)
                            .font(.system(size: 10))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.bottom, 1)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)

        Divider()
    }
}

/// Label column on the left, control flush right.
private struct InspectorRow<Content: View>: View {
    let label: String
    let alignment: VerticalAlignment
    @ViewBuilder let content: Content

    init(_ label: String, alignment: VerticalAlignment = .center, @ViewBuilder content: () -> Content) {
        self.label = label
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        HStack(alignment: alignment, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 84, alignment: .leading)
                .padding(.top, alignment == .top ? 4 : 0)
            HStack(spacing: 6) { content }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minHeight: 22)
    }
}

/// Text field that commits on Return or when focus leaves.
private struct CommitField: View {
    let placeholder: String
    let value: String
    let onCommit: (String) -> Void
    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(_ placeholder: String, value: String, onCommit: @escaping (String) -> Void) {
        self.placeholder = placeholder
        self.value = value
        self.onCommit = onCommit
        _draft = State(initialValue: value)
    }

    var body: some View {
        TextField(placeholder, text: $draft)
            .inspectorFieldStyle()
            .focused($isFocused)
            .onSubmit(commit)
            .onChange(of: isFocused) { _, focused in if !focused { commit() } }
            .onChange(of: value) { _, newValue in draft = newValue }
    }

    private func commit() {
        if draft != value { onCommit(draft) }
    }
}

private struct ValueText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
    }
}

private struct Footnote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct EditModeNote: View {
    var body: some View {
        Text("Enter Simulate mode (⌘P) for live readings")
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }
}

/// Equal-width live readouts in a single bar.
private struct ReadoutStrip: View {
    let items: [(title: String, value: String)]

    init(_ items: [(title: String, value: String)]) { self.items = items }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.title) { index, item in
                if index > 0 {
                    Divider().frame(height: 22)
                }
                VStack(spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                    Text(item.value)
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

private extension View {
    func inspectorFieldStyle() -> some View {
        textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .font(.system(size: 11))
    }

    func inspectorButtonStyle() -> some View {
        buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: StudioTheme.controlRadius))
            .controlSize(.small)
            .tint(.primary)
    }
}
