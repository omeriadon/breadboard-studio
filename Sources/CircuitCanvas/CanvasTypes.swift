#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCore
import CircuitEngine
import Foundation

// MARK: - Tool & Selection

public enum CanvasTool: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case select
    case wire
    case pan
    case probe

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .select: return "Select"
        case .wire: return "Wire"
        case .pan: return "Pan"
        case .probe: return "Probe"
        }
    }

    public var systemImage: String {
        switch self {
        case .select: return "cursorarrow"
        case .wire: return "point.topleft.down.curvedto.point.bottomright.up"
        case .pan: return "hand.raised"
        case .probe: return "waveform.path.ecg"
        }
    }
}

public struct CanvasSelection: Equatable, Hashable, Sendable {
    public var componentIDs: Set<UUID>
    public var breadboardIDs: Set<UUID>
    public var wireIDs: Set<UUID>
    public var labelIDs: Set<UUID>
    public var netLabelIDs: Set<UUID>

    public init(
        componentIDs: Set<UUID> = [],
        breadboardIDs: Set<UUID> = [],
        wireIDs: Set<UUID> = [],
        labelIDs: Set<UUID> = [],
        netLabelIDs: Set<UUID> = []
    ) {
        self.componentIDs = componentIDs
        self.breadboardIDs = breadboardIDs
        self.wireIDs = wireIDs
        self.labelIDs = labelIDs
        self.netLabelIDs = netLabelIDs
    }

    public var isEmpty: Bool {
        componentIDs.isEmpty && breadboardIDs.isEmpty && wireIDs.isEmpty && labelIDs.isEmpty && netLabelIDs.isEmpty
    }

    public var totalCount: Int {
        componentIDs.count + breadboardIDs.count + wireIDs.count + labelIDs.count + netLabelIDs.count
    }

