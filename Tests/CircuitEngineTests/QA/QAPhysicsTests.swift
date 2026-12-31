import Foundation
import Testing
import CircuitCore
import CircuitEngine

/// Source, series resistor and one two-terminal part to ground.
private func series(_ typeID: String, volts: Double, ohms: Double, pins: (String, String), _ properties: [String: PropertyValue] = [:]) -> (QABench, SimulationSnapshot) {
    var bench = QABench()
    bench.supply("V1", volts)
    bench.resistor("R1", ohms)
    bench.add(typeID, "DUT", properties)
    bench.ground()
    bench.connect("V1.pos", "R1.a")
    bench.connect("R1.b", "DUT.\(pins.0)")
    bench.connect("DUT.\(pins.1)", "V1.neg", "GND1.gnd")
    return (bench, bench.solve())
}

@Suite("QA: passive and source physics")
struct QAPassivePhysicsTests {
    @Test(arguments: [1.0, 10, 100, 1_000, 4_700, 10_000, 100_000, 1_000_000, 10_000_000, 100_000_000])
    func ohmsLawHoldsAcrossEightDecades(ohms: Double) {
        var bench = QABench()
        bench.supply("V1", 10, ohms: 0.001)
        bench.resistor("R1", ohms)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "V1.neg", "GND1.gnd")
        let current = bench.reading("R1", in: bench.solve()).current
        #expect(qaClose(current, 10 / (ohms + 0.001), within: 0.001), "\(current) A through \(ohms) Ω")
    }

    @Test(arguments: [(1_000.0, 1_000.0), (10_000, 4_700), (220, 330), (100_000, 1_000), (47, 10_000)])
    func voltageDividerRatio(pair: (Double, Double)) {
        var bench = QABench()
        bench.supply("V1", 12)
        bench.resistor("R1", pair.0)
        bench.resistor("R2", pair.1)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "R2.a")
        bench.connect("R2.b", "V1.neg", "GND1.gnd")
        let middle = bench.voltage("R2.a", in: bench.solve())
        #expect(qaClose(middle, 12 * pair.1 / (pair.0 + pair.1), within: 0.002))
    }

    @Test(arguments: [0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0])
    func potentiometerWiperTracksItsPosition(wiper: Double) {
        var bench = QABench()
        bench.supply("V1", 10, ohms: 0.001)
        bench.add("potentiometer", "P1", ["wiper": .double(wiper)])
        bench.ground()
        bench.connect("V1.pos", "P1.a")
        bench.connect("P1.b", "V1.neg", "GND1.gnd")
        let volts = bench.voltage("P1.wiper", in: bench.solve())
        #expect(abs(volts - 10 * (1 - wiper)) < 0.01, "wiper \(wiper) gave \(volts)")
    }

    @Test(arguments: [(1_000.0, 100e-6), (10_000, 10e-6), (100, 1e-3), (100_000, 1e-6)])
    func capacitorChargesWithTheRCTimeConstant(pair: (Double, Double)) {
        let tau = pair.0 * pair.1
        var bench = QABench()
        bench.supply("V1", 5, ohms: 0.001)
        bench.resistor("R1", pair.0)
        bench.add("capacitor_ceramic", "C1", ["capacitance": .double(pair.1)])
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "C1.a")
        bench.connect("C1.b", "V1.neg", "GND1.gnd")
        let last = bench.run(tau, dt: tau / 200).last!
        #expect(qaClose(bench.voltage("C1.a", in: last), 5 * (1 - exp(-1)), within: 0.02))
    }

    @Test(arguments: [(100.0, 0.1), (10, 0.01), (1_000, 1.0)])
    func inductorCurrentRisesWithTheRLTimeConstant(pair: (Double, Double)) {
        let tau = pair.1 / pair.0
        var bench = QABench()
        bench.supply("V1", 5, ohms: 0.001)
        bench.resistor("R1", pair.0)
        bench.add("inductor", "L1", ["inductance": .double(pair.1), "seriesResistance": .double(0.001)])
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "L1.a")
        bench.connect("L1.b", "V1.neg", "GND1.gnd")
        let last = bench.run(tau, dt: tau / 200).last!
        #expect(qaClose(bench.reading("L1", in: last).current, 5 / pair.0 * (1 - exp(-1)), within: 0.02))
    }

    @Test(arguments: ["battery_9v", "coin_cell_3v", "barrel_jack", "usb_5v", "battery_pack_aa", "dc_voltage_source"])
    func sourceShowsItsNominalVoltageUnloaded(typeID: String) throws {
        let descriptor = try #require(ComponentCatalog.shared.descriptor(for: typeID))
        var bench = QABench()
        bench.add(typeID, "V1")
        bench.resistor("R1", 1_000_000)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "V1.neg", "GND1.gnd")
        let nominal = try #require(descriptor.defaultPropertyMap["voltage"]?.doubleValue)
        #expect(qaClose(bench.voltage("V1.pos", in: bench.solve()), nominal, within: 0.01))
    }

    @Test(arguments: 1...6)
    func batteryPackVoltageFollowsCellCount(cells: Int) {
        var bench = QABench()
        bench.add("battery_pack_aa", "V1", ["cellCount": .int(cells)])
        bench.resistor("R1", 1_000_000)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "V1.neg", "GND1.gnd")
        #expect(qaClose(bench.voltage("V1.pos", in: bench.solve()), 1.5 * Double(cells), within: 0.01))
    }

    @Test func coinCellSagsUnderLoad() {
        var bench = QABench()
        bench.add("coin_cell_3v", "V1")
        bench.resistor("R1", 10)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "V1.neg", "GND1.gnd")
        #expect(qaClose(bench.voltage("V1.pos", in: bench.solve()), 1.5, within: 0.02))
    }

    @Test(arguments: ["Sine", "Square", "Triangle"])
    func functionGeneratorSwingsItsAmplitude(waveform: String) {
        var bench = QABench()
        bench.add("function_generator", "FG", ["waveform": .string(waveform), "frequency": .double(50), "amplitude": .double(3), "dcOffset": .double(1)])
        bench.resistor("R1", 100_000)
        bench.ground()
        bench.connect("FG.pos", "R1.a")
        bench.connect("R1.b", "FG.neg", "GND1.gnd")
        let values = bench.run(0.04, dt: 0.0002).map { bench.voltage("R1.a", in: $0) }
        #expect(qaClose(values.max()!, 4, within: 0.03))
        #expect(abs(values.min()! + 2) < 0.1)
    }
}

