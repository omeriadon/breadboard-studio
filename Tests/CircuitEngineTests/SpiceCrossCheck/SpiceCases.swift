import Foundation
import CircuitCore
import Testing

/// One circuit and what to compare on it.
struct SpiceCase: Sendable, CustomTestStringConvertible {
    enum Analysis: Sendable {
        case operatingPoint
        /// Runs to `stop`, comparing after each of `frames` calls to `step`.
        case transient(stop: Double, frames: Int)
        /// A free-running circuit, whose phase depends on how it started: compares period and levels.
        case oscillator(stop: Double, frames: Int)
        case ac(start: Double, stop: Double, perDecade: Int)
    }

    var name: String
    var analysis: Analysis
    var probes: [String]
    var build: @Sendable (inout SpiceBench) -> Void

    var testDescription: String { name }

    func bench() -> SpiceBench {
        var bench = SpiceBench()
        build(&bench)
        return bench
    }

    static func op(_ name: String, _ probes: [String], _ build: @escaping @Sendable (inout SpiceBench) -> Void) -> SpiceCase {
        SpiceCase(name: name, analysis: .operatingPoint, probes: probes, build: build)
    }

    static func tran(_ name: String, _ stop: Double, _ probes: [String], frames: Int = 200, _ build: @escaping @Sendable (inout SpiceBench) -> Void) -> SpiceCase {
        SpiceCase(name: name, analysis: .transient(stop: stop, frames: frames), probes: probes, build: build)
    }

    static func oscillator(_ name: String, _ stop: Double, _ probes: [String], frames: Int = 1_000, _ build: @escaping @Sendable (inout SpiceBench) -> Void) -> SpiceCase {
        SpiceCase(name: name, analysis: .oscillator(stop: stop, frames: frames), probes: probes, build: build)
    }

    static func ac(_ name: String, _ start: Double, _ stop: Double, _ probes: [String], _ build: @escaping @Sendable (inout SpiceBench) -> Void) -> SpiceCase {
        SpiceCase(name: name, analysis: .ac(start: start, stop: stop, perDecade: 10), probes: probes, build: build)
    }
}

extension SpiceCase {
    static let all: [SpiceCase] = operatingPoints + diodes + transistors + opAmps + hard + transients + switching + smallSignal + further

    static let operatingPoints: [SpiceCase] = [
        .op("divider", ["in", "out"]) {
            $0.source("in", "0", 10)
            $0.resistor("in", "out", 1_000)
            $0.resistor("out", "0", 3_000)
        },
        .op("unbalanced bridge", ["a", "b"]) {
            $0.source("in", "0", 12)
            $0.resistor("in", "a", 1_000)
            $0.resistor("in", "b", 2_200)
            $0.resistor("a", "0", 3_300)
            $0.resistor("b", "0", 4_700)
            $0.resistor("a", "b", 560)
        },
        .op("two sources", ["mid"]) {
            $0.source("l", "0", 9, ohms: 1.5)
            $0.source("r", "0", 5)
            $0.resistor("l", "mid", 220)
            $0.resistor("r", "mid", 330)
            $0.resistor("mid", "0", 470)
        },
        .op("extreme resistor ratio", ["mid"]) {
            $0.source("in", "0", 30, ohms: 0.001)
            $0.resistor("in", "mid", 0.001)
            $0.resistor("mid", "0", 1e9)
        },
        .op("gigaohm divider", ["mid"]) {
            $0.source("in", "0", 10)
            $0.resistor("in", "mid", 1e9)
            $0.resistor("mid", "0", 1e9)
        },
        .op("microvolt divider", ["mid"]) {
            $0.source("in", "0", 1e-6)
            $0.resistor("in", "mid", 1_000)
            $0.resistor("mid", "0", 1_000)
        },
        .op("long ladder", ["n1", "n10", "n20"]) {
            $0.source("n0", "0", 30)
            for i in 1...20 {
                $0.resistor("n\(i - 1)", "n\(i)", 100)
                $0.resistor("n\(i)", "0", 10_000)
            }
        }
    ]

