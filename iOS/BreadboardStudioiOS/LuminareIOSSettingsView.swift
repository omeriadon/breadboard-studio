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
/// beside cards of controls, collapsing to a drill-down list when narrow.
struct LuminareIOSSettingsView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: StudioSettings
    @ObservedObject private var syncedStore: SyncedSettingsStore
    /// The size class of the window behind the sheet. A sheet on iPad can report compact.
    private let presenterSizeClass: UserInterfaceSizeClass?

    @Environment(\.horizontalSizeClass) private var sheetSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage(JoinPreferences.allowsRequestsKey) private var allowsNearbyRequests = true
    @AppStorage(CloudSyncPreference.key) private var syncAnywhere = true
    @State private var selection: SettingsCategory?
    @State private var detailWidth: CGFloat = 0
    @State private var confirmsReset = false

    init(model: EditorModel, settings: StudioSettings, presenterSizeClass: UserInterfaceSizeClass?) {
        self.model = model
        self.settings = settings
        self.syncedStore = settings.syncedStore
        self.presenterSizeClass = presenterSizeClass
    }

    private var sizeClass: UserInterfaceSizeClass? {
        presenterSizeClass == .regular ? .regular : sheetSizeClass
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(SettingsCategory.allCases, selection: $selection) { category in
                NavigationLink(value: category) {
                    Label {
                        Text(category.rawValue)
                    } icon: {
                        Image(systemName: category.symbol)
                            .foregroundStyle(SettingsPalette.accent)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 280)
            .toolbar(removing: .sidebarToggle)
            .toolbar {
                // Beside a detail pane, its Done button is enough.
                if sizeClass != .regular { doneButton }
            }
        } detail: {
            detail(selection ?? .general)
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.horizontalSizeClass, sizeClass)
        .tint(SettingsPalette.accent)
        .preferredColorScheme(preferredScheme)
        .onChange(of: sizeClass, initial: true) { _, new in
            if new == .regular, selection == nil { selection = .general }
        }
        .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Reset All Settings", role: .destructive, action: reset)
        }
    }

    private var doneButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
                .fontWeight(.semibold)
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
        .background(Color(.systemGroupedBackground))
        .navigationTitle(category.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { doneButton }
    }

    private var isWide: Bool { detailWidth >= 500 }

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
                        .controlSize(.small)
                }
            } else {
                caption("No local overrides. Use the cloud button beside a setting to keep it on this device only.")
            }
        }
        SettingsCard("Live Sync", symbol: "arrow.triangle.2.circlepath") {
            Toggle(isOn: $settings.liveLANSync) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live Sync")
                    caption("Keeps a circuit that is open on your other devices in step.")
                }
            }
            Divider()
            Toggle(isOn: $syncAnywhere) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sync Anywhere")
                    caption(SyncTransports.canSyncAnywhere
                            ? "Uses your private iCloud storage when your devices aren’t near each other."
                            : "Not available in this copy of the app. Your devices sync when they are near each other.")
                }
            }
            .disabled(!settings.liveLANSync || !SyncTransports.canSyncAnywhere)
            .accessibilityLabel("Sync Anywhere")
            Divider()
            Toggle(isOn: $allowsNearbyRequests) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow Nearby Requests")
                    caption("Lets people nearby ask to edit the open circuit. You approve each one.")
                }
            }
            .disabled(!settings.liveLANSync)
        }
        SettingsCard("All Settings", symbol: "arrow.counterclockwise") {
            Button("Reset to Defaults…", role: .destructive) { confirmsReset = true }
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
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
            Picker("Major Grid Interval", selection: $settings.majorGridInterval) {
                ForEach(choices([4, 5, 8, 10], including: settings.majorGridInterval), id: \.self) {
                    Text("\($0)").tag($0)
                }
            }
            .pickerStyle(.segmented)
            Divider()
            VStack(spacing: 4) {
                settingHeader("Grid Opacity", .gridOpacity, value: "\(Int((settings.gridOpacity * 100).rounded()))%")
                Slider(value: $settings.gridOpacity, in: 0...1, step: 0.01) { Text("Grid Opacity") }
            }
        }
        SettingsCard("Labels", symbol: "tag") {
            toggle("Show Pin Labels", $settings.showPinLabels, .showPinLabels)
            Divider()
            toggle("Show Designators", $settings.showReferenceDesignators, .showDesignators)
            Divider()
            toggle("Show Values", $settings.showComponentValues, .showValues)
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
                        .frame(width: 38, height: 38)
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
            Picker("Simulation Speed", selection: $settings.defaultSimulationSpeed) {
                ForEach(choices([0.1, 0.25, 0.5, 1, 2, 5, 10], including: settings.defaultSimulationSpeed), id: \.self) {
                    Text("\($0.formatted())×").tag($0)
                }
            }
            .pickerStyle(.segmented)
            // Matches `EditorModel.stepDuration`: 60 steps a second, each scaled by the speed.
            caption("Time step: \((max(0.05, min(10, settings.defaultSimulationSpeed)) / 60 * 1000).formatted(.number.precision(.fractionLength(0...1)))) ms of circuit time, 60 times a second.")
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

// MARK: - Card

/// A titled group of controls on a softly filled, hairline-bordered rounded rectangle.
private struct SettingsCard<Content: View, Accessory: View>: View {
    private let title: String
    private let symbol: String
    private let content: Content
    private let accessory: Accessory

    @Environment(\.displayScale) private var displayScale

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
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .accessibilityHidden(true)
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
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color(.separator), lineWidth: 1 / displayScale)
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
                .frame(width: 32, height: 28)
                .contentShape(.rect)
        }
        .accessibilityLabel("iCloud sync for \(title)")
        .accessibilityValue(status)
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
        default: rawValue
        }
    }
}
