import Foundation
import CircuitCore

enum PowerInterfaceSimulationModels {
    static let all: [ComponentSimulationModel] = [
        AdjustableRegulatorModel(),
        DiodeModel(modelID: "schottky_diode"),
        ShuntReferenceModel(),
        CurrentSensorModel(),
        AnalogMultiplexerModel(),
        ParallelLoadShiftRegisterModel(),
        InfraredLEDModel(),
        InfraredPhotodiodeModel(),
        SerialEEPROMModel(),
        RealTimeClockModel()
    ]
}

private let openResistance = 100e6
private let minimumSupply = 2.0

private func isPowered(_ c: StampContext, ground: String = "gnd") -> Bool {
    c.voltage("vcc", ground) >= minimumSupply
}

private func isHigh(_ c: StampContext, _ pin: String, ground: String = "gnd") -> Bool {
    c.voltage(pin, ground) > c.voltage("vcc", ground) / 2
}

/// Moves to a new operating region, asking for another solve when it changes.
private func enter(_ region: Double, _ c: inout StampContext, from previous: Double) {
    if region != previous {
        c.requireIteration()
    }
    c.state["region"] = region
}

// MARK: - Power

/// LM317: OUT sits 1.25 V above ADJ, limited to 1.7 V below IN. It sources current only.
struct AdjustableRegulatorModel: ComponentSimulationModel {
    let modelID = "regulator_lm317"
    private static let reference = 1.25
    private static let dropout = 1.7
    private static let conductance = 10.0
    private enum Region {
        static let off = 0.0
        static let regulating = 1.0
        static let dropping = 2.0
    }

    /// Current from IN to OUT the region would deliver at the present voltages.
    private func current(_ c: StampContext, region: Double) -> Double {
        switch region {
        case Region.regulating:
            return Self.conductance * (c.voltage("adj", "out") + Self.reference)
        case Region.dropping:
            return Self.conductance * (c.voltage("in", "out") - Self.dropout)
        default:
            return 0
        }
    }

    func stamp(_ c: inout StampContext) {
        guard c.state["tsd"] != 1 else {
            c.resistor("in", "out", openResistance)
            c.state["region"] = Region.off
            return
        }
        let previous = c.state["region"] ?? Region.off
        var region = previous
        if region != Region.off && current(c, region: region) < -1e-6 {
            region = Region.off
        } else if region == Region.regulating && c.voltage("in", "out") < Self.dropout - 1e-6 {
            region = Region.dropping
        } else if region == Region.dropping && c.voltage("out", "adj") > Self.reference + 1e-6 {
            region = Region.regulating
        } else if region == Region.off {
            let regulated = c.voltage("adj") + Self.reference
            let limited = c.voltage("in") - Self.dropout
            if c.voltage("out") < min(regulated, limited) - 1e-6 {
                region = limited >= regulated ? Region.regulating : Region.dropping
            }
        }
        enter(region, &c, from: previous)

        let g = Self.conductance
        switch region {
        case Region.regulating:
            c.transconductance(from: "in", to: "out", control: "adj", "out", g)
            c.current(from: "in", to: "out", g * Self.reference)
        case Region.dropping:
            c.transconductance(from: "in", to: "out", control: "in", "out", g)
            c.current(from: "in", to: "out", -g * Self.dropout)
        default:
            c.resistor("in", "out", openResistance)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let i = -c.pinCurrent("out")
        let drop = c.voltage("in", "out")
        return ComponentTelemetry(voltageDrop: c.voltage("out"), current: i, power: abs(drop * i), isOvercurrent: i > 1.5, isActive: i > 1e-5)
    }
}

/// TL431: sinks cathode current once REF passes 2.495 V above the anode. The cathode stays above 1.8 V.
struct ShuntReferenceModel: ComponentSimulationModel {
    let modelID = "tl431"
    private static let reference = 2.495
    private static let gain = 5.0
    private static let minimumCathode = 1.8
    private enum Region {
        static let off = 0.0
        static let regulating = 1.0
        static let saturated = 2.0
    }

