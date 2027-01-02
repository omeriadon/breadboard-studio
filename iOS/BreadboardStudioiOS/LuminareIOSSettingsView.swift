import CircuitCanvas
import CircuitCore
import CircuitSync
import SwiftUI

private enum SettingsCategory: String, CaseIterable, Identifiable {
    case general = "General"
    case appearance = "Appearance"
    case canvas = "Canvas & Grid"
    case wiring = "Wiring"
    case simulation = "Simulation"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .canvas: "grid"
        case .wiring: "point.topleft.down.curvedto.point.bottomright.up"
        case .simulation: "waveform.path.ecg"
        }
    }
}

/// The iPhone and iPad counterpart of the Mac's Luminare settings window: a sidebar of categories
/// beside cards of controls, or a drill-down list when narrow.
struct LuminareIOSSettingsView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: StudioSettings
    @ObservedObject private var syncedStore: SyncedSettingsStore
    private let isTwoColumn: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage(JoinPreferences.allowsRequestsKey) private var allowsNearbyRequests = true
    @AppStorage(WorkspaceEditingPolicy.monitorOnlyKey) private var monitorOnly = false
    @AppStorage(CloudSyncPreference.key) private var syncAnywhere = true
    @AppStorage(DeviceIdentity.customNameKey) private var deviceName = ""
    /// `nil` shows the list on a narrow screen.
    @State private var selection: SettingsCategory?
    @State private var detailWidth: CGFloat = 0
    @State private var confirmsReset = false

    init(model: EditorModel, settings: StudioSettings, isWide: Bool) {
        self.model = model
        self.settings = settings
        self.syncedStore = settings.syncedStore
        self.isTwoColumn = isWide
    }

    var body: some View {
        Group {
            if isTwoColumn {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        header("Settings", leading: nil, showsClose: false)
                        categoryList
                    }
                    .frame(width: 230)
                    Divider()
                    VStack(spacing: 0) {
                        header(current.rawValue, leading: nil, showsClose: true)
                        detail(current)
                    }
                }
            } else if let selection {
                VStack(spacing: 0) {
                    header(selection.rawValue, leading: { self.selection = nil }, showsClose: true)
                    detail(selection)
                }
            } else {
                VStack(spacing: 0) {
                    header("Settings", leading: nil, showsClose: true)
                    categoryList
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .tint(SettingsPalette.accent)
        .preferredColorScheme(preferredScheme)
        .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Reset All Settings", role: .destructive, action: reset)
        }
    }

    private var current: SettingsCategory { selection ?? .general }

    private func header(_ title: String, leading: (() -> Void)?, showsClose: Bool) -> some View {
        HStack(spacing: 4) {
            if let leading {
                Button("Back", systemImage: "chevron.backward", action: leading)
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .frame(width: StudioUI.touch, height: StudioUI.touch)
                    .contentShape(.rect)
            }
            Text(title)
                .font(.title2.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, leading == nil ? 16 : 0)
            Spacer(minLength: 0)
            if showsClose {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .frame(width: StudioUI.touch, height: StudioUI.touch)
                    .contentShape(.rect)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        .frame(minHeight: StudioUI.touch)
        .padding(.horizontal, 8)
        .padding(.top, 24)
        .padding(.bottom, 8)
    }

    private var categoryList: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(SettingsCategory.allCases) { category in
                    let isSelected = isTwoColumn && category == current
                    Button {
                        selection = category
                    } label: {
                        HStack(spacing: 10) {
                            SettingsIcon(symbol: category.symbol)
                            Text(category.rawValue)
                            Spacer(minLength: 0)
                            if !isTwoColumn {
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: StudioUI.touch)
                        .background(isSelected ? Color.primary.opacity(0.1) : .clear, in: .rect(cornerRadius: StudioUI.rowRadius))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10)
        }
    }

    private var preferredScheme: ColorScheme? {
        switch settings.effectiveTheme {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }

    private func detail(_ category: SettingsCategory) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                switch category {
                case .general: general
                case .appearance: appearance
                case .canvas: canvas
                case .wiring: wiring
                case .simulation: simulation
                }
            }
            .frame(maxWidth: 640)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        // A new category starts at the top.
        .id(category)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
    }

    private var isWide: Bool { detailWidth >= 440 }

    // MARK: - General

    @ViewBuilder private var general: some View {
        let isActive = syncedStore.status == .active
        let count = settings.overriddenSettingCount
        SettingsCard("iCloud Sync", symbol: "icloud") {
            HStack(spacing: 10) {
                Image(systemName: isActive ? "icloud.fill" : "icloud.slash")
                    .foregroundStyle(isActive ? SettingsPalette.accent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("iCloud Settings Sync")
                    caption(syncedStore.status.detail)
                }
                Spacer(minLength: 8)
                Text(syncedStore.status.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isActive ? .green : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((isActive ? Color.green : .gray).opacity(0.15), in: .capsule)
            }
            Divider()
            if count > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        "\(count) \(count == 1 ? "setting" : "settings") kept on this device",
                        systemImage: "pin.fill"
                    )
                    caption(SyncedSetting.allCases.filter(settings.isLocallyOverridden).map(\.title).joined(separator: ", "))
                    Button("Resume Sync for All") { settings.resetAllLocalOverrides() }
                        .buttonStyle(.bordered)
                        .frame(minHeight: StudioUI.touch)
                        .contentShape(.rect)
                }
            } else {
                caption("No local overrides. Use the cloud button beside a setting to keep it on this device only.")
            }
        }
        SettingsCard("This Device", symbol: "display") {
            Toggle(isOn: $monitorOnly) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Monitor Only")
                    caption("Watch and simulate without changing the circuit. Switches and knobs still work.")
                }
            }
            .accessibilityLabel("Monitor Only")
        }
        SettingsCard("Live Share", symbol: "dot.radiowaves.left.and.right") {
            Toggle("Live Share", isOn: $settings.liveLANSync)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Device Name")
                    Spacer(minLength: 8)
                    TextField(ThisDevice.model, text: $deviceName)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.done)
                        .frame(maxWidth: 200)
                        .accessibilityLabel("Device Name")
                }
                caption("Shown to nearby devices in Live Share. Leave blank to use \(ThisDevice.model).")
            }
            if SyncTransports.canSyncAnywhere {
                Divider()
                Toggle(isOn: $syncAnywhere) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Share Anywhere")
                        caption("Uses your private iCloud when your devices aren’t nearby.")
                    }
                }
                .disabled(!settings.liveLANSync)
                .accessibilityLabel("Share Anywhere")
            }
            Divider()
            Toggle("Allow Join Requests", isOn: $allowsNearbyRequests)
                .disabled(!settings.liveLANSync)
        }
        SettingsCard("All Settings", symbol: "arrow.counterclockwise") {
            Button("Reset to Defaults…", role: .destructive) { confirmsReset = true }
                .frame(maxWidth: .infinity, minHeight: StudioUI.touch, alignment: .leading)
                .contentShape(.rect)
        }
    }

    // MARK: - Appearance

    @ViewBuilder private var appearance: some View {
        visualCard("Canvas Theme", symbol: "swatchpalette", setting: .themePreset,
                   footnote: "Some themes are only dark or only light, and override Interface Appearance.") {
            VisualPicker(
                values: Array(CanvasThemePreset.allCases),
                selection: $settings.themePreset,
                columns: isWide ? 3 : 2,
                title: \.displayName
            ) { ThemeThumbnail(theme: canvasTheme($0)) }
        }
        visualCard("Interface Appearance", symbol: "circle.lefthalf.filled", setting: .theme) {
            VisualPicker(
                values: [ThemeChoice.light, .dark, .system],
                selection: $settings.theme,
                columns: 3,
                title: { $0 == .system ? "System" : $0 == .dark ? "Dark" : "Light" }
            ) { InterfaceThumbnail(choice: $0) }
        }
        visualCard("Breadboard Finish", symbol: "rectangle.grid.3x2", setting: .breadboardFinish,
                   footnote: "Recolors the boards on this circuit. Schematic rendering ignores the finish.") {
            VisualPicker(
                values: StudioSettings.finishes,
                selection: Binding(get: { settings.breadboardFinish }) { finish in
                    settings.breadboardFinish = finish
                    if model.canEdit { model.applyBreadboardFinish() }
                },
                columns: 3,
                title: { $0 }
            ) { FinishThumbnail(finish: $0) }
        }
        visualCard("Component Rendering", symbol: "cpu", setting: .renderStyle) {
            VisualPicker(
                values: Array(ComponentRenderStyle.allCases),
                selection: $settings.renderStyle,
                columns: 2,
                title: \.displayName
            ) { RenderStyleThumbnail(style: $0, theme: canvasTheme(settings.themePreset)) }
        }
    }

    // MARK: - Canvas & Grid

    @ViewBuilder private var canvas: some View {
        visualCard("Grid Style", symbol: "grid", setting: .gridStyle) {
            VisualPicker(
                values: Array(CanvasGridStyle.allCases),
                selection: $settings.gridStyle,
                columns: 4,
                title: { style in
                    switch style {
                    case .dots: "Dots"
                    case .blueprintLines: "Lines"
                    case .crosshairs: "Crosses"
                    case .hidden: "None"
                    }
                }
            ) { GridThumbnail(style: $0, theme: canvasTheme(settings.themePreset)) }
        }
        visualCard("Crosshair Style", symbol: "scope", setting: .crosshairStyle,
                   footnote: "Pointer guides on the Mac canvas.") {
            VisualPicker(
                values: Array(CanvasCrosshairMode.allCases),
                selection: crosshairMode,
                columns: 3,
                title: { $0.rawValue.capitalized }
            ) { CrosshairThumbnail(mode: $0, theme: canvasTheme(settings.themePreset)) }
        }
        SettingsCard("Grid", symbol: "squareshape.split.3x3") {
            settingHeader("Major Grid Interval", .majorGridInterval)
            GlassSegmented(
                label: "Major Grid Interval",
                segments: choices([4, 5, 8, 10], including: settings.majorGridInterval)
                    .map { .init(value: $0, title: "\($0)") },
                selection: $settings.majorGridInterval
            )
            Divider()
            VStack(spacing: 4) {
                settingHeader("Grid Opacity", .gridOpacity, value: "\(Int((settings.gridOpacity * 100).rounded()))%")
                Slider(value: $settings.gridOpacity, in: 0...1, step: 0.01) { Text("Grid Opacity") }
            }
        }
        SettingsCard("Labels", symbol: "tag") {
            LabelsPreview(
                theme: canvasTheme(settings.themePreset),
                wireColor: settings.wireColor,
                showPinLabels: settings.showPinLabels,
                showDesignators: settings.showReferenceDesignators,
                showValues: settings.showComponentValues
            )
            toggle("Show Pin Labels", $settings.showPinLabels, .showPinLabels)
            Divider()
            toggle("Show Designators", $settings.showReferenceDesignators, .showDesignators)
            Divider()
            toggle("Show Values", $settings.showComponentValues, .showValues)
        }
        SettingsCard("Scale", symbol: "ruler") {
            if model.canEdit {
                segmented("This Circuit's Units", Array(LengthUnit.allCases), documentUnit, title: \.symbol)
                spacingField("This Circuit's Grid Square", documentSpacing)
                Divider()
            }
            segmented("New Circuit Units", Array(LengthUnit.allCases), $settings.defaultLengthUnit,
                      .defaultLengthUnit, title: \.symbol)
            spacingField("New Circuit Grid Square", $settings.defaultGridSpacing, .defaultGridSpacing)
        }
        SettingsCard("Mac Canvas", symbol: "laptopcomputer") {
            toggle("Show Mini-Map", $settings.showMiniMap, .showMiniMap)
            Divider()
            toggle("Free-Form Placement", $settings.allowFreeFormPlacement, .allowFreeForm)
            caption("This app has no mini-map and always places parts freely. These apply to the Mac app.")
        }
    }

    // MARK: - Wiring

    @ViewBuilder private var wiring: some View {
        visualCard("Wire Routing Style", symbol: "point.topleft.down.curvedto.point.bottomright.up",
                   setting: .routingStyle, footnote: "Applies to wires you draw from now on.") {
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
        SettingsCard("Path Finding", symbol: "point.topleft.down.curvedto.point.bottomright.up") {
            RoutingModePreview(mode: settings.wireRoutingMode, look: wiringLook)
            segmented("Path Finding", Array(WireRoutingMode.allCases), $settings.wireRoutingMode,
                      .routingMode, title: \.title)
        }
        SettingsCard("How Wires Are Drawn", symbol: "scribble") {
            CrossingStylePreview(look: wiringLook)
            segmented("Where Wires Cross", Array(WireCrossingStyle.allCases), $settings.wireCrossingStyle,
                      .crossingStyle, title: \.title)
            Divider()
            CornerStylePreview(look: wiringLook)
            segmented("Corners", Array(WireCornerStyle.allCases), $settings.wireCornerStyle,
                      .cornerStyle, title: \.title)
            Divider()
            JunctionDotPreview(look: wiringLook)
            segmented("Join Dots", Array(JunctionDotSize.allCases), $settings.junctionDotSize,
                      .junctionDots, title: \.title)
        }
        SettingsCard("New Wires", symbol: "pencil.line") {
            settingHeader("Wire Color", .wireColor, value: settings.wireColor.rawValue)
            wireColorSwatches
            Divider()
            slider("Wire Thickness", $settings.wireThickness, 1.5...4.5, step: 0.1, suffix: " pt", .wireThickness)
        }
    }

    private var wireColorSwatches: some View {
        let theme = canvasTheme(settings.themePreset)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 4)], spacing: 4) {
            ForEach(WireColor.allCases) { color in
                let isSelected = color == settings.wireColor
                Button {
                    settings.wireColor = color
                } label: {
                    Circle()
                        .fill(Color(cgColor: theme.color(for: color)))
                        .overlay { Circle().strokeBorder(.primary.opacity(0.2), lineWidth: 1) }
                        .padding(5)
                        .overlay { Circle().strokeBorder(isSelected ? SettingsPalette.accent : .clear, lineWidth: 2.5) }
                        .frame(width: StudioUI.touch, height: StudioUI.touch)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(color.rawValue)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    // MARK: - Simulation

    @ViewBuilder private var simulation: some View {
        SettingsCard("Playback", symbol: "play.circle") {
            settingHeader("Simulation Speed", .simulationSpeed)
            GlassSegmented(
                label: "Simulation Speed",
                segments: choices([0.1, 0.25, 0.5, 1, 2, 5, 10], including: settings.defaultSimulationSpeed)
                    .map { .init(value: $0, title: "\($0.formatted())×") },
                selection: Binding(get: { settings.defaultSimulationSpeed }) { speed in
                    settings.defaultSimulationSpeed = speed
                    model.simulationSpeed = speed
                }
            )
            // Matches `EditorModel.stepDuration`: 60 steps a second, each scaled by the speed.
            caption("Time step: \((max(0.05, min(10, settings.defaultSimulationSpeed)) / 60 * 1000).formatted(.number.precision(.fractionLength(0...1)))) ms of circuit time, 60 times a second.")
        }
        SettingsCard("Current", symbol: "arrow.forward.circle") {
            CurrentSpeedPreview(
                speed: settings.currentFlowSpeed,
                direction: settings.currentDirection,
                showsDots: settings.showCurrentFlow,
                look: wiringLook
            )
            segmented("Dots Travel", Array(CurrentDirection.allCases), $settings.currentDirection,
                      .currentDirection, title: { $0 == .electron ? "Electrons" : "Conventional" })
        }
        SettingsCard("Overlays", symbol: "bolt") {
            toggle("Show Voltage Heat-Map", $settings.showVoltageColors, .showVoltageColors)
            Divider()
            toggle("Show Current Flow Animation", $settings.showCurrentFlow, .showCurrentFlow)
            Divider()
            slider("Current Flow Speed", $settings.currentFlowSpeed, 0.5...2.5, step: 0.1, suffix: "×", .currentFlowSpeed)
                .disabled(!settings.showCurrentFlow)
        }
    }

    // MARK: - Controls

    private var wiringLook: WiringPreviewLook {
        WiringPreviewLook(
            theme: canvasTheme(settings.themePreset),
            appearance: settings.wireAppearance,
            wireWidth: settings.wireThickness,
            wireColor: settings.wireColor,
            cornerRadius: 12
        )
    }

    private func segmented<Value: Hashable>(
        _ title: String,
        _ values: [Value],
        _ selection: Binding<Value>,
        _ setting: SyncedSetting? = nil,
        title name: @escaping (Value) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let setting {
                settingHeader(title, setting)
            } else {
                Text(title)
            }
            GlassSegmented(
                label: title,
                segments: values.map { .init(value: $0, title: name($0)) },
                selection: selection
            )
        }
    }

    private func spacingField(_ title: String, _ value: Binding<Double>, _ setting: SyncedSetting? = nil) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 0)
            if let setting {
                badge(title, setting)
            }
            TextField(title, value: value, format: .number.precision(.fractionLength(0...3)))
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
            Text("mm")
                .foregroundStyle(.secondary)
        }
    }

    private var documentUnit: Binding<LengthUnit> {
        Binding(get: { model.document.resolvedUnits.unit }) { unit in
            var updated = model.document
            var units = updated.resolvedUnits
            units.unit = unit
            updated.resolvedUnits = units
            model.apply(updated)
        }
    }

    private var documentSpacing: Binding<Double> {
        Binding(get: { model.document.resolvedUnits.millimetresPerSquare }) { millimetres in
            var updated = model.document
            var units = updated.resolvedUnits
            units.millimetresPerSquare = DocumentUnits.sanitised(millimetres)
            updated.resolvedUnits = units
            model.apply(updated)
        }
    }

    private func visualCard(
        _ title: String,
        symbol: String,
        setting: SyncedSetting,
        footnote: String? = nil,
        @ViewBuilder content: () -> some View
    ) -> some View {
        SettingsCard(title, symbol: symbol) {
            content()
            if let footnote { caption(footnote) }
        } accessory: {
            badge(title, setting)
        }
    }

    private func toggle(_ title: String, _ isOn: Binding<Bool>, _ setting: SyncedSetting) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            badge(title, setting)
            Toggle(title, isOn: isOn)
                .labelsHidden()
        }
    }

    private func settingHeader(_ title: String, _ setting: SyncedSetting, value: String? = nil) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 0)
            if let value {
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            badge(title, setting)
        }
    }

    private func slider(
        _ title: String,
        _ value: Binding<Double>,
        _ range: ClosedRange<Double>,
        step: Double,
        suffix: String,
        _ setting: SyncedSetting
    ) -> some View {
        // Rounding here keeps the track free of tick marks.
        let rounded = Binding(
            get: { value.wrappedValue },
            set: { value.wrappedValue = ($0 / step).rounded() * step }
        )
        return VStack(spacing: 4) {
            settingHeader(title, setting, value: value.wrappedValue.formatted(.number.precision(.fractionLength(1))) + suffix)
            Slider(value: rounded, in: range) { Text(title) }
        }
    }

    private func badge(_ title: String, _ setting: SyncedSetting) -> some View {
        SyncOverrideMenu(
            title: title,
            isOverridden: settings.isLocallyOverridden(setting),
            isCloudAvailable: syncedStore.status == .active
        ) {
            settings.setLocalOverride($0, for: setting)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The fixed choices, plus a value synced from elsewhere that isn't one of them.
    private func choices<Value: Comparable>(_ values: [Value], including current: Value) -> [Value] {
        values.contains(current) ? values : (values + [current]).sorted()
    }

    /// The setting only knows about `.full`, so `.centered` is stored beside it. The stored mode
    /// is written first, so it is in place when the setting publishes the change.
    private var crosshairMode: Binding<CanvasCrosshairMode> {
        Binding(
            get: {
                if settings.showFullCrosshair { return .full }
                let stored = syncedStore.string(forKey: SyncedSettingsStore.crosshairModeKey)
                return stored == CanvasCrosshairMode.centered.rawValue ? .centered : .off
            },
            set: { mode in
                syncedStore.set(mode.rawValue, forKey: SyncedSettingsStore.crosshairModeKey)
                settings.showFullCrosshair = mode == .full
            }
        )
    }

    private func canvasTheme(_ preset: CanvasThemePreset) -> CanvasTheme {
        CanvasTheme(
            isDark: preset.forcesDarkAppearance ?? (colorScheme == .dark),
            accentHex: preset.accentHex,
            themePreset: preset
        )
    }

    private func reset() {
        let finish = settings.breadboardFinish
        settings.resetToDefaults()
        if model.canEdit, settings.breadboardFinish != finish { model.applyBreadboardFinish() }
    }
}

/// A grey symbol in a subtle rounded square, as in the Mac's settings.
private struct SettingsIcon: View {
    let symbol: String
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: side * 0.5, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: side, height: side)
            .background(Color.primary.opacity(0.06), in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

// MARK: - Card

/// A titled group of controls on a softly filled, hairline-bordered rounded rectangle.
private struct SettingsCard<Content: View, Accessory: View>: View {
    private let title: String
    private let symbol: String
    private let content: Content
    private let accessory: Accessory

    init(
        _ title: String,
        symbol: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) {
        self.title = title
        self.symbol = symbol
        self.content = content()
        self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SettingsIcon(symbol: symbol)
                Text(title)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                accessory
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(minHeight: 28)
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 10) { content }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: StudioUI.panelRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: StudioUI.panelRadius, style: .continuous)
                        .strokeBorder(Color(.separator), lineWidth: 1.5)
                }
        }
    }
}

