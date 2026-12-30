import Foundation
import CircuitCore

enum MegaSimulationModels {
    static let all: [ComponentSimulationModel] = [
        LinearRegulatorModel(modelID: "regulator_lm7805", outputVoltage: 5.0, dropout: 2.0, currentLimit: 1.5),
        LinearRegulatorModel(modelID: "regulator_ams1117_33", outputVoltage: 3.3, dropout: 1.0, currentLimit: 1.0),
        LiPoPackModel(),
        SolarCellModel(),
        RotaryEncoderModel(),
        JoystickModel(),
        PIRSensorModel(),
        UltrasonicSensorModel(),
        TMP36Model(),
        HallSensorModel(),
        LEDBarGraphModel(),
        NeoPixelStripModel(),
        OLEDModel(),
        StepperMotorModel(),
        SpeakerModel(),
        MotorDriverModel(),
        OptocouplerModel(),
        LevelShifterModel(),
        CrystalModel()
    ]
}

private let openResistance = 100e6

private func unit(_ value: Double) -> Double {
    min(max(value, 0), 1)
}

private func twoTerminalReading(_ c: StampContext, _ a: String, _ b: String) -> ComponentTelemetry {
    let v = c.voltage(a, b)
    let i = c.pinCurrent(a)
    return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: abs(i) > 1e-6)
}

/// Reading of a battery-like part, with power delivered to the circuit.
private func supplyReading(_ c: StampContext) -> ComponentTelemetry {
    let v = c.voltage("pos", "neg")
    let i = -c.pinCurrent("pos")
    return ComponentTelemetry(voltageDrop: v, current: i, power: v * i, isOvercurrent: abs(i) > 2, isActive: abs(i) > 1e-6)
}

/// Draws the current an output stage delivers from its supply pin, so the supply sees the load.
private func drawSupplyCurrent(_ c: inout StampContext, supply: String, ground: String, outputs: [String], key: String) {
    let delivered = outputs.reduce(0.0) { $0 + max(-c.pinCurrent($1), 0) }
    if abs(delivered - (c.state[key] ?? 0)) > 1e-6 {
        c.requireIteration()
    }
    c.state[key] = delivered
    c.current(from: supply, to: ground, delivered)
}

// MARK: - Power

/// Regulates to `outputVoltage`, following the input minus `dropout` below that. It never sinks current.
struct LinearRegulatorModel: ComponentSimulationModel {
    let modelID: String
    let outputVoltage: Double
    let dropout: Double
    let currentLimit: Double
    private static let quiescentResistance = 2_000.0
    private static let outputResistance = 0.05

    private func target(_ c: StampContext) -> Double {
        min(max(c.voltage("in", "gnd") - dropout, 0), outputVoltage)
    }

    func stamp(_ c: inout StampContext) {
        c.resistor("in", "gnd", Self.quiescentResistance)
        let wanted = target(c)
        let previous = c.state["target"] ?? 0
        let measured = c.voltage("out", "gnd")
        let wasSourcing = c.state["sourcing"] == 1
        let wasBlocked = c.state["blocked"] == 1
        // Something else holds OUT above the set point, so the pass transistor turns off.
        let isBlocked = wasBlocked ? measured > wanted : wasSourcing && measured > previous + 1e-4
        let isSourcing = !isBlocked && wanted > 0
        // The current the source really delivered in the last solution.
        let load = wasSourcing && isSourcing ? max(previous - measured, 0) / Self.outputResistance : 0

        if isBlocked != wasBlocked || isSourcing != wasSourcing
            || abs(wanted - previous) > 1e-6 || abs(load - (c.state["load"] ?? 0)) > 1e-6 {
            c.requireIteration()
        }
        c.state["blocked"] = isBlocked ? 1 : 0
        c.state["sourcing"] = isSourcing ? 1 : 0
        c.state["target"] = wanted
        c.state["load"] = load

        guard isSourcing && c.state["tsd"] != 1 else {
            c.resistor("out", "gnd", openResistance)
            return
        }
        c.source("out", "gnd", volts: wanted, ohms: Self.outputResistance)
        c.current(from: "in", to: "gnd", load)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let vin = c.voltage("in", "gnd")
        let vout = c.voltage("out", "gnd")
        let load = c.state["tsd"] == 1 ? 0 : c.state["load"] ?? 0
        var t = ComponentTelemetry(voltageDrop: vout, current: load)
        // Heat in the pass transistor: (Vin - Vout) × Iout.
        t.power = max(vin - vout, 0) * load
        t.isActive = vout > 0.5
        t.isOvercurrent = load > currentLimit
        return t
    }
}