    func stamp(_ c: inout StampContext) {
        let excess = c.voltage("ref", "anode") - Self.reference
        let cathode = c.voltage("cathode", "anode")
        let previous = c.state["region"] ?? Region.off
        var region = previous
        if excess < 0 {
            region = Region.off
        } else if region == Region.off && excess > 1e-9 {
            region = Region.regulating
        } else if region == Region.regulating && cathode < Self.minimumCathode - 1e-6 {
            region = Region.saturated
        } else if region == Region.saturated && cathode - Self.minimumCathode > Self.gain * excess {
            region = Region.regulating
        }
        enter(region, &c, from: previous)

        c.resistor("ref", "anode", 10e6)
        c.resistor("cathode", "anode", openResistance)
        switch region {
        case Region.regulating:
            c.transconductance(from: "cathode", to: "anode", control: "ref", "anode", Self.gain)
            c.current(from: "cathode", to: "anode", -Self.gain * Self.reference)
        case Region.saturated:
            c.source("cathode", "anode", volts: Self.minimumCathode, ohms: 1)
        default:
            break
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("cathode", "anode")
        let i = c.pinCurrent("cathode")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isOvercurrent: i > 0.1, isActive: i > 1e-4)
    }
}

/// ACS712-05B: a 1.2 mΩ sense path and an isolated output of 2.5 V + 185 mV/A.
struct CurrentSensorModel: ComponentSimulationModel {
    let modelID = "acs712"
    private static let senseResistance = 0.0012
    private static let sensitivity = 0.185
    private static let quiescent = 2.5

    func stamp(_ c: inout StampContext) {
        c.resistor("ipPos", "ipNeg", Self.senseResistance)
        guard c.voltage("vcc", "gnd") >= 4 else {
            return
        }
        let supply = c.voltage("vcc", "gnd")
        let ideal = Self.quiescent + Self.sensitivity * c.voltage("ipPos", "ipNeg") / Self.senseResistance
        let previous = c.state["region"] ?? 0
        let region: Double = ideal > supply ? 1 : (ideal < 0 ? -1 : 0)
        enter(region, &c, from: previous)
        if region == 0 {
            c.source("out", "gnd", volts: Self.quiescent, ohms: 1)
            c.transconductance(from: "gnd", to: "out", control: "ipPos", "ipNeg", Self.sensitivity / Self.senseResistance)
        } else {
            c.source("out", "gnd", volts: region > 0 ? supply : 0, ohms: 1)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let i = c.pinCurrent("ipPos")
        return ComponentTelemetry(
            voltageDrop: c.voltage("out", "gnd"),
            current: i,
            power: i * i * Self.senseResistance,
            isOvercurrent: abs(i) > 5,
            isActive: c.voltage("vcc", "gnd") >= 4
        )
    }
}

// MARK: - Logic

/// 74HC4051 (about 70 Ω on) or CD4051: Z is joined to the selected channel.
struct AnalogMultiplexerModel: ComponentSimulationModel {
    var modelID = "ic_74hc4051"
    var onResistance = 70.0

    func stamp(_ c: inout StampContext) {
        let selected = Int(c.state["selected"] ?? -1)
        for channel in 0..<8 {
            c.resistor("z", "y\(channel)", channel == selected ? onResistance : openResistance)
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        var selected = -1
        let isDisabled = c.isConnected("en") && isHigh(c, "en")
        if isPowered(c) && !isDisabled {
            selected = (0..<3).reduce(0) { $0 | (isHigh(c, "s\($1)") ? 1 << $1 : 0) }
        }
        let changed = Int(c.state["selected"] ?? -1) != selected
        c.state["selected"] = Double(selected)
        return changed
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let i = c.pinCurrent("z")
        return ComponentTelemetry(voltageDrop: c.voltage("z", "gnd"), current: i, isOvercurrent: abs(i) > 0.025, isActive: (c.state["selected"] ?? -1) >= 0)
    }
}

/// 74HC165: bit 0 is input A and bit 7 (input H) is what QH shows.
struct ParallelLoadShiftRegisterModel: ComponentSimulationModel {
    var propagationDelay: Double? { 15e-9 }
    let modelID = "ic_74hc165"
    private static let inputs = ["a", "b", "c", "d", "e", "f", "g", "h"]

