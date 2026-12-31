import CoreGraphics
import Foundation

/// The path a wire is actually drawn along: corners shaped, crossings hopped or broken.
/// Drawing, hit testing, the current animation and every export follow this.
public struct WirePath: Equatable, Sendable {
    public struct Run: Equatable, Sendable {
        /// Distance along the wire at which this piece starts.
        public var start: CGFloat
        public var points: [CGPoint]
    }

    /// One piece, or more when a gap breaks the wire.
    public var runs: [Run]

    public init(runs: [Run]) {
        self.runs = runs
    }

    public init(points: [CGPoint]) {
        runs = points.count > 1 ? [Run(start: 0, points: points)] : []
    }

    public var cgPath: CGPath {
        let path = CGMutablePath()
        for run in runs { path.addLines(between: run.points) }
        return path
    }

    /// Evenly spaced points, shifted `offset` along the wire.
    public func samples(spacing: CGFloat, offset: CGFloat) -> [CGPoint] {
        guard spacing > 0, let last = runs.last else { return [] }
        let total = last.start + Self.length(last.points)
        guard total > 10 else { return [] }
        var first = offset.truncatingRemainder(dividingBy: spacing)
        if first < 0 { first += spacing }

        var result: [CGPoint] = []
        for run in runs {
            var walked = run.start
            var next = first + ((run.start - first) / spacing).rounded(.up) * spacing
            for (a, b) in zip(run.points, run.points.dropFirst()) {
                let length = hypot(b.x - a.x, b.y - a.y)
                while next < walked + length, next < total {
                    let t = length > 0 ? (next - walked) / length : 0
                    result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                    next += spacing
                }
                walked += length
            }
        }
        return result
    }

    public func distance(to point: CGPoint) -> CGFloat {
        var best = CGFloat.infinity
        for run in runs {
            for (a, b) in zip(run.points, run.points.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y
                let squared = dx * dx + dy * dy
                let t = squared > 0 ? max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / squared)) : 0
                best = min(best, hypot(point.x - a.x - dx * t, point.y - a.y - dy * t))
            }
        }
        return best
    }

    private static func length(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }
}

public enum WireGeometry {
    /// A wire's route before shaping, in canvas points.
    public struct Input: Equatable, Sendable {
        public var id: UUID
        public var points: [CGPoint]
        public var style: WireRoutingStyle

        public init(id: UUID, points: [CGPoint], style: WireRoutingStyle) {
            self.id = id
            self.points = points
            self.style = style
        }
    }

    public static let cornerRadius: CGFloat = 5
    public static let chamferLength: CGFloat = 12

    /// Half the width of a hop or gap. Stays under half a grid square, so neighbouring lanes are clear.
    public static func hopRadius(wireWidth: CGFloat) -> CGFloat {
        max(6, min(10, wireWidth * 2))
    }

