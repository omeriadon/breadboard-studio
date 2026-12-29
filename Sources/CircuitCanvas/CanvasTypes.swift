import AppKit
import CircuitCore
import CircuitEngine
import Foundation

// MARK: - Tool & Selection

public enum CanvasTool: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case select
    case wire
    case pan

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .select: return "Select"
        case .wire: return "Wire"
        case .pan: return "Pan"
        }
    }

    public var systemImage: String {
        switch self {
        case .select: return "cursorarrow"
        case .wire: return "point.topleft.down.curvedto.point.bottomright.up"
        case .pan: return "hand.raised"
        }
    }
}

public struct CanvasSelection: Equatable, Hashable, Sendable {
    public var componentIDs: Set<UUID>
    public var breadboardIDs: Set<UUID>
    public var wireIDs: Set<UUID>

    public init(
        componentIDs: Set<UUID> = [],
        breadboardIDs: Set<UUID> = [],
        wireIDs: Set<UUID> = []
    ) {
        self.componentIDs = componentIDs
        self.breadboardIDs = breadboardIDs
        self.wireIDs = wireIDs
    }

    public var isEmpty: Bool {
        componentIDs.isEmpty && breadboardIDs.isEmpty && wireIDs.isEmpty
    }

    public var totalCount: Int {
        componentIDs.count + breadboardIDs.count + wireIDs.count
    }

    public mutating func clear() {
        componentIDs.removeAll()
        breadboardIDs.removeAll()
        wireIDs.removeAll()
    }
}

// MARK: - Multimeter Probes

public enum MultimeterProbePlacementMode: String, Hashable, Sendable {
    case none
    case placingRed
    case placingBlack
}

public struct MultimeterProbes: Equatable, Sendable {
    public var redEndpoint: PinEndpoint?
    public var blackEndpoint: PinEndpoint?
    public var placementMode: MultimeterProbePlacementMode

    public init(
        redEndpoint: PinEndpoint? = nil,
        blackEndpoint: PinEndpoint? = nil,
        placementMode: MultimeterProbePlacementMode = .none
    ) {
        self.redEndpoint = redEndpoint
        self.blackEndpoint = blackEndpoint
        self.placementMode = placementMode
    }
}

// MARK: - Display Options

public enum CanvasGridStyle: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case dots
    case blueprintLines
    case crosshairs
    case hidden

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dots: return "Dots"
        case .blueprintLines: return "Blueprint Lines"
        case .crosshairs: return "Crosshairs"
        case .hidden: return "Hidden"
        }
    }
}

public enum CanvasAppearanceOverride: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case system
    case dark
    case light

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }
}

public enum ComponentRenderStyle: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case physical
    case schematic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .physical: return "Physical"
        case .schematic: return "Schematic"
        }
    }
}

public struct CanvasDisplayOptions: Equatable, Hashable, Sendable {
    public var showGrid: Bool
    public var snapToGrid: Bool
    public var showCurrentFlow: Bool
    public var showVoltageColors: Bool
    public var showPinLabels: Bool
    public var wireColor: WireColor
    public var wireRoutingStyle: WireRoutingStyle
    public var isSimulating: Bool = false
    public var gridStyle: CanvasGridStyle = .blueprintLines
    public var majorGridInterval: Int = 5
    public var showReferenceDesignators: Bool = true
    public var showComponentValues: Bool = true
    public var showHoverTooltips: Bool = true
    public var highlightConnectedNet: Bool = true
    public var wireThickness: Double = 2.6
    public var currentDotSpeed: Double = 1.0
    public var zoomSensitivity: Double = 1.0
    public var invertScrollZoom: Bool = false
    public var appearanceOverride: CanvasAppearanceOverride = .system
    public var accentHex: String = "007AFF"
    public var renderStyle: ComponentRenderStyle = .physical
    public var autoWireOnNodeClick: Bool = true
    public var showMiniMap: Bool = true
    public var showFullCrosshair: Bool = true