    func stamp(_ c: inout StampContext) {
        guard isPowered(c) else {
            return
        }
        let top = Int(c.state["register"] ?? 0) & 0x80 != 0
        c.resistor("qh", top ? "vcc" : "gnd", 50)
        c.resistor("nqh", top ? "gnd" : "vcc", 50)
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard isPowered(c) else {
            return false
        }
        // CLK and INH are ORed inside the part.
        let clock: Double = isHigh(c, "clk") || isHigh(c, "inh") ? 1 : 0
        let rose = !c.isInitialising && (c.state["clock"] ?? clock) == 0 && clock == 1
        c.state["clock"] = clock
        let previous = Int(c.state["register"] ?? 0)
        var value = previous
        if c.isConnected("shld") && !isHigh(c, "shld") {
            value = Self.inputs.enumerated().reduce(0) { $0 | (isHigh(c, $1.element) ? 1 << $1.offset : 0) }
        } else if rose {
            value = ((value << 1) | (isHigh(c, "ser") ? 1 : 0)) & 0xFF
        }
        c.state["register"] = Double(value)
        return value != previous
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        ComponentTelemetry(voltageDrop: c.voltage("vcc", "gnd"), current: max(-c.pinCurrent("qh"), 0), isActive: isPowered(c))
    }
}

// MARK: - Infrared

struct InfraredLEDModel: ComponentSimulationModel {
    let modelID = "ir_led"

    func stamp(_ c: inout StampContext) {
        Junction(forward: c.double("forwardVoltage", 1.2)).stamp(&c, "anode", "cathode", key: "vj")
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("anode", "cathode")
        let i = c.pinCurrent("anode")
        var t = ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isOvercurrent: i > 0.05, isActive: i > 1e-4)
        t.brightness = min(max(i / 0.02, 0), 1)
        return t
    }
}

/// A diode with a light-dependent reverse current. `InfraredLink` supplies the received light.
struct InfraredPhotodiodeModel: ComponentSimulationModel {
    let modelID = "ir_photodiode"

    private func photocurrent(_ c: StampContext) -> Double {
        let light = min(max((c.state["light"] ?? 0) + c.double("ambient", 0), 0), 1)
        return light * c.double("peakCurrent", 0.0005)
    }

    func stamp(_ c: inout StampContext) {
        Junction(forward: 1.0).stamp(&c, "anode", "cathode", key: "vj")
        c.current(from: "cathode", to: "anode", photocurrent(c))
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let i = c.pinCurrent("cathode")
        var t = ComponentTelemetry(voltageDrop: c.voltage("cathode", "anode"), current: i, isActive: photocurrent(c) > 1e-6)
        t.brightness = min(max((c.state["light"] ?? 0) + c.double("ambient", 0), 0), 1)
        return t
    }
}

/// Carries light from infrared LEDs to photodiodes. It falls off with distance beyond the LED's range.
enum InfraredLink {
    /// Returns `true` when a receiver saw a different amount of light, so the circuit must be solved again.
    static func couple(_ elements: inout [CircuitSimulator.Element]) -> Bool {
        let emitters = elements.filter { $0.model.modelID == "ir_led" }
        var changed = false
        for index in elements.indices where elements[index].model.modelID == "ir_photodiode" {
            let receiver = elements[index].flat.instance.position
            var light = 0.0
            for emitter in emitters {
                let position = emitter.flat.instance.position
                let distance = max(hypot(Double(position.x - receiver.x), Double(position.y - receiver.y)), 1)
                let reach = min(1, pow(emitter.context.double("range", 10) / distance, 2))
                let strength = min(max(emitter.context.pinCurrent("anode") / 0.02, 0), 1)
                light = max(light, strength * reach)
            }
            if abs((elements[index].context.state["light"] ?? 0) - light) > 0.005 {
                elements[index].context.state["light"] = light
                changed = true
            }
        }
        return changed
    }
}

// MARK: - I²C

/// The bus side of an I²C slave. Its progress is kept in the component state.
private enum I2CSlave {
    private enum Phase {
        static let idle = 0.0
        static let address = 1.0
        static let receiving = 2.0
        static let sending = 3.0
    }

    /// Open drain: SDA is either pulled low or left alone.
    static func stamp(_ c: inout StampContext, ground: String) {
        c.resistor("sda", ground, c.state["pull"] == 1 ? 20 : openResistance)
    }

