import Foundation
import CircuitCore

enum DigitalLogicSimulationModels {
    static let all: [ComponentSimulationModel] = [
        LogicGateModel(modelID: "ic_74hc08", operation: .and, gates: quadGates),
        LogicGateModel(modelID: "ic_74hc32", operation: .or, gates: quadGates),
        LogicGateModel(modelID: "ic_74hc86", operation: .xor, gates: quadGates),
        LogicGateModel(modelID: "ic_74hc02", operation: .nor, gates: quadGates),
        DualFlipFlopModel(),
        ShiftRegisterModel(),
        BinaryCounterModel(),
        LineDecoderModel(),
        SevenSegmentDecoderModel(),
        CharacterLCDModel(),
        LogicProbeModel(),
        ClockGeneratorModel()
    ]

    private static let quadGates = (1...4).map {
        LogicGate(inputs: ["\($0)a", "\($0)b"], output: "\($0)y")
    }
}

// MARK: - Chip helpers

private let minimumSupply = 2.0
private let outputResistance = 50.0

private func isPowered(_ c: StampContext) -> Bool {
    c.voltage("vcc", "gnd") >= minimumSupply
}

private func isHigh(_ c: StampContext, _ pin: String) -> Bool {
    c.voltage(pin, "gnd") > c.voltage("vcc", "gnd") / 2
}

/// A control input that reads as `idle` while nothing is wired to it.
private func control(_ c: StampContext, _ pin: String, idle: Bool) -> Bool {
    c.isConnected(pin) ? isHigh(c, pin) : idle
}

private func drive(_ c: inout StampContext, _ pin: String, _ isOn: Bool) {
    guard isPowered(c) else {
        return
    }
    c.resistor(pin, isOn ? "vcc" : "gnd", outputResistance)
}

private func chipTelemetry(_ c: StampContext, outputs: [String]) -> ComponentTelemetry {
    var t = ComponentTelemetry(voltageDrop: c.voltage("vcc", "gnd"), isActive: isPowered(c))
    for output in outputs {
        let delivered = -c.pinCurrent(output)
        if delivered > 0 {
            t.current += delivered
            t.power += delivered * max(c.voltage(output, "gnd"), 0)
        }
        t.isOvercurrent = t.isOvercurrent || abs(delivered) > 0.025
    }
    return t
}

/// Records the clock level and reports whether it rose since the last converged solution.
/// Sequential parts call this from `postSolve`, so every part sees the values from before the edge.
private func risingEdge(_ c: inout StampContext, _ pin: String, key: String) -> Bool {
    let level: Double = isHigh(c, pin) ? 1 : 0
    let previous = c.state[key] ?? level
    c.state[key] = level
    return !c.isInitialising && previous == 0 && level == 1
}

/// Stores a new register value and reports whether it changed.
private func store(_ c: inout StampContext, _ key: String, _ value: Int) -> Bool {
    let new = Double(value)
    guard (c.state[key] ?? 0) != new else {
        return false
    }
    c.state[key] = new
    return true
}

private func register(_ c: StampContext, _ key: String) -> Int {
    Int(c.state[key] ?? 0)
}

// MARK: - Sequential logic

/// 74HC74: two D flip-flops with active-low SET and RST.
struct DualFlipFlopModel: ComponentSimulationModel {
    var propagationDelay: Double? { 15e-9 }
    let modelID = "ic_74hc74"

    private func outputs(_ c: StampContext, _ n: Int) -> (q: Bool, nq: Bool) {
        let set = !control(c, "\(n)set", idle: true)
        let reset = !control(c, "\(n)rst", idle: true)
        // With both asserted the real part drives Q and Q̄ high.
        if set || reset {
            return (set, reset)
        }
        let q = register(c, "q\(n)") == 1
        return (q, !q)
    }

    func stamp(_ c: inout StampContext) {
        for n in 1...2 {
            let out = outputs(c, n)
            drive(&c, "\(n)q", out.q)
            drive(&c, "\(n)nq", out.nq)
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard isPowered(c) else {
            return false
        }
        var changed = false
        for n in 1...2 {
            let clocked = risingEdge(&c, "\(n)clk", key: "clk\(n)")
            var q = register(c, "q\(n)")
            if !control(c, "\(n)rst", idle: true) {
                q = 0
            } else if !control(c, "\(n)set", idle: true) {
                q = 1
            } else if clocked {
                q = isHigh(c, "\(n)d") ? 1 : 0
            }
            changed = store(&c, "q\(n)", q) || changed
        }
        return changed
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        chipTelemetry(c, outputs: ["1q", "1nq", "2q", "2nq"])
    }
}

/// 74HC595: SRCLK shifts SER in, RCLK copies the shift register to the outputs.
struct ShiftRegisterModel: ComponentSimulationModel {
    var propagationDelay: Double? { 15e-9 }
    let modelID = "ic_74hc595"
    private static let outputs = (0...7).map { "q\($0)" }

