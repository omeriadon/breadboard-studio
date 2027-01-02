import Foundation
import CircuitCore

enum ProMakerSimulationModels {
    static let all: [ComponentSimulationModel] = [
        AudioOpAmpModel(modelID: "opamp_tl072", headroom: 1.5, gain: 200_000),
        AudioOpAmpModel(modelID: "opamp_ne5532", headroom: 1.2, gain: 100_000),
        TransconductanceAmplifierModel(),
        MCP4725Model(),
        ADS1115Model(),
        AnalogMultiplexerModel(modelID: "analog_mux_cd4051", onResistance: 125),
        PolyfuseModel(modelID: "fuse_ptc"),
        SuppressorModel(modelID: "tvs_diode_bidirectional"),
        SuppressorModel(modelID: "varistor_mov"),
        FeedbackRegulatorModel(modelID: "buck_lm2596_regulator", isBoost: false, currentLimit: 3),
        FeedbackRegulatorModel(modelID: "boost_mt3608_ic", isBoost: true, currentLimit: 2),
        TP4056Model(),
        LoadSwitchModel(),
        DRV8833Model(),
        A4988Model(),
        NEMA17Model(),
        SolenoidModel(),
        TMP36Model(modelID: "temp_sensor_tmp36"),
        MPU6050Model(),
        BME280Model(),
        EC11Model(),
        HallSensorModel(modelID: "hall_effect_sensor"),
        INA219Model(),
        CANTransceiverModel(),
        RS485Model()
    ]
}

private let openResistance = 100e6

/// Moves to a new operating region, asking for another solve when it changes.
private func setState(_ key: String, _ value: Double, _ c: inout StampContext) {
    if c.state[key] != value {
        c.requireIteration()
    }
    c.state[key] = value
}

private func isPowered(_ c: StampContext, _ supply: String = "vcc", minimum: Double = 2.5) -> Bool {
    c.voltage(supply, "gnd") >= minimum
}

private func logic(_ c: StampContext, _ pin: String, threshold: Double = 1.5) -> Bool {
    c.voltage(pin, "gnd") > threshold
}

/// Drives `pin` to `volts` above `gnd`, drawing the current from `rail`.
private func drive(_ c: inout StampContext, _ pin: String, rail: String, high: Bool, ohms: Double = 25) {
    c.outputStage(pin, rail: rail, sinksInto: "gnd", terms: [(high ? rail : "gnd", nil, 1)], ohms: ohms)
}

// MARK: - Amplifiers

/// Two op-amps sharing their supplies, each clipping `headroom` volts inside the rails.
struct AudioOpAmpModel: ComponentSimulationModel {
    let modelID: String
    let headroom: Double
    let gain: Double
    private static let outputResistance = 75.0

    func stamp(_ c: inout StampContext) {
        let vcc = c.voltage("vcc")
        let vee = c.voltage("vee")
        let (low, high): (Double, Double)
        if vcc - vee < 2 * headroom {
            let middle = (vcc + vee) * 0.5
            (low, high) = (middle, middle)
        } else {
            (low, high) = (vee + headroom, vcc - headroom)
        }
        for n in 1...2 {
            let ideal = gain * c.voltage("\(n)pos", "\(n)neg")
            let previous = c.state["region\(n)"] ?? 0
            var region = previous
            if previous == 0 {
                if ideal > high + 1e-9 {
                    region = 1
                } else if ideal < low - 1e-9 {
                    region = -1
                }
            } else if (previous > 0 && ideal < high) || (previous < 0 && ideal > low) {
                region = 0
            }
            setState("region\(n)", region, &c)
            if region == 0 {
                c.outputStage("\(n)out", rail: "vcc", sinksInto: "vee", terms: [("\(n)pos", "\(n)neg", gain)], ohms: Self.outputResistance)
            } else {
                c.outputStage("\(n)out", rail: "vcc", sinksInto: "vee", volts: region > 0 ? high : low, ohms: Self.outputResistance)
            }
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("1out")
        let i = -c.pinCurrent("1out")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: c.voltage("vcc", "vee") > 4)
    }
}

