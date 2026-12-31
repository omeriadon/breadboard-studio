import Foundation

/// A copper or drilled shape in millimetres, used for clearance and connectivity.
public enum PCBShape: Hashable, Sendable {
    /// A segment thickened by `radius`; a circle when both ends match.
    case capsule(PCBPointMM, PCBPointMM, radius: Double)
    /// An axis-aligned rectangle.
    case box(center: PCBPointMM, halfWidth: Double, halfHeight: Double)

    public static func circle(_ center: PCBPointMM, diameter: Double) -> PCBShape {
        .capsule(center, center, radius: diameter / 2)
    }

    /// Edge-to-edge distance in millimetres; zero or negative when the shapes touch or overlap.
    public func gap(to other: PCBShape) -> Double {
        switch (self, other) {
        case let (.capsule(a, b, r), .capsule(c, d, s)):
            return Self.distance(a, b, c, d) - r - s
        case let (.capsule(a, b, r), .box(center, w, h)),
             let (.box(center, w, h), .capsule(a, b, r)):
            let corners = [(-w, -h), (w, -h), (w, h), (-w, h)].map {
                PCBPointMM(x: center.x + $0.0, y: center.y + $0.1)
            }
            func inside(_ p: PCBPointMM) -> Bool {
                abs(p.x - center.x) <= w && abs(p.y - center.y) <= h
            }
            if inside(a) || inside(b) {
                return -r
            }
            let edges = (0..<4).map { Self.distance(a, b, corners[$0], corners[($0 + 1) % 4]) }
            return (edges.min() ?? 0) - r
        case let (.box(p, w, h), .box(q, v, g)):
            return hypot(max(abs(p.x - q.x) - w - v, 0), max(abs(p.y - q.y) - h - g, 0))
        }
    }

    public static func distance(_ point: PCBPointMM, toSegment a: PCBPointMM, _ b: PCBPointMM) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared == 0 ? 0 : min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared, 0), 1)
        return hypot(point.x - a.x - t * dx, point.y - a.y - t * dy)
    }

    private static func distance(_ a: PCBPointMM, _ b: PCBPointMM, _ c: PCBPointMM, _ d: PCBPointMM) -> Double {
        func side(_ p: PCBPointMM, _ q: PCBPointMM, _ r: PCBPointMM) -> Double {
            let cross = (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
            return abs(cross) < 1e-9 ? 0 : (cross > 0 ? 1 : -1)
        }
        if side(a, b, c) * side(a, b, d) < 0, side(c, d, a) * side(c, d, b) < 0 {
            return 0
        }
        return min(
            distance(a, toSegment: c, d),
            distance(b, toSegment: c, d),
            distance(c, toSegment: a, b),
            distance(d, toSegment: a, b)
        )
    }
}

/// A pad as fabricated, from a placed footprint or from a part drawn directly on a board.
public struct PCBCopperPad: Hashable, Sendable {
    public var componentID: UUID
    public var reference: String
    public var pinID: String?
    public var pinLabel: String
    public var number: String
    public var center: PCBPointMM
    public var halfWidthMM: Double
    public var halfHeightMM: Double
    public var shape: PCBPadShape
    public var drillMM: Double
    public var layers: [PCBCopperLayer]
    public var boardID: UUID?

    public var copper: PCBShape {
        shape == .round
            ? .circle(center, diameter: halfWidthMM * 2)
            : .box(center: center, halfWidth: halfWidthMM, halfHeight: halfHeightMM)
    }
}

/// A mounting hole through a board.
public struct PCBMountingHole: Hashable, Sendable {
    public var center: PCBPointMM
    public var boardID: UUID

    public var shape: PCBShape {
        .circle(center, diameter: PCBGeometry.mountingHoleDrillMM)
    }
}

/// Silkscreen artwork for one part.
public struct PCBPartMarking: Hashable, Sendable {
    public var componentID: UUID
    public var outline: [PCBPointMM]
    public var reference: String
    public var side: PCBCopperLayer
}

/// Everything physical on the layout, resolved to millimetres.
///
/// A component with a placed footprint uses that footprint's pads. A component without one that
/// sits on a board gets a round through-hole pad under each pin, as before footprints existed.
public struct PCBCopperModel: Sendable {
    public private(set) var pads: [PCBCopperPad] = []
    public private(set) var holes: [PCBMountingHole] = []
    public private(set) var markings: [PCBPartMarking] = []

    public init(document: CircuitDocument, catalog: ComponentCatalog = .shared) {
        let footprints = Set(document.pcbFootprints.map(\.componentID))

        for placement in document.pcbFootprints {
            let component = document.component(id: placement.componentID)
            let descriptor = component.flatMap { document.descriptor(for: $0.typeID, catalog: catalog) }
            let reference = component?.label ?? placement.reference
            let boardID = placement.boardID ?? document.pcbBoards.first {
                Self.contains($0, placement.positionMM)
            }?.id
            for pad in placement.pads {
                let half = placement.halfExtents(of: pad)
                pads.append(PCBCopperPad(
                    componentID: placement.componentID,
                    reference: reference,
                    pinID: pad.pinID,
                    pinLabel: descriptor?.pins.first { $0.id == pad.pinID }?.label ?? pad.number,
                    number: pad.number,
                    center: placement.worldPosition(of: pad.offsetMM),
                    halfWidthMM: half.width,
                    halfHeightMM: half.height,
                    shape: pad.shape,
                    drillMM: pad.drillMM,
                    layers: pad.isThroughHole ? PCBCopperLayer.allCases : [placement.side],
                    boardID: boardID
                ))
            }
            let outline = placement.courtyard()
            markings.append(PCBPartMarking(
                componentID: placement.componentID,
                outline: outline + outline.prefix(1),
                reference: reference,
                side: placement.side
            ))
        }

        for component in document.components where component.typeID != "ground" && !footprints.contains(component.id) {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else {
                continue
            }
            let positions = descriptor.pins.map { component.worldPosition(for: $0) }
            guard let board = document.pcbBoards.first(where: { board in positions.allSatisfy { board.contains($0) } }) else {
                continue
            }
            for (index, pin) in descriptor.pins.enumerated() {
                pads.append(PCBCopperPad(
                    componentID: component.id,
                    reference: component.label,
                    pinID: pin.id,
                    pinLabel: pin.label,
                    number: "\(index + 1)",
                    center: PCBPointMM(positions[index]),
                    halfWidthMM: PCBGeometry.padDiameterMM / 2,
                    halfHeightMM: PCBGeometry.padDiameterMM / 2,
                    shape: .round,
                    drillMM: PCBGeometry.padDrillMM,
                    layers: PCBCopperLayer.allCases,
                    boardID: board.id
                ))
            }
            let size = descriptor.bodySize
            let outline = [(0, 0), (size.width, 0), (size.width, size.height), (0, size.height), (0, 0)].map {
                PCBPointMM(component.position + GridPoint(x: $0.0, y: $0.1).rotated(by: component.rotation))
            }
            markings.append(PCBPartMarking(componentID: component.id, outline: outline, reference: component.label, side: .frontCopper))
        }

        holes = document.pcbBoards.flatMap { board in
            board.mountingHolePositions.map { PCBMountingHole(center: PCBPointMM($0), boardID: board.id) }
        }
    }

    private static func contains(_ board: PCBBoardInstance, _ point: PCBPointMM) -> Bool {
        let origin = PCBPointMM(board.position)
        let end = PCBPointMM(board.position + GridPoint(x: board.size.width, y: board.size.height))
        return point.x >= origin.x && point.x <= end.x && point.y >= origin.y && point.y <= end.y
    }
}