    static let diodes: [SpiceCase] = {
        var cases: [SpiceCase] = []
        for volts in [1.5, 2.0, 3.0, 5.0, 12.0, 30.0] {
            cases.append(.op("red LED and 330 ohm at \(volts) V", ["a"]) {
                $0.source("in", "0", volts)
                $0.resistor("in", "a", 330)
                $0.diode("led_red", "a", "0")
            })
        }
        for (type, ohms) in [("led_blue", 150.0), ("led_green", 220.0), ("led_white", 100.0), ("diode", 1_000.0), ("diode", 10.0)] {
            cases.append(.op("\(type) and \(Int(ohms)) ohm", ["a"]) {
                $0.source("in", "0", 5)
                $0.resistor("in", "a", ohms)
                $0.diode(type, "a", "0")
            })
        }
        for load in [100.0, 470.0, 1_000.0, 100_000.0] {
            cases.append(.op("zener regulator with \(Int(load)) ohm load", ["out"]) {
                $0.source("in", "0", 12)
                $0.resistor("in", "out", 220)
                $0.diode("zener_diode", "0", "out")
                $0.resistor("out", "0", load)
            })
        }
        cases.append(.op("reverse biased diode", ["a"]) {
            $0.source("in", "0", 12)
            $0.resistor("in", "a", 1e6)
            $0.diode("diode", "0", "a")
        })
        cases.append(.op("bridge rectifier at DC", ["p", "n"]) {
            $0.source("in", "0", 9)
            $0.diode("diode", "in", "p")
            $0.diode("diode", "0", "p")
            $0.diode("diode", "n", "in")
            $0.diode("diode", "n", "0")
            $0.resistor("p", "n", 470)
        })
        return cases
    }()

    static let transistors: [SpiceCase] = {
        var cases: [SpiceCase] = []
        for base in [100.0, 1_000.0, 10_000.0, 100_000.0, 470_000.0, 1e6] {
            cases.append(.op("NPN switch, \(Int(base)) ohm base", ["b", "c"]) {
                $0.source("vcc", "0", 12)
                $0.source("in", "0", 5)
                $0.resistor("in", "b", base)
                $0.resistor("vcc", "c", 1_000)
                $0.bjt(c: "c", b: "b", e: "0")
            })
        }
        cases.append(.op("NPN cut off", ["c"]) {
            $0.source("vcc", "0", 9)
            $0.resistor("b", "0", 10_000)
            $0.resistor("vcc", "c", 1_000)
            $0.bjt(c: "c", b: "b", e: "0")
        })
        cases.append(.op("common emitter bias", ["b", "c", "e"]) {
            $0.source("vcc", "0", 12)
            $0.resistor("vcc", "b", 47_000)
            $0.resistor("b", "0", 10_000)
            $0.resistor("vcc", "c", 4_700)
            $0.resistor("e", "0", 1_000)
            $0.bjt(c: "c", b: "b", e: "e", beta: 200)
        })
        cases.append(.op("emitter follower", ["b", "e"]) {
            $0.source("vcc", "0", 9)
            $0.resistor("vcc", "b", 10_000)
            $0.resistor("b", "0", 10_000)
            $0.resistor("e", "0", 220)
            $0.bjt(c: "vcc", b: "b", e: "e")
        })
        cases.append(.op("PNP high side", ["b", "c"]) {
            $0.source("vcc", "0", 9)
            $0.resistor("b", "0", 10_000)
            $0.resistor("c", "0", 470)
            $0.bjt(pnp: true, c: "c", b: "b", e: "vcc")
        })
        cases.append(.op("Darlington", ["b", "m", "c"]) {
            $0.source("vcc", "0", 12)
            $0.source("in", "0", 3)
            $0.resistor("in", "b", 100_000)
            $0.resistor("vcc", "c", 100)
            $0.bjt(c: "c", b: "b", e: "m")
            $0.bjt(c: "c", b: "m", e: "0")
        })
        cases.append(.op("NPN reverse active", ["c", "e"]) {
            $0.source("vcc", "0", 5)
            $0.resistor("vcc", "b", 10_000)
            $0.resistor("vcc", "e", 1_000)
            $0.bjt(c: "0", b: "b", e: "e")
        })
        cases.append(.op("current mirror", ["ref", "out"]) {
            $0.source("vcc", "0", 12)
            $0.resistor("vcc", "ref", 10_000)
            $0.resistor("vcc", "out", 4_700)
            $0.bjt(c: "ref", b: "ref", e: "0")
            $0.bjt(c: "out", b: "ref", e: "0")
        })
        for gate in [0.0, 1.9, 2.1, 2.5, 3.0, 4.0, 10.0] {
            cases.append(.op("N-MOSFET at \(gate) V gate", ["d"]) {
                $0.source("vdd", "0", 10)
                $0.source("g", "0", gate)
                $0.resistor("vdd", "d", 100)
                $0.mosfet(d: "d", g: "g", s: "0", kp: 0.1)
            })
        }
        cases.append(.op("P-MOSFET high side", ["d"]) {
            $0.source("vdd", "0", 10)
            $0.resistor("g", "0", 10_000)
            $0.resistor("d", "0", 100)
            $0.mosfet(pChannel: true, d: "d", g: "g", s: "vdd", kp: 0.5)
        })
        cases.append(.op("MOSFET source follower", ["s"]) {
            $0.source("vdd", "0", 12)
            $0.source("g", "0", 7)
            $0.resistor("s", "0", 1_000)
            $0.mosfet(d: "vdd", g: "g", s: "s", kp: 0.2)
        })
        for input in [0.0, 1.5, 2.5, 3.5, 5.0] {
            cases.append(.op("CMOS inverter at \(input) V", ["out"]) {
                $0.source("vdd", "0", 5)
                $0.source("in", "0", input)
                $0.mosfet(pChannel: true, d: "out", g: "in", s: "vdd", threshold: 1, kp: 0.01, lambda: 0.02)
                $0.mosfet(d: "out", g: "in", s: "0", threshold: 1, kp: 0.01, lambda: 0.02)
                $0.resistor("out", "0", 1e7)
            })
        }
        return cases
    }()