    /// The lift of a jumper's arc above the middle of its two ends.
    public static func jumperControl(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let lift = min(56.0, max(16.0, hypot(b.x - a.x, b.y - a.y) * 0.24))
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - lift)
    }

    /// The route as a polyline with its curves and corners filled in.
    public static func flatten(_ points: [CGPoint], style: WireRoutingStyle, corner: WireCornerStyle) -> [CGPoint] {
        if style == .jumperCurved, points.count == 2 {
            return quadratic(points[0], jumperControl(points[0], points[1]), points[1], segments: 48)
        }
        guard style == .orthogonal, corner != .square, points.count > 2 else { return points }
        var result = [points[0]]
        for index in 1..<(points.count - 1) {
            let previous = points[index - 1], vertex = points[index], next = points[index + 1]
            let before = hypot(vertex.x - previous.x, vertex.y - previous.y)
            let after = hypot(next.x - vertex.x, next.y - vertex.y)
            let turn = (vertex.x - previous.x) * (next.y - vertex.y) - (vertex.y - previous.y) * (next.x - vertex.x)
            guard before > 0, after > 0, abs(turn) > 0.001 else {
                result.append(vertex)
                continue
            }
            let wanted = corner == .rounded ? cornerRadius : chamferLength
            let cut = min(wanted, before / 2, after / 2)
            let entry = CGPoint(x: vertex.x + (previous.x - vertex.x) * cut / before,
                                y: vertex.y + (previous.y - vertex.y) * cut / before)
            let exit = CGPoint(x: vertex.x + (next.x - vertex.x) * cut / after,
                               y: vertex.y + (next.y - vertex.y) * cut / after)
            if corner == .chamfered {
                result += [entry, exit]
            } else {
                // A circular arc between the two tangent points.
                let centre = CGPoint(x: entry.x + exit.x - vertex.x, y: entry.y + exit.y - vertex.y)
                let from = atan2(entry.y - centre.y, entry.x - centre.x)
                var sweep = atan2(exit.y - centre.y, exit.x - centre.x) - from
                if sweep > .pi { sweep -= 2 * .pi }
                if sweep < -.pi { sweep += 2 * .pi }
                let radius = hypot(entry.x - centre.x, entry.y - centre.y)
                result += (0...8).map { step in
                    let angle = from + sweep * CGFloat(step) / 8
                    return CGPoint(x: centre.x + cos(angle) * radius, y: centre.y + sin(angle) * radius)
                }
            }
        }
        result.append(points[points.count - 1])
        return result
    }

    private static func quadratic(_ a: CGPoint, _ control: CGPoint, _ b: CGPoint, segments: Int) -> [CGPoint] {
        (0...segments).map { step in
            let t = CGFloat(step) / CGFloat(segments), u = 1 - t
            return CGPoint(x: u * u * a.x + 2 * u * t * control.x + t * t * b.x,
                           y: u * u * a.y + 2 * u * t * control.y + t * t * b.y)
        }
    }

    // MARK: - Crossings

    private struct Line {
        var id: UUID
        var points: [CGPoint]
        var distances: [CGFloat]
        var length: CGFloat { distances.last ?? 0 }

        init(id: UUID, points: [CGPoint]) {
            self.id = id
            self.points = points
            var total: CGFloat = 0
            var distances: [CGFloat] = points.isEmpty ? [] : [0]
            for (a, b) in zip(points, points.dropFirst()) {
                total += hypot(b.x - a.x, b.y - a.y)
                distances.append(total)
            }
            self.distances = distances
        }

        /// Index of the segment holding `distance`.
        func segment(at distance: CGFloat) -> Int {
            var low = 0, high = points.count - 2
            while low < high {
                let middle = (low + high + 1) / 2
                if distances[middle] <= distance { low = middle } else { high = middle - 1 }
            }
            return low
        }

        func point(at distance: CGFloat) -> CGPoint {
            let index = segment(at: distance)
            let a = points[index], b = points[index + 1]
            let length = distances[index + 1] - distances[index]
            let t = length > 0 ? max(0, min(1, (distance - distances[index]) / length)) : 0
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }

        /// Whether the stretch is straight enough and far enough from the ends to carry a hop.
        func canHop(from low: CGFloat, to high: CGFloat) -> Bool {
            guard low > 0.5, high < length - 0.5 else { return false }
            var turned: CGFloat = 0
            var index = segment(at: low) + 1
            while index < points.count - 1, distances[index] < high {
                let a = points[index - 1], b = points[index], c = points[index + 1]
                var angle = atan2(c.y - b.y, c.x - b.x) - atan2(b.y - a.y, b.x - a.x)
                if angle > .pi { angle -= 2 * .pi }
                if angle < -.pi { angle += 2 * .pi }
                turned += abs(angle)
                index += 1
            }
            return turned < .pi / 6
        }
    }

    private struct SegmentRef {
        var line: Int
        var segment: Int
    }

    private struct Cell: Hashable {
        var x: Int
        var y: Int
    }

    private struct PointKey: Hashable {
        var x: Int
        var y: Int
        init(_ point: CGPoint) {
            x = Int((point.x * 2).rounded())
            y = Int((point.y * 2).rounded())
        }
    }

    /// The drawn path of every wire, keyed by ID.
    ///
    /// Where two wires cross, the one running closer to horizontal hops; when they are equally
    /// steep, the one with the later ID. That depends only on the two wires, so editing
    /// elsewhere never moves a hop.
    public static func paths(
        for inputs: [Input],
        crossing: WireCrossingStyle,
        corner: WireCornerStyle,
        hopRadius radius: CGFloat
    ) -> [UUID: WirePath] {
        let lines = inputs.map { Line(id: $0.id, points: flatten($0.points, style: $0.style, corner: corner)) }
        let cuts = crossing == .plain ? [:] : crossings(of: lines, radius: radius)
        var result: [UUID: WirePath] = [:]
        result.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            if let distances = cuts[index] {
                result[line.id] = cut(line, at: distances, style: crossing, radius: radius)
            } else {
                result[line.id] = WirePath(points: line.points)
            }
        }
        return result
    }

    /// For each wire that must hop or break, the distances along it at which to do so.
    private static func crossings(of lines: [Line], radius: CGFloat) -> [Int: [CGFloat]] {
        let size: CGFloat = 48
        var grid: [Cell: [SegmentRef]] = [:]
        var ends: Set<PointKey> = []
        var result: [Int: [CGFloat]] = [:]

        for (lineIndex, line) in lines.enumerated() where line.points.count > 1 {
            ends.insert(PointKey(line.points[0]))
            ends.insert(PointKey(line.points[line.points.count - 1]))
            for segment in 0..<(line.points.count - 1) {
                let a = line.points[segment], b = line.points[segment + 1]
                for x in Int((min(a.x, b.x) / size).rounded(.down))...Int((max(a.x, b.x) / size).rounded(.down)) {
                    for y in Int((min(a.y, b.y) / size).rounded(.down))...Int((max(a.y, b.y) / size).rounded(.down)) {
                        grid[Cell(x: x, y: y), default: []].append(SegmentRef(line: lineIndex, segment: segment))
                    }
                }
            }
        }

        // Each pair of wires is examined at a point once, however many cells or segments share it.
        struct Seen: Hashable {
            var first: Int
            var second: Int
            var point: PointKey
        }
        var seen: Set<Seen> = []
        for references in grid.values where references.count > 1 {
            for i in 0..<(references.count - 1) {
                for j in (i + 1)..<references.count {
                    var p = references[i], q = references[j]
                    guard p.line != q.line else { continue }
                    if p.line > q.line { swap(&p, &q) }
                    let first = lines[p.line], second = lines[q.line]
                    let a = first.points[p.segment], b = first.points[p.segment + 1]
                    let c = second.points[q.segment], d = second.points[q.segment + 1]
                    let r = CGPoint(x: b.x - a.x, y: b.y - a.y), s = CGPoint(x: d.x - c.x, y: d.y - c.y)
                    let denominator = r.x * s.y - r.y * s.x
                    guard abs(denominator) > 1e-6 else { continue }
                    let t = ((c.x - a.x) * s.y - (c.y - a.y) * s.x) / denominator
                    let u = ((c.x - a.x) * r.y - (c.y - a.y) * r.x) / denominator
                    let slack: CGFloat = 1e-6
                    guard t >= -slack, t <= 1 + slack, u >= -slack, u <= 1 + slack else { continue }
                    let point = CGPoint(x: a.x + r.x * t, y: a.y + r.y * t)
                    let key = PointKey(point)
                    // Where any wire ends, wires are joined rather than crossing.
                    guard !ends.contains(key), seen.insert(Seen(first: p.line, second: q.line, point: key)).inserted
                    else { continue }

                    let along = first.distances[p.segment] + hypot(r.x, r.y) * t
                    let across = second.distances[q.segment] + hypot(s.x, s.y) * u
                    // Touching is not crossing: each wire has to end up on the other's far side.
                    guard passes(second, at: across, lineFrom: a, to: b),
                          passes(first, at: along, lineFrom: c, to: d) else { continue }

                    let firstSlope = atan2(abs(r.y), abs(r.x)), secondSlope = atan2(abs(s.y), abs(s.x))
                    let firstPreferred = abs(firstSlope - secondSlope) > 0.01
                        ? firstSlope < secondSlope
                        : first.id.uuidString > second.id.uuidString
                    var choices = [(p.line, along), (q.line, across)]
                    if !firstPreferred { choices.reverse() }
                    if let (line, distance) = choices.first(where: { lines[$0.0].canHop(from: $0.1 - radius, to: $0.1 + radius) }) {
                        result[line, default: []].append(distance)
                    }
                }
            }
        }
        return result
    }

    private static func passes(_ line: Line, at distance: CGFloat, lineFrom a: CGPoint, to b: CGPoint) -> Bool {
        func side(_ point: CGPoint) -> CGFloat {
            (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
        }
        let step: CGFloat = 0.75
        return side(line.point(at: max(0, distance - step))) * side(line.point(at: min(line.length, distance + step))) < 0
    }

    private static func cut(_ line: Line, at distances: [CGFloat], style: WireCrossingStyle, radius: CGFloat) -> WirePath {
        var spans: [(low: CGFloat, high: CGFloat)] = []
        for distance in distances.sorted() {
            let low = distance - radius, high = distance + radius
            if let last = spans.last, low <= last.high + 0.5 {
                spans[spans.count - 1].high = max(last.high, high)
            } else {
                spans.append((low, high))
            }
        }

        var runs: [WirePath.Run] = []
        var current = [line.points[0]]
        var currentStart: CGFloat = 0
        var index = 1
        func advance(to distance: CGFloat) {
            while index < line.points.count, line.distances[index] < distance {
                current.append(line.points[index])
                index += 1
            }
        }
        func skip(past distance: CGFloat) {
            while index < line.points.count, line.distances[index] <= distance { index += 1 }
        }

        for span in spans {
            advance(to: span.low)
            let entry = line.point(at: span.low), exit = line.point(at: span.high)
            current.append(entry)
            if style == .gap {
                runs.append(WirePath.Run(start: currentStart, points: current))
                current = [exit]
                currentStart = span.high
            } else {
                // The hop bulges up, or left on a vertical wire.
                let chord = CGPoint(x: exit.x - entry.x, y: exit.y - entry.y)
                let length = max(0.001, hypot(chord.x, chord.y))
                var normal = CGPoint(x: -chord.y / length, y: chord.x / length)
                if normal.y > 0.001 || (abs(normal.y) <= 0.001 && normal.x > 0) {
                    normal = CGPoint(x: -normal.x, y: -normal.y)
                }
                let width = span.high - span.low
                // A quarter circle up, level across a run of crossings, a quarter circle down.
                let rise = (0...8).map { radius * (1 - cos(CGFloat($0) * .pi / 16)) }
                let offsets = rise + rise.reversed().map { width - $0 }
                for along in offsets {
                    let from = along < radius ? radius - along : (along > width - radius ? along - (width - radius) : 0)
                    let height = sqrt(max(0, radius * radius - from * from))
                    let base = line.point(at: span.low + along)
                    current.append(CGPoint(x: base.x + normal.x * height, y: base.y + normal.y * height))
                }
            }
            skip(past: span.high)
        }
        advance(to: .infinity)
        runs.append(WirePath.Run(start: currentStart, points: current))
        return WirePath(runs: runs)
    }
}