@Suite("QA: diodes, LEDs and protection parts")
struct QADiodeAndProtectionTests {
    @Test(arguments: [("diode", 0.55, 0.8), ("diode_1n5819", 0.15, 0.45), ("led_red", 1.7, 2.3), ("led_green", 1.9, 2.5), ("led_blue", 2.7, 3.5), ("led_yellow", 1.8, 2.4), ("led_white", 2.8, 3.6), ("led_ir", 0.9, 1.6)])
    func forwardDropIsRealistic(row: (String, Double, Double)) {
        let (bench, snapshot) = series(row.0, volts: 5, ohms: 330, pins: ("anode", "cathode"))
        let drop = bench.voltage("DUT.anode", in: snapshot)
        #expect(drop > row.1 && drop < row.2, "\(row.0) drops \(drop) V")
    }

    @Test(arguments: ["diode", "diode_1n5819", "led_red", "led_blue", "zener_diode"])
    func reverseBiasBlocks(typeID: String) {
        let (bench, snapshot) = series(typeID, volts: 3, ohms: 1_000, pins: ("cathode", "anode"))
        #expect(abs(bench.reading("R1", in: snapshot).current) < 1e-4)
    }

    @Test(arguments: [3.3, 5.1, 9.1, 12.0])
    func zenerClampsAtItsRatedVoltage(zener: Double) {
        let (bench, snapshot) = series("zener_diode", volts: 20, ohms: 1_000, pins: ("cathode", "anode"), ["zenerVoltage": .double(zener)])
        #expect(qaClose(bench.voltage("DUT.cathode", in: snapshot), zener, within: 0.05))
    }