    static let opAmps: [SpiceCase] = {
        var cases: [SpiceCase] = []
        @Sendable func rails(_ bench: inout SpiceBench) {
            bench.source("p", "0", 12)
            bench.source("n", "0", -12)
        }
        for input in [-5.0, -0.5, 0.0, 0.5, 5.0] {
            cases.append(.op("inverting amp x10 at \(input) V", ["inv", "out"]) {
                rails(&$0)
                $0.source("in", "0", input)
                $0.resistor("in", "inv", 1_000)
                $0.resistor("inv", "out", 10_000)
                $0.opAmp(plus: "0", minus: "inv", out: "out", vcc: "p", vee: "n", clipped: abs(input) > 2)
            })
        }
        cases.append(.op("non inverting amp x11", ["out"]) {
            rails(&$0)
            $0.source("in", "0", 0.3)
            $0.resistor("inv", "0", 1_000)
            $0.resistor("inv", "out", 10_000)
            $0.opAmp(plus: "in", minus: "inv", out: "out", vcc: "p", vee: "n")
        })
        cases.append(.op("follower with heavy load", ["out"]) {
            rails(&$0)
            $0.source("in", "0", 3)
            $0.resistor("out", "0", 100)
            $0.opAmp(plus: "in", minus: "out", out: "out", vcc: "p", vee: "n", currentLimit: true)
        })
        cases.append(.op("difference amplifier", ["out"]) {
            rails(&$0)
            $0.source("a", "0", 2)
            $0.source("b", "0", 3.5)
            $0.resistor("a", "inv", 10_000)
            $0.resistor("inv", "out", 47_000)
            $0.resistor("b", "pos", 10_000)
            $0.resistor("pos", "0", 47_000)
            $0.opAmp(plus: "pos", minus: "inv", out: "out", vcc: "p", vee: "n")
        })
        cases.append(.op("comparator", ["out"]) {
            $0.source("p", "0", 5)
            $0.source("a", "0", 2.6)
            $0.resistor("p", "ref", 10_000)
            $0.resistor("ref", "0", 10_000)
            $0.resistor("out", "0", 10_000)
            $0.opAmp(plus: "a", minus: "ref", out: "out", vcc: "p", vee: "0", clipped: true)
        })
        cases.append(.op("two stage amp", ["o1", "o2"]) {
            rails(&$0)
            $0.source("in", "0", 0.02)
            $0.resistor("i1", "0", 1_000)
            $0.resistor("i1", "o1", 9_000)
            $0.opAmp(plus: "in", minus: "i1", out: "o1", vcc: "p", vee: "n", gain: 100_000)
            $0.resistor("o1", "i2", 1_000)
            $0.resistor("i2", "o2", 20_000)
            $0.opAmp(plus: "0", minus: "i2", out: "o2", vcc: "p", vee: "n", gain: 100_000)
        })
        return cases
    }()

