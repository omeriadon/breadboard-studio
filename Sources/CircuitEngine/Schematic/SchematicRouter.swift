import CircuitCore
import Foundation

/// Right-angled wire routes on the grid that go round parts, never run along another net's wire
/// and cross as little as possible.
struct SchematicRouter {
    private struct Cell {
        var blocked = false
        var pinNet = -1
        var horizontal = -1
        var vertical = -1
        var vertex = -1
        var cost = 0
    }

    private let area: SchematicRect
    private let width: Int
    private var cells: [Cell]
    // Search state, kept between routes and told apart by `generation`.
    private var best: [Int]
    private var came: [Int]
    private var stamp: [Int]
    private var generation = 0

    static let moves = [(1, 0), (0, 1), (-1, 0), (0, -1)]

    init(area: SchematicRect) {
        self.area = area
        width = area.maxX - area.minX + 1
        let count = width * (area.maxY - area.minY + 1)
        cells = [Cell](repeating: Cell(), count: count)
        best = [Int](repeating: 0, count: count * 4)
        came = [Int](repeating: 0, count: count * 4)
        stamp = [Int](repeating: 0, count: count * 4)
    }

    private func index(_ point: GridPoint) -> Int? {
        area.contains(point) ? (point.y - area.minY) * width + point.x - area.minX : nil
    }

    private func point(_ index: Int) -> GridPoint {
        GridPoint(x: area.minX + index % width, y: area.minY + index / width)
    }

    private mutating func each(_ rect: SchematicRect, _ body: (inout Cell) -> Void) {
        guard rect.minX <= rect.maxX, rect.minY <= rect.maxY else { return }
        for x in max(rect.minX, area.minX)...max(rect.minX, min(rect.maxX, area.maxX)) {
            for y in max(rect.minY, area.minY)...max(rect.minY, min(rect.maxY, area.maxY)) {
                if let i = index(GridPoint(x: x, y: y)) { body(&cells[i]) }
            }
        }
    }

    mutating func block(_ rect: SchematicRect) { each(rect) { $0.blocked = true } }
    mutating func discourage(_ rect: SchematicRect, by cost: Int) { each(rect) { $0.cost += cost } }

    mutating func addPin(at point: GridPoint, net: Int) {
        if let i = index(point) { cells[i].pinNet = net }
    }

    mutating func reserve(_ point: GridPoint, net: Int, horizontal: Bool) {
        guard let i = index(point) else { return }
        if horizontal { cells[i].horizontal = net } else { cells[i].vertical = net }
    }

    /// Whether nothing is drawn anywhere in `rect` that a symbol of `net` would cover.
    func isFree(_ rect: SchematicRect, net: Int) -> Bool {
        for x in rect.minX...rect.maxX {
            for y in rect.minY...rect.maxY {
                guard let i = index(GridPoint(x: x, y: y)) else { return false }
                let cell = cells[i]
                if cell.blocked || (cell.pinNet >= 0 && cell.pinNet != net) { return false }
                if [cell.horizontal, cell.vertical, cell.vertex].contains(where: { $0 >= 0 && $0 != net }) { return false }
            }
        }
        return true
    }

    /// Records a wire so that later routes keep clear of it.
    mutating func occupy(_ path: [GridPoint], net: Int) {
        for (a, b) in zip(path, path.dropFirst()) {
            let dx = (b.x - a.x).signum(), dy = (b.y - a.y).signum()
            var p = a
            while true {
                if let i = index(p) {
                    if dx != 0 { cells[i].horizontal = net }
                    if dy != 0 { cells[i].vertical = net }
                }
                if p == b || (dx == 0 && dy == 0) { break }
                p = p + GridPoint(x: dx, y: dy)
            }
        }
        for p in path {
            if let i = index(p) { cells[i].vertex = net }
        }
    }

    /// Whether a junction of `net` could sit here without seeming to join another net.
    func canJoin(_ point: GridPoint, net: Int) -> Bool {
        guard let i = index(point) else { return false }
        let cell = cells[i]
        return [cell.horizontal, cell.vertical, cell.vertex].allSatisfy { $0 < 0 || $0 == net }
    }

