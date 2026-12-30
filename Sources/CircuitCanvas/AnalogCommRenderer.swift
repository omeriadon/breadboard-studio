#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// CoreGraphics artwork for the analog, power, audio and display pack, drawn in the component's
/// local, flipped coordinates. Live glow only shows while `isSimulating`.
enum AnalogCommRenderer {
    private static let pitch = ComponentRenderer.pitch

    static func draw(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        rect: CGRect,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSimulating: Bool,
        renderStyle: ComponentRenderStyle
    ) {
        ctx.saveGState()
        let isSchematic = renderStyle == .schematic
        let isLive = isSimulating && (telemetry?.isActive ?? false)
        switch descriptor.symbolKind {
        case .bridgeRectifier:
            drawBridge(descriptor, rect: rect, isLive: isLive, in: ctx, theme: theme, isSchematic: isSchematic)
        case .transformer:
            drawTransformer(descriptor, rect: rect, isLive: isLive, in: ctx, theme: theme, isSchematic: isSchematic)
        case .solidStateRelay:
            drawRelay(descriptor, rect: rect, isOn: isLive, in: ctx, theme: theme, isSchematic: isSchematic)
        case .quadSevenSegment:
            drawDisplay(descriptor, rect: rect, segments: isSimulating ? (telemetry?.segmentBrightness ?? [:]) : [:], in: ctx, theme: theme, isSchematic: isSchematic)
        case .electretMicrophone:
            drawMicrophone(c, descriptor: descriptor, rect: rect, isLive: isLive, in: ctx, theme: theme, isSchematic: isSchematic)
        default:
            if let names = chipNames(descriptor.symbolKind) {
                if isSchematic {
                    ComponentRenderer.drawSchematicBoxPackage(rect: rect, title: names.title, subtitle: names.subtitle, descriptor: descriptor, in: ctx, theme: theme)
                } else {
                    ComponentRenderer.drawDIPPackage(rect: rect, title: names.title, subtitle: names.subtitle, descriptor: descriptor, in: ctx, theme: theme)
                }
            }
        }
        ctx.restoreGState()
    }

    /// Value line shown above the component.
    static func subtitle(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        telemetry: ComponentTelemetry?,
        isSimulating: Bool
    ) -> String? {
        switch descriptor.symbolKind {
        case .transformer:
            let primary = Int(c.doubleProperty("primaryTurns", default: 1000).rounded())
            let secondary = Int(c.doubleProperty("secondaryTurns", default: 100).rounded())
            return "\(primary):\(secondary)"
        case .solidStateRelay:
            return isSimulating && telemetry?.isActive == true ? "ON" : nil
        case .electretMicrophone:
            let frequency = EngineeringFormatter.format(c.doubleProperty("frequencyHz", default: 5), unit: "Hz", precision: 1)
            let level = Int((c.doubleProperty("soundLevel", default: 0.5) * 100).rounded())
            return "\(frequency) • \(level)%"
        default:
            return nil
        }
    }

    private static func chipNames(_ kind: SymbolKind) -> (title: String, subtitle: String)? {
        switch kind {
        case .cd4017: return ("CD4017", "DECADE CTR")
        case .ic74HC14: return ("74HC14", "SCHMITT NOT")
        case .lm358: return ("LM358", "DUAL OPAMP")
        case .lm339: return ("LM339", "QUAD COMP")
        case .lm386: return ("LM386", "AUDIO AMP")
        default: return nil
        }
    }

