import AppKit
import CircuitCanvas
import CircuitCore
import Combine

// MARK: - Setting Choices

public protocol SettingChoice: RawRepresentable, CaseIterable, Identifiable, Hashable where RawValue == String {
    var title: String { get }
}

extension SettingChoice {
    public var id: String { rawValue }
}

public enum StartupCircuit: String, SettingChoice {
    case breadboardLED, blankBreadboard, raspberryPiGPIO, rcCharging, emptyCanvas

    public var title: String {
        switch self {
        case .breadboardLED:   return "Breadboard LED"
        case .blankBreadboard: return "Blank Breadboard"
        case .raspberryPiGPIO: return "Raspberry Pi GPIO"
        case .rcCharging:      return "RC Charging"
        case .emptyCanvas:     return "Empty Canvas"
        }
    }

    func makeDocument() -> CircuitDocument {
        switch self {
        case .breadboardLED:   return TemplateLibrary.makeBreadboardLED()
        case .blankBreadboard: return TemplateLibrary.makeBlankBreadboard()
        case .raspberryPiGPIO: return TemplateLibrary.makeRaspberryPiBreadboard()
        case .rcCharging:      return TemplateLibrary.makeRCCharging()
        case .emptyCanvas:     return CircuitDocument()
        }
    }
}

public enum ThemeChoice: String, SettingChoice {
    case system, dark, light

    public var title: String {
        switch self {
        case .system: return "System"
        case .dark:   return "Dark Blueprint"
        case .light:  return "Light Schematic"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .dark:   return NSAppearance(named: .darkAqua)
        case .light:  return NSAppearance(named: .aqua)
        }
    }

    var canvasOverride: CanvasAppearanceOverride {
        switch self {
        case .system: return .system
        case .dark:   return .dark
        case .light:  return .light
        }
    }
}

public enum AccentChoice: String, SettingChoice {
    case xcodeBlue = "007AFF"
    case electricCyan = "00B4D8"
    case indigo = "5856D6"
    case emerald = "34C759"

    public var title: String {
        switch self {
        case .xcodeBlue:    return "Xcode Blue"
        case .electricCyan: return "Electric Cyan"
        case .indigo:       return "Indigo"
        case .emerald:      return "Emerald"
        }
    }