/// LM13700: each output sources `Iabc · tanh(Vd / 2Vt)`; each buffer sits two diode drops below its input.
struct TransconductanceAmplifierModel: ComponentSimulationModel {
    let modelID = "ota_lm13700"

    func stamp(_ c: inout StampContext) {
        let vt = SemiconductorPhysics.thermalVoltage
        let vcc = c.voltage("vcc")
        let vee = c.voltage("vee")
        for n in 1...2 {
            Junction(forward: 1.2, onResistance: 1).stamp(&c, "\(n)bias", "vee", key: "vbias\(n)")
            let bias = max(c.state["iabc\(n)"] ?? 0, 0)
            let difference = c.voltage("\(n)pos", "\(n)neg")
            let shape = tanh(difference / (2 * vt))
            let current = bias * shape
            let slope = bias * (1 - shape * shape) / (2 * vt)
            // Current flows from the positive rail into the output.
            let rail = c.isSinking("\(n)out", current: current) ? "vee" : "vcc"
            c.transconductance(from: rail, to: "\(n)out", control: "\(n)pos", "\(n)neg", slope)
            c.current(from: rail, to: "\(n)out", current - slope * difference)

            // Buffer sits two diode drops below its input, clamped within the supply rails.
            let raw = c.voltage("\(n)bufin") - 1.4 * c.sourceScale
            let previous = c.state["bufRegion\(n)"] ?? 0
            var region = previous
            if vcc < vee {
                region = 2
            } else if previous == 0 || previous == 2 {
                if raw > vcc + 1e-9 {
                    region = 1
                } else if raw < vee - 1e-9 {
                    region = -1
                } else {
                    region = 0
                }
            } else if (previous > 0 && raw < vcc) || (previous < 0 && raw > vee) {
                region = 0
            }
            setState("bufRegion\(n)", region, &c)
            switch region {
            case 0:
                c.outputStage("\(n)bufout", rail: "vcc", sinksInto: "vee", volts: -1.4, terms: [("\(n)bufin", nil, 1)], ohms: 50)
            case 1:
                c.outputStage("\(n)bufout", rail: "vcc", sinksInto: "vee", terms: [("vcc", nil, 1)], ohms: 50)
            case -1:
                c.outputStage("\(n)bufout", rail: "vcc", sinksInto: "vee", terms: [("vee", nil, 1)], ohms: 50)
            default:
                c.outputStage("\(n)bufout", rail: "vcc", sinksInto: "vee", terms: [("vcc", nil, 0.5), ("vee", nil, 0.5)], ohms: 50)
            }
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        var changed = false
        for n in 1...2 {
            let bias = min(max(c.pinCurrent("\(n)bias"), 0), 2e-3)
            let previous = c.state["iabc\(n)"] ?? 0
            if abs(bias - previous) > 1e-7 + 1e-3 * previous {
                c.state["iabc\(n)"] = bias
                changed = true
            }
        }
        return changed
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let i = -c.pinCurrent("1out")
        return ComponentTelemetry(voltageDrop: c.voltage("1out"), current: i, isActive: (c.state["iabc1"] ?? 0) > 1e-7)
    }
}

// MARK: - Converters

struct MCP4725Model: ComponentSimulationModel {
    let modelID = "dac_mcp4725"

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 20_000)
        guard isPowered(c, minimum: 2.7) else {
            return
        }
        let code = min(max(c.double("code", 2048).rounded(), 0), 4095)
        c.outputStage("vout", rail: "vcc", sinksInto: "gnd", terms: [("vcc", "gnd", code / 4096), ("gnd", nil, 1)], ohms: 1)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("vout", "gnd")
        return ComponentTelemetry(voltageDrop: v, current: -c.pinCurrent("vout"), isActive: isPowered(c, minimum: 2.7))
    }
}