    @Test(arguments: ["led_red", "led_green", "led_blue", "led_yellow", "led_white"])
    func ledGlowsWithResistorAndOverloadsWithout(typeID: String) {
        let (good, safe) = series(typeID, volts: 5, ohms: 330, pins: ("anode", "cathode"))
        #expect(good.reading("DUT", in: safe).brightness > 0.05)
        #expect(!good.reading("DUT", in: safe).isOvercurrent)
        let (bad, hot) = series(typeID, volts: 12, ohms: 10, pins: ("anode", "cathode"))
        #expect(bad.reading("DUT", in: hot).isOvercurrent || bad.reading("DUT", in: hot).isBlown)
    }

    @Test(arguments: [("tvs_diode", 6.8), ("tvs_diode_bidirectional", 6.8), ("varistor_mov", 18.0)])
    func suppressorClampsASurge(row: (String, Double)) {
        let (bench, snapshot) = series(row.0, volts: 30, ohms: 100, pins: ("cathode", "anode"))
        let clamp = abs(bench.voltage("DUT.cathode", in: snapshot))
        #expect(clamp > row.1 * 0.9 && clamp < row.1 * 1.2, "clamped at \(clamp) V")
    }

    @Test(arguments: [0.1, 0.5, 1.0, 2.0])
    func fuseBlowsAboveItsRatingAndOpens(rating: Double) {
        let (bench, snapshot) = series("fuse", volts: 24, ohms: 24 / (rating * 3), pins: ("a", "b"), ["maxCurrent": .double(rating)])
        #expect(bench.reading("DUT", in: snapshot).isBlown)
        #expect(abs(bench.reading("R1", in: snapshot).current) < 0.001)
    }

    @Test(arguments: [0.1, 0.5, 1.0, 2.0])
    func fuseSurvivesUnderItsRating(rating: Double) {
        let (bench, snapshot) = series("fuse", volts: 12, ohms: 12 / (rating * 0.8), pins: ("a", "b"), ["maxCurrent": .double(rating)])
        #expect(!bench.reading("DUT", in: snapshot).isBlown)
        #expect(qaClose(bench.reading("R1", in: snapshot).current, rating * 0.8, within: 0.01))
    }

    @Test(arguments: ["polyfuse_ptc", "fuse_ptc"])
    func resettableFuseLimitsAShort(typeID: String) {
        var bench = QABench()
        bench.supply("V1", 12)
        bench.resistor("R1", 2)
        bench.add(typeID, "F1")
        bench.ground()
        bench.connect("V1.pos", "F1.a")
        bench.connect("F1.b", "R1.a")
        bench.connect("R1.b", "V1.neg", "GND1.gnd")
        let last = bench.run(5, dt: 0.01).last!
        #expect(abs(bench.reading("R1", in: last).current) < 1.0, "still passing \(bench.reading("R1", in: last).current) A after 5 s")
    }

    @Test func bridgeRectifierOutputsTheSameSignForEitherInputPolarity() {
        for volts in [10.0, -10.0] {
            var bench = QABench()
            bench.supply("V1", abs(volts))
            bench.add("bridge_rectifier_db107", "BR")
            bench.resistor("RL", 1_000)
            bench.ground()
            bench.connect("V1.pos", volts > 0 ? "BR.ac1" : "BR.ac2")
            bench.connect("V1.neg", volts > 0 ? "BR.ac2" : "BR.ac1")
            bench.connect("BR.pos", "RL.a")
            bench.connect("RL.b", "BR.neg", "GND1.gnd")
            let output = bench.voltage("BR.pos", in: bench.solve())
            #expect(output > 7.8 && output < 9.2, "input \(volts) V gave \(output) V")
        }
    }
}

@Suite("QA: transistors, op-amps and analog ICs")
struct QAActivePhysicsTests {
    @Test(arguments: [(100_000.0, 100.0), (470_000, 100), (1_000_000, 200)])
    func bjtCollectorCurrentIsBetaTimesBaseCurrent(row: (Double, Double)) {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.resistor("RB", row.0)
        bench.resistor("RC", 100)
        bench.add("npn_bjt", "Q1", ["beta": .double(row.1)])
        bench.ground()
        bench.connect("V1.pos", "RB.a", "RC.a")
        bench.connect("RB.b", "Q1.base")
        bench.connect("RC.b", "Q1.collector")
        bench.connect("Q1.emitter", "V1.neg", "GND1.gnd")
        let snapshot = bench.solve()
        let base = bench.reading("RB", in: snapshot).current
        let collector = bench.reading("RC", in: snapshot).current
        #expect(qaClose(collector / base, row.1, within: 0.05), "gain \(collector / base)")
    }