struct LiPoPackModel: ComponentSimulationModel {
    let modelID = "lipo_pack"
    var isPowerSource: Bool { true }

    func referencePinID(_ descriptor: ComponentDescriptor) -> String? {
        "neg"
    }

    func stamp(_ c: inout StampContext) {
        let volts = MegaPartMath.lipoVoltage(cells: c.string("cells", "1S"))
        c.source("pos", "neg", volts: volts, ohms: 0.15 * volts / MegaPartMath.lipoCellVoltage)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        supplyReading(c)
    }
}

/// A panel whose open-circuit voltage scales with sunlight and whose resistance rises as it dims.
struct SolarCellModel: ComponentSimulationModel {
    let modelID = "solar_cell"
    var isPowerSource: Bool { true }

    func referencePinID(_ descriptor: ComponentDescriptor) -> String? {
        "neg"
    }

    func stamp(_ c: inout StampContext) {
        let sunlight = unit(c.double("sunlight", 0.8))
        let ohms = c.double("internalResistance", 20) / max(sunlight, 0.01)
        c.source("pos", "neg", volts: MegaPartMath.solarVoltage(sunlight: sunlight), ohms: ohms)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        supplyReading(c)
    }
}

// MARK: - Inputs

/// Open-drain contacts with on-module pull-ups. Each step advances the quadrature by a quarter cycle.
struct RotaryEncoderModel: ComponentSimulationModel {
    let modelID = "rotary_encoder"

    func stamp(_ c: inout StampContext) {
        let position = Int(c.double("position", 0).rounded())
        let phase = ((position % 4) + 4) % 4
        let closed = [
            "clk": phase == 1 || phase == 2,
            "dt": phase == 2 || phase == 3,
            "sw": c.bool("pressed", false)
        ]
        for pin in ["clk", "dt", "sw"] {
            c.resistor("vcc", pin, 10_000)
            c.resistor(pin, "gnd", closed[pin] == true ? 1.0 : openResistance)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let supply = c.voltage("vcc", "gnd")
        return ComponentTelemetry(voltageDrop: supply, isActive: supply > 2.0)
    }
}

struct JoystickModel: ComponentSimulationModel {
    let modelID = "joystick_2axis"
    private static let track = 10_000.0

    func stamp(_ c: inout StampContext) {
        for (pin, key) in [("vrx", "xAxis"), ("vry", "yAxis")] {
            let position = unit(c.double(key, 0.5))
            c.resistor("vcc", pin, max(Self.track * (1 - position), 1))
            c.resistor(pin, "gnd", max(Self.track * position, 1))
        }
        c.resistor("sw", "gnd", c.bool("pressed", false) ? 1.0 : openResistance)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let supply = c.voltage("vcc", "gnd")
        return ComponentTelemetry(voltageDrop: supply, current: c.pinCurrent("vcc"), isActive: supply > 1.0)
    }
}

struct PIRSensorModel: ComponentSimulationModel {
    let modelID = "sensor_pir"
    private static let minimumSupply = 3.0

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 10_000)
        let isPowered = c.voltage("vcc", "gnd") >= Self.minimumSupply
        let isHigh = isPowered && c.bool("motionDetected", false)
        c.source("out", "gnd", volts: isHigh ? 3.3 : 0, ohms: 100)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry(voltageDrop: c.voltage("out", "gnd"))
        t.isActive = c.voltage("vcc", "gnd") >= Self.minimumSupply && c.bool("motionDetected", false)
        return t
    }
}

