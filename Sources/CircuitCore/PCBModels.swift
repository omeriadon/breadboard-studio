import Foundation

/// Solder mask finish of a printed circuit board.
public enum PCBSolderMaskColor: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case classicGreen
    case matteBlack
    case midnightBlue
    case oshPurple
    case crimsonRed
    case arcticWhite

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classicGreen: return "Classic Green"
        case .matteBlack: return "Matte Black"
        case .midnightBlue: return "Midnight Blue"
        case .oshPurple: return "OSH Purple"
        case .crimsonRed: return "Crimson Red"
        case .arcticWhite: return "Arctic White"
        }
    }
}

/// One of the two copper layers. The raw value is the usual CAD layer name.
public enum PCBCopperLayer: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case frontCopper = "F.Cu"
    case backCopper = "B.Cu"

    public var id: String { rawValue }
}

/// A board outline on the grid. `position` is its top-left corner and `size` is in grid units.
public struct PCBBoardInstance: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var label: String
    public var position: GridPoint
    public var size: GridSize
    public var solderMask: PCBSolderMaskColor
    public var hasGroundPlane: Bool
    public var mountingHoles: Bool

    public init(
        id: UUID = UUID(),
        label: String,
        position: GridPoint,
        size: GridSize,
        solderMask: PCBSolderMaskColor = .classicGreen,
        hasGroundPlane: Bool = false,
        mountingHoles: Bool = true
    ) {
        self.id = id
        self.label = label
        self.position = position
        self.size = size
        self.solderMask = solderMask
        self.hasGroundPlane = hasGroundPlane
        self.mountingHoles = mountingHoles
    }

    /// Whether `point` lies on the board, edges included.
    public func contains(_ point: GridPoint) -> Bool {
        point.x >= position.x && point.x <= position.x + size.width
            && point.y >= position.y && point.y <= position.y + size.height
    }

    /// Centres of the four mounting holes, one grid unit in from each corner.
    public var mountingHolePositions: [GridPoint] {
        guard mountingHoles, size.width >= 2, size.height >= 2 else {
            return []
        }
        let left = position.x + 1
        let right = position.x + size.width - 1
        let top = position.y + 1
        let bottom = position.y + size.height - 1
        return [
            GridPoint(x: left, y: top),
            GridPoint(x: right, y: top),
            GridPoint(x: left, y: bottom),
            GridPoint(x: right, y: bottom)
        ]
    }
}

/// A plated hole that joins the two copper layers.
public struct PCBVia: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var position: GridPoint
    public var drillMM: Double
    public var outerDiameterMM: Double

    public init(id: UUID = UUID(), position: GridPoint, drillMM: Double = 0.4, outerDiameterMM: Double = 0.8) {
        self.id = id
        self.position = position
        self.drillMM = drillMM
        self.outerDiameterMM = outerDiameterMM
    }
}

/// A point on the board in millimetres, in canvas orientation (Y grows downward).
public struct PCBPointMM: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(_ point: GridPoint) {
        x = Double(point.x) * PCBGeometry.millimetresPerGridUnit
        y = Double(point.y) * PCBGeometry.millimetresPerGridUnit
    }

    public func distance(to other: PCBPointMM) -> Double {
        hypot(x - other.x, y - other.y)
    }
}

/// A copper track: a polyline through grid points on one layer.
///
/// `leadInMM` and `leadOutMM` optionally extend the ends to exact millimetre positions, for pads
/// that do not sit on the grid.
public struct PCBTrace: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var layer: PCBCopperLayer
    public var widthMM: Double
    public var points: [GridPoint]
    public var netName: String
    public var leadInMM: PCBPointMM?
    public var leadOutMM: PCBPointMM?
    /// The exact centre line, for tracks that bend off the grid. When set it replaces `points`
    /// and the lead-in and lead-out; `points` then holds the nearest grid points.
    public var pathMM: [PCBPointMM]?

    public init(
        id: UUID = UUID(),
        layer: PCBCopperLayer,
        widthMM: Double = 0.4,
        points: [GridPoint],
        netName: String = "",
        leadInMM: PCBPointMM? = nil,
        leadOutMM: PCBPointMM? = nil,
        pathMM: [PCBPointMM]? = nil
    ) {
        self.id = id
        self.layer = layer
        self.widthMM = widthMM
        self.points = points
        self.netName = netName
        self.leadInMM = leadInMM
        self.leadOutMM = leadOutMM
        self.pathMM = pathMM
    }

    /// A track through exact millimetre positions.
    public init(id: UUID = UUID(), layer: PCBCopperLayer, widthMM: Double = 0.4, path: [PCBPointMM], netName: String) {
        let pitch = PCBGeometry.millimetresPerGridUnit
        let grid = path.map { GridPoint(x: Int(($0.x / pitch).rounded()), y: Int(($0.y / pitch).rounded())) }
        let onGrid = zip(path, grid).allSatisfy { $0.distance(to: PCBPointMM($1)) < 1e-6 }
        self.init(
            id: id, layer: layer, widthMM: widthMM,
            points: grid.reduce(into: []) { if $0.last != $1 { $0.append($1) } },
            netName: netName, pathMM: onGrid ? nil : path
        )
    }

    /// The centre line in millimetres, lead-in and lead-out included.
    public var pointsMM: [PCBPointMM] {
        pathMM ?? (leadInMM.map { [$0] } ?? []) + points.map(PCBPointMM.init) + (leadOutMM.map { [$0] } ?? [])
    }

    /// Consecutive point pairs. A single-point trace is one zero-length segment.
    public var segments: [(start: GridPoint, end: GridPoint)] {
        if points.count == 1 {
            return [(points[0], points[0])]
        }
        return zip(points, points.dropFirst()).map { ($0, $1) }
    }
}

/// Plane geometry shared by the design rule check and the exporters.
public enum PCBGeometry {
    /// One grid unit is 0.1 inch.
    public static let millimetresPerGridUnit = 2.54
    /// Through-hole component pad and drill sizes.
    public static let padDiameterMM = 1.7
    public static let padDrillMM = 1.0
    public static let mountingHoleDrillMM = 3.2

    /// Distance from `point` to the segment `start`–`end`, in grid units.
    public static func distance(from point: GridPoint, toSegment start: GridPoint, _ end: GridPoint) -> Double {
        let dx = Double(end.x - start.x)
        let dy = Double(end.y - start.y)
        let px = Double(point.x - start.x)
        let py = Double(point.y - start.y)
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared == 0 ? 0 : min(max((px * dx + py * dy) / lengthSquared, 0), 1)
        return hypot(px - t * dx, py - t * dy)
    }

    /// Shortest distance between two segments, in grid units. Zero when they cross or touch.
    public static func distance(between a: (start: GridPoint, end: GridPoint), and b: (start: GridPoint, end: GridPoint)) -> Double {
        func side(_ p: GridPoint, _ q: GridPoint, _ r: GridPoint) -> Int {
            ((q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)).signum()
        }
        let crosses = side(a.start, a.end, b.start) * side(a.start, a.end, b.end) < 0
            && side(b.start, b.end, a.start) * side(b.start, b.end, a.end) < 0
        if crosses {
            return 0
        }
        return min(
            distance(from: a.start, toSegment: b.start, b.end),
            distance(from: a.end, toSegment: b.start, b.end),
            distance(from: b.start, toSegment: a.start, a.end),
            distance(from: b.end, toSegment: a.start, a.end)
        )
    }
}
