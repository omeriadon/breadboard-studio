import Foundation

/// Computes clean orthogonal (Manhattan) or jumper wire paths between grid endpoints.
public enum WireRouter {
    /// Returns the ordered list of grid points along a wire from `start` to `end`.
    public static func route(
        from start: GridPoint,
        to end: GridPoint,
        style: WireRoutingStyle,
        waypoints: [GridPoint] = []
    ) -> [GridPoint] {
        if !waypoints.isEmpty {
            var full: [GridPoint] = [start]
            var prev = start
            for wp in waypoints {
                let seg = routeSegment(from: prev, to: wp, style: style)
                full.append(contentsOf: seg.dropFirst())
                prev = wp
            }
            let tail = routeSegment(from: prev, to: end, style: style)
            full.append(contentsOf: tail.dropFirst())
            return deduplicateConsecutive(full)
        }
        return routeSegment(from: start, to: end, style: style)
    }

    private static func routeSegment(from a: GridPoint, to b: GridPoint, style: WireRoutingStyle) -> [GridPoint] {
        switch style {
        case .straight, .jumperCurved:
            return [a, b]
        case .orthogonal:
            if a.x == b.x || a.y == b.y {
                return [a, b]
            }
            let dx = abs(b.x - a.x)
            let dy = abs(b.y - a.y)
            // Z-shape or L-shape depending on aspect ratio for clean PCB-like traces
            if dx >= dy {
                let midX = a.x + (b.x - a.x) / 2
                return deduplicateConsecutive([
                    a,
                    GridPoint(x: midX, y: a.y),
                    GridPoint(x: midX, y: b.y),
                    b
                ])
            } else {
                let midY = a.y + (b.y - a.y) / 2
                return deduplicateConsecutive([
                    a,
                    GridPoint(x: a.x, y: midY),
                    GridPoint(x: b.x, y: midY),
                    b
                ])
            }
        }
    }

    private static func deduplicateConsecutive(_ pts: [GridPoint]) -> [GridPoint] {
        var result: [GridPoint] = []
        for p in pts {
            if result.last != p {
                result.append(p)
            }
        }
        return result
    }
}
