import Foundation

/// Analog, power, audio and display parts: counters, amplifiers, comparators, isolation and sensors.
public struct AnalogCommPack: ComponentPack {
    public let packID = "expansion.analog_comm"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        chipDescriptors + [
            Self.bridgeRectifier(),
            Self.transformer(),
            Self.solidStateRelay(),
            Self.quadSevenSegment(),
            Self.electretMicrophone()
        ]
    }

    private typealias ChipPin = (id: String, label: String, role: PinRole)

    /// A DIP package: the first half of `pins` runs down the left side, the rest up the right side.
    private static func chip(
        _ typeID: String,
        _ displayName: String,
        _ summary: String,
        pins: [ChipPin],
        properties: [PropertySpec] = [],
        symbol: SymbolKind
    ) -> ComponentDescriptor {
        let half = pins.count / 2
        let definitions = pins.enumerated().map { index, pin in
            PinDefinition(
                id: pin.id,
                label: pin.label,
                offset: GridPoint(x: index < half ? 0 : 4, y: index < half ? index + 1 : pins.count - index),
                role: pin.role
            )
        }
        return ComponentDescriptor(
            typeID: typeID,
            displayName: displayName,
            shortPrefix: "U",
            category: .semiconductors,
            summary: summary,
            bodySize: GridSize(width: 4, height: half + 1),
            pins: definitions,
            properties: properties,
            symbolKind: symbol,
            simulationModelID: typeID
        )
    }

    private var chipDescriptors: [ComponentDescriptor] {
        [
            Self.chip(
                "ic_cd4017", "CD4017 Decade Counter",
                "1-of-10 counter and divider with carry out, ideal for LED chasers.",
                pins: [
                    ("q5", "Q5", .output), ("q1", "Q1", .output), ("q0", "Q0", .output), ("q2", "Q2", .output),
                    ("q6", "Q6", .output), ("q7", "Q7", .output), ("q3", "Q3", .output), ("gnd", "GND", .ground),
                    ("q8", "Q8", .output), ("q4", "Q4", .output), ("q9", "Q9", .output), ("co", "CO", .output),
                    ("en", "EN", .input), ("clk", "CLK", .input), ("rst", "RST", .input), ("vcc", "VCC", .powerPositive)
                ],
                symbol: .cd4017
            ),
            Self.chip(
                "ic_74hc14", "74HC14 Hex Schmitt Inverter",
                "Six inverters with hysteresis, for cleaning slow signals and building oscillators.",
                pins: [
                    ("1a", "1A", .input), ("1y", "1Y", .output), ("2a", "2A", .input), ("2y", "2Y", .output),
                    ("3a", "3A", .input), ("3y", "3Y", .output), ("gnd", "GND", .ground), ("4y", "4Y", .output),
                    ("4a", "4A", .input), ("5y", "5Y", .output), ("5a", "5A", .input), ("6y", "6Y", .output),
                    ("6a", "6A", .input), ("vcc", "VCC", .powerPositive)
                ],
                properties: [
                    PropertySpec(key: "vtPlus", label: "Vt+ (× VCC)", defaultValue: .double(0.55), control: .slider(min: 0.4, max: 0.8, unit: "%")),
                    PropertySpec(key: "vtMinus", label: "Vt− (× VCC)", defaultValue: .double(0.33), control: .slider(min: 0.15, max: 0.4, unit: "%"))
                ],
                symbol: .ic74HC14
            ),
            Self.chip(
                "ic_lm358", "LM358 Dual Op-Amp",
                "Two single-supply operational amplifiers in an 8-pin DIP.",
                pins: [
                    ("1out", "1OUT", .output), ("1neg", "1IN−", .input), ("1pos", "1IN+", .input), ("gnd", "GND", .ground),
                    ("2pos", "2IN+", .input), ("2neg", "2IN−", .input), ("2out", "2OUT", .output), ("vcc", "VCC", .powerPositive)
                ],
                symbol: .lm358
            ),
            Self.chip(
                "ic_lm339", "LM339 Quad Comparator",
                "Four voltage comparators with open-collector outputs that need pull-up resistors.",
                pins: [
                    ("2out", "2OUT", .output), ("1out", "1OUT", .output), ("vcc", "VCC", .powerPositive),
                    ("1neg", "1IN−", .input), ("1pos", "1IN+", .input), ("2neg", "2IN−", .input), ("2pos", "2IN+", .input),
                    ("3neg", "3IN−", .input), ("3pos", "3IN+", .input), ("4neg", "4IN−", .input), ("4pos", "4IN+", .input),
                    ("gnd", "GND", .ground), ("4out", "4OUT", .output), ("3out", "3OUT", .output)
                ],
                symbol: .lm339
            ),
            Self.chip(
                "ic_lm386", "LM386 Audio Amplifier",
                "Low-voltage audio power amplifier with a gain from 20× to 200×.",
                pins: [
                    ("g1", "GAIN", .passive), ("inNeg", "IN−", .input), ("inPos", "IN+", .input), ("gnd", "GND", .ground),
                    ("out", "OUT", .output), ("vcc", "VS", .powerPositive), ("bypass", "BYP", .passive), ("g8", "GAIN", .passive)
                ],
                properties: [
                    PropertySpec(key: "gain", label: "Gain", defaultValue: .double(20), control: .numeric(min: 20, max: 200, step: 10, unit: "×"))
                ],
                symbol: .lm386
            )
        ]
    }

    // MARK: - Modules

    private static func bridgeRectifier() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "bridge_rectifier_db107",
            displayName: "Bridge Rectifier (DB107)",
            shortPrefix: "BR",
            category: .diodesLEDs,
            summary: "Four-pin full-wave rectifier package.",
            bodySize: GridSize(width: 4, height: 4),
            pins: [
                PinDefinition(id: "ac1", label: "AC", offset: GridPoint(x: 0, y: 1), role: .passive),
                PinDefinition(id: "ac2", label: "AC", offset: GridPoint(x: 0, y: 3), role: .passive),
                PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 4, y: 1), role: .cathode),
                PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 4, y: 3), role: .anode)
            ],
            properties: [
                PropertySpec(key: "forwardVoltage", label: "Forward Vf", defaultValue: .double(0.8), control: .numeric(min: 0.3, max: 1.2, step: 0.05, unit: "V"))
            ],
            symbolKind: .bridgeRectifier,
            simulationModelID: "bridge_rectifier"
        )
    }

    private static func transformer() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "transformer_ac",
            displayName: "Step-Down Transformer",
            shortPrefix: "T",
            category: .passives,
            summary: "Coupled windings set by their turns ratio. Passes AC and blocks DC.",
            bodySize: GridSize(width: 6, height: 4),
            pins: [
                PinDefinition(id: "p1", label: "P1", offset: GridPoint(x: 0, y: 1), role: .passive),
                PinDefinition(id: "p2", label: "P2", offset: GridPoint(x: 0, y: 3), role: .passive),
                PinDefinition(id: "s1", label: "S1", offset: GridPoint(x: 6, y: 1), role: .passive),
                PinDefinition(id: "s2", label: "S2", offset: GridPoint(x: 6, y: 3), role: .passive)
            ],
            properties: [
                PropertySpec(key: "primaryTurns", label: "Primary N1", defaultValue: .double(1000), control: .numeric(min: 1, max: 10_000, step: 10, unit: "turns")),
                PropertySpec(key: "secondaryTurns", label: "Secondary N2", defaultValue: .double(100), control: .numeric(min: 1, max: 10_000, step: 10, unit: "turns")),
                PropertySpec(key: "primaryInductance", label: "Primary L1", defaultValue: .double(10), control: .numeric(min: 0.001, max: 100, step: 0.5, unit: "H")),
                PropertySpec(key: "coupling", label: "Coupling k", defaultValue: .double(0.999), control: .numeric(min: 0, max: 0.999999, step: 0.001, unit: "")),
                PropertySpec(key: "windingResistance", label: "Winding R", defaultValue: .double(0.5), control: .numeric(min: 0.01, max: 100, step: 0.1, unit: "Ω"))
            ],
            symbolKind: .transformer,
            simulationModelID: "transformer"
        )
    }

    private static func solidStateRelay() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "relay_ssr",
            displayName: "Solid-State Relay",
            shortPrefix: "SSR",
            category: .switches,
            summary: "Optically isolated switch for AC or DC loads.",
            bodySize: GridSize(width: 6, height: 4),
            pins: [
                PinDefinition(id: "inPos", label: "IN+", offset: GridPoint(x: 0, y: 1), role: .anode),
                PinDefinition(id: "inNeg", label: "IN−", offset: GridPoint(x: 0, y: 3), role: .cathode),
                PinDefinition(id: "load1", label: "L1", offset: GridPoint(x: 6, y: 1), role: .passive),
                PinDefinition(id: "load2", label: "L2", offset: GridPoint(x: 6, y: 3), role: .passive)
            ],
            properties: [
                PropertySpec(key: "inputResistance", label: "Input R", defaultValue: .double(330), control: .numeric(min: 0, max: 10_000, step: 10, unit: "Ω")),
                PropertySpec(key: "onCurrent", label: "Turn-on Current", defaultValue: .double(0.005), control: .numeric(min: 0.001, max: 0.02, step: 0.001, unit: "A"))
            ],
            symbolKind: .solidStateRelay,
            simulationModelID: "relay_ssr"
        )
    }

    private static func quadSevenSegment() -> ComponentDescriptor {
        // The 12-pin pinout of a common-cathode module, plus a direct voltage input.
        let bottom: [ChipPin] = [
            ("e", "e", .input), ("d", "d", .input), ("dp", "dp", .input),
            ("c", "c", .input), ("g", "g", .input), ("d4", "D4", .input)
        ]
        let top: [ChipPin] = [
            ("d1", "D1", .input), ("a", "a", .input), ("f", "f", .input),
            ("d2", "D2", .input), ("d3", "D3", .input), ("b", "b", .input)
        ]
        var pins = [
            PinDefinition(id: "in", label: "IN", offset: GridPoint(x: 0, y: 2), role: .probe),
            PinDefinition(id: "gnd", label: "GND", offset: GridPoint(x: 0, y: 4), role: .ground)
        ]
        pins += bottom.enumerated().map { index, pin in
            PinDefinition(id: pin.id, label: pin.label, offset: GridPoint(x: 3 + index * 2, y: 6), role: pin.role)
        }
        pins += top.enumerated().map { index, pin in
            PinDefinition(id: pin.id, label: pin.label, offset: GridPoint(x: 3 + index * 2, y: 0), role: pin.role)
        }
        return ComponentDescriptor(
            typeID: "seven_segment_4digit",
            displayName: "4-Digit 7-Segment Display",
            shortPrefix: "DISP",
            category: .outputs,
            summary: "Shows the voltage on IN, a fixed value, or multiplexed common-cathode segments.",
            bodySize: GridSize(width: 16, height: 6),
            pins: pins,
            properties: [
                PropertySpec(key: "source", label: "Shows", defaultValue: .string("Auto"), control: .picker(options: ["Auto", "Voltage", "Value", "Segments"])),
                PropertySpec(key: "value", label: "Value", defaultValue: .double(0), control: .numeric(min: -999, max: 9999, step: 1, unit: ""))
            ],
            symbolKind: .quadSevenSegment,
            simulationModelID: "seven_segment_4digit"
        )
    }

    private static func electretMicrophone() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "microphone_electret",
            displayName: "Electret Microphone",
            shortPrefix: "MIC",
            category: .switches,
            summary: "Microphone module: a tone of adjustable level and frequency around half the supply.",
            bodySize: GridSize(width: 4, height: 4),
            pins: [
                PinDefinition(id: "vcc", label: "VCC", offset: GridPoint(x: 4, y: 1), role: .powerPositive),
                PinDefinition(id: "out", label: "OUT", offset: GridPoint(x: 4, y: 2), role: .output),
                PinDefinition(id: "gnd", label: "GND", offset: GridPoint(x: 4, y: 3), role: .ground)
            ],
            properties: [
                PropertySpec(key: "soundLevel", label: "Sound Level", defaultValue: .double(0.5), control: .slider(min: 0, max: 1, unit: "%")),
                PropertySpec(key: "frequencyHz", label: "Frequency", defaultValue: .double(5), control: .numeric(min: 0.5, max: 20_000, step: 0.5, unit: "Hz"))
            ],
            symbolKind: .electretMicrophone,
            simulationModelID: "microphone_electret"
        )
    }
}

