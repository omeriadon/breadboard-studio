import CircuitCore
import CircuitEngine
import SwiftUI

public struct InspectorSidebarView: View {
    @ObservedObject var viewModel: StudioViewModel

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: headerIcon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(StudioTheme.xcodeBlue)
                Text(headerTitle)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let comp = viewModel.singleSelectedComponent {
                        ComponentInspectorContent(viewModel: viewModel, simulationStore: viewModel.simulationStore, component: comp)
                    } else if let bb = viewModel.singleSelectedBreadboard {
                        BreadboardInspectorContent(viewModel: viewModel, breadboard: bb)
                    } else if let wire = viewModel.singleSelectedWire {
                        WireInspectorContent(viewModel: viewModel, simulationStore: viewModel.simulationStore, wire: wire)
                    } else if !viewModel.selection.isEmpty {
                        MultiSelectionInspectorContent(viewModel: viewModel)
                    } else {
                        CircuitOverviewInspectorContent(viewModel: viewModel, simulationStore: viewModel.simulationStore)
                    }
                }
                .padding(14)
            }
        }
    }

    private var headerTitle: String {
        if viewModel.singleSelectedComponent != nil { return "Component Inspector" }
        if viewModel.singleSelectedBreadboard != nil { return "Breadboard Inspector" }
        if viewModel.singleSelectedWire != nil { return "Wire Inspector" }
        if !viewModel.selection.isEmpty { return "Multiple Selected" }
        return "Circuit Overview"
    }

    private var headerIcon: String {
        if viewModel.singleSelectedComponent != nil { return "slider.horizontal.3" }
        if viewModel.singleSelectedBreadboard != nil { return "square.grid.3x3.fill" }
        if viewModel.singleSelectedWire != nil { return "point.topleft.down.curvedto.point.bottomright.up" }
        if !viewModel.selection.isEmpty { return "square.on.square" }
        return "info.circle.fill"
    }
}

// MARK: - Single Component Inspector