    func stamp(_ c: inout StampContext) {
        // OE is active low; a disabled output floats.
        if !control(c, "oe", idle: false) {
            let latch = register(c, "latch")
            for (bit, pin) in Self.outputs.enumerated() {
                drive(&c, pin, latch & (1 << bit) != 0)
            }
        }
        drive(&c, "q7s", register(c, "shift") & 0x80 != 0)
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard isPowered(c) else {
            return false
        }
        let shifts = risingEdge(&c, "srclk", key: "srclkLevel")
        let latches = risingEdge(&c, "rclk", key: "rclkLevel")
        let shift = register(c, "shift")
        var next = shift
        if !control(c, "srclr", idle: true) {
            next = 0
        } else if shifts {
            next = ((shift << 1) | (isHigh(c, "ser") ? 1 : 0)) & 0xFF
        }
        var changed = false
        // Clocked together, the output latch takes the value from before the shift.
        if latches {
            changed = store(&c, "latch", shift)
        }
        return store(&c, "shift", next) || changed
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        chipTelemetry(c, outputs: Self.outputs + ["q7s"])
    }
}

/// 74HC161: synchronous count and load, asynchronous clear.
struct BinaryCounterModel: ComponentSimulationModel {
    var propagationDelay: Double? { 15e-9 }
    let modelID = "ic_74hc161"
    private static let outputs = ["q0", "q1", "q2", "q3"]

    private func count(_ c: StampContext) -> Int {
        control(c, "clr", idle: true) ? register(c, "count") : 0
    }

    func stamp(_ c: inout StampContext) {
        let value = count(c)
        for (bit, pin) in Self.outputs.enumerated() {
            drive(&c, pin, value & (1 << bit) != 0)
        }
        drive(&c, "rco", value == 15 && control(c, "ent", idle: true))
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard isPowered(c) else {
            return false
        }
        let clocked = risingEdge(&c, "clk", key: "clkLevel")
        var value = register(c, "count")
        if !control(c, "clr", idle: true) {
            value = 0
        } else if clocked {
            if !control(c, "load", idle: true) {
                value = (0...3).reduce(0) { $0 | (isHigh(c, "d\($1)") ? 1 << $1 : 0) }
            } else if control(c, "en", idle: true) && control(c, "ent", idle: true) {
                value = (value + 1) & 0xF
            }
        }
        return store(&c, "count", value)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        chipTelemetry(c, outputs: Self.outputs + ["rco"])
    }
}

// MARK: - Decoders

/// 74HC138: the addressed output goes low while E1 and E2 are low and E3 is high.
struct LineDecoderModel: ComponentSimulationModel {
    let modelID = "ic_74hc138"
    private static let outputs = (0...7).map { "y\($0)" }

    func stamp(_ c: inout StampContext) {
        let enabled = !control(c, "e1", idle: false)
            && !control(c, "e2", idle: false)
            && control(c, "e3", idle: true)
        let address = (0...2).reduce(0) { $0 | (isHigh(c, "a\($1)") ? 1 << $1 : 0) }
        for (index, pin) in Self.outputs.enumerated() {
            drive(&c, pin, !(enabled && index == address))
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        chipTelemetry(c, outputs: Self.outputs)
    }
}

/// CD4511: LT lights every segment, BL blanks them, and LE holds the current digit.
struct SevenSegmentDecoderModel: ComponentSimulationModel {
    let modelID = "ic_cd4511"
    private static let segments = ["a", "b", "c", "d", "e", "f", "g"]
    private static let digits = [
        "abcdef", "bc", "abdeg", "abcdg", "bcfg",
        "acdfg", "cdefg", "abc", "abcdefg", "abcfg"
    ]

    private func input(_ c: StampContext) -> Int {
        ["in_a", "in_b", "in_c", "in_d"].enumerated().reduce(0) {
            $0 | (isHigh(c, $1.element) ? 1 << $1.offset : 0)
        }
    }

