import Foundation

/// A discrete point on the circuit grid.
/// 1 grid unit corresponds to 2.54mm (0.1 inch) — standard breadboard and DIP IC pin pitch!
public struct GridPoint: Hashable, Codable, Sendable {
    public var x: Int
    public var y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }

    public static let zero = GridPoint(x: 0, y: 0)

    public static func + (lhs: GridPoint, rhs: GridPoint) -> GridPoint {
        GridPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func - (lhs: GridPoint, rhs: GridPoint) -> GridPoint {
        GridPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public func rotated(by rotation: Rotation) -> GridPoint {
        switch rotation {
        case .deg0: return self
        case .deg90: return GridPoint(x: -y, y: x)
        case .deg180: return GridPoint(x: -x, y: -y)
        case .deg270: return GridPoint(x: y, y: -x)
        }
    }

    public func manhattanDistance(to other: GridPoint) -> Int {
        abs(x - other.x) + abs(y - other.y)
    }

    public func toCanvasPoint(gridPitch: Double = CircuitMetrics.gridPitch) -> CGPoint {
        CGPoint(x: Double(x) * gridPitch, y: Double(y) * gridPitch)
    }

    public static func fromCanvasPoint(_ point: CGPoint, gridPitch: Double = CircuitMetrics.gridPitch) -> GridPoint {
        GridPoint(
            x: Int((point.x / gridPitch).rounded()),
            y: Int((point.y / gridPitch).rounded())
        )
    }
}

public struct GridSize: Hashable, Codable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public enum Rotation: Int, CaseIterable, Hashable, Codable, Sendable {
    case deg0 = 0
    case deg90 = 90
    case deg180 = 180
    case deg270 = 270

    public var nextClockwise: Rotation {
        switch self {
        case .deg0: return .deg90
        case .deg90: return .deg180
        case .deg180: return .deg270
        case .deg270: return .deg0
        }
    }

    public var nextCounterClockwise: Rotation {
        switch self {
        case .deg0: return .deg270
        case .deg90: return .deg0
        case .deg180: return .deg90
        case .deg270: return .deg180
        }
    }

    public var radians: Double {
        Double(rawValue) * .pi / 180.0
    }
}

public enum CircuitMetrics {
    /// Visual distance between adjacent grid / breadboard holes in canvas points.
    public static let gridPitch: Double = 24.0
}