private struct ComponentInspectorContent: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore
    let component: ComponentInstance
    @State private var labelDraft: String = ""

    private var descriptor: ComponentDescriptor? {
        viewModel.document.descriptor(for: component.typeID)
    }

    private var telemetry: ComponentTelemetry? {
        simulationStore.snapshot.componentTelemetry[component.id]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Identity & Actions
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if let descriptor {
                        let tint = StudioTheme.categoryTint(descriptor.category)
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tint.opacity(0.16))
                            Image(systemName: StudioTheme.symbolName(for: descriptor.symbolKind))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(tint)
                        }
                        .frame(width: 34, height: 34)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(descriptor?.displayName ?? component.typeID)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Text(descriptor?.category.rawValue ?? "Component")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                // Editable Label
                HStack {
                    Text("Label")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    TextField("Label", text: $labelDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit {
                            viewModel.updateComponentLabel(componentID: component.id, label: labelDraft)
                        }
                }

                // Rotate & Delete Action Bar
                HStack(spacing: 6) {
                    Button {
                        viewModel.rotateSelected(clockwise: false)
                    } label: {
                        Label("CCW", systemImage: "rotate.left")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        viewModel.rotateSelected(clockwise: true)
                    } label: {
                        Label("CW", systemImage: "rotate.right")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(role: .destructive) {
                        viewModel.deleteSelected()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.red)
                    .help("Delete selected component")
                }
            }

            // Live Electrical Telemetry Card
            LiveTelemetryCard(
                viewModel: viewModel,
                component: component,
                descriptor: descriptor,
                telemetry: telemetry
            )

            // Dynamic Properties Form (skip GPIO mode pickers on Pi since they get the rich matrix)
            if let descriptor {
                let isDevBoard = ["raspberry_pi_4", "raspberry_pi_pico", "arduino_uno_r3", "esp32_devkit"].contains(component.typeID)
                let visibleProps = descriptor.properties.filter { prop in
                    !(isDevBoard && prop.key.hasPrefix("mode_"))
                }
                if !visibleProps.isEmpty {
                    InspectorSectionCard(title: "Properties", systemImage: "dial.medium") {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(visibleProps) { prop in
                                DynamicPropertyRow(
                                    spec: prop,
                                    value: component.properties[prop.key] ?? prop.defaultValue,
                                    onBeginEditing: { viewModel.beginUndoGroup() }
                                ) { newValue, recordUndo in
                                    viewModel.updateComponentProperty(
                                        componentID: component.id,
                                        key: prop.key,
                                        value: newValue,
                                        recordUndo: recordUndo
                                    )
                                }
                            }
                        }
                    }
                }

                // Interactive GPIO matrix for Raspberry Pi, Pico, Arduino and ESP32
                if isDevBoard {
                    GPIOMatrix(
                        viewModel: viewModel,
                        component: component,
                        descriptor: descriptor,
                        telemetry: telemetry
                    )
                }

                // Brief Component Info
                if !descriptor.summary.isEmpty {
                    Text(descriptor.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { labelDraft = component.label }
        .onChange(of: component.id) { _, _ in labelDraft = component.label }
        .onChange(of: component.label) { _, newValue in labelDraft = newValue }
    }
}

private struct LiveTelemetryCard: View {
    @ObservedObject var viewModel: StudioViewModel
    let component: ComponentInstance
    let descriptor: ComponentDescriptor?
    let telemetry: ComponentTelemetry?

    var body: some View {
        let t = telemetry ?? ComponentTelemetry()
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(viewModel.isSimulating ? StudioTheme.xcodeBlue : Color.secondary)
                    .frame(width: 7, height: 7)
                Text("LIVE TELEMETRY")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(StudioTheme.xcodeBlue)
                Spacer()
                Text(viewModel.isSimulating ? "LIVE" : "DC")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(StudioTheme.xcodeBlue)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(RoundedRectangle(cornerRadius: 4).fill(StudioTheme.xcodeBlue.opacity(0.16)))
            }

            HStack(spacing: 8) {
                telemetryMetric(title: "Voltage", value: EngineeringFormatter.format(t.voltageDrop, unit: "V"))
                telemetryMetric(title: "Current", value: EngineeringFormatter.format(t.current, unit: "A"))
                telemetryMetric(title: "Power", value: EngineeringFormatter.format(t.power, unit: "W"))
            }

            // Status Badges & Indicators
            if descriptor?.symbolKind == .led {
                let ledColor = StudioTheme.ledDisplayColor(for: component.stringProperty("color", default: "Red"))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Brightness")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((max(0, min(1, t.brightness)) * 100).rounded()))%")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    }
                    ProgressView(value: max(0, min(1, t.brightness)))
                        .tint(ledColor)
                }
            }

            if component.typeID == "dc_motor" {
                HStack {
                    Label("Motor Speed", systemImage: "fan.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(abs(t.motorRPM).rounded())) RPM")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(abs(t.motorRPM) > 5 ? StudioTheme.xcodeBlue : .secondary)
                }
            }

            if component.typeID == "servo_motor" {
                HStack {
                    Label("Shaft Angle", systemImage: "gearshape.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(t.servoAngle.rounded()))°")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(t.isActive ? StudioTheme.xcodeBlue : .secondary)
                }
                .accessibilityElement(children: .combine)
            }

            if component.typeID == "buzzer" {
                HStack(spacing: 6) {
                    Image(systemName: t.isActive ? "speaker.wave.3.fill" : "speaker.slash.fill")
                        .foregroundStyle(t.isActive ? StudioTheme.xcodeBlue : .secondary)
                    Text(t.isActive ? "Buzzer Active" : "Buzzer Silent")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(t.isActive ? StudioTheme.xcodeBlue : .secondary)
                }
            }

            if t.isOvercurrent {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("OVERCURRENT WARNING")
                        .font(.system(size: 10.5, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.red))
            }

            if t.isBlown || component.boolProperty("blown", default: false) {
                HStack(spacing: 8) {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(.red)
                    Text("Fuse Blown")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Reset Fuse") {
                        viewModel.handleInteractiveToggle(componentID: component.id, pinID: "blown")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(StudioTheme.xcodeBlue)
                    .controlSize(.mini)
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.red.opacity(0.12))
                )
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(StudioTheme.xcodeBlue.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(StudioTheme.xcodeBlue.opacity(0.28), lineWidth: 1)
                )
        )
    }

    private func telemetryMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        )
    }
}

// MARK: - Dynamic Property Controls

