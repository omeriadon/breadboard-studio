import Foundation

/// JFETs, thyristors, protection parts, converters and mixed-signal chips.
///
/// The 1N5819, TL431, 74HC74, 74HC161 and 74HC138 already ship in other packs and are not repeated.
public struct ProElectronicsPack: ComponentPack {
    public let packID = "expansion.pro_electronics"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        [
            Self.jfet(isPChannel: false),
            Self.jfet(isPChannel: true),
            Self.varactor(),
            Self.triac(),
            Self.thyristor(),
            Self.darlington(),
            Self.suppressor(),
            Self.instrumentationAmplifier(),
            Self.buckConverter(),
            Self.boostConverter(),
            Self.currentSource(),
            Self.polyfuse(),
            Self.jkFlipFlop(),
            Self.analogMultiplexer(),
            Self.digitalToAnalog()
        ]
    }

    private typealias ChipPin = (id: String, label: String, role: PinRole)

    private static func pin(_ id: String, _ label: String, _ x: Int, _ y: Int, _ role: PinRole = .passive) -> PinDefinition {
        PinDefinition(id: id, label: label, offset: GridPoint(x: x, y: y), role: role)
    }

    private static func numeric(
        _ key: String,
        _ label: String,
        _ value: Double,
        _ min: Double,
        _ max: Double,
        _ step: Double,
        _ unit: String
    ) -> PropertySpec {
        PropertySpec(key: key, label: label, defaultValue: .double(value), control: .numeric(min: min, max: max, step: step, unit: unit))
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
        properties: [PropertySpec] = []
    ) -> ComponentDescriptor {
        let half = pins.count / 2
        let definitions = pins.enumerated().map { index, entry in
            pin(entry.id, entry.label, index < half ? 0 : 4, index < half ? index + 1 : pins.count - index, entry.role)
        }
        return part(
            typeID, displayName, prefix: "U", category: .semiconductors, summary: summary,
            size: (4, half + 1), pins: definitions, properties: properties, symbol: .customIC, model: typeID
        )
    }

    // MARK: - Semiconductors

    private static func jfet(isPChannel: Bool) -> ComponentDescriptor {
        let top = isPChannel ? pin("source", "S", 2, 0, .source) : pin("drain", "D", 2, 0, .drain)
        let bottom = isPChannel ? pin("drain", "D", 2, 3, .drain) : pin("source", "S", 2, 3, .source)
        return part(
            isPChannel ? "jfet_p" : "jfet_n",
            isPChannel ? "P-Channel JFET (2N5460)" : "N-Channel JFET (2N5457)",
            prefix: "J", category: .semiconductors,
            summary: "Depletion-mode JFET: on at zero gate voltage, pinched off by reverse gate bias.",
            size: (3, 3),
            pins: [top, pin("gate", "G", 0, 1, .gate), bottom],
            properties: [
                numeric("pinchOff", "|Vp|", 3, 0.3, 10, 0.1, "V"),
                numeric("idss", "Idss", 0.003, 0.0001, 0.1, 0.0005, "A"),
                numeric("lambda", "Lambda", 0.01, 0, 0.2, 0.005, "1/V")
            ],
            symbol: .nMosfet, model: isPChannel ? "p_jfet" : "n_jfet"
        )
    }

    private static func varactor() -> ComponentDescriptor {
        part(
            "varactor_diode", "Varactor Diode (BB112)", prefix: "D", category: .diodesLEDs,
            summary: "Tuning diode: junction capacitance falls as reverse voltage rises.",
            size: (4, 2),
            pins: [pin("anode", "A", 0, 1, .anode), pin("cathode", "K", 4, 1, .cathode)],
            properties: [
                numeric("capacitance", "C at 0 V", 500e-12, 1e-12, 10e-9, 10e-12, "F"),
                numeric("junctionPotential", "Vj", 0.7, 0.3, 2, 0.05, "V"),
                numeric("grading", "Grading", 0.5, 0.2, 2, 0.05, "")
            ],
            symbol: .diode, model: "varactor"
        )
    }

    private static func triac() -> ComponentDescriptor {
        part(
            "triac_bt136", "TRIAC (BT136)", prefix: "TR", category: .semiconductors,
            summary: "Bidirectional switch: a gate pulse latches it on until the current drops away.",
            size: (4, 3),
            pins: [pin("mt2", "MT2", 2, 0), pin("gate", "G", 0, 2, .gate), pin("mt1", "MT1", 2, 3)],
            properties: [
                numeric("gateTrigger", "Gate trigger", 0.01, 0.001, 0.1, 0.001, "A"),
                numeric("holdingCurrent", "Holding current", 0.01, 0.001, 0.1, 0.001, "A")
            ],
            symbol: .customIC, model: "triac"
        )
    }

    private static func thyristor() -> ComponentDescriptor {
        part(
            "scr_thyristor", "SCR Thyristor (C106)", prefix: "TH", category: .semiconductors,
            summary: "A gate pulse latches conduction from anode to cathode until the current drops away.",
            size: (4, 3),
            pins: [pin("anode", "A", 2, 0, .anode), pin("gate", "G", 0, 2, .gate), pin("cathode", "K", 2, 3, .cathode)],
            properties: [
                numeric("gateTrigger", "Gate trigger", 0.0002, 0.00001, 0.1, 0.0001, "A"),
                numeric("holdingCurrent", "Holding current", 0.005, 0.0005, 0.1, 0.0005, "A")
            ],
            symbol: .customIC, model: "scr"
        )
    }

    private static func darlington() -> ComponentDescriptor {
        part(
            "darlington_npn", "Darlington NPN (TIP120)", prefix: "Q", category: .semiconductors,
            summary: "Two transistors in one: very high gain, about 1.4 V from base to emitter.",
            size: (3, 3),
            pins: [
                pin("collector", "C", 2, 0, .collector),
                pin("base", "B", 0, 1, .base),
                pin("emitter", "E", 2, 3, .emitter)
            ],
            properties: [numeric("beta", "Gain (hFE)", 1000, 100, 20000, 100, "")],
            symbol: .npnTransistor, model: "darlington_npn"
        )
    }

    private static func suppressor() -> ComponentDescriptor {
        part(
            "tvs_diode", "TVS Diode (P6KE6.8)", prefix: "D", category: .diodesLEDs,
            summary: "Clamps voltage spikes above its breakdown voltage.",
            size: (4, 2),
            pins: [pin("anode", "A", 0, 1, .anode), pin("cathode", "K", 4, 1, .cathode)],
            properties: [
                numeric("breakdownVoltage", "Breakdown", 6.8, 3, 400, 0.1, "V"),
                numeric("dynamicResistance", "Clamp R", 0.5, 0.01, 50, 0.1, "Ω"),
                PropertySpec(key: "bidirectional", label: "Bidirectional", defaultValue: .bool(false), control: .toggle)
            ],
            symbol: .zenerDiode, model: "tvs"
        )
    }

    // MARK: - Analog and power

    private static func instrumentationAmplifier() -> ComponentDescriptor {
        chip(
            "ic_ina128", "INA128 Instrumentation Amp",
            "Gain is 1 + 50 kΩ / RG, set by a resistor between the two RG pins.",
            pins: [
                ("rg1", "RG", .passive), ("inNeg", "IN−", .input), ("inPos", "IN+", .input), ("vee", "V−", .ground),
                ("ref", "REF", .input), ("out", "OUT", .output), ("vcc", "V+", .powerPositive), ("rg2", "RG", .passive)
            ]
        )
    }

    private static func converter(
        _ typeID: String,
        _ displayName: String,
        _ summary: String,
        output: Double,
        range: (min: Double, max: Double),
        efficiency: Double
    ) -> ComponentDescriptor {
        part(
            typeID, displayName, prefix: "U", category: .power, summary: summary,
            size: (4, 4),
            pins: [
                pin("in", "IN", 0, 1),
                pin("en", "EN", 0, 3, .input),
                pin("out", "OUT", 4, 1, .output),
                pin("gnd", "GND", 4, 3, .ground)
            ],
            properties: [
                numeric("outputVoltage", "Output", output, range.min, range.max, 0.1, "V"),
                numeric("efficiency", "Efficiency", efficiency, 0.5, 0.99, 0.01, "")
            ],
            symbol: .customIC, model: typeID
        )
    }

    private static func buckConverter() -> ComponentDescriptor {
        converter(
            "buck_lm2596", "LM2596 Buck Module", "Steps a higher voltage down efficiently, up to 3 A.",
            output: 5, range: (1.2, 37), efficiency: 0.85
        )
    }

    private static func boostConverter() -> ComponentDescriptor {
        converter(
            "boost_mt3608", "MT3608 Boost Module", "Steps a lower voltage up, up to 28 V.",
            output: 12, range: (2, 28), efficiency: 0.9
        )
    }

    private static func currentSource() -> ComponentDescriptor {
        part(
            "current_source", "DC Current Source", prefix: "I", category: .power,
            summary: "Drives a set current out of + up to its compliance voltage.",
            size: (4, 3),
            pins: [pin("pos", "+", 4, 1, .powerPositive), pin("neg", "−", 0, 1, .ground)],
            properties: [
                numeric("current", "Current", 0.01, 0, 5, 0.001, "A"),
                numeric("compliance", "Compliance", 30, 1, 1000, 1, "V")
            ],
            symbol: .customIC, model: "current_source"
        )
    }

    private static func polyfuse() -> ComponentDescriptor {
        part(
            "polyfuse_ptc", "Resettable PTC Fuse", prefix: "F", category: .passives,
            summary: "Heats and goes high-resistance on overcurrent, then resets once power is removed.",
            size: (4, 2),
            pins: [pin("a", "1", 0, 1), pin("b", "2", 4, 1)],
            properties: [
                numeric("tripCurrent", "Trip current", 1, 0.05, 20, 0.05, "A"),
                numeric("resistance", "Cold R", 0.2, 0.01, 10, 0.01, "Ω"),
                numeric("thermalTime", "Thermal time", 0.5, 0.001, 30, 0.1, "s")
            ],
            symbol: .fuse, model: "polyfuse"
        )
    }

    // MARK: - Logic and mixed signal

    private static func jkFlipFlop() -> ComponentDescriptor {
        chip(
            "ic_74hc73", "74HC73 Dual JK Flip-Flop",
            "Two JK flip-flops that act on the falling clock edge, with active-low clear.",
            pins: [
                ("1clk", "1CLK", .input), ("1clr", "1CLR", .input), ("1k", "1K", .input), ("vcc", "VCC", .powerPositive),
                ("2clk", "2CLK", .input), ("2clr", "2CLR", .input), ("2j", "2J", .input), ("2nq", "2Q̄", .output),
                ("2q", "2Q", .output), ("2k", "2K", .input), ("gnd", "GND", .ground), ("1q", "1Q", .output),
                ("1nq", "1Q̄", .output), ("1j", "1J", .input)
            ]
        )
    }

    private static func analogMultiplexer() -> ComponentDescriptor {
        chip(
            "ic_cd4051", "CD4051 8-Channel Analog Mux",
            "Connects Z to the one of Y0–Y7 picked by S0–S2 while EN is low.",
            pins: [
                ("y4", "Y4", .passive), ("y6", "Y6", .passive), ("z", "Z", .passive), ("y7", "Y7", .passive),
                ("y5", "Y5", .passive), ("en", "EN", .input), ("vee", "VEE", .passive), ("gnd", "VSS", .ground),
                ("s2", "C", .input), ("s1", "B", .input), ("s0", "A", .input), ("y3", "Y3", .passive),
                ("y0", "Y0", .passive), ("y1", "Y1", .passive), ("y2", "Y2", .passive), ("vcc", "VDD", .powerPositive)
            ]
        )
    }

    private static func digitalToAnalog() -> ComponentDescriptor {
        chip(
            "ic_dac8", "8-Bit R-2R DAC",
            "OUT is VREF × code / 256, with D0 the least significant bit.",
            pins: [
                ("d0", "D0", .input), ("d1", "D1", .input), ("d2", "D2", .input), ("d3", "D3", .input),
                ("d4", "D4", .input), ("d5", "D5", .input), ("d6", "D6", .input), ("d7", "D7", .input),
                ("gnd", "GND", .ground), ("vref", "VREF", .input), ("out", "OUT", .output), ("vcc", "VCC", .powerPositive)
            ]
        )
    }
}