/// The solver steps far too coarsely for microsecond echoes, so ECHO is high for as long as TRIG is.
struct UltrasonicSensorModel: ComponentSimulationModel {
    let modelID = "sensor_hcsr04"
    private static let minimumSupply = 4.5

    private func isEchoing(_ c: StampContext) -> Bool {
        c.voltage("vcc", "gnd") >= Self.minimumSupply && c.voltage("trig", "gnd") > 2.0
    }

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 330)
        c.resistor("trig", "gnd", 1e6)
        c.source("echo", "gnd", volts: isEchoing(c) ? c.voltage("vcc", "gnd") : 0, ohms: 100)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry(voltageDrop: c.voltage("vcc", "gnd"))
        t.isActive = isEchoing(c)
        return t
    }
}

struct TMP36Model: ComponentSimulationModel {
    let modelID = "sensor_tmp36"
    private static let minimumSupply = 2.7

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 100_000)
        let supply = c.voltage("vcc", "gnd")
        let isPowered = supply >= Self.minimumSupply
        let wanted = MegaPartMath.tmp36Voltage(celsius: c.double("temperatureC", 25))
        c.source("vout", "gnd", volts: isPowered ? min(max(wanted, 0), supply) : 0, ohms: 1)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry(voltageDrop: c.voltage("vout", "gnd"))
        t.isActive = c.voltage("vcc", "gnd") >= Self.minimumSupply
        return t
    }
}

/// Open-collector output with the module's pull-up resistor.
struct HallSensorModel: ComponentSimulationModel {
    let modelID = "sensor_hall"
    private static let minimumSupply = 3.0

    private func isSinking(_ c: StampContext) -> Bool {
        c.voltage("vcc", "gnd") >= Self.minimumSupply && c.bool("magnetPresent", false)
    }

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "out", 10_000)
        c.resistor("out", "gnd", isSinking(c) ? 10 : openResistance)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry(voltageDrop: c.voltage("out", "gnd"))
        t.isActive = isSinking(c)
        return t
    }
}

// MARK: - Displays & Actuators

struct LEDBarGraphModel: ComponentSimulationModel {
    let modelID = "led_bar_graph"

    func stamp(_ c: inout StampContext) {
        for index in 1...10 {
            Junction(forward: 2.0).stamp(&c, "a\(index)", "k\(index)", key: "vj\(index)")
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry()
        for index in 1...10 {
            let i = c.pinCurrent("a\(index)")
            let v = c.voltage("a\(index)", "k\(index)")
            t.segmentBrightness["\(index)"] = unit(i / 0.02)
            t.current += max(i, 0)
            t.power += abs(v * i)
            t.voltageDrop = max(t.voltageDrop, v)
            t.isOvercurrent = t.isOvercurrent || i > 0.03
            t.isActive = t.isActive || i > 1e-4
        }
        t.brightness = t.segmentBrightness.values.max() ?? 0
        return t
    }
}

/// Lights whenever it has 5 V; the data protocol is far faster than the solver, so DOUT mirrors DIN.
struct NeoPixelStripModel: ComponentSimulationModel {
    let modelID = "neopixel_strip"
    private static let minimumSupply = 4.5
    private static let maximumSupply = 5.5

    func stamp(_ c: inout StampContext) {
        // 1 mA idle per pixel, up to 20 mA more per pixel at full brightness.
        let current = 0.008 + 0.16 * unit(c.double("brightness", 0.5))
        c.resistor("vcc", "gnd", 5.0 / current)
        c.resistor("din", "gnd", 1e6)
        let supply = c.voltage("vcc", "gnd")
        let isHigh = supply >= Self.minimumSupply && c.voltage("din", "gnd") > supply / 2
        c.source("dout", "gnd", volts: isHigh ? supply : 0, ohms: 50)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminalReading(c, "vcc", "gnd")
        t.current = c.pinCurrent("vcc")
        t.isActive = t.voltageDrop >= Self.minimumSupply
        t.isOvercurrent = t.voltageDrop > Self.maximumSupply
        t.brightness = t.isActive ? unit(c.double("brightness", 0.5)) : 0
        return t
    }
}

struct OLEDModel: ComponentSimulationModel {
    let modelID = "oled_i2c"
    private static let minimumSupply = 3.0

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 250)
        c.resistor("vcc", "scl", 10_000)
        c.resistor("vcc", "sda", 10_000)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminalReading(c, "vcc", "gnd")
        t.isActive = t.voltageDrop >= Self.minimumSupply
        t.isOvercurrent = t.voltageDrop > 5.5
        return t
    }
}