    /// Circuits that tend to defeat Newton iteration.
    static let hard: [SpiceCase] = [
        .op("ten diodes in series", ["n1", "n5", "n10"]) {
            $0.source("in", "0", 30, ohms: 0.001)
            $0.resistor("in", "n10", 1)
            for i in stride(from: 10, to: 0, by: -1) {
                $0.diode("diode", "n\(i)", i == 1 ? "0" : "n\(i - 1)")
            }
        },
        .op("30 V straight into an LED", ["a"]) {
            $0.source("in", "0", 30, ohms: 0.001)
            $0.resistor("in", "a", 0.001)
            $0.diode("led_red", "a", "0")
        },
        .op("back to back zeners", ["a", "m"]) {
            $0.source("in", "0", 20)
            $0.resistor("in", "a", 100)
            $0.diode("zener_diode", "m", "a")
            $0.diode("zener_diode", "m", "0")
        },
        .op("LEDs in parallel on one resistor", ["a"]) {
            $0.source("in", "0", 9)
            $0.resistor("in", "a", 100)
            for type in ["led_red", "led_green", "led_blue", "led_red"] {
                $0.diode(type, "a", "0")
            }
        },
        .op("four stage DC coupled amplifier", ["c1", "c2", "c3", "c4"]) {
            $0.source("vcc", "0", 9)
            $0.resistor("vcc", "b", 680_000)
            var input = "b"
            for i in 1...4 {
                $0.resistor("vcc", "c\(i)", 2_200)
                $0.resistor("e\(i)", "0", 470)
                $0.bjt(c: "c\(i)", b: input, e: "e\(i)")
                input = "c\(i)"
            }
        }
    ]

