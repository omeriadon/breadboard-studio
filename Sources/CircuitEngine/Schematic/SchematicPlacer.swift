import CircuitCore
import Foundation

/// How one part is drawn in the schematic.
struct SchematicPose: Equatable {
    var position: GridPoint
    var rotation: Rotation = .deg0
    var flippedHorizontal = false
    var flippedVertical = false

    func apply(to component: inout ComponentInstance) {
        component.position = position
        component.rotation = rotation
        component.flippedHorizontal = flippedHorizontal
        component.flippedVertical = flippedVertical
    }

    func placed(_ component: ComponentInstance) -> ComponentInstance {
        var copy = component
        apply(to: &copy)
        return copy
    }
}

/// A rectangle of grid cells, both corners included.
struct SchematicRect: Equatable {
    var minX, minY, maxX, maxY: Int

    func intersects(_ other: SchematicRect) -> Bool {
        minX <= other.maxX && other.minX <= maxX && minY <= other.maxY && other.minY <= maxY
    }

    func offsetBy(_ x: Int, _ y: Int) -> SchematicRect {
        SchematicRect(minX: minX + x, minY: minY + y, maxX: maxX + x, maxY: maxY + y)
    }

    func union(_ other: SchematicRect) -> SchematicRect {
        SchematicRect(minX: min(minX, other.minX), minY: min(minY, other.minY),
                      maxX: max(maxX, other.maxX), maxY: max(maxY, other.maxY))
    }

    func contains(_ point: GridPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
}

/// Buckets of placed footprints, so finding room stays quick with hundreds of parts.
struct SchematicOccupancy {
    private static let bucket = 16
    private var cells: [GridPoint: [SchematicRect]] = [:]

    private func keys(_ rect: SchematicRect) -> [GridPoint] {
        func index(_ value: Int) -> Int { value >= 0 ? value / Self.bucket : (value + 1) / Self.bucket - 1 }
        var result: [GridPoint] = []
        for x in index(rect.minX)...index(rect.maxX) {
            for y in index(rect.minY)...index(rect.maxY) { result.append(GridPoint(x: x, y: y)) }
        }
        return result
    }

    mutating func insert(_ rect: SchematicRect) {
        for key in keys(rect) { cells[key, default: []].append(rect) }
    }

    /// The first thing in the way of `rect`.
    func blocker(of rect: SchematicRect) -> SchematicRect? {
        for key in keys(rect) {
            if let hit = cells[key]?.first(where: rect.intersects) { return hit }
        }
        return nil
    }
}

/// Places parts by how they connect: sources on the left, outputs on the right, supplies above
/// and ground below.
struct SchematicPlacer {
    let circuit: SchematicCircuit
    private(set) var ranks: [Int] = []

    private static let transforms: [(Rotation, Bool)] = Rotation.allCases.map { ($0, false) }
        + Rotation.allCases.map { ($0, true) }

    enum Side { case left, right, up, down }

    init(circuit: SchematicCircuit) {
        self.circuit = circuit
        ranks = computeRanks()
    }

    // MARK: - Geometry

    static func bodyRect(_ component: ComponentInstance, _ descriptor: ComponentDescriptor) -> SchematicRect {
        let pins = descriptor.pins.map { component.worldPosition(for: $0) }
        var corners = [
            component.position,
            component.position + GridPoint(x: descriptor.bodySize.width, y: descriptor.bodySize.height).rotated(by: component.rotation)
        ]
        corners += pins
        return SchematicRect(
            minX: corners.map(\.x).min()!, minY: corners.map(\.y).min()!,
            maxX: corners.map(\.x).max()!, maxY: corners.map(\.y).max()!
        )
    }