    /// The corners of the cheapest path from `start` to the nearest of `targets`, both included.
    mutating func route(
        from start: GridPoint, preferring direction: Int?, to targets: Set<GridPoint>, net: Int, longest: Int = 70
    ) -> (path: [GridPoint], crossings: Int, length: Int)? {
        guard let origin = index(start), !targets.isEmpty else { return nil }
        if targets.contains(start) { return ([start], 0, 0) }
        generation += 1
        let box = SchematicRect(
            minX: targets.map(\.x).min()!, minY: targets.map(\.y).min()!,
            maxX: targets.map(\.x).max()!, maxY: targets.map(\.y).max()!
        )
        func estimate(_ p: GridPoint) -> Int {
            1000 * (max(0, box.minX - p.x, p.x - box.maxX) + max(0, box.minY - p.y, p.y - box.maxY))
        }

        // A route longer than allowed is no use, so cells that could only be on one are skipped.
        func reachable(_ p: GridPoint) -> Bool {
            p.manhattanDistance(to: start) + estimate(p) / 1000 <= longest
        }
        guard reachable(start) else { return nil }

        var queue = SchematicQueue()
        let leftEdge = point(0).x
        for heading in 0..<4 {
            let state = origin * 4 + heading
            stamp[state] = generation
            best[state] = direction == nil || direction == heading ? 0 : 1400
            came[state] = -1
            queue.push(best[state] + estimate(start), state)
        }

        var expanded = 0
        while let (priority, state) = queue.pop() {
            let at = state / 4, heading = state % 4
            let p = point(at)
            if priority > best[state] + estimate(p) { continue }
            if targets.contains(p), at != origin {
                return finish(state, net: net)
            }
            expanded += 1
            if expanded > 40_000 { break }
            let here = cells[at]
            let crossing = at != origin
                && ((here.horizontal >= 0 && here.horizontal != net) || (here.vertical >= 0 && here.vertical != net))
            for (next, (dx, dy)) in Self.moves.enumerated() {
                // No doubling back, and no turning on top of another net.
                if next == (heading + 2) % 4 && at != origin { continue }
                if crossing && next != heading { continue }
                if at == origin && next != heading { continue }
                let q = p + GridPoint(x: dx, y: dy)
                guard let i = index(q) else { continue }
                let cell = cells[i]
                guard reachable(q) else { continue }
                let isTarget = targets.contains(q)
                if !isTarget {
                    if cell.blocked { continue }
                    if cell.pinNet >= 0 { continue }
                }
                if cell.vertex >= 0 && cell.vertex != net { continue }
                let along = dy == 0 ? cell.horizontal : cell.vertical
                if along >= 0 && along != net { continue }
                let across = dy == 0 ? cell.vertical : cell.horizontal
                var cost = best[state] + 1000 + cell.cost * 100
                // Of equal corners the leftmost wins, so wires fanning together do not cross.
                if next != heading && at != origin { cost += 1300 + p.x - leftEdge }
                if across >= 0 && across != net { cost += 2800 }
                let key = i * 4 + next
                if stamp[key] != generation || cost < best[key] {
                    stamp[key] = generation
                    best[key] = cost
                    came[key] = state
                    queue.push(cost + estimate(q), key)
                }
            }
        }
        return nil
    }

    private func finish(_ last: Int, net: Int) -> (path: [GridPoint], crossings: Int, length: Int) {
        var states = [last]
        while came[states.last!] >= 0 { states.append(came[states.last!]) }
        let points = states.reversed().map { point($0 / 4) }
        var path = [points[0]]
        var crossings = 0
        for i in 1..<points.count {
            if let cell = index(points[i]).map({ cells[$0] }),
               (cell.horizontal >= 0 && cell.horizontal != net) || (cell.vertical >= 0 && cell.vertical != net) {
                crossings += 1
            }
            if i < points.count - 1 {
                let a = points[i - 1], b = points[i], c = points[i + 1]
                if (a.x == b.x && b.x == c.x) || (a.y == b.y && b.y == c.y) { continue }
            }
            path.append(points[i])
        }
        return (path, crossings, points.count - 1)
    }
}

/// A small binary heap ordered by priority, then by insertion, so routes never vary between runs.
private struct SchematicQueue {
    private var items: [(priority: Int, order: Int, value: Int)] = []
    private var count = 0

    private func precedes(_ a: Int, _ b: Int) -> Bool {
        (items[a].priority, items[a].order) < (items[b].priority, items[b].order)
    }

    mutating func push(_ priority: Int, _ value: Int) {
        count += 1
        // Newest first among equals, which carries on in a straight line.
        items.append((priority, -count, value))
        var child = items.count - 1
        while child > 0, precedes(child, (child - 1) / 2) {
            items.swapAt(child, (child - 1) / 2)
            child = (child - 1) / 2
        }
    }

    mutating func pop() -> (Int, Int)? {
        guard !items.isEmpty else { return nil }
        items.swapAt(0, items.count - 1)
        let top = items.removeLast()
        var parent = 0
        while true {
            var next = parent
            for child in [parent * 2 + 1, parent * 2 + 2] where child < items.count && precedes(child, next) {
                next = child
            }
            if next == parent { break }
            items.swapAt(parent, next)
            parent = next
        }
        return (top.priority, top.value)
    }
}