// MARK: - Sync Override

/// A faint cloud beside a synced setting; a blue pin once it's overridden on this device.
private struct SyncOverrideMenu: View {
    let title: String
    let isOverridden: Bool
    let isCloudAvailable: Bool
    let setOverridden: (Bool) -> Void

    private var status: String {
        if isOverridden { return "Kept on this device" }
        return isCloudAvailable ? "Synced via iCloud" : "iCloud unavailable in this build"
    }

    var body: some View {
        Menu {
            Picker(status, selection: Binding(get: { isOverridden }, set: { setOverridden($0) })) {
                Label("Sync with iCloud", systemImage: "icloud").tag(false)
                Label("Keep on This Device", systemImage: "pin").tag(true)
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: isOverridden ? "pin.fill" : "icloud")
                .font(.footnote)
                .foregroundStyle(isOverridden ? SettingsPalette.accent : .secondary)
                // A fixed frame keeps the row still when the symbol changes.
                .frame(width: StudioUI.touch, height: StudioUI.touch)
                .contentShape(.rect)
        }
        .accessibilityLabel("iCloud sync for \(title)")
        .accessibilityValue(status)
    }
}

// MARK: - Labels Preview

/// Live flat schematic preview showing pin labels, designator, and value toggles.
private struct LabelsPreview: View {
    let theme: CanvasTheme
    let wireColor: WireColor
    let showPinLabels: Bool
    let showDesignators: Bool
    let showValues: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: StudioUI.rowRadius, style: .continuous)
        let ink = Color(cgColor: theme.textPrimary)
        let secondaryInk = Color(cgColor: theme.textSecondary)
        let wire = Color(cgColor: theme.color(for: wireColor))
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.16)

        ZStack {
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(cgColor: theme.canvasBackground)))

                let spacing: CGFloat = 16
                var grid = Path()
                var x = spacing
                while x < size.width {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height))
                    x += spacing
                }
                var y = spacing
                while y < size.height {
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                    y += spacing
                }
                context.stroke(grid, with: .color(Color(cgColor: theme.gridMinorLine)), lineWidth: 0.6)

                let midX = size.width / 2
                let midY = size.height / 2
                let pinOffset: CGFloat = 56
                let bodyHalf: CGFloat = 28
                let outerHalf = min(size.width * 0.42, 110)

                // Connecting wires outside the pin terminals.
                var wires = Path()
                wires.move(to: CGPoint(x: midX - outerHalf, y: midY))
                wires.addLine(to: CGPoint(x: midX - pinOffset, y: midY))
                wires.move(to: CGPoint(x: midX + pinOffset, y: midY))
                wires.addLine(to: CGPoint(x: midX + outerHalf, y: midY))
                context.stroke(wires, with: .color(wire), style: StrokeStyle(lineWidth: 2, lineCap: .round))

                // Component leads and IEEE resistor zigzag symbol.
                var symbol = Path()
                symbol.move(to: CGPoint(x: midX - pinOffset, y: midY))
                symbol.addLine(to: CGPoint(x: midX - bodyHalf, y: midY))
                let peaks = 6
                let step = (bodyHalf * 2) / CGFloat(peaks)
                for index in 0..<peaks {
                    let peakX = midX - bodyHalf + step * (CGFloat(index) + 0.5)
                    let peakY = index.isMultiple(of: 2) ? midY - 9 : midY + 9
                    symbol.addLine(to: CGPoint(x: peakX, y: peakY))
                }
                symbol.addLine(to: CGPoint(x: midX + bodyHalf, y: midY))
                symbol.addLine(to: CGPoint(x: midX + pinOffset, y: midY))
                context.stroke(
                    symbol,
                    with: .color(ink),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                )

                // Pin terminal nodes.
                let pinRadius: CGFloat = 3.2
                for pinX in [midX - pinOffset, midX + pinOffset] {
                    let dot = CGRect(
                        x: pinX - pinRadius,
                        y: midY - pinRadius,
                        width: pinRadius * 2,
                        height: pinRadius * 2
                    )
                    context.fill(Path(ellipseIn: dot), with: .color(ink))
                }
            }

            Text("R1")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(ink)
                .offset(y: -25)
                .opacity(showDesignators ? 1 : 0)
                .animation(animation, value: showDesignators)

            Text("4.7 kΩ")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(secondaryInk)
                .offset(y: 25)
                .opacity(showValues ? 1 : 0)
                .animation(animation, value: showValues)

            Text("1")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(secondaryInk)
                .offset(x: -56, y: -15)
                .opacity(showPinLabels ? 1 : 0)
                .animation(animation, value: showPinLabels)

            Text("2")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(secondaryInk)
                .offset(x: 56, y: -15)
                .opacity(showPinLabels ? 1 : 0)
                .animation(animation, value: showPinLabels)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 100)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.quaternary, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