    /// The side of the part a pin leaves from.
    static func side(of pin: GridPoint, in rect: SchematicRect) -> Side {
        if rect.maxX > rect.minX {
            if pin.x == rect.minX { return .left }
            if pin.x == rect.maxX { return .right }
        }
        if pin.y == rect.minY { return .up }
        if pin.y == rect.maxY { return .down }
        let distances: [(Int, Side)] = [(pin.x - rect.minX, .left), (rect.maxX - pin.x, .right),
                                        (pin.y - rect.minY, .up), (rect.maxY - pin.y, .down)]
        return distances.min { $0.0 < $1.0 }!.1
    }

    static func isPackage(_ descriptor: ComponentDescriptor) -> Bool {
        guard descriptor.pins.count >= 4, descriptor.category != .power else { return false }
        return descriptor.pins.allSatisfy { $0.offset.x == 0 || $0.offset.x == descriptor.bodySize.width }
    }

    /// Room a part takes including its name, pin symbols and pin names.
    func footprint(_ index: Int, pose: SchematicPose) -> SchematicRect {
        let part = circuit.parts[index]
        let component = pose.placed(part.component)
        let body = Self.bodyRect(component, part.descriptor)
        var rect = body
        // Name and value sit above.
        rect.minY -= 1
        // A two-pin part lying flat draws nothing much below its pins.
        let points = part.descriptor.pins.map { component.worldPosition(for: $0) }
        if points.count == 2, points[0].y == points[1].y, body.maxY - body.minY == 2 {
            rect.minY = points[0].y - 1
            rect.maxY = points[0].y
        }
        let nameWidth = max(part.component.label.count + 1, 3) / 2
        let middle = (body.minX + body.maxX) / 2
        rect.minX = min(rect.minX, middle - nameWidth)
        rect.maxX = max(rect.maxX, middle + nameWidth)
        for (pinIndex, definition) in part.descriptor.pins.enumerated() {
            guard let netIndex = circuit.netOfPin[index][pinIndex] else { continue }
            let net = circuit.nets[netIndex]
            guard net.usesSymbols else { continue }
            let point = component.worldPosition(for: definition)
            let width = net.kind == .signal ? Self.flagWidth(net.name ?? "") + 1 : 2
            switch Self.side(of: point, in: body) {
            case .left: rect.minX = min(rect.minX, point.x - width - 1)
            case .right: rect.maxX = max(rect.maxX, point.x + width + 1)
            case .up: rect.minY = min(rect.minY, point.y - 3)
            case .down: rect.maxY = max(rect.maxY, point.y + 3)
            }
        }
        return rect
    }

    static func flagWidth(_ name: String) -> Int { max(2, (name.count * 6 + 18) / 24 + 1) }

    // MARK: - Ranks

