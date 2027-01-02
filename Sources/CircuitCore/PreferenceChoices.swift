import Foundation

/// What the app shows when it starts.
public enum LaunchBehavior: String, CaseIterable, Codable, Sendable {
    case welcome, newCircuit, reopenLast

    public var title: String {
        switch self {
        case .welcome: "Welcome"
        case .newCircuit: "New circuit"
        case .reopenLast: "Last circuit"
        }
    }
}

/// What a new tab or a new circuit starts with.
public enum NewDocumentKind: String, CaseIterable, Codable, Sendable {
    case freeForm, breadboard

    public var title: String { self == .freeForm ? "Free-form" : "Breadboard" }
}

/// How dragging across empty canvas selects.
public enum BoxSelectionRule: String, CaseIterable, Codable, Sendable {
    case touching, enclosed, byDirection, lasso

    public var title: String {
        switch self {
        case .touching: "Crossing"
        case .enclosed: "Window"
        case .byDirection: "By direction"
        case .lasso: "Lasso"
        }
    }

    public var systemImage: String {
        switch self {
        case .touching: "rectangle.dashed"
        case .enclosed: "rectangle.inset.filled"
        case .byDirection: "arrow.left.and.right.square"
        case .lasso: "lasso"
        }
    }

    public var explanation: String {
        switch self {
        case .touching: "Picks everything the box touches"
        case .enclosed: "Picks only what is wholly inside the box"
        case .byDirection: "Drag right for a window, left for a crossing box"
        case .lasso: "Picks what is wholly inside the loop you draw"
        }
    }

    /// Whether an item must lie wholly inside the box. `leftward` is a drag from right to left.
    public func needsEnclosure(leftward: Bool) -> Bool {
        switch self {
        case .touching: false
        case .enclosed, .lasso: true
        case .byDirection: !leftward
        }
    }
}

/// How finely the simulator divides each moment of time.
public enum SimulationAccuracy: String, CaseIterable, Codable, Sendable {
    case fast, normal, fine

    public var title: String {
        switch self {
        case .fast: "Fast"
        case .normal: "Normal"
        case .fine: "Fine"
        }
    }

    /// The most steps one screen frame may be split into.
    public var maximumSubsteps: Int {
        switch self {
        case .fast: 200
        case .normal: 2_000
        case .fine: 10_000
        }
    }
}

/// The least serious simulation problem still shown.
public enum ProblemLevel: String, CaseIterable, Codable, Sendable {
    case all, warnings, errors

    public var title: String {
        switch self {
        case .all: "All"
        case .warnings: "Warnings"
        case .errors: "Errors"
        }
    }
}

/// The colours exported pictures use.
public enum ExportAppearance: String, CaseIterable, Codable, Sendable {
    case match, light, dark

    public var title: String {
        switch self {
        case .match: "As on screen"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// The copper sizes new tracks and vias are made with, and the spacing the board check enforces.
public struct PCBRules: Equatable, Hashable, Sendable {
    public var trackWidthMM: Double
    public var clearanceMM: Double
    public var viaDiameterMM: Double
    public var viaDrillMM: Double

    public static let trackWidths = [0.2, 0.25, 0.3, 0.4, 0.5, 0.8, 1.0]
    public static let clearances = [0.15, 0.2, 0.25, 0.3, 0.5]
    public static let viaDiameters = [0.6, 0.8, 1.0, 1.2]
    public static let viaDrills = [0.3, 0.4, 0.5, 0.6]

    public init(trackWidthMM: Double = 0.4, clearanceMM: Double = 0.2, viaDiameterMM: Double = 0.8, viaDrillMM: Double = 0.4) {
        self.trackWidthMM = trackWidthMM
        self.clearanceMM = clearanceMM
        self.viaDiameterMM = viaDiameterMM
        // A hole has to leave a ring of copper around it.
        self.viaDrillMM = min(viaDrillMM, max(0.3, viaDiameterMM - 0.3))
    }
}