/// The ADS1115 reports the selected input, quantised to its 16 bit step, as its voltage.
struct ADS1115Model: ComponentSimulationModel {
    let modelID = "adc_ads1115"

    /// The signed conversion result for an input voltage and full scale range.
    static func code(volts: Double, fullScale: Double) -> Int {
        let raw = (volts / max(fullScale, 1e-3) * 32_768).rounded()
        return Int(min(max(raw, -32_768), 32_767))
    }

    private func input(_ c: StampContext) -> Double {
        switch c.string("channel", "A0") {
        case "A1": return c.voltage("a1", "gnd")
        case "A2": return c.voltage("a2", "gnd")
        case "A3": return c.voltage("a3", "gnd")
        case "A0-A1": return c.voltage("a0", "a1")
        case "A2-A3": return c.voltage("a2", "a3")
        default: return c.voltage("a0", "gnd")
        }
    }

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 20_000)
        for pin in ["a0", "a1", "a2", "a3"] {
            c.resistor(pin, "gnd", 6e6)
        }
        let isAlerting = isPowered(c, minimum: 2) && input(c) > c.double("threshold", 3)
        setState("alert", isAlerting ? 1 : 0, &c)
        c.resistor("alrt", "gnd", isAlerting ? 20 : openResistance)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let fullScale = c.double("fullScale", 4.096)
        let quantised = Double(Self.code(volts: input(c), fullScale: fullScale)) * fullScale / 32_768
        return ComponentTelemetry(voltageDrop: quantised, isActive: c.state["alert"] == 1)
    }
}

// MARK: - Regulator ICs

/// A switching regulator averaged over its cycle: OUT rises until FB reaches the reference,
/// and the input draws the output power divided by the efficiency.
struct FeedbackRegulatorModel: ComponentSimulationModel {
    let modelID: String
    let isBoost: Bool
    let currentLimit: Double
    private static let gain = 10_000.0
    private static let outputResistance = 0.1
    private static let maximumBoost = 28.0

    func stamp(_ c: inout StampContext) {
        c.resistor("in", "gnd", 100_000)
        let input = c.voltage("in", "gnd")
        let isDisabled = c.isConnected("en") && c.voltage("en", "gnd") < 1.2
        let ceiling = isBoost ? Self.maximumBoost : max(input - 1.2, 0)
        let reference = c.double("reference", isBoost ? 0.6 : 1.23)
        guard !isDisabled && input >= 2 else {
            setState("region", -1, &c)
            c.resistor("out", "gnd", openResistance)
            return
        }
        let ideal = Self.gain * (reference - c.voltage("fb", "gnd"))
        let previous = c.state["region"] ?? 1
        var region = previous == -1 ? 1 : previous
        if region == 0 {
            if ideal > ceiling + 1e-6 {
                region = 1
            } else if ideal < -1e-6 {
                region = 2
            }
        } else if (region == 1 && ideal < ceiling) || (region == 2 && ideal > 0) {
            region = 0
        }
        setState("region", region, &c)

        let load = c.state["load"] ?? 0
        let efficiency = min(max(c.double("efficiency", 0.85), 0.05), 1)
        let draw = load * max(c.voltage("out", "gnd"), 0) / (efficiency * max(input, 1))
        c.current(from: "in", to: "gnd", draw)
        switch region {
        case 0:
            c.outputStage("out", rail: nil, volts: Self.gain * reference, terms: [("gnd", "fb", Self.gain), ("gnd", nil, 1)], ohms: Self.outputResistance)
        case 1:
            c.source("out", "gnd", volts: ceiling, ohms: Self.outputResistance)
        default:
            c.resistor("out", "gnd", openResistance)
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        let load = min(max(-c.pinCurrent("out"), 0), currentLimit * 2)
        let previous = c.state["load"] ?? 0
        guard abs(load - previous) > 1e-4 + 1e-3 * previous else {
            return false
        }
        c.state["load"] = load
        return true
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out", "gnd")
        let load = c.state["load"] ?? 0
        return ComponentTelemetry(voltageDrop: v, current: load, isOvercurrent: load > currentLimit, isActive: v > 0.5)
    }
}

/// TP4056: 1200 V / Rprog of constant current until the cell reaches 4.2 V, then constant voltage.
struct TP4056Model: ComponentSimulationModel {
    let modelID = "lipo_charger_tp4056"
    private static let target = 4.2
    private static let outputResistance = 0.1