    public mutating func clear() {
        componentIDs.removeAll()
        breadboardIDs.removeAll()
        wireIDs.removeAll()
        labelIDs.removeAll()
        netLabelIDs.removeAll()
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

public enum CanvasThemePreset: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case xcodeBlue = "xcode_blue"
    case midnightBlueprint = "midnight_blueprint"
    case warmLabPaper = "warm_lab_paper"
    case oscilloscopePhosphor = "oscilloscope_phosphor"
    case retroPCB = "retro_pcb"
    case monochrome = "monochrome"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .xcodeBlue: return "Xcode Electric Blue"
        case .midnightBlueprint: return "Midnight Blueprint"
        case .warmLabPaper: return "Warm Lab Paper"
        case .oscilloscopePhosphor: return "Oscilloscope Phosphor"
        case .retroPCB: return "Retro PCB"
        case .monochrome: return "Monochrome Ink"
        }
    }

    public var accentHex: String {
        switch self {
        case .xcodeBlue: return "007AFF"
        case .midnightBlueprint: return "38BDF8"
        case .warmLabPaper: return "1D4ED8"
        case .oscilloscopePhosphor: return "22C55E"
        case .retroPCB: return "F59E0B"
        case .monochrome: return "007AFF"
        }
    }

    public var forcesDarkAppearance: Bool? {
        switch self {
        case .xcodeBlue, .monochrome: return nil // follows system
        case .midnightBlueprint, .oscilloscopePhosphor, .retroPCB: return true
        case .warmLabPaper: return false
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

public enum CanvasCrosshairMode: String, CaseIterable, Codable, Sendable {
    case off
    /// A compact 40 pt crosshair around the cursor.
    case centered
    /// Edge-to-edge alignment lines through the snap target.
    case full
}

public struct CanvasDisplayOptions: Equatable, Hashable, Sendable {
    public var showGrid: Bool
    public var snapToGrid: Bool
    public var showCurrentFlow: Bool
    public var showVoltageColors: Bool
    public var showPinLabels: Bool
    public var wireColor: WireColor
    public var wireRoutingStyle: WireRoutingStyle
    public var routingMode: WireRoutingMode = .direct
    public var wireAppearance = WireAppearance()
    public var currentDirection: CurrentDirection = .conventional
    /// The shape of the next wire: Auto-Route only makes sense with right angles.
    public var effectiveWireStyle: WireRoutingStyle {
        routingMode == .autoRoute ? .orthogonal : wireRoutingStyle
    }
    public var isSimulating: Bool = false
    public var gridStyle: CanvasGridStyle = .blueprintLines
    public var gridOpacity: Double = 1.0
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
    public var themePreset: CanvasThemePreset = .xcodeBlue
    public var accentHex: String = "007AFF"
    public var renderStyle: ComponentRenderStyle = .physical
    /// Ignored by the canvas: only the Wire tool starts wires.
    public var autoWireOnNodeClick: Bool = true
    public var showMiniMap: Bool = true
    public var crosshairMode: CanvasCrosshairMode = .full
    /// Boolean view of `crosshairMode`. Turning it off leaves a `.centered` choice in place.
    public var showFullCrosshair: Bool {
        get { crosshairMode == .full }
        set {
            if newValue {
                crosshairMode = .full
            } else if crosshairMode == .full {
                crosshairMode = .off
            }
        }
    }
    public var allowFreeFormPlacement: Bool = true
    /// A clicking mouse wheel zooms instead of scrolling. Trackpads always scroll.
    public var mouseWheelZooms: Bool = false
    public var boxSelection: BoxSelectionRule = .touching
    public var hapticFeedback: Bool = true
    /// Off: the canvas goes back to Select once a wire is joined at both ends.
    public var wireToolStaysActive: Bool = true
    public var pcbRules = PCBRules()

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
        gridOpacity: Double = 1.0,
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
        themePreset: CanvasThemePreset = .xcodeBlue,
        accentHex: String = "007AFF",
        renderStyle: ComponentRenderStyle = .physical,
        autoWireOnNodeClick: Bool = true,
        showMiniMap: Bool = true,
        showFullCrosshair: Bool = true,
        allowFreeFormPlacement: Bool = true,
        crosshairMode: CanvasCrosshairMode? = nil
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
        self.gridOpacity = gridOpacity.isFinite ? min(1.0, max(0.0, gridOpacity)) : 1.0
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
        self.themePreset = themePreset
        self.accentHex = accentHex
        self.renderStyle = renderStyle
        self.autoWireOnNodeClick = autoWireOnNodeClick
        self.showMiniMap = showMiniMap
        self.crosshairMode = crosshairMode ?? (showFullCrosshair ? .full : .off)
        self.allowFreeFormPlacement = allowFreeFormPlacement
    }
}

// MARK: - Grid

/// Which grid lines are visible at a zoom, so the canvas and the status bar agree.
public enum CanvasGrid {
    static let minimumAlpha: CGFloat = 0.05

    /// Grid squares between major lines; doubled and quadrupled when far out.
    public static func majorStep(interval: Int, zoom: CGFloat) -> Int {
        max(1, interval) * (zoom < 0.28 ? 4 : zoom < 0.5 ? 2 : 1)
    }

    static func minorAlpha(style: CanvasGridStyle, zoom: CGFloat) -> CGFloat {
        guard zoom < 0.65 else { return 1 }
        let fade: (from: CGFloat, over: CGFloat) = switch style {
        case .dots: (0.35, 0.30)
        case .crosshairs: (0.45, 0.20)
        case .blueprintLines, .hidden: (0.30, 0.35)
        }
        return max(0, min(1, (zoom - fade.from) / fade.over))
    }

    /// Grid squares between neighbouring lines that are actually drawn. A hidden grid still
    /// snaps every square.
    public static func visibleStep(style: CanvasGridStyle, zoom: CGFloat, majorInterval: Int) -> Int {
        guard style != .hidden, minorAlpha(style: style, zoom: zoom) <= minimumAlpha else { return 1 }
        return majorStep(interval: majorInterval, zoom: zoom)
    }
}

// MARK: - Interaction Callbacks

public struct CanvasInteractionCallbacks {
    /// A spot or part was probed for the scope.
    public var onProbe: ((ProbeQuantity) -> Void)?
    /// `⇧D` on the canvas.
    public var onRepeatPlacement: (() -> Void)?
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

    /// Fired when that gesture is over.
    public var onEndUndoGroup: (() -> Void)?

    /// Fired when a continuous drag gesture is cancelled (e.g. released over a sidebar exclusion zone)
    /// so the host can discard the pending undo snapshot without leaving a phantom undo entry.
    public var onCancelUndoGroup: (() -> Void)?

    /// Fired when the canvas requests a tool switch (e.g., V/W/H keyboard shortcuts).
    public var onToolChange: ((_ tool: CanvasTool) -> Void)?

    /// Fired when the user hovers over a node, pin, breadboard hole, or component.
    public var onHoverStatusChange: ((_ status: String?) -> Void)?

    /// Fired when the user clicks to place a multimeter probe on the canvas.
    public var onProbePlaced: ((_ isRed: Bool, _ endpoint: PinEndpoint) -> Void)?

    /// Fired on cursor movement with the hovered breadboard hole name (e.g. `"BB1 · E14"`), if any.
    public var onCursorGridChange: ((_ label: String?) -> Void)?

    /// The grid point under the pointer, in the document's units.
    public var onCursorPositionChange: ((_ text: String?) -> Void)?

    /// Fired when the user places a component via interactive keyboard-to-cursor placement, preserving live rotation.
    public var onPlaceComponent: ((_ typeID: String, _ position: GridPoint, _ rotation: Rotation) -> Void)?

    /// Fired when a saved part is dropped or placed on the canvas.
    public var onPlacePart: ((_ part: SavedPart, _ position: GridPoint, _ rotation: Rotation) -> Void)?

    /// Fired by the context menu's Save Part.
    public var onSaveComponent: ((UUID) -> Void)?

    /// Fired when `?` is pressed, to show or hide the shortcut overlay.
    public var onToggleCheatSheet: (() -> Void)?

    /// Fired when the user double-clicks a standalone canvas label to edit its text.
    public var onEditLabel: ((UUID) -> Void)?

    /// Fired when the user double-clicks a net label to rename it.
    public var onEditNetLabel: ((UUID) -> Void)?

    /// `⇧P` on the canvas.
    public var onRequestPowerPort: (() -> Void)?

    /// Supplies the app's symbol artwork for the pills the canvas draws.
    public var symbolImage: ((_ name: String) -> NSImage?)?

    public init(
        onDocumentChange: @escaping (_ document: CircuitDocument, _ recordUndo: Bool) -> Void = { _, _ in },
        onSelectionChange: @escaping (_ selection: CanvasSelection) -> Void = { _ in },
        onDropComponent: @escaping (_ typeID: String, _ position: GridPoint) -> Void = { _, _ in },
        onDropBreadboard: @escaping (_ kind: BreadboardKind, _ position: GridPoint) -> Void = { _, _ in },
        onToggleComponent: ((_ componentID: UUID, _ propertyKey: String?) -> Void)? = nil,
        onHoverStatusChange: ((_ status: String?) -> Void)? = nil,
        onBeginUndoGroup: (() -> Void)? = nil,
        onCancelUndoGroup: (() -> Void)? = nil,
        onToolChange: ((_ tool: CanvasTool) -> Void)? = nil,
        onProbePlaced: ((_ isRed: Bool, _ endpoint: PinEndpoint) -> Void)? = nil,
        onCursorGridChange: ((_ label: String?) -> Void)? = nil,
        onPlaceComponent: ((_ typeID: String, _ position: GridPoint, _ rotation: Rotation) -> Void)? = nil,
        onEditLabel: ((UUID) -> Void)? = nil,
        onEditNetLabel: ((UUID) -> Void)? = nil
    ) {
        self.onDocumentChange = onDocumentChange
        self.onSelectionChange = onSelectionChange
        self.onDropComponent = onDropComponent
        self.onDropBreadboard = onDropBreadboard
        self.onToggleComponent = onToggleComponent
        self.onHoverStatusChange = onHoverStatusChange
        self.onBeginUndoGroup = onBeginUndoGroup
        self.onCancelUndoGroup = onCancelUndoGroup
        self.onToolChange = onToolChange
        self.onProbePlaced = onProbePlaced
        self.onCursorGridChange = onCursorGridChange
        self.onPlaceComponent = onPlaceComponent
        self.onEditLabel = onEditLabel
        self.onEditNetLabel = onEditNetLabel
    }
}

// MARK: - Breadboard Finish Palette

/// Physical board colors for the finish stored in `BreadboardInstance.colorTheme`.
/// A board's finish is independent of the canvas theme and the light/dark appearance.
public struct BreadboardPalette: Sendable {
    public let body: CGColor
    public let border: CGColor
    public let trench: CGColor
    public let holeRim: CGColor
    public let holeInterior: CGColor
    /// Row letters and column numbers printed on the board.
    public let lettering: CGColor
    /// Whether what is drawn over the board needs light ink. `nil` for a see-through board,
    /// which takes after the canvas under it.
    let needsLightInk: Bool?

    /// Unknown names fall back to Classic Ivory.
    public init(finish: String) {
        func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(red: red, green: green, blue: blue, alpha: alpha)
        }
        switch finish {
        case "Slate Dark":
            body = rgb(0.20, 0.23, 0.27)
            border = rgb(0.36, 0.40, 0.47)
            trench = rgb(0.11, 0.13, 0.16)
            holeRim = rgb(0.42, 0.46, 0.53)
            holeInterior = rgb(0.04, 0.04, 0.04)
            lettering = rgb(0.80, 0.83, 0.88)
            needsLightInk = true
        case "Translucent Blue":
            body = rgb(0.36, 0.66, 0.96, 0.55)
            border = rgb(0.18, 0.47, 0.82, 0.90)
            trench = rgb(0.10, 0.36, 0.68, 0.45)
            holeRim = rgb(0.58, 0.79, 0.98)
            holeInterior = rgb(0.03, 0.22, 0.45)
            lettering = rgb(0.02, 0.10, 0.24)
            needsLightInk = nil
        default:
            body = rgb(0.95, 0.93, 0.86)
            border = rgb(0.78, 0.75, 0.68)
            trench = rgb(0.84, 0.82, 0.76)
            holeRim = rgb(0.66, 0.63, 0.56)
            holeInterior = rgb(0.32, 0.32, 0.32)
            lettering = rgb(0.34, 0.32, 0.28)
            needsLightInk = false
        }
    }
}

