import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

/// The 555 and logic gates have no device equations to hand ngspice, so they are held to the
/// datasheet formulas and truth tables.
@Suite struct TimerAndLogicTests {
    @Test(arguments: [
        (1_000.0, 10_000.0, 47e-6, 5.0),
        (4_700.0, 47_000.0, 10e-6, 9.0),
        (1_000.0, 1_000.0, 100e-9, 12.0),
        (100_000.0, 470_000.0, 1e-6, 5.0)
    ])
    func astablePeriodAndDuty(r1: Double, r2: Double, c: Double, supply: Double) {
        var bench = SpiceBench()
        bench.source("vcc", "0", supply)
        bench.part("timer_555", ["vcc": "vcc", "rst": "vcc", "gnd": "0", "dis": "dis", "thr": "cap", "trig": "cap", "ctrl": "ctrl", "out": "out"])
        bench.resistor("vcc", "dis", r1)
        bench.resistor("dis", "cap", r2)
        bench.capacitor("cap", "0", c)
        let document = bench.document()
        let high = log(2.0) * (r1 + r2) * c
        let low = log(2.0) * r2 * c
        let step = (high + low) / 400
        let simulator = CircuitSimulator()
        var rises: [Double] = []
        var highTime = 0.0
        var was = true
        for frame in 0..<4_000 {
            let isHigh = bench.voltage("out", in: simulator.step(document: document, dt: step)) > supply / 2
            if isHigh && !was {
                rises.append(Double(frame) * step)
            }
            if rises.count >= 1 && isHigh && rises.count < 6 {
                highTime += step
            }
            was = isHigh
        }
        guard rises.count >= 6 else {
            Issue.record("only \(rises.count) cycles")
            return
        }
        let period = (rises[5] - rises[0]) / 5
        #expect(abs(period / (high + low) - 1) < 0.02, "period \(period), expected \(high + low)")
        #expect(abs(highTime / 5 / period - high / (high + low)) < 0.02, "duty \(highTime / 5 / period)")
    }

    @Test(arguments: [(10_000.0, 100e-6), (100_000.0, 1e-6), (1_000.0, 10e-9)])
    func monostablePulseWidth(r: Double, c: Double) {
        var bench = SpiceBench()
        bench.source("vcc", "0", 5)
        bench.part("timer_555", ["vcc": "vcc", "rst": "vcc", "gnd": "0", "dis": "cap", "thr": "cap", "trig": "0", "ctrl": "ctrl", "out": "out"])
        bench.resistor("vcc", "cap", r)
        bench.capacitor("cap", "0", c)
        let document = bench.document()
        // Trigger held low keeps the output high, so the width is read off the capacitor instead.
        let expected = 1.1 * r * c
        let simulator = CircuitSimulator()
        var crossed = 0.0
        let step = expected / 500
        for frame in 1...700 {
            let volts = bench.voltage("cap", in: simulator.step(document: document, dt: step))
            if volts >= 10.0 / 3 {
                crossed = Double(frame) * step
                break
            }
        }
        #expect(abs(crossed / expected - 1) < 0.02, "width \(crossed), expected \(expected)")
    }

    /// Typical `VOH` and `VOL` from the NE555 datasheet.
    @Test(arguments: [
        (15.0, true, 0.1, 13.3), (5.0, true, 0.1, 3.3), (15.0, true, 0.2, 12.5),
        (15.0, false, 0.01, 0.1), (15.0, false, 0.05, 0.4), (15.0, false, 0.1, 2.0), (15.0, false, 0.2, 2.5)
    ])
    func timerOutputMatchesItsDatasheet(supply: Double, isHigh: Bool, amps: Double, volts: Double) {
        var bench = SpiceBench()
        bench.source("vcc", "0", supply, ohms: 0.001)
        // THR high holds the output low; TRIG low holds it high.
        bench.part("timer_555", ["vcc": "vcc", "rst": "vcc", "gnd": "0", "trig": isHigh ? "0" : "vcc", "thr": isHigh ? "0" : "vcc", "out": "out"])
        let load = isHigh ? volts / amps : (supply - volts) / amps
        bench.resistor("out", isHigh ? "0" : "vcc", load)
        let snapshot = CircuitSimulator().solveDC(document: bench.document())
        #expect(snapshot.isConverged)
        #expect(abs(bench.voltage("out", in: snapshot) - volts) < 0.05, "\(bench.voltage("out", in: snapshot)) V")
    }

    /// The LM741 datasheet's typical swing at ±15 V, and its short-circuit current into 10 ohms.
    @Test(arguments: [(10_000.0, 14.0), (2_000.0, 13.0), (10.0, 0.25)])
    func opAmpSwingMatchesItsDatasheet(load: Double, volts: Double) {
        var bench = SpiceBench()
        bench.source("p", "0", 15)
        bench.source("n", "0", -15)
        bench.source("in", "0", 1)
        bench.resistor("out", "0", load)
        bench.part("op_amp", ["inPos": "in", "inNeg": "0", "out": "out", "vcc": "p", "vee": "n"])
        let snapshot = CircuitSimulator().solveDC(document: bench.document())
        #expect(snapshot.isConverged)
        #expect(abs(bench.voltage("out", in: snapshot) - volts) < 0.05, "\(bench.voltage("out", in: snapshot)) V")
    }

    /// The TIP120 blocks 60 V from collector to emitter.
    @Test
    func darlingtonBreaksDownAtItsCollectorRating() {
        var bench = SpiceBench()
        bench.source("vcc", "0", 40)
        bench.source("up", "vcc", 40)
        bench.resistor("up", "c", 10_000)
        bench.resistor("b", "0", 1_000)
        bench.part("darlington_npn", ["collector": "c", "base": "b", "emitter": "0"])
        let snapshot = CircuitSimulator().solveDC(document: bench.document())
        #expect(snapshot.isConverged)
        #expect(abs(bench.voltage("c", in: snapshot) - 60) < 0.5, "\(bench.voltage("c", in: snapshot)) V")
    }

    @Test(arguments: ["ic_74hc08", "ic_74hc32", "ic_74hc86", "ic_74hc02"])
    func gateDrivesAnLEDPerItsTruthTable(type: String) {
        for (a, b) in [(false, false), (false, true), (true, false), (true, true)] {
            var bench = SpiceBench()
            bench.source("vcc", "0", 5)
            bench.part(type, ["vcc": "vcc", "gnd": "0", "1a": "a", "1b": "b", "1y": "y"])
            bench.resistor("a", a ? "vcc" : "0", 1_000)
            bench.resistor("b", b ? "vcc" : "0", 1_000)
            bench.resistor("y", "led", 330)
            bench.diode("led_red", "led", "0")
            let snapshot = CircuitSimulator().solveDC(document: bench.document())
            let expected = switch type {
            case "ic_74hc08": a && b
            case "ic_74hc32": a || b
            case "ic_74hc86": a != b
            default: !(a || b)
            }
            let volts = bench.voltage("y", in: snapshot)
            #expect(snapshot.isConverged)
            #expect(expected ? volts > 3.5 : volts < 0.5, "\(type) \(a) \(b) gave \(volts) V")
            let current = (volts - bench.voltage("led", in: snapshot)) / 330
            #expect(expected ? current > 0.005 : current < 1e-6, "LED current \(current)")
        }
    }
}
