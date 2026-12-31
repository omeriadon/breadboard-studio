import CoreGraphics
import Foundation

/// Where a docked pane sits, as a fraction of the room left over in the canvas area:
/// (0, 0) is the top left corner and (1, 1) the bottom right. Stays on screen at any window size.
struct PanePosition: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
}

/// What a pane remembers across launches.
struct PaneState: Codable, Equatable, Sendable {
    var position: PanePosition
    var isFloating = false
    var isMinimised = false
    /// Set when the minimised bar has been dragged; `nil` puts it at the closest edge.
    var minimisedPosition: PanePosition?
    /// The floating window's frame, in screen coordinates.
    var windowFrame: CGRect?
}

/// Layout arithmetic for panes. Coordinates have their origin at the top left.
enum PaneGeometry {
    static let snapDistance: CGFloat = 16

    static func frame(_ position: PanePosition, size: CGSize, in area: CGRect) -> CGRect {
        let size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        func fraction(_ value: Double) -> CGFloat { CGFloat(min(1, max(0, value))) }
        return CGRect(
            x: (area.minX + (area.width - size.width) * fraction(position.x)).rounded(),
            y: (area.minY + (area.height - size.height) * fraction(position.y)).rounded(),
            width: size.width, height: size.height
        )
    }

    /// The position that puts a pane's top left corner at `origin`, snapped to nearby edges.
    static func position(of origin: CGPoint, size: CGSize, in area: CGRect) -> PanePosition {
        func fraction(_ offset: CGFloat, _ free: CGFloat) -> Double {
            guard free > 0 else { return 0.5 }
            if offset <= snapDistance { return 0 }
            if offset >= free - snapDistance { return 1 }
            return Double(offset / free)
        }
        return PanePosition(
            x: fraction(origin.x - area.minX, area.width - min(size.width, area.width)),
            y: fraction(origin.y - area.minY, area.height - min(size.height, area.height))
        )
    }

    /// Where the bar of a minimised pane goes: against the edge closest to the pane.
    static func minimisedPosition(of pane: CGRect, barSize: CGSize, in area: CGRect) -> PanePosition {
        let distances: [(edge: CGRectEdge, distance: CGFloat)] = [
            (.maxYEdge, area.maxY - pane.maxY),
            (.minXEdge, pane.minX - area.minX),
            (.maxXEdge, area.maxX - pane.maxX),
            (.minYEdge, pane.minY - area.minY),
        ]
        // The first of equals wins, so a corner pane drops to the bottom.
        let nearest = distances.reduce(distances[0]) { $1.distance < $0.distance ? $1 : $0 }.edge
        // Centred on the pane, but hugging a side if the pane touches just that one.
        var origin = CGPoint(x: pane.midX - barSize.width / 2, y: pane.midY - barSize.height / 2)
        let atLeft = pane.minX - area.minX <= snapDistance
        let atRight = area.maxX - pane.maxX <= snapDistance
        if atLeft != atRight { origin.x = atLeft ? area.minX : area.maxX - barSize.width }
        var result = position(of: origin, size: barSize, in: area)
        switch nearest {
        case .minXEdge: result.x = 0
        case .maxXEdge: result.x = 1
        case .minYEdge: result.y = 0
        case .maxYEdge: result.y = 1
        }
        return result
    }

    /// Moves a floating window back onto a screen if none shows its top bar any more.
    static func onScreen(_ frame: CGRect, screens: [CGRect]) -> CGRect {
        // Screen coordinates have their origin at the bottom left, so the bar is at maxY.
        let bar = CGRect(x: frame.minX, y: frame.maxY - 36, width: frame.width, height: 36)
        let reachable = screens.contains { screen in
            let visible = screen.intersection(bar)
            return visible.width >= min(80, bar.width) && visible.height >= 18
        }
        guard !reachable, let screen = screens.first else { return frame }
        var result = frame
        result.size.width = min(frame.width, screen.width)
        result.size.height = min(frame.height, screen.height)
        result.origin.x = min(max(frame.minX, screen.minX), screen.maxX - result.width)
        result.origin.y = min(max(frame.minY, screen.minY), screen.maxY - result.height)
        return result
    }
}
