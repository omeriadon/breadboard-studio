import AppKit
import CircuitCanvas
import CircuitCore
import Luminare
import SwiftUI

private enum SettingsTab: String, CaseIterable, LuminareTabItem {
    case general = "General"
    case canvas = "Canvas & Grid"
    case wiring = "Wiring"
    case simulation = "Simulation"
    case appearance = "Appearance"
    case export = "Export"

    var id: String { rawValue }
    var title: String { rawValue }

    var icon: Image {
        let name = switch self {
        case .general:    "gearshape"
        case .canvas:     "grid"
        case .wiring:     "point.topleft.down.curvedto.point.bottomright.up"
        case .simulation: "waveform.path.ecg"
        case .appearance: "paintpalette"
        case .export:     "square.and.arrow.up"
        }
        return Image(systemName: name)
    }
}

struct LuminareSettingsView: View {
    @ObservedObject var settings: StudioSettings
    @State private var tab = SettingsTab.general

    var body: some View {
        LuminareDividedStack {
            LuminareSidebar {
                LuminareSidebarSection(selection: $tab, items: SettingsTab.allCases)
            }
            .frame(width: 210)
            .padding(.top, 44)

            LuminarePane(tab.title) {
                LuminareForm { content }
                    .luminareFormLayout(.stacked)
                    .id(tab)
            }
            .frame(width: 590)
        }
        .frame(height: 580)
        .luminareTint(overridingWith: Color(red: 0.0, green: 0.478, blue: 1.0))
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .general:    general
        case .canvas:     canvas
        case .wiring:     wiring
        case .simulation: simulation
        case .appearance: appearance
        case .export:     export
        }
    }

    // MARK: - Tabs

    @ViewBuilder private var general: some View {
        LuminareSection("Behavior") {
            LuminareToggle("Confirm before deleting breadboards with parts", isOn: $settings.confirmBreadboardDelete)
            LuminareToggle("Show toast notifications", isOn: $settings.showToasts)
            LuminareToggle("Zoom to fit when loading a template", isOn: $settings.zoomToFitOnLoad)
        }
        LuminareSection {
            LuminareButton("All settings", "Reset to Defaults…", role: .destructive, action: confirmReset)
        }
    }

    @ViewBuilder private var canvas: some View {
        LuminareSection("Grid") {
            menu("Grid style", $settings.gridStyle, CanvasGridStyle.allCases.map { $0 }, \.displayName)
            menu("Major grid interval", $settings.majorGridInterval, [4, 5, 8, 10]) { "\($0)" }
            LuminareToggle("Snap to grid", isOn: $settings.snapToGrid)
            LuminareToggle("Allow free-form placement", isOn: $settings.allowFreeFormPlacement)
            LuminareToggle("Show mini-map", isOn: $settings.showMiniMap)
            LuminareToggle("Full-canvas alignment crosshairs", isOn: $settings.showFullCrosshair)
        }
        LuminareSection("Labels & Hover") {
            LuminareToggle("Pin labels", isOn: $settings.showPinLabels)
            LuminareToggle("Reference designators", isOn: $settings.showReferenceDesignators)
            LuminareToggle("Component values", isOn: $settings.showComponentValues)
            LuminareToggle("Floating hover tooltips", isOn: $settings.showHoverTooltips)
            LuminareToggle("Highlight connected net on hover", isOn: $settings.highlightConnectedNet)
        }
        LuminareSection("Zoom") {
            slider("Zoom sensitivity", $settings.zoomSensitivity, 0.5...2.0, step: 0.1, suffix: "×")
            LuminareToggle("Invert scroll-wheel zoom", isOn: $settings.invertScrollZoom)
        }
    }

    @ViewBuilder private var wiring: some View {
        LuminareSection("Behavior") {
            LuminareToggle("Auto-wire from nodes in Select mode", isOn: $settings.autoWireOnNodeClick)
        }
        LuminareSection("New Wires") {
            menu("Routing style", $settings.wireRoutingStyle, WireRoutingStyle.allCases.map { $0 }, \.rawValue)
            menu("Wire color", $settings.wireColor, WireColor.allCases.map { $0 }, \.rawValue)
            slider("Stroke thickness", $settings.wireThickness, 1.5...4.5, step: 0.1, suffix: " pt")
        }
    }

    @ViewBuilder private var simulation: some View {
        LuminareSection("Playback") {
            slider("Default simulation speed", $settings.defaultSimulationSpeed, 0.25...2.0, step: 0.25, suffix: "×")
        }
        LuminareSection("Simulate Mode Overlays") {
            LuminareToggle("Animated current flow", isOn: $settings.showCurrentFlow)
            slider("Current flow speed", $settings.currentFlowSpeed, 0.5...2.5, step: 0.1, suffix: "×")
            LuminareToggle("Voltage heat-map", isOn: $settings.showVoltageColors)
        }
    }

    @ViewBuilder private var appearance: some View {
        LuminareSection("Visual Theme") {
            LuminarePicker(
                elements: Array(CanvasThemePreset.allCases),
                selection: $settings.themePreset,
                columns: 3
            ) { preset in
                themeTile(preset)
            }
            .luminareContentSize(hasFixedHeight: false)
        }
        LuminareSection("Interface") {
            LuminareCompose {
                LuminareCompactPicker(selection: $settings.theme) {
                    ForEach(Array(ThemeChoice.allCases), id: \.self) { choice in
                        Text(choice == .system ? "System" : choice == .dark ? "Dark" : "Light")
                            .tag(choice)
                    }
                }
                .luminareCompactPickerStyle(.segmented)
            } label: {
                Text("Appearance")
            }
        }
        LuminareSection("Circuit") {
            menu("Default breadboard finish", $settings.breadboardFinish, StudioSettings.finishes) { $0 }
            menu("Component rendering", $settings.renderStyle, ComponentRenderStyle.allCases.map { $0 }, \.displayName)
        }
    }

    @ViewBuilder private var export: some View {
        LuminareSection("Images") {
            menu("Default PNG scale", $settings.exportScale, [1, 2, 3, 4]) { "\($0)×" }
            LuminareToggle("Include grid", isOn: $settings.exportIncludesGrid)
            LuminareToggle("Include simulation overlays", isOn: $settings.exportIncludesSimulation)
        }
        LuminareSection("Bill of Materials") {
            menu("Default BOM format", $settings.bomFormat, Array(BOMFormat.allCases), \.title)
        }
    }

    // MARK: - Controls

    private func themeTile(_ preset: CanvasThemePreset) -> some View {
        let colors = CanvasTheme.previewColors(for: preset)
        return VStack(spacing: 6) {
            Circle()
                .fill(Color(nsColor: colors.background))
                .stroke(Color(nsColor: colors.accent), lineWidth: 3)
                .frame(width: 28, height: 28)
            Text(preset.displayName)
                .font(.caption)
                .lineLimit(1)
        }
        .padding(.vertical, 10)
    }

    private func menu<Value: Hashable>(
        _ title: String,
        _ selection: Binding<Value>,
        _ values: [Value],
        _ name: @escaping (Value) -> String
    ) -> some View {
        LuminarePickerMenu(title, selection: selection, items: values) { Text(name($0)) }
    }

    private func slider(
        _ title: String,
        _ value: Binding<Double>,
        _ range: ClosedRange<Double>,
        step: Double,
        suffix: String
    ) -> some View {
        // Rounding here keeps the track free of tick marks.
        let rounded = Binding(
            get: { value.wrappedValue },
            set: { value.wrappedValue = ($0 / step).rounded() * step }
        )
        return LuminareSlider(
            title,
            value: rounded,
            in: range,
            format: .number.precision(.fractionLength(0...2)),
            suffix: Text(suffix)
        )
    }

    private func confirmReset() {
        guard let window = NSApp.keyWindow else { return }
        let alert = NSAlert()
        alert.messageText = "Reset all settings to their defaults?"
        alert.addButton(withTitle: "Reset All Settings").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [settings] response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { settings.resetToDefaults() }
            }
        }
    }
}
