import Foundation
import Testing
import CircuitCore
import CircuitEngine

/// One chip on a 5 V supply. Each input has its own source so a test can clock it.
struct QAChip {
    var bench = QABench()
    let simulator = CircuitSimulator()
    private(set) var snapshot = SimulationSnapshot.empty

    init(_ typeID: String, inputs: [String], power: String = "vcc", common: String = "gnd") {
        bench.add(typeID, "U1")
        bench.supply("VCC", 5)
        bench.ground()
        bench.connect("VCC.neg", "GND1.gnd", "U1.\(common)")
        bench.connect("VCC.pos", "U1.\(power)")
        for input in inputs {
            bench.supply("IN_\(input)", 0, ohms: 10)
            bench.connect("IN_\(input).neg", "GND1.gnd")
            bench.connect("IN_\(input).pos", "U1.\(input)")
        }
    }

    mutating func set(_ values: [String: Bool]) {
        for (input, isHigh) in values {
            bench.set("IN_\(input)", "voltage", .double(isHigh ? 5 : 0))
        }
        for _ in 0..<3 {
            snapshot = simulator.step(document: bench.document, dt: 1e-4)
        }
    }

    /// Raises then lowers `pin`: one full clock pulse.
    mutating func pulse(_ pin: String) {
        set([pin: true])
        set([pin: false])
    }

    func output(_ pin: String) -> Bool? {
        let volts = bench.voltage("U1.\(pin)", in: snapshot)
        if volts > 3.5 {
            return true
        }
        return volts < 1.5 ? false : nil
    }
}

struct QAGateCase: Sendable, CustomTestStringConvertible {
    let typeID: String
    let inputs: [String]
    let output: String
    let levels: [Bool]
    let expected: Bool

    var testDescription: String {
        "\(typeID) \(output) inputs \(levels.map { $0 ? 1 : 0 })"
    }

    static let all: [QAGateCase] = {
        let two: [(String, @Sendable (Bool, Bool) -> Bool)] = [
            ("ic_74hc00", { !($0 && $1) }),
            ("ic_74hc02", { !($0 || $1) }),
            ("ic_74hc08", { $0 && $1 }),
            ("ic_74hc32", { $0 || $1 }),
            ("ic_74hc86", { $0 != $1 })
        ]
        var cases: [QAGateCase] = []
        for (typeID, truth) in two {
            for gate in 1...4 {
                for bits in 0..<4 {
                    let a = bits & 2 != 0
                    let b = bits & 1 != 0
                    cases.append(QAGateCase(typeID: typeID, inputs: ["\(gate)a", "\(gate)b"], output: "\(gate)y", levels: [a, b], expected: truth(a, b)))
                }
            }
        }
        for typeID in ["ic_74hc04", "ic_74hc14"] {
            for gate in 1...6 {
                for a in [false, true] {
                    cases.append(QAGateCase(typeID: typeID, inputs: ["\(gate)a"], output: "\(gate)y", levels: [a], expected: !a))
                }
            }
        }
        return cases
    }()
}

@Suite("QA: logic gate truth tables")
struct QAGateTruthTests {
    @Test(arguments: QAGateCase.all)
    func gateMatchesDatasheet(row: QAGateCase) {
        var chip = QAChip(row.typeID, inputs: row.inputs)
        chip.set(Dictionary(uniqueKeysWithValues: zip(row.inputs, row.levels)))
        #expect(chip.output(row.output) == row.expected)
        #expect(chip.snapshot.isConverged)
    }

    @Test(arguments: ["ic_74hc00", "ic_74hc02", "ic_74hc04", "ic_74hc08", "ic_74hc14", "ic_74hc32", "ic_74hc86"])
    func unpoweredChipDrivesNothing(typeID: String) {
        var bench = QABench()
        bench.add(typeID, "U1")
        bench.resistor("RL", 10_000)
        bench.ground()
        bench.connect("U1.1y", "RL.a")
        bench.connect("RL.b", "GND1.gnd", "U1.gnd")
        let snapshot = bench.solve()
        #expect(abs(bench.voltage("RL.a", in: snapshot)) < 0.05)
    }
}

