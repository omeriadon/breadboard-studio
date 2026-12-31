import Foundation
import CircuitCore

/// One thing the board check found, and where to look.
public struct PCBProblem: Identifiable, Hashable, Sendable {
    public var severity: DiagnosticSeverity
    public var message: String
    public var componentID: UUID?
    public var position: PCBPointMM?

    public var id: String { message }
}

/// Design rule check for the PCB layout.
public enum PCBDRCEngine {
    public static func check(
        document: CircuitDocument,
        minClearanceMM: Double = 0.2,
        minTraceWidthMM: Double = 0.2,
        catalog: ComponentCatalog = .shared,
        minDrillMM: Double = 0.3,
        minAnnularRingMM: Double = 0.13,
        minEdgeClearanceMM: Double = 0.2
    ) -> [SimulationDiagnostic] {
        problems(
            document: document, minClearanceMM: minClearanceMM, minTraceWidthMM: minTraceWidthMM,
            catalog: catalog, minDrillMM: minDrillMM, minAnnularRingMM: minAnnularRingMM,
            minEdgeClearanceMM: minEdgeClearanceMM
        ).map { SimulationDiagnostic.make($0.severity, $0.message, $0.componentID) }
    }

    /// The same check with the place of each problem, so it can be shown on the board.
    public static func problems(
        document: CircuitDocument,
        minClearanceMM: Double = 0.2,
        minTraceWidthMM: Double = 0.2,
        catalog: ComponentCatalog = .shared,
        minDrillMM: Double = 0.3,
        minAnnularRingMM: Double = 0.13,
        minEdgeClearanceMM: Double = 0.2
    ) -> [PCBProblem] {
        var found: [PCBProblem] = []
        var reported: Set<String> = []
        func add(_ severity: DiagnosticSeverity, _ message: String, _ componentID: UUID? = nil, at position: PCBPointMM? = nil) {
            if reported.insert(message).inserted {
                let place = position ?? document.pcbFootprints.first { $0.componentID == componentID }?.positionMM
                found.append(PCBProblem(severity: severity, message: message, componentID: componentID, position: place))
            }
        }

        let traces = document.pcbTraces.filter { !$0.points.isEmpty }
        let model = PCBCopperModel(document: document, catalog: catalog)
        let nets = PCBSyncEngine.logicalNets(document: document, catalog: catalog)

        for trace in traces where trace.widthMM < minTraceWidthMM - 1e-9 {
            add(.error, "\(name(trace)) is \(millimetres(trace.widthMM)) wide, below the \(millimetres(minTraceWidthMM)) minimum.", at: trace.pointsMM.first)
        }
        for via in document.pcbVias {
            checkDrill(
                "The via at (\(via.position.x), \(via.position.y))",
                drill: via.drillMM, outer: via.outerDiameterMM, componentID: nil, at: PCBPointMM(via.position)
            )
        }
        for pad in model.pads where pad.drillMM > 0 {
            checkDrill(
                "\(pad.reference) pad \(pad.number)",
                drill: pad.drillMM, outer: 2 * min(pad.halfWidthMM, pad.halfHeightMM), componentID: pad.componentID, at: pad.center
            )
        }
        func checkDrill(_ what: String, drill: Double, outer: Double, componentID: UUID?, at position: PCBPointMM) {
            if drill < minDrillMM - 1e-9 {
                add(.error, "\(what) has a \(millimetres(drill)) drill, below the \(millimetres(minDrillMM)) minimum.", componentID, at: position)
            }
            if (outer - drill) / 2 < minAnnularRingMM - 1e-9 {
                add(.error, "\(what) has a \(millimetres(max((outer - drill) / 2, 0))) annular ring, below the \(millimetres(minAnnularRingMM)) minimum.", componentID, at: position)
            }
        }

        let items = copperItems(pads: model.pads, traces: traces, vias: document.pcbVias, nets: nets)

        // Items the designer joined on purpose: an end or a via landing on other copper.
        var sets = UnionFind()
        for _ in items {
            _ = sets.makeSet()
        }
        for i in items.indices {
            for j in items.indices where j > i && isJoined(items[i], items[j]) {
                sets.union(i, j)
            }
        }
        let group = items.indices.map { sets.find($0) }
        var padNets: [Int: Set<String>] = [:]
        var traceNames: [Int: Set<String>] = [:]
        for (index, item) in items.enumerated() {
            if let net = item.padNet {
                padNets[group[index], default: []].insert(net)
            }
            if !item.netName.isEmpty {
                traceNames[group[index], default: []].insert(item.netName)
            }
        }
        for key in Set(group).sorted() {
            let joined = padNets[key] ?? []
            let names = joined.count > 1 ? joined : (joined.isEmpty ? traceNames[key] ?? [] : [])
            if names.count > 1 {
                let spot = items.indices.first { group[$0] == key && items[$0].kind == .trace }.map { items[$0].anchors[0] }
                add(.error, "Copper shorts \(names.sorted().joined(separator: " and ")).", at: spot)
            }
        }

        func isSameNet(_ i: Int, _ j: Int) -> Bool {
            if group[i] == group[j] {
                return true
            }
            let a = padNets[group[i]] ?? []
            let b = padNets[group[j]] ?? []
            if !a.isEmpty, !b.isEmpty {
                return !a.isDisjoint(with: b)
            }
            let left = a.isEmpty ? traceNames[group[i]] ?? [] : a
            let right = b.isEmpty ? traceNames[group[j]] ?? [] : b
            return !left.isDisjoint(with: right)
        }

        for i in items.indices {
            for j in items.indices where j > i {
                let first = items[i]
                let second = items[j]
                // Spacing inside one footprint is set by the package.
                if let a = first.componentID, a == second.componentID {
                    continue
                }
                let shared = first.layers.filter(second.layers.contains)
                if shared.isEmpty || isSameNet(i, j) {
                    continue
                }
                let gap = smallestGap(first.shapes, second.shapes)
                if gap < 1e-9 {
                    add(.error, "\(first.name) and \(second.name) on \(shared[0].rawValue) touch, a short below the \(millimetres(minClearanceMM)) clearance.", first.componentID ?? second.componentID, at: first.anchors.first)
                } else if gap < minClearanceMM - 1e-9 {
                    add(.error, "\(first.name) and \(second.name) on \(shared[0].rawValue) are \(millimetres(gap)) apart, below the \(millimetres(minClearanceMM)) clearance.", first.componentID ?? second.componentID, at: first.anchors.first)
                }
            }
        }

        for hole in model.holes {
            for item in items {
                let gap = smallestGap(item.shapes, [hole.shape])
                if gap < minClearanceMM - 1e-9 {
                    add(.error, "\(item.name) is \(millimetres(max(gap, 0))) from a mounting hole, below the \(millimetres(minClearanceMM)) clearance.", item.componentID, at: hole.center)
                }
            }
        }

        let bounds = document.pcbFootprints.map { placement -> (PCBFootprintPlacement, Double, Double, Double, Double) in
            let corners = placement.courtyard()
            return (
                placement, corners.map(\.x).min() ?? 0, corners.map(\.y).min() ?? 0,
                corners.map(\.x).max() ?? 0, corners.map(\.y).max() ?? 0
            )
        }
        for (index, a) in bounds.enumerated() {
            for b in bounds.dropFirst(index + 1) where a.0.side == b.0.side
                && a.1 < b.3 - 1e-6 && b.1 < a.3 - 1e-6 && a.2 < b.4 - 1e-6 && b.2 < a.4 - 1e-6 {
                add(.warning, "\(a.0.reference) and \(b.0.reference) overlap.", a.0.componentID)
            }
        }

        guard !document.pcbBoards.isEmpty else {
            appendUnrouted(document: document, catalog: catalog) { add($0, $1, $2, at: $3) }
            return found
        }

        func isOnBoard(_ point: GridPoint) -> Bool {
            document.pcbBoards.contains { $0.contains(point) }
        }
        for via in document.pcbVias where !isOnBoard(via.position) {
            add(.error, "A via at (\(via.position.x), \(via.position.y)) is outside every board outline.", at: PCBPointMM(via.position))
        }
        for trace in traces where !trace.points.allSatisfy(isOnBoard) {
            add(.error, "\(name(trace)) leaves the board outline.", at: trace.pointsMM.first)
        }

        // Board edge clearance for copper that is on a board at all.
        for item in items {
            let inside = document.pcbBoards.map { edgeDistance(item.shapes, board: $0) }.max() ?? 0
            if inside < minEdgeClearanceMM - 1e-9 {
                if inside < -1e-9 {
                    add(.error, "\(item.name) crosses or lies outside the board edge.", item.componentID, at: item.anchors.first)
                } else {
                    add(.error, "\(item.name) is \(millimetres(max(inside, 0))) from the board edge, below the \(millimetres(minEdgeClearanceMM)) clearance.", item.componentID, at: item.anchors.first)
                }
            }
        }

        // Parts without a footprint whose pins are neither on a board nor in a breadboard.
        let placed = Set(document.pcbFootprints.map(\.componentID))
        for component in document.components where component.typeID != "ground" && !placed.contains(component.id) {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else {
                continue
            }
            let outside = descriptor.pins.filter { pin in
                let position = component.worldPosition(for: pin)
                return !isOnBoard(position) && !document.breadboards.contains { $0.hole(atWorldPoint: position) != nil }
            }
            // Once footprints are in use, unplaced parts are the ECO's business.
            if !outside.isEmpty, document.pcbFootprints.isEmpty {
                let labels = outside.map(\.label).joined(separator: ", ")
                add(.error, "\(component.label) has pins outside the board outline: \(labels).", component.id)
            }
        }

        appendUnrouted(document: document, catalog: catalog) { add($0, $1, $2, at: $3) }
        return found
    }