    static let transients: [SpiceCase] = [
        .tran("RC charge", 0.5, ["out"]) {
            $0.source("in", "0", 5)
            $0.resistor("in", "out", 10_000)
            $0.capacitor("out", "0", 10e-6)
        },
        .tran("fast RC seen at frame rate", 1, ["out"], frames: 60) {
            $0.source("in", "0", 5)
            $0.resistor("in", "out", 1_000)
            $0.capacitor("out", "0", 1e-6)
        },
        .tran("one farad", 100, ["out"]) {
            $0.source("in", "0", 5)
            $0.resistor("in", "out", 47)
            $0.capacitor("out", "0", 1)
        },
        .tran("picofarad RC", 5e-6, ["out"]) {
            $0.source("in", "0", 5)
            $0.resistor("in", "out", 1_000_000)
            $0.capacitor("out", "0", 1e-12)
        },
        .tran("RL rise", 1e-3, ["a"]) {
            $0.source("in", "0", 5)
            $0.resistor("in", "a", 100)
            $0.inductor("a", "0", 10e-3)
        },
        .tran("underdamped RLC", 5e-3, ["out"], frames: 500) {
            $0.source("in", "0", 5)
            $0.resistor("in", "a", 10)
            $0.inductor("a", "out", 10e-3)
            $0.capacitor("out", "0", 1e-6)
        },
        .tran("critically damped RLC", 2e-3, ["out"]) {
            $0.source("in", "0", 5)
            $0.resistor("in", "a", 199)
            $0.inductor("a", "out", 10e-3)
            $0.capacitor("out", "0", 1e-6)
        },
        .tran("overdamped RLC", 10e-3, ["out"]) {
            $0.source("in", "0", 5)
            $0.resistor("in", "a", 1_000)
            $0.inductor("a", "out", 10e-3)
            $0.capacitor("out", "0", 1e-6)
        },
        .tran("high Q ringing", 20e-3, ["out"], frames: 2_000) {
            $0.source("in", "0", 1)
            $0.inductor("in", "out", 10e-3, ohms: 0.5)
            $0.capacitor("out", "0", 1e-6)
        },
        .tran("RC with 1 kHz square", 5e-3, ["out"], frames: 250) {
            $0.generator("in", "0", "Square", amplitude: 5, frequency: 1_000)
            $0.resistor("in", "out", 1_000)
            $0.capacitor("out", "0", 0.1e-6)
        },
        .tran("RC with 100 Hz sine", 0.05, ["out"]) {
            $0.generator("in", "0", "Sine", amplitude: 5, frequency: 100)
            $0.resistor("in", "out", 1_600)
            $0.capacitor("out", "0", 1e-6)
        },
        .tran("1 kHz sine over a display frame", 1.0 / 60, ["out"], frames: 1) {
            $0.generator("in", "0", "Sine", amplitude: 5, frequency: 1_000)
            $0.resistor("in", "out", 1_000)
            $0.capacitor("out", "0", 0.1e-6)
        }
    ]

    static let switching: [SpiceCase] = [
        .tran("half wave rectifier with smoothing", 0.1, ["out"], frames: 400) {
            $0.generator("in", "0", "Sine", amplitude: 10, frequency: 50)
            $0.diode("diode", "in", "out")
            $0.capacitor("out", "0", 100e-6)
            $0.resistor("out", "0", 1_000)
        },
        .tran("bridge rectifier with smoothing", 0.1, ["p", "a"], frames: 400) {
            $0.generator("a", "b", "Sine", amplitude: 12, frequency: 50)
            $0.diode("diode", "a", "p")
            $0.diode("diode", "b", "p")
            $0.diode("diode", "0", "a")
            $0.diode("diode", "0", "b")
            $0.capacitor("p", "0", 220e-6)
            $0.resistor("p", "0", 470)
        },
        .tran("diode clipper", 4e-3, ["out"], frames: 400) {
            $0.generator("in", "0", "Sine", amplitude: 5, frequency: 1_000)
            $0.resistor("in", "out", 1_000)
            $0.diode("diode", "out", "0")
            $0.diode("diode", "0", "out")
        },
        .tran("transistor driven by a square wave", 10e-3, ["c"], frames: 400) {
            $0.source("vcc", "0", 12)
            $0.generator("in", "0", "Square", amplitude: 2.5, frequency: 500, offset: 2.5)
            $0.resistor("in", "b", 10_000)
            $0.resistor("vcc", "c", 1_000)
            $0.bjt(c: "c", b: "b", e: "0")
        },
        .tran("inductor kickback caught by a diode", 2e-3, ["d"], frames: 400) {
            $0.source("vcc", "0", 12)
            $0.generator("g", "0", "Square", amplitude: 5, frequency: 1_000, offset: 5)
            $0.resistor("vcc", "a", 47)
            $0.inductor("a", "d", 10e-3)
            $0.diode("diode", "d", "vcc")
            $0.mosfet(d: "d", g: "g", s: "0", kp: 1)
        },
        .tran("AC coupled amplifier", 10e-3, ["c", "b"], frames: 500) {
            $0.source("vcc", "0", 12)
            $0.generator("in", "0", "Sine", amplitude: 0.02, frequency: 1_000)
            $0.capacitor("in", "b", 1e-6)
            $0.resistor("vcc", "b", 47_000)
            $0.resistor("b", "0", 10_000)
            $0.resistor("vcc", "c", 4_700)
            $0.resistor("e", "0", 1_000)
            $0.bjt(c: "c", b: "b", e: "e")
        },
        .tran("voltage doubler", 0.06, ["out"], frames: 600) {
            $0.generator("in", "0", "Sine", amplitude: 5, frequency: 500)
            $0.capacitor("in", "m", 10e-6)
            $0.diode("diode", "0", "m")
            $0.diode("diode", "m", "out")
            $0.capacitor("out", "0", 10e-6)
            $0.resistor("out", "0", 100_000)
        },
        .oscillator("astable multivibrator", 0.5, ["c1", "c2"], frames: 2_500) {
            $0.source("vcc", "0", 9)
            $0.resistor("vcc", "c1", 1_000)
            $0.resistor("vcc", "c2", 1_000)
            $0.resistor("vcc", "b1", 47_000)
            $0.resistor("vcc", "b2", 68_000)
            $0.capacitor("c1", "b2", 1e-6)
            $0.capacitor("c2", "b1", 1e-6)
            $0.bjt(c: "c1", b: "b1", e: "0")
            $0.bjt(c: "c2", b: "b2", e: "0")
        },
        .tran("op amp relaxation oscillator", 0.05, ["out", "c"], frames: 1_000) {
            $0.source("p", "0", 12)
            $0.source("n", "0", -12)
            $0.resistor("out", "c", 10_000)
            $0.capacitor("c", "0", 0.47e-6)
            $0.resistor("out", "ref", 10_000)
            $0.resistor("ref", "0", 10_000)
            $0.opAmp(plus: "ref", minus: "c", out: "out", vcc: "p", vee: "n")
        }
    ]

