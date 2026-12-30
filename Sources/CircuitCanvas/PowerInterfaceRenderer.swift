#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// CoreGraphics artwork for the power and interface pack, drawn in the component's local,
/// flipped coordinates. Live glow only shows while `isSimulating`.
enum PowerInterfaceRenderer {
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
        defer { ctx.restoreGState() }
        let isSchematic = renderStyle == .schematic
        let isLive = isSimulating && (telemetry?.isActive ?? false)

        if let names = chipNames(descriptor.symbolKind) {
            if isSchematic {
                ComponentRenderer.drawSchematicBoxPackage(rect: rect, title: names.title, subtitle: names.subtitle, descriptor: descriptor, in: ctx, theme: theme)
            } else {
                ComponentRenderer.drawDIPPackage(rect: rect, title: names.title, subtitle: names.subtitle, descriptor: descriptor, in: ctx, theme: theme)
            }
            return
        }

        let ink = isSchematic ? theme.textPrimary : color(0.90, 0.92, 0.96)
        switch descriptor.symbolKind {
        case .schottkyDiode, .irLED, .irPhotodiode:
            let glow = isLive ? CGFloat(telemetry?.brightness ?? 1) : 0
            drawDiode(descriptor.symbolKind, rect: rect, glow: glow, in: ctx, theme: theme, isSchematic: isSchematic)
        case .lm317:
            drawModule(descriptor, rect: rect, title: "LM317", isLive: isLive, in: ctx, theme: theme, isSchematic: isSchematic, ink: ink)
        case .tl431:
            drawModule(descriptor, rect: rect, title: "TL431", isLive: isLive, in: ctx, theme: theme, isSchematic: isSchematic, ink: ink)
        case .acs712:
            drawModule(descriptor, rect: rect, title: "ACS712", isLive: isLive, in: ctx, theme: theme, isSchematic: isSchematic, ink: ink)
            drawPinNames(descriptor, rect: rect, color: ink, in: ctx)
        case .ds3231:
            drawModule(descriptor, rect: rect, title: "DS3231", isLive: isLive, in: ctx, theme: theme, isSchematic: isSchematic, ink: ink)
            drawPinNames(descriptor, rect: rect, color: ink, in: ctx)
        default:
            break
        }
    }

    /// Value line shown above the component.
    static func subtitle(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        telemetry: ComponentTelemetry?,
        isSimulating: Bool
    ) -> String? {
        let live = isSimulating ? telemetry : nil
        switch descriptor.symbolKind {
        case .lm317, .tl431:
            return live.map { EngineeringFormatter.format($0.voltageDrop, unit: "V") }
        case .acs712:
            return live.map { EngineeringFormatter.format($0.current, unit: "A", precision: 2) }
        case .schottkyDiode:
            return "Vf \(String(format: "%.1f", c.doubleProperty("forwardVoltage", default: 0.3)))V"
        case .irPhotodiode:
            return live.map { "IR \(Int(($0.brightness * 100).rounded()))%" }
        case .ds3231:
            return c.stringProperty("time", default: "12:00:00")
        default:
            return nil
        }
    }

    private static func chipNames(_ kind: SymbolKind) -> (title: String, subtitle: String)? {
        switch kind {
        case .ic74HC4051: return ("74HC4051", "8CH MUX")
        case .ic74HC165: return ("74HC165", "PISO SHIFT")
        case .eeprom24LC256: return ("24LC256", "I2C EEPROM")
        default: return nil
        }
    }

    // MARK: - Primitives

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    private static func line(_ points: [CGPoint], color: CGColor, width: CGFloat = 1.8, in ctx: CGContext) {
        guard let first = points.first else {
            return
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: first)
        for point in points.dropFirst() {
            ctx.addLine(to: point)
        }
        ctx.strokePath()
    }

    private static func label(_ text: String, at point: CGPoint, size: CGFloat, color: CGColor, in ctx: CGContext) {
        ComponentRenderer.drawText(text, at: point, font: ComponentRenderer.cachedMonospacedFont(size: size, weight: .bold), color: color, in: ctx)
    }

    // MARK: - Diodes

    private static func drawDiode(
        _ kind: SymbolKind,
        rect: CGRect,
        glow: CGFloat,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSchematic: Bool
    ) {
        let y = pitch
        let left = rect.midX - 11
        let right = rect.midX + 11
        let ink = isSchematic ? theme.textPrimary : theme.pinMetal
        let infrared = color(0.66, 0.36, 0.92)

        if glow > 0.01 {
            ctx.setFillColor(color(0.66, 0.36, 0.92, 0.15 + 0.3 * min(glow, 1)))
            ctx.fillEllipse(in: CGRect(x: rect.midX - 20, y: y - 20, width: 40, height: 40))
        }
        line([CGPoint(x: 0, y: y), CGPoint(x: left, y: y)], color: ink, in: ctx)
        line([CGPoint(x: right, y: y), CGPoint(x: rect.width, y: y)], color: ink, in: ctx)

        if !isSchematic {
            let body = CGRect(x: left - 6, y: y - 12, width: right - left + 12, height: 24)
            ctx.addPath(CGPath(roundedRect: body, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.setFillColor(kind == .schottkyDiode ? color(0.11, 0.12, 0.14) : color(0.24, 0.14, 0.34))
            ctx.fillPath()
        }

        let symbol = isSchematic ? theme.textPrimary : color(0.90, 0.92, 0.96)
        line(
            [CGPoint(x: left, y: y - 8), CGPoint(x: right - 4, y: y), CGPoint(x: left, y: y + 8), CGPoint(x: left, y: y - 8)],
            color: symbol,
            in: ctx
        )
        let bar = right - 2
        if kind == .schottkyDiode {
            // The S-shaped cathode bar.
            line(
                [
                    CGPoint(x: bar + 4, y: y - 6), CGPoint(x: bar + 4, y: y - 9), CGPoint(x: bar, y: y - 9),
                    CGPoint(x: bar, y: y + 9), CGPoint(x: bar - 4, y: y + 9), CGPoint(x: bar - 4, y: y + 6)
                ],
                color: symbol,
                in: ctx
            )
            return
        }
        line([CGPoint(x: bar, y: y - 8), CGPoint(x: bar, y: y + 8)], color: symbol, in: ctx)

        // Arrows leave an emitter and point into a receiver.
        let isReceiver = kind == .irPhotodiode
        for offset in [CGFloat(-5), 5] {
            let near = CGPoint(x: rect.midX + offset, y: y - 12)
            let far = CGPoint(x: near.x + 8, y: near.y - 9)
            let tip = isReceiver ? near : far
            let step: CGFloat = isReceiver ? 1 : -1
            line([near, far], color: infrared, width: 1.3, in: ctx)
            line([CGPoint(x: tip.x + 4 * step, y: tip.y), tip, CGPoint(x: tip.x, y: tip.y - 4 * step)], color: infrared, width: 1.3, in: ctx)
        }
    }

    // MARK: - Modules

    private static func drawModule(
        _ descriptor: ComponentDescriptor,
        rect: CGRect,
        title: String,
        isLive: Bool,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSchematic: Bool,
        ink: CGColor
    ) {
        let body = rect.insetBy(dx: 10, dy: 8)
        for pin in descriptor.pins {
            let start = CGPoint(x: CGFloat(pin.offset.x) * pitch, y: CGFloat(pin.offset.y) * pitch)
            let end = CGPoint(x: min(max(start.x, body.minX), body.maxX), y: min(max(start.y, body.minY), body.maxY))
            line([start, end], color: isSchematic ? theme.textPrimary : theme.pinMetal, width: 2.2, in: ctx)
        }
        let path = CGPath(roundedRect: body, cornerWidth: isSchematic ? 2 : 6, cornerHeight: isSchematic ? 2 : 6, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(isSchematic ? theme.componentBodyFill : color(0.11, 0.12, 0.14))
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(isLive ? theme.electricCyan : (isSchematic ? theme.textPrimary : color(0.36, 0.40, 0.46)))
        ctx.setLineWidth(1.3)
        ctx.strokePath()
        label(title, at: CGPoint(x: body.midX, y: body.midY), size: 9, color: ink, in: ctx)
    }

    private static func drawPinNames(_ descriptor: ComponentDescriptor, rect: CGRect, color: CGColor, in ctx: CGContext) {
        for pin in descriptor.pins {
            let x = pin.offset.x == 0 ? rect.minX + 24 : rect.maxX - 24
            label(pin.label, at: CGPoint(x: x, y: CGFloat(pin.offset.y) * pitch), size: 6.5, color: color, in: ctx)
        }
    }
}
