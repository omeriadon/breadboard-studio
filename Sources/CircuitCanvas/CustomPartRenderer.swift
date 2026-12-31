import CircuitCore
import CoreGraphics
import Foundation

/// Draws the artwork of a designed part. The canvas and the part designer both use it.
public enum CustomPartRenderer {
    public static func draw(_ artwork: PartArtwork, component: ComponentInstance?, in ctx: CGContext, theme: CanvasTheme) {
        let pitch = ComponentRenderer.pitch
        func point(_ symbol: SymbolPoint) -> CGPoint {
            CGPoint(x: symbol.x * pitch, y: symbol.y * pitch)
        }

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(theme.textPrimary)
        ctx.setLineWidth(1.6)

        for shape in artwork.shapes {
            switch shape {
            case let .line(from, to):
                ctx.strokeLineSegments(between: [point(from), point(to)])
            case let .rect(origin, width, height):
                let start = point(origin)
                ctx.stroke(CGRect(x: start.x, y: start.y, width: width * pitch, height: height * pitch))
            case let .circle(center, radius):
                let middle = point(center)
                ctx.strokeEllipse(in: CGRect(x: middle.x - radius * pitch, y: middle.y - radius * pitch,
                                             width: radius * pitch * 2, height: radius * pitch * 2))
            case let .arc(center, radius, start, end):
                ctx.addArc(center: point(center), radius: radius * pitch,
                           startAngle: start * .pi / 180, endAngle: end * .pi / 180, clockwise: false)
                ctx.strokePath()
            case let .polyline(points):
                ctx.addLines(between: points.map(point))
                ctx.strokePath()
            case let .dynamicText(position, key):
                ComponentRenderer.drawText(text(for: key, artwork: artwork, component: component), at: point(position),
                                           font: ComponentRenderer.cachedSystemFont(size: 10, weight: .medium),
                                           color: theme.textPrimary, in: ctx)
            }
        }

        for pin in artwork.pins {
            let tip = point(pin.position)
            let length = pin.length * pitch
            // The lead runs from the connection point back towards the body.
            let inward: CGVector
            switch pin.direction {
            case .left: inward = CGVector(dx: 1, dy: 0)
            case .right: inward = CGVector(dx: -1, dy: 0)
            case .up: inward = CGVector(dx: 0, dy: 1)
            case .down: inward = CGVector(dx: 0, dy: -1)
            }
            let base = CGPoint(x: tip.x + inward.dx * length, y: tip.y + inward.dy * length)
            ctx.strokeLineSegments(between: [tip, base])
            let label = CGPoint(x: base.x + inward.dx * 12, y: base.y + inward.dy * 10)
            ComponentRenderer.drawText(pin.name, at: label,
                                       font: ComponentRenderer.cachedSystemFont(size: 8.5, weight: .medium),
                                       color: theme.textPrimary, in: ctx)
        }
        ctx.restoreGState()
    }

    private static func text(for key: String, artwork: PartArtwork, component: ComponentInstance?) -> String {
        if let value = component?.properties[key] {
            if let number = value.doubleValue, let unit = artwork.units[key], unit != .text {
                return SIValue.format(number, unit: unit)
            }
            if let string = value.stringValue {
                return string
            }
        }
        return artwork.texts[key] ?? key
    }
}
