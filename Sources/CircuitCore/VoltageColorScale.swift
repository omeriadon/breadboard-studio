import Foundation

/// The voltage heat-map: a diverging blue / grey / orange scale that stays readable with any form
/// of colour blindness. Ground is neutral grey; magnitude changes lightness evenly in OKLab, getting
/// darker on light canvases and lighter on dark ones.
public enum VoltageColorScale {
    /// The magnitude at which the colors stop changing.
    public static let saturationVoltage = 12.0
    /// Anything closer to zero than this draws as ground.
    public static let groundThreshold = 0.05

    public struct RGB: Hashable, Sendable {
        public let red, green, blue: Double
    }

    /// OKLCh stops at 0, 50 and 100 % of the magnitude.
    private typealias Stop = (l: Double, c: Double, h: Double)

    public static func color(for voltage: Double, onDarkBackground dark: Bool) -> RGB {
        guard voltage.isFinite, abs(voltage) >= groundThreshold else {
            return rgb((dark ? 0.62 : 0.56, 0.0, 0))
        }
        // Small voltages start a clear step away from ground.
        let magnitude = min(1, abs(voltage) / saturationVoltage)
        let t = 0.12 + 0.88 * magnitude
        let stops: [Stop]
        switch (voltage > 0, dark) {
        case (true, false): stops = [(0.70, 0.13, 80), (0.59, 0.17, 48), (0.47, 0.18, 25)]
        case (true, true): stops = [(0.64, 0.14, 30), (0.76, 0.16, 58), (0.90, 0.15, 95)]
        case (false, false): stops = [(0.68, 0.10, 220), (0.55, 0.15, 255), (0.41, 0.18, 275)]
        case (false, true): stops = [(0.62, 0.14, 275), (0.74, 0.13, 245), (0.88, 0.11, 205)]
        }
        let lower = t < 0.5 ? 0 : 1
        let f = t < 0.5 ? t * 2 : (t - 0.5) * 2
        let a = stops[lower], b = stops[lower + 1]
        return rgb((a.l + (b.l - a.l) * f, a.c + (b.c - a.c) * f, a.h + (b.h - a.h) * f))
    }

    private static func rgb(_ stop: Stop) -> RGB {
        let angle = stop.h * .pi / 180
        let a = stop.c * cos(angle), b = stop.c * sin(angle)
        let l = pow(stop.l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(stop.l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(stop.l - 0.0894841775 * a - 1.2914855480 * b, 3)
        func encode(_ linear: Double) -> Double {
            let value = min(1, max(0, linear))
            return value <= 0.0031308 ? 12.92 * value : 1.055 * pow(value, 1 / 2.4) - 0.055
        }
        return RGB(
            red: encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
            green: encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
            blue: encode(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
        )
    }
}