    public init(
        showGrid: Bool = true,
        snapToGrid: Bool = true,
        showCurrentFlow: Bool = true,
        showVoltageColors: Bool = false,
        showPinLabels: Bool = true,
        wireColor: WireColor = .green,
        wireRoutingStyle: WireRoutingStyle = .orthogonal,
        isSimulating: Bool = false,
        gridStyle: CanvasGridStyle = .blueprintLines,
        majorGridInterval: Int = 5,
        showReferenceDesignators: Bool = true,
        showComponentValues: Bool = true,
        showHoverTooltips: Bool = true,
        highlightConnectedNet: Bool = true,
        wireThickness: Double = 2.6,
        currentDotSpeed: Double = 1.0,
        zoomSensitivity: Double = 1.0,
        invertScrollZoom: Bool = false,
        appearanceOverride: CanvasAppearanceOverride = .system,
        accentHex: String = "007AFF",
        renderStyle: ComponentRenderStyle = .physical,
        autoWireOnNodeClick: Bool = true,
        showMiniMap: Bool = true,
        showFullCrosshair: Bool = true
    ) {
        self.showGrid = showGrid
        self.snapToGrid = snapToGrid
        self.showCurrentFlow = showCurrentFlow
        self.showVoltageColors = showVoltageColors
        self.showPinLabels = showPinLabels
        self.wireColor = wireColor
        self.wireRoutingStyle = wireRoutingStyle
        self.isSimulating = isSimulating
        self.gridStyle = gridStyle
        self.majorGridInterval = majorGridInterval
        self.showReferenceDesignators = showReferenceDesignators
        self.showComponentValues = showComponentValues
        self.showHoverTooltips = showHoverTooltips
        self.highlightConnectedNet = highlightConnectedNet
        self.wireThickness = wireThickness
        self.currentDotSpeed = currentDotSpeed
        self.zoomSensitivity = zoomSensitivity
        self.invertScrollZoom = invertScrollZoom
        self.appearanceOverride = appearanceOverride
        self.accentHex = accentHex
        self.renderStyle = renderStyle
        self.autoWireOnNodeClick = autoWireOnNodeClick
        self.showMiniMap = showMiniMap
        self.showFullCrosshair = showFullCrosshair
    }
}

// MARK: - Interaction Callbacks

public struct CanvasInteractionCallbacks {
    /// Fired whenever the user mutates the circuit document on canvas.
    /// `recordUndo` is `true` for discrete commits (drop, drag finish, wire create, delete, rotate, toggle)
    /// and `false` for transient updates (live drag preview, momentary pushbutton press/release).
    public var onDocumentChange: (_ document: CircuitDocument, _ recordUndo: Bool) -> Void

    /// Fired whenever the canvas selection changes.
    public var onSelectionChange: (_ selection: CanvasSelection) -> Void

    /// Fired when a component typeID is dropped from the left sidebar palette.
    public var onDropComponent: (_ typeID: String, _ position: GridPoint) -> Void

    /// Fired when a breadboard kind is dropped from the left sidebar palette.
    public var onDropBreadboard: (_ kind: BreadboardKind, _ position: GridPoint) -> Void

    /// Fired when the user clicks an interactive control on a component
    /// (switch, pushbutton, fuse reset, DIP rocker, or Raspberry Pi GPIO pin).
    /// `propertyKey` identifies the toggled sub-property (e.g. `"closed"`, `"sw1"`, `"mode_gpio17"`, `"blown"`, `"position"`).
    /// When `nil`, the canvas applies the built-in toggle and notifies `onDocumentChange`.
    public var onToggleComponent: ((_ componentID: UUID, _ propertyKey: String?) -> Void)?

    /// Fired once right before the first document mutation of a continuous drag gesture
    /// so the host can snapshot the pre-drag document for a single undo step.
    public var onBeginUndoGroup: (() -> Void)?