    private static func appendUnrouted(
        document: CircuitDocument,
        catalog: ComponentCatalog,
        add: (DiagnosticSeverity, String, UUID?, PCBPointMM?) -> Void
    ) {
        var seen: Set<String> = []
        for wire in PCBSyncEngine.computeRatsnest(document: document, catalog: catalog) {
            guard seen.insert("\(wire.netName)|\(wire.boardID?.uuidString ?? "")").inserted else {
                continue
            }
            let board = document.pcbBoards.first { $0.id == wire.boardID }?.label ?? "the layout"
            add(.warning, "Unrouted on \(board): \(wire.from.reference) pin \(wire.from.pinLabel) to \(wire.to.reference) pin \(wire.to.pinLabel) has no copper path.", wire.to.componentID, wire.to.positionMM)
        }
    }

    // MARK: - Copper items

    private struct Item {
        enum Kind {
            case pad
            case trace
            case via
        }

        var kind: Kind
        var name: String
        var shapes: [PCBShape]
        var layers: [PCBCopperLayer]
        var componentID: UUID?
        var padNet: String?
        var netName: String = ""
        /// Trace ends, or the centre of a pad or via.
        var anchors: [PCBPointMM]
        var halfWidth: Double = 0
        var line: [PCBPointMM] = []
    }

