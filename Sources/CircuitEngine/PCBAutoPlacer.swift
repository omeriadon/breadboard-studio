import CircuitCore
import Foundation

/// Puts footprints on the grid so that the connections between them are short and do not tangle,
/// with room between them for tracks and for their silkscreen names.
///
/// Parts are added one at a time, the best connected first, each at the grid position and quarter
/// turn that costs least, then every part gets a few chances to move somewhere better. The result
/// is the same every time for the same input.
public enum PCBAutoPlacer {
    private static let pitch = PCBGeometry.millimetresPerGridUnit
    private struct Box {
        var minX, minY, maxX, maxY: Double

        func offset(_ x: Double, _ y: Double) -> Box {
            Box(minX: minX + x, minY: minY + y, maxX: maxX + x, maxY: maxY + y)
        }

        func grown(_ by: Double) -> Box {
            Box(minX: minX - by, minY: minY - by, maxX: maxX + by, maxY: maxY + by)
        }

        func union(_ other: Box?) -> Box {
            guard let other else { return self }
            return Box(
                minX: min(minX, other.minX), minY: min(minY, other.minY),
                maxX: max(maxX, other.maxX), maxY: max(maxY, other.maxY)
            )
        }

        func overlaps(_ other: Box) -> Bool {
            minX < other.maxX - 1e-6 && maxX > other.minX + 1e-6
                && minY < other.maxY - 1e-6 && maxY > other.minY + 1e-6
        }
    }

    private struct Pin {
        var x, y: Double
        var net: String
        var weight: Double
    }

    /// One footprint at one rotation, relative to its anchor.
    private struct Pose {
        var degrees: Double
        var box: Box
        var pins: [Pin]
    }

    private struct Placed {
        var pose: Int
        var x, y: Double
    }

    private static func box(of points: [PCBPointMM]) -> Box {
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        return Box(minX: xs.min() ?? 0, minY: ys.min() ?? 0, maxX: xs.max() ?? 0, maxY: ys.max() ?? 0)
    }

    /// The courtyard, plus a strip above it where the name is printed.
    private static func occupied(_ footprint: PCBFootprintPlacement) -> Box {
        var result = box(of: footprint.courtyard())
        let middle = (result.minX + result.maxX) / 2
        let half = PCBSilkscreen.widthMM(of: footprint.reference) / 2
        result.minY -= PCBSilkscreen.lineHeightMM + 0.25
        result.minX = min(result.minX, middle - half)
        result.maxX = max(result.maxX, middle + half)
        return result
    }

    private static func poses(_ footprint: PCBFootprintPlacement, weights: [String: Double], turns: Bool) -> [Pose] {
        let angles = turns ? [0.0, 90, 180, 270] : [footprint.rotationDegrees]
        return angles.map { angle in
            var turned = footprint
            turned.positionMM = PCBPointMM(x: 0, y: 0)
            turned.rotationDegrees = angle
            let pins = turned.pads.map { pad in
                let point = turned.worldPosition(of: pad.offsetMM)
                return Pin(x: point.x, y: point.y, net: pad.netName, weight: weights[pad.netName] ?? 0)
            }
            return Pose(degrees: angle, box: occupied(turned), pins: pins)
        }
    }

    /// Wide nets such as ground pull less: they are easy to join from anywhere.
    private static func weights(_ footprints: [PCBFootprintPlacement]) -> [String: Double] {
        var count: [String: Int] = [:]
        for footprint in footprints {
            for pad in footprint.pads where !pad.netName.isEmpty {
                count[pad.netName, default: 0] += 1
            }
        }
        return count.filter { $0.value > 1 }.mapValues { $0 > 4 ? 0.35 : 1 }
    }

    /// Room kept between two parts; big ones need more channels around them.
    private static func spacing(_ pins: Int) -> Double {
        pins > 6 ? pitch : pitch / 2
    }

    private struct Board {
        var parts: [[Pose]]
        var placed: [Int: Placed] = [:]
        var fixed: [Box]
        var fixedPins: [Pin]
        /// Where parts may go, when the outline is already decided.
        var limit: Box?
        var holes: [PCBPointMM]