    /// How many parts lie between a part and the sources.
    private func computeRanks() -> [Int] {
        var neighbors = [[Int]](repeating: [], count: circuit.parts.count)
        for net in circuit.nets where net.kind != .ground && !(net.kind == .supply && net.usesSymbols) {
            let members = net.pins.map(\.part)
            // Probes hang off a net without carrying the signal on.
            let carriers = members.filter { !circuit.parts[$0].isProbe }
            for a in carriers {
                for b in members where a != b { neighbors[a].append(b) }
            }
        }
        var ranks = [Int](repeating: -1, count: circuit.parts.count)
        var queue: [Int] = []
        var head = 0
        func spread() {
            while head < queue.count {
                let part = queue[head]
                head += 1
                for next in neighbors[part] where ranks[next] < 0 {
                    ranks[next] = ranks[part] + 1
                    queue.append(next)
                }
            }
        }
        for (index, part) in circuit.parts.enumerated() where part.isSource {
            ranks[index] = 0
            queue.append(index)
        }
        spread()
        // Parts fed only through a supply symbol start one column in.
        for net in circuit.nets where net.kind == .supply && net.usesSymbols {
            for (part, _) in net.pins where ranks[part] < 0 && !circuit.parts[part].isProbe {
                ranks[part] = 1
                queue.append(part)
                spread()
            }
        }
        for index in circuit.parts.indices where ranks[index] < 0 && !circuit.parts[index].isProbe {
            ranks[index] = 0
            queue.append(index)
            spread()
        }
        // What a switch or an output drives sits to the right of it. The passes are bounded, so
        // feedback loops end.
        for _ in 0..<4 {
            var moved = false
            for net in circuit.nets where net.kind == .signal {
                let drivers = net.pins.filter {
                    circuit.parts[$0.part].descriptor.category == .switches
                        || circuit.parts[$0.part].descriptor.pins[$0.pin].role == .output
                }
                guard let furthest = drivers.map({ ranks[$0.part] }).max() else { continue }
                // An output drives whatever hangs on it; a switch only what listens.
                let hasOutput = drivers.contains { circuit.parts[$0.part].descriptor.pins[$0.pin].role == .output }
                for (part, pin) in net.pins where circuit.parts[part].descriptor.pins[pin].role == .input
                    || hasOutput && !circuit.parts[part].isSource && !circuit.parts[part].isProbe {
                    if ranks[part] <= furthest && !drivers.contains(where: { $0.part == part }) {
                        ranks[part] = furthest + 1
                        moved = true
                    }
                }
            }
            if !moved { break }
        }
        // A meter or probe goes after everything it reads.
        for (index, part) in circuit.parts.enumerated() where part.isProbe {
            var read = 0
            for netIndex in circuit.netOfPin[index].compactMap({ $0 }) where circuit.nets[netIndex].kind == .signal {
                for (other, _) in circuit.nets[netIndex].pins where other != index {
                    read = max(read, ranks[other])
                }
            }
            ranks[index] = read + 1
        }
        return ranks
    }

    // MARK: - Orientation

    /// The turn that puts `index`'s pin on `net` above its other pin.
    private func standing(_ index: Int, under net: Int) -> (Rotation, Bool) {
        let part = circuit.parts[index]
        for (rotation, flipped) in Self.transforms {
            let component = SchematicPose(position: .zero, rotation: rotation, flippedHorizontal: flipped).placed(part.component)
            let points = part.descriptor.pins.map { component.worldPosition(for: $0) }
            let top = circuit.netOfPin[index].firstIndex(of: net) ?? 0
            if points[top].x == points[1 - top].x && points[top].y < points[1 - top].y { return (rotation, flipped) }
        }
        return (.deg0, false)
    }