    /// Fired when the canvas requests a tool switch (e.g., V/W/H keyboard shortcuts).
    public var onToolChange: ((_ tool: CanvasTool) -> Void)?

    /// Fired when the user hovers over a node, pin, breadboard hole, or component.
    public var onHoverStatusChange: ((_ status: String?) -> Void)?

    /// Fired when the user clicks to place a multimeter probe on the canvas.
    public var onProbePlaced: ((_ isRed: Bool, _ endpoint: PinEndpoint) -> Void)?

    /// Fired on cursor movement with the hovered breadboard hole name (e.g. `"BB1 · E14"`) or grid coordinate (`"12, 8"`).
    public var onCursorGridChange: ((_ label: String?) -> Void)?

    /// Fired when the user places a component via interactive keyboard-to-cursor placement, preserving live rotation.
    public var onPlaceComponent: ((_ typeID: String, _ position: GridPoint, _ rotation: Rotation) -> Void)?

    public init(
        onDocumentChange: @escaping (_ document: CircuitDocument, _ recordUndo: Bool) -> Void = { _, _ in },
        onSelectionChange: @escaping (_ selection: CanvasSelection) -> Void = { _ in },
        onDropComponent: @escaping (_ typeID: String, _ position: GridPoint) -> Void = { _, _ in },
        onDropBreadboard: @escaping (_ kind: BreadboardKind, _ position: GridPoint) -> Void = { _, _ in },
        onToggleComponent: ((_ componentID: UUID, _ propertyKey: String?) -> Void)? = nil,
        onHoverStatusChange: ((_ status: String?) -> Void)? = nil,
        onBeginUndoGroup: (() -> Void)? = nil,
        onToolChange: ((_ tool: CanvasTool) -> Void)? = nil,
        onProbePlaced: ((_ isRed: Bool, _ endpoint: PinEndpoint) -> Void)? = nil,
        onCursorGridChange: ((_ label: String?) -> Void)? = nil,
        onPlaceComponent: ((_ typeID: String, _ position: GridPoint, _ rotation: Rotation) -> Void)? = nil
    ) {
        self.onDocumentChange = onDocumentChange
        self.onSelectionChange = onSelectionChange
        self.onDropComponent = onDropComponent
        self.onDropBreadboard = onDropBreadboard
        self.onToggleComponent = onToggleComponent
        self.onHoverStatusChange = onHoverStatusChange
        self.onBeginUndoGroup = onBeginUndoGroup
        self.onToolChange = onToolChange
        self.onProbePlaced = onProbePlaced
        self.onCursorGridChange = onCursorGridChange
        self.onPlaceComponent = onPlaceComponent
    }
}

// MARK: - Canvas Theme & Palette

public struct CanvasTheme: Sendable {
    public let isDark: Bool
    public let accentHex: String
    private let resolvedAccent: CGColor

    public init(isDark: Bool, accentHex: String = "007AFF") {
        self.isDark = isDark
        self.accentHex = accentHex
        let defaultAccent = isDark
            ? CGColor(red: 0.039, green: 0.518, blue: 1.0, alpha: 1.0)
            : CGColor(red: 0.0, green: 0.478, blue: 1.0, alpha: 1.0)
        let normalized = accentHex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .uppercased()
        if normalized.isEmpty || normalized == "007AFF" {
            self.resolvedAccent = defaultAccent
        } else {
            self.resolvedAccent = Self.color(fromHex: accentHex, fallback: defaultAccent)
        }
    }

    public static func current(
        for appearance: NSAppearance?,
        override: CanvasAppearanceOverride = .system,
        accentHex: String = "007AFF"
    ) -> CanvasTheme {
        let isDark: Bool
        switch override {
        case .dark:
            isDark = true
        case .light:
            isDark = false
        case .system:
            let match = appearance?.bestMatch(from: [.darkAqua, .aqua])
            isDark = match == .darkAqua
        }
        return CanvasTheme(isDark: isDark, accentHex: accentHex)
    }