/// Keeps the last few geometry results, so redrawing an unchanged circuit costs a comparison.
public final class WireGeometryCache: @unchecked Sendable {
    public static let shared = WireGeometryCache()

    private struct Entry {
        var inputs: [WireGeometry.Input]
        var crossing: WireCrossingStyle
        var corner: WireCornerStyle
        var radius: CGFloat
        var paths: [UUID: WirePath]
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private let capacity: Int

    public init(capacity: Int = 4) {
        self.capacity = capacity
    }

    public func paths(
        for inputs: [WireGeometry.Input],
        appearance: WireAppearance,
        wireWidth: CGFloat
    ) -> [UUID: WirePath] {
        let radius = WireGeometry.hopRadius(wireWidth: wireWidth)
        lock.lock()
        defer { lock.unlock() }
        if let index = entries.firstIndex(where: {
            $0.crossing == appearance.crossing && $0.corner == appearance.corner
                && $0.radius == radius && $0.inputs == inputs
        }) {
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.paths
        }
        let paths = WireGeometry.paths(
            for: inputs, crossing: appearance.crossing, corner: appearance.corner, hopRadius: radius
        )
        entries.append(Entry(inputs: inputs, crossing: appearance.crossing, corner: appearance.corner,
                             radius: radius, paths: paths))
        if entries.count > capacity { entries.removeFirst() }
        return paths
    }
}