    func orientation(of index: Int) -> (Rotation, Bool) {
        let part = circuit.parts[index]
        if Self.isPackage(part.descriptor) || part.descriptor.category == .boards || part.isGround { return (.deg0, false) }

        var wanted: [(side: Side, weight: Int)?] = []
        var isShunt = false
        for (pinIndex, definition) in part.descriptor.pins.enumerated() {
            guard let netIndex = circuit.netOfPin[index][pinIndex] else {
                wanted.append(nil)
                continue
            }
            let net = circuit.nets[netIndex]
            // A changeover switch faces what it switches; its rails come to the back.
            let isChangeover = part.descriptor.category == .switches && part.descriptor.pins.count > 2
            if isChangeover {
                wanted.append(net.usesSymbols ? (.left, 1) : (.right, 6))
                continue
            }
            if net.kind == .ground && !part.isSource {
                wanted.append((.down, 6))
                isShunt = true
                continue
            }
            if part.isSource {
                if definition.role == .powerPositive || definition.role == .output {
                    wanted.append((definition.role == .output || part.descriptor.pins.count > 2 ? .right : .up, 6))
                } else {
                    // A generator with its output to the right takes its return on the left.
                    let flat = part.descriptor.pins.contains { $0.role == .output }
                    wanted.append(flat ? (.left, 4) : (.down, 4))
                }
                continue
            }
            if part.isProbe {
                wanted.append((definition.id == "neg" ? .right : .left, 3))
                continue
            }
            if net.kind == .supply && net.usesSymbols {
                // Pulling a shared signal up, a part stands under its supply; in line with one
                // other part it lies along the signal.
                let other = circuit.netOfPin[index].compactMap { $0 }.first { $0 != netIndex }
                if part.descriptor.pins.count != 2 || other.map({ circuit.nets[$0].pins.count > 2 }) == true {
                    wanted.append((.up, 3))
                } else {
                    wanted.append((.left, 3))
                }
                continue
            }
            switch definition.role {
            case .base, .gate, .input: wanted.append((.left, 5))
            case .output: wanted.append((.right, 5))
            case .collector, .drain: wanted.append((.up, 4))
            case .emitter, .source: wanted.append((.down, 4))
            case .wiper: wanted.append((.right, 2))
            default:
                let others = circuit.nets[netIndex].pins.filter { $0.part != index && !circuit.parts[$0.part].isProbe }
                if others.isEmpty {
                    wanted.append(nil)
                } else {
                    let lowest = others.map { ranks[$0.part] }.min()!
                    wanted.append(lowest < ranks[index] ? (.left, 2) : lowest > ranks[index] ? (.right, 2) : nil)
                }
            }
        }
        // A part between two signals reads left to right.
        let isSeries = part.descriptor.pins.count == 2 && !isShunt && !part.isSource && !wanted.contains { $0?.side == .up }

        var best: (Rotation, Bool) = (.deg0, false)
        var bestScore = Int.max
        for (rotation, flipped) in Self.transforms {
            var component = part.component
            SchematicPose(position: .zero, rotation: rotation, flippedHorizontal: flipped).apply(to: &component)
            let body = Self.bodyRect(component, part.descriptor)
            var score = (flipped ? 1 : 0) + (rotation == .deg0 ? 0 : 1)
            var sides: [Side] = []
            for (pinIndex, definition) in part.descriptor.pins.enumerated() {
                let side = Self.side(of: component.worldPosition(for: definition), in: body)
                sides.append(side)
                if let want = wanted[pinIndex] {
                    score += want.weight * 3 * Self.turns(side, want.side)
                }
            }
            if isSeries, sides.contains(where: { $0 == .up || $0 == .down }) { score += 40 }
            if score < bestScore {
                bestScore = score
                best = (rotation, flipped)
            }
        }
        return best
    }

    private static func turns(_ a: Side, _ b: Side) -> Int {
        if a == b { return 0 }
        let horizontalA = a == .left || a == .right, horizontalB = b == .left || b == .right
        return horizontalA == horizontalB ? 2 : 1
    }
}

// MARK: - Placement

extension SchematicPlacer {
    /// Two-pin parts in a row from a supply symbol to ground, such as a timing or divider chain.
    /// They stand in one column, from the supply down.
    func chains() -> [[Int]] {
        func isLink(_ index: Int) -> Bool {
            let part = circuit.parts[index]
            return part.descriptor.pins.count == 2 && !part.isSource && !part.isProbe && !part.isGround
                && circuit.netOfPin[index].allSatisfy { $0 != nil }
        }
        var taken: Set<Int> = []
        var result: [[Int]] = []
        for (netIndex, net) in circuit.nets.enumerated() where net.kind == .supply && net.usesSymbols {
            for (head, _) in net.pins where isLink(head) && !taken.contains(head) {
                var chain = [head]
                var from = netIndex
                var grounded = false
                while let next = circuit.netOfPin[chain.last!].compactMap({ $0 }).first(where: { $0 != from }) {
                    if circuit.nets[next].kind == .ground {
                        grounded = true
                        break
                    }
                    // A transistor under its load ends the column.
                    if let transistor = circuit.nets[next].pins.first(where: {
                        [.collector, .drain].contains(circuit.parts[$0.part].descriptor.pins[$0.pin].role)
                    })?.part, !taken.contains(transistor) {
                        chain.append(transistor)
                        grounded = true
                        break
                    }
                    guard circuit.nets[next].kind == .signal,
                          let follower = circuit.nets[next].pins.map(\.part)
                              .first(where: { isLink($0) && !taken.contains($0) && !chain.contains($0) })
                    else { break }
                    chain.append(follower)
                    from = next
                }
                if grounded && chain.count > 1 {
                    taken.formUnion(chain)
                    result.append(chain)
                }
            }
        }
        return result
    }