    static let smallSignal: [SpiceCase] = [
        .ac("RC low pass", 10, 1e6, ["out"]) {
            $0.source("in", "0", 0, ac: true)
            $0.resistor("in", "out", 1_000)
            $0.capacitor("out", "0", 100e-9)
        },
        .ac("RC high pass", 10, 1e6, ["out"]) {
            $0.source("in", "0", 0, ac: true)
            $0.capacitor("in", "out", 100e-9)
            $0.resistor("out", "0", 10_000)
        },
        .ac("series RLC band pass", 100, 1e5, ["out"]) {
            $0.source("in", "0", 0, ac: true)
            $0.inductor("in", "a", 10e-3)
            $0.capacitor("a", "out", 100e-9)
            $0.resistor("out", "0", 100)
        },
        .ac("common emitter amplifier", 10, 1e6, ["c"]) {
            $0.source("vcc", "0", 12)
            $0.source("in", "0", 0, ac: true)
            $0.capacitor("in", "b", 1e-6)
            $0.resistor("vcc", "b", 47_000)
            $0.resistor("b", "0", 10_000)
            $0.resistor("vcc", "c", 4_700)
            $0.resistor("e", "0", 1_000)
            $0.capacitor("e", "0", 100e-6)
            $0.bjt(c: "c", b: "b", e: "e")
        },
        .ac("inverting op amp with feedback capacitor", 10, 1e5, ["out"]) {
            $0.source("p", "0", 12)
            $0.source("n", "0", -12)
            $0.source("in", "0", 0, ac: true)
            $0.resistor("in", "inv", 1_000)
            $0.resistor("inv", "out", 10_000)
            $0.capacitor("inv", "out", 10e-9)
            $0.opAmp(plus: "0", minus: "inv", out: "out", vcc: "p", vee: "n")
        },
        .ac("LED small signal resistance", 10, 1e3, ["a"]) {
            $0.source("in", "0", 5, ac: true)
            $0.resistor("in", "a", 330)
            $0.diode("led_red", "a", "0")
        }
    ]
}

