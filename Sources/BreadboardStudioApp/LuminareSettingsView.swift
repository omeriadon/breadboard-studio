import AppKit
import CircuitCanvas
import CircuitCore
import Haze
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

    var symbolName: String {
        switch self {
        case .general:    "gearshape"
        case .canvas:     "grid"
        case .wiring:     "point.topleft.down.curvedto.point.bottomright.up"
        case .simulation: "waveform.path.ecg"
        case .appearance: "paintpalette"
        case .export:     "square.and.arrow.up"
        }
    }

    var icon: some View { SettingsTabIcon(symbol: symbolName) }
}

/// A gray symbol in a subtle rounded square, shared by the sidebar and the pane header.
private struct SettingsTabIcon: View {
    let symbol: String
    var side: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.52, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .frame(width: side, height: side)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: side * 0.28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 1)
            }
            .accessibilityHidden(true)
    }
}

struct LuminareSettingsView: View {
    @ObservedObject var settings: StudioSettings
    @State private var tab = SettingsTab.general
    @Environment(\.colorScheme) private var colorScheme

    private static let headerHeight: CGFloat = 60

    var body: some View {
        LuminareDividedStack {
            LuminareSidebar {
                LuminareSidebarSection(selection: $tab, items: SettingsTab.allCases)
            }
            .frame(width: 210)
            .padding(.top, 44)

            pane
                .frame(width: 590)
        }
        .frame(height: 580)
        .luminareTint(overridingWith: SettingsPalette.accent)
    }