/// Text and segment patterns for numeric 7-segment displays.
public enum SevenSegmentText {
    private static let patterns: [Character: String] = [
        "0": "abcdef", "1": "bc", "2": "abdeg", "3": "abcdg", "4": "bcfg",
        "5": "acdfg", "6": "acdefg", "7": "abc", "8": "abcdefg", "9": "abcdfg",
        "-": "g", "O": "abcdef", "F": "aefg", "L": "def", " ": ""
    ]

    /// Four digit positions, each with its segments. A decimal point is the segment "dp".
    public static func digits(for value: Double) -> [[String]] {
        var cells: [[String]] = []
        for character in text(for: value) {
            if character == "." {
                cells[cells.count - 1].append("dp")
            } else {
                cells.append((patterns[character] ?? "").map(String.init))
            }
        }
        return cells
    }

    /// The most precise rendering that fits four digits, right aligned.
    public static func text(for value: Double) -> String {
        guard value.isFinite else {
            return " OFL"
        }
        for decimals in stride(from: 3, through: 0, by: -1) {
            var candidate = String(format: "%.\(decimals)f", value)
            if candidate.hasPrefix("-"), !candidate.contains(where: { "123456789".contains($0) }) {
                candidate.removeFirst()
            }
            let width = candidate.filter { $0 != "." }.count
            if width <= 4 {
                return String(repeating: " ", count: 4 - width) + candidate
            }
        }
        return " OFL"
    }
}
