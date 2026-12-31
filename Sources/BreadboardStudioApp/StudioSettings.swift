#if os(macOS)
import AppKit
#else
import Foundation
#endif
import CircuitCanvas
import CircuitCore
import CircuitEngine
import CircuitSync
import Combine

// MARK: - Setting Choices

public protocol SettingChoice: RawRepresentable, CaseIterable, Identifiable, Hashable where RawValue == String {
    var title: String { get }
}

extension SettingChoice {
    public var id: String { rawValue }
}

public enum ThemeChoice: String, SettingChoice, Sendable {
    case system, dark, light

    public var title: String {
        switch self {
        case .system: return "System"
        case .dark:   return "Dark Blueprint"
        case .light:  return "Light Schematic"
        }
    }

#if os(macOS)
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .dark:   return NSAppearance(named: .darkAqua)
        case .light:  return NSAppearance(named: .aqua)
        }
    }
#endif

    var canvasOverride: CanvasAppearanceOverride {
        switch self {
        case .system: return .system
        case .dark:   return .dark
        case .light:  return .light
        }
    }
}

extension IntegrationMethod: SettingChoice {
    public var id: String { rawValue }
    public var title: String { self == .trapezoidal ? "Accurate" : "Damped" }
}
extension LaunchBehavior: SettingChoice { public var id: String { rawValue } }
extension NewDocumentKind: SettingChoice { public var id: String { rawValue } }
extension BoxSelectionRule: SettingChoice { public var id: String { rawValue } }
extension SimulationAccuracy: SettingChoice { public var id: String { rawValue } }
extension ProblemLevel: SettingChoice { public var id: String { rawValue } }
extension ExportAppearance: SettingChoice { public var id: String { rawValue } }

public enum BOMFormat: String, SettingChoice, Sendable {
    case markdown, csv

    public var title: String { self == .markdown ? "Markdown" : "CSV" }
}

// MARK: - Synced Settings

/// Each user-facing setting that syncs through iCloud and can be overridden on this device.
public enum SyncedSetting: String, CaseIterable, Sendable {
    case confirmBreadboardDelete, showToasts, zoomToFitOnLoad
    case gridStyle, gridOpacity, majorGridInterval, crosshairStyle, snapToGrid, allowFreeForm, showMiniMap
    case showPinLabels, showDesignators, showValues, showTooltips, highlightNet
    case zoomSensitivity, invertScrollZoom
    case autoWire, routingStyle, wireColor, wireThickness
    case routingMode, crossingStyle, cornerStyle, junctionDots, currentDirection
    case defaultLengthUnit, defaultGridSpacing
    case simulationSpeed, showCurrentFlow, currentFlowSpeed, showVoltageColors
    case themePreset, theme, breadboardFinish, renderStyle
    case exportScale, exportGrid, exportSimulation, bomFormat
    case launchBehavior, newDocumentKind, newBoardKind, autosave, autosaveInterval, undoDepth, toastDuration
    case mouseWheelZooms, boxSelection, hapticFeedback, wireToolStaysActive
    case simulationAccuracy, integrationMethod, ambientTemperature, pauseInBackground, problemLevel, scopeSamples
    case pcbTrackWidth, pcbClearance, pcbViaDiameter, pcbViaDrill, exportAppearance, revealExports
    case favoriteComponentIDs

    /// The persisted keys behind this setting.
    public var keys: [String] {
        switch self {
        case .crosshairStyle: return ["studio.showFullCrosshair", "studio.crosshairMode"]
        default:              return ["studio." + rawValue]
        }
    }
}

// MARK: - Settings Store

/// Every user preference, persisted in `UserDefaults`. Views observe this object and
/// `StudioViewModel` mirrors it into the canvas and simulator.
@MainActor
public final class StudioSettings: ObservableObject {
    public static let shared = StudioSettings()