    /// Stands in for `LuminarePane`, whose header blur radius is fixed, to get a subtler blur.
    private var pane: some View {
        ZStack(alignment: .top) {
            LuminareForm { content }
                .luminareFormLayout(.stacked)
                .id(tab)
                .safeAreaPadding(.top, Self.headerHeight - 10)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.25),
                                .init(color: .black, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: Self.headerHeight + 4)

                        Color.black
                    }
                }

            HStack(spacing: 10) {
                SettingsTabIcon(symbol: tab.symbolName, side: 30)
                Text(tab.title)
                    .font(.system(size: 22, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.leading, 20)
            .frame(maxWidth: .infinity, minHeight: Self.headerHeight, maxHeight: Self.headerHeight, alignment: .leading)
            .background {
                HazeEffect(
                    maskProvider: LinearGradientMaskProvider(
                        startPoint: .top, endPoint: .bottom, startOpacity: 1, endOpacity: 0
                    ),
                    maxBlurRadius: 2
                )
                .allowsHitTesting(false)
            }
        }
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
            toggle("Confirm before deleting breadboards with parts", $settings.confirmBreadboardDelete,
                   hint: "Asks first when you delete a breadboard that still has components on it.")
            toggle("Show toast notifications", $settings.showToasts,
                   hint: "Brief pop-up messages that confirm actions such as saving or exporting.")
            toggle("Zoom to fit when loading a template", $settings.zoomToFitOnLoad,
                   hint: "Resizes the view so the whole template or lab circuit is visible.")
        }
        LuminareSection {
            LuminareButton("All settings", "Reset to Defaults…", role: .destructive, action: confirmReset)
        }
    }

    @ViewBuilder private var canvas: some View {
        visualSection("Grid Style", hint: "The background pattern drawn behind your circuit.") {
            VisualPicker(
                values: Array(CanvasGridStyle.allCases),
                selection: $settings.gridStyle,
                columns: 4,
                title: \.displayName
            ) { style in
                GridThumbnail(style: style, theme: canvasTheme(settings.themePreset))
            }
        }
        LuminareSection("Grid & Placement") {
            menu("Major grid interval", $settings.majorGridInterval, [4, 5, 8, 10],
                 hint: "Every this-many grid steps is drawn stronger, to help you count distances.") { "\($0)" }
            toggle("Snap to grid", $settings.snapToGrid,
                   hint: "Moved parts jump to the nearest grid point so pins line up.")
            toggle("Allow free-form placement", $settings.allowFreeFormPlacement,
                   hint: "Lets parts sit anywhere on the canvas. When off, parts must go on a breadboard if there is one.")
            toggle("Show mini-map", $settings.showMiniMap,
                   hint: "A small overview of the whole circuit in the corner of the canvas.")
            toggle("Full-canvas alignment crosshairs", $settings.showFullCrosshair,
                   hint: "Lines through the pointer across the whole canvas, for lining parts up.")
        }
        LuminareSection("Labels & Hover") {
            toggle("Pin labels", $settings.showPinLabels,
                   hint: "Names each component leg, such as anode, cathode or a pin number.")
            toggle("Reference designators", $settings.showReferenceDesignators,
                   hint: "Short IDs that tell parts apart, such as R1, C2 or D3.")
            toggle("Component values", $settings.showComponentValues,
                   hint: "Shows ratings beside parts, such as 220 Ω or 100 µF.")
            toggle("Floating hover tooltips", $settings.showHoverTooltips,
                   hint: "A small card with details when the pointer rests on something.")
            toggle("Highlight connected net on hover", $settings.highlightConnectedNet,
                   hint: "Lights up everything electrically connected to the point under the pointer.")
        }
        LuminareSection("Zoom") {
            slider("Zoom sensitivity", $settings.zoomSensitivity, 0.5...2.0, step: 0.1, suffix: "×",
                   hint: "How far each scroll or pinch zooms. Higher is faster.")
            toggle("Invert scroll-wheel zoom", $settings.invertScrollZoom,
                   hint: "Reverses which scroll direction zooms in.")
        }
    }

    @ViewBuilder private var wiring: some View {
        LuminareSection("Behavior") {
            toggle("Auto-wire from nodes in Select mode", $settings.autoWireOnNodeClick,
                   hint: "Clicking a pin or breadboard hole starts a wire without switching to the Wire tool.")
        }
        visualSection("Routing Style", hint: "The path a new wire takes between its two ends.") {
            VisualPicker(
                values: Array(WireRoutingStyle.allCases),
                selection: $settings.wireRoutingStyle,
                columns: 3,
                title: \.rawValue
            ) { style in
                WireThumbnail(
                    style: style,
                    theme: canvasTheme(settings.themePreset),
                    color: settings.wireColor,
                    thickness: settings.wireThickness
                )
            }
        }
        LuminareSection("New Wires") {
            menu("Wire color", $settings.wireColor, Array(WireColor.allCases),
                 hint: "Color given to wires you draw from now on.", \.rawValue)
            slider("Stroke thickness", $settings.wireThickness, 1.5...4.5, step: 0.1, suffix: " pt",
                   hint: "How thick wires are drawn on the canvas.")
        }
    }

    @ViewBuilder private var simulation: some View {
        LuminareSection("Playback") {
            slider("Default simulation speed", $settings.defaultSimulationSpeed, 0.25...2.0, step: 0.25, suffix: "×",
                   hint: "How fast simulated time runs. 1× is normal speed.")
        }
        LuminareSection("Simulate Mode Overlays") {
            toggle("Animated current flow", $settings.showCurrentFlow,
                   hint: "Moving dots on wires show which way current flows while simulating.")
            slider("Current flow speed", $settings.currentFlowSpeed, 0.5...2.5, step: 0.1, suffix: "×",
                   hint: "How fast the dots move. This is visual only and does not change the simulation.")
            toggle("Voltage heat-map", $settings.showVoltageColors,
                   hint: "Tints wires and holes by their voltage while simulating.")
        }
    }

    @ViewBuilder private var appearance: some View {
        visualSection(
            "Canvas Theme",
            hint: "Colors of the circuit canvas. Some themes are only dark or only light, and override Interface Appearance."
        ) {
            VisualPicker(
                values: Array(CanvasThemePreset.allCases),
                selection: $settings.themePreset,
                columns: 3,
                title: \.displayName
            ) { preset in
                ThemeThumbnail(theme: canvasTheme(preset))
            }
        }
        visualSection(
            "Interface Appearance",
            hint: "Light or dark windows and controls. System follows your Mac's setting."
        ) {
            VisualPicker(
                values: [ThemeChoice.system, .light, .dark],
                selection: $settings.theme,
                columns: 3,
                title: { $0 == .system ? "System" : $0 == .dark ? "Dark" : "Light" }
            ) { choice in
                InterfaceThumbnail(choice: choice)
            }
        }
        visualSection(
            "Breadboard Finish",
            hint: "Recolors the boards on the canvas right away and applies to new ones. Change a single board in the Inspector. Schematic rendering ignores the finish."
        ) {
            VisualPicker(
                values: StudioSettings.finishes,
                selection: $settings.breadboardFinish,
                columns: 3,
                title: { $0 }
            ) { finish in
                FinishThumbnail(finish: finish)
            }
        }
        visualSection(
            "Component Rendering",
            hint: "Physical draws parts as they look in real life. Schematic draws circuit-diagram symbols."
        ) {
            VisualPicker(
                values: Array(ComponentRenderStyle.allCases),
                selection: $settings.renderStyle,
                columns: 2,
                title: \.displayName
            ) { style in
                RenderStyleThumbnail(style: style, theme: canvasTheme(settings.themePreset))
            }
        }
    }

    @ViewBuilder private var export: some View {
        LuminareSection("Images") {
            menu("Default PNG scale", $settings.exportScale, [1, 2, 3, 4],
                 hint: "Resolution multiplier. 2× is sharp on Retina displays; larger makes bigger files.") { "\($0)×" }
            toggle("Include grid", $settings.exportIncludesGrid,
                   hint: "Draws the background grid in exported images, if the canvas is showing it.")
            toggle("Include simulation overlays", $settings.exportIncludesSimulation,
                   hint: "Keeps live results, such as lit LEDs and voltage colors, in exported images.")
        }
        LuminareSection("Bill of Materials") {
            menu("Default BOM format", $settings.bomFormat, Array(BOMFormat.allCases),
                 hint: "File type for the parts list: Markdown for documents, CSV for spreadsheets.", \.title)
        }
    }

    // MARK: - Controls

    private func canvasTheme(_ preset: CanvasThemePreset) -> CanvasTheme {
        CanvasTheme.current(
            for: NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua),
            accentHex: preset.accentHex,
            themePreset: preset
        )
    }

    private func info(_ hint: String) -> some View {
        LuminareToolTip(systemImage: "info.circle", text: hint)
            .accessibilityLabel(hint)
    }

    private func label(_ title: String, _ hint: String) -> some View {
        HStack(spacing: 5) {
            Text(title)
            info(hint)
        }
    }

    private func visualSection(
        _ title: String,
        hint: String,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        LuminareSection {
            content()
                .padding(8)
        } header: {
            label(title, hint)
        }
    }

    private func toggle(_ title: String, _ isOn: Binding<Bool>, hint: String) -> some View {
        LuminareToggle(isOn: isOn) { label(title, hint) }
    }

    private func menu<Value: Hashable>(
        _ title: String,
        _ selection: Binding<Value>,
        _ values: [Value],
        hint: String,
        _ name: @escaping (Value) -> String
    ) -> some View {
        LuminarePickerMenu(selection: selection, items: values) {
            Text(name($0))
        } label: {
            label(title, hint)
        }
    }

    private func slider(
        _ title: String,
        _ value: Binding<Double>,
        _ range: ClosedRange<Double>,
        step: Double,
        suffix: String,
        hint: String
    ) -> some View {
        // Rounding here keeps the track free of tick marks.
        let rounded = Binding(
            get: { value.wrappedValue },
            set: { value.wrappedValue = ($0 / step).rounded() * step }
        )
        return LuminareSlider(
            value: rounded,
            in: range,
            format: .number.precision(.fractionLength(0...2)),
            suffix: Text(suffix)
        ) {
            label(title, hint)
        }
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
