#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCore
import CircuitEngine

/// The scale bar explaining the voltage heat-map's colors.
public enum VoltageLegend {
    /// The voltages the bar spans: the circuit's extremes, always including ground.
    public static func range(for voltages: some Sequence<Double>) -> ClosedRange<Double> {
        var low = 0.0
        var high = 0.0
        for voltage in voltages where voltage.isFinite {
            low = min(low, voltage)
            high = max(high, voltage)
        }
        // A dead circuit still needs a bar with some width.
        return high - low < 0.1 ? low...(low + 1) : low...high
    }

    public static func text(_ voltage: Double) -> String {
        abs(voltage) < 0.05 ? "0V" : String(format: "%+.1fV", voltage)
    }

    public static let size = CGSize(width: 190, height: 42)

    /// Draws into `rect` of a flipped view, in view coordinates.
    @MainActor
    static func draw(range: ClosedRange<Double>, in rect: CGRect, theme: CanvasTheme, ctx: CGContext) {
        let background = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.saveGState()
        ctx.addPath(background)
        ctx.setFillColor(theme.isDark
            ? CGColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 0.88)
            : CGColor(red: 0.99, green: 0.99, blue: 1.0, alpha: 0.90))
        ctx.fillPath()

        let bar = CGRect(x: rect.minX + 12, y: rect.minY + 9, width: rect.width - 24, height: 9)
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.clip()
        // Sampled from the same scale the parts and wires use.
        let slices = 96
        let span = range.upperBound - range.lowerBound
        let sliceWidth = bar.width / CGFloat(slices)
        for slice in 0..<slices {
            let voltage = range.lowerBound + span * (Double(slice) + 0.5) / Double(slices)
            // A bar that starts or ends at ground takes its own color there, not a grey sliver.
            let tinted = range.lowerBound >= 0 ? max(voltage, VoltageColorScale.groundThreshold)
                : range.upperBound <= 0 ? min(voltage, -VoltageColorScale.groundThreshold) : voltage
            ctx.setFillColor(theme.voltageColor(for: tinted))
            ctx.fill(CGRect(x: bar.minX + CGFloat(slice) * sliceWidth, y: bar.minY, width: sliceWidth + 0.5, height: bar.height))
        }
        // The ground band is narrower than a slice, so it gets its own visible width.
        let ground = bar.minX + bar.width * CGFloat(-range.lowerBound / span)
        if range.lowerBound < 0, range.upperBound > 0 {
            ctx.setFillColor(theme.voltageColor(for: 0))
            ctx.fill(CGRect(x: min(max(ground - 3, bar.minX), bar.maxX - 6), y: bar.minY, width: 6, height: bar.height))
        }
        ctx.restoreGState()

        let font = ComponentRenderer.cachedMonospacedFont(size: 9.5, weight: .semibold)
        let y = bar.maxY + 12
        let low = text(range.lowerBound), high = text(range.upperBound)
        ComponentRenderer.drawText(low, at: CGPoint(x: bar.minX + 14, y: y), font: font, color: theme.textSecondary, in: ctx)
        ComponentRenderer.drawText(high, at: CGPoint(x: bar.maxX - 14, y: y), font: font, color: theme.textSecondary, in: ctx)
        // A ground tick, when it is not one of the ends and there is room to name it.
        let zero = bar.minX + bar.width * CGFloat(-range.lowerBound / span)
        ctx.saveGState()
        ctx.setFillColor(theme.textPrimary)
        ctx.fill(CGRect(x: min(max(zero, bar.minX), bar.maxX - 1), y: bar.maxY, width: 1, height: 3))
        ctx.restoreGState()
        if zero > bar.minX + 42, zero < bar.maxX - 42 {
            ComponentRenderer.drawText("0V", at: CGPoint(x: zero, y: y), font: font, color: theme.textPrimary, in: ctx)
        }
    }
}