    @Test(arguments: [("npn_bjt", false), ("darlington_npn", false), ("npn_bjt", true), ("darlington_npn", true)])
    func npnSwitchFollowsItsBase(row: (String, Bool)) {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.supply("VB", row.1 ? 5 : 0)
        bench.resistor("RB", 4_700)
        bench.resistor("RC", 1_000)
        bench.add(row.0, "Q1")
        bench.ground()
        bench.connect("V1.pos", "RC.a")
        bench.connect("VB.pos", "RB.a")
        bench.connect("RB.b", "Q1.base")
        bench.connect("RC.b", "Q1.collector")
        bench.connect("Q1.emitter", "V1.neg", "VB.neg", "GND1.gnd")
        let collector = bench.voltage("Q1.collector", in: bench.solve())
        if row.1 {
            #expect(collector < 1.1)
        } else {
            #expect(collector > 4.9)
        }
    }

    @Test(arguments: [false, true])
    func pnpHighSideSwitch(isOn: Bool) {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.supply("VB", isOn ? 0 : 5)
        bench.resistor("RB", 4_700)
        bench.resistor("RL", 1_000)
        bench.add("pnp_bjt", "Q1")
        bench.ground()
        bench.connect("V1.pos", "Q1.emitter")
        bench.connect("VB.pos", "RB.a")
        bench.connect("RB.b", "Q1.base")
        bench.connect("Q1.collector", "RL.a")
        bench.connect("RL.b", "V1.neg", "VB.neg", "GND1.gnd")
        let load = bench.voltage("RL.a", in: bench.solve())
        if isOn {
            #expect(load > 4.5)
        } else {
            #expect(load < 0.1)
        }
    }

    @Test(arguments: [0.0, 1.0, 3.0, 5.0, 10.0])
    func nMosfetLowSideSwitch(gate: Double) {
        var bench = QABench()
        bench.supply("V1", 12)
        bench.supply("VG", gate)
        bench.resistor("RL", 1_000)
        bench.add("n_mosfet", "M1")
        bench.ground()
        bench.connect("V1.pos", "RL.a")
        bench.connect("RL.b", "M1.drain")
        bench.connect("VG.pos", "M1.gate")
        bench.connect("M1.source", "V1.neg", "VG.neg", "GND1.gnd")
        let drain = bench.voltage("M1.drain", in: bench.solve())
        if gate < 2 {
            #expect(drain > 11.9)
        } else if gate >= 5 {
            #expect(drain < 0.1)
        } else {
            #expect(drain < 11.9)
        }
    }

    @Test(arguments: [0.1, 0.5, 1.0, -0.5])
    func nonInvertingAmplifierGain(input: Double) {
        var bench = opAmpBench("op_amp")
        bench.supply("VIN", input)
        bench.resistor("RF", 9_000)
        bench.resistor("RG", 1_000)
        bench.connect("VIN.pos", "U1.inPos")
        bench.connect("VIN.neg", "GND1.gnd")
        bench.connect("U1.out", "RF.a")
        bench.connect("RF.b", "U1.inNeg", "RG.a")
        bench.connect("RG.b", "GND1.gnd")
        #expect(qaClose(bench.voltage("U1.out", in: bench.solve()), 10 * input, within: 0.01))
    }

    @Test(arguments: [0.1, 0.5, 1.0, -0.75])
    func invertingAmplifierGain(input: Double) {
        var bench = opAmpBench("op_amp")
        bench.supply("VIN", input)
        bench.resistor("RI", 1_000)
        bench.resistor("RF", 4_700)
        bench.connect("VIN.pos", "RI.a")
        bench.connect("VIN.neg", "GND1.gnd", "U1.inPos")
        bench.connect("RI.b", "U1.inNeg", "RF.a")
        bench.connect("RF.b", "U1.out")
        #expect(qaClose(bench.voltage("U1.out", in: bench.solve()), -4.7 * input, within: 0.01))
    }

