#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// CoreGraphics artwork for the digital logic pack, drawn in the component's local, flipped coordinates.
/// Live glow only shows while `isSimulating`.
enum DigitalLogicRenderer {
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
        switch descriptor.symbolKind {
        case .lcd1602:
            drawLCD(c, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: renderStyle)
        case .logicProbe:
            drawProbe(rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: renderStyle)
        case .clockGenerator:
            drawClock(rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: renderStyle)
        default:
            if let names = chipNames(descriptor.symbolKind) {
                if renderStyle == .schematic {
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
        case .clockGenerator:
            let frequency = EngineeringFormatter.format(c.doubleProperty("frequencyHz", default: 1), unit: "Hz", precision: 1)
            return "\(frequency) • \(c.stringProperty("voltage", default: "5V"))"
        case .logicProbe:
            guard isSimulating else {
                return nil
            }
            return telemetry?.logicLevel?.rawValue
        default:
            return nil
        }
    }

    private static func chipNames(_ kind: SymbolKind) -> (title: String, subtitle: String)? {
        switch kind {
        case .ic74HC08: return ("74HC08", "QUAD AND")
        case .ic74HC32: return ("74HC32", "QUAD OR")
        case .ic74HC86: return ("74HC86", "QUAD XOR")
        case .ic74HC02: return ("74HC02", "QUAD NOR")
        case .ic74HC74: return ("74HC74", "DUAL D-FF")
        case .ic74HC595: return ("74HC595", "SHIFT REG")
        case .ic74HC161: return ("74HC161", "COUNTER")
        case .ic74HC138: return ("74HC138", "3 TO 8")
        case .cd4511: return ("CD4511", "BCD 7-SEG")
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

    // MARK: - Character LCD

    private static func drawLCD(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        rect: CGRect,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSimulating: Bool,
        renderStyle: ComponentRenderStyle
    ) {
        let isSchematic = renderStyle == .schematic
        let body = CGRect(x: rect.minX + 4, y: rect.minY + 4, width: rect.width - 8, height: rect.height - 16)
        leads(descriptor, to: body, color: isSchematic ? theme.textPrimary : theme.pinMetal, in: ctx)
        box(
            body,
            radius: isSchematic ? 2 : 5,
            fill: isSchematic ? theme.componentBodyFill : color(0.08, 0.34, 0.20),
            stroke: isSchematic ? theme.textPrimary : color(0.20, 0.60, 0.40),
            in: ctx
        )

        let isLive = isSimulating && (telemetry?.isActive ?? false)
        let isBlue = c.stringProperty("backlight", default: "Green") == "Blue"
        let lit = isBlue ? color(0.10, 0.32, 0.86) : color(0.60, 0.82, 0.16)
        let ink = isBlue ? color(0.94, 0.97, 1.0) : color(0.08, 0.14, 0.04)
        let screen = body.insetBy(dx: 12, dy: 14)
        box(screen, radius: 3, fill: isLive ? lit : color(0.10, 0.13, 0.10), stroke: color(0.04, 0.05, 0.06), in: ctx)

        let cellWidth = (screen.width - 8) / 16
        let cellHeight = (screen.height - 6) / 2
        for row in 0..<2 {
            let fallback = descriptor.defaultPropertyMap["line\(row + 1)"]?.stringValue ?? ""
            let text = isLive ? Array(c.stringProperty("line\(row + 1)", default: fallback).prefix(16)) : []
            for column in 0..<16 {
                let cell = CGRect(
                    x: screen.minX + 4 + cellWidth * CGFloat(column),
                    y: screen.minY + 3 + cellHeight * CGFloat(row),
                    width: cellWidth,
                    height: cellHeight
                ).insetBy(dx: 0.6, dy: 1)
                ctx.setFillColor(color(0, 0, 0, isLive ? 0.08 : 0.25))
                ctx.fill(cell)
                if column < text.count {
                    label(String(text[column]), at: CGPoint(x: cell.midX, y: cell.midY), size: 8.5, color: ink, in: ctx)
                }
            }
        }
    }

    // MARK: - Logic Probe

    private static func drawProbe(
        rect: CGRect,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSimulating: Bool,
        renderStyle: ComponentRenderStyle
    ) {
        let isSchematic = renderStyle == .schematic
        let level = isSimulating ? telemetry?.logicLevel : nil
        let body = CGRect(x: rect.minX + 12, y: rect.minY + 6, width: rect.width - 14, height: rect.height - 12)
        line(
            [CGPoint(x: rect.minX, y: pitch), CGPoint(x: body.minX, y: pitch)],
            color: isSchematic ? theme.textPrimary : theme.pinMetal,
            width: 2.2,
            in: ctx
        )

        let tint: CGColor
        switch level {
        case .high: tint = color(1.0, 0.30, 0.26)
        case .low: tint = color(0.20, 0.56, 1.0)
        case .pulse: tint = color(1.0, 0.78, 0.16)
        case .floating, nil: tint = theme.textSecondary
        }
        box(
            body,
            radius: isSchematic ? 2 : body.height / 2,
            fill: isSchematic ? theme.componentBodyFill : color(0.11, 0.12, 0.14),
            stroke: tint,
            in: ctx
        )
        if level == .high || level == .pulse {
            ctx.setFillColor(tint.copy(alpha: 0.22) ?? tint)
            ctx.fillEllipse(in: body.insetBy(dx: -4, dy: -4))
        }
        label(level?.rawValue ?? "PROBE", at: CGPoint(x: body.midX, y: body.midY), size: 8, color: tint, in: ctx)
    }

    // MARK: - Clock Generator

    private static func drawClock(
        rect: CGRect,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSimulating: Bool,
        renderStyle: ComponentRenderStyle
    ) {
        let isSchematic = renderStyle == .schematic
        let isOn = isSimulating && (telemetry?.isActive ?? false)
        let body = rect.insetBy(dx: 12, dy: 6)
        let lead = isSchematic ? theme.textPrimary : theme.pinMetal
        line([CGPoint(x: rect.minX, y: pitch), CGPoint(x: body.minX, y: pitch)], color: lead, width: 2.2, in: ctx)
        line([CGPoint(x: body.maxX, y: pitch), CGPoint(x: rect.maxX, y: pitch)], color: lead, width: 2.2, in: ctx)
        box(
            body,
            radius: isSchematic ? 2 : 6,
            fill: isSchematic ? theme.componentBodyFill : color(0.11, 0.12, 0.14),
            stroke: isOn ? theme.electricCyan : (isSchematic ? theme.textPrimary : color(0.36, 0.40, 0.46)),
            in: ctx
        )

        let trace = isOn ? theme.electricCyan : theme.textSecondary
        let low = body.midY + 2
        let high = body.midY - 10
        let step = (body.width - 16) / 4
        var points = [CGPoint(x: body.minX + 8, y: low)]
        for index in 0..<4 {
            let x = body.minX + 8 + step * CGFloat(index)
            let y = index.isMultiple(of: 2) ? high : low
            points.append(CGPoint(x: x, y: y))
            points.append(CGPoint(x: x + step, y: y))
        }
        line(points, color: trace, in: ctx)
        label("CLK", at: CGPoint(x: body.midX, y: body.maxY - 9), size: 8, color: trace, in: ctx)
    }
}
