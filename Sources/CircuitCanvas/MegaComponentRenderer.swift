#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// CoreGraphics artwork for the mega pack, drawn in the component's local, flipped coordinates.
/// Live glow and animation only show while `isSimulating`.
enum MegaComponentRenderer {
    private static let pitch = ComponentRenderer.pitch

    private struct Frame {
        let component: ComponentInstance
        let descriptor: ComponentDescriptor
        let rect: CGRect
        let telemetry: ComponentTelemetry?
        let ctx: CGContext
        let theme: CanvasTheme
        let phase: Double
        let isSimulating: Bool

        var isLive: Bool {
            isSimulating && (telemetry?.isActive ?? false)
        }
    }

    static func draw(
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
        let frame = Frame(
            component: c,
            descriptor: descriptor,
            rect: rect,
            telemetry: telemetry,
            ctx: ctx,
            theme: theme,
            phase: isSimulating ? animationPhase : 0,
            isSimulating: isSimulating
        )
        ctx.saveGState()
        if renderStyle == .schematic {
            drawSchematic(frame)
        } else {
            drawPhysical(frame)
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
        let live = isSimulating ? telemetry : nil
        switch descriptor.symbolKind {
        case .lm7805, .ams1117:
            guard let live else {
                return nil
            }
            return String(format: "%.2f V • %.2f W", live.voltageDrop, live.power)
        case .lipoPack:
            let cells = c.stringProperty("cells", default: "1S")
            return "\(cells) • \(String(format: "%.1f", MegaPartMath.lipoVoltage(cells: cells))) V"
        case .solarCell:
            let sunlight = c.doubleProperty("sunlight", default: 0.8)
            return "\(Int((sunlight * 100).rounded()))% • \(String(format: "%.1f", MegaPartMath.solarVoltage(sunlight: sunlight))) V"
        case .barrelJack:
            return EngineeringFormatter.format(c.doubleProperty("voltage", default: 9), unit: "V")
        case .slidePotentiometer:
            let percent = Int((c.doubleProperty("wiper", default: 0.5) * 100).rounded())
            return "\(EngineeringFormatter.format(c.doubleProperty("resistance", default: 10_000), unit: "Ω")) (\(percent)%)"
        case .rotaryEncoder:
            return "Step \(c.intProperty("position", default: 0))"
        case .joystick:
            let x = Int((c.doubleProperty("xAxis", default: 0.5) * 100).rounded())
            let y = Int((c.doubleProperty("yAxis", default: 0.5) * 100).rounded())
            return "X \(x)% • Y \(y)%"
        case .ultrasonicSensor:
            let distance = c.doubleProperty("distanceCm", default: 50)
            return "\(Int(distance.rounded())) cm • \(Int(MegaPartMath.echoMicroseconds(distanceCm: distance).rounded())) µs"
        case .tmp36:
            let celsius = c.doubleProperty("temperatureC", default: 25)
            return "\(Int(celsius.rounded())) °C • \(String(format: "%.2f", MegaPartMath.tmp36Voltage(celsius: celsius))) V"
        case .stepperMotor:
            guard let live, live.isActive else {
                return nil
            }
            return "Coil \(Int(live.servoAngle.rounded()))°"
        case .speaker:
            return EngineeringFormatter.format(c.doubleProperty("resistance", default: 8), unit: "Ω")
        case .crystal:
            return "16 MHz"
        default:
            return nil
        }
    }

    // MARK: - Primitives

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    private static func box(_ rect: CGRect, radius: CGFloat, fill: CGColor, stroke: CGColor? = nil, in ctx: CGContext) {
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

    private static func circle(_ center: CGPoint, radius: CGFloat, fill: CGColor, stroke: CGColor? = nil, in ctx: CGContext) {
        let bounds = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.setFillColor(fill)
        ctx.fillEllipse(in: bounds)
        if let stroke {
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.3)
            ctx.strokeEllipse(in: bounds)
        }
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
    private static func leads(_ f: Frame, to body: CGRect, color: CGColor, width: CGFloat) {
        for pin in f.descriptor.pins {
            let start = CGPoint(x: CGFloat(pin.offset.x) * pitch, y: CGFloat(pin.offset.y) * pitch)
            let end = CGPoint(
                x: min(max(start.x, body.minX), body.maxX),
                y: min(max(start.y, body.minY), body.maxY)
            )
            line([start, end], color: color, width: width, in: f.ctx)
        }
    }

    /// Pin names printed inside the body beside each side pin.
    private static func innerPinNames(_ f: Frame, body: CGRect, color: CGColor) {
        for pin in f.descriptor.pins {
            let x = pin.offset.x == 0 ? body.minX + 14 : body.maxX - 14
            label(pin.label, at: CGPoint(x: x, y: CGFloat(pin.offset.y) * pitch), size: 6.5, color: color, in: f.ctx)
        }
    }

    private static func ledColor(_ name: String) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        switch name {
        case "Red": return (1.0, 0.24, 0.22)
        case "Blue": return (0.16, 0.56, 1.0)
        case "Yellow": return (1.0, 0.84, 0.16)
        case "White": return (0.95, 0.96, 1.0)
        default: return (0.20, 0.90, 0.36)
        }
    }

    private static func pixelColor(_ f: Frame, index: Int) -> CGColor {
        let pattern = f.component.stringProperty("pattern", default: "Rainbow")
        let brightness = CGFloat(min(max(f.component.doubleProperty("brightness", default: 0.5), 0), 1))
        var rgb = ledColor(pattern)
        if pattern == "Rainbow" {
            let hue = Double(index) / 8 + f.phase * 0.25
            func channel(_ offset: Double) -> CGFloat {
                CGFloat(0.5 + 0.5 * cos((hue + offset) * 2 * .pi))
            }
            rgb = (channel(0), channel(2.0 / 3.0), channel(1.0 / 3.0))
        } else if pattern == "Chase" {
            let head = Int(f.phase * 10) % 8
            let trail = (head - index + 8) % 8
            let fade = max(1 - CGFloat(trail) * 0.3, 0.08)
            rgb = (0.20 * fade, 0.90 * fade, 1.0 * fade)
        }
        let level = 0.25 + 0.75 * brightness
        return color(rgb.r * level, rgb.g * level, rgb.b * level)
    }

    private static func soundWaves(_ f: Frame, from origin: CGPoint, color: CGColor) {
        guard f.isLive else {
            return
        }
        for ring in 0..<3 {
            let progress = (f.phase * 1.6 + Double(ring) / 3).truncatingRemainder(dividingBy: 1)
            let radius = CGFloat(8 + progress * 18)
            f.ctx.setStrokeColor(color.copy(alpha: CGFloat(1 - progress)) ?? color)
            f.ctx.setLineWidth(1.6)
            f.ctx.addArc(center: origin, radius: radius, startAngle: -0.8, endAngle: 0.8, clockwise: false)
            f.ctx.strokePath()
        }
    }

    // MARK: - Physical Artwork

    private static func drawPhysical(_ f: Frame) {
        let ctx = f.ctx
        let rect = f.rect
        let theme = f.theme
        let white = color(0.95, 0.96, 0.98)
        let black = color(0.11, 0.12, 0.14)
        let metal = color(0.78, 0.81, 0.86)
        let board = color(0.08, 0.34, 0.62)
        let body = rect.insetBy(dx: 12, dy: 6)

        switch f.descriptor.symbolKind {
        case .lm7805, .ams1117:
            leads(f, to: body, color: theme.pinMetal, width: 2.4)
            box(CGRect(x: body.minX + 10, y: body.minY - 4, width: body.width - 20, height: 14), radius: 2, fill: metal, in: ctx)
            box(CGRect(x: body.minX, y: body.minY + 10, width: body.width, height: body.height - 10), radius: 3, fill: black, stroke: color(0.36, 0.40, 0.46), in: ctx)
            let title = f.descriptor.symbolKind == .lm7805 ? "LM7805" : "1117-3.3"
            label(title, at: CGPoint(x: body.midX, y: body.midY + 4), size: 9, color: white, in: ctx)

        case .lipoPack:
            leads(f, to: body, color: theme.pinMetal, width: 2.4)
            box(body, radius: 8, fill: color(0.72, 0.75, 0.80), stroke: color(0.45, 0.48, 0.54), in: ctx)
            box(body.insetBy(dx: 10, dy: 8), radius: 4, fill: color(0.10, 0.36, 0.78), in: ctx)
            label("LiPo \(f.component.stringProperty("cells", default: "1S"))", at: CGPoint(x: body.midX, y: body.midY), size: 9, color: white, in: ctx)

        case .solarCell:
            leads(f, to: body, color: theme.pinMetal, width: 2.4)
            let sunlight = CGFloat(min(max(f.component.doubleProperty("sunlight", default: 0.8), 0), 1))
            box(body, radius: 3, fill: color(0.05, 0.10 + 0.20 * sunlight, 0.22 + 0.45 * sunlight), stroke: metal, in: ctx)
            for column in 1..<4 {
                let x = body.minX + body.width * CGFloat(column) / 4
                line([CGPoint(x: x, y: body.minY), CGPoint(x: x, y: body.maxY)], color: color(0.75, 0.80, 0.88, 0.6), width: 1, in: ctx)
            }
            line([CGPoint(x: body.minX, y: body.midY), CGPoint(x: body.maxX, y: body.midY)], color: color(0.75, 0.80, 0.88, 0.6), width: 1, in: ctx)

        case .barrelJack:
            leads(f, to: body, color: theme.pinMetal, width: 2.4)
            box(body, radius: 4, fill: black, stroke: color(0.36, 0.40, 0.46), in: ctx)
            circle(CGPoint(x: body.midX, y: body.midY), radius: 18, fill: color(0.04, 0.05, 0.06), stroke: metal, in: ctx)
            circle(CGPoint(x: body.midX, y: body.midY), radius: 6, fill: metal, in: ctx)

        case .slidePotentiometer:
            leads(f, to: body, color: theme.pinMetal, width: 2.4)
            box(body, radius: 4, fill: metal, stroke: color(0.45, 0.48, 0.54), in: ctx)
            let slot = CGRect(x: body.minX + 10, y: body.midY - 3, width: body.width - 20, height: 6)
            box(slot, radius: 3, fill: black, in: ctx)
            let wiper = CGFloat(min(max(f.component.doubleProperty("wiper", default: 0.5), 0), 1))
            box(CGRect(x: slot.minX + slot.width * wiper - 6, y: body.midY - 14, width: 12, height: 28), radius: 3, fill: black, stroke: white, in: ctx)

        case .rotaryEncoder:
            leads(f, to: body.insetBy(dx: 18, dy: 0), color: theme.pinMetal, width: 2.4)
            box(body.insetBy(dx: 18, dy: 0), radius: 5, fill: board, stroke: color(0.30, 0.52, 0.88), in: ctx)
            innerPinNames(f, body: body.insetBy(dx: 18, dy: 0), color: white)
            let knob = CGPoint(x: body.midX + 16, y: body.midY)
            let pressed = f.component.boolProperty("pressed", default: false)
            circle(knob, radius: pressed ? 22 : 25, fill: metal, stroke: black, in: ctx)
            // 20 detents per turn.
            let angle = CGFloat(Double(f.component.intProperty("position", default: 0)) * .pi / 10 - .pi / 2)
            line([knob, CGPoint(x: knob.x + 18 * cos(angle), y: knob.y + 18 * sin(angle))], color: black, width: 4, in: ctx)

        case .joystick:
            let base = body.insetBy(dx: 14, dy: 0)
            leads(f, to: base, color: theme.pinMetal, width: 2.4)
            box(base, radius: 8, fill: black, stroke: color(0.36, 0.40, 0.46), in: ctx)
            innerPinNames(f, body: base, color: white)
            let center = CGPoint(x: base.midX + 16, y: base.midY)
            circle(center, radius: 32, fill: color(0.20, 0.22, 0.26), stroke: metal, in: ctx)
            let x = CGFloat(f.component.doubleProperty("xAxis", default: 0.5) - 0.5)
            let y = CGFloat(f.component.doubleProperty("yAxis", default: 0.5) - 0.5)
            let pressed = f.component.boolProperty("pressed", default: false)
            circle(CGPoint(x: center.x + x * 28, y: center.y + y * 28), radius: pressed ? 14 : 17, fill: color(0.06, 0.07, 0.08), stroke: white, in: ctx)

        case .pirSensor:
            leads(f, to: body.insetBy(dx: 8, dy: 0), color: theme.pinMetal, width: 2.4)
            box(body.insetBy(dx: 8, dy: 0), radius: 5, fill: color(0.06, 0.40, 0.24), stroke: color(0.20, 0.66, 0.42), in: ctx)
            innerPinNames(f, body: body.insetBy(dx: 8, dy: 0), color: white)
            let dome = CGPoint(x: body.midX + 14, y: body.midY)
            if f.isLive {
                circle(dome, radius: 34, fill: color(1.0, 0.35, 0.25, 0.30), in: ctx)
            }
            circle(dome, radius: 27, fill: color(0.93, 0.94, 0.92), stroke: color(0.60, 0.62, 0.60), in: ctx)
            for radius in [CGFloat(9), 18] {
                ctx.setStrokeColor(color(0.60, 0.62, 0.60))
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: CGRect(x: dome.x - radius, y: dome.y - radius, width: radius * 2, height: radius * 2))
            }

        case .ultrasonicSensor:
            leads(f, to: body.insetBy(dx: 6, dy: 0), color: theme.pinMetal, width: 2.4)
            box(body.insetBy(dx: 6, dy: 0), radius: 4, fill: board, stroke: color(0.30, 0.52, 0.88), in: ctx)
            innerPinNames(f, body: body.insetBy(dx: 6, dy: 0), color: white)
            for y in [body.minY + 28, body.maxY - 28] {
                let can = CGPoint(x: body.midX + 16, y: y)
                circle(can, radius: 22, fill: metal, stroke: color(0.45, 0.48, 0.54), in: ctx)
                circle(can, radius: 14, fill: black, in: ctx)
            }
            soundWaves(f, from: CGPoint(x: body.midX + 40, y: body.minY + 28), color: theme.electricCyan)

        case .tmp36:
            leads(f, to: body.insetBy(dx: 12, dy: 8), color: theme.pinMetal, width: 2.4)
            box(body.insetBy(dx: 12, dy: 2), radius: 12, fill: black, stroke: color(0.36, 0.40, 0.46), in: ctx)
            label("TMP36", at: CGPoint(x: body.midX, y: body.midY), size: 8, color: white, in: ctx)

        case .hallSensor:
            let small = body.insetBy(dx: 8, dy: 6)
            leads(f, to: small, color: theme.pinMetal, width: 2.4)
            box(small, radius: 4, fill: black, stroke: color(0.36, 0.40, 0.46), in: ctx)
            label("HALL", at: CGPoint(x: small.midX, y: small.midY + 10), size: 8, color: white, in: ctx)
            circle(CGPoint(x: small.midX, y: small.midY - 10), radius: 6, fill: f.isLive ? theme.electricCyan : color(0.24, 0.26, 0.30), in: ctx)
            if f.component.boolProperty("magnetPresent", default: false) {
                box(CGRect(x: small.maxX - 4, y: small.minY, width: 14, height: 20), radius: 2, fill: color(0.86, 0.20, 0.18), in: ctx)
                box(CGRect(x: small.maxX - 4, y: small.minY + 20, width: 14, height: 20), radius: 2, fill: metal, in: ctx)
            }

        case .ledBarGraph:
            leads(f, to: body, color: theme.pinMetal, width: 2.4)
            box(body, radius: 3, fill: black, stroke: color(0.36, 0.40, 0.46), in: ctx)
            let tint = ledColor(f.component.stringProperty("color", default: "Green"))
            for index in 1...10 {
                let level = f.isSimulating ? CGFloat(f.telemetry?.segmentBrightness["\(index)"] ?? 0) : 0
                let segment = CGRect(x: body.minX + 8, y: CGFloat(index) * pitch - 8, width: body.width - 16, height: 16)
                let lit = color(tint.r, tint.g, tint.b, 0.20 + 0.80 * min(level, 1))
                box(segment, radius: 2, fill: color(0.24, 0.25, 0.28), in: ctx)
                if level > 0.01 {
                    box(segment.insetBy(dx: -2, dy: -2), radius: 3, fill: color(tint.r, tint.g, tint.b, 0.25 * min(level, 1)), in: ctx)
                    box(segment, radius: 2, fill: lit, in: ctx)
                }
                label("\(index)", at: CGPoint(x: segment.midX, y: segment.midY), size: 7, color: white, in: ctx)
            }

        case .neoPixelStrip:
            leads(f, to: body, color: theme.pinMetal, width: 2.4)
            box(body, radius: 3, fill: black, stroke: color(0.36, 0.40, 0.46), in: ctx)
            let spacing = (body.width - 24) / 8
            for index in 0..<8 {
                let center = CGPoint(x: body.minX + 12 + spacing * (CGFloat(index) + 0.5), y: body.midY)
                box(CGRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18), radius: 2, fill: white, in: ctx)
                if f.isLive {
                    let tint = pixelColor(f, index: index)
                    circle(center, radius: 14, fill: tint.copy(alpha: 0.30) ?? tint, in: ctx)
                    circle(center, radius: 6.5, fill: tint, in: ctx)
                } else {
                    circle(center, radius: 6.5, fill: color(0.80, 0.78, 0.60), in: ctx)
                }
            }

        case .oledDisplay:
            let module = rect.insetBy(dx: 10, dy: 4)
            leads(f, to: module, color: theme.pinMetal, width: 2.4)
            box(module, radius: 6, fill: board, stroke: color(0.30, 0.52, 0.88), in: ctx)
            for pin in f.descriptor.pins {
                label(pin.label, at: CGPoint(x: module.minX + 13, y: CGFloat(pin.offset.y) * pitch), size: 6.5, color: white, in: ctx)
            }
            let screen = CGRect(x: module.minX + 28, y: module.minY + 12, width: module.width - 34, height: module.height - 24)
            drawScreen(f, screen: screen)

        case .stepperMotor:
            let motorBody = body.insetBy(dx: 18, dy: 0)
            leads(f, to: motorBody, color: theme.pinMetal, width: 2.4)
            let center = CGPoint(x: motorBody.midX + 10, y: motorBody.midY)
            box(motorBody, radius: 6, fill: board, stroke: color(0.30, 0.52, 0.88), in: ctx)
            innerPinNames(f, body: motorBody, color: white)
            circle(center, radius: 30, fill: metal, stroke: color(0.45, 0.48, 0.54), in: ctx)
            let degrees = f.isSimulating ? (f.telemetry?.servoAngle ?? 0) : 0
            let angle = CGFloat((degrees - 90) * .pi / 180)
            line([center, CGPoint(x: center.x + 22 * cos(angle), y: center.y + 22 * sin(angle))], color: f.isLive ? theme.accentBlue : black, width: 5, in: ctx)
            circle(center, radius: 8, fill: color(0.86, 0.70, 0.30), in: ctx)

        case .speaker:
            leads(f, to: body.insetBy(dx: 8, dy: 0), color: theme.pinMetal, width: 2.4)
            let center = CGPoint(x: body.midX - 4, y: body.midY)
            circle(center, radius: 34, fill: black, stroke: metal, in: ctx)
            circle(center, radius: 24, fill: color(0.24, 0.26, 0.30), in: ctx)
            circle(center, radius: 9, fill: metal, in: ctx)
            soundWaves(f, from: CGPoint(x: center.x + 26, y: center.y), color: theme.electricCyan)

        case .l293d:
            ComponentRenderer.drawDIPPackage(rect: rect, title: "L293D", subtitle: "H-BRIDGE", descriptor: f.descriptor, in: ctx, theme: theme)

        case .pc817:
            ComponentRenderer.drawDIPPackage(rect: rect, title: "817", subtitle: "OPTO", descriptor: f.descriptor, in: ctx, theme: theme)

        case .levelShifter:
            leads(f, to: body, color: theme.pinMetal, width: 2.4)
            box(body, radius: 4, fill: color(0.55, 0.10, 0.12), stroke: color(0.84, 0.34, 0.34), in: ctx)
            innerPinNames(f, body: body, color: white)
            label("3V3↔5V", at: CGPoint(x: body.midX, y: body.minY + 7), size: 7, color: white, in: ctx)

        case .crystal:
            leads(f, to: body, color: theme.pinMetal, width: 2.4)
            box(body, radius: body.height / 2, fill: metal, stroke: color(0.45, 0.48, 0.54), in: ctx)
            label("16.000", at: CGPoint(x: body.midX, y: body.midY), size: 9, color: black, in: ctx)

        default:
            break
        }
    }

    private static func drawScreen(_ f: Frame, screen: CGRect) {
        box(screen, radius: 2, fill: color(0.01, 0.02, 0.03), stroke: color(0.30, 0.34, 0.40), in: f.ctx)
        guard f.isLive else {
            return
        }
        // Characters that fit across the glass in the monospaced face.
        let columns = max(Int((screen.width - 8) / 4.6), 1)
        for index in 1...4 {
            let fallback = f.descriptor.defaultPropertyMap["line\(index)"]?.stringValue ?? ""
            let text = f.component.stringProperty("line\(index)", default: fallback)
            guard !text.isEmpty else {
                continue
            }
            let y = screen.minY + screen.height * (CGFloat(index) - 0.5) / 4
            label(String(text.prefix(columns)), at: CGPoint(x: screen.midX, y: y), size: 7.5, color: f.theme.lcdForeground, in: f.ctx)
        }
    }

    // MARK: - Schematic Symbols

    private static func drawSchematic(_ f: Frame) {
        let ctx = f.ctx
        let rect = f.rect
        let theme = f.theme
        let stroke = theme.textPrimary
        let live = f.isLive ? theme.electricCyan : stroke
        let body = rect.insetBy(dx: 14, dy: 8)

        func frameBox() {
            leads(f, to: body, color: stroke, width: 1.8)
            box(body, radius: 2, fill: theme.componentBodyFill, stroke: live, in: ctx)
        }

        func title(_ text: String, dy: CGFloat = 0, size: CGFloat = 8.5) {
            label(text, at: CGPoint(x: body.midX, y: body.midY + dy), size: size, color: live, in: ctx)
        }

        switch f.descriptor.symbolKind {
        case .lm7805:
            frameBox()
            title("7805")

        case .ams1117:
            frameBox()
            title("LDO 3V3")

        case .lipoPack:
            frameBox()
            drawCellSymbol(at: CGPoint(x: body.midX, y: body.midY), color: stroke, in: ctx)

        case .solarCell:
            frameBox()
            drawCellSymbol(at: CGPoint(x: body.midX, y: body.midY), color: stroke, in: ctx)
            for offset in [CGFloat(-14), -4] {
                let start = CGPoint(x: body.midX + offset - 8, y: body.minY + 2)
                line([start, CGPoint(x: start.x + 8, y: start.y + 8)], color: theme.warningAmber, in: ctx)
            }

        case .barrelJack:
            frameBox()
            title("DC IN")

        case .slidePotentiometer:
            leads(f, to: body, color: stroke, width: 1.8)
            box(CGRect(x: body.minX + 16, y: body.midY - 7, width: body.width - 32, height: 14), radius: 1, fill: theme.componentBodyFill, stroke: stroke, in: ctx)
            line([CGPoint(x: body.minX, y: body.midY), CGPoint(x: body.minX + 16, y: body.midY)], color: stroke, width: 1.8, in: ctx)
            line([CGPoint(x: body.maxX - 16, y: body.midY), CGPoint(x: body.maxX, y: body.midY)], color: stroke, width: 1.8, in: ctx)
            let wiper = CGFloat(min(max(f.component.doubleProperty("wiper", default: 0.5), 0), 1))
            let x = body.minX + 16 + (body.width - 32) * wiper
            line([CGPoint(x: x, y: body.midY + 18), CGPoint(x: x, y: body.midY + 8)], color: theme.accentBlue, width: 2, in: ctx)
            line([CGPoint(x: x - 4, y: body.midY + 13), CGPoint(x: x, y: body.midY + 8), CGPoint(x: x + 4, y: body.midY + 13)], color: theme.accentBlue, width: 2, in: ctx)

        case .rotaryEncoder:
            frameBox()
            title("ENC", dy: -8)
            title("\(f.component.intProperty("position", default: 0))", dy: 8)

        case .joystick:
            frameBox()
            let x = CGFloat(f.component.doubleProperty("xAxis", default: 0.5) - 0.5)
            let y = CGFloat(f.component.doubleProperty("yAxis", default: 0.5) - 0.5)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: CGRect(x: body.midX - 22, y: body.midY - 22, width: 44, height: 44))
            circle(CGPoint(x: body.midX + x * 34, y: body.midY + y * 34), radius: 5, fill: theme.accentBlue, in: ctx)

        case .pirSensor:
            frameBox()
            title("PIR")

        case .ultrasonicSensor:
            frameBox()
            title("HC-SR04")

        case .tmp36:
            frameBox()
            title("TMP36")

        case .hallSensor:
            frameBox()
            title("HALL")

        case .ledBarGraph:
            leads(f, to: body, color: stroke, width: 1.6)
            for index in 1...10 {
                let y = CGFloat(index) * pitch
                let level = f.isSimulating ? (f.telemetry?.segmentBrightness["\(index)"] ?? 0) : 0
                let tint = ledColor(f.component.stringProperty("color", default: "Green"))
                line([CGPoint(x: body.minX, y: y), CGPoint(x: body.maxX, y: y)], color: stroke, in: ctx)
                drawDiodeSymbol(
                    at: CGPoint(x: body.midX, y: y),
                    size: 7,
                    fill: level > 0.01 ? color(tint.r, tint.g, tint.b) : theme.componentBodyFill,
                    stroke: stroke,
                    in: ctx
                )
                label("\(index)", at: CGPoint(x: body.midX - 18, y: y - 6), size: 6, color: stroke, in: ctx)
            }

        case .neoPixelStrip:
            frameBox()
            let spacing = (body.width - 8) / 8
            for index in 0..<8 {
                let center = CGPoint(x: body.minX + 4 + spacing * (CGFloat(index) + 0.5), y: body.midY + 6)
                let fill = f.isLive ? pixelColor(f, index: index) : theme.componentBodyFill
                circle(center, radius: 7, fill: fill, stroke: stroke, in: ctx)
            }
            title("WS2812B", dy: -18)

        case .oledDisplay:
            frameBox()
            drawScreen(f, screen: body.insetBy(dx: 10, dy: 10))

        case .stepperMotor:
            leads(f, to: body, color: stroke, width: 1.8)
            let center = CGPoint(x: body.midX, y: body.midY)
            circle(center, radius: min(body.width, body.height) / 2, fill: theme.componentBodyFill, stroke: live, in: ctx)
            label("M", at: CGPoint(x: center.x, y: center.y - 16), size: 12, color: live, in: ctx)
            let degrees = f.isSimulating ? (f.telemetry?.servoAngle ?? 0) : 0
            let angle = CGFloat((degrees - 90) * .pi / 180)
            line([center, CGPoint(x: center.x + 24 * cos(angle), y: center.y + 24 * sin(angle))], color: theme.accentBlue, width: 2.5, in: ctx)

        case .speaker:
            leads(f, to: body, color: stroke, width: 1.8)
            let y = body.midY
            box(CGRect(x: body.midX - 18, y: y - 9, width: 10, height: 18), radius: 1, fill: theme.componentBodyFill, stroke: live, in: ctx)
            line([
                CGPoint(x: body.midX - 8, y: y - 9),
                CGPoint(x: body.midX + 8, y: y - 22),
                CGPoint(x: body.midX + 8, y: y + 22),
                CGPoint(x: body.midX - 8, y: y + 9)
            ], color: live, width: 1.8, in: ctx)
            soundWaves(f, from: CGPoint(x: body.midX + 10, y: y), color: theme.electricCyan)

        case .l293d:
            frameBox()
            innerPinNames(f, body: body, color: stroke)
            title("H", size: 11)

        case .pc817:
            frameBox()
            drawDiodeSymbol(at: CGPoint(x: body.midX - 14, y: body.midY), size: 7, fill: f.isLive ? theme.electricCyan : theme.componentBodyFill, stroke: stroke, in: ctx)
            // Phototransistor: base bar with collector and emitter legs.
            let bar = body.midX + 10
            line([CGPoint(x: bar, y: body.midY - 10), CGPoint(x: bar, y: body.midY + 10)], color: stroke, width: 2.4, in: ctx)
            line([CGPoint(x: bar, y: body.midY - 4), CGPoint(x: bar + 12, y: body.midY - 14)], color: stroke, in: ctx)
            line([CGPoint(x: bar, y: body.midY + 4), CGPoint(x: bar + 12, y: body.midY + 14)], color: stroke, in: ctx)
            line([CGPoint(x: body.midX - 4, y: body.midY), CGPoint(x: bar - 3, y: body.midY)], color: live, width: 1.2, in: ctx)

        case .levelShifter:
            frameBox()
            innerPinNames(f, body: body, color: stroke)
            title("↔", size: 11)

        case .crystal:
            leads(f, to: body, color: stroke, width: 1.8)
            let y = body.midY
            line([CGPoint(x: body.minX, y: y), CGPoint(x: body.midX - 10, y: y)], color: stroke, width: 1.8, in: ctx)
            line([CGPoint(x: body.midX + 10, y: y), CGPoint(x: body.maxX, y: y)], color: stroke, width: 1.8, in: ctx)
            for x in [body.midX - 10, body.midX + 10] {
                line([CGPoint(x: x, y: y - 11), CGPoint(x: x, y: y + 11)], color: stroke, width: 2, in: ctx)
            }
            box(CGRect(x: body.midX - 5, y: y - 13, width: 10, height: 26), radius: 1, fill: theme.componentBodyFill, stroke: stroke, in: ctx)

        default:
            break
        }
    }

    private static func drawCellSymbol(at center: CGPoint, color: CGColor, in ctx: CGContext) {
        line([CGPoint(x: center.x - 5, y: center.y - 13), CGPoint(x: center.x - 5, y: center.y + 13)], color: color, width: 1.8, in: ctx)
        line([CGPoint(x: center.x + 5, y: center.y - 7), CGPoint(x: center.x + 5, y: center.y + 7)], color: color, width: 3.2, in: ctx)
    }

    private static func drawDiodeSymbol(at center: CGPoint, size: CGFloat, fill: CGColor, stroke: CGColor, in ctx: CGContext) {
        ctx.beginPath()
        ctx.move(to: CGPoint(x: center.x - size, y: center.y - size))
        ctx.addLine(to: CGPoint(x: center.x + size, y: center.y))
        ctx.addLine(to: CGPoint(x: center.x - size, y: center.y + size))
        ctx.closePath()
        ctx.setFillColor(fill)
        ctx.fillPath()
        line([
            CGPoint(x: center.x - size, y: center.y - size),
            CGPoint(x: center.x + size, y: center.y),
            CGPoint(x: center.x - size, y: center.y + size),
            CGPoint(x: center.x - size, y: center.y - size)
        ], color: stroke, width: 1.3, in: ctx)
        line([CGPoint(x: center.x + size, y: center.y - size), CGPoint(x: center.x + size, y: center.y + size)], color: stroke, width: 1.6, in: ctx)
    }
}
