import Foundation
import Testing
import CircuitCore

@Suite struct LabelMarkupTests {
    private typealias Run = LabelMarkup.Run

    @Test func bracedScriptsAlwaysApply() {
        #expect(LabelMarkup.runs("V_{CC}") == [Run("V"), Run("CC", .subscripted)])
        #expect(LabelMarkup.runs("x^{2} + 1") == [Run("x"), Run("2", .superscript), Run(" + 1")])
    }

    @Test func shortFormsNeedASafeBase() {
        #expect(LabelMarkup.runs("V_1") == [Run("V"), Run("1", .subscripted)])
        #expect(LabelMarkup.runs("Out V_12 max") == [Run("Out V"), Run("12", .subscripted), Run(" max")])
        #expect(LabelMarkup.runs("10^-3 F") == [Run("10"), Run("-3", .superscript), Run(" F")])
    }

    @Test(arguments: ["R_Q0", "my_file", "net_1_a", "I_1_a", "V_CC", "R1_2", "a__b", "_1", "x^", "V_{}", "V_{CC", "plain", ""])
    func namesAreLeftAlone(_ name: String) {
        #expect(LabelMarkup.runs(name) == [Run(name)])
    }

    @Test func escapesAreLiteral() {
        #expect(LabelMarkup.plainText("V\\_1") == "V_1")
        #expect(LabelMarkup.plainText("V_{out}") == "Vout")
    }
}

@Suite struct RailSubscriptTests {
    @Test func chipRailPinsReadAsSubscripts() {
        #expect(LabelMarkup.withRailSubscripts("VCC") == "V_{CC}")
        #expect(LabelMarkup.withRailSubscripts("VOUT") == "V_{OUT}")
        #expect(LabelMarkup.withRailSubscripts("GND") == "GND")
        #expect(LabelMarkup.withRailSubscripts("VCC 5V") == "VCC 5V")
    }
}

@Suite struct VoltageColorScaleTests {
    private func luminance(_ c: VoltageColorScale.RGB) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    @Test(arguments: [true, false])
    func groundIsNeutralAndSignsDiffer(dark: Bool) {
        let ground = VoltageColorScale.color(for: 0, onDarkBackground: dark)
        #expect(abs(ground.red - ground.blue) < 0.01 && abs(ground.red - ground.green) < 0.01)
        let positive = VoltageColorScale.color(for: 5, onDarkBackground: dark)
        let negative = VoltageColorScale.color(for: -5, onDarkBackground: dark)
        #expect(positive.red > positive.blue)
        #expect(negative.blue > negative.red)
    }

    @Test func logicLevelsAreTellableApartInTheDark() {
        let low = VoltageColorScale.color(for: 2, onDarkBackground: true)
        let high = VoltageColorScale.color(for: 5, onDarkBackground: true)
        #expect(luminance(high) > luminance(low) * 1.6)
    }

    @Test(arguments: [(true, 1.0), (true, -1.0), (false, 1.0), (false, -1.0)])
    func lightnessIsMonotonicInMagnitude(dark: Bool, sign: Double) {
        let values = stride(from: 0.5, through: 12.0, by: 0.5).map {
            luminance(VoltageColorScale.color(for: sign * $0, onDarkBackground: dark))
        }
        for (a, b) in zip(values, values.dropFirst()) {
            #expect(dark ? b > a : b < a)
        }
    }
}
