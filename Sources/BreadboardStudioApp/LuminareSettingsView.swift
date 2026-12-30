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
                    .luminareFormLayout(.form)
                    .id(tab)
            }
            .frame(width: 590)
        }
        .frame(height: 580)
        .luminareTint(overridingWith: Color(nsColor: StudioTheme.accent))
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
            Button("Reset to Defaults…", action: confirmReset)
                .frame(height: 34)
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
                elements: CanvasThemePreset.allCases.map { $0 },
                selection: $settings.themePreset,
                columns: 3
            ) { preset in
                ThemePreviewTile(preset: preset)
            }
        }
        LuminareSection("Interface") {
            LuminareCompose {
                LuminareCompactPicker(selection: $settings.theme) {
                    ForEach(Array(ThemeChoice.allCases)) { choice in
                        Text(choice == .system ? "System" : choice == .dark ? "Dark" : "Light")
                            .tag(choice)
                    }
                }
                .luminareCompactPickerStyle(.segmented)
                .frame(width: 220)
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

/// A miniature canvas drawn in a theme's own colors.
private struct ThemePreviewTile: View {
    let preset: CanvasThemePreset

    var body: some View {
        let colors = CanvasTheme.previewColors(for: preset)
        VStack(spacing: 5) {
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: colors.background)))

                var grid = Path()
                for x in stride(from: 10.0, to: size.width, by: 12) {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in stride(from: 10.0, to: size.height, by: 12) {
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(Color(nsColor: colors.grid)), lineWidth: 0.5)

                let start = CGPoint(x: 16, y: size.height - 16)
                let end = CGPoint(x: size.width - 16, y: 24)
                var wire = Path()
                wire.move(to: start)
                wire.addLine(to: CGPoint(x: size.width / 2, y: start.y))
                wire.addLine(to: CGPoint(x: size.width / 2, y: end.y))
                wire.addLine(to: end)
                context.stroke(wire, with: .color(Color(nsColor: colors.wire)),
                               style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                for point in [start, end] {
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)),
                                 with: .color(Color(nsColor: colors.label)))
                }
                context.fill(Path(roundedRect: CGRect(x: 9, y: 9, width: 30, height: 6), cornerRadius: 3),
                             with: .color(Color(nsColor: colors.accent)))
            }
            .frame(height: 68)
            .clipShape(.rect(cornerRadius: 7))

            Text(preset.displayName)
                .font(.system(size: 11))
                .lineLimit(1)
        }
        .padding(6)
        .accessibilityElement()
        .accessibilityLabel("\(preset.displayName) theme")
    }
}
