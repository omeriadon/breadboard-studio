import Foundation
import CircuitCore

enum ExpansionSimulationModels {
    static let all: [ComponentSimulationModel] = [
        DevelopmentBoardModel(modelID: "arduino_uno", logicVoltage: 5.0, pinCurrentLimit: 0.04),
        DevelopmentBoardModel(modelID: "esp32_devkit", logicVoltage: 3.3, pinCurrentLimit: 0.04),
        PhotoresistorModel(),
        ThermistorModel(),
        RelayModel(),
        ServoModel(),
        LogicGateModel(modelID: "ic_74hc00", gates: [
            LogicGate(inputs: ["1a", "1b"], output: "1y"),
            LogicGate(inputs: ["2a", "2b"], output: "2y"),
            LogicGate(inputs: ["3a", "3b"], output: "3y"),
            LogicGate(inputs: ["4a", "4b"], output: "4y")
        ]),
        LogicGateModel(modelID: "ic_74hc04", gates: (1...6).map {
            LogicGate(inputs: ["\($0)a"], output: "\($0)y")
        })
    ]
}

private func resistiveTelemetry(_ c: StampContext, _ a: String, _ b: String) -> ComponentTelemetry {
    let v = c.voltage(a, b)
    let i = c.pinCurrent(a)
    return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: abs(i) > 1e-6)
}

// MARK: - Boards

/// Supply rails plus GPIO pins that drive HIGH, LOW or a 1 Hz BLINK, or float as inputs.
struct DevelopmentBoardModel: ComponentSimulationModel {
    let modelID: String
    let logicVoltage: Double
    let pinCurrentLimit: Double
    var isPowerSource: Bool { true }

    private func pins(_ d: ComponentDescriptor, _ role: PinRole, label: String? = nil) -> [String] {
        d.pins.filter { $0.role == role && (label == nil || $0.label == label) }.map(\.id)
    }

    private func rail3V3(_ d: ComponentDescriptor) -> [String] {
        pins(d, .powerPositive, label: "3V3")
    }

    private func rail5V(_ d: ComponentDescriptor) -> [String] {
        pins(d, .powerPositive, label: "5V")
    }

    func internalPinGroups(_ d: ComponentDescriptor) -> [[String]] {
        [pins(d, .ground), rail3V3(d), rail5V(d)]
    }

    func referencePinID(_ d: ComponentDescriptor) -> String? {
        pins(d, .ground).first
    }

    func nextEvent(_ c: StampContext, after time: Double) -> Double? {
        BoardScriptEngine.nextEvent(c, pins: pins(c.descriptor, .gpio), after: time)
    }

    func stamp(_ c: inout StampContext) {
        guard let ground = pins(c.descriptor, .ground).first else {
            return
        }
        let powered = c.bool("powered", true)
        if powered {
            if let pin = rail3V3(c.descriptor).first {
                c.source(pin, ground, volts: 3.3, ohms: 0.1)
            }
            if let pin = rail5V(c.descriptor).first {
                c.source(pin, ground, volts: 5.0, ohms: 0.1)
            }
        }
        if powered && BoardScriptEngine.drive(&c, ground: ground, logicVoltage: logicVoltage) {
            return
        }
        for gpio in pins(c.descriptor, .gpio) {
            let mode = powered ? c.string("mode_\(gpio)", "LOW") : "INPUT"
            switch mode {
            case "HIGH":
                c.source(gpio, ground, volts: logicVoltage, ohms: 33)
            case "BLINK":
                let isHigh = c.time - floor(c.time) < 0.5
                c.source(gpio, ground, volts: isHigh ? logicVoltage : 0, ohms: 33)
            case "INPUT":
                c.resistor(gpio, ground, 1e6)
            default:
                c.source(gpio, ground, volts: 0, ohms: 33)
            }
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry()
        guard let ground = pins(c.descriptor, .ground).first else {
            return t
        }
        t.isActive = c.bool("powered", true)
        let rails = [rail3V3(c.descriptor).first, rail5V(c.descriptor).first].compactMap { $0 }
        for pin in rails + pins(c.descriptor, .gpio) {
            let delivered = -c.pinCurrent(pin)
            guard delivered > 0 else {
                continue
            }
            t.current += delivered
            t.power += delivered * max(c.voltage(pin, ground), 0)
        }
        t.isOvercurrent = pins(c.descriptor, .gpio).contains { abs(c.pinCurrent($0)) > pinCurrentLimit }
        t.voltageDrop = rails.last.map { c.voltage($0, ground) } ?? 0
        return t
    }

    func problems(_ c: StampContext) -> [String] {
        BoardScriptEngine.problems(in: BoardScriptEngine.source(c), descriptor: c.descriptor)
    }
}

// MARK: - Sensors

struct PhotoresistorModel: ComponentSimulationModel {
    let modelID = "photoresistor"

