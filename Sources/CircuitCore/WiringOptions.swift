import Foundation

/// How a new wire finds its way while it is drawn.
public enum WireRoutingMode: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case direct
    case autoRoute

    public var id: String { rawValue }
    public var title: String { self == .direct ? "Direct" : "Auto-Route" }
}

/// How two wires that cross without connecting are drawn.
public enum WireCrossingStyle: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case plain
    case hop
    case gap

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .plain: "Plain"
        case .hop: "Hop"
        case .gap: "Gap"
        }
    }
}

public enum WireCornerStyle: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case square
    case rounded
    case chamfered

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .square: "Square"
        case .rounded: "Rounded"
        case .chamfered: "45°"
        }
    }
}

/// The dot drawn where three or more wire ends meet.
public enum JunctionDotSize: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case off
    case small
    case medium
    case large

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .off: "Off"
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }

    /// Radius in canvas points for wires of `wireWidth`; `nil` draws no dot.
    public func radius(wireWidth: Double) -> Double? {
        let medium = max(4.2, min(9.0, wireWidth * 1.48))
        switch self {
        case .off: return nil
        case .small: return medium * 0.72
        case .medium: return medium
        case .large: return medium * 1.4
        }
    }
}

/// Which way current is shown moving. The simulation itself is the same either way.
public enum CurrentDirection: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case conventional
    case electron

    public var id: String { rawValue }
    public var title: String {
        self == .conventional ? "Conventional (+ to −)" : "Electron Flow (− to +)"
    }

    /// Multiplies a positive-to-negative current to get the direction of travel on screen.
    public var sign: Double { self == .conventional ? 1 : -1 }
}

/// How wires are drawn, on screen and in exports.
public struct WireAppearance: Hashable, Sendable {
    public var crossing: WireCrossingStyle
    public var corner: WireCornerStyle
    public var junction: JunctionDotSize

    public init(
        crossing: WireCrossingStyle = .plain,
        corner: WireCornerStyle = .rounded,
        junction: JunctionDotSize = .medium
    ) {
        self.crossing = crossing
        self.corner = corner
        self.junction = junction
    }
}
