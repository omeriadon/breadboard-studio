#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// CoreGraphics artwork for the expansion pack, drawn in the component's local, flipped coordinates.
enum ExpansionRenderer {
    private static let pitch = ComponentRenderer.pitch

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    private static func roundedRect(_ rect: CGRect, radius: CGFloat, fill: CGColor, stroke: CGColor? = nil, in ctx: CGContext) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(fill)
        ctx.fillPath()
        if let stroke {
            ctx.addPath(path)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.3)
            ctx.strokePath()
        }
    }

    private static func line(from a: CGPoint, to b: CGPoint, color: CGColor, width: CGFloat, in ctx: CGContext) {
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()
    }

    // MARK: - Boards

    static func drawArduinoUno(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        rect: CGRect,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        animationPhase: Double,
        isSimulating: Bool = false,
        renderStyle: ComponentRenderStyle = .physical
    ) {
        if renderStyle == .schematic {
            roundedRect(rect.insetBy(dx: 6, dy: 0), radius: 2, fill: theme.componentBodyFill, stroke: theme.componentBodyStroke, in: ctx)
            ComponentRenderer.drawText("ARDUINO", at: CGPoint(x: rect.midX, y: rect.midY - 8), font: ComponentRenderer.cachedMonospacedFont(size: 9.5, weight: .bold), color: theme.textPrimary, in: ctx)
            ComponentRenderer.drawText("UNO R3", at: CGPoint(x: rect.midX, y: rect.midY + 6), font: ComponentRenderer.cachedMonospacedFont(size: 7.5, weight: .medium), color: theme.textSecondary, in: ctx)
            drawBoardPins(c, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: renderStyle)
            return
        }

        roundedRect(rect.insetBy(dx: 4, dy: 0), radius: 8, fill: color(0.0, 0.45, 0.52), stroke: color(0.2, 0.66, 0.72), in: ctx)

        // USB-B socket and barrel jack along the top edge
        roundedRect(CGRect(x: rect.midX - 36, y: -5, width: 30, height: 22), radius: 2, fill: color(0.78, 0.81, 0.86), in: ctx)
        roundedRect(CGRect(x: rect.midX + 10, y: -3, width: 24, height: 20), radius: 3, fill: color(0.10, 0.11, 0.13), in: ctx)

        let chip = CGRect(x: rect.midX - 13, y: rect.midY - 6, width: 26, height: 96)
        roundedRect(chip, radius: 2, fill: color(0.12, 0.13, 0.15), in: ctx)
        ComponentRenderer.drawText("328P", at: CGPoint(x: chip.midX, y: chip.midY), font: ComponentRenderer.cachedMonospacedFont(size: 6.5, weight: .bold), color: color(0.82, 0.86, 0.92), in: ctx)

        drawBoardTitle("ARDUINO", "UNO R3", rect: rect, in: ctx)
        drawBoardPins(c, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: renderStyle)
    }

    static func drawESP32DevKit(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        rect: CGRect,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        animationPhase: Double,
        isSimulating: Bool = false,
        renderStyle: ComponentRenderStyle = .physical
    ) {
        if renderStyle == .schematic {
            roundedRect(rect.insetBy(dx: 6, dy: 0), radius: 2, fill: theme.componentBodyFill, stroke: theme.componentBodyStroke, in: ctx)
            ComponentRenderer.drawText("ESP32", at: CGPoint(x: rect.midX, y: rect.midY - 8), font: ComponentRenderer.cachedMonospacedFont(size: 9.5, weight: .bold), color: theme.textPrimary, in: ctx)
            ComponentRenderer.drawText("DEVKIT", at: CGPoint(x: rect.midX, y: rect.midY + 6), font: ComponentRenderer.cachedMonospacedFont(size: 7.5, weight: .medium), color: theme.textSecondary, in: ctx)
            drawBoardPins(c, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: renderStyle)
            return
        }

        roundedRect(rect.insetBy(dx: 4, dy: 0), radius: 6, fill: color(0.11, 0.12, 0.14), stroke: color(0.34, 0.38, 0.44), in: ctx)

        // Metal-shielded WROOM module with its antenna above
        roundedRect(CGRect(x: rect.midX - 30, y: 6, width: 60, height: 20), radius: 2, fill: color(0.18, 0.22, 0.20), in: ctx)
        let shield = CGRect(x: rect.midX - 30, y: 28, width: 60, height: 72)
        roundedRect(shield, radius: 3, fill: color(0.74, 0.77, 0.82), stroke: color(0.45, 0.48, 0.54), in: ctx)
        ComponentRenderer.drawText("ESP32", at: CGPoint(x: shield.midX, y: shield.midY), font: ComponentRenderer.cachedSystemFont(size: 9, weight: .heavy), color: color(0.20, 0.22, 0.26), in: ctx)

        // Micro-USB at the bottom edge
        roundedRect(CGRect(x: rect.midX - 13, y: rect.maxY - 12, width: 26, height: 16), radius: 2, fill: color(0.78, 0.81, 0.86), in: ctx)

        drawBoardTitle("DEVKIT", "3V3 LOGIC", rect: rect, in: ctx)
        drawBoardPins(c, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: renderStyle)
    }

    private static func drawBoardTitle(_ title: String, _ subtitle: String, rect: CGRect, in ctx: CGContext) {
        let y = rect.maxY - 36
        ComponentRenderer.drawText(title, at: CGPoint(x: rect.midX, y: y), font: ComponentRenderer.cachedSystemFont(size: 9, weight: .heavy), color: color(0.95, 0.98, 1.0, 0.95), in: ctx)
        ComponentRenderer.drawText(subtitle, at: CGPoint(x: rect.midX, y: y + 11), font: ComponentRenderer.cachedSystemFont(size: 6.5, weight: .semibold), color: color(0.85, 0.92, 0.96, 0.8), in: ctx)
    }

    /// Silkscreen labels and a live dot beside every GPIO pin.
    private static func drawBoardPins(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        rect: CGRect,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        animationPhase: Double,
        isSimulating: Bool,
        renderStyle: ComponentRenderStyle
    ) {
        let font = ComponentRenderer.cachedMonospacedFont(size: 6.2, weight: .bold)
        let powered = c.boolProperty("powered", default: true)
        let textCol = renderStyle == .schematic ? theme.textPrimary : color(0.92, 0.97, 1.0, 0.92)
        for pin in descriptor.pins {
            let y = CGFloat(pin.offset.y) * pitch
            let isLeft = pin.offset.x == 0
            ComponentRenderer.drawText(pin.label, at: CGPoint(x: isLeft ? rect.minX + 22 : rect.maxX - 22, y: y), font: font, color: textCol, in: ctx)

            guard pin.role == .gpio else {
                continue
            }
            let dim = renderStyle == .schematic ? theme.componentBodyStroke.copy(alpha: 0.45) ?? theme.componentBodyStroke : color(0.20, 0.28, 0.30)
            if isSimulating {
                let fallback = descriptor.defaultPropertyMap["mode_\(pin.id)"]?.stringValue ?? "LOW"
                let mode = c.stringProperty("mode_\(pin.id)", default: fallback)
                let voltage = telemetry?.pinVoltages[pin.id] ?? 0
                let isLit = mode == "BLINK" ? (sin(animationPhase * 4.5) > 0 || voltage > 1.5) : (mode == "HIGH" || voltage > 1.5)
                ctx.setFillColor(powered && isLit ? theme.electricCyan : dim)
            } else {
                ctx.setFillColor(dim)
            }
            ctx.fillEllipse(in: CGRect(x: isLeft ? rect.minX + 8 : rect.maxX - 12, y: y - 2, width: 4, height: 4))
        }
    }

    // MARK: - Sensors

    private static func drawSensorLeads(rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        line(from: CGPoint(x: 0, y: pitch), to: CGPoint(x: rect.width, y: pitch), color: theme.pinMetal, width: 2.4, in: ctx)
    }

    static func drawPhotoresistor(
        _ c: ComponentInstance,
        rect: CGRect,
        in ctx: CGContext,
        theme: CanvasTheme,
        renderStyle: ComponentRenderStyle = .physical
    ) {
        if renderStyle == .schematic {
            let cy = pitch
            let bx: CGFloat = 18
            let bw = rect.width - bx * 2
            line(from: CGPoint(x: 0, y: cy), to: CGPoint(x: bx, y: cy), color: theme.textPrimary, width: 2.0, in: ctx)
            line(from: CGPoint(x: bx + bw, y: cy), to: CGPoint(x: rect.width, y: cy), color: theme.textPrimary, width: 2.0, in: ctx)
            // Zigzag resistor inside circle with incoming light arrows
            ctx.setStrokeColor(theme.textPrimary)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: CGRect(x: rect.midX - 18, y: cy - 18, width: 36, height: 36))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: bx, y: cy))
            let segs = 6
            let segW = bw / CGFloat(segs)
            for i in 0..<segs {
                let x = bx + segW * (CGFloat(i) + 0.5)
                let y = i.isMultiple(of: 2) ? cy - 6 : cy + 6
                ctx.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.addLine(to: CGPoint(x: bx + bw, y: cy))
            ctx.strokePath()
            line(from: CGPoint(x: rect.midX - 24, y: cy - 26), to: CGPoint(x: rect.midX - 10, y: cy - 14), color: theme.textPrimary, width: 1.5, in: ctx)
            line(from: CGPoint(x: rect.midX - 14, y: cy - 30), to: CGPoint(x: rect.midX, y: cy - 18), color: theme.textPrimary, width: 1.5, in: ctx)
            return
        }

        drawSensorLeads(rect: rect, in: ctx, theme: theme)
        let level = min(max(c.doubleProperty("lightLevel", default: 0.5), 0), 1)

        // The disc brightens with the light level.
        let disc = CGRect(x: rect.midX - 20, y: pitch - 20, width: 40, height: 40)
        ctx.setFillColor(color(0.55 + 0.42 * level, 0.30 + 0.55 * level, 0.18 + 0.10 * level))
        ctx.fillEllipse(in: disc)
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: disc)

        // Serpentine photoconductive track
        ctx.setStrokeColor(color(0.42, 0.10, 0.08))
        ctx.setLineWidth(2)
        ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: disc.minX + 8, y: pitch))
        for step in 0..<6 {
            let x = disc.minX + 11 + CGFloat(step) * 4
            ctx.addLine(to: CGPoint(x: x, y: step.isMultiple(of: 2) ? pitch - 11 : pitch + 11))
        }
        ctx.addLine(to: CGPoint(x: disc.maxX - 8, y: pitch))
        ctx.strokePath()
    }

    static func drawThermistor(
        _ c: ComponentInstance,
        rect: CGRect,
        in ctx: CGContext,
        theme: CanvasTheme,
        renderStyle: ComponentRenderStyle = .physical
    ) {
        if renderStyle == .schematic {
            let cy = pitch
            let bx = rect.midX - 18
            let bw: CGFloat = 36
            line(from: CGPoint(x: 0, y: cy), to: CGPoint(x: bx, y: cy), color: theme.textPrimary, width: 2.0, in: ctx)
            line(from: CGPoint(x: bx + bw, y: cy), to: CGPoint(x: rect.width, y: cy), color: theme.textPrimary, width: 2.0, in: ctx)
            roundedRect(CGRect(x: bx, y: cy - 9, width: bw, height: 18), radius: 1, fill: theme.componentBodyFill, stroke: theme.textPrimary, in: ctx)
            line(from: CGPoint(x: bx + 2, y: cy + 14), to: CGPoint(x: bx + bw - 2, y: cy - 14), color: theme.textPrimary, width: 1.6, in: ctx)
            line(from: CGPoint(x: bx - 4, y: cy + 14), to: CGPoint(x: bx + 2, y: cy + 14), color: theme.textPrimary, width: 1.6, in: ctx)
            return
        }

        drawSensorLeads(rect: rect, in: ctx, theme: theme)
        let temperature = c.doubleProperty("temperature", default: 25)
        // Blue when cold, red when hot.
        let heat = min(max((temperature + 40) / 165, 0), 1)

        let bead = CGRect(x: rect.midX - 18, y: pitch - 14, width: 36, height: 28)
        ctx.setFillColor(color(0.20 + 0.68 * heat, 0.24, 0.85 - 0.68 * heat))
        ctx.fillEllipse(in: bead)
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: bead)
        ComponentRenderer.drawText("NTC", at: CGPoint(x: bead.midX, y: bead.midY), font: ComponentRenderer.cachedSystemFont(size: 7.5, weight: .heavy), color: color(1, 1, 1), in: ctx)
    }

    // MARK: - Actuators

    static func drawRelay(
        rect: CGRect,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSimulating: Bool = false,
        renderStyle: ComponentRenderStyle = .physical
    ) {
        let energized = isSimulating && (telemetry?.isActive ?? false)
        if renderStyle == .schematic {
            let body = rect.insetBy(dx: 10, dy: 8)
            roundedRect(body, radius: 2, fill: theme.componentBodyFill, stroke: theme.textPrimary, in: ctx)
            for y in [pitch, pitch * 3] {
                line(from: CGPoint(x: 0, y: y), to: CGPoint(x: body.minX, y: y), color: theme.textPrimary, width: 1.8, in: ctx)
            }
            for y in [pitch, pitch * 2, pitch * 3] {
                line(from: CGPoint(x: body.maxX, y: y), to: CGPoint(x: rect.width, y: y), color: theme.textPrimary, width: 1.8, in: ctx)
            }
            let coil = CGRect(x: body.minX + 10, y: pitch * 1.4, width: 18, height: pitch * 1.2)
            roundedRect(coil, radius: 1, fill: energized ? theme.accentBlue.copy(alpha: 0.28) ?? theme.componentBodyFill : theme.componentBodyFill, stroke: energized ? theme.accentBlue : theme.textPrimary, in: ctx)
            let pivot = CGPoint(x: body.maxX - 10, y: pitch * 2)
            let contact = CGPoint(x: body.maxX - 28, y: energized ? pitch * 1.25 : pitch * 2.75)
            line(from: pivot, to: contact, color: energized ? theme.accentBlue : theme.textPrimary, width: 2.0, in: ctx)
            return
        }

        for y in [pitch, pitch * 3] {
            line(from: CGPoint(x: 0, y: y), to: CGPoint(x: 14, y: y), color: theme.pinMetal, width: 2.4, in: ctx)
        }
        for y in [pitch, pitch * 2, pitch * 3] {
            line(from: CGPoint(x: rect.width - 14, y: y), to: CGPoint(x: rect.width, y: y), color: theme.pinMetal, width: 2.4, in: ctx)
        }
        let body = rect.insetBy(dx: 10, dy: 10)
        roundedRect(body, radius: 6, fill: color(0.10, 0.30, 0.66), stroke: color(0.30, 0.52, 0.88), in: ctx)

        let coil = CGRect(x: body.minX + 8, y: pitch * 1.4, width: 20, height: pitch * 1.2)
        roundedRect(coil, radius: 3, fill: energized ? theme.electricCyan : color(0.06, 0.16, 0.36), stroke: color(1, 1, 1, 0.8), in: ctx)

        // The armature swings from NC to NO when energized.
        let pivot = CGPoint(x: body.maxX - 10, y: pitch * 2)
        let contact = CGPoint(x: body.maxX - 30, y: energized ? pitch * 1.25 : pitch * 2.75)
        line(from: pivot, to: contact, color: color(1, 1, 1), width: 2.4, in: ctx)
        ctx.setFillColor(color(1.0, 0.84, 0.30))
        ctx.fillEllipse(in: CGRect(x: pivot.x - 3, y: pivot.y - 3, width: 6, height: 6))
    }

    static func drawServo(
        _ c: ComponentInstance,
        rect: CGRect,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSimulating: Bool = false,
        renderStyle: ComponentRenderStyle = .physical
    ) {
        let angle = isSimulating ? (telemetry?.servoAngle ?? 0) : 0
        if renderStyle == .schematic {
            let body = CGRect(x: 18, y: 8, width: rect.width - 22, height: rect.height - 16)
            for y in [pitch, pitch * 2, pitch * 3] {
                line(from: CGPoint(x: 0, y: y), to: CGPoint(x: body.minX, y: y), color: theme.textPrimary, width: 1.8, in: ctx)
            }
            roundedRect(body, radius: 2, fill: theme.componentBodyFill, stroke: theme.textPrimary, in: ctx)
            let hub = CGPoint(x: body.midX, y: body.midY - 6)
            let travel = c.doubleProperty("maxAngle", default: 180)
            let radians = CGFloat((angle - travel / 2 - 90) * .pi / 180)
            let tip = CGPoint(x: hub.x + 20 * cos(radians), y: hub.y + 20 * sin(radians))
            ctx.setStrokeColor(theme.textPrimary)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: CGRect(x: hub.x - 10, y: hub.y - 10, width: 20, height: 20))
            line(from: hub, to: tip, color: theme.accentBlue, width: 2.5, in: ctx)
            let text = isSimulating ? "\(Int(angle.rounded()))°" : "SERVO"
            ComponentRenderer.drawText(text, at: CGPoint(x: body.midX, y: body.maxY - 11), font: ComponentRenderer.cachedMonospacedDigitFont(size: 8.5, weight: .bold), color: theme.textPrimary, in: ctx)
            return
        }

        let wires: [(CGFloat, CGColor)] = [
            (pitch, color(0.95, 0.66, 0.12)),
            (pitch * 2, color(0.86, 0.20, 0.18)),
            (pitch * 3, color(0.36, 0.22, 0.14))
        ]
        for (y, wireColor) in wires {
            line(from: CGPoint(x: 0, y: y), to: CGPoint(x: 22, y: y), color: wireColor, width: 3, in: ctx)
        }
        let body = CGRect(x: 20, y: 8, width: rect.width - 24, height: rect.height - 16)
        roundedRect(body, radius: 5, fill: color(0.12, 0.22, 0.50), stroke: color(0.30, 0.44, 0.80), in: ctx)

        let hub = CGPoint(x: body.midX, y: body.midY - 6)
        let travel = c.doubleProperty("maxAngle", default: 180)
        // Mid-travel points straight up.
        let radians = CGFloat((angle - travel / 2 - 90) * .pi / 180)
        let tip = CGPoint(x: hub.x + 26 * cos(radians), y: hub.y + 26 * sin(radians))
        line(from: hub, to: tip, color: color(0.94, 0.95, 0.97), width: 7, in: ctx)
        ctx.setFillColor(color(0.70, 0.73, 0.80))
        ctx.fillEllipse(in: CGRect(x: hub.x - 8, y: hub.y - 8, width: 16, height: 16))

        let label = isSimulating ? "\(Int(angle.rounded()))°" : "SERVO"
        ComponentRenderer.drawText(label, at: CGPoint(x: body.midX, y: body.maxY - 11), font: ComponentRenderer.cachedMonospacedDigitFont(size: 10, weight: .bold), color: color(1, 1, 1), in: ctx)
    }
}