    public static let leftWidthRange: ClosedRange<Double> = 210...360
    public static let rightWidthRange: ClosedRange<Double> = 250...380
    public static let gridOpacityRange: ClosedRange<Double> = 0.0...1.0
    static let finishes = ["Classic Ivory", "Slate Dark", "Translucent Blue"]

    public static func clampGridOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(gridOpacityRange.upperBound, max(gridOpacityRange.lowerBound, value))
    }

    private static let prefix = "studio."
    let defaults: UserDefaults
    public let syncedStore: SyncedSettingsStore
    private var isResetting = false
    private var remoteSyncObserver: NSObjectProtocol?

    // General
    @Published public var confirmBreadboardDelete: Bool { didSet { save(confirmBreadboardDelete, "confirmBreadboardDelete") } }
    @Published public var showToasts: Bool { didSet { save(showToasts, "showToasts") } }
    @Published public var zoomToFitOnLoad: Bool { didSet { save(zoomToFitOnLoad, "zoomToFitOnLoad") } }

    // Canvas & Grid
    @Published public var gridStyle: CanvasGridStyle { didSet { save(gridStyle.rawValue, "gridStyle") } }
    @Published public var gridOpacity: Double {
        didSet {
            let clamped = Self.clampGridOpacity(gridOpacity)
            if clamped != gridOpacity {
                gridOpacity = clamped
                return
            }
            save(clamped, "gridOpacity")
        }
    }
    @Published public var majorGridInterval: Int { didSet { save(majorGridInterval, "majorGridInterval") } }
    @Published public var snapToGrid: Bool { didSet { save(snapToGrid, "snapToGrid") } }
    @Published public var allowFreeFormPlacement: Bool { didSet { save(allowFreeFormPlacement, "allowFreeForm") } }
    @Published public var showMiniMap: Bool { didSet { save(showMiniMap, "showMiniMap") } }
    @Published public var showFullCrosshair: Bool { didSet { save(showFullCrosshair, "showFullCrosshair") } }
    @Published public var showPinLabels: Bool { didSet { save(showPinLabels, "showPinLabels") } }
    @Published public var showReferenceDesignators: Bool { didSet { save(showReferenceDesignators, "showDesignators") } }
    @Published public var showComponentValues: Bool { didSet { save(showComponentValues, "showValues") } }
    @Published public var showHoverTooltips: Bool { didSet { save(showHoverTooltips, "showTooltips") } }
    @Published public var highlightConnectedNet: Bool { didSet { save(highlightConnectedNet, "highlightNet") } }
    @Published public var zoomSensitivity: Double { didSet { save(zoomSensitivity, "zoomSensitivity") } }
    @Published public var invertScrollZoom: Bool { didSet { save(invertScrollZoom, "invertScrollZoom") } }

    // Wiring
    @Published public var autoWireOnNodeClick: Bool { didSet { save(autoWireOnNodeClick, "autoWire") } }
    @Published public var wireRoutingStyle: WireRoutingStyle { didSet { save(wireRoutingStyle.rawValue, "routingStyle") } }
    @Published public var wireColor: WireColor { didSet { save(wireColor.rawValue, "wireColor") } }
    @Published public var wireThickness: Double { didSet { save(wireThickness, "wireThickness") } }

    @Published public var wireRoutingMode: WireRoutingMode { didSet { save(wireRoutingMode.rawValue, "routingMode") } }
    @Published public var wireCrossingStyle: WireCrossingStyle { didSet { save(wireCrossingStyle.rawValue, "crossingStyle") } }
    @Published public var wireCornerStyle: WireCornerStyle { didSet { save(wireCornerStyle.rawValue, "cornerStyle") } }
    @Published public var junctionDotSize: JunctionDotSize { didSet { save(junctionDotSize.rawValue, "junctionDots") } }
    public var wireAppearance: WireAppearance {
        WireAppearance(crossing: wireCrossingStyle, corner: wireCornerStyle, junction: junctionDotSize)
    }

    // New documents
    @Published public var defaultLengthUnit: LengthUnit { didSet { save(defaultLengthUnit.rawValue, "defaultLengthUnit") } }
    /// Millimetres one grid square stands for in a new document.
    @Published public var defaultGridSpacing: Double { didSet { save(defaultGridSpacing, "defaultGridSpacing") } }
    public var newDocumentUnits: DocumentUnits {
        DocumentUnits(unit: defaultLengthUnit, millimetresPerSquare: defaultGridSpacing)
    }

    // Simulation
    @Published public var currentDirection: CurrentDirection { didSet { save(currentDirection.rawValue, "currentDirection") } }
    @Published public var defaultSimulationSpeed: Double { didSet { save(defaultSimulationSpeed, "simulationSpeed") } }
    @Published public var showCurrentFlow: Bool { didSet { save(showCurrentFlow, "showCurrentFlow") } }
    @Published public var currentFlowSpeed: Double { didSet { save(currentFlowSpeed, "currentFlowSpeed") } }
    @Published public var showVoltageColors: Bool { didSet { save(showVoltageColors, "showVoltageColors") } }

    // Network. Kept out of iCloud sync: it is a choice about this device's network.
    @Published public var liveLANSync: Bool {
        didSet { if !isResetting { defaults.set(liveLANSync, forKey: Self.liveLANSyncKey) } }
    }
    private static let liveLANSyncKey = prefix + "liveLANSync"

    // Appearance
    @Published public var themePreset: CanvasThemePreset { didSet { save(themePreset.rawValue, "themePreset") } }
    @Published public var theme: ThemeChoice { didSet { save(theme.rawValue, "theme") } }
    @Published public var breadboardFinish: String { didSet { save(breadboardFinish, "breadboardFinish") } }
    @Published public var renderStyle: ComponentRenderStyle { didSet { save(renderStyle.rawValue, "renderStyle") } }
    @Published public var leftSidebarWidth: Double {
        didSet {
            let minimum = Self.leftWidthRange.lowerBound
            if leftSidebarWidth < minimum {
                leftSidebarWidth = minimum
            }
            save(leftSidebarWidth, "leftWidth")
        }
    }
    @Published public var rightSidebarWidth: Double {
        didSet {
            let minimum = Self.rightWidthRange.lowerBound
            if rightSidebarWidth < minimum {
                rightSidebarWidth = minimum
            }
            save(rightSidebarWidth, "rightWidth")
        }
    }

    // Export
    @Published public var exportScale: Int { didSet { save(exportScale, "exportScale") } }
    @Published public var exportIncludesGrid: Bool { didSet { save(exportIncludesGrid, "exportGrid") } }
    @Published public var exportIncludesSimulation: Bool { didSet { save(exportIncludesSimulation, "exportSimulation") } }
    @Published public var bomFormat: BOMFormat { didSet { save(bomFormat.rawValue, "bomFormat") } }

    // Startup, saving, input, simulation, board and export preferences
    @Published public var launchBehavior: LaunchBehavior { didSet { save(launchBehavior.rawValue, "launchBehavior") } }
    @Published public var newDocumentKind: NewDocumentKind { didSet { save(newDocumentKind.rawValue, "newDocumentKind") } }
    @Published public var newBreadboardKind: BreadboardKind { didSet { save(newBreadboardKind.rawValue, "newBoardKind") } }
    @Published public var autosave: Bool { didSet { save(autosave, "autosave") } }
    @Published public var autosaveInterval: Double { didSet { save(autosaveInterval, "autosaveInterval") } }
    @Published public var undoDepth: Int { didSet { save(undoDepth, "undoDepth") } }
    @Published public var toastDuration: Double { didSet { save(toastDuration, "toastDuration") } }
    @Published public var mouseWheelZooms: Bool { didSet { save(mouseWheelZooms, "mouseWheelZooms") } }
    @Published public var boxSelection: BoxSelectionRule { didSet { save(boxSelection.rawValue, "boxSelection") } }
    @Published public var hapticFeedback: Bool { didSet { save(hapticFeedback, "hapticFeedback") } }
    @Published public var wireToolStaysActive: Bool { didSet { save(wireToolStaysActive, "wireToolStaysActive") } }
    @Published public var simulationAccuracy: SimulationAccuracy { didSet { save(simulationAccuracy.rawValue, "simulationAccuracy") } }
    @Published public var integrationMethod: IntegrationMethod { didSet { save(integrationMethod.rawValue, "integrationMethod") } }
    @Published public var ambientTemperature: Double { didSet { save(ambientTemperature, "ambientTemperature") } }
    @Published public var pauseInBackground: Bool { didSet { save(pauseInBackground, "pauseInBackground") } }
    @Published public var problemLevel: ProblemLevel { didSet { save(problemLevel.rawValue, "problemLevel") } }
    @Published public var scopeSamples: Int { didSet { save(scopeSamples, "scopeSamples") } }
    @Published public var pcbTrackWidth: Double { didSet { save(pcbTrackWidth, "pcbTrackWidth") } }
    @Published public var pcbClearance: Double { didSet { save(pcbClearance, "pcbClearance") } }
    @Published public var pcbViaDiameter: Double { didSet { save(pcbViaDiameter, "pcbViaDiameter") } }
    @Published public var pcbViaDrill: Double { didSet { save(pcbViaDrill, "pcbViaDrill") } }
    @Published public var exportAppearance: ExportAppearance { didSet { save(exportAppearance.rawValue, "exportAppearance") } }
    @Published public var revealExports: Bool { didSet { save(revealExports, "revealExports") } }
    public var pcbRules: PCBRules {
        PCBRules(trackWidthMM: pcbTrackWidth, clearanceMM: pcbClearance,
                 viaDiameterMM: pcbViaDiameter, viaDrillMM: pcbViaDrill)
    }
    public var simulationOptions: SimulationOptions {
        SimulationOptions(
            integration: integrationMethod,
            maximumSubsteps: simulationAccuracy.maximumSubsteps,
            ambientTemperatureC: ambientTemperature
        )
    }

    /// The name other devices see in Live Share. Empty means the Mac's own name. Never synced.
    @Published public var shareDeviceName: String {
        didSet { if !isResetting { defaults.set(shareDeviceName, forKey: DeviceIdentity.customNameKey) } }
    }

    /// What a canvas draws with, apart from the per-document simulation state and pointer guides.
    var canvasOptions: CanvasDisplayOptions {
        var options = CanvasDisplayOptions()
        options.showGrid = gridStyle != .hidden
        options.gridStyle = gridStyle
        options.gridOpacity = gridOpacity
        options.majorGridInterval = majorGridInterval
        options.snapToGrid = snapToGrid
        options.showCurrentFlow = showCurrentFlow
        options.showVoltageColors = showVoltageColors
        options.showPinLabels = showPinLabels
        options.showReferenceDesignators = showReferenceDesignators
        options.showComponentValues = showComponentValues
        options.showHoverTooltips = showHoverTooltips
        options.highlightConnectedNet = highlightConnectedNet
        options.zoomSensitivity = zoomSensitivity
        options.invertScrollZoom = invertScrollZoom
        options.autoWireOnNodeClick = autoWireOnNodeClick
        options.wireColor = wireColor
        options.wireRoutingStyle = wireRoutingStyle
        options.wireThickness = wireThickness
        options.routingMode = wireRoutingMode
        options.wireAppearance = wireAppearance
        options.currentDirection = currentDirection
        options.currentDotSpeed = currentFlowSpeed
        options.appearanceOverride = canvasOverride
        options.accentHex = accentHex
        options.themePreset = themePreset
        options.renderStyle = renderStyle
        options.showMiniMap = showMiniMap
        options.allowFreeFormPlacement = allowFreeFormPlacement
        options.mouseWheelZooms = mouseWheelZooms
        options.boxSelection = boxSelection
        options.hapticFeedback = hapticFeedback
        options.wireToolStaysActive = wireToolStaysActive
        options.pcbRules = pcbRules
        return options
    }

    /// Xcode Blue is the one accent, whatever the canvas theme.
    public var accentHex: String { "007AFF" }