    private static func copperItems(
        pads: [PCBCopperPad],
        traces: [PCBTrace],
        vias: [PCBVia],
        nets: PCBSyncEngine.LogicalNets
    ) -> [Item] {
        var items: [Item] = pads.map { pad in
            var net = nets.name(pad.componentID, pad.pinID)
            if net.isEmpty {
                // An unconnected pin, or a spare pad, is a net of its own.
                net = "\(pad.reference) pin \(pad.pinID == nil ? pad.number : pad.pinLabel)"
            }
            return Item(
                kind: .pad, name: "\(pad.reference) pad \(pad.number)", shapes: [pad.copper], layers: pad.layers,
                componentID: pad.componentID, padNet: net, anchors: [pad.center]
            )
        }
        for trace in traces {
            let points = trace.pointsMM
            let segments = points.count == 1 ? [(points[0], points[0])] : Array(zip(points, points.dropFirst()))
            items.append(Item(
                kind: .trace, name: name(trace),
                shapes: segments.map { .capsule($0.0, $0.1, radius: trace.widthMM / 2) },
                layers: [trace.layer], netName: trace.netName,
                anchors: [points[0], points[points.count - 1]], halfWidth: trace.widthMM / 2, line: points
            ))
        }
        for via in vias {
            let center = PCBPointMM(via.position)
            items.append(Item(
                kind: .via, name: "The via at (\(via.position.x), \(via.position.y))",
                shapes: [.circle(center, diameter: via.outerDiameterMM)], layers: PCBCopperLayer.allCases,
                anchors: [center]
            ))
        }
        return items
    }