/// The colors for parts and text at each spot on the canvas. A board keeps its finish whatever
/// the canvas theme, so what sits on a cream board needs dark ink even on a dark canvas.
public struct CanvasInk: Sendable {
    private let canvas: CanvasTheme
    private let boards: [(area: CGRect, theme: CanvasTheme)]

    public init(boards: [BreadboardInstance], theme: CanvasTheme, renderStyle: ComponentRenderStyle) {
        canvas = theme
        // Schematic boards are drawn in the theme's own colors.
        self.boards = renderStyle == .schematic ? [] : boards.compactMap { board -> (area: CGRect, theme: CanvasTheme)? in
            guard let isDark = BreadboardPalette(finish: board.colorTheme).needsLightInk, isDark != theme.isDark else {
                return nil
            }
            let size = board.spec.gridSize
            let pitch = CGFloat(CircuitMetrics.gridPitch)
            let area = CGRect(
                origin: board.position.toCanvasPoint(),
                size: CGSize(width: CGFloat(size.width) * pitch, height: CGFloat(size.height) * pitch)
            )
            return (area, theme.inked(forDarkBackground: isDark))
        }
    }

    public func theme(at point: CGPoint) -> CanvasTheme {
        boards.last { $0.area.contains(point) }?.theme ?? canvas
    }
}