    public static func color(fromHex hex: String, fallback: CGColor) -> CGColor {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return fallback
        }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return CGColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    /// Accent color (#007AFF light / #0A84FF dark by default, or parsed custom `accentHex`).
    public var accentBlue: CGColor {
        resolvedAccent
    }

    public var electricCyan: CGColor {
        isDark
            ? CGColor(red: 0.25, green: 0.78, blue: 1.0, alpha: 1.0)
            : CGColor(red: 0.0, green: 0.62, blue: 1.0, alpha: 1.0)
    }

    public var canvasBackground: CGColor {
        isDark
            ? CGColor(red: 0.067, green: 0.082, blue: 0.110, alpha: 1.0) // #11151C blueprint slate
            : CGColor(red: 0.961, green: 0.969, blue: 0.984, alpha: 1.0) // #F5F7FB crisp drafting white
    }

    public var gridMinorLine: CGColor {
        isDark
            ? CGColor(red: 0.15, green: 0.20, blue: 0.28, alpha: 0.55)
            : CGColor(red: 0.80, green: 0.84, blue: 0.90, alpha: 0.55)
    }

    public var gridMajorLine: CGColor {
        isDark
            ? CGColor(red: 0.20, green: 0.28, blue: 0.40, alpha: 0.75)
            : CGColor(red: 0.66, green: 0.73, blue: 0.84, alpha: 0.75)
    }

    public var gridDot: CGColor {
        isDark
            ? CGColor(red: 0.34, green: 0.44, blue: 0.58, alpha: 0.75)
            : CGColor(red: 0.58, green: 0.66, blue: 0.78, alpha: 0.75)
    }

    public var textPrimary: CGColor {
        isDark
            ? CGColor(red: 0.93, green: 0.95, blue: 0.98, alpha: 1.0)
            : CGColor(red: 0.10, green: 0.13, blue: 0.18, alpha: 1.0)
    }

    public var textSecondary: CGColor {
        isDark
            ? CGColor(red: 0.62, green: 0.69, blue: 0.78, alpha: 1.0)
            : CGColor(red: 0.38, green: 0.43, blue: 0.52, alpha: 1.0)
    }

    public var componentBodyFill: CGColor {
        isDark
            ? CGColor(red: 0.14, green: 0.17, blue: 0.22, alpha: 1.0)
            : CGColor(red: 0.99, green: 0.99, blue: 1.0, alpha: 1.0)
    }

    public var componentBodyStroke: CGColor {
        isDark
            ? CGColor(red: 0.36, green: 0.43, blue: 0.54, alpha: 1.0)
            : CGColor(red: 0.28, green: 0.33, blue: 0.41, alpha: 1.0)
    }

    public var pinMetal: CGColor {
        isDark
            ? CGColor(red: 0.76, green: 0.80, blue: 0.86, alpha: 1.0)
            : CGColor(red: 0.46, green: 0.50, blue: 0.56, alpha: 1.0)
    }

    public var breadboardBody: CGColor {
        isDark
            ? CGColor(red: 0.135, green: 0.160, blue: 0.200, alpha: 1.0) // tactile dark slate
            : CGColor(red: 0.965, green: 0.955, blue: 0.920, alpha: 1.0) // classic ivory
    }

    public var breadboardBorder: CGColor {
        isDark
            ? CGColor(red: 0.26, green: 0.31, blue: 0.39, alpha: 1.0)
            : CGColor(red: 0.78, green: 0.75, blue: 0.68, alpha: 1.0)
    }

    public var breadboardTrench: CGColor {
        isDark
            ? CGColor(red: 0.08, green: 0.10, blue: 0.13, alpha: 1.0)
            : CGColor(red: 0.84, green: 0.82, blue: 0.76, alpha: 1.0)
    }