    func stamp(_ c: inout StampContext) {
        c.resistor("in", "gnd", 100_000)
        guard isPowered(c, "in", minimum: 4) else {
            return
        }
        // PROG is held at 1 V, and the resistor current sets the charge current.
        c.outputStage("prog", rail: "in", sinksInto: "gnd", volts: 1, terms: [("gnd", nil, 1)], ohms: 1)
        let limit = c.state["limit"] ?? 0
        let voltage = c.voltage("bat", "gnd")
        var region = c.state["region"] ?? 0
        // Region 0 is constant current, 1 constant voltage and 2 off because the cell sits above 4.2 V.
        let regulated = (Self.target - voltage) / Self.outputResistance
        if region == 0 && voltage > Self.target {
            region = 1
        } else if region == 1 && regulated > limit {
            region = 0
        } else if region == 1 && regulated < -1e-3 {
            region = 2
        } else if region == 2 && voltage < Self.target {
            region = 1
        }
        setState("region", region, &c)
        switch region {
        case 0:
            c.current(from: "in", to: "bat", limit)
        case 1:
            c.outputStage("bat", rail: "in", sinksInto: "gnd", volts: Self.target, terms: [("gnd", nil, 1)], ohms: Self.outputResistance)
        default:
            break
        }
        let isFull = c.state["full"] == 1
        c.resistor("chrg", "gnd", isFull || limit == 0 ? openResistance : 100)
        c.resistor("stdby", "gnd", isFull ? 100 : openResistance)
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        let limit = min(max(-c.pinCurrent("prog") * 1200, 0), 1)
        let delivered = -c.pinCurrent("bat")
        let isFull = (c.state["region"] ?? 0) >= 1 && limit > 0 && delivered < limit / 10
        var changed = false
        if abs(limit - (c.state["limit"] ?? 0)) > 1e-4 {
            c.state["limit"] = limit
            changed = true
        }
        if isFull != (c.state["full"] == 1) {
            c.state["full"] = isFull ? 1 : 0
            changed = true
        }
        return changed
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("bat", "gnd")
        let i = max(-c.pinCurrent("bat"), 0)
        return ComponentTelemetry(voltageDrop: v, current: i, isActive: i > 1e-3 && c.state["full"] != 1)
    }
}

struct LoadSwitchModel: ComponentSimulationModel {
    let modelID = "load_switch_tps22919"

    func stamp(_ c: inout StampContext) {
        let isOn = isPowered(c, "in", minimum: 1.6) && logic(c, "on", threshold: 1)
        setState("on", isOn ? 1 : 0, &c)
        c.resistor("in", "out", isOn ? 0.09 : openResistance)
        c.resistor("qod", "gnd", isOn ? openResistance : 24)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let drop = c.voltage("in", "out")
        let i = c.state["on"] == 1 ? drop / 0.09 : 0
        return ComponentTelemetry(voltageDrop: c.voltage("out", "gnd"), current: i, power: abs(drop * i), isOvercurrent: i > 1.5, isActive: c.state["on"] == 1)
    }
}

// MARK: - Motors

/// DRV8833: IN 10 drives forward, 01 reverse, 11 brakes and 00 coasts.
struct DRV8833Model: ComponentSimulationModel {
    let modelID = "hbridge_drv8833"