@Suite("QA: sequential and decoder chips")
struct QASequentialLogicTests {
    @Test(arguments: [1, 2])
    func dFlipFlopCapturesOnlyOnTheRisingEdge(half: Int) {
        let pins = ["\(half)d", "\(half)clk", "\(half)set", "\(half)rst"]
        var chip = QAChip("ic_74hc74", inputs: pins)
        chip.set(["\(half)set": true, "\(half)rst": true])
        chip.set(["\(half)d": true])
        #expect(chip.output("\(half)q") == false, "D alone must not change Q")
        chip.set(["\(half)clk": true])
        #expect(chip.output("\(half)q") == true)
        #expect(chip.output("\(half)nq") == false)
        chip.set(["\(half)d": false])
        #expect(chip.output("\(half)q") == true, "Q must hold while the clock stays high")
        chip.set(["\(half)clk": false])
        #expect(chip.output("\(half)q") == true, "the falling edge must not capture")
        chip.set(["\(half)clk": true])
        #expect(chip.output("\(half)q") == false)
    }

    @Test(arguments: [1, 2])
    func dFlipFlopSetAndResetOverrideTheClock(half: Int) {
        var chip = QAChip("ic_74hc74", inputs: ["\(half)d", "\(half)clk", "\(half)set", "\(half)rst"])
        chip.set(["\(half)set": false, "\(half)rst": true])
        #expect(chip.output("\(half)q") == true)
        chip.set(["\(half)set": true, "\(half)rst": false])
        #expect(chip.output("\(half)q") == false)
        chip.set(["\(half)set": false, "\(half)rst": false])
        #expect(chip.output("\(half)q") == true)
        #expect(chip.output("\(half)nq") == true)
    }

    @Test(arguments: [0x00, 0x01, 0x80, 0x5A, 0xA5, 0x3C, 0xC3, 0xFF])
    func shiftRegisterShiftsAByteOutToItsLatch(byte: Int) {
        var chip = QAChip("ic_74hc595", inputs: ["ser", "srclk", "rclk", "srclr", "oe"])
        chip.set(["srclr": true])
        for bit in (0..<8).reversed() {
            chip.set(["ser": byte & (1 << bit) != 0])
            chip.pulse("srclk")
        }
        chip.pulse("rclk")
        for bit in 0..<8 {
            #expect(chip.output("q\(bit)") == (byte & (1 << bit) != 0), "Q\(bit) of \(byte)")
        }
        #expect(chip.output("q7s") == (byte & 0x80 != 0))
    }

    @Test func shiftRegisterOutputsDoNotMoveUntilLatched() {
        var chip = QAChip("ic_74hc595", inputs: ["ser", "srclk", "rclk", "srclr", "oe"])
        chip.set(["srclr": true, "ser": true])
        chip.pulse("srclk")
        #expect(chip.output("q0") == false)
        chip.pulse("rclk")
        #expect(chip.output("q0") == true)
    }

    @Test func shiftRegisterOutputEnableFloatsTheOutputs() {
        var chip = QAChip("ic_74hc595", inputs: ["ser", "srclk", "rclk", "srclr", "oe"])
        chip.set(["srclr": true, "ser": true])
        chip.pulse("srclk")
        chip.pulse("rclk")
        chip.set(["oe": true])
        #expect(chip.output("q0") != true)
    }

    @Test func counterCountsThroughSixteenStatesAndRaisesCarry() {
        var chip = QAChip("ic_74hc161", inputs: ["clk", "clr", "load", "en", "ent"])
        chip.set(["clr": true, "load": true, "en": true, "ent": true])
        for expected in 1...16 {
            chip.pulse("clk")
            let value = (0..<4).reduce(0) { $0 | (chip.output("q\($1)") == true ? 1 << $1 : 0) }
            #expect(value == expected % 16)
            #expect(chip.output("rco") == (expected % 16 == 15))
        }
    }

    @Test(arguments: [0, 1, 5, 9, 10, 15])
    func counterLoadsItsDataInputs(value: Int) {
        var chip = QAChip("ic_74hc161", inputs: ["clk", "clr", "load", "en", "ent", "d0", "d1", "d2", "d3"])
        chip.set(["clr": true, "load": false])
        chip.set(Dictionary(uniqueKeysWithValues: (0..<4).map { ("d\($0)", value & (1 << $0) != 0) }))
        chip.pulse("clk")
        let loaded = (0..<4).reduce(0) { $0 | (chip.output("q\($1)") == true ? 1 << $1 : 0) }
        #expect(loaded == value)
    }

    @Test(arguments: 0..<8)
    func lineDecoderPullsOnlyTheAddressedOutputLow(address: Int) {
        var chip = QAChip("ic_74hc138", inputs: ["a0", "a1", "a2", "e1", "e2", "e3"])
        chip.set(["e3": true, "a0": address & 1 != 0, "a1": address & 2 != 0, "a2": address & 4 != 0])
        for index in 0..<8 {
            #expect(chip.output("y\(index)") == (index != address))
        }
    }