private extension SyncedSetting {
    /// Names the settings this screen can override; others may have been set on another screen.
    var title: String {
        switch self {
        case .themePreset: "Canvas Theme"
        case .theme: "Interface Appearance"
        case .breadboardFinish: "Breadboard Finish"
        case .renderStyle: "Component Rendering"
        case .gridStyle: "Grid Style"
        case .crosshairStyle: "Crosshair Style"
        case .majorGridInterval: "Major Grid Interval"
        case .gridOpacity: "Grid Opacity"
        case .showPinLabels: "Pin Labels"
        case .showDesignators: "Designators"
        case .showValues: "Values"
        case .showMiniMap: "Mini-Map"
        case .allowFreeForm: "Free-Form Placement"
        case .routingStyle: "Wire Routing"
        case .wireColor: "Wire Color"
        case .wireThickness: "Wire Thickness"
        case .simulationSpeed: "Simulation Speed"
        case .showVoltageColors: "Voltage Heat-Map"
        case .showCurrentFlow: "Current Flow Animation"
        case .currentFlowSpeed: "Current Flow Speed"
        case .snapToGrid: "Snap to Grid"
        case .autoWire: "Wire on Node Click"
        case .routingMode: "Path Finding"
        case .crossingStyle: "Where Wires Cross"
        case .cornerStyle: "Wire Corners"
        case .junctionDots: "Join Dots"
        case .currentDirection: "Current Direction"
        case .defaultLengthUnit: "Default Units"
        case .defaultGridSpacing: "Default Grid Square"
        case .exportScale: "Export Size"
        case .exportGrid: "Export Grid"
        case .exportSimulation: "Export Readings"
        case .bomFormat: "Parts List Format"
        case .mouseWheelZooms: "Mouse Wheel Zooms"
        case .boxSelection: "Box Selection"
        case .hapticFeedback: "Haptic Feedback"
        case .wireToolStaysActive: "Wire Tool Stays Active"
        case .confirmBreadboardDelete: "Confirm Board Deletion"
        case .showToasts: "Show Messages"
        case .zoomToFitOnLoad: "Zoom to Fit on Open"
        case .showTooltips: "Hover Tooltips"
        case .highlightNet: "Highlight Connected Net"
        case .zoomSensitivity: "Zoom Sensitivity"
        case .invertScrollZoom: "Invert Scroll Zoom"
        case .launchBehavior: "On Launch"
        case .newDocumentKind: "New Circuit Kind"
        case .newBoardKind: "New Board Size"
        case .autosave: "Autosave"
        case .autosaveInterval: "Autosave Interval"
        case .undoDepth: "Undo Steps"
        case .toastDuration: "Message Duration"
        case .simulationAccuracy: "Simulation Accuracy"
        case .integrationMethod: "Integration Method"
        case .ambientTemperature: "Ambient Temperature"
        case .pauseInBackground: "Pause in Background"
        case .problemLevel: "Problems Shown"
        case .scopeSamples: "Scope Samples"
        case .pcbTrackWidth: "Track Width"
        case .pcbClearance: "Clearance"
        case .pcbViaDiameter: "Via Diameter"
        case .pcbViaDrill: "Via Drill"
        case .exportAppearance: "Export Appearance"
        case .revealExports: "Show Exports in Finder"
        case .favoriteComponentIDs: "Favorite Parts"
        }
    }
}
