import CircuitCanvas
import CircuitCore
import SwiftUI

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case canvas = "Canvas & Grid"
    case wiring = "Wiring"
    case simulation = "Simulation"
    case appearance = "Appearance"
    case export = "Export"

    var id: String { rawValue }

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
struct StudioSettingsView: View {
    @ObservedObject var settings: StudioSettings
    @State private var tab: SettingsTab = .general
    @State private var confirmingReset = false

    var body: some View {
        HStack(spacing: 10) {
            sidebar
            Form { content }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
        }
        .padding(10)
        .frame(width: 720, height: 520)
        .tint(settings.accentColor)
        .preferredColorScheme(settings.theme.colorScheme)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(SettingsTab.allCases) { item in
                let selected = item == tab
                let shape = RoundedRectangle(cornerRadius: StudioTheme.controlRadius, style: .continuous)
                Button {
                    tab = item
                } label: {
                    Label(item.rawValue, systemImage: item.systemImage)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(shape.fill(selected ? settings.accentColor : .clear))
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }

            Spacer()

            Button {
                confirmingReset = true
            } label: {
                Text("Reset All Settings to Defaults")
                    .font(.system(size: 11))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.roundedRectangle(radius: StudioTheme.controlRadius))
            .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmingReset) {
                Button("Reset All Settings", role: .destructive) { settings.resetToDefaults() }
                Button("Cancel", role: .cancel) {}
            }
        }
        .padding(8)
        .frame(width: 176)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: StudioTheme.panelRadius, style: .continuous))
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .general:
            Section("Startup") {
                choicePicker("Startup circuit", $settings.startupCircuit)
                Picker("Default startup mode", selection: $settings.defaultStartInSimulateMode) {
                    Text("Edit Mode").tag(false)
                    Text("Simulate Mode").tag(true)
                }
            }
            Section("Behavior") {
                Toggle("Confirm before deleting breadboards with parts", isOn: $settings.confirmBreadboardDelete)
                Toggle("Show toast notifications", isOn: $settings.showToasts)
                Toggle("Auto-zoom to fit on template load", isOn: $settings.zoomToFitOnLoad)
            }

        case .canvas:
            Section("Grid") {
                Picker("Grid style", selection: $settings.gridStyle) {
                    ForEach(CanvasGridStyle.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Major grid interval", selection: $settings.majorGridInterval) {
                    ForEach([4, 5, 8, 10], id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle("Snap to grid by default", isOn: $settings.snapToGrid)
            }
            Section("Labels & Hover") {
                Toggle("Show pin labels", isOn: $settings.showPinLabels)
                Toggle("Show reference designators", isOn: $settings.showReferenceDesignators)
                Toggle("Show component values", isOn: $settings.showComponentValues)
                Toggle("Show floating hover tooltips", isOn: $settings.showHoverTooltips)
                Toggle("Highlight connected net on hover", isOn: $settings.highlightConnectedNet)
            }
            Section("Zoom") {
                slider("Zoom sensitivity", $settings.zoomSensitivity, 0.5...2.0, step: 0.1, format: "%.1f×")
                Toggle("Invert scroll-wheel zoom", isOn: $settings.invertScrollZoom)
            }

        case .wiring:
            Section("Behavior") {
                Toggle("Auto-wire when hovering or clicking nodes in Select mode", isOn: $settings.autoWireOnNodeClick)
            }
            Section("New Wires") {
                Picker("Routing style", selection: $settings.wireRoutingStyle) {
                    ForEach(WireRoutingStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Wire color", selection: $settings.wireColor) {
                    ForEach(WireColor.allCases) { Text($0.rawValue).tag($0) }
                }
                slider("Stroke thickness", $settings.wireThickness, 1.5...4.5, step: 0.1, format: "%.1f pt")
            }

        case .simulation:
            Section("Solver") {
                Picker("Target simulation rate", selection: $settings.simulationRate) {
                    ForEach([15, 30, 60], id: \.self) { Text("\($0) Hz").tag($0) }
                }
                slider("Default simulation speed", $settings.defaultSimulationSpeed, 0.25...2.0, step: 0.25, format: "%.2f×")
            }
            Section("Simulate Mode Overlays") {
                Toggle("Show animated current flow", isOn: $settings.showCurrentFlow)
                slider("Current flow speed", $settings.currentFlowSpeed, 0.5...2.5, step: 0.1, format: "%.1f×")
                Toggle("Show voltage heat-map", isOn: $settings.showVoltageColors)
                Toggle("Overcurrent and burnout warnings", isOn: $settings.showOvercurrentWarnings)
                Picker("Oscilloscope history depth", selection: $settings.scopeHistoryDepth) {
                    ForEach([200, 400, 800], id: \.self) { Text("\($0) samples").tag($0) }
                }
            }

        case .appearance:
            Section("Theme") {
                choicePicker("Theme", $settings.theme)
                choicePicker("Accent color", $settings.accent)
            }
            Section("Circuit") {
                Picker("Default breadboard finish", selection: $settings.breadboardFinish) {
                    ForEach(StudioSettings.finishes, id: \.self) { Text($0).tag($0) }
                }
                Picker("Component rendering", selection: $settings.renderStyle) {
                    ForEach(ComponentRenderStyle.allCases) { Text($0.displayName).tag($0) }
                }
            }
            Section("Sidebars") {
                slider("Library width", $settings.leftSidebarWidth, StudioSettings.leftWidthRange, step: 2, format: "%.0f pt")
                slider("Inspector width", $settings.rightSidebarWidth, StudioSettings.rightWidthRange, step: 2, format: "%.0f pt")
            }

        case .export:
            Section("Images") {
                Picker("Default PNG scale", selection: $settings.exportScale) {
                    ForEach(1...4, id: \.self) { Text("\($0)×").tag($0) }
                }
                Toggle("Include grid", isOn: $settings.exportIncludesGrid)
                Toggle("Include simulation overlays", isOn: $settings.exportIncludesSimulation)
            }
            Section("Bill of Materials") {
                choicePicker("Default BOM format", $settings.bomFormat)
            }
        }
    }

    private func choicePicker<Choice: SettingChoice>(_ title: String, _ selection: Binding<Choice>) -> some View
    where Choice.AllCases: RandomAccessCollection {
        Picker(title, selection: selection) {
            ForEach(Choice.allCases) { Text($0.title).tag($0) }
        }
    }

    private func slider(
        _ title: String,
        _ value: Binding<Double>,
        _ range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        LabeledContent(title) {
            HStack {
                // Rounding here keeps the track free of tick marks.
                Slider(value: Binding(
                    get: { value.wrappedValue },
                    set: { value.wrappedValue = ($0 / step).rounded() * step }
                ), in: range)
                .frame(width: 180)
                .accessibilityLabel(title)
                Text(String(format: format, value.wrappedValue))
                    .monospacedDigit()
                    .frame(width: 56, alignment: .trailing)
            }
        }
    }
}