    private struct Item {
        let index: Int
        let rotation: Rotation
        let flipped: Bool
        /// Footprint and pins with the part at the origin.
        let footprint: SchematicRect
        let pins: [GridPoint]
        let body: SchematicRect
        /// The pin a chain hangs from.
        var stem = 0

        var width: Int { footprint.maxX - footprint.minX + 1 }
        var height: Int { footprint.maxY - footprint.minY + 1 }

        func pose(at position: GridPoint) -> SchematicPose {
            SchematicPose(position: position, rotation: rotation, flippedHorizontal: flipped)
        }
    }

    private func item(_ index: Int, turned: (Rotation, Bool)? = nil, stem: Int = 0) -> Item {
        let part = circuit.parts[index]
        let (rotation, flipped) = turned ?? orientation(of: index)
        let pose = SchematicPose(position: .zero, rotation: rotation, flippedHorizontal: flipped)
        let component = pose.placed(part.component)
        return Item(
            index: index, rotation: rotation, flipped: flipped,
            footprint: footprint(index, pose: pose),
            pins: part.descriptor.pins.map { component.worldPosition(for: $0) },
            body: Self.bodyRect(component, part.descriptor),
            stem: stem
        )
    }

    /// Poses for every part. Parts in `fixed` stay exactly where they are.
    func place(fixed: [Int: SchematicPose]) -> [SchematicPose] {
        var poses = [SchematicPose?](repeating: nil, count: circuit.parts.count)
        var occupied = SchematicOccupancy()
        var extent: SchematicRect?

        func commit(_ index: Int, _ pose: SchematicPose, _ rect: SchematicRect) {
            poses[index] = pose
            occupied.insert(rect)
            extent = extent?.union(rect) ?? rect
        }

        for (index, pose) in fixed.sorted(by: { $0.key < $1.key }) {
            commit(index, pose, footprint(index, pose: pose))
        }

        // Members of a chain turn to stand and share the column of the furthest of them.
        var stacks: [Int: [Item]] = [:]
        var stacked: Set<Int> = []
        for chain in chains() where chain.allSatisfy({ fixed[$0] == nil }) {
            var from = circuit.netOfPin[chain[0]].compactMap { $0 }.first { circuit.nets[$0].kind == .supply }!
            let members = chain.map { index in
                let top = circuit.netOfPin[index].firstIndex(of: from) ?? 0
                let turn = circuit.parts[index].descriptor.pins.count == 2 ? standing(index, under: from) : nil
                from = circuit.netOfPin[index].compactMap { $0 }.first { $0 != from } ?? from
                return item(index, turned: turn, stem: top)
            }
            stacks[chain[0]] = members
            stacked.formUnion(chain.dropFirst())
        }
        let items = circuit.parts.indices
            .filter { fixed[$0] == nil && !circuit.parts[$0].isGround && !stacked.contains($0) }
            .map { stacks[$0]?.first ?? item($0) }

        if fixed.isEmpty {
            for placed in placeInColumns(items, stacks: stacks) { commit(placed.index, placed.pose, placed.rect) }
        } else {
            for item in items.flatMap({ stacks[$0.index] ?? [$0] }).sorted(by: { (ranks[$0.index], $0.index) < (ranks[$1.index], $1.index) }) {
                var wanted = desiredPosition(item, poses: poses, anyRank: true)
                if wanted == nil {
                    let bounds = extent ?? SchematicRect(minX: 0, minY: 0, maxX: 0, maxY: -3)
                    wanted = GridPoint(x: bounds.minX - item.footprint.minX, y: bounds.maxY + 3 - item.footprint.minY)
                }
                let position = nearestFree(item, wanted!, in: occupied)
                commit(item.index, item.pose(at: position), item.footprint.offsetBy(position.x, position.y))
            }
        }

        placeGrounds(&poses, fixed: fixed)
        return poses.map { $0 ?? SchematicPose(position: .zero) }
    }

