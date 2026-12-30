import Foundation

/// Regulators, references, sensors, optics and bus-connected interface chips.
public struct PowerInterfacePack: ComponentPack {
    public let packID = "expansion.power_interface"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        [
            Self.lm317(),
            Self.schottky(),
            Self.tl431(),
            Self.acs712(),
            Self.multiplexer(),
            Self.shiftRegister(),
            Self.infraredLED(),
            Self.infraredPhotodiode(),
            Self.eeprom(),
            Self.realTimeClock()
        ]
    }

    private typealias ChipPin = (id: String, label: String, role: PinRole)

    private static func pin(_ id: String, _ label: String, _ x: Int, _ y: Int, _ role: PinRole = .passive) -> PinDefinition {
        PinDefinition(id: id, label: label, offset: GridPoint(x: x, y: y), role: role)
    }

    private static func part(
        _ typeID: String,
        _ displayName: String,
        prefix: String,
        category: ComponentCategory,
        summary: String,
        size: (width: Int, height: Int),
        pins: [PinDefinition],
        properties: [PropertySpec] = [],
        symbol: SymbolKind,
        model: String
    ) -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: typeID,
            displayName: displayName,
            shortPrefix: prefix,
            category: category,
            summary: summary,
            bodySize: GridSize(width: size.width, height: size.height),
            pins: pins,
            properties: properties,
            symbolKind: symbol,
            simulationModelID: model
        )
    }

    /// A DIP package: the first half of `pins` runs down the left side, the rest up the right side.
    private static func chip(
        _ typeID: String,
        _ displayName: String,
        _ summary: String,
        pins: [ChipPin],
        symbol: SymbolKind
    ) -> ComponentDescriptor {
        let half = pins.count / 2
        let definitions = pins.enumerated().map { index, entry in
            pin(entry.id, entry.label, index < half ? 0 : 4, index < half ? index + 1 : pins.count - index, entry.role)
        }
        return part(
            typeID, displayName, prefix: "U", category: .semiconductors, summary: summary,
            size: (4, half + 1), pins: definitions, symbol: symbol, model: typeID
        )
    }

    private static func lm317() -> ComponentDescriptor {
        part(
            "regulator_lm317", "LM317 Adjustable Regulator", prefix: "U", category: .power,
            summary: "Holds OUT 1.25 V above ADJ. Set the output with two resistors.",
            size: (4, 3),
            pins: [
                pin("in", "IN", 0, 1),
                pin("out", "OUT", 4, 1, .output),
                pin("adj", "ADJ", 2, 3)
            ],
            symbol: .lm317, model: "regulator_lm317"
        )
    }

    private static func schottky() -> ComponentDescriptor {
        part(
            "diode_1n5819", "Schottky Diode (1N5819)", prefix: "D", category: .diodesLEDs,
            summary: "Fast rectifier with a low forward drop of about 0.3 V.",
            size: (4, 2),
            pins: [
                pin("anode", "A", 0, 1, .anode),
                pin("cathode", "K", 4, 1, .cathode)
            ],
            properties: [
                PropertySpec(key: "forwardVoltage", label: "Forward Vf", defaultValue: .double(0.3), control: .numeric(min: 0.15, max: 0.6, step: 0.05, unit: "V"))
            ],
            symbol: .schottkyDiode, model: "schottky_diode"
        )
    }

    private static func tl431() -> ComponentDescriptor {
        part(
            "reference_tl431", "TL431 Shunt Reference", prefix: "U", category: .power,
            summary: "Sinks current to hold REF at 2.495 V above the anode.",
            size: (4, 3),
            pins: [
                pin("cathode", "K", 0, 1, .cathode),
                pin("anode", "A", 4, 1, .anode),
                pin("ref", "REF", 2, 3, .input)
            ],
            symbol: .tl431, model: "tl431"
        )
    }

    private static func acs712() -> ComponentDescriptor {
        part(
            "sensor_acs712", "ACS712 Current Sensor", prefix: "IS", category: .semiconductors,
            summary: "Isolated Hall sensor: OUT is 2.5 V plus 185 mV per amp from IP+ to IP−.",
            size: (6, 4),
            pins: [
                pin("ipPos", "IP+", 0, 1),
                pin("ipNeg", "IP−", 0, 3),
                pin("vcc", "VCC", 6, 1, .powerPositive),
                pin("out", "OUT", 6, 2, .output),
                pin("gnd", "GND", 6, 3, .ground)
            ],
            symbol: .acs712, model: "acs712"
        )
    }

    private static func multiplexer() -> ComponentDescriptor {
        chip(
            "ic_74hc4051", "74HC4051 8-Channel Analog Mux",
            "Connects Z to the one of Y0–Y7 picked by S0–S2 while EN is low.",
            pins: [
                ("y4", "Y4", .passive), ("y6", "Y6", .passive), ("z", "Z", .passive), ("y7", "Y7", .passive),
                ("y5", "Y5", .passive), ("en", "EN", .input), ("vee", "VEE", .passive), ("gnd", "GND", .ground),
                ("s2", "S2", .input), ("s1", "S1", .input), ("s0", "S0", .input), ("y3", "Y3", .passive),
                ("y0", "Y0", .passive), ("y1", "Y1", .passive), ("y2", "Y2", .passive), ("vcc", "VCC", .powerPositive)
            ],
            symbol: .ic74HC4051
        )
    }

    private static func shiftRegister() -> ComponentDescriptor {
        chip(
            "ic_74hc165", "74HC165 Shift Register",
            "8-bit parallel-in, serial-out: SH/LD low loads A–H, then each clock shifts towards QH.",
            pins: [
                ("shld", "SH/LD", .input), ("clk", "CLK", .input), ("e", "E", .input), ("f", "F", .input),
                ("g", "G", .input), ("h", "H", .input), ("nqh", "Q̄H", .output), ("gnd", "GND", .ground),
                ("qh", "QH", .output), ("ser", "SER", .input), ("a", "A", .input), ("b", "B", .input),
                ("c", "C", .input), ("d", "D", .input), ("inh", "INH", .input), ("vcc", "VCC", .powerPositive)
            ],
            symbol: .ic74HC165
        )
    }

    private static func infraredLED() -> ComponentDescriptor {
        part(
            "led_ir", "Infrared LED", prefix: "D", category: .diodesLEDs,
            summary: "940 nm emitter. Light reaches any IR photodiode within range.",
            size: (4, 2),
            pins: [
                pin("anode", "A", 0, 1, .anode),
                pin("cathode", "K", 4, 1, .cathode)
            ],
            properties: [
                PropertySpec(key: "range", label: "Range", defaultValue: .double(10), control: .numeric(min: 1, max: 100, step: 1, unit: "holes"))
            ],
            symbol: .irLED, model: "ir_led"
        )
    }

    private static func infraredPhotodiode() -> ComponentDescriptor {
        part(
            "photodiode_ir", "IR Photodiode Receiver", prefix: "PD", category: .diodesLEDs,
            summary: "Reverse bias it: received infrared drives current from K to A.",
            size: (4, 2),
            pins: [
                pin("anode", "A", 0, 1, .anode),
                pin("cathode", "K", 4, 1, .cathode)
            ],
            properties: [
                PropertySpec(key: "peakCurrent", label: "Full-Light Current", defaultValue: .double(0.0005), control: .numeric(min: 0.00001, max: 0.005, step: 0.00001, unit: "A")),
                PropertySpec(key: "ambient", label: "Ambient IR", defaultValue: .double(0), control: .slider(min: 0, max: 1, unit: "%"))
            ],
            symbol: .irPhotodiode, model: "ir_photodiode"
        )
    }

    private static func eeprom() -> ComponentDescriptor {
        chip(
            "ic_24lc256", "24LC256 I²C EEPROM",
            "32 KB serial memory at address 0x50 plus A2–A0. SDA and SCL need pull-up resistors.",
            pins: [
                ("a0", "A0", .input), ("a1", "A1", .input), ("a2", "A2", .input), ("vss", "VSS", .ground),
                ("sda", "SDA", .passive), ("scl", "SCL", .input), ("wp", "WP", .input), ("vcc", "VCC", .powerPositive)
            ],
            symbol: .eeprom24LC256
        )
    }

    private static func realTimeClock() -> ComponentDescriptor {
        part(
            "ic_ds3231", "DS3231 Real-Time Clock", prefix: "RTC", category: .semiconductors,
            summary: "Temperature-compensated clock module at I²C address 0x68.",
            size: (6, 7),
            pins: [
                pin("32k", "32K", 0, 1),
                pin("sqw", "SQW", 0, 2),
                pin("scl", "SCL", 0, 3, .input),
                pin("sda", "SDA", 0, 4),
                pin("vcc", "VCC", 0, 5, .powerPositive),
                pin("gnd", "GND", 0, 6, .ground)
            ],
            properties: [
                PropertySpec(key: "date", label: "Start Date", defaultValue: .string("2026-01-01"), control: .text),
                PropertySpec(key: "time", label: "Start Time", defaultValue: .string("12:00:00"), control: .text),
                PropertySpec(key: "squareWave", label: "SQW Output", defaultValue: .string("Off"), control: .picker(options: ["Off", "1 Hz"])),
                PropertySpec(key: "temperatureC", label: "Temperature", defaultValue: .double(25), control: .slider(min: -40, max: 85, unit: "°C"))
            ],
            symbol: .ds3231, model: "ic_ds3231"
        )
    }
}