/// `servoAngle` reports the direction of the energized coils: IN1 0°, IN2 90°, IN3 180°, IN4 270°.
struct StepperMotorModel: ComponentSimulationModel {
    let modelID = "stepper_28byj48"
    private static let coilResistance = 50.0
    private static let holdingCurrent = 0.02

    func stamp(_ c: inout StampContext) {
        for index in 1...4 {
            c.resistor("com", "in\(index)", Self.coilResistance)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry()
        var x = 0.0
        var y = 0.0
        for index in 1...4 {
            let i = -c.pinCurrent("in\(index)")
            t.power += abs(i * c.voltage("com", "in\(index)"))
            t.current += abs(i)
            guard abs(i) > Self.holdingCurrent else {
                continue
            }
            let angle = Double(index - 1) * .pi / 2
            x += cos(angle)
            y += sin(angle)
            t.isActive = true
        }
        if hypot(x, y) > 0.5 {
            let degrees = atan2(y, x) * 180 / .pi
            c.state["angle"] = degrees < -0.5 ? degrees + 360 : max(degrees, 0)
        }
        t.servoAngle = c.state["angle"] ?? 0
        t.voltageDrop = (1...4).map { abs(c.voltage("com", "in\($0)")) }.max() ?? 0
        return t
    }
}

/// An 8 Ω load that counts as sounding while its voltage keeps changing.
struct SpeakerModel: ComponentSimulationModel {
    let modelID = "speaker"

    func stamp(_ c: inout StampContext) {
        c.resistor("pos", "neg", c.double("resistance", 8))
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminalReading(c, "pos", "neg")
        let previous = c.state["last"] ?? t.voltageDrop
        let envelope = max(abs(t.voltageDrop - previous), (c.state["envelope"] ?? 0) * pow(0.9, c.dt * 60))
        c.state["last"] = t.voltageDrop
        c.state["envelope"] = envelope
        t.isActive = envelope > 0.1
        t.brightness = unit(envelope / 5)
        t.isOvercurrent = t.power > c.double("powerRating", 1)
        return t
    }
}

// MARK: - Drivers & Interface ICs

/// L293D: each output follows its input while its pair is enabled, and floats otherwise.
struct MotorDriverModel: ComponentSimulationModel {
    let modelID = "ic_l293d"
    private static let logicThreshold = 2.3
    private static let highSideDrop = 1.4
    private static let lowSideDrop = 1.2
    private static let channels = [
        (enable: "en1", input: "in1", output: "out1"),
        (enable: "en1", input: "in2", output: "out2"),
        (enable: "en2", input: "in3", output: "out3"),
        (enable: "en2", input: "in4", output: "out4")
    ]

    func internalPinGroups(_ descriptor: ComponentDescriptor) -> [[String]] {
        [["gnd1", "gnd2", "gnd3", "gnd4"]]
    }

    private func isPowered(_ c: StampContext) -> Bool {
        c.voltage("vcc1", "gnd1") >= 4.5 && c.voltage("vcc2", "gnd1") >= 4.5
    }

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc1", "gnd1", 1_000)
        for pin in ["en1", "en2", "in1", "in2", "in3", "in4"] {
            c.resistor(pin, "gnd1", 100_000)
        }
        guard isPowered(c) else {
            c.state["load"] = 0
            return
        }
        let motorSupply = c.voltage("vcc2", "gnd1")
        for channel in Self.channels where c.voltage(channel.enable, "gnd1") > Self.logicThreshold {
            let isHigh = c.voltage(channel.input, "gnd1") > Self.logicThreshold
            let volts = isHigh ? motorSupply - Self.highSideDrop : Self.lowSideDrop
            c.source(channel.output, "gnd1", volts: volts, ohms: 1)
        }
        drawSupplyCurrent(&c, supply: "vcc2", ground: "gnd1", outputs: Self.channels.map(\.output), key: "load")
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let load = c.state["load"] ?? 0
        var t = ComponentTelemetry(voltageDrop: c.voltage("vcc2", "gnd1"), current: load)
        t.power = load * (Self.highSideDrop + Self.lowSideDrop)
        t.isActive = isPowered(c)
        t.isOvercurrent = Self.channels.contains { abs(c.pinCurrent($0.output)) > 0.6 }
        return t
    }
}