    func stamp(_ c: inout StampContext) {
        c.resistor("a", "b", SensorMath.photoresistance(
            lightLevel: c.double("lightLevel", 0.5),
            dark: c.double("darkResistance", 100_000),
            bright: c.double("brightResistance", 500)
        ))
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        resistiveTelemetry(c, "a", "b")
    }
}

struct ThermistorModel: ComponentSimulationModel {
    let modelID = "thermistor"

    func stamp(_ c: inout StampContext) {
        c.resistor("a", "b", SensorMath.thermistorResistance(
            celsius: c.double("temperature", 25),
            nominal: c.double("nominalResistance", 10_000),
            beta: c.double("beta", 3_950)
        ))
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        resistiveTelemetry(c, "a", "b")
    }
}

// MARK: - Actuators

/// The coil pulls COM from NC to NO when the voltage across it, in either direction, exceeds the threshold.
struct RelayModel: ComponentSimulationModel {
    let modelID = "relay_spdt"
    private static let closed = 0.05
    private static let open = 100e6

    func stamp(_ c: inout StampContext) {
        let energized = abs(c.voltage("coil1", "coil2")) > c.double("pullInVoltage", 3)
        if (c.state["on"] == 1) != energized {
            c.requireIteration()
        }
        c.state["on"] = energized ? 1 : 0
        c.resistor("coil1", "coil2", c.double("coilResistance", 70))
        c.resistor("com", "no", energized ? Self.closed : Self.open)
        c.resistor("com", "nc", energized ? Self.open : Self.closed)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = resistiveTelemetry(c, "coil1", "coil2")
        t.isActive = c.state["on"] == 1
        return t
    }
}

/// The solver steps far too coarsely for servo pulses, so the angle follows the
/// signal's DC level: 0 V is 0° and the supply voltage is full travel.
struct ServoModel: ComponentSimulationModel {
    let modelID = "servo_motor"
    private static let minimumSupply = 4.0

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 1_000)
        c.resistor("signal", "gnd", 1e6)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let supply = c.voltage("vcc", "gnd")
        var t = resistiveTelemetry(c, "vcc", "gnd")
        t.isActive = supply >= Self.minimumSupply
        // An unpowered or undriven servo holds its last position.
        if t.isActive && c.isConnected("signal") {
            let instant = min(max(c.voltage("signal", "gnd") / supply, 0), 1)
            // A 20 ms low-pass turns a PWM signal into the level the motor follows.
            let last = c.state["level"] ?? instant
            let level = c.isDC ? instant : last + (instant - last) * (1 - exp(-c.dt / 0.02))
            c.state["level"] = level
            c.state["angle"] = level * c.double("maxAngle", 180)
        }
        t.servoAngle = c.state["angle"] ?? 0
        return t
    }
}

// MARK: - 74HC Logic

struct LogicGate: Sendable {
    let inputs: [String]
    let output: String
}

enum GateOperation: Sendable {
    /// With a single input this is an inverter.
    case nand
    case and
    case or
    case nor
    case xor

    func output(_ inputs: [Bool]) -> Bool {
        switch self {
        case .nand:
            return !inputs.allSatisfy { $0 }
        case .and:
            return inputs.allSatisfy { $0 }
        case .or:
            return inputs.contains(true)
        case .nor:
            return !inputs.contains(true)
        case .xor:
            return inputs.filter { $0 }.count % 2 == 1
        }
    }
}

/// Combinational gates of one kind in a single package.
struct LogicGateModel: ComponentSimulationModel {
    let modelID: String
    var operation: GateOperation = .nand
    let gates: [LogicGate]
    private static let minimumSupply = 2.0
    private static let outputResistance = 50.0
    var propagationDelay: Double? { 8e-9 }

    func stamp(_ c: inout StampContext) {
        guard c.voltage("vcc", "gnd") >= Self.minimumSupply else {
            return
        }
        for gate in gates {
            let isHigh = c.state[gate.output] == 1
            c.resistor(gate.output, isHigh ? "vcc" : "gnd", Self.outputResistance)
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        let supply = c.voltage("vcc", "gnd")
        guard supply >= Self.minimumSupply else {
            return false
        }
        // One gate flips per delta cycle, so cross-coupled gates settle into a latch.
        for gate in gates {
            let inputs = gate.inputs.map { c.voltage($0, "gnd") > supply / 2 }
            let wanted = operation.output(inputs) ? 1.0 : 0.0
            if wanted != (c.state[gate.output] ?? 0) {
                c.state[gate.output] = wanted
                return true
            }
        }
        return false
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let supply = c.voltage("vcc", "gnd")
        var t = ComponentTelemetry(voltageDrop: supply, isActive: supply >= Self.minimumSupply)
        for gate in gates {
            let delivered = -c.pinCurrent(gate.output)
            if delivered > 0 {
                t.current += delivered
                t.power += delivered * max(c.voltage(gate.output, "gnd"), 0)
            }
            t.isOvercurrent = t.isOvercurrent || abs(delivered) > 0.025
        }
        return t
    }
}