    /// Where a part would line up with something already placed that it is wired to.
    private func desiredPosition(_ item: Item, poses: [SchematicPose?], anyRank: Bool) -> GridPoint? {
        var best: (score: Int, position: GridPoint)?
        for pinIndex in item.pins.indices {
            guard let netIndex = circuit.netOfPin[item.index][pinIndex] else { continue }
            let net = circuit.nets[netIndex]
            if net.kind == .ground { continue }
            for (other, otherPin) in net.pins where other != item.index {
                guard let pose = poses[other], anyRank || ranks[other] <= ranks[item.index] else { continue }
                let component = pose.placed(circuit.parts[other].component)
                let target = component.worldPosition(for: circuit.parts[other].descriptor.pins[otherPin])
                let own = item.pins[pinIndex]
                let ownSide = Self.side(of: own, in: item.body)
                var position = GridPoint(x: target.x + 4 - own.x, y: target.y - own.y)
                // A part hanging below a wire, or above it.
                if ownSide == .up { position.y += 1 }
                if ownSide == .down { position.y -= 1 }
                // Wires come first, then the nearest rank, then the first pin.
                let score = (net.usesSymbols ? 1000 : 0) + abs(ranks[item.index] - 1 - ranks[other]) * 100 + pinIndex
                if score < (best?.score ?? Int.max) { best = (score, position) }
            }
        }
        return best?.position
    }

    private func nearestFree(_ item: Item, _ wanted: GridPoint, in occupied: SchematicOccupancy) -> GridPoint {
        for ring in 0..<400 {
            for dy in stride(from: -ring, through: ring, by: 1) {
                let dx = ring - abs(dy)
                for x in dx == 0 ? [0] : [dx, -dx] {
                    let candidate = GridPoint(x: wanted.x + x, y: wanted.y + dy)
                    if occupied.blocker(of: item.footprint.offsetBy(candidate.x, candidate.y)) == nil { return candidate }
                }
            }
        }
        return wanted
    }