// MARK: - Canvas Theme & Palette

public struct CanvasTheme: Sendable {
    public let isDark: Bool
    public let themePreset: CanvasThemePreset
    public let accentHex: String
    public let gridOpacity: Double
    private let resolvedAccent: CGColor

    public init(
        isDark: Bool,
        accentHex: String = "007AFF",
        themePreset: CanvasThemePreset = .xcodeBlue,
        gridOpacity: Double = 1.0
    ) {
        self.isDark = isDark
        self.themePreset = themePreset
        self.gridOpacity = gridOpacity.isFinite ? min(1.0, max(0.0, gridOpacity)) : 1.0
        let normalized = accentHex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .uppercased()
        let effectiveHex: String
        if normalized.isEmpty || (themePreset != .xcodeBlue && normalized == "007AFF") {
            effectiveHex = themePreset.accentHex
        } else {
            effectiveHex = normalized
        }
        self.accentHex = effectiveHex
        let defaultAccent = isDark
            ? CGColor(red: 0.039, green: 0.518, blue: 1.0, alpha: 1.0)
            : CGColor(red: 0.0, green: 0.478, blue: 1.0, alpha: 1.0)
        if (themePreset == .xcodeBlue || themePreset == .monochrome) && effectiveHex == "007AFF" {
            self.resolvedAccent = defaultAccent
        } else {
            self.resolvedAccent = Self.color(fromHex: effectiveHex, fallback: defaultAccent)
        }
    }