private struct DynamicPropertyRow: View {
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
        switch spec.control {
        case .numeric(let minVal, let maxVal, let step, let unit):
            NumericPropertyControl(
                label: spec.label,
                value: value.doubleValue ?? spec.defaultValue.doubleValue ?? 0,
                minVal: minVal,
                maxVal: maxVal,
                step: step,
                unit: unit
            ) { newVal in
                if case .int = spec.defaultValue {
                    onChange(.int(Int(newVal.rounded())), true)
                } else {
                    onChange(.double(newVal), true)
                }
            }

        case .slider(let minVal, let maxVal, let unit):
            let current = value.doubleValue ?? spec.defaultValue.doubleValue ?? 0.5
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(spec.label)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(readout(current, unit: unit))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(StudioTheme.xcodeBlue)
                }
                Slider(
                    value: Binding(
                        get: { min(max(current, minVal), maxVal) },
                        set: { onChange(.double($0), false) }
                    ),
                    in: minVal...maxVal,
                    onEditingChanged: { editing in
                        if editing { onBeginEditing() }
                    }
                )
                .tint(StudioTheme.xcodeBlue)
            }

        case .toggle:
            let current = value.boolValue ?? spec.defaultValue.boolValue ?? false
            Toggle(isOn: Binding(
                get: { current },
                set: { onChange(.bool($0), true) }
            )) {
                Text(spec.label)
                    .font(.system(size: 12, weight: .medium))
            }
            .toggleStyle(.switch)
            .tint(StudioTheme.xcodeBlue)
            .controlSize(.small)

        case .picker(let options):
            let current = value.stringValue ?? spec.defaultValue.stringValue ?? (options.first ?? "")
            HStack {
                Text(spec.label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { current },
                    set: { onChange(.string($0), true) }
                )) {
                    ForEach(options, id: \.self) { opt in
                        Text(opt).tag(opt)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 130)
            }

        case .text:
            let current = value.stringValue ?? ""
            VStack(alignment: .leading, spacing: 4) {
                Text(spec.label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(spec.label, text: Binding(
                    get: { current },
                    set: { onChange(.string($0), false) }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
            }
        }
    }
}

private struct NumericPropertyControl: View {
    let label: String
    let value: Double
    let minVal: Double
    let maxVal: Double
    let step: Double
    let unit: String
    let onCommit: (Double) -> Void

    @State private var textValue: String = ""

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            HStack(spacing: 3) {
                TextField("", text: $textValue)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 78)
                    .onSubmit { commitText() }
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 16, alignment: .leading)
                }
                Stepper("", value: Binding(
                    get: { value },
                    set: { onCommit(min(max($0, minVal), maxVal)) }
                ), in: minVal...maxVal, step: step)
                .labelsHidden()
                .controlSize(.small)
            }
        }
        .onAppear { textValue = formatNumber(value) }
        .onChange(of: value) { _, newValue in textValue = formatNumber(newValue) }
    }

    private func commitText() {
        if let parsed = Double(textValue.trimmingCharacters(in: .whitespacesAndNewlines)) {
            onCommit(min(max(parsed, minVal), maxVal))
        } else {
            textValue = formatNumber(value)
        }
    }

    private func formatNumber(_ v: Double) -> String {
        if abs(v) < 0.001 && v != 0 {
            return String(format: "%.6g", v)
        }
        if abs(v - v.rounded()) < 1e-9 {
            return String(format: "%.0f", v)
        }
        return String(format: "%.4g", v)
    }
}

// MARK: - GPIO Interactive Matrix

private struct GPIOMatrix: View {
    @ObservedObject var viewModel: StudioViewModel
    let component: ComponentInstance
    let descriptor: ComponentDescriptor
    let telemetry: ComponentTelemetry?

    private var gpioPins: [PinDefinition] {
        descriptor.pins.filter { $0.role == .gpio }
    }

    private let modes: [(value: String, short: String, color: Color)] = [
        ("LOW", "LOW", Color.secondary),
        ("HIGH", "HIGH", StudioTheme.xcodeBlue),
        ("BLINK", "BLINK", Color.orange),
        ("INPUT", "IN", Color.green)
    ]