    @Test func summingAmplifierAddsItsInputs() {
        var bench = opAmpBench("op_amp")
        bench.supply("VA", 1)
        bench.supply("VB", 2)
        bench.resistor("RA", 10_000)
        bench.resistor("RB", 10_000)
        bench.resistor("RF", 10_000)
        bench.connect("VA.pos", "RA.a")
        bench.connect("VB.pos", "RB.a")
        bench.connect("VA.neg", "VB.neg", "GND1.gnd", "U1.inPos")
        bench.connect("RA.b", "RB.b", "RF.a", "U1.inNeg")
        bench.connect("RF.b", "U1.out")
        #expect(qaClose(bench.voltage("U1.out", in: bench.solve()), -3, within: 0.01))
    }

    @Test(arguments: [("ic_lm358", "1"), ("ic_lm358", "2"), ("opamp_tl072", "1"), ("opamp_tl072", "2"), ("opamp_ne5532", "1"), ("opamp_ne5532", "2")])
    func dualOpAmpFollowerTracksItsInput(row: (String, String)) {
        var bench = QABench()
        bench.supply("VP", 12)
        bench.supply("VN", 12)
        bench.supply("VIN", 3)
        bench.add(row.0, "U1")
        bench.ground()
        bench.connect("VP.pos", "U1.vcc")
        bench.connect("VP.neg", "VN.pos", "VIN.neg", "GND1.gnd")
        bench.connect("VN.neg", row.0 == "ic_lm358" ? "U1.gnd" : "U1.vee")
        bench.connect("VIN.pos", "U1.\(row.1)pos")
        bench.connect("U1.\(row.1)out", "U1.\(row.1)neg")
        #expect(qaClose(bench.voltage("U1.\(row.1)out", in: bench.solve()), 3, within: 0.02))
    }

    @Test(arguments: [(3.0, 2.0, true), (1.0, 2.0, false)])
    func comparatorOpenCollectorOutput(row: (Double, Double, Bool)) {
        var bench = QABench()
        bench.supply("VCC", 5)
        bench.supply("VP", row.0)
        bench.supply("VN", row.1)
        bench.resistor("RP", 10_000)
        bench.add("ic_lm339", "U1")
        bench.ground()
        bench.connect("VCC.pos", "U1.vcc", "RP.a")
        bench.connect("VCC.neg", "VP.neg", "VN.neg", "U1.gnd", "GND1.gnd")
        bench.connect("VP.pos", "U1.1pos")
        bench.connect("VN.pos", "U1.1neg")
        bench.connect("RP.b", "U1.1out")
        let output = bench.voltage("U1.1out", in: bench.solve())
        #expect(row.2 ? output > 4.5 : output < 0.5)
    }

    private func opAmpBench(_ typeID: String) -> QABench {
        var bench = QABench()
        bench.supply("VP", 15)
        bench.supply("VN", 15)
        bench.add(typeID, "U1")
        bench.ground()
        bench.connect("VP.pos", "U1.vcc")
        bench.connect("VP.neg", "VN.pos", "GND1.gnd")
        bench.connect("VN.neg", "U1.vee")
        return bench
    }
}

@Suite("QA: regulators, converters, loads and sensors")
struct QAPowerAndSensorTests {
    @Test(arguments: [("regulator_lm7805", 9.0, 5.0), ("regulator_lm7805", 12.0, 5.0), ("regulator_lm7805", 24.0, 5.0), ("regulator_ams1117_33", 5.0, 3.3), ("regulator_ams1117_33", 9.0, 3.3)])
    func linearRegulatorHoldsItsOutput(row: (String, Double, Double)) {
        for load in [1_000_000.0, 1_000, 100] {
            var bench = QABench()
            bench.supply("VIN", row.1)
            bench.add(row.0, "U1")
            bench.resistor("RL", load)
            bench.ground()
            bench.connect("VIN.pos", "U1.in")
            bench.connect("U1.out", "RL.a")
            bench.connect("VIN.neg", "U1.gnd", "RL.b", "GND1.gnd")
            #expect(qaClose(bench.voltage("U1.out", in: bench.solve()), row.2, within: 0.03), "load \(load) Ω")
        }
    }