#if os(macOS)
    public var accentColor: NSColor { NSColor(srgbRed: 0, green: 122 / 255, blue: 1, alpha: 1) }
#endif

    /// Themes designed for one appearance override the light/dark choice.
    var effectiveTheme: ThemeChoice {
        switch themePreset.forcesDarkAppearance {
        case true?:  return .dark
        case false?: return .light
        case nil:    return theme
        }
    }

#if os(macOS)
    var appearance: NSAppearance? { effectiveTheme.appearance }
#endif

    var canvasOverride: CanvasAppearanceOverride { effectiveTheme.canvasOverride }

    public init(defaults: UserDefaults = .standard, syncedStore: SyncedSettingsStore? = nil) {
        self.defaults = defaults
        let store = syncedStore ?? (defaults === UserDefaults.standard
            ? SyncedSettingsStore.shared
            : SyncedSettingsStore(defaults: defaults, observeSystemStore: false))
        self.syncedStore = store

        func value<T>(_ key: String, _ fallback: T) -> T {
            store.object(forKey: Self.prefix + key) as? T ?? fallback
        }
        func choice<T: RawRepresentable & Sendable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            store.string(forKey: Self.prefix + key).flatMap(T.init(rawValue:)) ?? fallback
        }

        confirmBreadboardDelete = value("confirmBreadboardDelete", true)
        showToasts = value("showToasts", true)
        zoomToFitOnLoad = value("zoomToFitOnLoad", true)

        gridStyle = choice("gridStyle", .blueprintLines)
        gridOpacity = Self.clampGridOpacity(value("gridOpacity", 1.0))
        majorGridInterval = value("majorGridInterval", 5)
        snapToGrid = value("snapToGrid", true)
        allowFreeFormPlacement = value("allowFreeForm", true)
        showMiniMap = value("showMiniMap", true)
        showFullCrosshair = value("showFullCrosshair", false)
        showPinLabels = value("showPinLabels", true)
        showReferenceDesignators = value("showDesignators", true)
        showComponentValues = value("showValues", true)
        showHoverTooltips = value("showTooltips", true)
        highlightConnectedNet = value("highlightNet", true)
        zoomSensitivity = value("zoomSensitivity", 1.0)
        invertScrollZoom = value("invertScrollZoom", false)

        autoWireOnNodeClick = value("autoWire", true)
        wireRoutingStyle = choice("routingStyle", .orthogonal)
        wireColor = choice("wireColor", .green)
        wireThickness = value("wireThickness", 2.6)
        wireRoutingMode = choice("routingMode", .direct)
        wireCrossingStyle = choice("crossingStyle", .plain)
        wireCornerStyle = choice("cornerStyle", .rounded)
        junctionDotSize = choice("junctionDots", .medium)
        currentDirection = choice("currentDirection", .conventional)
        defaultLengthUnit = choice("defaultLengthUnit", .millimetres)
        defaultGridSpacing = DocumentUnits.sanitised(value("defaultGridSpacing", DocumentUnits.pitchMillimetres))

        defaultSimulationSpeed = value("simulationSpeed", 1.0)
        showCurrentFlow = value("showCurrentFlow", true)
        currentFlowSpeed = value("currentFlowSpeed", 1.0)
        showVoltageColors = value("showVoltageColors", false)

        liveLANSync = defaults.object(forKey: Self.liveLANSyncKey) as? Bool ?? true

        themePreset = choice("themePreset", .xcodeBlue)
        theme = choice("theme", .system)
        breadboardFinish = value("breadboardFinish", Self.finishes[0])
        renderStyle = choice("renderStyle", .physical)
        // A width stored below the minimum would collapse the panel.
        leftSidebarWidth = max(Self.leftWidthRange.lowerBound, value("leftWidth", 252.0))
        rightSidebarWidth = max(Self.rightWidthRange.lowerBound, value("rightWidth", 290.0))

        exportScale = value("exportScale", 2)
        exportIncludesGrid = value("exportGrid", true)
        exportIncludesSimulation = value("exportSimulation", true)
        bomFormat = choice("bomFormat", .markdown)

        launchBehavior = choice("launchBehavior", .welcome)
        newDocumentKind = choice("newDocumentKind", .freeForm)
        newBreadboardKind = choice("newBoardKind", .half400)
        autosave = value("autosave", true)
        autosaveInterval = value("autosaveInterval", 30.0)
        undoDepth = value("undoDepth", 100)
        toastDuration = value("toastDuration", 2.2)
        mouseWheelZooms = value("mouseWheelZooms", false)
        boxSelection = choice("boxSelection", .touching)
        hapticFeedback = value("hapticFeedback", true)
        wireToolStaysActive = value("wireToolStaysActive", true)
        simulationAccuracy = choice("simulationAccuracy", .normal)
        integrationMethod = choice("integrationMethod", .trapezoidal)
        ambientTemperature = value("ambientTemperature", 25.0)
        pauseInBackground = value("pauseInBackground", false)
        problemLevel = choice("problemLevel", .all)
        scopeSamples = value("scopeSamples", 600)
        pcbTrackWidth = value("pcbTrackWidth", 0.4)
        pcbClearance = value("pcbClearance", 0.2)
        pcbViaDiameter = value("pcbViaDiameter", 0.8)
        pcbViaDrill = value("pcbViaDrill", 0.4)
        exportAppearance = choice("exportAppearance", .match)
        revealExports = value("revealExports", false)
        shareDeviceName = defaults.string(forKey: DeviceIdentity.customNameKey) ?? ""

        remoteSyncObserver = NotificationCenter.default.addObserver(
            forName: SyncedSettingsStore.didPullRemoteChangesNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadFromStore()
            }
        }
    }

    isolated deinit {
        if let remoteSyncObserver {
            NotificationCenter.default.removeObserver(remoteSyncObserver)
        }
    }

    // MARK: Local Overrides

    public func isLocallyOverridden(_ setting: SyncedSetting) -> Bool {
        setting.keys.contains(where: syncedStore.isLocallyOverridden)
    }

    public func setLocalOverride(_ overridden: Bool, for setting: SyncedSetting) {
        objectWillChange.send()
        syncedStore.setLocalOverride(overridden, forKeys: setting.keys)
    }

    public var overriddenSettingCount: Int {
        SyncedSetting.allCases.filter(isLocallyOverridden).count
    }

    public func resetAllLocalOverrides() {
        objectWillChange.send()
        syncedStore.resetAllLocalOverrides()
    }

    private func save(_ value: Any, _ key: String) {
        guard !isResetting else { return }
        syncedStore.set(value, forKey: Self.prefix + key)
    }

    /// Re-reads persisted values after a remote iCloud KVS pull without echoing writes back.
    public func reloadFromStore() {
        let fresh = StudioSettings(defaults: defaults, syncedStore: syncedStore)
        applyValues(from: fresh)
    }

    public func resetToDefaults() {
        // Overrides stay in place; an overridden setting resets on this device only.
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(Self.prefix) && key != SyncedSettingsStore.localOverrideKeysKey {
            syncedStore.removeObject(forKey: key)
        }
        // A fresh instance reads only fallbacks now that the keys are gone.
        let fresh = StudioSettings(defaults: defaults, syncedStore: syncedStore)
        applyValues(from: fresh)
    }

    private func applyValues(from fresh: StudioSettings) {
        isResetting = true
        defer { isResetting = false }

        confirmBreadboardDelete = fresh.confirmBreadboardDelete
        showToasts = fresh.showToasts
        zoomToFitOnLoad = fresh.zoomToFitOnLoad
        gridStyle = fresh.gridStyle
        gridOpacity = fresh.gridOpacity
        majorGridInterval = fresh.majorGridInterval
        snapToGrid = fresh.snapToGrid
        allowFreeFormPlacement = fresh.allowFreeFormPlacement
        showMiniMap = fresh.showMiniMap
        showFullCrosshair = fresh.showFullCrosshair
        showPinLabels = fresh.showPinLabels
        showReferenceDesignators = fresh.showReferenceDesignators
        showComponentValues = fresh.showComponentValues
        showHoverTooltips = fresh.showHoverTooltips
        highlightConnectedNet = fresh.highlightConnectedNet
        zoomSensitivity = fresh.zoomSensitivity
        invertScrollZoom = fresh.invertScrollZoom
        autoWireOnNodeClick = fresh.autoWireOnNodeClick
        wireRoutingStyle = fresh.wireRoutingStyle
        wireColor = fresh.wireColor
        wireThickness = fresh.wireThickness
        wireRoutingMode = fresh.wireRoutingMode
        wireCrossingStyle = fresh.wireCrossingStyle
        wireCornerStyle = fresh.wireCornerStyle
        junctionDotSize = fresh.junctionDotSize
        currentDirection = fresh.currentDirection
        defaultLengthUnit = fresh.defaultLengthUnit
        defaultGridSpacing = fresh.defaultGridSpacing
        defaultSimulationSpeed = fresh.defaultSimulationSpeed
        showCurrentFlow = fresh.showCurrentFlow
        currentFlowSpeed = fresh.currentFlowSpeed
        showVoltageColors = fresh.showVoltageColors
        liveLANSync = fresh.liveLANSync
        themePreset = fresh.themePreset
        theme = fresh.theme
        breadboardFinish = fresh.breadboardFinish
        renderStyle = fresh.renderStyle
        leftSidebarWidth = fresh.leftSidebarWidth
        rightSidebarWidth = fresh.rightSidebarWidth
        exportScale = fresh.exportScale
        exportIncludesGrid = fresh.exportIncludesGrid
        exportIncludesSimulation = fresh.exportIncludesSimulation
        bomFormat = fresh.bomFormat
        launchBehavior = fresh.launchBehavior
        newDocumentKind = fresh.newDocumentKind
        newBreadboardKind = fresh.newBreadboardKind
        autosave = fresh.autosave
        autosaveInterval = fresh.autosaveInterval
        undoDepth = fresh.undoDepth
        toastDuration = fresh.toastDuration
        mouseWheelZooms = fresh.mouseWheelZooms
        boxSelection = fresh.boxSelection
        hapticFeedback = fresh.hapticFeedback
        wireToolStaysActive = fresh.wireToolStaysActive
        simulationAccuracy = fresh.simulationAccuracy
        integrationMethod = fresh.integrationMethod
        ambientTemperature = fresh.ambientTemperature
        pauseInBackground = fresh.pauseInBackground
        problemLevel = fresh.problemLevel
        scopeSamples = fresh.scopeSamples
        pcbTrackWidth = fresh.pcbTrackWidth
        pcbClearance = fresh.pcbClearance
        pcbViaDiameter = fresh.pcbViaDiameter
        pcbViaDrill = fresh.pcbViaDrill
        exportAppearance = fresh.exportAppearance
        revealExports = fresh.revealExports
        shareDeviceName = fresh.shareDeviceName
    }

    /// Puts one page's settings back to how the app shipped, leaving every other one alone.
    public func reset(_ settings: [SyncedSetting]) {
        for setting in settings {
            for key in setting.keys { syncedStore.removeObject(forKey: key) }
        }
        reloadFromStore()
    }
}