        /// The cheapest free position for `index`, given everything placed so far.
        func best(for index: Int) -> Placed? {
            var others: [(box: Box, spacing: Double)] = fixed.map { ($0, 0) }
            var nets: [String: [(x: Double, y: Double)]] = [:]
            for pin in fixedPins where !pin.net.isEmpty {
                nets[pin.net, default: []].append((pin.x, pin.y))
            }
            var spread: Box?
            for box in fixed { spread = box.union(spread) }
            var links: [(a: (x: Double, y: Double), b: (x: Double, y: Double), net: String)] = []
            for (other, place) in placed.sorted(by: { $0.key < $1.key }) where other != index {
                let pose = parts[other][place.pose]
                let box = pose.box.offset(place.x, place.y)
                others.append((box, PCBAutoPlacer.spacing(pose.pins.count)))
                spread = box.union(spread)
                for pin in pose.pins where !pin.net.isEmpty {
                    let point = (x: pin.x + place.x, y: pin.y + place.y)
                    if let nearest = nets[pin.net]?.min(by: {
                        hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y)
                    }) {
                        links.append((point, nearest, pin.net))
                    }
                    nets[pin.net, default: []].append(point)
                }
            }

            let own = parts[index]
            let gap = PCBAutoPlacer.spacing(own[0].pins.count)
            let widest = own.map { max($0.box.maxX - $0.box.minX, $0.box.maxY - $0.box.minY) }.max() ?? 0
            let reach = widest + 4 * PCBAutoPlacer.pitch
            var area = spread?.grown(reach) ?? Box(minX: 0, minY: 0, maxX: 0, maxY: 0)
            if let limit { area = limit }
            let step = PCBAutoPlacer.pitch

