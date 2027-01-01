import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine
import CircuitSync
import Luminare
import SwiftUI

enum SettingsTab: String, CaseIterable, LuminareTabItem {
    case general = "General"
    case documents = "Documents"
    case editing = "Editing"
    case canvas = "Canvas"
    case wiring = "Wiring"
    case simulation = "Simulation"
    case board = "PCB"
    case appearance = "Appearance"
    case export = "Export"
    case ai = "AI"

    var id: String { rawValue }
    var title: String { rawValue }

    var symbolName: String {
        switch self {
        case .general:    "gearshape"
        case .documents:  "doc"
        case .editing:    "computermouse"
        case .canvas:     "grid"
        case .wiring:     "point.topleft.down.curvedto.point.bottomright.up"
        case .simulation: "waveform.path.ecg"
        case .board:      "cpu"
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
    @State private var tab: SettingsTab
    @State private var query: String
    @State private var deviceName = ""
    @FocusState private var editingDeviceName: Bool
    @State private var ai = AISettings.load()
    /// Resolved binary per provider. A missing key means not checked yet.
    @State private var cliStatus: [AIProvider: String?] = [:]
    /// The provider's own model list. Nil until asked, or if it cannot be.
    @State private var listedModels: [AIModelOption]?
    @State private var isLoadingModels = false
    @State private var usingCustomModel = false
    @State private var storedCrosshair = UserDefaults.standard.string(forKey: LuminareSettingsView.crosshairKey)
    @Environment(\.colorScheme) private var colorScheme

    private static let headerHeight: CGFloat = 78
    private static let sidebarWidth: CGFloat = 210
    /// Shared with `StudioViewModel`; the `studio.` prefix means Reset to Defaults clears it.
    private static let crosshairKey = "studio.crosshairMode"
    private static let showAITab = Notification.Name("BreadboardStudio.settings.showAITab")
    /// Set when the window may not exist yet to hear the notification.
    private static var requestedTab: SettingsTab?

    /// - Parameter query: starts the window searching.
    init(settings: StudioSettings, tab: SettingsTab? = nil, query: String = "") {
        self.settings = settings
        _tab = State(initialValue: tab ?? Self.takeRequestedTab() ?? .general)
        _query = State(initialValue: query)
    }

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
            VStack(spacing: 8) {
                searchField
                LuminareSidebar {
                    LuminareSidebarSection(selection: sidebarSelection, items: SettingsTab.allCases)
                }
            }
            .padding(.top, 50)
            .frame(width: Self.sidebarWidth)

            pane
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .luminareTint(overridingWith: SettingsPalette.accent)
        .tint(SettingsPalette.accent)
        .onReceive(NotificationCenter.default.publisher(for: Self.showAITab)) { _ in
            query = ""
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
        // The studio window may not be open to do this.
        .onChange(of: settings.theme) { NSApp.appearance = settings.appearance }
        .onChange(of: settings.themePreset) { NSApp.appearance = settings.appearance }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            SFGiantSymbolView(name: "magnifyingglass", size: StudioMetrics.controlIconSize)
                .foregroundStyle(.secondary)
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search settings")
            if !query.isEmpty {
                Button { query = "" } label: {
                    SFGiantSymbolView(name: "xmark.circle.fill", size: StudioMetrics.controlIconSize)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(.quaternary.opacity(0.5), in: .capsule)
        .padding(.horizontal, 12)
    }

    /// Choosing a page leaves the search.
    private var sidebarSelection: Binding<SettingsTab> {
        Binding(get: { tab }, set: { tab = $0; query = "" })
    }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var results: [SettingGroup] {
        SettingsTab.allCases.flatMap { tab in
            groups(for: tab).compactMap { group in
                let context = "\(tab.title) \(group.title)"
                let items = group.items.filter { $0.matches(query, context: context) }
                return items.isEmpty ? nil : SettingGroup(title: "\(tab.title) · \(group.title)", items: items)
            }
        }
    }

    private var pane: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                SettingsTabIcon(symbol: isSearching ? "magnifyingglass" : tab.symbolName, side: 28)
                Text(isSearching ? "Search Results" : tab.title)
                    .font(.system(size: 20, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.leading, 24)
            .padding(.top, 20)
            .frame(maxWidth: .infinity, minHeight: Self.headerHeight, maxHeight: Self.headerHeight, alignment: .leading)

            ScrollView {
                let shown = isSearching ? results : groups(for: tab)
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(shown) { group in
                        SettingsCard(title: group.title, items: group.items)
                    }
                    if isSearching, shown.isEmpty {
                        Text("No settings match “\(query)”.")
                            .foregroundStyle(.secondary)
                    }
                    if !isSearching { resetPageButton(shown) }
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, 24)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            // A new page starts at its top, and its previews are torn down with the old one.
            .id(isSearching ? "search" : tab.id)
        }
    }

    @ViewBuilder private func resetPageButton(_ groups: [SettingGroup]) -> some View {
        let shown = groups.flatMap(\.items).flatMap(\.settings)
        if !shown.isEmpty, tab != .general {
            HStack {
                Spacer()
                Button("Reset This Page") {
                    settings.reset(shown)
                    if shown.contains(.crosshairStyle) { storedCrosshair = nil }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func groups(for tab: SettingsTab) -> [SettingGroup] {
        switch tab {
        case .general:    generalGroups
        case .documents:  documentGroups
        case .editing:    editingGroups
        case .canvas:     canvasGroups
        case .wiring:     wiringGroups
        case .simulation: simulationGroups
        case .board:      boardGroups
        case .appearance: appearanceGroups
        case .export:     exportGroups
        case .ai:         aiGroups
        }
    }

    // MARK: - General

    private var generalGroups: [SettingGroup] {
        var share = [
            SettingItem("Live Share", words: "network sync devices iphone ipad") {
                LuminareToggle(isOn: $settings.liveLANSync) {
                    label("Live Share", "Keeps an open circuit the same on your other devices on this network.")
                }
            },
            SettingItem("Device name", words: "live share nearby shareNearbyDeviceName") {
                field("Device name", hint: "What other devices call this Mac in Live Share. Leave blank to use the Mac’s name.") {
                    TextField("Device name", text: $deviceName, prompt: Text(Host.current().localizedName ?? "Mac"))
                        .focused($editingDeviceName)
                        .onSubmit { settings.shareDeviceName = deviceName }
                        .onChange(of: editingDeviceName) { if !editingDeviceName { settings.shareDeviceName = deviceName } }
                        .onAppear { deviceName = settings.shareDeviceName }
                        .onChange(of: settings.shareDeviceName) { deviceName = settings.shareDeviceName }
                        // Closing the window ends no edit.
                        .onDisappear { settings.shareDeviceName = deviceName }
                }
            },
        ]
        if SyncTransports.canSyncAnywhere {
            share.append(SettingItem("Share Anywhere", words: "icloud remote internet") {
                LuminareToggle(isOn: $syncAnywhere) {
                    label("Share Anywhere", "Uses your private iCloud when your devices aren’t nearby.")
                }
                .disabled(!settings.liveLANSync)
            })
        }

        var cloud = [SettingItem("iCloud Settings Sync", words: "cloud preferences") { iCloudSyncRow }]
        if settings.overriddenSettingCount > 0 {
            cloud.append(SettingItem("Settings kept on this Mac", words: "override pin icloud") { overrideSummaryRow })
        }

        return [
            SettingGroup(title: "Startup", items: [
                segments("When the app opens", $settings.launchBehavior, Array(LaunchBehavior.allCases),
                         setting: .launchBehavior, hint: "Opening a file always opens that file.",
                         words: "launch welcome reopen restore") { $0.title },
                toggle("Fit the view when opening", $settings.zoomToFitOnLoad, setting: .zoomToFitOnLoad,
                       hint: "Zooms so all of a template or lab circuit is visible.", words: "zoom template lab"),
            ]),
            SettingGroup(title: "Messages", items: [
                toggle("Show brief messages", $settings.showToasts, setting: .showToasts,
                       hint: "Short notes that confirm what just happened, such as an export.", words: "notifications toast"),
                segments("Messages stay for", $settings.toastDuration, [1.5, 2.2, 4.0], setting: .toastDuration,
                         hint: "How long a brief message stays on screen.", words: "notifications toast duration",
                         disabled: !settings.showToasts) { $0 == 1.5 ? "Short" : $0 == 4.0 ? "Long" : "Normal" },
                toggle("Ask before deleting a breadboard with parts", $settings.confirmBreadboardDelete,
                       setting: .confirmBreadboardDelete, hint: "Stops a stray key press taking the parts with it.",
                       words: "confirm warning delete"),
            ]),
            SettingGroup(title: "Live Share", items: share),
            SettingGroup(title: "iCloud", items: cloud),
            SettingGroup(title: "Reset", items: [
                SettingItem("Reset all settings", words: "defaults restore") {
                    HStack {
                        label("Reset all settings", "Puts every setting back to how the app shipped. AI settings are kept.")
                        Spacer()
                        Button("Reset to Defaults…", role: .destructive, action: confirmReset)
                            .buttonStyle(.bordered)
                    }
                    .padding(8)
                },
            ]),
        ]
    }

    @ViewBuilder private var overrideSummaryRow: some View {
        let count = settings.overriddenSettingCount
        HStack(spacing: StudioMetrics.spaceMD) {
            SFGiantSymbolView(name: "pin.fill", size: StudioMetrics.controlIconSize)
                .foregroundStyle(SettingsPalette.accent)
            Text("\(count) \(count == 1 ? "setting" : "settings") kept on this Mac")
            Spacer(minLength: StudioMetrics.spaceMD)
            Button("Sync All Again") { settings.resetAllLocalOverrides() }
                .buttonStyle(.bordered)
        }
        .padding(8)
    }

    private var iCloudSyncRow: some View {
        let active = syncedStore.status == .active
        return HStack(spacing: 8) {
            SFGiantSymbolView(name: active ? "icloud.fill" : "icloud.slash", size: 13, weight: .medium)
                .foregroundStyle(active ? SettingsPalette.accent : Color.secondary)
            label(
                "iCloud Settings Sync",
                "Keeps your settings and favourite parts the same across your devices. Click the cloud beside a setting to keep it on this Mac only."
            )
            Spacer(minLength: 8)
            badge(syncedStore.status.label, on: active)
        }
        .padding(8)
    }

    // MARK: - Documents

    private var documentGroups: [SettingGroup] {
        [
            SettingGroup(title: "New circuits", items: [
                segments("Start with", $settings.newDocumentKind, Array(NewDocumentKind.allCases),
                         setting: .newDocumentKind, hint: "What a new tab holds, and a new circuit at launch.",
                         words: "new tab default") { $0.title },
                SettingItem("Breadboard size", words: "new board full half mini", settings: [.newBoardKind]) {
                    menu("Breadboard size", $settings.newBreadboardKind, [.full830, .half400, .mini170],
                         setting: .newBoardKind, hint: "The board a new breadboard circuit starts with.") { $0.shortName }
                },
                segments("Units", $settings.defaultLengthUnit, Array(LengthUnit.allCases), setting: .defaultLengthUnit,
                         hint: "Units new circuits are measured in.", words: "millimetres inches mil") { $0.symbol },
                SettingItem("One grid square", words: "spacing size millimetres", settings: [.defaultGridSpacing]) {
                    HStack(spacing: 8) {
                        label("One grid square", "What one grid square stands for in new circuits.", setting: .defaultGridSpacing)
                        Spacer()
                        TextField("One grid square", value: $settings.defaultGridSpacing,
                                  format: .number.precision(.fractionLength(0...4)))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                        Text("mm").foregroundStyle(.secondary)
                    }
                    .padding(8)
                },
            ]),
            SettingGroup(title: "Saving", items: [
                toggle("Save automatically", $settings.autosave, setting: .autosave,
                       hint: "Saves circuits that already have a file, and on closing them. Never writes over changes made by another app. Unsaved work is always kept for recovery after a crash.",
                       words: "autosave recovery backup"),
                segments("Save every", $settings.autosaveInterval, [10, 30, 60, 300], setting: .autosaveInterval,
                         hint: "How often changes are written. Recovery copies use the same timing.",
                         words: "autosave interval recovery") { $0 < 60 ? "\(Int($0)) s" : "\(Int($0) / 60) min" },
                segments("Undo steps", $settings.undoDepth, [50, 100, 250, 500], setting: .undoDepth,
                         hint: "How far back each circuit can be undone. More steps use more memory.",
                         words: "history depth redo") { "\($0)" },
            ]),
        ]
    }

    // MARK: - Editing

    private var editingGroups: [SettingGroup] {
        [
            SettingGroup(title: "Mouse and trackpad", items: [
                slider("Zoom speed", $settings.zoomSensitivity, 0.5...2.0, step: 0.1, suffix: "×",
                       setting: .zoomSensitivity, hint: "How far each scroll or pinch zooms.", words: "sensitivity"),
                segments("Mouse wheel", $settings.mouseWheelZooms, [false, true], setting: .mouseWheelZooms,
                         hint: "What turning a mouse wheel does. Holding ⌘ does the other. Two fingers on a trackpad always scroll.",
                         words: "scroll pan zoom") { $0 ? "Zooms" : "Scrolls" },
                toggle("Reverse zoom direction", $settings.invertScrollZoom, setting: .invertScrollZoom,
                       hint: "Swaps which way of scrolling zooms in.", words: "invert scroll"),
                toggle("Trackpad haptics", $settings.hapticFeedback, setting: .hapticFeedback,
                       hint: "Feel grid steps, alignment, wire snaps, connections and limits.",
                       words: "haptic feedback vibration tap snapping"),
            ]),
            SettingGroup(title: "Selecting", items: [
                segments("A selection box picks up", $settings.boxSelection, Array(BoxSelectionRule.allCases),
                         setting: .boxSelection,
                         hint: "By direction: dragging rightwards takes what is wholly inside, leftwards takes everything the box touches. Breadboards always need to be inside.",
                         words: "marquee drag rectangle") { $0.title },
            ]),
            SettingGroup(title: "Placing and wiring", items: [
                toggle("Snap to grid", $settings.snapToGrid, setting: .snapToGrid,
                       hint: "Moved parts jump to the nearest grid point so pins line up.", words: "snapping align"),
                toggle("Allow parts off breadboards", $settings.allowFreeFormPlacement, setting: .allowFreeForm,
                       hint: "When off, parts have to go on a breadboard if there is one.", words: "free-form placement"),
                toggle("Keep the Wire tool after each wire", $settings.wireToolStaysActive, setting: .wireToolStaysActive,
                       hint: "When off, finishing a wire goes back to Select.", words: "wiring continuous"),
            ]),
        ]
    }

    // MARK: - Canvas

    private var canvasGroups: [SettingGroup] {
        let options = settings.canvasOptions
        return [
            SettingGroup(title: "Grid", items: [
                visual("Grid style", setting: .gridStyle, hint: "The pattern drawn behind your circuit.", words: "background dots lines") {
                    VisualPicker(values: Array(CanvasGridStyle.allCases), selection: $settings.gridStyle,
                                 columns: 4, title: \.displayName) { style in
                        GridThumbnail(style: style, theme: canvasTheme(settings.themePreset))
                    }
                },
                preview("Grid strength", "How much the grid stands out.", words: "opacity",
                        settings: [.gridOpacity]) {
                    CanvasSettingPreview(scene: .parts, options: options)
                } control: {
                    compactSlider("Grid strength", gridOpacityPercent, 0...100, step: 1) { "\(Int($0))%" }
                },
                segments("Stronger line every", $settings.majorGridInterval, [4, 5, 8, 10], setting: .majorGridInterval,
                         hint: "Helps you count distances.", words: "major grid interval") { "\($0)" },
            ]),
            SettingGroup(title: "Labels and pointer", items: [
                canvasToggle("Pin names", "Names each leg, such as A, K or 5.", $settings.showPinLabels,
                             .showPinLabels, scene: .parts, words: "labels anode cathode") { $0.showPinLabels.toggle() },
                canvasToggle("Part names", "Tags that tell parts apart, such as R1 or LED1.", $settings.showReferenceDesignators,
                             .showDesignators, scene: .parts, words: "reference designators labels") { $0.showReferenceDesignators.toggle() },
                canvasToggle("Part values", "Ratings beside parts, such as 330 Ω.", $settings.showComponentValues,
                             .showValues, scene: .parts, words: "component values ohms labels") { $0.showComponentValues.toggle() },
                canvasToggle("Info card under the pointer", "Details of whatever the pointer rests on.", $settings.showHoverTooltips,
                             .showTooltips, scene: .partUnderPointer, words: "hover tooltip") { $0.showHoverTooltips.toggle() },
                canvasToggle("Light up joined wires", "Pointing at a wire lights everything connected to it.", $settings.highlightConnectedNet,
                             .highlightNet, scene: .wireUnderPointer, words: "highlight net hover connected") { $0.highlightConnectedNet.toggle() },
            ]),
            SettingGroup(title: "Guides", items: [
                visual("Pointer guides", setting: .crosshairStyle,
                       hint: "Lines at the pointer while placing or wiring. Centred is a small cross; Full spans the canvas.",
                       words: "crosshair") {
                    VisualPicker(values: Array(CanvasCrosshairMode.allCases), selection: crosshairMode,
                                 columns: 3, title: { $0 == .centered ? "Centred" : $0.rawValue.capitalized }) { mode in
                        CrosshairThumbnail(mode: mode, theme: canvasTheme(settings.themePreset))
                    }
                },
                canvasToggle("Overview map", "A small picture of the whole circuit in the corner.", $settings.showMiniMap,
                             .showMiniMap, scene: .overview, words: "mini map") { $0.showMiniMap.toggle() },
            ]),
        ]
    }

    // MARK: - Wiring

    private var wiringLook: WiringPreviewLook {
        WiringPreviewLook(
            theme: canvasTheme(settings.themePreset),
            appearance: settings.wireAppearance,
            wireWidth: settings.wireThickness,
            wireColor: settings.wireColor,
            cornerRadius: SettingsMetrics.previewRadius
        )
    }

    private var wiringGroups: [SettingGroup] {
        let look = wiringLook
        return [
            SettingGroup(title: "New wires", items: [
                visual("Wire shape", setting: .routingStyle, hint: "The path a new wire takes between its two ends.",
                       words: "routing orthogonal jumper straight") {
                    VisualPicker(values: Array(WireRoutingStyle.allCases), selection: $settings.wireRoutingStyle,
                                 columns: 3, title: \.rawValue) { style in
                        WireThumbnail(style: style, theme: canvasTheme(settings.themePreset),
                                      color: settings.wireColor, thickness: settings.wireThickness)
                    }
                },
                SettingItem("Wire colour", words: "color", settings: [.wireColor]) {
                    menu("Wire colour", $settings.wireColor, Array(WireColor.allCases),
                         setting: .wireColor, hint: "Colour of wires you draw from now on.", \.rawValue)
                },
                preview("Wire thickness", "How heavy wires are drawn.", words: "stroke width", settings: [.wireThickness]) {
                    CornerStylePreview(look: look)
                } control: {
                    compactSlider("Wire thickness", $settings.wireThickness, 1.5...4.5, step: 0.1) {
                        "\($0.formatted(.number.precision(.fractionLength(1)))) pt"
                    }
                },
                preview("Path finding", "Whether new wires go round parts and other wires.",
                        words: "auto route direct routing mode", settings: [.routingMode]) {
                    RoutingModePreview(mode: settings.wireRoutingMode, look: look)
                } control: {
                    choice($settings.wireRoutingMode, Array(WireRoutingMode.allCases), "Path finding",
                           setting: .routingMode) { $0.title }
                },
            ]),
            SettingGroup(title: "How wires are drawn", items: [
                preview("Where wires cross", "Marks wires that pass over each other without joining.",
                        words: "crossing hop gap", settings: [.crossingStyle]) {
                    CrossingStylePreview(look: look)
                } control: {
                    choice($settings.wireCrossingStyle, Array(WireCrossingStyle.allCases), "Where wires cross",
                           setting: .crossingStyle) { $0.title }
                },
                preview("Join dots", "The dot where wires connect.", words: "junction", settings: [.junctionDots]) {
                    JunctionDotPreview(look: look)
                } control: {
                    choice($settings.junctionDotSize, Array(JunctionDotSize.allCases), "Join dots",
                           setting: .junctionDots) { $0.title }
                },
                preview("Bends", "The shape of a wire’s corners.", words: "corners rounded", settings: [.cornerStyle]) {
                    CornerStylePreview(look: look)
                } control: {
                    choice($settings.wireCornerStyle, Array(WireCornerStyle.allCases), "Bends",
                           setting: .cornerStyle) { $0.title }
                },
            ]),
        ]
    }

    // MARK: - Simulation

    private var simulationGroups: [SettingGroup] {
        let look = wiringLook
        var voltage = settings.canvasOptions
        voltage.showCurrentFlow = false
        return [
            SettingGroup(title: "Running", items: [
                slider("Speed", $settings.defaultSimulationSpeed, 0.25...2.0, step: 0.25, suffix: "×",
                       setting: .simulationSpeed, hint: "How fast time passes in the circuit. 1× is real time.", words: "simulation playback"),
                segments("Detail", $settings.simulationAccuracy, Array(SimulationAccuracy.allCases),
                         setting: .simulationAccuracy,
                         hint: "How finely each moment is worked out. Fine follows very fast signals better and uses more power.",
                         words: "accuracy precision timestep") { $0.title },
                segments("Capacitors and coils", $settings.integrationMethod, Array(IntegrationMethod.allCases),
                         setting: .integrationMethod,
                         hint: "Accurate keeps oscillations true. Damped calms circuits that ring or fail to settle.",
                         words: "integration trapezoidal backward euler solver") { $0.title },
                slider("Room temperature", $settings.ambientTemperature, -20...85, step: 5, suffix: " °C",
                       setting: .ambientTemperature, hint: "Affects how hot parts run.", words: "ambient thermal"),
                toggle("Pause while in another app", $settings.pauseInBackground, setting: .pauseInBackground,
                       hint: "Saves battery. The simulation carries on when you come back.", words: "background battery"),
            ]),
            SettingGroup(title: "Current", items: [
                preview("Show current as moving dots", "Dots move along wires that carry current.",
                        words: "animated flow", settings: [.showCurrentFlow]) {
                    CurrentSpeedPreview(speed: 1, direction: settings.currentDirection,
                                        showsDots: settings.showCurrentFlow, look: look)
                } control: {
                    onOff($settings.showCurrentFlow, "Show current as moving dots", setting: .showCurrentFlow)
                },
                preview("Dot speed", "Only how fast the dots look; the circuit is unaffected.",
                        words: "current flow speed", settings: [.currentFlowSpeed]) {
                    CurrentSpeedPreview(speed: settings.currentFlowSpeed, direction: settings.currentDirection, look: look)
                } control: {
                    compactSlider("Dot speed", $settings.currentFlowSpeed, 0.5...2.5, step: 0.1) {
                        "\($0.formatted(.number.precision(.fractionLength(1))))×"
                    }
                },
                preview("Dots travel", "Conventional runs from + to −; electrons run the other way.",
                        words: "current direction electron", settings: [.currentDirection]) {
                    CurrentDirectionPreview(direction: settings.currentDirection, look: look)
                } control: {
                    choice($settings.currentDirection, Array(CurrentDirection.allCases), "Dots travel",
                           setting: .currentDirection) { $0 == .electron ? "Electrons" : "Conventional" }
                },
            ]),
            SettingGroup(title: "Readings", items: [
                preview("Colour wires by voltage", "Tints wires and holes while simulating.",
                        words: "heat map color", settings: [.showVoltageColors]) {
                    CanvasSettingPreview(scene: .simulating, options: voltage, isOn: settings.showVoltageColors)
                } control: {
                    onOff($settings.showVoltageColors, "Colour wires by voltage", setting: .showVoltageColors)
                },
                segments("Problems shown", $settings.problemLevel, Array(ProblemLevel.allCases), setting: .problemLevel,
                         hint: "Which findings from the solver and circuit checks are listed. Warnings hides notes; Errors hides warnings too.",
                         words: "warnings errors diagnostics checks erc") { $0.title },
                segments("Scope history", $settings.scopeSamples, [300, 600, 1200, 3000], setting: .scopeSamples,
                         hint: "How many readings the oscilloscope keeps to scroll back through.",
                         words: "oscilloscope instrument record samples") { "\($0)" },
            ]),
        ]
    }

    // MARK: - PCB

    private var boardGroups: [SettingGroup] {
        [
            SettingGroup(title: "Copper", items: [
                SettingItem("Board rules preview", words: "pcb track via clearance") {
                    PCBRulesPreview(rules: settings.pcbRules)
                        .frame(height: 130)
                        .clipShape(.rect(cornerRadius: SettingsMetrics.previewRadius, style: .continuous))
                        .padding(8)
                },
                millimetres("Track width", $settings.pcbTrackWidth, PCBRules.trackWidths, .pcbTrackWidth,
                            "Width of tracks you route and the auto-router lays. Existing tracks keep theirs."),
                millimetres("Clearance", $settings.pcbClearance, PCBRules.clearances, .pcbClearance,
                            "The closest copper of different nets may come. The board check and auto-router use it."),
                millimetres("Via size", $settings.pcbViaDiameter, PCBRules.viaDiameters, .pcbViaDiameter,
                            "Outside diameter of new vias."),
                millimetres("Via hole", $settings.pcbViaDrill, PCBRules.viaDrills, .pcbViaDrill,
                            "Drill of new vias. Kept small enough to leave a ring of copper."),
            ]),
        ]
    }

    private func millimetres(
        _ title: String, _ value: Binding<Double>, _ values: [Double], _ setting: SyncedSetting, _ hint: String
    ) -> SettingItem {
        SettingItem(title, words: "pcb board mm design rules", settings: [setting]) {
            menu(title, value, values, setting: setting, hint: hint) { "\($0.formatted()) mm" }
        }
    }

    // MARK: - Appearance

    private var appearanceGroups: [SettingGroup] {
        [
            SettingGroup(title: "Colours", items: [
                visual("Canvas theme", setting: .themePreset,
                       hint: "Colours of the circuit canvas. Some themes are only dark or only light, whatever the appearance.",
                       words: "color dark light") {
                    VisualPicker(values: Array(CanvasThemePreset.allCases), selection: $settings.themePreset,
                                 columns: 3, title: \.displayName) { preset in
                        ThemeThumbnail(theme: canvasTheme(preset))
                    }
                },
                visual("Appearance", setting: .theme, hint: "Light or dark windows and controls. System follows your Mac.",
                       words: "dark mode light interface") {
                    VisualPicker(values: [ThemeChoice.system, .light, .dark], selection: $settings.theme,
                                 columns: 3, title: { $0 == .system ? "System" : $0 == .dark ? "Dark" : "Light" }) { choice in
                        InterfaceThumbnail(choice: choice)
                    }
                },
            ]),
            SettingGroup(title: "Parts", items: [
                visual("Part drawing", setting: .renderStyle,
                       hint: "Physical draws parts as they look. Schematic draws circuit symbols.",
                       words: "component rendering schematic physical symbols") {
                    VisualPicker(values: Array(ComponentRenderStyle.allCases), selection: $settings.renderStyle,
                                 columns: 2, title: \.displayName) { style in
                        RenderStyleThumbnail(style: style, theme: canvasTheme(settings.themePreset))
                    }
                },
                visual("Breadboard colour", setting: .breadboardFinish,
                       hint: "Recolours the boards on the canvas and applies to new ones. Change a single board in the Inspector.",
                       words: "finish color") {
                    VisualPicker(values: StudioSettings.finishes, selection: $settings.breadboardFinish,
                                 columns: 3, title: { $0 }) { finish in
                        FinishThumbnail(finish: finish)
                    }
                },
            ]),
        ]
    }

    // MARK: - Export

    private var exportGroups: [SettingGroup] {
        [
            SettingGroup(title: "Pictures", items: [
                segments("Colours", $settings.exportAppearance, Array(ExportAppearance.allCases), setting: .exportAppearance,
                         hint: "Light is best for printing on white paper.", words: "export light dark print") { $0.title },
                segments("PNG size", $settings.exportScale, [1, 2, 3, 4], setting: .exportScale,
                         hint: "2× is sharp on Retina displays; larger makes bigger files.", words: "export scale resolution") { "\($0)×" },
                toggle("Include the grid", $settings.exportIncludesGrid, setting: .exportGrid,
                       hint: "Draws the grid in exported pictures, if the canvas is showing it.", words: "export"),
                toggle("Include simulation results", $settings.exportIncludesSimulation, setting: .exportSimulation,
                       hint: "Keeps lit LEDs and voltage colours in exported pictures.", words: "export overlays"),
                toggle("Show the file in Finder afterwards", $settings.revealExports, setting: .revealExports,
                       hint: "Opens the folder with the exported file selected.", words: "export reveal"),
            ]),
            SettingGroup(title: "Parts list", items: [
                segments("File type", $settings.bomFormat, Array(BOMFormat.allCases), setting: .bomFormat,
                         hint: "Markdown for documents, CSV for spreadsheets.", words: "bom bill of materials export") { $0.title },
            ]),
        ]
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

    private var aiGroups: [SettingGroup] {
        var model = [SettingItem("Model", words: "assistant claude codex ollama gpt") {
            VStack(spacing: 0) {
                menu(
                    "Model",
                    modelChoice,
                    modelChoices,
                    hint: ai.provider.isCLI
                        ? "Pick a model for \(ai.provider.shortName), use CLI Default, or choose Custom… to enter any model ID."
                        : "Installed Ollama models are loaded automatically when Ollama is running. Choose Custom… to enter any model name."
                ) { label(for: $0) }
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
                    .padding(.horizontal, 8)
                }
            }
        }]
        if modelChoice.wrappedValue == .custom {
            model.append(SettingItem("Custom model") {
                field("Custom model", hint: "Type any model alias or exact model ID accepted by \(ai.provider.shortName).") {
                    TextField("Custom model", text: aiValue(\.model),
                              prompt: Text(models.first?.id ?? "Model ID"))
                }
            })
        }
        if !efforts.isEmpty {
            model.append(SettingItem("Reasoning effort", words: "thinking") {
                menu(
                    "Reasoning effort",
                    aiValue(\.effort),
                    // Antigravity has no unnamed default: each level is its own model.
                    ai.provider == .antigravity ? efforts : [""] + efforts,
                    hint: "How long the model thinks before answering. Higher is slower and uses more of your allowance."
                ) { AIModelCatalog.title(effort: $0) }
            })
        }

        var connection: [SettingItem] = []
        if ai.provider.isCLI {
            connection.append(SettingItem("Custom CLI path", words: "command line location") {
                field("Custom CLI path", hint: "Only needed if “\(ai.provider.executableName)” is installed somewhere unusual. Leave blank to find it automatically.") {
                    TextField("Custom CLI path", text: aiValue(\.cliPath), prompt: Text("Automatic"))
                }
            })
        } else {
            connection.append(SettingItem("Base URL", words: "server address") {
                field("Base URL", hint: "Address of the OpenAI-compatible API, usually ending in /v1. Ollama's default is \(AISettings.defaultBaseURL).") {
                    TextField("Base URL", text: aiValue(\.customBaseURL), prompt: Text(AISettings.defaultBaseURL))
                }
            })
            connection.append(SettingItem("API key", words: "password token") {
                field("API key", hint: "Optional. Only needed if your server asks for one.") {
                    SecureField("API key", text: aiValue(\.apiKey), prompt: Text("Optional"))
                }
            })
        }

        return [
            SettingGroup(title: "Assistant", items: [
                SettingItem("Assistant", words: "ai provider claude codex antigravity ollama") {
                    VStack(spacing: 8) {
                        ForEach(AIProvider.allCases, id: \.self) { providerRow($0) }
                    }
                    .padding(8)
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
                },
                SettingItem("Share the circuit", words: "privacy send context assistant") {
                    LuminareToggle(isOn: aiValue(\.includeCircuitContext)) {
                        label("Share the circuit", "Send the open circuit with your messages.")
                    }
                },
            ]),
            SettingGroup(title: "Model", items: model),
            SettingGroup(title: "Connection", items: connection),
        ]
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

    // MARK: - Rows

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
        // A theme with one appearance keeps it; the others follow this window.
        let dark = preset.forcesDarkAppearance ?? (colorScheme == .dark)
        return CanvasTheme.current(
            for: NSAppearance(named: dark ? .darkAqua : .aqua),
            accentHex: preset.accentHex,
            themePreset: preset
        )
    }

    private func info(_ hint: String) -> some View {
        LuminareToolTip {
            Text(hint)
                .frame(maxWidth: 260, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            SFGiantSymbolView(name: "info.circle", size: StudioMetrics.controlIconSize)
        }
        .accessibilityLabel(hint)
    }

    private func label(_ title: String, _ hint: String, setting: SyncedSetting? = nil) -> some View {
        HStack(spacing: 5) {
            Text(title)
            info(hint)
            if let setting { syncBadge(title, setting) }
        }
    }

    private func syncBadge(_ title: String, _ setting: SyncedSetting) -> some View {
        SyncOverrideBadge(
            title: title,
            isOverridden: settings.isLocallyOverridden(setting),
            isCloudAvailable: settings.syncedStore.status == .active
        ) {
            settings.setLocalOverride($0, for: setting)
        }
    }

    private func badge(_ text: String, on: Bool) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(on ? Color.green : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background((on ? Color.green : Color.gray).opacity(0.15), in: .capsule)
    }

    private func toggle(
        _ title: String, _ isOn: Binding<Bool>, setting: SyncedSetting, hint: String, words: String = ""
    ) -> SettingItem {
        SettingItem(title, words: "\(words) \(hint)", settings: [setting]) {
            LuminareToggle(isOn: isOn) { label(title, hint, setting: setting) }
        }
    }

    private func segments<Value: Hashable>(
        _ title: String, _ selection: Binding<Value>, _ values: [Value], setting: SyncedSetting, hint: String,
        words: String = "", disabled: Bool = false, _ name: @escaping (Value) -> String
    ) -> SettingItem {
        SettingItem(title, words: "\(words) \(hint) \(values.map(name).joined(separator: " "))", settings: [setting]) {
            HStack(spacing: 12) {
                label(title, hint, setting: setting)
                Spacer(minLength: 8)
                GlassSegments(values: values, selection: selection, title: name, label: title)
                    .fixedSize()
                    .disabled(disabled)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
        }
    }

    /// A segmented control for the right-hand side of a preview row.
    private func choice<Value: Hashable>(
        _ selection: Binding<Value>, _ values: [Value], _ title: String, setting: SyncedSetting,
        _ name: @escaping (Value) -> String
    ) -> some View {
        GlassSegments(values: values, selection: selection, title: name, label: title)
            .fixedSize()
    }

    private func onOff(_ isOn: Binding<Bool>, _ title: String, setting: SyncedSetting) -> some View {
        GlassSegments(values: [true, false], selection: isOn, title: { $0 ? "On" : "Off" }, label: title)
            .fixedSize()
    }

    /// A live picture on the left, the choices beside it.
    private func preview(
        _ title: String, _ caption: String, words: String = "", settings shown: [SyncedSetting],
        @ViewBuilder picture: () -> some View, @ViewBuilder control: () -> some View
    ) -> SettingItem {
        let picture = picture()
        let control = control()
        return SettingItem(title, words: "\(words) \(caption)", settings: shown) {
            HStack(alignment: .center, spacing: 14) {
                PreviewBox { picture }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        Text(title).fontWeight(.medium)
                        if let setting = shown.first { syncBadge(title, setting) }
                    }
                    Text(caption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    control
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
        }
    }

    /// An on/off setting whose picture is the canvas drawing it, with the difference outlined.
    private func canvasToggle(
        _ title: String, _ caption: String, _ isOn: Binding<Bool>, _ setting: SyncedSetting,
        scene: CanvasPreviewScene, words: String, toggled: @escaping (inout CanvasDisplayOptions) -> Void
    ) -> SettingItem {
        preview(title, caption, words: words, settings: [setting]) {
            CanvasSettingPreview(scene: scene, options: settings.canvasOptions, isOn: isOn.wrappedValue, toggled: toggled)
        } control: {
            onOff(isOn, title, setting: setting)
        }
    }

    private func visual(
        _ title: String, setting: SyncedSetting, hint: String, words: String = "",
        @ViewBuilder content: () -> some View
    ) -> SettingItem {
        let content = content()
        return SettingItem(title, words: "\(words) \(hint)", settings: [setting]) {
            VStack(alignment: .leading, spacing: 8) {
                label(title, hint, setting: setting)
                content
            }
            .padding(8)
        }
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
        hint: String,
        words: String = ""
    ) -> SettingItem {
        // Rounding here keeps the track free of tick marks.
        let rounded = Binding(
            get: { value.wrappedValue },
            set: { value.wrappedValue = ($0 / step).rounded() * step }
        )
        return SettingItem(title, words: "\(words) \(hint)", settings: [setting]) {
            LuminareSlider(
                value: rounded,
                in: range,
                format: .number.precision(.fractionLength(0...2)),
                suffix: Text(suffix)
            ) {
                label(title, hint, setting: setting)
            }
        }
    }

    /// The slider of a preview row, whose title is already beside the picture.
    private func compactSlider(
        _ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double,
        _ text: (Double) -> String
    ) -> some View {
        HStack(spacing: 10) {
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 / step).rounded() * step }),
                   in: range) { Text(title) }
                .labelsHidden()
            Text(text(value.wrappedValue))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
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