    func stamp(_ c: inout StampContext) {
        c.resistor("vm", "gnd", 10_000)
        let isAwake = isPowered(c, "vm", minimum: 2.7) && (!c.isConnected("nsleep") || logic(c, "nsleep"))
        guard isAwake else {
            return
        }
        for bridge in ["a", "b"] {
            let first = logic(c, "\(bridge)in1")
            let second = logic(c, "\(bridge)in2")
            guard first || second else {
                continue
            }
            // Braking turns on both low side switches.
            drive(&c, "\(bridge)out1", rail: "vm", high: first && !second, ohms: 0.36)
            drive(&c, "\(bridge)out2", rail: "vm", high: second && !first, ohms: 0.36)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("aout1", "aout2")
        let i = -c.pinCurrent("aout1")
        return ComponentTelemetry(voltageDrop: v, current: i, isOvercurrent: abs(i) > 1.5, isActive: abs(v) > 0.5)
    }
}

/// A4988 with its current chopper averaged out: the coils get `VMOT` scaled by the step angle.
struct A4988Model: ComponentSimulationModel {
    let modelID = "stepper_driver_a4988"

    /// Microsteps per full step chosen by MS1, MS2 and MS3.
    static func divisions(ms1: Bool, ms2: Bool, ms3: Bool) -> Int {
        switch (ms1, ms2, ms3) {
        case (false, false, false): return 1
        case (true, false, false): return 2
        case (false, true, false): return 4
        case (true, true, false): return 8
        default: return 16
        }
    }

    func stamp(_ c: inout StampContext) {
        c.resistor("vm", "gnd", 10_000)
        c.resistor("step", "gnd", 100_000)
        c.resistor("dir", "gnd", 100_000)
        let isDisabled = c.isConnected("en") && logic(c, "en")
        guard isPowered(c, "vm", minimum: 8) && !isDisabled else {
            return
        }
        // The angle is in electrical turns of four full steps, starting between the two coils.
        let angle = (c.state["angle"] ?? 0.125) * 2 * .pi
        let scale = 2.0.squareRoot()
        for (positive, negative, level) in [("a1", "a2", cos(angle) * scale), ("b1", "b2", sin(angle) * scale)] {
            let duty = min(max(level, -1), 1)
            for (pin, share) in [(positive, (1 + duty) / 2), (negative, (1 - duty) / 2)] {
                c.outputStage(pin, rail: "vm", terms: [("vm", "gnd", share), ("gnd", nil, 1)], ohms: 0.32)
            }
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        let isHigh = logic(c, "step")
        let wasHigh = c.state["clock"] == 1
        c.state["clock"] = isHigh ? 1 : 0
        guard isHigh && !wasHigh && !c.isInitialising else {
            return false
        }
        let divisions = Self.divisions(ms1: logic(c, "ms1"), ms2: logic(c, "ms2"), ms3: logic(c, "ms3"))
        let increment = 0.25 / Double(divisions) * (logic(c, "dir") ? 1 : -1)
        let angle = (c.state["angle"] ?? 0.125) + increment
        c.state["angle"] = angle - floor(angle)
        c.state["steps"] = (c.state["steps"] ?? 0) + (logic(c, "dir") ? 1 : -1)
        return true
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("a1", "a2")
        var t = ComponentTelemetry(voltageDrop: v, current: -c.pinCurrent("a1"), isActive: isPowered(c, "vm", minimum: 8))
        t.servoAngle = (c.state["angle"] ?? 0.125) * 360
        return t
    }
}

/// Two series RL coils, and a rotor that follows their combined field, 50 electrical turns per revolution.
struct NEMA17Model: ComponentSimulationModel {
    let modelID = "stepper_motor_nema17"
    private static let polePairs = 50.0

    func integratedStates(_ context: StampContext) -> [String] { ["ia", "ib"] }

