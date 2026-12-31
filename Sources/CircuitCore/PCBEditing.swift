import Foundation

/// Hand edits to the board layout.
public enum PCBEditing {
    /// Footprints and route corners snap to half a grid unit (50 mil).
    public static let snapMM = PCBGeometry.millimetresPerGridUnit / 2

    public static func snapped(_ point: PCBPointMM, to step: Double = snapMM) -> PCBPointMM {
        PCBPointMM(x: (point.x / step).rounded() * step, y: (point.y / step).rounded() * step)
    }

    /// Moves a footprint's anchor and re-homes it to whichever board is under it.
    public static func moveFootprint(componentID: UUID, to position: PCBPointMM, in document: inout CircuitDocument) {
        guard let index = document.pcbFootprints.firstIndex(where: { $0.componentID == componentID }) else { return }
        document.pcbFootprints[index].positionMM = position
        document.pcbFootprints[index].boardID = document.pcbBoards.first { board in
            let origin = PCBPointMM(board.position)
            let end = PCBPointMM(board.position + GridPoint(x: board.size.width, y: board.size.height))
            return position.x >= origin.x && position.x <= end.x && position.y >= origin.y && position.y <= end.y
        }?.id
    }

    public static func rotateFootprints(componentIDs: Set<UUID>, clockwise: Bool, in document: inout CircuitDocument) {
        for index in document.pcbFootprints.indices
        where componentIDs.contains(document.pcbFootprints[index].componentID) {
            let turned = document.pcbFootprints[index].rotationDegrees + (clockwise ? 90 : -90)
            document.pcbFootprints[index].rotationDegrees = (turned + 360).truncatingRemainder(dividingBy: 360)
        }
    }

    /// The corners of an L from `start` to `end`: the long leg straight, then a 45° run into `end`.
    public static func elbow(from start: PCBPointMM, to end: PCBPointMM) -> [PCBPointMM] {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let diagonal = min(abs(dx), abs(dy))
        guard diagonal > 1e-9, abs(abs(dx) - abs(dy)) > 1e-9 else { return [end] }
        let corner = abs(dx) > abs(dy)
            ? PCBPointMM(x: end.x - diagonal * (dx < 0 ? -1 : 1), y: start.y)
            : PCBPointMM(x: start.x, y: end.y - diagonal * (dy < 0 ? -1 : 1))
        return [corner, end]
    }
}

/// A track being drawn: runs on either copper layer, joined by vias.
public struct PCBRouteDraft: Equatable, Sendable {
    public struct Run: Equatable, Sendable {
        public var layer: PCBCopperLayer
        public var points: [PCBPointMM]
    }

    public var netName: String
    public private(set) var runs: [Run]
    public private(set) var vias: [PCBPointMM] = []

    public init(start: PCBPointMM, layer: PCBCopperLayer, netName: String) {
        self.netName = netName
        runs = [Run(layer: layer, points: [start])]
    }

    public var layer: PCBCopperLayer { runs[runs.count - 1].layer }
    public var end: PCBPointMM { runs[runs.count - 1].points[runs[runs.count - 1].points.count - 1] }

    /// Runs an elbow along the grid towards `point`, finishing on it exactly (pads may be off grid).
    public mutating func extend(to point: PCBPointMM) {
        guard point.distance(to: end) > 1e-6 else { return }
        let pitch = PCBGeometry.millimetresPerGridUnit
        let from = PCBEditing.snapped(end, to: pitch)
        let to = PCBEditing.snapped(point, to: pitch)
        var added = [from]
        if from.distance(to: to) > 1e-6 {
            added += PCBEditing.elbow(from: from, to: to)
        }
        added.append(point)
        for next in added where next.distance(to: end) > 1e-6 {
            runs[runs.count - 1].points.append(next)
        }
    }

    /// Changes copper layer, leaving a via where the track has got to.
    public mutating func switchLayer(to layer: PCBCopperLayer) {
        guard layer != self.layer else { return }
        if runs[runs.count - 1].points.count == 1 {
            runs[runs.count - 1].layer = layer
            // Flipping straight back to the previous run's layer takes its via away again.
            if runs.count > 1, runs[runs.count - 2].layer == layer {
                runs.removeLast()
                vias.removeLast()
            }
            return
        }
        // Vias sit on the grid, so the track first runs to the nearest grid point.
        let via = PCBEditing.snapped(end, to: PCBGeometry.millimetresPerGridUnit)
        extend(to: via)
        vias.append(end)
        runs.append(Run(layer: layer, points: [end]))
    }

    /// Adds the track and its vias to the board. Ends off the grid keep their exact position.
    public func commit(to document: inout CircuitDocument, rules: PCBRules = PCBRules()) {
        let widthMM = rules.trackWidthMM
        func grid(_ point: PCBPointMM) -> GridPoint {
            GridPoint(
                x: Int((point.x / PCBGeometry.millimetresPerGridUnit).rounded()),
                y: Int((point.y / PCBGeometry.millimetresPerGridUnit).rounded())
            )
        }
        for run in runs where run.points.count > 1 {
            var trace = PCBTrace(layer: run.layer, widthMM: widthMM, points: [], netName: netName)
            var points = run.points[...]
            func isOffGrid(_ point: PCBPointMM) -> Bool {
                point.distance(to: PCBPointMM(grid(point))) > 1e-6
            }
            if let first = points.first, isOffGrid(first) {
                trace.leadInMM = first
                points = points.dropFirst()
            }
            if let last = points.last, isOffGrid(last) {
                trace.leadOutMM = last
                points = points.dropLast()
            }
            trace.points = points.map(grid).reduce(into: []) { if $0.last != $1 { $0.append($1) } }
            // Both ends off grid with nothing between still needs a grid point to hang them on.
            if trace.points.isEmpty, let first = run.points.first {
                trace.points = [grid(first)]
            }
            document.pcbTraces.append(trace)
        }
        for via in vias {
            document.pcbVias.append(PCBVia(
                position: grid(via), drillMM: rules.viaDrillMM, outerDiameterMM: rules.viaDiameterMM))
        }
    }
}