    /// Follows SCL and SDA. Returns `true` when the slave started or stopped pulling SDA.
    static func step(
        _ c: inout StampContext,
        ground: String,
        address: Int,
        begin: (inout StampContext) -> Void,
        write: (inout StampContext, Int) -> Void,
        read: (inout StampContext) -> Int
    ) -> Bool {
        let pulled = c.state["pull"] ?? 0
        guard isPowered(c, ground: ground) else {
            c.state["pull"] = 0
            c.state["phase"] = Phase.idle
            return pulled != 0
        }
        let scl: Double = isHigh(c, "scl", ground: ground) ? 1 : 0
        let sda: Double = isHigh(c, "sda", ground: ground) ? 1 : 0
        let lastSCL = c.state["scl"] ?? scl
        let lastSDA = c.state["sda"] ?? sda
        c.state["scl"] = scl
        c.state["sda"] = sda

        let phase = c.state["phase"] ?? Phase.idle
        let bit = Int(c.state["bit"] ?? 0)

        if lastSCL == 1 && scl == 1 && lastSDA != sda {
            // SDA falling while SCL is high is a start; rising is a stop.
            c.state["phase"] = sda == 0 ? Phase.address : Phase.idle
            c.state["bit"] = 0
            c.state["shift"] = 0
            c.state["pull"] = 0
        } else if phase != Phase.idle && lastSCL == 0 && scl == 1 {
            if bit < 8 {
                if phase != Phase.sending {
                    c.state["shift"] = Double((Int(c.state["shift"] ?? 0) << 1 | Int(sda)) & 0xFF)
                }
                c.state["bit"] = Double(bit + 1)
            } else {
                c.state["masterNack"] = sda
                c.state["bit"] = 9
            }
        } else if phase != Phase.idle && lastSCL == 1 && scl == 0 {
            if phase == Phase.sending {
                if bit == 9 {
                    if c.state["masterNack"] == 1 {
                        c.state["phase"] = Phase.idle
                        c.state["pull"] = 0
                    } else {
                        load(&c, byte: read(&c))
                    }
                } else if bit == 8 {
                    c.state["pull"] = 0
                } else {
                    drive(&c, bit: bit)
                }
            } else if bit == 8 {
                let byte = Int(c.state["shift"] ?? 0)
                if phase == Phase.receiving {
                    write(&c, byte)
                    c.state["pull"] = 1
                } else if byte >> 1 == address {
                    c.state["reading"] = Double(byte & 1)
                    c.state["pull"] = 1
                } else {
                    c.state["phase"] = Phase.idle
                }
            } else if bit == 9 {
                c.state["pull"] = 0
                c.state["bit"] = 0
                c.state["shift"] = 0
                if phase == Phase.address {
                    if c.state["reading"] == 1 {
                        c.state["phase"] = Phase.sending
                        load(&c, byte: read(&c))
                    } else {
                        c.state["phase"] = Phase.receiving
                        begin(&c)
                    }
                }
            }
        }
        return (c.state["pull"] ?? 0) != pulled
    }

    private static func load(_ c: inout StampContext, byte: Int) {
        c.state["out"] = Double(byte)
        c.state["bit"] = 0
        drive(&c, bit: 0)
    }

    private static func drive(_ c: inout StampContext, bit: Int) {
        let byte = Int(c.state["out"] ?? 0)
        c.state["pull"] = byte & (0x80 >> bit) == 0 ? 1 : 0
    }
}

private func busTelemetry(_ c: StampContext, ground: String) -> ComponentTelemetry {
    ComponentTelemetry(voltageDrop: c.voltage("vcc", ground), isActive: isPowered(c, ground: ground))
}

/// 24LC256: two address bytes, then data. Writes wrap inside a 64-byte page and WP high blocks them.
struct SerialEEPROMModel: ComponentSimulationModel {
    let modelID = "ic_24lc256"
    private static let capacity = 32_768
    private static let pageSize = 64

    private func address(_ c: StampContext) -> Int {
        (0..<3).reduce(0x50) { $0 | (c.isConnected("a\($1)") && isHigh(c, "a\($1)", ground: "vss") ? 1 << $1 : 0) }
    }

    func stamp(_ c: inout StampContext) {
        I2CSlave.stamp(&c, ground: "vss")
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        I2CSlave.step(
            &c,
            ground: "vss",
            address: address(c),
            begin: { $0.state["received"] = 0 },
            write: { c, byte in
                let received = Int(c.state["received"] ?? 0)
                let pointer = Int(c.state["pointer"] ?? 0)
                switch received {
                case 0:
                    c.state["pointer"] = Double((byte << 8) % Self.capacity)
                case 1:
                    c.state["pointer"] = Double(pointer & ~0xFF | byte)
                default:
                    if !(c.isConnected("wp") && isHigh(c, "wp", ground: "vss")) {
                        c.state["m\(pointer)"] = Double(byte)
                    }
                    let page = pointer / Self.pageSize * Self.pageSize
                    c.state["pointer"] = Double(page + (pointer + 1) % Self.pageSize)
                }
                c.state["received"] = Double(received + 1)
            },
            read: { c in
                let pointer = Int(c.state["pointer"] ?? 0)
                c.state["pointer"] = Double((pointer + 1) % Self.capacity)
                return Int(c.state["m\(pointer)"] ?? 255)
            }
        )
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        busTelemetry(c, ground: "vss")
    }
}

/// DS3231: time and date in BCD registers 0–6, control at 0x0E and temperature at 0x11–0x12.
struct RealTimeClockModel: ComponentSimulationModel {
    let modelID = "ic_ds3231"
    private static let registerCount = 0x13

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private func now(_ c: StampContext) -> Date {
        let date = c.string("date", "2026-01-01").split(separator: "-").map { Int($0) ?? 1 }
        let time = c.string("time", "12:00:00").split(separator: ":").map { Int($0) ?? 0 }
        let components = DateComponents(
            year: date.first ?? 2026,
            month: date.count > 1 ? date[1] : 1,
            day: date.count > 2 ? date[2] : 1,
            hour: time.first ?? 0,
            minute: time.count > 1 ? time[1] : 0,
            second: time.count > 2 ? time[2] : 0
        )
        let start = Self.calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
        return start.addingTimeInterval((c.time).rounded(.down) + (c.state["offset"] ?? 0))
    }