    private func coil(_ c: inout StampContext, _ a: String, _ b: String, _ current: String, _ voltage: String) {
        let r = max(c.double("coilResistance", 2.3), 1e-3)
        guard !c.isDC else {
            c.conductance(a, b, 1 / r)
            return
        }
        let reactance = (c.isTrapezoidal ? 2 : 1) * c.double("coilInductance", 0.0032) / c.dt
        let g = 1 / (r + reactance)
        let previous = c.state[current] ?? 0
        var history = reactance * previous
        if c.isTrapezoidal {
            history += (c.state[voltage] ?? 0) - r * previous
        }
        c.conductance(a, b, g)
        c.current(from: a, to: b, g * history)
    }

    func stamp(_ c: inout StampContext) {
        coil(&c, "a1", "a2", "ia", "va")
        coil(&c, "b1", "b2", "ib", "vb")
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let ia = c.pinCurrent("a1")
        let ib = c.pinCurrent("b1")
        c.state["ia"] = ia
        c.state["ib"] = ib
        c.state["va"] = c.voltage("a1", "a2")
        c.state["vb"] = c.voltage("b1", "b2")
        var rpm = 0.0
        if hypot(ia, ib) > 0.05 {
            let field = atan2(ib, ia) / (2 * .pi)
            var delta = field - (c.state["field"] ?? field)
            delta -= delta.rounded()
            c.state["field"] = field
            let turned = delta / Self.polePairs * 360
            c.state["rotor"] = (c.state["rotor"] ?? 0) + turned
            if !c.isDC {
                rpm = turned / 360 / c.dt * 60
            }
        }
        var t = ComponentTelemetry(voltageDrop: c.voltage("a1", "a2"), current: ia, isActive: hypot(ia, ib) > 0.05)
        t.power = abs(c.voltage("a1", "a2") * ia) + abs(c.voltage("b1", "b2") * ib)
        let rotor = (c.state["rotor"] ?? 0).truncatingRemainder(dividingBy: 360)
        t.servoAngle = rotor < 0 ? rotor + 360 : rotor
        t.motorRPM = rpm
        return t
    }
}

/// A series RL coil. The inductor's stored current is what produces the kick when it is switched off.
struct SolenoidModel: ComponentSimulationModel {
    let modelID = "solenoid"

    func integratedStates(_ context: StampContext) -> [String] { ["i"] }
    func stamp(_ c: inout StampContext) { InductorModel().stamp(&c) }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = InductorModel().telemetry(&c)
        t.isActive = abs(t.current) >= c.double("pullInCurrent", 0.25)
        return t
    }
}

// MARK: - Sensors

struct MPU6050Model: ComponentSimulationModel {
    let modelID = "imu_mpu6050"

    private func isMoving(_ c: StampContext) -> Bool {
        let x = c.double("accelX", 0)
        let y = c.double("accelY", 0)
        let z = c.double("accelZ", 1)
        return abs((x * x + y * y + z * z).squareRoot() - 1) > c.double("motionThreshold", 0.5)
    }

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 1_000)
        guard isPowered(c, minimum: 2.3) else {
            return
        }
        drive(&c, "int", rail: "vcc", high: isMoving(c), ohms: 100)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        ComponentTelemetry(voltageDrop: c.voltage("vcc", "gnd"), current: c.pinCurrent("vcc"), isActive: isPowered(c, minimum: 2.3) && isMoving(c))
    }
}

struct BME280Model: ComponentSimulationModel {
    let modelID = "env_sensor_bme280"

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 5_000)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        ComponentTelemetry(voltageDrop: c.voltage("vcc", "gnd"), current: c.pinCurrent("vcc"), isActive: isPowered(c, minimum: 1.7))
    }
}

/// Gray code contacts: four quarter steps make one detent. A turning speed advances them with time.
struct EC11Model: ComponentSimulationModel {
    let modelID = "rotary_encoder_ec11"

    static func contacts(quarterStep: Int) -> (a: Bool, b: Bool) {
        let phase = ((quarterStep % 4) + 4) % 4
        return (phase == 1 || phase == 2, phase == 2 || phase == 3)
    }