    private func lit(_ c: StampContext) -> String {
        if !control(c, "lt", idle: true) {
            return "abcdefg"
        }
        if !control(c, "bl", idle: true) {
            return ""
        }
        let value = control(c, "le", idle: false) ? register(c, "held") : input(c)
        return value < Self.digits.count ? Self.digits[value] : ""
    }

    func stamp(_ c: inout StampContext) {
        let on = lit(c)
        for segment in Self.segments {
            drive(&c, segment, on.contains(segment))
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard isPowered(c), !control(c, "le", idle: false) else {
            return false
        }
        // Remembered while LE is low; only LE going high makes it matter.
        _ = store(&c, "held", input(c))
        return false
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        chipTelemetry(c, outputs: Self.segments)
    }
}

// MARK: - Display, probe & clock

/// The text comes from the part's properties; the parallel bus is not emulated.
struct CharacterLCDModel: ComponentSimulationModel {
    let modelID = "lcd_1602"
    private static let minimumSupply = 3.0

    func stamp(_ c: inout StampContext) {
        c.resistor("vdd", "vss", 2_500)
        for pin in ["rs", "rw", "e", "d4", "d5", "d6", "d7"] {
            c.resistor(pin, "vss", 1e6)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("vdd", "vss")
        let i = c.pinCurrent("vdd")
        var t = ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i))
        t.isActive = v >= Self.minimumSupply
        t.isOvercurrent = v > 5.5
        return t
    }
}

/// A very weak bias to 1.4 V, so an undriven pin reads as floating.
struct LogicProbeModel: ComponentSimulationModel {
    let modelID = "logic_probe"
    private static let highThreshold = 2.0
    private static let lowThreshold = 0.8
    private static let pulseWindow = 1.0

    func stamp(_ c: inout StampContext) {
        c.sourceToReference("in", volts: 1.4, ohms: 100e6)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("in")
        var level: LogicLevel = v > Self.highThreshold ? .high : (v < Self.lowThreshold ? .low : .floating)
        if level != .floating && !c.isDC {
            let value: Double = level == .high ? 1 : 0
            if let last = c.state["level"], last != value {
                c.state["previousEdge"] = c.state["edge"] ?? -.infinity
                c.state["edge"] = c.time
            }
            c.state["level"] = value
            let edge = c.state["edge"] ?? -.infinity
            let previousEdge = c.state["previousEdge"] ?? -.infinity
            // Two edges close together, and still recent, make a pulse train.
            if edge - previousEdge <= Self.pulseWindow && c.time - edge <= Self.pulseWindow {
                level = .pulse
            }
        }
        var t = ComponentTelemetry(voltageDrop: v, isActive: c.isConnected("in"))
        t.logicLevel = level
        return t
    }
}

/// Square wave that starts high at the beginning of every period.
struct ClockGeneratorModel: ComponentSimulationModel {
    let modelID = "clock_generator"
    var isPowerSource: Bool { true }

    func referencePinID(_ descriptor: ComponentDescriptor) -> String? {
        "gnd"
    }

    private func output(_ c: StampContext) -> Double {
        let cycles = c.time * max(c.double("frequencyHz", 1), 0)
        // The epsilon keeps accumulated time steps from landing just short of a boundary.
        let phase = (cycles + 1e-9) - floor(cycles + 1e-9)
        let high = c.string("voltage", "5V") == "3.3V" ? 3.3 : 5.0
        return phase < min(max(c.double("dutyCycle", 0.5), 0), 1) ? high : 0
    }

    func maximumStep(_ c: StampContext) -> Double? {
        let frequency = c.double("frequencyHz", 1)
        return frequency > 0 ? 1 / (frequency * 4) : nil
    }

    func nextEvent(_ c: StampContext, after time: Double) -> Double? {
        let frequency = c.double("frequencyHz", 1)
        guard frequency > 0 else {
            return nil
        }
        return PeriodicEdges.next(after: time, frequency: frequency, duty: min(max(c.double("dutyCycle", 0.5), 0), 1))
    }

    func stamp(_ c: inout StampContext) {
        c.source("out", "gnd", volts: output(c), ohms: 50)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out", "gnd")
        let i = -c.pinCurrent("out")
        return ComponentTelemetry(voltageDrop: v, current: i, power: v * i, isOvercurrent: abs(i) > 0.05, isActive: v > 1)
    }
}
