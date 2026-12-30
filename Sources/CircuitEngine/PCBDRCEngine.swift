import Foundation
import CircuitCore

/// Design rule check for the PCB layout.
public enum PCBDRCEngine {
    public static func check(
        document: CircuitDocument,
        minClearanceMM: Double = 0.2,
        minTraceWidthMM: Double = 0.2,
        catalog: ComponentCatalog = .shared
    ) -> [SimulationDiagnostic] {
        var found: [SimulationDiagnostic] = []
        func add(_ severity: DiagnosticSeverity, _ message: String, _ componentID: UUID? = nil) {
            let diagnostic = SimulationDiagnostic.make(severity, message, componentID)
            if !found.contains(diagnostic) {
                found.append(diagnostic)
            }
        }
        let traces = document.pcbTraces.filter { !$0.points.isEmpty }

        for trace in traces where trace.widthMM < minTraceWidthMM - 1e-9 {
            add(.error, "\(name(trace)) is \(millimetres(trace.widthMM)) wide, below the \(millimetres(minTraceWidthMM)) minimum.")
        }

        for (index, first) in traces.enumerated() {
            for second in traces.dropFirst(index + 1) where first.layer == second.layer && !isSameNet(first, second) {
                var closest = Double.infinity
                for a in first.segments {
                    for b in second.segments {
                        closest = min(closest, PCBGeometry.distance(between: a, and: b))
                    }
                }
                let gap = closest * PCBGeometry.millimetresPerGridUnit - (first.widthMM + second.widthMM) / 2
                if gap < minClearanceMM - 1e-9 {
                    add(.error, "\(name(first)) and \(name(second)) on \(first.layer.rawValue) are \(millimetres(max(gap, 0))) apart, below the \(millimetres(minClearanceMM)) clearance.")
                }
            }
        }

        guard !document.pcbBoards.isEmpty else {
            return found
        }
        func isOnBoard(_ point: GridPoint) -> Bool {
            document.pcbBoards.contains { $0.contains(point) }
        }

        for via in document.pcbVias where !isOnBoard(via.position) {
            add(.error, "A via at (\(via.position.x), \(via.position.y)) is outside every board outline.")
        }
        for trace in traces where !trace.points.allSatisfy(isOnBoard) {
            add(.error, "\(name(trace)) leaves the board outline.")
        }

        var parts: [(component: ComponentInstance, pins: [(PinDefinition, GridPoint)])] = []
        for component in document.components where component.typeID != "ground" {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else {
                continue
            }
            parts.append((component, descriptor.pins.map { ($0, component.worldPosition(for: $0)) }))
        }

        for part in parts {
            // Parts plugged into a breadboard are not meant to be on the PCB.
            let outside = part.pins.filter { pin, position in
                !isOnBoard(position) && !document.breadboards.contains { $0.hole(atWorldPoint: position) != nil }
            }
            if !outside.isEmpty {
                let labels = outside.map { $0.0.label }.joined(separator: ", ")
                add(.error, "\(part.component.label) has pins outside the board outline: \(labels).", part.component.id)
            }
        }

        var builder = NetlistBuilder(document: document, catalog: catalog)
        let netlist = builder.build()
        for board in document.pcbBoards {
            let copper = copperClusters(document: document, traces: traces, board: board, pads: parts.flatMap { $0.pins.map(\.1) })
            var pinsOfNet: [Int: [(component: ComponentInstance, label: String, cluster: Int)]] = [:]
            for part in parts {
                for (pin, position) in part.pins where board.contains(position) {
                    if let net = netlist.net(part.component.id, pin.id), let cluster = copper[position] {
                        pinsOfNet[net, default: []].append((part.component, pin.label, cluster))
                    }
                }
            }
            for net in pinsOfNet.keys.sorted() {
                let pins = pinsOfNet[net] ?? []
                guard let first = pins.first, let stray = pins.first(where: { $0.cluster != first.cluster }) else {
                    continue
                }
                add(.warning, "Unrouted on \(board.label): \(first.component.label) pin \(first.label) to \(stray.component.label) pin \(stray.label) has no copper path.", stray.component.id)
            }
        }
        return found
    }

    private static func name(_ trace: PCBTrace) -> String {
        trace.netName.isEmpty ? "An unnamed trace" : "Trace \(trace.netName)"
    }

    private static func millimetres(_ value: Double) -> String {
        String(format: "%.2f mm", value)
    }

    /// Unnamed traces count as one net only where they share a point.
    private static func isSameNet(_ a: PCBTrace, _ b: PCBTrace) -> Bool {
        guard a.netName == b.netName else {
            return false
        }
        return !a.netName.isEmpty || !Set(a.points).isDisjoint(with: b.points)
    }

    /// For every pad on the board, an identifier shared by all pads joined to it in copper.
    private static func copperClusters(
        document: CircuitDocument,
        traces: [PCBTrace],
        board: PCBBoardInstance,
        pads: [GridPoint]
    ) -> [GridPoint: Int] {
        var sets = UnionFind()
        var padSet: [GridPoint: Int] = [:]
        for pad in pads where board.contains(pad) && padSet[pad] == nil {
            padSet[pad] = sets.makeSet()
        }
        let traceSets = traces.map { _ in sets.makeSet() }

        func touches(_ trace: PCBTrace, _ point: GridPoint) -> Bool {
            trace.segments.contains { PCBGeometry.distance(from: point, toSegment: $0.start, $0.end) < 1e-9 }
        }

        // Through-hole pads reach both layers.
        for (index, trace) in traces.enumerated() {
            for (point, set) in padSet where touches(trace, point) {
                sets.union(traceSets[index], set)
            }
            for (otherIndex, other) in traces.enumerated() where otherIndex > index && other.layer == trace.layer {
                let joined = trace.segments.contains { a in
                    other.segments.contains { b in PCBGeometry.distance(between: a, and: b) < 1e-9 }
                }
                if joined {
                    sets.union(traceSets[index], traceSets[otherIndex])
                }
            }
        }
        for via in document.pcbVias {
            var joined: Int?
            let touching = traces.indices.filter { touches(traces[$0], via.position) }.map { traceSets[$0] }
                + (padSet[via.position].map { [$0] } ?? [])
            for set in touching {
                if let joined {
                    sets.union(joined, set)
                } else {
                    joined = set
                }
            }
        }
        return padSet.mapValues { sets.find($0) }
    }
}
