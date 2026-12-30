import Foundation

/// A named bundle of wires drawn as one line. Purely presentational: the wires stay in the
/// document and simulate exactly as before.
public struct WireBus: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var wireIDs: [UUID]
    /// Drawn as a single bus line when `true`; as its individual wires otherwise.
    public var collapsed: Bool
    public var color: WireColor

    public init(id: UUID = UUID(), name: String, wireIDs: [UUID], collapsed: Bool = true, color: WireColor = .blue) {
        self.id = id
        self.name = name
        self.wireIDs = wireIDs
        self.collapsed = collapsed
        self.color = color
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, wireIDs, collapsed, color
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        wireIDs = try values.decode([UUID].self, forKey: .wireIDs)
        collapsed = try values.decodeIfPresent(Bool.self, forKey: .collapsed) ?? true
        color = try values.decodeIfPresent(WireColor.self, forKey: .color) ?? .blue
    }
}

extension CircuitDocument {
    public func wireBus(id: UUID) -> WireBus? {
        wireBuses.first { $0.id == id }
    }

    /// Buses that hold any of these wires.
    public func wireBuses(containing wireIDs: Set<UUID>) -> [WireBus] {
        wireBuses.filter { bus in bus.wireIDs.contains(where: wireIDs.contains) }
    }

    /// Wires hidden behind a collapsed bus.
    public var collapsedWireIDs: Set<UUID> {
        var result: Set<UUID> = []
        for bus in wireBuses where bus.collapsed { result.formUnion(bus.wireIDs) }
        return result
    }

    /// Bundles at least two wires, moving any out of the bus they were in.
    @discardableResult
    public mutating func bundleWires(_ ids: Set<UUID>) -> WireBus? {
        let members = wires.filter { ids.contains($0.id) }
        guard members.count >= 2 else { return nil }
        for index in wireBuses.indices {
            wireBuses[index].wireIDs.removeAll(where: ids.contains)
        }
        pruneWireBuses()

        let used = Set(wireBuses.map { String($0.name.prefix { $0 != "[" }) })
        let letters = ["D", "A", "B", "C", "E", "F", "G", "H"]
        let prefix = letters.first { !used.contains($0) }
            ?? (1...).lazy.map { "BUS\($0)" }.first { !used.contains($0) } ?? "BUS"
        let colors = members.map(\.color)
        let color = WireColor.allCases.max { a, b in
            colors.count { $0 == a } < colors.count { $0 == b }
        } ?? .blue
        let bus = WireBus(name: "\(prefix)[0..\(members.count - 1)]", wireIDs: members.map(\.id), color: color)
        wireBuses.append(bus)
        return bus
    }

    public mutating func unbundle(busID: UUID) {
        wireBuses.removeAll { $0.id == busID }
    }

    public mutating func toggleBusCollapsed(busID: UUID) {
        guard let index = wireBuses.firstIndex(where: { $0.id == busID }) else { return }
        wireBuses[index].collapsed.toggle()
    }

    /// Follows wires that were split, merged or deleted.
    public mutating func applyWireReplacements(_ replacements: [UUID: [UUID]]) {
        guard !replacements.isEmpty else { return }
        for index in wireBuses.indices {
            var seen: Set<UUID> = []
            wireBuses[index].wireIDs = wireBuses[index].wireIDs
                .flatMap { replacements[$0] ?? [$0] }
                .filter { seen.insert($0).inserted }
        }
        pruneWireBuses()
    }

    /// Forgets wires that no longer exist, and buses left with fewer than two.
    public mutating func pruneWireBuses() {
        guard !wireBuses.isEmpty else { return }
        let existing = Set(wires.map(\.id))
        for index in wireBuses.indices {
            wireBuses[index].wireIDs.removeAll { !existing.contains($0) }
        }
        wireBuses.removeAll { $0.wireIDs.count < 2 }
    }
}

/// Where a collapsed bus is drawn, in the same coordinates as its wire ends.
public struct WireBusGeometry: Sendable {
    /// Short entries from each wire end into a bar, finishing with a 45° stroke.
    public var taps: [[CGPoint]]
    /// The bars the taps land on, and the trunk between them.
    public var lines: [[CGPoint]]
    /// Middle of the trunk, for the name badge.
    public var badge: CGPoint

    /// - Parameter ends: The two end points of each bundled wire; their order does not matter.
    public init(ends: [(CGPoint, CGPoint)], pitch: CGFloat = CGFloat(CircuitMetrics.gridPitch)) {
        guard !ends.isEmpty else {
            taps = []
            lines = []
            badge = CGPoint(x: 0, y: 0)
            return
        }
        let spreadX = ends.reduce(0) { $0 + abs($1.0.x - $1.1.x) }
        let spreadY = ends.reduce(0) { $0 + abs($1.0.y - $1.1.y) }
        let horizontal = spreadX >= spreadY
        // Work as if the wires run left to right, then swap back.
        func swapped(_ p: CGPoint) -> CGPoint { horizontal ? p : CGPoint(x: p.y, y: p.x) }
        let ordered = ends.map { pair -> (CGPoint, CGPoint) in
            let a = swapped(pair.0), b = swapped(pair.1)
            return a.x <= b.x ? (a, b) : (b, a)
        }

        let starts = ordered.map(\.0), finishes = ordered.map(\.1)
        let half = pitch / 2
        var barStart = (starts.map(\.x).max() ?? 0) + pitch
        var barEnd = (finishes.map(\.x).min() ?? 0) - pitch
        if barStart > barEnd {
            barStart = (barStart + barEnd) / 2
            barEnd = barStart
        }

        var taps: [[CGPoint]] = []
        func bar(_ points: [CGPoint], x: CGFloat) -> (line: [CGPoint], middle: CGFloat) {
            var joins: [CGFloat] = []
            for point in points {
                let side: CGFloat = point.x <= x ? -1 : 1
                let join = point.y + half
                taps.append([point, CGPoint(x: x + side * half, y: point.y), CGPoint(x: x, y: join)].map(swapped))
                joins.append(join)
            }
            let low = joins.min() ?? 0, high = joins.max() ?? 0
            return ([CGPoint(x: x, y: low), CGPoint(x: x, y: high)], (low + high) / 2)
        }
        let first = bar(starts, x: barStart)
        let second = bar(finishes, x: barEnd)
        let midX = (barStart + barEnd) / 2
        let trunk = [
            CGPoint(x: barStart, y: first.middle), CGPoint(x: midX, y: first.middle),
            CGPoint(x: midX, y: second.middle), CGPoint(x: barEnd, y: second.middle),
        ]
        self.taps = taps
        self.lines = [first.line, trunk, second.line].map { $0.map(swapped) }
        self.badge = swapped(CGPoint(x: midX, y: (first.middle + second.middle) / 2))
    }
}