    var body: some View {
        InspectorSectionCard(title: "GPIO Header Control (\(gpioPins.count) pins)", systemImage: "memorychip.fill") {
            VStack(spacing: 5) {
                ForEach(gpioPins) { pin in
                    let key = "mode_\(pin.id)"
                    let currentMode = component.stringProperty(key, default: descriptor.defaultPropertyMap[key]?.stringValue ?? "LOW")
                    let voltage = telemetry?.pinVoltages[pin.id] ?? 0
                    HStack(spacing: 6) {
                        Text(pin.label)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .frame(width: 40, alignment: .leading)
                            .lineLimit(1)

                        Text(String(format: "%.2fV", voltage))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(voltage > 1.6 ? StudioTheme.xcodeBlue : .secondary)
                            .frame(width: 36, alignment: .trailing)

                        Spacer(minLength: 2)

                        HStack(spacing: 2) {
                            ForEach(modes, id: \.value) { mode in
                                let selected = currentMode == mode.value
                                Button {
                                    viewModel.updateComponentProperty(
                                        componentID: component.id,
                                        key: key,
                                        value: .string(mode.value)
                                    )
                                } label: {
                                    Text(mode.short)
                                        .font(.system(size: 8.5, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 3)
                                        .foregroundStyle(selected ? .white : .secondary)
                                        .background(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(selected ? mode.color : Color.primary.opacity(0.06))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }
}

// MARK: - Breadboard Inspector

private struct BreadboardInspectorContent: View {
    @ObservedObject var viewModel: StudioViewModel
    let breadboard: BreadboardInstance
    @State private var labelDraft: String = ""

    private let themes = StudioSettings.finishes

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            InspectorSectionCard(title: "Breadboard", systemImage: "square.grid.3x3.fill") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Label")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 54, alignment: .leading)
                        TextField("Label", text: $labelDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .onSubmit {
                                viewModel.updateBreadboard(id: breadboard.id, label: labelDraft)
                            }
                    }

                    HStack {
                        Text("Type")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(breadboard.kind.shortName)
                            .font(.system(size: 11.5, weight: .semibold))
                    }

                    HStack {
                        Text("Tie-Points")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(breadboard.spec.holes.count) holes")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Color Theme")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Picker("Theme", selection: Binding(
                            get: { breadboard.colorTheme },
                            set: { viewModel.updateBreadboard(id: breadboard.id, colorTheme: $0) }
                        )) {
                            ForEach(themes, id: \.self) { t in
                                Text(t).tag(t)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }
            }

            Button(role: .destructive) {
                viewModel.deleteSelected()
            } label: {
                Label("Delete Breadboard", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
        .onAppear { labelDraft = breadboard.label }
        .onChange(of: breadboard.id) { _, _ in labelDraft = breadboard.label }
    }
}

// MARK: - Wire Inspector

private struct WireInspectorContent: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore
    let wire: Wire
    @State private var labelDraft: String = ""

    private var telemetry: WireTelemetry? {
        simulationStore.snapshot.wireTelemetry[wire.id]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Live Voltage & Current
            InspectorSectionCard(title: "Live Net Reading", systemImage: "bolt.horizontal.fill") {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Voltage")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(EngineeringFormatter.format(telemetry?.voltage ?? 0, unit: "V"))
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .foregroundStyle(StudioTheme.xcodeBlue)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Current")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(EngineeringFormatter.format(telemetry?.current ?? 0, unit: "A"))
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            InspectorSectionCard(title: "Appearance", systemImage: "paintpalette.fill") {
                VStack(alignment: .leading, spacing: 12) {
                    // 9 Color Swatches
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Color")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                            ForEach(WireColor.allCases) { wc in
                                let selected = wire.color == wc
                                Button {
                                    viewModel.updateWire(id: wire.id, color: wc)
                                    viewModel.setting(\.wireColor).wrappedValue = wc
                                } label: {
                                    ZStack {
                                        Circle()
                                            .fill(StudioTheme.wireColor(wc))
                                            .frame(width: 24, height: 24)
                                            .overlay(
                                                Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
                                            )
                                        if selected {
                                            Circle()
                                                .strokeBorder(StudioTheme.xcodeBlue, lineWidth: 2.5)
                                                .frame(width: 30, height: 30)
                                        }
                                    }
                                    .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.plain)
                                .help(wc.rawValue)
                            }
                        }
                    }

                    // Routing Style Picker
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Routing Style")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Picker("Style", selection: Binding(
                            get: { wire.routingStyle },
                            set: {
                                viewModel.updateWire(id: wire.id, routingStyle: $0)
                                viewModel.setting(\.wireRoutingStyle).wrappedValue = $0
                            }
                        )) {
                            ForEach(WireRoutingStyle.allCases) { style in
                                Text(style.rawValue).tag(style)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                    }

                    // Label
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Net Label")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("e.g. VCC, SDA, PWM", text: $labelDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .onSubmit {
                                viewModel.updateWire(id: wire.id, label: labelDraft)
                            }
                    }
                }
            }

            Button(role: .destructive) {
                viewModel.deleteSelected()
            } label: {
                Label("Delete Wire", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
        .onAppear { labelDraft = wire.label }
        .onChange(of: wire.id) { _, _ in labelDraft = wire.label }
    }
}

// MARK: - Multi-Selection Inspector

private struct MultiSelectionInspectorContent: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            InspectorSectionCard(title: "Selection Summary", systemImage: "square.on.square") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(viewModel.selection.totalCount) items selected")
                        .font(.system(size: 14, weight: .semibold))
                    HStack(spacing: 12) {
                        Label("\(viewModel.selection.componentIDs.count)", systemImage: "cpu")
                        Label("\(viewModel.selection.breadboardIDs.count)", systemImage: "square.grid.3x3")
                        Label("\(viewModel.selection.wireIDs.count)", systemImage: "line.diagonal")
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 8) {
                if !viewModel.selection.componentIDs.isEmpty {
                    Button {
                        viewModel.showCreateICSheet = true
                    } label: {
                        Label("Package as Custom IC…", systemImage: "shippingbox.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(StudioTheme.xcodeBlue)
                }

                HStack(spacing: 8) {
                    Button {
                        viewModel.rotateSelected(clockwise: true)
                    } label: {
                        Label("Rotate", systemImage: "rotate.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        viewModel.duplicateSelected()
                    } label: {
                        Label("Duplicate", systemImage: "plus.square.on.square")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                Button(role: .destructive) {
                    viewModel.deleteSelected()
                } label: {
                    Label("Delete Selected", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
        }
    }
}

// MARK: - Circuit Overview Inspector

private struct CircuitOverviewInspectorContent: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            InspectorSectionCard(title: "Circuit Info", systemImage: "doc.text.fill") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Title")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("Circuit Title", text: Binding(
                        get: { viewModel.document.title },
                        set: { viewModel.updateDocumentMetadata(title: $0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, weight: .medium))

                    Text("Notes")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextEditor(text: Binding(
                        get: { viewModel.document.notes },
                        set: { viewModel.updateDocumentMetadata(notes: $0) }
                    ))
                    .font(.system(size: 11.5))
                    .frame(height: 68)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                            )
                    )
                }
            }

            InspectorSectionCard(title: "Live Statistics", systemImage: "waveform.path.ecg") {
                VStack(spacing: 7) {
                    statRow("Total Power", EngineeringFormatter.format(simulationStore.snapshot.totalPowerWatts, unit: "W"), highlight: true)
                    statRow("Components", "\(viewModel.document.components.count)")
                    statRow("Breadboards", "\(viewModel.document.breadboards.count)")
                    statRow("Wires", "\(viewModel.document.wires.count)")
                    statRow("Custom ICs", "\(viewModel.document.subcircuits.count)")
                    statRow("Solver", simulationStore.snapshot.isConverged ? "Converged" : "Approximated",
                            color: simulationStore.snapshot.isConverged ? .green : .orange)
                }
            }

            InspectorSectionCard(title: "Export", systemImage: "square.and.arrow.up") {
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        exportButton("PNG") { viewModel.exportPNG() }
                        exportButton("PDF") { viewModel.exportPDF() }
                        exportButton("SVG") { viewModel.exportSVG() }
                    }
                    exportButton("SPICE Netlist (.cir)…") { viewModel.exportSPICE() }
                    HStack(spacing: 6) {
                        exportButton("BOM (Markdown)…") { viewModel.exportBOM(.markdown) }
                        exportButton("BOM (CSV)…") { viewModel.exportBOM(.csv) }
                    }
                    exportButton("BOM (Default: \(viewModel.settings.bomFormat.title))") {
                        viewModel.exportBOM(viewModel.settings.bomFormat)
                    }
                }
            }
        }
    }

    private func exportButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.roundedRectangle(radius: StudioTheme.controlRadius))
        .controlSize(.small)
    }

    private func statRow(_ label: String, _ value: String, highlight: Bool = false, color: Color? = nil) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(color ?? (highlight ? StudioTheme.xcodeBlue : .primary))
        }
    }
}

// MARK: - Reusable Card

private struct InspectorSectionCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(StudioTheme.xcodeBlue)
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            content
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
        )
    }
}