    var color: NSColor {
        let value = UInt32(rawValue, radix: 16) ?? 0x007AFF
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

public enum BOMFormat: String, SettingChoice {
    case markdown, csv

    public var title: String { self == .markdown ? "Markdown" : "CSV" }
}

// MARK: - Settings Store

/// Every user preference, persisted in `UserDefaults`. Views observe this object and
/// `StudioViewModel` mirrors it into the canvas and simulator.
@MainActor
public final class StudioSettings: ObservableObject {
    public static let shared = StudioSettings()

    public static let leftWidthRange: ClosedRange<Double> = 210...360
    public static let rightWidthRange: ClosedRange<Double> = 250...380
    static let finishes = ["Classic Ivory", "Slate Dark", "Translucent Blue"]

    private static let prefix = "studio."
    private let defaults: UserDefaults
    private var isResetting = false

    // General
    @Published public var startupCircuit: StartupCircuit { didSet { save(startupCircuit.rawValue, "startupCircuit") } }
    @Published public var defaultStartInSimulateMode: Bool { didSet { save(defaultStartInSimulateMode, "startInSimulate") } }
    @Published public var confirmBreadboardDelete: Bool { didSet { save(confirmBreadboardDelete, "confirmBreadboardDelete") } }
    @Published public var showToasts: Bool { didSet { save(showToasts, "showToasts") } }
    @Published public var zoomToFitOnLoad: Bool { didSet { save(zoomToFitOnLoad, "zoomToFitOnLoad") } }

    // Canvas & Grid
    @Published public var gridStyle: CanvasGridStyle { didSet { save(gridStyle.rawValue, "gridStyle") } }
    @Published public var majorGridInterval: Int { didSet { save(majorGridInterval, "majorGridInterval") } }
    @Published public var snapToGrid: Bool { didSet { save(snapToGrid, "snapToGrid") } }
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

    // Simulation
    @Published public var simulationRate: Int { didSet { save(simulationRate, "simulationRate") } }
    @Published public var defaultSimulationSpeed: Double { didSet { save(defaultSimulationSpeed, "simulationSpeed") } }
    @Published public var showCurrentFlow: Bool { didSet { save(showCurrentFlow, "showCurrentFlow") } }
    @Published public var currentFlowSpeed: Double { didSet { save(currentFlowSpeed, "currentFlowSpeed") } }
    @Published public var showVoltageColors: Bool { didSet { save(showVoltageColors, "showVoltageColors") } }
    @Published public var showOvercurrentWarnings: Bool { didSet { save(showOvercurrentWarnings, "overcurrentWarnings") } }
    @Published public var scopeHistoryDepth: Int { didSet { save(scopeHistoryDepth, "scopeDepth") } }

    // Appearance
    @Published public var theme: ThemeChoice { didSet { save(theme.rawValue, "theme") } }
    @Published public var accent: AccentChoice { didSet { save(accent.rawValue, "accent") } }
    @Published public var breadboardFinish: String { didSet { save(breadboardFinish, "breadboardFinish") } }
    @Published public var renderStyle: ComponentRenderStyle { didSet { save(renderStyle.rawValue, "renderStyle") } }
    @Published public var leftSidebarWidth: Double { didSet { save(leftSidebarWidth, "leftWidth") } }
    @Published public var rightSidebarWidth: Double { didSet { save(rightSidebarWidth, "rightWidth") } }

    // Export
    @Published public var exportScale: Int { didSet { save(exportScale, "exportScale") } }
    @Published public var exportIncludesGrid: Bool { didSet { save(exportIncludesGrid, "exportGrid") } }
    @Published public var exportIncludesSimulation: Bool { didSet { save(exportIncludesSimulation, "exportSimulation") } }
    @Published public var bomFormat: BOMFormat { didSet { save(bomFormat.rawValue, "bomFormat") } }

    public var accentColor: NSColor { accent.color }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        func value<T>(_ key: String, _ fallback: T) -> T {
            defaults.object(forKey: Self.prefix + key) as? T ?? fallback
        }
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            defaults.string(forKey: Self.prefix + key).flatMap(T.init(rawValue:)) ?? fallback
        }

        startupCircuit = choice("startupCircuit", .breadboardLED)
        defaultStartInSimulateMode = value("startInSimulate", false)
        confirmBreadboardDelete = value("confirmBreadboardDelete", true)
        showToasts = value("showToasts", true)
        zoomToFitOnLoad = value("zoomToFitOnLoad", true)

        gridStyle = choice("gridStyle", .blueprintLines)
        majorGridInterval = value("majorGridInterval", 5)
        snapToGrid = value("snapToGrid", true)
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

        simulationRate = value("simulationRate", 30)
        defaultSimulationSpeed = value("simulationSpeed", 1.0)
        showCurrentFlow = value("showCurrentFlow", true)
        currentFlowSpeed = value("currentFlowSpeed", 1.0)
        showVoltageColors = value("showVoltageColors", false)
        showOvercurrentWarnings = value("overcurrentWarnings", true)
        scopeHistoryDepth = value("scopeDepth", 400)

        theme = choice("theme", .system)
        accent = choice("accent", .xcodeBlue)
        breadboardFinish = value("breadboardFinish", Self.finishes[0])
        renderStyle = choice("renderStyle", .physical)
        leftSidebarWidth = value("leftWidth", 252.0)
        rightSidebarWidth = value("rightWidth", 290.0)

        exportScale = value("exportScale", 2)
        exportIncludesGrid = value("exportGrid", true)
        exportIncludesSimulation = value("exportSimulation", true)
        bomFormat = choice("bomFormat", .markdown)
    }

    private func save(_ value: Any, _ key: String) {
        guard !isResetting else { return }
        defaults.set(value, forKey: Self.prefix + key)
    }

    public func resetToDefaults() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.prefix) {
            defaults.removeObject(forKey: key)
        }
        // A fresh instance reads only fallbacks now that the keys are gone.
        let fresh = StudioSettings(defaults: defaults)
        isResetting = true
        defer { isResetting = false }

        startupCircuit = fresh.startupCircuit
        defaultStartInSimulateMode = fresh.defaultStartInSimulateMode
        confirmBreadboardDelete = fresh.confirmBreadboardDelete
        showToasts = fresh.showToasts
        zoomToFitOnLoad = fresh.zoomToFitOnLoad
        gridStyle = fresh.gridStyle
        majorGridInterval = fresh.majorGridInterval
        snapToGrid = fresh.snapToGrid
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
        simulationRate = fresh.simulationRate
        defaultSimulationSpeed = fresh.defaultSimulationSpeed
        showCurrentFlow = fresh.showCurrentFlow
        currentFlowSpeed = fresh.currentFlowSpeed
        showVoltageColors = fresh.showVoltageColors
        showOvercurrentWarnings = fresh.showOvercurrentWarnings
        scopeHistoryDepth = fresh.scopeHistoryDepth
        theme = fresh.theme
        accent = fresh.accent
        breadboardFinish = fresh.breadboardFinish
        renderStyle = fresh.renderStyle
        leftSidebarWidth = fresh.leftSidebarWidth
        rightSidebarWidth = fresh.rightSidebarWidth
        exportScale = fresh.exportScale
        exportIncludesGrid = fresh.exportIncludesGrid
        exportIncludesSimulation = fresh.exportIncludesSimulation
        bomFormat = fresh.bomFormat
    }
}
