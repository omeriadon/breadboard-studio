import AppKit
import CircuitCanvas
import CircuitCore
import CircuitSync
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
    case ai = "AI"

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
        case .ai:         "sparkles"
        }
    }

    var icon: some View { SettingsTabIcon(symbol: symbolName) }
}

/// A gray symbol in a subtle rounded square, shared by the sidebar and the pane header.
private struct SettingsTabIcon: View {
    let symbol: String
    var side: CGFloat = 22

    var body: some View {
        SFGiantSymbolView(name: symbol, size: side * 0.52, weight: .medium, renderingMode: .monochrome)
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

/// A faint cloud beside a synced setting; a blue pin once it's overridden on this Mac.
private struct SyncOverrideBadge: View {
    let title: String
    let isOverridden: Bool
    let isCloudAvailable: Bool
    let setOverridden: (Bool) -> Void

    private var hint: String {
        if isOverridden { return "Overridden on this Mac — click to resume iCloud sync" }
        return isCloudAvailable
            ? "Synced via iCloud — click to override on this Mac"
            : "iCloud unavailable in this build — click to keep this setting on this Mac"
    }

    var body: some View {
        LuminareToolTip {
            Text(hint)
        } label: { isHighlighted in
            Button {
                setOverridden(!isOverridden)
            } label: {
                SFGiantSymbolView(name: isOverridden ? "pin.fill" : "icloud", size: StudioMetrics.compactIconSize)
                    .foregroundStyle(isOverridden ? SettingsPalette.accent : Color.secondary)
                    .opacity(isOverridden || isHighlighted ? 1 : 0.35)
                    // A fixed frame keeps the row still when the symbol changes.
                    .frame(width: 18, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .accessibilityLabel("Override \(title) on this Mac")
        .accessibilityValue(isOverridden ? "On" : "Off")
        .accessibilityHint(hint)
    }
}

struct LuminareSettingsView: View {
    @ObservedObject var settings: StudioSettings
    @ObservedObject private var syncedStore = SyncedSettingsStore.shared
    @AppStorage(CloudSyncPreference.key) private var syncAnywhere = true
    @State private var tab = LuminareSettingsView.takeRequestedTab() ?? .general
    @State private var ai = AISettings.load()
    /// Resolved binary per provider. A missing key means not checked yet.
    @State private var cliStatus: [AIProvider: String?] = [:]
    /// The provider's own model list. Nil until asked, or if it cannot be.
    @State private var listedModels: [AIModelOption]?
    @State private var isLoadingModels = false
    @State private var usingCustomModel = false
    @State private var storedCrosshair = UserDefaults.standard.string(forKey: LuminareSettingsView.crosshairKey)
    @Environment(\.colorScheme) private var colorScheme

    private static let headerHeight: CGFloat = 44
    /// Shared with `StudioViewModel`; the `studio.` prefix means Reset to Defaults clears it.
    private static let crosshairKey = "studio.crosshairMode"
    private static let showAITab = Notification.Name("BreadboardStudio.settings.showAITab")
    /// Set when the window may not exist yet to hear the notification.
    private static var requestedTab: SettingsTab?

    /// Makes the settings window open on, or switch to, the AI tab.
    static func requestAITab() {
        requestedTab = .ai
        NotificationCenter.default.post(name: showAITab, object: nil)
    }

    private static func takeRequestedTab() -> SettingsTab? {
        defer { requestedTab = nil }
        return requestedTab
    }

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
        .tint(Color(red: 0, green: 0.478, blue: 1.0))
        .onReceive(NotificationCenter.default.publisher(for: Self.showAITab)) { _ in
            tab = .ai
            Self.requestedTab = nil
        }
        // The View menu can change the mode while this window is open.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            storedCrosshair = settings.syncedStore.string(forKey: Self.crosshairKey)
        }
        .onReceive(NotificationCenter.default.publisher(for: SyncedSettingsStore.didPullRemoteChangesNotification).receive(on: RunLoop.main)) { _ in
            storedCrosshair = settings.syncedStore.string(forKey: Self.crosshairKey)
        }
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

            HStack(alignment: .center, spacing: 9) {
                SettingsTabIcon(symbol: tab.symbolName, side: 24)
                Text(tab.title)
                    .font(.system(size: 16, weight: .bold))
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
        case .ai:         aiTab
        }
    }

    // MARK: - Tabs

    @ViewBuilder private var general: some View {
        liveSync
        LuminareSection("Behavior") {
            toggle("Confirm before deleting breadboards with parts", $settings.confirmBreadboardDelete,
                   setting: .confirmBreadboardDelete, hint: "Asks first when you delete a breadboard that still has components on it.")
            toggle("Show toast notifications", $settings.showToasts,
                   setting: .showToasts, hint: "Brief pop-up messages that confirm actions such as saving or exporting.")
            toggle("Zoom to fit when loading a template", $settings.zoomToFitOnLoad,
                   setting: .zoomToFitOnLoad, hint: "Resizes the view so the whole template or lab circuit is visible.")
        }
        LuminareSection("iCloud Sync") {
            iCloudSyncRow
            overrideSummaryRow
        }
        LuminareSection {
            LuminareButton("All settings", "Reset to Defaults…", role: .destructive, action: confirmReset)
        }
    }

    @ViewBuilder private var overrideSummaryRow: some View {
        let count = settings.overriddenSettingCount
        if count > 0 {
            HStack(spacing: StudioMetrics.spaceMD) {
                SFGiantSymbolView(name: "pin.fill", size: StudioMetrics.controlIconSize)
                    .foregroundStyle(SettingsPalette.accent)
                Text("\(count) \(count == 1 ? "setting" : "settings") overridden on this Mac")
                Spacer(minLength: StudioMetrics.spaceMD)
                Button("Resume Sync for All") { settings.resetAllLocalOverrides() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private var iCloudSyncRow: some View {
        let active = syncedStore.status == .active
        return HStack(spacing: 8) {
            SFGiantSymbolView(
                name: active ? "icloud.fill" : "icloud.slash",
                size: 13,
                weight: .medium
            )
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            label(
                "iCloud Settings Sync",
                "Syncs theme, grid, wiring, display options, and favorite components across your Macs and future iPads. Click the cloud beside any setting to override it on this Mac only. CLI paths, window frames, and sidebar widths stay local."
            )
            Spacer(minLength: 8)
            Text(syncedStore.status.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.green : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background((active ? Color.green : Color.gray).opacity(0.15), in: .capsule)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var canvas: some View {
        visualSection("Grid Style", setting: .gridStyle, hint: "The background pattern drawn behind your circuit.") {
            VisualPicker(
                values: Array(CanvasGridStyle.allCases),
                selection: $settings.gridStyle,
                columns: 4,
                title: \.displayName
            ) { style in
                GridThumbnail(style: style, theme: canvasTheme(settings.themePreset))
            }
        }
        visualSection(
            "Crosshair Style",
            setting: .crosshairStyle, hint: "Guide lines at the pointer. Centered is a small cross; Full spans the whole canvas for lining parts up."
        ) {
            VisualPicker(
                values: Array(CanvasCrosshairMode.allCases),
                selection: crosshairMode,
                columns: 3,
                title: { $0.rawValue.capitalized }
            ) { mode in
                CrosshairThumbnail(mode: mode, theme: canvasTheme(settings.themePreset))
            }
        }
        LuminareSection("Grid & Placement") {
            slider("Grid opacity", gridOpacityPercent, 0...100, step: 1, suffix: "%",
                   setting: .gridOpacity, hint: "How strongly the background grid stands out behind your circuit. At 0%, the grid is completely hidden.")
            menu("Major grid interval", $settings.majorGridInterval, [4, 5, 8, 10],
                 setting: .majorGridInterval, hint: "Every this-many grid steps is drawn stronger, to help you count distances.") { "\($0)" }
            toggle("Snap to grid", $settings.snapToGrid,
                   setting: .snapToGrid, hint: "Moved parts jump to the nearest grid point so pins line up.")
            toggle("Allow free-form placement", $settings.allowFreeFormPlacement,
                   setting: .allowFreeForm, hint: "Lets parts sit anywhere on the canvas. When off, parts must go on a breadboard if there is one.")
            toggle("Show mini-map", $settings.showMiniMap,
                   setting: .showMiniMap, hint: "A small overview of the whole circuit in the corner of the canvas.")
        }
        LuminareSection("Labels & Hover") {
            toggle("Pin labels", $settings.showPinLabels,
                   setting: .showPinLabels, hint: "Names each component leg, such as anode, cathode or a pin number.")
            toggle("Reference designators", $settings.showReferenceDesignators,
                   setting: .showDesignators, hint: "Short IDs that tell parts apart, such as R1, C2 or D3.")
            toggle("Component values", $settings.showComponentValues,
                   setting: .showValues, hint: "Shows ratings beside parts, such as 220 Ω or 100 µF.")
            toggle("Floating hover tooltips", $settings.showHoverTooltips,
                   setting: .showTooltips, hint: "A small card with details when the pointer rests on something.")
            toggle("Highlight connected net on hover", $settings.highlightConnectedNet,
                   setting: .highlightNet, hint: "Lights up everything electrically connected to the point under the pointer.")
        }
        LuminareSection("Zoom") {
            slider("Zoom sensitivity", $settings.zoomSensitivity, 0.5...2.0, step: 0.1, suffix: "×",
                   setting: .zoomSensitivity, hint: "How far each scroll or pinch zooms. Higher is faster.")
            toggle("Invert scroll-wheel zoom", $settings.invertScrollZoom,
                   setting: .invertScrollZoom, hint: "Reverses which scroll direction zooms in.")
        }
    }

    @ViewBuilder private var wiring: some View {
        visualSection("Routing Style", setting: .routingStyle, hint: "The path a new wire takes between its two ends.") {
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
                 setting: .wireColor, hint: "Color given to wires you draw from now on.", \.rawValue)
            slider("Stroke thickness", $settings.wireThickness, 1.5...4.5, step: 0.1, suffix: " pt",
                   setting: .wireThickness, hint: "How thick wires are drawn on the canvas.")
        }
        LuminareSection("Routing Mode") {
            menu("Mode", $settings.wireRoutingMode, Array(WireRoutingMode.allCases),
                 setting: .routingMode, hint: "Auto-Route leads new wires around parts and other wires.", \.title)
            RoutingModePreview(mode: settings.wireRoutingMode, look: wiringLook).padding(8)
        }
        LuminareSection("Crossings") {
            menu("Style", $settings.wireCrossingStyle, Array(WireCrossingStyle.allCases),
                 setting: .crossingStyle, hint: "How wires that cross without connecting are drawn.", \.title)
            CrossingStylePreview(look: wiringLook).padding(8)
        }
        LuminareSection("Junction Dots") {
            menu("Size", $settings.junctionDotSize, Array(JunctionDotSize.allCases),
                 setting: .junctionDots, hint: "The dot where wires connect.", \.title)
            JunctionDotPreview(look: wiringLook).padding(8)
        }
        LuminareSection("Corners") {
            menu("Style", $settings.wireCornerStyle, Array(WireCornerStyle.allCases),
                 setting: .cornerStyle, hint: "The shape of bends in right-angled wires.", \.title)
            CornerStylePreview(look: wiringLook).padding(8)
        }
        LuminareSection("New Documents") {
            menu("Units", $settings.defaultLengthUnit, Array(LengthUnit.allCases),
                 setting: .defaultLengthUnit, hint: "Units new circuits start in.", \.displayName)
            LuminareCompose {
                TextField("Grid square", value: $settings.defaultGridSpacing, format: .number.precision(.fractionLength(0...4)))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                Text("mm").foregroundStyle(.secondary)
            } label: {
                label("Grid square", "What one grid square stands for in new circuits.", setting: .defaultGridSpacing)
            }
        }
    }

    private var wiringLook: WiringPreviewLook {
        WiringPreviewLook(
            theme: canvasTheme(settings.themePreset),
            appearance: settings.wireAppearance,
            wireWidth: settings.wireThickness,
            wireColor: settings.wireColor,
            cornerRadius: StudioMetrics.paneRadius
        )
    }

    @ViewBuilder private var simulation: some View {
        LuminareSection("Playback") {
            slider("Default simulation speed", $settings.defaultSimulationSpeed, 0.25...2.0, step: 0.25, suffix: "×",
                   setting: .simulationSpeed, hint: "How fast simulated time runs. 1× is normal speed.")
        }
        LuminareSection("Current Direction") {
            menu("Show", $settings.currentDirection, Array(CurrentDirection.allCases),
                 setting: .currentDirection, hint: "Which way the dots travel.", \.title)
            CurrentDirectionPreview(direction: settings.currentDirection, look: wiringLook).padding(8)
        }
        LuminareSection("Simulate Mode Overlays") {
            toggle("Animated current flow", $settings.showCurrentFlow,
                   setting: .showCurrentFlow, hint: "Moving dots on wires show which way current flows while simulating.")
            slider("Current flow speed", $settings.currentFlowSpeed, 0.5...2.5, step: 0.1, suffix: "×",
                   setting: .currentFlowSpeed, hint: "How fast the dots move. This is visual only and does not change the simulation.")
            CurrentSpeedPreview(speed: settings.currentFlowSpeed, direction: settings.currentDirection, look: wiringLook)
                .padding(8)
            toggle("Voltage heat-map", $settings.showVoltageColors,
                   setting: .showVoltageColors, hint: "Tints wires and holes by their voltage while simulating.")
        }
    }

    @ViewBuilder private var liveSync: some View {
        LuminareSection("Live Share") {
            LuminareToggle(isOn: $settings.liveLANSync) {
                Text("Live Share")
            }
            if SyncTransports.canSyncAnywhere {
                LuminareToggle(isOn: $syncAnywhere) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Share Anywhere")
                        Text("Uses your private iCloud when your devices aren’t nearby.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!settings.liveLANSync)
                .accessibilityLabel("Share Anywhere")
            }
        }
    }

    @ViewBuilder private var appearance: some View {
        visualSection(
            "Canvas Theme",
            setting: .themePreset, hint: "Colors of the circuit canvas. Some themes are only dark or only light, and override Interface Appearance."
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
            setting: .theme, hint: "Light or dark windows and controls. System follows your Mac's setting."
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
            setting: .breadboardFinish, hint: "Recolors the boards on the canvas right away and applies to new ones. Change a single board in the Inspector. Schematic rendering ignores the finish."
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
            setting: .renderStyle, hint: "Physical draws parts as they look in real life. Schematic draws circuit-diagram symbols."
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
                 setting: .exportScale, hint: "Resolution multiplier. 2× is sharp on Retina displays; larger makes bigger files.") { "\($0)×" }
            toggle("Include grid", $settings.exportIncludesGrid,
                   setting: .exportGrid, hint: "Draws the background grid in exported images, if the canvas is showing it.")
            toggle("Include simulation overlays", $settings.exportIncludesSimulation,
                   setting: .exportSimulation, hint: "Keeps live results, such as lit LEDs and voltage colors, in exported images.")
        }
        LuminareSection("Bill of Materials") {
            menu("Default BOM format", $settings.bomFormat, Array(BOMFormat.allCases),
                 setting: .bomFormat, hint: "File type for the parts list: Markdown for documents, CSV for spreadsheets.", \.title)
        }
    }

    // MARK: - AI

    private enum ModelChoice: Hashable {
        case cliDefault
        case preset(String)
        case custom
    }

    private var models: [AIModelOption] {
        listedModels ?? AIModelCatalog.known(ai.provider)
    }

    private var modelChoices: [ModelChoice] {
        var items: [ModelChoice] = []
        if ai.provider.isCLI {
            items.append(.cliDefault)
        }
        items += models.map { ModelChoice.preset($0.id) }
        items.append(.custom)
        return items
    }

    private var efforts: [String] {
        AIModelCatalog.efforts(provider: ai.provider, model: ai.model, options: models)
    }

    /// Drops a level the model does not accept, and picks one where one is required.
    private func fitEffort() {
        let levels = efforts
        guard !levels.contains(ai.effort) else { return }
        let fitted = AIModelCatalog.defaultEffort(provider: ai.provider, efforts: levels)
        guard fitted != ai.effort else { return }
        ai.effort = fitted
        ai.save()
    }

    private var modelChoice: Binding<ModelChoice> {
        Binding(
            get: {
                if usingCustomModel { return .custom }
                let current = ai.model.trimmingCharacters(in: .whitespacesAndNewlines)
                if ai.provider.isCLI && current.isEmpty { return .cliDefault }
                if models.contains(where: { $0.id == current }) { return .preset(current) }
                return .custom
            },
            set: { choice in
                switch choice {
                case .cliDefault:
                    usingCustomModel = false
                    ai.model = ""
                    fitEffort()
                    ai.save()
                case .preset(let name):
                    usingCustomModel = false
                    ai.model = name
                    fitEffort()
                    ai.save()
                case .custom:
                    usingCustomModel = true
                }
            }
        )
    }

    private func label(for choice: ModelChoice) -> String {
        switch choice {
        case .cliDefault:     "CLI Default"
        case .preset(let id): models.first { $0.id == id }?.name ?? id
        case .custom:         "Custom…"
        }
    }

    private func syncCustomModelFlag() {
        let current = ai.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if ai.provider.isCLI && current.isEmpty {
            usingCustomModel = false
        } else {
            usingCustomModel = !models.contains { $0.id == current }
        }
    }

    /// Changes when the model list has to be asked for again.
    private var modelListKey: String {
        [ai.provider.rawValue, ai.cliPath, ai.provider == .ollama ? ai.customBaseURL : ""].joined(separator: "\n")
    }

    @ViewBuilder private var aiTab: some View {
        visualSection(
            "Assistant",
            hint: "Who answers in the AI sidebar. The CLIs use the subscription you are already signed in to, so no API key is needed."
        ) {
            VStack(spacing: 6) {
                ForEach(AIProvider.allCases, id: \.self) { providerRow($0) }
            }
        }
        .task(id: ai.cliPath) { await checkCLIs() }
        .task(id: modelListKey) {
            listedModels = nil
            syncCustomModelFlag()
            isLoadingModels = true
            let listed = await AIModelCatalog.load(ai)
            guard !Task.isCancelled else { return }
            listedModels = listed
            isLoadingModels = false
            syncCustomModelFlag()
            if listed != nil { fitEffort() }
        }
        LuminareSection("Model") {
            menu(
                "Model",
                modelChoice,
                modelChoices,
                hint: ai.provider.isCLI
                    ? "Pick a model for \(ai.provider.shortName), use CLI Default, or choose Custom… to enter any model ID."
                    : "Installed Ollama models are loaded automatically when Ollama is running. Choose Custom… to enter any model name."
            ) { label(for: $0) }
            if modelChoice.wrappedValue == .custom {
                field("Custom model", hint: "Type any model alias or exact model ID accepted by \(ai.provider.shortName).") {
                    TextField("Custom model", text: aiValue(\.model),
                              prompt: Text(models.first?.id ?? "Model ID"))
                }
            }
            if !efforts.isEmpty {
                menu(
                    "Reasoning effort",
                    aiValue(\.effort),
                    // Antigravity has no unnamed default: each level is its own model.
                    ai.provider == .antigravity ? efforts : [""] + efforts,
                    hint: "How long the model thinks before answering. Higher is slower and uses more of your allowance."
                ) { AIModelCatalog.title(effort: $0) }
            }
            if isLoadingModels || (listedModels == nil && ai.provider != .claudeCode) {
                HStack(spacing: 6) {
                    if isLoadingModels {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Loading models…")
                    } else {
                        Text("\(ai.provider.shortName) did not list its models.")
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
        }
        LuminareSection("Connection") {
            if ai.provider.isCLI {
                field("Custom CLI path", hint: "Only needed if “\(ai.provider.executableName)” is installed somewhere unusual. Leave blank to find it automatically.") {
                    TextField("Custom CLI path", text: aiValue(\.cliPath), prompt: Text("Automatic"))
                }
            } else {
                field("Base URL", hint: "Address of the OpenAI-compatible API, usually ending in /v1. Ollama's default is \(AISettings.defaultBaseURL).") {
                    TextField("Base URL", text: aiValue(\.customBaseURL), prompt: Text(AISettings.defaultBaseURL))
                }
                field("API key", hint: "Optional. Only needed if your server asks for one.") {
                    SecureField("API key", text: aiValue(\.apiKey), prompt: Text("Optional"))
                }
            }
        }
    }

    private func providerRow(_ provider: AIProvider) -> some View {
        let selected = ai.provider == provider
        let status = cliStatus[provider]
        let path = status ?? nil
        let badge = status == nil ? "Checking…" : path == nil ? "Not Found" : "Installed"
        return Button {
            aiProvider.wrappedValue = provider
        } label: {
            HStack(spacing: 8) {
                SFGiantSymbolView(name: selected ? "largecircle.fill.circle" : "circle", size: 13, weight: .regular)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.displayName)
                    if let path {
                        Text(path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                    }
                }
                Spacer(minLength: 8)
                Text(badge)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(path == nil ? Color.secondary : .green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((path == nil ? Color.gray : .green).opacity(0.15), in: .capsule)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func checkCLIs() async {
        var paths: [AIProvider: String] = [:]
        for provider in AIProvider.allCases {
            paths[provider] = AISettings.load(provider: provider).cliPath
        }
        let found = await Task.detached { [paths] in
            paths.reduce(into: [AIProvider: String?]()) { result, entry in
                result.updateValue(CLIDiscovery.locate(entry.key, customPath: entry.value), forKey: entry.key)
            }
        }.value
        if !Task.isCancelled { cliStatus = found }
    }

    private var aiProvider: Binding<AIProvider> {
        Binding(
            get: { ai.provider },
            set: {
                ai = AISettings.load(provider: $0)
                ai.save()
                syncCustomModelFlag()
            }
        )
    }

    private func aiValue<Value>(_ path: WritableKeyPath<AISettings, Value>) -> Binding<Value> {
        Binding(
            get: { ai[keyPath: path] },
            set: {
                ai[keyPath: path] = $0
                ai.save()
            }
        )
    }

    private func field(_ title: String, hint: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12) {
            label(title, hint)
            content()
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
        }
        .padding(8)
    }

    // MARK: - Controls

    /// The setting only knows about `.full`, so `.centered` is stored beside it. The view model
    /// re-reads both when the setting is assigned, so the default must be written first.
    private var crosshairMode: Binding<CanvasCrosshairMode> {
        Binding(
            get: {
                if settings.showFullCrosshair { return .full }
                return storedCrosshair == CanvasCrosshairMode.centered.rawValue ? .centered : .off
            },
            set: { mode in
                storedCrosshair = mode.rawValue
                settings.syncedStore.set(mode.rawValue, forKey: Self.crosshairKey)
                settings.showFullCrosshair = mode == .full
            }
        )
    }

    private var gridOpacityPercent: Binding<Double> {
        Binding(
            get: { (settings.gridOpacity * 100).rounded() },
            set: { settings.gridOpacity = StudioSettings.clampGridOpacity($0 / 100) }
        )
    }

    private func canvasTheme(_ preset: CanvasThemePreset) -> CanvasTheme {
        CanvasTheme.current(
            for: NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua),
            accentHex: preset.accentHex,
            themePreset: preset
        )
    }

    private func info(_ hint: String) -> some View {
        LuminareToolTip {
            Text(hint)
        } label: {
            SFGiantSymbolView(name: "info.circle", size: StudioMetrics.controlIconSize)
        }
        .accessibilityLabel(hint)
    }

    private func label(_ title: String, _ hint: String, setting: SyncedSetting? = nil) -> some View {
        HStack(spacing: 5) {
            Text(title)
            info(hint)
            if let setting {
                SyncOverrideBadge(
                    title: title,
                    isOverridden: settings.isLocallyOverridden(setting),
                    isCloudAvailable: settings.syncedStore.status == .active
                ) {
                    settings.setLocalOverride($0, for: setting)
                }
            }
        }
    }

    private func visualSection(
        _ title: String,
        setting: SyncedSetting? = nil,
        hint: String,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        LuminareSection {
            content()
                .padding(8)
        } header: {
            label(title, hint, setting: setting)
        }
    }

    private func toggle(_ title: String, _ isOn: Binding<Bool>, setting: SyncedSetting, hint: String) -> some View {
        LuminareToggle(isOn: isOn) { label(title, hint, setting: setting) }
    }

    private func menu<Value: Hashable>(
        _ title: String,
        _ selection: Binding<Value>,
        _ values: [Value],
        setting: SyncedSetting? = nil,
        hint: String,
        _ name: @escaping (Value) -> String
    ) -> some View {
        LuminarePickerMenu(selection: selection, items: values) {
            Text(name($0))
        } label: {
            label(title, hint, setting: setting)
        }
    }

    private func slider(
        _ title: String,
        _ value: Binding<Double>,
        _ range: ClosedRange<Double>,
        step: Double,
        suffix: String,
        setting: SyncedSetting,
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
            label(title, hint, setting: setting)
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