    @Test(arguments: 0..<16)
    func bcdDecoderShowsDigitsAndBlanksAboveNine(value: Int) {
        let digits = ["abcdef", "bc", "abdeg", "abcdg", "bcfg", "acdfg", "cdefg", "abc", "abcdefg", "abcfg"]
        var chip = QAChip("ic_cd4511", inputs: ["in_a", "in_b", "in_c", "in_d", "lt", "bl", "le"])
        chip.set([
            "lt": true,
            "bl": true,
            "in_a": value & 1 != 0,
            "in_b": value & 2 != 0,
            "in_c": value & 4 != 0,
            "in_d": value & 8 != 0
        ])
        let expected = value < 10 ? digits[value] : ""
        for segment in "abcdefg" {
            #expect(chip.output(String(segment)) == expected.contains(segment), "segment \(segment) for \(value)")
        }
    }

    @Test func decadeCounterStepsOneHotThroughTenOutputs() {
        var chip = QAChip("ic_cd4017", inputs: ["clk", "en", "rst"])
        chip.set([:])
        for step in 1...20 {
            chip.pulse("clk")
            for index in 0..<10 {
                #expect(chip.output("q\(index)") == (index == step % 10), "Q\(index) after \(step) pulses")
            }
        }
    }

    @Test func decadeCounterResetAndInhibit() {
        var chip = QAChip("ic_cd4017", inputs: ["clk", "en", "rst"])
        chip.set([:])
        chip.pulse("clk")
        chip.pulse("clk")
        chip.set(["en": true])
        chip.pulse("clk")
        #expect(chip.output("q2") == true, "clock inhibit must hold the count")
        chip.set(["rst": true])
        #expect(chip.output("q0") == true)
    }

    @Test(arguments: [1, 2])
    func jkFlipFlopTogglesOnFallingEdges(half: Int) {
        var chip = QAChip("ic_74hc73", inputs: ["\(half)j", "\(half)k", "\(half)clk", "\(half)clr"])
        chip.set(["\(half)clr": true, "\(half)j": true, "\(half)k": true])
        chip.set(["\(half)clk": true])
        #expect(chip.output("\(half)q") == false)
        chip.set(["\(half)clk": false])
        #expect(chip.output("\(half)q") == true)
        chip.pulse("\(half)clk")
        #expect(chip.output("\(half)q") == false)
        chip.pulse("\(half)clk")
        chip.set(["\(half)clr": false])
        #expect(chip.output("\(half)q") == false)
        #expect(chip.output("\(half)nq") == true)
    }
}

struct QAMuxCase: Sendable {
    let typeID: String
    let channel: Int

    static let all: [QAMuxCase] = ["ic_74hc4051", "ic_cd4051", "analog_mux_cd4051"].flatMap { typeID in
        (0..<8).map { QAMuxCase(typeID: typeID, channel: $0) }
    }
}

@Suite("QA: analog multiplexers and DAC")
struct QAMuxAndDACTests {
    @Test(arguments: QAMuxCase.all)
    func multiplexerConnectsOnlyTheSelectedChannel(row: QAMuxCase) {
        var chip = QAChip(row.typeID, inputs: ["s0", "s1", "s2", "en", "z"])
        chip.bench.ground("GND2")
        chip.bench.connect("GND2.gnd", "U1.vee")
        for index in 0..<8 {
            chip.bench.resistor("R\(index)", 100_000)
            chip.bench.connect("R\(index).a", "U1.y\(index)")
            chip.bench.connect("R\(index).b", "GND1.gnd")
        }
        chip.set(["z": true, "s0": row.channel & 1 != 0, "s1": row.channel & 2 != 0, "s2": row.channel & 4 != 0])
        for index in 0..<8 {
            let volts = chip.bench.voltage("U1.y\(index)", in: chip.snapshot)
            if index == row.channel {
                #expect(volts > 4.9)
            } else {
                #expect(volts < 0.1, "channel \(index) leaks \(volts) V")
            }
        }
    }

    @Test(arguments: [0, 1, 2, 4, 8, 16, 32, 64, 128, 170, 255])
    func eightBitDACOutputsItsFraction(code: Int) {
        var chip = QAChip("ic_dac8", inputs: (0..<8).map { "d\($0)" } + ["vref"])
        var levels = Dictionary(uniqueKeysWithValues: (0..<8).map { ("d\($0)", code & (1 << $0) != 0) })
        levels["vref"] = true
        chip.set(levels)
        let volts = chip.bench.voltage("U1.out", in: chip.snapshot)
        #expect(abs(volts - 5 * Double(code) / 256) < 0.03, "code \(code) gave \(volts) V")
    }
}