    public var breadboardHoleRim: CGColor {
        isDark
            ? CGColor(red: 0.35, green: 0.40, blue: 0.48, alpha: 1.0)
            : CGColor(red: 0.66, green: 0.63, blue: 0.56, alpha: 1.0)
    }

    public var breadboardHoleInterior: CGColor {
        isDark
            ? CGColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1.0)
            : CGColor(red: 0.14, green: 0.14, blue: 0.16, alpha: 1.0)
    }

    public var selectionRing: CGColor {
        accentBlue
    }

    public var selectionFill: CGColor {
        resolvedAccent.copy(alpha: isDark ? 0.14 : 0.09) ?? resolvedAccent
    }

    public var dangerRed: CGColor {
        CGColor(red: 1.0, green: 0.231, blue: 0.188, alpha: 1.0)
    }

    public var okGreen: CGColor {
        isDark
            ? CGColor(red: 0.188, green: 0.820, blue: 0.345, alpha: 1.0)
            : CGColor(red: 0.14, green: 0.70, blue: 0.28, alpha: 1.0)
    }

    public var warningAmber: CGColor {
        CGColor(red: 1.0, green: 0.624, blue: 0.039, alpha: 1.0)
    }

    public var lcdBackground: CGColor {
        isDark
            ? CGColor(red: 0.05, green: 0.11, blue: 0.13, alpha: 1.0)
            : CGColor(red: 0.10, green: 0.16, blue: 0.19, alpha: 1.0)
    }

    public var lcdForeground: CGColor {
        CGColor(red: 0.35, green: 0.90, blue: 1.0, alpha: 1.0)
    }

    public func color(for wireColor: WireColor) -> CGColor {
        switch wireColor {
        case .red:    return CGColor(red: 0.92, green: 0.22, blue: 0.20, alpha: 1.0)
        case .black:  return isDark ? CGColor(red: 0.30, green: 0.33, blue: 0.38, alpha: 1.0) : CGColor(red: 0.15, green: 0.16, blue: 0.19, alpha: 1.0)
        case .blue:   return accentBlue
        case .green:  return isDark ? CGColor(red: 0.20, green: 0.80, blue: 0.40, alpha: 1.0) : CGColor(red: 0.12, green: 0.64, blue: 0.28, alpha: 1.0)
        case .yellow: return isDark ? CGColor(red: 0.98, green: 0.80, blue: 0.16, alpha: 1.0) : CGColor(red: 0.85, green: 0.62, blue: 0.0, alpha: 1.0)
        case .orange: return CGColor(red: 0.98, green: 0.50, blue: 0.10, alpha: 1.0)
        case .purple: return CGColor(red: 0.65, green: 0.34, blue: 0.92, alpha: 1.0)
        case .cyan:   return electricCyan
        case .white:  return isDark ? CGColor(red: 0.92, green: 0.94, blue: 0.97, alpha: 1.0) : CGColor(red: 0.58, green: 0.62, blue: 0.68, alpha: 1.0)
        }
    }

    public func voltageColor(for voltage: Double) -> CGColor {
        // Clamp voltage into [-5V, +12V] heat map: blue (-5V), slate (0V), teal (2.5V), green/amber (5V), red (+9V+)
        if voltage <= -0.5 {
            let t = min(1.0, abs(voltage) / 9.0)
            return CGColor(red: 0.20 * (1 - t) + 0.35 * t, green: 0.35 * (1 - t) + 0.22 * t, blue: 0.95, alpha: 1.0)
        } else if voltage < 0.25 {
            return isDark
                ? CGColor(red: 0.42, green: 0.48, blue: 0.58, alpha: 1.0)
                : CGColor(red: 0.34, green: 0.39, blue: 0.46, alpha: 1.0)
        } else if voltage < 3.6 {
            let t = (voltage - 0.25) / 3.35
            return CGColor(red: 0.0, green: 0.48 + 0.34 * t, blue: 1.0 - 0.18 * t, alpha: 1.0)
        } else if voltage < 6.0 {
            let t = (voltage - 3.6) / 2.4
            return CGColor(red: 0.15 + 0.80 * t, green: 0.80 - 0.10 * t, blue: 0.40 - 0.30 * t, alpha: 1.0)
        } else {
            let t = min(1.0, (voltage - 6.0) / 6.0)
            return CGColor(red: 0.95 + 0.05 * t, green: 0.62 * (1 - t) + 0.18 * t, blue: 0.10, alpha: 1.0)
        }
    }

    public func hexString(for color: CGColor) -> String {
        guard let srgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let comps = srgb.components, comps.count >= 3 else {
            return "#007AFF"
        }
        let r = Int((max(0, min(1, comps[0])) * 255).rounded())
        let g = Int((max(0, min(1, comps[1])) * 255).rounded())
        let b = Int((max(0, min(1, comps[2])) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    public func rgbTuple(for color: CGColor) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        guard let srgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let comps = srgb.components else {
            return (0, 0.478, 1, 1)
        }
        if comps.count >= 4 {
            return (comps[0], comps[1], comps[2], comps[3])
        } else if comps.count >= 3 {
            return (comps[0], comps[1], comps[2], 1.0)
        } else {
            return (comps[0], comps[0], comps[0], comps.count > 1 ? comps[1] : 1.0)
        }
    }
}

// MARK: - Resistor Color Code Utility

public enum ResistorColorCode {
    public struct Band: Sendable {
        public let color: CGColor
        public let name: String
    }

    private static let digitColors: [Band] = [
        Band(color: CGColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1), name: "Black"),
        Band(color: CGColor(red: 0.48, green: 0.27, blue: 0.12, alpha: 1), name: "Brown"),
        Band(color: CGColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 1), name: "Red"),
        Band(color: CGColor(red: 0.96, green: 0.48, blue: 0.08, alpha: 1), name: "Orange"),
        Band(color: CGColor(red: 0.97, green: 0.82, blue: 0.10, alpha: 1), name: "Yellow"),
        Band(color: CGColor(red: 0.13, green: 0.65, blue: 0.26, alpha: 1), name: "Green"),
        Band(color: CGColor(red: 0.10, green: 0.42, blue: 0.88, alpha: 1), name: "Blue"),
        Band(color: CGColor(red: 0.56, green: 0.22, blue: 0.78, alpha: 1), name: "Violet"),
        Band(color: CGColor(red: 0.50, green: 0.53, blue: 0.56, alpha: 1), name: "Grey"),
        Band(color: CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1), name: "White")
    ]

    private static let gold = Band(color: CGColor(red: 0.83, green: 0.67, blue: 0.22, alpha: 1), name: "Gold")
    private static let silver = Band(color: CGColor(red: 0.75, green: 0.77, blue: 0.80, alpha: 1), name: "Silver")

    /// Computes authentic 4-band EIA resistor color codes from resistance in ohms.
    public static func fourBands(for resistance: Double) -> [CGColor] {
        let clamped = max(0.1, min(99_000_000.0, resistance))
        let exponent = floor(log10(clamped))
        let normalized = clamped / pow(10.0, exponent) // [1.0, 10.0)
        var twoDigits = Int((normalized * 10.0).rounded())
        var multExp = Int(exponent) - 1
        if twoDigits >= 100 {
            twoDigits = 10
            multExp += 1
        }
        let d1 = max(0, min(9, twoDigits / 10))
        let d2 = max(0, min(9, twoDigits % 10))

        let multBand: CGColor
        switch multExp {
        case -2: multBand = silver.color
        case -1: multBand = gold.color
        case 0...9: multBand = digitColors[multExp].color
        default: multBand = digitColors[0].color
        }

        return [digitColors[d1].color, digitColors[d2].color, multBand, gold.color]
    }
}