extension SpiceCase {
    static let further: [SpiceCase] = [
        .op("op amp into a short circuit current limit", ["out"]) {
            $0.source("p", "0", 15)
            $0.source("n", "0", -15)
            $0.source("in", "0", 5)
            $0.resistor("out", "0", 100)
            $0.opAmp(plus: "in", minus: "out", out: "out", vcc: "p", vee: "n", currentLimit: true)
        },
        .op("op amp clipped into 2k", ["out"]) {
            $0.source("p", "0", 15)
            $0.source("n", "0", -15)
            $0.source("in", "0", 1)
            $0.resistor("out", "0", 2_000)
            $0.opAmp(plus: "in", minus: "0", out: "out", vcc: "p", vee: "n", clipped: true)
        },
        .op("op amp clipped low into 10k", ["out"]) {
            $0.source("p", "0", 15)
            $0.source("n", "0", -15)
            $0.source("in", "0", -1)
            $0.resistor("out", "0", 10_000)
            $0.opAmp(plus: "in", minus: "0", out: "out", vcc: "p", vee: "n", clipped: true)
        },
        .op("transistor past its collector rating", ["c"]) {
            $0.source("vcc", "0", 30)
            $0.source("up", "vcc", 30)
            $0.resistor("up", "c", 10_000)
            $0.resistor("b", "0", 10_000)
            $0.bjt(c: "c", b: "b", e: "0")
        },
        .op("transistor with its base driven backwards", ["b"]) {
            $0.source("vcc", "0", 9)
            $0.source("neg", "0", -12)
            $0.resistor("neg", "b", 1_000)
            $0.resistor("vcc", "c", 1_000)
            $0.bjt(c: "c", b: "b", e: "0")
        },
        .op("PNP past its collector rating", ["c"]) {
            $0.source("n", "0", -30)
            $0.source("up", "n", -30)
            $0.resistor("up", "c", 10_000)
            $0.resistor("b", "0", 10_000)
            $0.bjt(pnp: true, c: "c", b: "b", e: "0")
        },
        .op("P-MOSFET past its rating", ["d"]) {
            $0.source("n", "0", -30)
            $0.source("up", "n", -30)
            $0.resistor("up", "d", 1_000)
            $0.mosfet(pChannel: true, d: "d", g: "0", s: "0", kp: 0.5)
        },
        .op("transistor switching an LED", ["b", "c", "l"]) {
            $0.source("vcc", "0", 5)
            $0.resistor("vcc", "b", 10_000)
            $0.resistor("vcc", "l", 330)
            $0.diode("led_red", "l", "c")
            $0.bjt(c: "c", b: "b", e: "0")
        },
        .op("LED and resistor on 9 V", ["a"]) {
            $0.source("vcc", "0", 9)
            $0.resistor("vcc", "a", 330)
            $0.diode("led_red", "a", "0")
        },
        .op("potentiometer under load", ["w"]) {
            $0.source("in", "0", 10)
            $0.potentiometer("in", "w", "0", 10_000, at: 0.3)
            $0.resistor("w", "0", 4_700)
        },
        .op("potentiometer at the end of its track", ["w"]) {
            $0.source("in", "0", 10)
            $0.resistor("in", "w", 1_000)
            $0.potentiometer("w", "x", "0", 10_000, at: 0)
            $0.resistor("x", "0", 1_000_000)
        },
        .op("zener at a 3.3 V setting and a trickle", ["out"]) {
            $0.source("in", "0", 6)
            $0.resistor("in", "out", 47_000)
            $0.diode("zener_diode", "0", "out", ["zenerVoltage": .double(3.3)])
        },
        .op("schmitt trigger", ["out", "ref"]) {
            $0.source("p", "0", 5)
            $0.source("in", "0", 1)
            $0.resistor("p", "ref", 10_000)
            $0.resistor("ref", "0", 10_000)
            $0.resistor("out", "ref", 47_000)
            $0.opAmp(plus: "ref", minus: "in", out: "out", vcc: "p", vee: "0", gain: 100_000)
        },
        .tran("long LC ring keeps its energy", 0.05, ["out"], frames: 3_000) {
            $0.source("in", "0", 1)
            $0.inductor("in", "out", 10e-3, ohms: 0.001)
            $0.capacitor("out", "0", 10e-6)
        },
        .tran("triangle into RC", 5e-3, ["out"]) {
            $0.generator("in", "0", "Triangle", amplitude: 5, frequency: 1_000)
            $0.resistor("in", "out", 1_000)
            $0.capacitor("out", "0", 0.1e-6)
        },
        .tran("square into RL", 5e-3, ["a"], frames: 250) {
            $0.generator("in", "0", "Square", amplitude: 5, frequency: 1_000)
            $0.resistor("in", "a", 100)
            $0.inductor("a", "0", 10e-3)
        },
        .tran("transformer step down", 0.1, ["p", "s"], frames: 500) {
            $0.generator("p", "0", "Sine", amplitude: 10, frequency: 50)
            $0.transformer("p", "0", "s", "0", inductance: 2, turns: (1_000, 200))
            $0.resistor("s", "0", 100)
        },
        .tran("op amp integrator", 5e-3, ["out"], frames: 500) {
            $0.source("p", "0", 12)
            $0.source("n", "0", -12)
            $0.generator("in", "0", "Square", amplitude: 1, frequency: 1_000)
            $0.resistor("in", "inv", 10_000)
            $0.capacitor("inv", "out", 100e-9)
            $0.resistor("inv", "out", 1_000_000)
            $0.opAmp(plus: "0", minus: "inv", out: "out", vcc: "p", vee: "n")
        },
        .tran("MOSFET gate charged through a resistor", 5e-3, ["g", "d"], frames: 500) {
            $0.source("vdd", "0", 12)
            $0.source("in", "0", 5)
            $0.resistor("in", "g", 10_000)
            $0.capacitor("g", "0", 100e-9)
            $0.resistor("vdd", "d", 100)
            $0.mosfet(d: "d", g: "g", s: "0", kp: 0.2)
        },
        .tran("10 kHz sine at frame rate", 1.0 / 60, ["out"], frames: 1) {
            $0.generator("in", "0", "Sine", amplitude: 5, frequency: 10_000)
            $0.resistor("in", "out", 1_000)
            $0.capacitor("out", "0", 10e-9)
        },
        .tran("RC settling inside a slow frame", 0.1, ["out"], frames: 6) {
            $0.source("in", "0", 5)
            $0.resistor("in", "out", 1_000)
            $0.capacitor("out", "0", 5e-6)
        },
        .op("zener hit hard from a stiff source", ["out"]) {
            $0.source("in", "0", 30, ohms: 0.001)
            $0.resistor("in", "out", 1)
            $0.diode("zener_diode", "0", "out")
        },
        .tran("inductive kick into the MOSFET's avalanche", 2e-3, ["d"], frames: 400) {
            $0.source("vcc", "0", 12)
            $0.generator("g", "0", "Square", amplitude: 5, frequency: 1_000, offset: 5)
            $0.resistor("vcc", "a", 47)
            $0.inductor("a", "d", 10e-3)
            $0.mosfet(d: "d", g: "g", s: "0", kp: 1)
        },
        .ac("MOSFET common source", 10, 1e6, ["d"]) {
            $0.source("vdd", "0", 12)
            $0.source("in", "0", 3, ac: true)
            $0.resistor("in", "g", 1_000)
            $0.capacitor("g", "0", 1e-9)
            $0.resistor("vdd", "d", 1_000)
            $0.mosfet(d: "d", g: "g", s: "0", kp: 0.01)
        },
        .ac("transformer response", 1, 1e5, ["s"]) {
            $0.source("p", "0", 0, ac: true)
            $0.transformer("p", "0", "s", "0", inductance: 1, turns: (100, 200), coupling: 0.98, ohms: 5)
            $0.resistor("s", "0", 600)
        },
        .ac("high Q tank", 1_000, 1e5, ["out"]) {
            $0.source("in", "0", 0, ac: true)
            $0.resistor("in", "out", 10_000)
            $0.inductor("out", "0", 1e-3, ohms: 0.5)
            $0.capacitor("out", "0", 100e-9)
        }
    ]
}