    private static func isJoined(_ a: Item, _ b: Item) -> Bool {
        guard a.layers.contains(where: b.layers.contains) else {
            return false
        }
        func endLands(_ trace: Item, on other: Item) -> Bool {
            trace.anchors.contains { end in
                smallestGap([.circle(end, diameter: 0.02)], other.shapes) <= 0
            }
        }
        func passesThrough(_ trace: Item, _ point: PCBPointMM) -> Bool {
            zip(trace.line, trace.line.dropFirst()).contains { PCBShape.distance(point, toSegment: $0, $1) < 0.01 }
        }
        switch (a.kind, b.kind) {
        case (.pad, .pad):
            return a.componentID == b.componentID && a.padNet == b.padNet
        case (.trace, .trace):
            return endLands(a, on: b) || endLands(b, on: a)
        case (.trace, .pad):
            return endLands(a, on: b)
        case (.pad, .trace):
            return endLands(b, on: a)
        case (.trace, .via):
            return endLands(a, on: b) || passesThrough(a, b.anchors[0])
        case (.via, .trace):
            return endLands(b, on: a) || passesThrough(b, a.anchors[0])
        case (.via, .pad), (.pad, .via):
            let (via, pad) = a.kind == .via ? (a, b) : (b, a)
            return smallestGap([.circle(via.anchors[0], diameter: 0.02)], pad.shapes) <= 0
        case (.via, .via):
            return a.anchors[0].distance(to: b.anchors[0]) < 0.01
        }
    }

    private static func smallestGap(_ a: [PCBShape], _ b: [PCBShape]) -> Double {
        var smallest = Double.infinity
        for first in a {
            for second in b {
                smallest = min(smallest, first.gap(to: second))
            }
        }
        return smallest
    }

    /// How far inside the board the copper stays; negative when it pokes out.
    private static func edgeDistance(_ shapes: [PCBShape], board: PCBBoardInstance) -> Double {
        let origin = PCBPointMM(board.position)
        let end = PCBPointMM(board.position + GridPoint(x: board.size.width, y: board.size.height))
        func inside(_ point: PCBPointMM, _ halfWidth: Double, _ halfHeight: Double) -> Double {
            min(
                point.x - halfWidth - origin.x, end.x - point.x - halfWidth,
                point.y - halfHeight - origin.y, end.y - point.y - halfHeight
            )
        }
        var smallest = Double.infinity
        for shape in shapes {
            switch shape {
            case let .capsule(a, b, radius):
                smallest = min(smallest, inside(a, radius, radius), inside(b, radius, radius))
            case let .box(center, halfWidth, halfHeight):
                smallest = min(smallest, inside(center, halfWidth, halfHeight))
            }
        }
        return smallest
    }

    private static func name(_ trace: PCBTrace) -> String {
        trace.netName.isEmpty ? "An unnamed trace" : "Trace \(trace.netName)"
    }

    private static func millimetres(_ value: Double) -> String {
        String(format: "%.2f mm", value)
    }
}