    private func quarterStep(_ c: StampContext) -> Int {
        let turned = c.isDC ? 0 : floor(c.time * c.double("speed", 0) * 4)
        return Int(c.double("position", 0).rounded()) + Int(turned)
    }

    func nextEvent(_ c: StampContext, after time: Double) -> Double? {
        let rate = abs(c.double("speed", 0)) * 4
        guard rate > 0 else {
            return nil
        }
        return PeriodicEdges.next(after: time, frequency: rate, duty: 1)
    }

    func stamp(_ c: inout StampContext) {
        let closed = Self.contacts(quarterStep: quarterStep(c))
        c.resistor("a", "c", closed.a ? 0.1 : openResistance)
        c.resistor("b", "c", closed.b ? 0.1 : openResistance)
        c.resistor("s1", "s2", c.bool("pressed", false) ? 0.1 : openResistance)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        ComponentTelemetry(isActive: c.bool("pressed", false))
    }
}

/// Shunt resistor between VIN+ and VIN−. `current` is the shunt current and `power` the load power.
struct INA219Model: ComponentSimulationModel {
    let modelID = "current_sensor_ina219"

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 5_000)
        c.resistor("vinp", "vinm", max(c.double("shunt", 0.1), 1e-4))
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let shunt = c.voltage("vinp", "vinm")
        let current = shunt / max(c.double("shunt", 0.1), 1e-4)
        let bus = c.voltage("vinm", "gnd")
        return ComponentTelemetry(voltageDrop: shunt, current: current, power: abs(bus * current), isOvercurrent: abs(current) > 3.2, isActive: isPowered(c, minimum: 3))
    }
}

// MARK: - Bus transceivers

struct CANTransceiverModel: ComponentSimulationModel {
    let modelID = "can_transceiver_mcp2551"

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 1_000)
        guard isPowered(c, minimum: 4.5) else {
            return
        }
        for pin in ["canh", "canl"] {
            c.outputStage(pin, rail: "vcc", terms: [("vcc", "gnd", 0.5), ("gnd", nil, 1)], ohms: 20_000)
        }
        c.outputStage("vref", rail: "vcc", terms: [("vcc", "gnd", 0.5), ("gnd", nil, 1)], ohms: 100)
        if c.isConnected("txd") && !logic(c, "txd", threshold: 2) {
            c.outputStage("canh", rail: "vcc", volts: 3.5, terms: [("gnd", nil, 1)], ohms: 10)
            c.outputStage("canl", rail: "vcc", volts: 1.5, terms: [("gnd", nil, 1)], ohms: 10)
        }
        drive(&c, "rxd", rail: "vcc", high: c.voltage("canh", "canl") < 0.9)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let difference = c.voltage("canh", "canl")
        return ComponentTelemetry(voltageDrop: difference, isActive: difference > 0.9)
    }
}

struct RS485Model: ComponentSimulationModel {
    let modelID = "rs485_max485"

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 10_000)
        c.resistor("a", "b", 96_000)
        guard isPowered(c, minimum: 4.5) else {
            return
        }
        if logic(c, "de", threshold: 2) {
            let high = logic(c, "di", threshold: 2)
            drive(&c, "a", rail: "vcc", high: high, ohms: 20)
            drive(&c, "b", rail: "vcc", high: !high, ohms: 20)
        }
        // RE is active low; between the thresholds the receiver keeps its last level.
        guard !logic(c, "re", threshold: 2) else {
            return
        }
        let difference = c.voltage("a", "b")
        var received = c.state["ro"] ?? 1
        if difference > 0.2 {
            received = 1
        } else if difference < -0.2 {
            received = 0
        }
        setState("ro", received, &c)
        drive(&c, "ro", rail: "vcc", high: received == 1)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let difference = c.voltage("a", "b")
        return ComponentTelemetry(voltageDrop: difference, isActive: abs(difference) > 0.2)
    }
}