    @Test(arguments: [(240.0, 720.0, 5.0), (240, 240, 2.5), (240, 1_200, 7.5)])
    func lm317FollowsItsFeedbackDivider(row: (Double, Double, Double)) {
        var bench = QABench()
        bench.supply("VIN", 15)
        bench.add("regulator_lm317", "U1")
        bench.resistor("R1", row.0)
        bench.resistor("R2", row.1)
        bench.ground()
        bench.connect("VIN.pos", "U1.in")
        bench.connect("U1.out", "R1.a")
        bench.connect("U1.adj", "R1.b", "R2.a")
        bench.connect("R2.b", "VIN.neg", "GND1.gnd")
        #expect(qaClose(bench.voltage("U1.out", in: bench.solve()), row.2, within: 0.03))
    }

    @Test(arguments: [("buck_lm2596", 12.0, 5.0), ("buck_lm2596", 24, 9), ("boost_mt3608", 5, 12), ("boost_mt3608", 3.7, 9)])
    func switchingModuleRegulatesAndConservesEnergy(row: (String, Double, Double)) {
        var bench = QABench()
        bench.supply("VIN", row.1)
        bench.add(row.0, "U1", ["outputVoltage": .double(row.2)])
        bench.resistor("RL", 100)
        bench.ground()
        bench.connect("VIN.pos", "U1.in", "U1.en")
        bench.connect("U1.out", "RL.a")
        bench.connect("VIN.neg", "U1.gnd", "RL.b", "GND1.gnd")
        let snapshot = bench.run(0.01, dt: 0.001).last!
        #expect(qaClose(bench.voltage("U1.out", in: snapshot), row.2, within: 0.03))
        let delivered = bench.reading("RL", in: snapshot).power
        let drawn = bench.reading("VIN", in: snapshot).power
        #expect(drawn >= delivered, "output \(delivered) W from only \(drawn) W in")
    }

    @Test(arguments: [0.001, 0.01, 0.1])
    func currentSourceHoldsItsSetting(amps: Double) {
        for load in [10.0, 100, 200] {
            var bench = QABench()
            bench.add("current_source", "I1", ["current": .double(amps)])
            bench.resistor("RL", load)
            bench.ground()
            bench.connect("I1.pos", "RL.a")
            bench.connect("RL.b", "I1.neg", "GND1.gnd")
            #expect(qaClose(bench.reading("RL", in: bench.solve()).current, amps, within: 0.01))
        }
    }

    @Test(arguments: [-40.0, 0, 25, 60, 100, 125])
    func temperatureSensorsOutputTenMillivoltsPerDegree(celsius: Double) {
        for (typeID, pin) in [("sensor_tmp36", "vout"), ("temp_sensor_tmp36", "vout")] {
            var bench = QABench()
            bench.supply("VCC", 5)
            bench.add(typeID, "U1", ["temperatureC": .double(celsius)])
            bench.ground()
            bench.connect("VCC.pos", "U1.vcc")
            bench.connect("VCC.neg", "U1.gnd", "GND1.gnd")
            let volts = bench.voltage("U1.\(pin)", in: bench.solve())
            #expect(abs(volts - (0.5 + celsius * 0.01)) < 0.03, "\(typeID) at \(celsius) °C gave \(volts) V")
        }
    }

    @Test(arguments: [("sensor_pir", "motionDetected"), ("sensor_hall", "magnetPresent"), ("hall_effect_sensor", "magnetPresent")])
    func digitalSensorOutputChangesWithItsStimulus(row: (String, String)) {
        var outputs: [Double] = []
        for isPresent in [false, true] {
            var bench = QABench()
            bench.supply("VCC", 5)
            bench.add(row.0, "U1", [row.1: .bool(isPresent)])
            bench.resistor("RP", 10_000)
            bench.ground()
            bench.connect("VCC.pos", "U1.vcc", "RP.a")
            bench.connect("RP.b", "U1.out")
            bench.connect("VCC.neg", "U1.gnd", "GND1.gnd")
            outputs.append(bench.voltage("U1.out", in: bench.solve()))
        }
        #expect(abs(outputs[0] - outputs[1]) > 3, "\(row.0) read \(outputs)")
    }