    /// This theme's colors for a light or dark background, whichever its canvas has.
    func inked(forDarkBackground isDark: Bool) -> CanvasTheme {
        guard isDark != self.isDark else { return self }
        return CanvasTheme(
            isDark: isDark,
            accentHex: accentHex,
            // The other presets come in one brightness only.
            themePreset: themePreset.forcesDarkAppearance == nil ? themePreset : .xcodeBlue,
            gridOpacity: gridOpacity
        )
    }

#if os(macOS)
    public static func current(
        for appearance: NSAppearance?,
        override: CanvasAppearanceOverride = .system,
        accentHex: String = "007AFF"
    ) -> CanvasTheme {
        current(
            for: appearance,
            override: override,
            accentHex: accentHex,
            themePreset: .xcodeBlue
        )
    }

    public static func current(
        for appearance: NSAppearance?,
        override: CanvasAppearanceOverride = .system,
        accentHex: String = "007AFF",
        themePreset: CanvasThemePreset,
        gridOpacity: Double = 1.0
    ) -> CanvasTheme {
        let isDark: Bool
        if let forcedDark = themePreset.forcesDarkAppearance {
            isDark = forcedDark
        } else {
            switch override {
            case .dark:
                isDark = true
            case .light:
                isDark = false
            case .system:
                let match = appearance?.bestMatch(from: [.darkAqua, .aqua])
                isDark = match == .darkAqua
            }
        }
        return CanvasTheme(isDark: isDark, accentHex: accentHex, themePreset: themePreset, gridOpacity: gridOpacity)
    }

    public static func previewColors(
        for preset: CanvasThemePreset
    ) -> (background: NSColor, grid: NSColor, accent: NSColor, wire: NSColor, label: NSColor) {
        let theme = CanvasTheme(
            isDark: preset.forcesDarkAppearance ?? true,
            accentHex: preset.accentHex,
            themePreset: preset
        )
        let wireCG: CGColor
        switch preset {
        case .xcodeBlue:
            wireCG = theme.color(for: .green)
        case .midnightBlueprint:
            wireCG = theme.electricCyan
        case .warmLabPaper:
            wireCG = theme.color(for: .red)
        case .oscilloscopePhosphor:
            wireCG = theme.color(for: .green)
        case .retroPCB:
            wireCG = theme.warningAmber
        case .monochrome:
            wireCG = theme.textPrimary
        }
        return (
            background: NSColor(cgColor: theme.canvasBackground) ?? .windowBackgroundColor,
            grid: NSColor(cgColor: theme.gridMajorLine) ?? .gridColor,
            accent: NSColor(cgColor: theme.accentBlue) ?? .controlAccentColor,
            wire: NSColor(cgColor: wireCG) ?? .systemGreen,
            label: NSColor(cgColor: theme.textPrimary) ?? .labelColor
        )
    }
#endif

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

    /// Accent color (#007AFF light / #0A84FF dark for Xcode Electric Blue, or the preset/custom hex).
    public var accentBlue: CGColor {
        resolvedAccent
    }

    public var electricCyan: CGColor {
        switch themePreset {
        case .xcodeBlue:
            return isDark
                ? CGColor(red: 0.25, green: 0.78, blue: 1.0, alpha: 1.0)
                : CGColor(red: 0.0, green: 0.62, blue: 1.0, alpha: 1.0)
        case .midnightBlueprint:
            return CGColor(red: 0.490, green: 0.827, blue: 0.988, alpha: 1.0) // #7DD3FC
        case .warmLabPaper:
            return CGColor(red: 0.008, green: 0.518, blue: 0.780, alpha: 1.0) // #0284C7
        case .oscilloscopePhosphor:
            return CGColor(red: 0.290, green: 0.871, blue: 0.502, alpha: 1.0) // #4ADE80
        case .retroPCB:
            return CGColor(red: 0.988, green: 0.827, blue: 0.302, alpha: 1.0) // #FCD34D
        case .monochrome:
            return isDark
                ? CGColor(red: 0.88, green: 0.88, blue: 0.90, alpha: 1.0)
                : CGColor(red: 0.22, green: 0.22, blue: 0.25, alpha: 1.0)
        }
    }