/// PC817: the output sinks up to `ctr` times the LED current. Nothing connects the two sides.
struct OptocouplerModel: ComponentSimulationModel {
    let modelID = "optocoupler_pc817"
    private static let saturationVoltage = 0.2
    private static let saturationConductance = 1.0

    func stamp(_ c: inout StampContext) {
        let ratio = c.double("ctr", 1)
        let led = Junction(forward: 1.2).stamp(&c, "anode", "cathode", key: "vled")
        let demand = ratio * led.i
        let available = (c.voltage("collector", "emitter") - Self.saturationVoltage) * Self.saturationConductance
        let isSaturated = demand > 1e-7 && available < demand
        if (c.state["sat"] == 1) != isSaturated {
            c.requireIteration()
        }
        c.state["sat"] = isSaturated ? 1 : 0

        if isSaturated {
            c.conductance("collector", "emitter", Self.saturationConductance)
            c.current(from: "collector", to: "emitter", -Self.saturationConductance * Self.saturationVoltage)
        } else {
            let gm = ratio * led.g
            c.transconductance(from: "collector", to: "emitter", control: "anode", "cathode", gm)
            c.current(from: "collector", to: "emitter", demand - gm * led.v)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let ledCurrent = c.pinCurrent("anode")
        let collectorCurrent = c.pinCurrent("collector")
        let v = c.voltage("collector", "emitter")
        var t = ComponentTelemetry(voltageDrop: v, current: collectorCurrent)
        t.power = abs(v * collectorCurrent) + abs(ledCurrent * c.voltage("anode", "cathode"))
        t.isActive = ledCurrent > 5e-4
        t.brightness = unit(ledCurrent / 0.02)
        t.isOvercurrent = ledCurrent > 0.05 || collectorCurrent > 0.05
        return t
    }
}

/// BSS138-style shifter: pull-ups on both sides, and a low on either side pulls the other low.
struct LevelShifterModel: ComponentSimulationModel {
    let modelID = "level_shifter_4ch"

    func internalPinGroups(_ descriptor: ComponentDescriptor) -> [[String]] {
        [["gnd1", "gnd2"]]
    }

    func stamp(_ c: inout StampContext) {
        let lowSupply = c.voltage("lv", "gnd1")
        let highSupply = c.voltage("hv", "gnd1")
        for channel in 1...4 {
            let low = "lv\(channel)"
            let high = "hv\(channel)"
            c.resistor("lv", low, 10_000)
            c.resistor("hv", high, 10_000)
            let isPulledLow = lowSupply > 1
                && (c.voltage(low, "gnd1") < lowSupply * 0.6 || c.voltage(high, "gnd1") < highSupply * 0.4)
            let key = "on\(channel)"
            if (c.state[key] == 1) != isPulledLow {
                c.requireIteration()
            }
            c.state[key] = isPulledLow ? 1 : 0
            c.resistor(low, high, isPulledLow ? 5 : openResistance)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let low = c.voltage("lv", "gnd1")
        let high = c.voltage("hv", "gnd1")
        return ComponentTelemetry(voltageDrop: high, isActive: low > 1 && high > 1)
    }
}

/// Electrically open at any frequency the solver can resolve.
struct CrystalModel: ComponentSimulationModel {
    let modelID = "crystal"

    func stamp(_ c: inout StampContext) {
        c.resistor("a", "b", openResistance)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        ComponentTelemetry(voltageDrop: c.voltage("a", "b"))
    }
}