    private func placeInColumns(
        _ items: [Item], stacks: [Int: [Item]]
    ) -> [(index: Int, pose: SchematicPose, rect: SchematicRect)] {
        func members(_ item: Item) -> [Item] { stacks[item.index] ?? [item] }
        func rank(_ item: Item) -> Int { members(item).map { ranks[$0.index] }.max()! }
        var local = [SchematicPose?](repeating: nil, count: circuit.parts.count)
        var placed: [(index: Int, pose: SchematicPose, rect: SchematicRect)] = []
        var occupied = SchematicOccupancy()
        let area = items.flatMap(members).reduce(0) { $0 + ($1.width + 4) * ($1.height + 1) }
        let side = Int(Double(area).squareRoot())
        let tallest = max(36, side)
        let widest = max(90, side * 2)

        var columns: [[Item]] = []
        for level in Set(items.map(rank)).sorted() {
            var column: [Item] = []
            var height = 0
            for item in items where rank(item) == level {
                if height + item.height > tallest, !column.isEmpty {
                    columns.append(column)
                    column = []
                    height = 0
                }
                column.append(item)
                height += item.height + 1
            }
            columns.append(column)
        }

        var x = 0
        var bandTop = 0
        var bandBottom = 0
        var previous: Set<Int> = []
        for column in columns {
            let present = Set(column.flatMap(members).map(\.index))
            // Room between columns grows with the wires that have to turn there.
            let crossing = circuit.nets.filter { net in
                !net.usesSymbols && net.pins.contains { previous.contains($0.part) }
                    && net.pins.contains { present.contains($0.part) }
            }.count
            // Many wires between two columns each need their own channel to fan in without crossing.
            if !previous.isEmpty { x += 2 + (crossing > 4 ? min(12, crossing) : (crossing + 1) / 2) }
            let width = column.map(\.width).max() ?? 0
            if x > 0, x + width > widest {
                x = 0
                bandTop = bandBottom + 5
            }

            let wanted = column.map { (item: $0, position: desiredPosition($0, poses: local, anyRank: false)) }
            let ordered = wanted.enumerated().sorted { a, b in
                let ay = a.element.position.map { $0.y + a.element.item.footprint.minY } ?? Int.max
                let by = b.element.position.map { $0.y + b.element.item.footprint.minY } ?? Int.max
                return ay != by ? ay < by : a.offset < b.offset
            }.map(\.element)

            var cursor = bandTop
            for (head, position) in ordered {
                var top = cursor
                if let position { top = max(cursor, position.y + head.footprint.minY) }
                for (order, item) in members(head).enumerated() {
                    // Chain members line their pins up, with room between for taps.
                    let px = x + (width - head.width) / 2 - head.footprint.minX + head.pins[head.stem].x - item.pins[item.stem].x
                    var py = (order == 0 ? top : cursor + 1) - item.footprint.minY
                    while let blocker = occupied.blocker(of: item.footprint.offsetBy(px, py)) {
                        py = blocker.maxY + 1 - item.footprint.minY
                    }
                    let pose = item.pose(at: GridPoint(x: px, y: py))
                    let rect = item.footprint.offsetBy(px, py)
                    local[item.index] = pose
                    occupied.insert(rect)
                    placed.append((item.index, pose, rect))
                    cursor = rect.maxY + 1
                    bandBottom = max(bandBottom, rect.maxY)
                }
            }
            x += width
            previous = present
        }
        return placed
    }

    /// Each ground part becomes the symbol under one of the grounded pins.
    private func placeGrounds(_ poses: inout [SchematicPose?], fixed: [Int: SchematicPose]) {
        let grounds = circuit.parts.indices.filter { circuit.parts[$0].isGround && fixed[$0] == nil }
        guard !grounds.isEmpty else { return }

        var bodies = SchematicOccupancy()
        var lowest = 0
        for (index, pose) in poses.enumerated() {
            guard let pose else { continue }
            let rect = Self.bodyRect(pose.placed(circuit.parts[index].component), circuit.parts[index].descriptor)
            bodies.insert(rect)
            lowest = max(lowest, rect.maxY)
        }

        var served: Set<GridPoint> = []
        var spare = 0
        for index in grounds {
            var chosen: GridPoint?
            if let netIndex = circuit.netOfPin[index].first ?? nil {
                for (other, otherPin) in circuit.nets[netIndex].pins {
                    guard let pose = poses[other] else { continue }
                    let component = pose.placed(circuit.parts[other].component)
                    let point = component.worldPosition(for: circuit.parts[other].descriptor.pins[otherPin])
                    guard !served.contains(point) else { continue }
                    let side = Self.side(of: point, in: Self.bodyRect(component, circuit.parts[other].descriptor))
                    let dot: GridPoint
                    switch side {
                    case .down: dot = point + GridPoint(x: 0, y: 1)
                    case .left: dot = point + GridPoint(x: -2, y: 1)
                    case .right: dot = point + GridPoint(x: 2, y: 1)
                    case .up: dot = point + GridPoint(x: -3, y: 0)
                    }
                    let position = dot - GridPoint(x: 1, y: 0)
                    let rect = SchematicRect(minX: position.x, minY: position.y, maxX: position.x + 2, maxY: position.y + 2)
                    guard bodies.blocker(of: rect) == nil else { continue }
                    served.insert(point)
                    bodies.insert(rect)
                    chosen = position
                    break
                }
            }
            if chosen == nil {
                chosen = GridPoint(x: spare, y: lowest + 4)
                spare += 4
            }
            poses[index] = SchematicPose(position: chosen!)
        }
    }
}