    public var canvasBackground: CGColor {
        switch themePreset {
        case .xcodeBlue:
            return isDark
                ? CGColor(red: 0.067, green: 0.082, blue: 0.110, alpha: 1.0) // #11151C blueprint slate
                : CGColor(red: 0.961, green: 0.969, blue: 0.984, alpha: 1.0) // #F5F7FB crisp drafting white
        case .midnightBlueprint:
            return CGColor(red: 0.043, green: 0.075, blue: 0.141, alpha: 1.0) // #0B1324 deep navy CAD blueprint
        case .warmLabPaper:
            return CGColor(red: 0.969, green: 0.961, blue: 0.933, alpha: 1.0) // #F7F5EE warm engineering graph paper
        case .oscilloscopePhosphor:
            return CGColor(red: 0.047, green: 0.071, blue: 0.063, alpha: 1.0) // #0C1210 dark Tektronix charcoal
        case .retroPCB:
            return CGColor(red: 0.047, green: 0.102, blue: 0.075, alpha: 1.0) // #0C1A13 rich solder-mask green
        case .monochrome:
            return isDark
                ? CGColor(red: 0.039, green: 0.039, blue: 0.047, alpha: 1.0) // #0A0A0C deep obsidian
                : CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0) // #FFFFFF stark white paper
        }
    }

    private func applyingGridOpacity(to color: CGColor) -> CGColor {
        guard gridOpacity < 0.999 else { return color }
        let scaledAlpha = color.alpha * CGFloat(gridOpacity)
        return color.copy(alpha: scaledAlpha) ?? color
    }

    public var gridMinorLine: CGColor {
        let base: CGColor
        switch themePreset {
        case .xcodeBlue:
            base = isDark
                ? CGColor(red: 0.15, green: 0.20, blue: 0.28, alpha: 0.55)
                : CGColor(red: 0.80, green: 0.84, blue: 0.90, alpha: 0.55)
        case .midnightBlueprint:
            base = CGColor(red: 0.114, green: 0.208, blue: 0.341, alpha: 0.55) // #1D3557
        case .warmLabPaper:
            base = CGColor(red: 0.796, green: 0.835, blue: 0.882, alpha: 0.55) // #CBD5E1
        case .oscilloscopePhosphor:
            base = CGColor(red: 0.090, green: 0.220, blue: 0.157, alpha: 0.58) // #173828
        case .retroPCB:
            base = CGColor(red: 0.114, green: 0.231, blue: 0.169, alpha: 0.55) // #1D3B2B
        case .monochrome:
            base = isDark
                ? CGColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 0.65)
                : CGColor(red: 0.86, green: 0.86, blue: 0.88, alpha: 0.65)
        }
        return applyingGridOpacity(to: base)
    }

    public var gridMajorLine: CGColor {
        let base: CGColor
        switch themePreset {
        case .xcodeBlue:
            base = isDark
                ? CGColor(red: 0.20, green: 0.28, blue: 0.40, alpha: 0.75)
                : CGColor(red: 0.66, green: 0.73, blue: 0.84, alpha: 0.75)
        case .midnightBlueprint:
            base = CGColor(red: 0.157, green: 0.294, blue: 0.478, alpha: 0.78) // #284B7A
        case .warmLabPaper:
            base = CGColor(red: 0.580, green: 0.639, blue: 0.722, alpha: 0.72) // #94A3B8
        case .oscilloscopePhosphor:
            base = CGColor(red: 0.133, green: 0.329, blue: 0.231, alpha: 0.78) // #22543B
        case .retroPCB:
            base = CGColor(red: 0.220, green: 0.341, blue: 0.176, alpha: 0.72) // #38572D gold-green
        case .monochrome:
            base = isDark
                ? CGColor(red: 0.28, green: 0.28, blue: 0.31, alpha: 0.78)
                : CGColor(red: 0.70, green: 0.70, blue: 0.73, alpha: 0.78)
        }
        return applyingGridOpacity(to: base)
    }

    public var gridDot: CGColor {
        let base: CGColor
        switch themePreset {
        case .xcodeBlue:
            base = isDark
                ? CGColor(red: 0.34, green: 0.44, blue: 0.58, alpha: 0.75)
                : CGColor(red: 0.58, green: 0.66, blue: 0.78, alpha: 0.75)
        case .midnightBlueprint:
            base = CGColor(red: 0.294, green: 0.537, blue: 0.722, alpha: 0.78) // #4B89B8
        case .warmLabPaper:
            base = CGColor(red: 0.490, green: 0.553, blue: 0.639, alpha: 0.75) // #7D8DA3
        case .oscilloscopePhosphor:
            base = CGColor(red: 0.204, green: 0.478, blue: 0.341, alpha: 0.78) // #347A57
        case .retroPCB:
            base = CGColor(red: 0.357, green: 0.478, blue: 0.247, alpha: 0.78) // #5B7A3F
        case .monochrome:
            base = isDark
                ? CGColor(red: 0.46, green: 0.46, blue: 0.50, alpha: 0.80)
                : CGColor(red: 0.52, green: 0.52, blue: 0.56, alpha: 0.78)
        }
        return applyingGridOpacity(to: base)
    }

    public var textPrimary: CGColor {
        switch themePreset {
        case .xcodeBlue:
            return isDark
                ? CGColor(red: 0.93, green: 0.95, blue: 0.98, alpha: 1.0)
                : CGColor(red: 0.10, green: 0.13, blue: 0.18, alpha: 1.0)
        case .midnightBlueprint:
            return CGColor(red: 0.922, green: 0.957, blue: 1.0, alpha: 1.0)
        case .warmLabPaper:
            return CGColor(red: 0.118, green: 0.141, blue: 0.180, alpha: 1.0)
        case .oscilloscopePhosphor:
            return CGColor(red: 0.894, green: 0.969, blue: 0.918, alpha: 1.0)
        case .retroPCB:
            return CGColor(red: 0.957, green: 0.961, blue: 0.910, alpha: 1.0)
        case .monochrome:
            return isDark
                ? CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1.0) // crisp white ink
                : CGColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1.0) // pure black ink
        }
    }

    public var textSecondary: CGColor {
        switch themePreset {
        case .xcodeBlue:
            return isDark
                ? CGColor(red: 0.62, green: 0.69, blue: 0.78, alpha: 1.0)
                : CGColor(red: 0.38, green: 0.43, blue: 0.52, alpha: 1.0)
        case .midnightBlueprint:
            return CGColor(red: 0.541, green: 0.706, blue: 0.839, alpha: 1.0)
        case .warmLabPaper:
            return CGColor(red: 0.353, green: 0.384, blue: 0.439, alpha: 1.0)
        case .oscilloscopePhosphor:
            return CGColor(red: 0.498, green: 0.710, blue: 0.580, alpha: 1.0)
        case .retroPCB:
            return CGColor(red: 0.659, green: 0.722, blue: 0.600, alpha: 1.0)
        case .monochrome:
            return isDark
                ? CGColor(red: 0.68, green: 0.68, blue: 0.72, alpha: 1.0)
                : CGColor(red: 0.32, green: 0.32, blue: 0.35, alpha: 1.0)
        }
    }

    public var componentBodyFill: CGColor {
        switch themePreset {
        case .xcodeBlue:
            return isDark
                ? CGColor(red: 0.14, green: 0.17, blue: 0.22, alpha: 1.0)
                : CGColor(red: 0.99, green: 0.99, blue: 1.0, alpha: 1.0)
        case .midnightBlueprint:
            return CGColor(red: 0.067, green: 0.125, blue: 0.231, alpha: 1.0)
        case .warmLabPaper:
            return CGColor(red: 1.0, green: 0.996, blue: 0.976, alpha: 1.0)
        case .oscilloscopePhosphor:
            return CGColor(red: 0.071, green: 0.118, blue: 0.098, alpha: 1.0)
        case .retroPCB:
            return CGColor(red: 0.075, green: 0.149, blue: 0.110, alpha: 1.0)
        case .monochrome:
            return isDark
                ? CGColor(red: 0.09, green: 0.09, blue: 0.105, alpha: 1.0)
                : CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        }
    }

    public var componentBodyStroke: CGColor {
        switch themePreset {
        case .xcodeBlue:
            return isDark
                ? CGColor(red: 0.36, green: 0.43, blue: 0.54, alpha: 1.0)
                : CGColor(red: 0.28, green: 0.33, blue: 0.41, alpha: 1.0)
        case .midnightBlueprint:
            return CGColor(red: 0.294, green: 0.478, blue: 0.659, alpha: 1.0)
        case .warmLabPaper:
            return CGColor(red: 0.231, green: 0.267, blue: 0.329, alpha: 1.0)
        case .oscilloscopePhosphor:
            return CGColor(red: 0.239, green: 0.431, blue: 0.329, alpha: 1.0)
        case .retroPCB:
            return CGColor(red: 0.451, green: 0.431, blue: 0.271, alpha: 1.0)
        case .monochrome:
            return isDark
                ? CGColor(red: 0.88, green: 0.88, blue: 0.90, alpha: 1.0)
                : CGColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)
        }
    }

    public var pinMetal: CGColor {
        switch themePreset {
        case .xcodeBlue:
            return isDark
                ? CGColor(red: 0.76, green: 0.80, blue: 0.86, alpha: 1.0)
                : CGColor(red: 0.46, green: 0.50, blue: 0.56, alpha: 1.0)
        case .midnightBlueprint:
            return CGColor(red: 0.722, green: 0.831, blue: 0.933, alpha: 1.0)
        case .warmLabPaper:
            return CGColor(red: 0.400, green: 0.439, blue: 0.502, alpha: 1.0)
        case .oscilloscopePhosphor:
            return CGColor(red: 0.663, green: 0.788, blue: 0.714, alpha: 1.0)
        case .retroPCB:
            return CGColor(red: 0.898, green: 0.773, blue: 0.482, alpha: 1.0) // ENIG gold
        case .monochrome:
            return isDark
                ? CGColor(red: 0.80, green: 0.80, blue: 0.83, alpha: 1.0)
                : CGColor(red: 0.24, green: 0.24, blue: 0.27, alpha: 1.0)
        }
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
        switch themePreset {
        case .xcodeBlue:
            return isDark
                ? CGColor(red: 0.188, green: 0.820, blue: 0.345, alpha: 1.0)
                : CGColor(red: 0.14, green: 0.70, blue: 0.28, alpha: 1.0)
        case .midnightBlueprint:
            return CGColor(red: 0.204, green: 0.827, blue: 0.600, alpha: 1.0)
        case .warmLabPaper:
            return CGColor(red: 0.082, green: 0.502, blue: 0.239, alpha: 1.0)
        case .oscilloscopePhosphor:
            return CGColor(red: 0.133, green: 0.773, blue: 0.369, alpha: 1.0)
        case .retroPCB:
            return CGColor(red: 0.290, green: 0.871, blue: 0.502, alpha: 1.0)
        case .monochrome:
            return isDark
                ? CGColor(red: 0.188, green: 0.820, blue: 0.345, alpha: 1.0)
                : CGColor(red: 0.12, green: 0.64, blue: 0.25, alpha: 1.0)
        }
    }

    public var warningAmber: CGColor {
        CGColor(red: 1.0, green: 0.624, blue: 0.039, alpha: 1.0)
    }

    public var lcdBackground: CGColor {
        switch themePreset {
        case .xcodeBlue:
            return isDark
                ? CGColor(red: 0.05, green: 0.11, blue: 0.13, alpha: 1.0)
                : CGColor(red: 0.10, green: 0.16, blue: 0.19, alpha: 1.0)
        case .midnightBlueprint:
            return CGColor(red: 0.020, green: 0.075, blue: 0.149, alpha: 1.0)
        case .warmLabPaper:
            return CGColor(red: 0.102, green: 0.169, blue: 0.149, alpha: 1.0)
        case .oscilloscopePhosphor:
            return CGColor(red: 0.020, green: 0.078, blue: 0.047, alpha: 1.0)
        case .retroPCB:
            return CGColor(red: 0.039, green: 0.102, blue: 0.063, alpha: 1.0)
        case .monochrome:
            return isDark
                ? CGColor(red: 0.03, green: 0.03, blue: 0.035, alpha: 1.0)
                : CGColor(red: 0.08, green: 0.08, blue: 0.095, alpha: 1.0)
        }
    }

    public var lcdForeground: CGColor {
        switch themePreset {
        case .xcodeBlue:
            return CGColor(red: 0.35, green: 0.90, blue: 1.0, alpha: 1.0)
        case .midnightBlueprint:
            return CGColor(red: 0.337, green: 0.800, blue: 0.949, alpha: 1.0)
        case .warmLabPaper:
            return CGColor(red: 0.525, green: 0.937, blue: 0.675, alpha: 1.0)
        case .oscilloscopePhosphor:
            return CGColor(red: 0.290, green: 0.871, blue: 0.502, alpha: 1.0)
        case .retroPCB:
            return CGColor(red: 0.984, green: 0.749, blue: 0.141, alpha: 1.0)
        case .monochrome:
            return CGColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1.0)
        }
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

    /// The one voltage color used by wires, pins, holes, exports and the legend.
    public func voltageColor(for voltage: Double) -> CGColor {
        let rgb = VoltageColorScale.color(for: voltage, onDarkBackground: isDark)
        return CGColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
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