            var best: (cost: Double, place: Placed)?
            for (turn, pose) in own.enumerated() {
                let firstX = (limit == nil ? area.minX : limit!.minX - pose.box.minX) / step
                let lastX = (limit == nil ? area.maxX : limit!.maxX - pose.box.maxX) / step
                let firstY = (limit == nil ? area.minY : limit!.minY - pose.box.minY) / step
                let lastY = (limit == nil ? area.maxY : limit!.maxY - pose.box.maxY) / step
                guard firstX.rounded(.up) <= lastX.rounded(.down), firstY.rounded(.up) <= lastY.rounded(.down) else {
                    continue
                }
                for row in Int(firstY.rounded(.up))...Int(lastY.rounded(.down)) {
                    for column in Int(firstX.rounded(.up))...Int(lastX.rounded(.down)) {
                        let x = Double(column) * step
                        let y = Double(row) * step
                        let box = pose.box.offset(x, y)
                        // Each pair keeps the larger of the two parts' spacings.
                        if others.contains(where: { $0.box.grown(max($0.spacing, gap)).overlaps(box) }) { continue }
                        if holes.contains(where: { hole in
                            hypot(max(box.minX - hole.x, 0, hole.x - box.maxX), max(box.minY - hole.y, 0, hole.y - box.maxY))
                                < PCBGeometry.mountingHoleDrillMM / 2 + 1
                        }) { continue }

                        var cost = 0.0
                        var connected = false
                        for pin in pose.pins where pin.weight > 0 {
                            guard let targets = nets[pin.net] else { continue }
                            let px = pin.x + x
                            let py = pin.y + y
                            var nearest = Double.infinity
                            var at = (x: px, y: py)
                            for target in targets {
                                let dx = abs(target.x - px)
                                let dy = abs(target.y - py)
                                // The length of a track that runs straight and at 45°.
                                let length = max(dx, dy) + 0.414 * min(dx, dy)
                                if length < nearest {
                                    nearest = length
                                    at = target
                                }
                            }
                            connected = true
                            cost += nearest * pin.weight
                            for link in links where link.net != pin.net
                                && PCBAutoPlacer.crosses((px, py), at, link.a, link.b) {
                                cost += 3 * pin.weight
                            }
                        }
                        // Keep the whole layout small, and wider than tall like a window.
                        let grown = box.union(spread)
                        let width = grown.maxX - grown.minX
                        let height = grown.maxY - grown.minY
                        cost += (max(width, height * 1.5) - max(spread.map { $0.maxX - $0.minX } ?? 0, spread.map { ($0.maxY - $0.minY) * 1.5 } ?? 0)) * 0.9
                        cost += (width + height) * (connected ? 0.15 : 0.6)
                        // Among equals, prefer not turning, then the top left.
                        cost += Double(turn) * 0.01 + (x + y) * 1e-5
                        if best == nil || cost < best!.cost {
                            best = (cost, Placed(pose: turn, x: x, y: y))
                        }
                    }
                }
            }
            return best?.place
        }
    }

    private static func crosses(
        _ a: (x: Double, y: Double), _ b: (x: Double, y: Double),
        _ c: (x: Double, y: Double), _ d: (x: Double, y: Double)
    ) -> Bool {
        func side(_ p: (x: Double, y: Double), _ q: (x: Double, y: Double), _ r: (x: Double, y: Double)) -> Double {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0
    }

    /// Lays out every footprint afresh. Positions and rotations are replaced; nothing else is.
    public static func arrange(_ footprints: [PCBFootprintPlacement]) -> [PCBFootprintPlacement] {
        guard !footprints.isEmpty else { return [] }
        let weights = weights(footprints)
        var board = Board(
            parts: footprints.map { poses($0, weights: weights, turns: true) },
            fixed: [], fixedPins: [], holes: []
        )
        let links = footprints.map { footprint in footprint.pads.filter { weights[$0.netName] != nil }.count }
        let size = board.parts.map { ($0[0].box.maxX - $0[0].box.minX) * ($0[0].box.maxY - $0[0].box.minY) }
        let nets = footprints.map { Set($0.pads.map(\.netName)).filter { weights[$0] != nil } }

        var waiting = Array(footprints.indices)
        var reached: Set<String> = []
        while !waiting.isEmpty {
            let next = waiting.max { a, b in
                let first = (nets[a].reduce(0.0) { $0 + (reached.contains($1) ? weights[$1]! : 0) }, links[a], size[a])
                let second = (nets[b].reduce(0.0) { $0 + (reached.contains($1) ? weights[$1]! : 0) }, links[b], size[b])
                return first == second ? a > b : first < second
            }!
            waiting.removeAll { $0 == next }
            reached.formUnion(nets[next])
            board.placed[next] = board.best(for: next) ?? Placed(pose: 0, x: 0, y: 0)
        }
        // Large boards settle well enough in one pass.
        for _ in 0..<(footprints.count > 40 ? 1 : 3) {
            for index in footprints.indices {
                if let better = board.best(for: index) {
                    board.placed[index] = better
                }
            }
        }

        return footprints.indices.map { index in
            var result = footprints[index]
            let place = board.placed[index]!
            result.positionMM = PCBPointMM(x: place.x, y: place.y)
            result.rotationDegrees = board.parts[index][place.pose].degrees
            return result
        }
    }

    /// A free spot on one of `boards` for a new part, near what it connects to.
    public static func position(
        for footprint: PCBFootprintPlacement,
        among others: [PCBFootprintPlacement],
        boards: [PCBBoardInstance]
    ) -> (position: PCBPointMM, boardID: UUID)? {
        let weights = weights(others + [footprint])
        for board in boards {
            let origin = PCBPointMM(board.position)
            let end = PCBPointMM(board.position + GridPoint(x: board.size.width, y: board.size.height))
            let space = Board(
                parts: [poses(footprint, weights: weights, turns: false)],
                fixed: others.map(occupied),
                fixedPins: others.flatMap { other in
                    other.pads.map { pad in
                        let point = other.worldPosition(of: pad.offsetMM)
                        return Pin(x: point.x, y: point.y, net: pad.netName, weight: weights[pad.netName] ?? 0)
                    }
                },
                limit: Box(minX: origin.x, minY: origin.y, maxX: end.x, maxY: end.y).grown(-0.25),
                holes: board.mountingHolePositions.map { PCBPointMM($0) }
            )
            if let place = space.best(for: 0) {
                return (PCBPointMM(x: place.x, y: place.y), board.id)
            }
        }
        return nil
    }

    /// The smallest sensible outline around the parts and any copper, as grid corner and size.
    public static func outline(
        around footprints: [PCBFootprintPlacement],
        traces: [PCBTrace] = [],
        vias: [PCBVia] = []
    ) -> (position: GridPoint, size: GridSize)? {
        var all: Box?
        for footprint in footprints { all = occupied(footprint).union(all) }
        let copper = traces.flatMap(\.pointsMM) + vias.map { PCBPointMM($0.position) }
        if !copper.isEmpty { all = box(of: copper).union(all) }
        guard let all else { return nil }
        let parts = footprints.map(occupied)
        // One grid unit of edge is enough unless a part would sit under a mounting hole.
        for margin in 1...3 {
            let origin = GridPoint(
                x: Int((all.minX / pitch + 0.3).rounded(.down)) - margin,
                y: Int((all.minY / pitch + 0.3).rounded(.down)) - margin
            )
            let size = GridSize(
                width: max(8, Int((all.maxX / pitch - 0.3).rounded(.up)) + margin - origin.x),
                height: max(6, Int((all.maxY / pitch - 0.3).rounded(.up)) + margin - origin.y)
            )
            let holes = PCBBoardInstance(label: "", position: origin, size: size).mountingHolePositions
            let clear = holes.allSatisfy { hole in
                let point = PCBPointMM(hole)
                return parts.allSatisfy { part in
                    hypot(max(part.minX - point.x, 0, point.x - part.maxX), max(part.minY - point.y, 0, point.y - part.maxY))
                        > PCBGeometry.mountingHoleDrillMM / 2 + 0.6
                }
            }
            if clear || margin == 3 {
                return (origin, size)
            }
        }
        return nil
    }
}