    // MARK: - Primitives

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    private static func box(_ rect: CGRect, radius: CGFloat, fill: CGColor, stroke: CGColor, in ctx: CGContext) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(fill)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(1.3)
        ctx.strokePath()
    }

    private static func line(_ points: [CGPoint], color: CGColor, width: CGFloat = 1.6, in ctx: CGContext) {
        guard let first = points.first else {
            return
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.move(to: first)
        for point in points.dropFirst() {
            ctx.addLine(to: point)
        }
        ctx.strokePath()
    }

    private static func label(_ text: String, at point: CGPoint, size: CGFloat, color: CGColor, in ctx: CGContext) {
        ComponentRenderer.drawText(text, at: point, font: ComponentRenderer.cachedMonospacedFont(size: size, weight: .bold), color: color, in: ctx)
    }

    /// A lead from every pin to the nearest point of the body.
    private static func leads(_ descriptor: ComponentDescriptor, to body: CGRect, color: CGColor, in ctx: CGContext) {
        for pin in descriptor.pins {
            let start = CGPoint(x: CGFloat(pin.offset.x) * pitch, y: CGFloat(pin.offset.y) * pitch)
            let end = CGPoint(
                x: min(max(start.x, body.minX), body.maxX),
                y: min(max(start.y, body.minY), body.maxY)
            )
            line([start, end], color: color, width: 2.2, in: ctx)
        }
    }

    /// Draws the leads and body shared by the modules, and returns the body.
    private static func module(
        _ descriptor: ComponentDescriptor,
        rect: CGRect,
        inset: CGFloat,
        accent: CGColor?,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSchematic: Bool
    ) -> CGRect {
        let body = rect.insetBy(dx: inset, dy: 6)
        leads(descriptor, to: body, color: isSchematic ? theme.textPrimary : theme.pinMetal, in: ctx)
        box(
            body,
            radius: isSchematic ? 2 : 6,
            fill: isSchematic ? theme.componentBodyFill : color(0.11, 0.12, 0.14),
            stroke: accent ?? (isSchematic ? theme.textPrimary : color(0.36, 0.40, 0.46)),
            in: ctx
        )
        return body
    }

    private static func ink(_ theme: CanvasTheme, isSchematic: Bool) -> CGColor {
        isSchematic ? theme.textPrimary : color(0.90, 0.92, 0.96)
    }

    // MARK: - Modules

    private static func drawBridge(
        _ descriptor: ComponentDescriptor,
        rect: CGRect,
        isLive: Bool,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSchematic: Bool
    ) {
        let body = module(descriptor, rect: rect, inset: 10, accent: isLive ? theme.electricCyan : nil, in: ctx, theme: theme, isSchematic: isSchematic)
        let radius = min(body.width, body.height) * 0.3
        let tint = isLive ? theme.electricCyan : ink(theme, isSchematic: isSchematic)
        line(
            [
                CGPoint(x: body.midX, y: body.midY - radius),
                CGPoint(x: body.midX + radius, y: body.midY),
                CGPoint(x: body.midX, y: body.midY + radius),
                CGPoint(x: body.midX - radius, y: body.midY),
                CGPoint(x: body.midX, y: body.midY - radius)
            ],
            color: tint,
            in: ctx
        )
        label("~", at: CGPoint(x: body.minX + 8, y: pitch), size: 9, color: tint, in: ctx)
        label("~", at: CGPoint(x: body.minX + 8, y: pitch * 3), size: 9, color: tint, in: ctx)
        label("+", at: CGPoint(x: body.maxX - 8, y: pitch), size: 9, color: tint, in: ctx)
        label("−", at: CGPoint(x: body.maxX - 8, y: pitch * 3), size: 9, color: tint, in: ctx)
        label("DB107", at: CGPoint(x: body.midX, y: body.midY), size: 7, color: tint, in: ctx)
    }

    private static func drawTransformer(
        _ descriptor: ComponentDescriptor,
        rect: CGRect,
        isLive: Bool,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSchematic: Bool
    ) {
        let body = module(descriptor, rect: rect, inset: 12, accent: nil, in: ctx, theme: theme, isSchematic: isSchematic)
        let tint = isLive ? theme.electricCyan : (isSchematic ? theme.textPrimary : color(0.86, 0.55, 0.26))
        let turns = 4
        let step = (body.height - 16) / CGFloat(turns)
        for (x, sign) in [(body.midX - 12, CGFloat(1)), (body.midX + 12, CGFloat(-1))] {
            for turn in 0..<turns {
                let top = body.minY + 8 + step * CGFloat(turn)
                line(
                    [CGPoint(x: x, y: top), CGPoint(x: x + sign * 7, y: top + step / 2), CGPoint(x: x, y: top + step)],
                    color: tint,
                    in: ctx
                )
            }
        }
        for offset in [CGFloat(-2), 2] {
            line(
                [CGPoint(x: body.midX + offset, y: body.minY + 8), CGPoint(x: body.midX + offset, y: body.maxY - 8)],
                color: ink(theme, isSchematic: isSchematic),
                width: 1.2,
                in: ctx
            )
        }
    }

    private static func drawRelay(
        _ descriptor: ComponentDescriptor,
        rect: CGRect,
        isOn: Bool,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSchematic: Bool
    ) {
        let body = module(descriptor, rect: rect, inset: 12, accent: isOn ? theme.electricCyan : nil, in: ctx, theme: theme, isSchematic: isSchematic)
        let tint = ink(theme, isSchematic: isSchematic)
        label("SSR", at: CGPoint(x: body.midX, y: body.minY + 12), size: 9, color: tint, in: ctx)
        let lamp = CGRect(x: body.minX + 10, y: body.midY - 1, width: 10, height: 10)
        if isOn {
            ctx.setFillColor(color(1.0, 0.30, 0.26, 0.25))
            ctx.fillEllipse(in: lamp.insetBy(dx: -4, dy: -4))
        }
        ctx.setFillColor(isOn ? color(1.0, 0.30, 0.26) : color(0.40, 0.20, 0.20))
        ctx.fillEllipse(in: lamp)
        let pivot = CGPoint(x: body.midX + 4, y: body.midY + 8)
        let contact = CGPoint(x: body.maxX - 10, y: body.midY + 8)
        line([pivot, CGPoint(x: contact.x, y: isOn ? contact.y : contact.y - 10)], color: isOn ? theme.electricCyan : tint, width: 2, in: ctx)
        label("PHOTO-ISOLATED", at: CGPoint(x: body.midX, y: body.maxY - 9), size: 6, color: tint, in: ctx)
    }

    // MARK: - 4-Digit Display

    private static func drawDisplay(
        _ descriptor: ComponentDescriptor,
        rect: CGRect,
        segments lit: [String: Double],
        in ctx: CGContext,
        theme: CanvasTheme,
        isSchematic: Bool
    ) {
        let body = rect.insetBy(dx: 16, dy: 14)
        leads(descriptor, to: body, color: isSchematic ? theme.textPrimary : theme.pinMetal, in: ctx)
        box(
            body,
            radius: isSchematic ? 2 : 4,
            fill: isSchematic ? theme.componentBodyFill : color(0.05, 0.05, 0.06),
            stroke: isSchematic ? theme.textPrimary : color(0.30, 0.32, 0.36),
            in: ctx
        )

        let on = color(1.0, 0.24, 0.20)
        let off = isSchematic ? color(0.5, 0.5, 0.5, 0.22) : color(0.28, 0.08, 0.08)
        let cell = (body.width - 12) / 4
        for digit in 1...4 {
            let x = body.minX + 6 + cell * CGFloat(digit - 1) + cell * 0.18
            let width = cell * 0.5
            let top = body.minY + 8
            let bottom = body.maxY - 8
            let middle = body.midY
            let shapes: [String: [CGPoint]] = [
                "a": [CGPoint(x: x, y: top), CGPoint(x: x + width, y: top)],
                "b": [CGPoint(x: x + width, y: top + 2), CGPoint(x: x + width, y: middle - 2)],
                "c": [CGPoint(x: x + width, y: middle + 2), CGPoint(x: x + width, y: bottom - 2)],
                "d": [CGPoint(x: x, y: bottom), CGPoint(x: x + width, y: bottom)],
                "e": [CGPoint(x: x, y: middle + 2), CGPoint(x: x, y: bottom - 2)],
                "f": [CGPoint(x: x, y: top + 2), CGPoint(x: x, y: middle - 2)],
                "g": [CGPoint(x: x, y: middle), CGPoint(x: x + width, y: middle)]
            ]
            for (name, points) in shapes {
                let isLit = (lit["\(digit)\(name)"] ?? 0) > 0
                line(points, color: isLit ? on : off, width: 3, in: ctx)
            }
            ctx.setFillColor((lit["\(digit)dp"] ?? 0) > 0 ? on : off)
            ctx.fillEllipse(in: CGRect(x: x + width + 4, y: bottom - 2, width: 4, height: 4))
        }
    }

    // MARK: - Microphone

    private static func drawMicrophone(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        rect: CGRect,
        isLive: Bool,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSchematic: Bool
    ) {
        let body = module(descriptor, rect: rect, inset: 10, accent: isLive ? theme.electricCyan : nil, in: ctx, theme: theme, isSchematic: isSchematic)
        let centre = CGPoint(x: body.minX + 20, y: body.midY)
        let radius: CGFloat = 13
        let capsule = CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)
        ctx.setFillColor(isSchematic ? theme.componentBodyFill : color(0.62, 0.65, 0.70))
        ctx.fillEllipse(in: capsule)
        ctx.setStrokeColor(ink(theme, isSchematic: isSchematic))
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: capsule)
        label("MIC", at: centre, size: 7, color: isSchematic ? theme.textPrimary : color(0.10, 0.11, 0.13), in: ctx)

        guard isLive else {
            return
        }
        // Arcs spread with the sound level.
        let level = CGFloat(c.doubleProperty("soundLevel", default: 0.5))
        for ring in 1...3 where level * 3 > CGFloat(ring - 1) {
            ctx.setStrokeColor(theme.electricCyan.copy(alpha: 1 - CGFloat(ring) * 0.22) ?? theme.electricCyan)
            ctx.addArc(center: centre, radius: radius + CGFloat(ring) * 4, startAngle: -0.6, endAngle: 0.6, clockwise: false)
            ctx.strokePath()
        }
    }
}