    @Test(arguments: ["photoresistor", "thermistor_ntc"])
    func resistiveSensorRespondsToItsStimulus(typeID: String) {
        let key = typeID == "photoresistor" ? "lightLevel" : "temperature"
        let (dimBench, dim) = series(typeID, volts: 5, ohms: 10_000, pins: ("a", "b"), [key: .double(typeID == "photoresistor" ? 0 : 0)])
        let (brightBench, bright) = series(typeID, volts: 5, ohms: 10_000, pins: ("a", "b"), [key: .double(typeID == "photoresistor" ? 1 : 80)])
        #expect(dimBench.voltage("DUT.a", in: dim) > brightBench.voltage("DUT.a", in: bright) + 1)
    }

    @Test(arguments: [("dc_motor", "pos", "neg"), ("buzzer", "pos", "neg")])
    func actuatorIsActiveOnlyWhenPowered(row: (String, String, String)) {
        let (on, powered) = series(row.0, volts: 5, ohms: 1, pins: (row.1, row.2))
        #expect(on.reading("DUT", in: powered).isActive)
        let (off, idle) = series(row.0, volts: 0, ohms: 1, pins: (row.1, row.2))
        #expect(!off.reading("DUT", in: idle).isActive)
    }

    @Test func motorReversesWithPolarity() {
        let (forward, a) = series("dc_motor", volts: 6, ohms: 0.1, pins: ("pos", "neg"))
        let (reverse, b) = series("dc_motor", volts: 6, ohms: 0.1, pins: ("neg", "pos"))
        #expect(forward.reading("DUT", in: a).motorRPM > 0)
        #expect(reverse.reading("DUT", in: b).motorRPM < 0)
    }

    @Test(arguments: [("v", 5.0), ("v", 0.0)])
    func relayClosesOnlyWithCoilVoltage(row: (String, Double)) {
        var bench = QABench()
        bench.supply("VC", row.1)
        bench.supply("VL", 9)
        bench.add("relay_spdt", "K1")
        bench.resistor("RNO", 1_000)
        bench.resistor("RNC", 1_000)
        bench.ground()
        bench.connect("VC.pos", "K1.coil1")
        bench.connect("VL.pos", "K1.com")
        bench.connect("K1.no", "RNO.a")
        bench.connect("K1.nc", "RNC.a")
        bench.connect("VC.neg", "VL.neg", "K1.coil2", "RNO.b", "RNC.b", "GND1.gnd")
        let last = bench.run(0.05, dt: 0.001).last!
        let isEnergised = row.1 > 3
        #expect((bench.voltage("RNO.a", in: last) > 8) == isEnergised)
        #expect((bench.voltage("RNC.a", in: last) > 8) == !isEnergised)
    }

    @Test(arguments: [false, true])
    func optocouplerIsolatesAndSwitches(isOn: Bool) {
        var bench = QABench()
        bench.supply("VIN", isOn ? 5 : 0)
        bench.supply("VOUT", 5)
        bench.resistor("R1", 330)
        bench.resistor("RP", 10_000)
        bench.add("optocoupler_pc817", "OC")
        bench.ground()
        bench.connect("VIN.pos", "R1.a")
        bench.connect("R1.b", "OC.anode")
        bench.connect("VOUT.pos", "RP.a")
        bench.connect("RP.b", "OC.collector")
        bench.connect("VIN.neg", "OC.cathode", "VOUT.neg", "OC.emitter", "GND1.gnd")
        let collector = bench.voltage("OC.collector", in: bench.solve())
        #expect(isOn ? collector < 1 : collector > 4.5)
    }

    @Test(arguments: [-2.0, -0.5, 0.0, 0.5, 2.0])
    func hallCurrentSensorACS712(amps: Double) {
        var bench = QABench()
        bench.supply("VCC", 5)
        bench.add("current_source", "I1", ["current": .double(abs(amps))])
        bench.add("sensor_acs712", "IS")
        bench.ground()
        bench.connect("I1.pos", amps >= 0 ? "IS.ipPos" : "IS.ipNeg")
        bench.connect(amps >= 0 ? "IS.ipNeg" : "IS.ipPos", "I1.neg", "GND1.gnd", "IS.gnd", "VCC.neg")
        bench.connect("VCC.pos", "IS.vcc")
        #expect(abs(bench.voltage("IS.out", in: bench.solve()) - (2.5 + 0.185 * amps)) < 0.05)
    }
}