    private static func bcd(_ value: Int) -> Int { (value / 10) << 4 | value % 10 }
    private static func decimal(_ value: Int) -> Int { (value >> 4) * 10 + (value & 0x0F) }

    private func register(_ c: StampContext, _ index: Int) -> Int {
        let parts = Self.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: now(c))
        switch index {
        case 0: return Self.bcd(parts.second ?? 0)
        case 1: return Self.bcd(parts.minute ?? 0)
        case 2: return Self.bcd(parts.hour ?? 0)
        case 3: return parts.weekday ?? 1
        case 4: return Self.bcd(parts.day ?? 1)
        case 5: return Self.bcd(parts.month ?? 1)
        case 6: return Self.bcd((parts.year ?? 2000) % 100)
        case 0x11: return Int((c.double("temperatureC", 25) * 4).rounded()) >> 2 & 0xFF
        case 0x12: return (Int((c.double("temperatureC", 25) * 4).rounded()) & 3) << 6
        default: return Int(c.state["r\(index)"] ?? (index == 0x0E ? 0x1C : 0))
        }
    }

    private func setRegister(_ c: inout StampContext, _ index: Int, _ value: Int) {
        guard index <= 6 else {
            c.state["r\(index)"] = Double(value)
            return
        }
        let current = now(c)
        var parts = Self.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: current)
        switch index {
        case 0: parts.second = Self.decimal(value & 0x7F)
        case 1: parts.minute = Self.decimal(value & 0x7F)
        case 2: parts.hour = Self.decimal(value & 0x3F)
        case 4: parts.day = Self.decimal(value & 0x3F)
        case 5: parts.month = Self.decimal(value & 0x1F)
        case 6: parts.year = 2000 + Self.decimal(value)
        default: return
        }
        guard let updated = Self.calendar.date(from: parts) else {
            return
        }
        c.state["offset"] = (c.state["offset"] ?? 0) + updated.timeIntervalSince(current)
    }

    /// SQW is open drain; it pulls low for the second half of each second when enabled.
    private func isSquareWaveLow(_ c: StampContext) -> Bool {
        let enabledByRegister = register(c, 0x0E) & 0x1C == 0
        guard c.string("squareWave", "Off") == "1 Hz" || enabledByRegister else {
            return false
        }
        return c.time - c.time.rounded(.down) >= 0.5
    }

    func stamp(_ c: inout StampContext) {
        I2CSlave.stamp(&c, ground: "gnd")
        if isPowered(c) {
            c.resistor("sqw", "gnd", isSquareWaveLow(c) ? 20 : openResistance)
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        I2CSlave.step(
            &c,
            ground: "gnd",
            address: 0x68,
            begin: { $0.state["received"] = 0 },
            write: { c, byte in
                if (c.state["received"] ?? 0) == 0 {
                    c.state["pointer"] = Double(byte % Self.registerCount)
                } else {
                    let pointer = Int(c.state["pointer"] ?? 0)
                    setRegister(&c, pointer, byte)
                    c.state["pointer"] = Double((pointer + 1) % Self.registerCount)
                }
                c.state["received"] = (c.state["received"] ?? 0) + 1
            },
            read: { c in
                let pointer = Int(c.state["pointer"] ?? 0)
                c.state["pointer"] = Double((pointer + 1) % Self.registerCount)
                return register(c, pointer)
            }
        )
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        busTelemetry(c, ground: "gnd")
    }
}
