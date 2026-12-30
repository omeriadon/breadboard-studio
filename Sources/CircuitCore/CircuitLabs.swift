import Foundation

public enum LabDifficulty: String, CaseIterable, Sendable {
    case beginner = "Beginner"
    case intermediate = "Intermediate"
    case advanced = "Advanced"
}

/// What an objective measures. `LabVerifier` evaluates each case.
public enum LabCheck: Hashable, Sendable {
    case ledCurrent(minimum: Double, maximum: Double)
    case litWithoutWarnings
    case onlySupply(volts: Double)
    case meterVoltage(target: Double, tolerance: Double)
    case resistorCount(minimum: Int)
    case contains(typeID: String)
    case loadCurrent(volts: Double, tolerance: Double, minimum: Double)
    case collectorCurrent(minimum: Double)
    case baseCurrent(maximum: Double)
    case saturated(maximumVCE: Double)
    case switchesOff(maximumCurrent: Double)
    case cutoff(hertz: Double, tolerance: Double)
    case rollsOff(around: Double, decibels: Double)
    case chipPowered(typeID: String)
    case probeDrivenBy(typeID: String)
    case andTruthTable
    case ledsSequence(minimum: Int)
    case ledsProtected(maximumCurrent: Double)
    case bridgeFromAC
    case alwaysPositive(minimumMean: Double)
    case ripple(maximum: Double)
    case loaded(minimumCurrent: Double)
}

public struct LabObjective: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var check: LabCheck

    public init(id: String, title: String, check: LabCheck) {
        self.id = id
        self.title = title
        self.check = check
    }
}

public struct CircuitLab: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var difficulty: LabDifficulty
    public var category: String
    public var description: String
    /// The parts to start from, unwired. Meters labelled `VOUT` mark where the output is read.
    public var starterDocument: CircuitDocument
    public var objectives: [LabObjective]
    public var hints: [String]
}

/// Progressive hands-on labs.
public enum CircuitLabs {
    public static let all: [CircuitLab] = [
        safeLED, voltageDivider, regulatedSupply, transistorSwitch,
        lowPassFilter, andGate, ledChaser, bridgeRectifier
    ]

    public static func lab(id: String) -> CircuitLab? {
        all.first { $0.id == id }
    }

    private static func part(
        _ typeID: String,
        _ label: String,
        _ x: Int,
        _ y: Int,
        _ properties: [String: PropertyValue] = [:]
    ) -> ComponentInstance {
        ComponentInstance(typeID: typeID, label: label, position: GridPoint(x: x, y: y), properties: properties)
    }

    private static func starter(_ title: String, _ components: [ComponentInstance]) -> CircuitDocument {
        CircuitDocument(title: title, components: components)
    }

    private static let safeLED = CircuitLab(
        id: "safe_led_current",
        title: "Safe LED Current",
        difficulty: .beginner,
        category: "Basics",
        description: "Light the red LED from the 9 V battery without overdriving it.",
        starterDocument: starter("Safe LED Current", [
            part("battery_9v", "BAT1", 0, 2),
            part("led_red", "LED1", 16, 2),
            part("ground", "GND1", 0, 10)
        ]),
        objectives: [
            LabObjective(id: "current", title: "LED current is between 10 and 25 mA", check: .ledCurrent(minimum: 0.010, maximum: 0.025)),
            LabObjective(id: "clean", title: "The LED is lit with no rule-check warnings", check: .litWithoutWarnings)
        ],
        hints: [
            "A resistor in series sets the current.",
            "R = (9 V − 2 V) ÷ current."
        ]
    )

    private static let voltageDivider = CircuitLab(
        id: "voltage_divider",
        title: "Precision Voltage Divider",
        difficulty: .beginner,
        category: "Basics",
        description: "Make 3.3 V from a 9 V supply and read it on the VOUT meter.",
        starterDocument: starter("Precision Voltage Divider", [
            part("dc_voltage_source", "V1", 0, 2, ["voltage": .double(9)]),
            part("voltmeter", "VOUT", 24, 2),
            part("ground", "GND1", 0, 10)
        ]),
        objectives: [
            LabObjective(id: "supply", title: "The 9 V supply is the only power source", check: .onlySupply(volts: 9)),
            LabObjective(id: "output", title: "VOUT reads 3.3 V ± 0.15 V", check: .meterVoltage(target: 3.3, tolerance: 0.15)),
            LabObjective(id: "resistors", title: "Uses at least two resistors", check: .resistorCount(minimum: 2))
        ],
        hints: [
            "Two resistors in series share the supply in proportion to their values.",
            "Vout = 9 V × R2 ÷ (R1 + R2)."
        ]
    )

    private static let regulatedSupply = CircuitLab(
        id: "regulated_5v",
        title: "5V Regulated Bench Supply",
        difficulty: .intermediate,
        category: "Power",
        description: "Use an LM7805 to turn 9 V into a steady 5 V that can feed a load.",
        starterDocument: starter("5V Regulated Bench Supply", [
            part("battery_9v", "BAT1", 0, 2),
            part("regulator_lm7805", "REG1", 10, 2),
            part("voltmeter", "VOUT", 24, 2),
            part("ground", "GND1", 0, 14)
        ]),
        objectives: [
            LabObjective(id: "regulator", title: "Uses the LM7805", check: .contains(typeID: "regulator_lm7805")),
            LabObjective(id: "output", title: "VOUT reads 5.0 V ± 0.1 V", check: .meterVoltage(target: 5, tolerance: 0.1)),
            LabObjective(id: "load", title: "A load resistor draws at least 10 mA at 5 V", check: .loadCurrent(volts: 5, tolerance: 0.2, minimum: 0.010))
        ],
        hints: [
            "Battery positive goes to IN, and battery negative, GND and ground join together.",
            "A 220 Ω resistor from OUT to ground draws about 23 mA."
        ]
    )

    private static let transistorSwitch = CircuitLab(
        id: "npn_switch",
        title: "NPN Transistor Switch",
        difficulty: .intermediate,
        category: "Transistors",
        description: "Control a load of more than 10 mA with a base current under 1 mA.",
        starterDocument: starter("NPN Transistor Switch", [
            part("dc_voltage_source", "V1", 0, 2, ["voltage": .double(5)]),
            part("switch_spst", "SW1", 10, 2),
            part("npn_bjt", "Q1", 22, 6),
            part("ground", "GND1", 0, 12)
        ]),
        objectives: [
            LabObjective(id: "load", title: "Collector current is over 10 mA with SW1 closed", check: .collectorCurrent(minimum: 0.010)),
            LabObjective(id: "base", title: "Base current is under 1 mA", check: .baseCurrent(maximum: 0.001)),
            LabObjective(id: "saturated", title: "The transistor is fully on (VCE under 0.5 V)", check: .saturated(maximumVCE: 0.5)),
            LabObjective(id: "off", title: "Opening SW1 turns the load off", check: .switchesOff(maximumCurrent: 0.000_1))
        ],
        hints: [
            "Put the load between the supply and the collector, and ground the emitter.",
            "A 270 Ω load and a 10 kΩ base resistor work well."
        ]
    )

    private static let lowPassFilter = CircuitLab(
        id: "rc_low_pass",
        title: "RC Low-Pass Filter",
        difficulty: .intermediate,
        category: "Analog",
        description: "Build a filter from FG1 to the VOUT meter with its −3 dB point near 720 Hz.",
        starterDocument: starter("RC Low-Pass Filter", [
            part("function_generator", "FG1", 0, 2, ["amplitude": .double(1), "frequency": .double(100)]),
            part("voltmeter", "VOUT", 24, 2),
            part("ground", "GND1", 0, 12)
        ]),
        objectives: [
            LabObjective(id: "resistor", title: "Uses a resistor", check: .resistorCount(minimum: 1)),
            LabObjective(id: "cutoff", title: "Cutoff is 720 Hz ± 10%", check: .cutoff(hertz: 720, tolerance: 72)),
            LabObjective(id: "lowpass", title: "High frequencies are reduced", check: .rollsOff(around: 720, decibels: 15))
        ],
        hints: [
            "The resistor is in series and the capacitor goes from the output to ground.",
            "f = 1 ÷ (2π R C). Try 2.2 kΩ with 100 nF."
        ]
    )

    private static let andGate = CircuitLab(
        id: "logic_and",
        title: "Logic Gate Verification",
        difficulty: .intermediate,
        category: "Digital",
        description: "Wire a 74HC08 AND gate to two switches and show its output on a logic probe.",
        starterDocument: starter("Logic Gate Verification", [
            part("dc_voltage_source", "V1", 0, 2, ["voltage": .double(5)]),
            part("switch_spst", "SW_A", 10, 2),
            part("switch_spst", "SW_B", 10, 8),
            part("ic_74hc08", "U1", 24, 2),
            part("logic_probe", "Y", 34, 2),
            part("ground", "GND1", 0, 14)
        ]),
        objectives: [
            LabObjective(id: "power", title: "The 74HC08 is powered", check: .chipPowered(typeID: "ic_74hc08")),
            LabObjective(id: "probe", title: "The probe reads a 74HC08 output", check: .probeDrivenBy(typeID: "ic_74hc08")),
            LabObjective(id: "table", title: "The truth table matches AND", check: .andTruthTable)
        ],
        hints: [
            "Connect each switch between 5 V and a gate input.",
            "An open switch leaves the input floating: add a pull-down resistor to ground."
        ]
    )

    private static let ledChaser = CircuitLab(
        id: "cd4017_chaser",
        title: "CD4017 LED Chaser",
        difficulty: .advanced,
        category: "Digital",
        description: "Clock a CD4017 so that LEDs light one after another.",
        starterDocument: starter("CD4017 LED Chaser", [
            part("dc_voltage_source", "V1", 0, 2, ["voltage": .double(5)]),
            part("clock_generator", "CLK1", 10, 2, ["frequencyHz": .double(5)]),
            part("ic_cd4017", "U1", 22, 2),
            part("ground", "GND1", 0, 16)
        ]),
        objectives: [
            LabObjective(id: "power", title: "The CD4017 is powered", check: .chipPowered(typeID: "ic_cd4017")),
            LabObjective(id: "sequence", title: "At least four LEDs light one at a time", check: .ledsSequence(minimum: 4)),
            LabObjective(id: "protected", title: "No LED draws more than 25 mA", check: .ledsProtected(maximumCurrent: 0.025))
        ],
        hints: [
            "CLK1 OUT drives CLK; EN and RST go to ground.",
            "The LEDs can share one series resistor on their common cathode."
        ]
    )

    private static let bridgeRectifier = CircuitLab(
        id: "bridge_rectifier",
        title: "Full-Wave Bridge Rectifier",
        difficulty: .advanced,
        category: "Power",
        description: "Turn the 50 Hz AC from FG1 into smooth DC across a load, read on VOUT.",
        starterDocument: starter("Full-Wave Bridge Rectifier", [
            part("function_generator", "FG1", 0, 2, ["amplitude": .double(12), "frequency": .double(50)]),
            part("bridge_rectifier_db107", "BR1", 12, 2),
            part("voltmeter", "VOUT", 34, 2),
            part("ground", "GND1", 20, 12)
        ]),
        objectives: [
            LabObjective(id: "bridge", title: "A bridge rectifier is fed from AC", check: .bridgeFromAC),
            LabObjective(id: "positive", title: "Output stays positive, averaging at least 6 V", check: .alwaysPositive(minimumMean: 6)),
            LabObjective(id: "ripple", title: "Ripple is 1 V peak to peak or less", check: .ripple(maximum: 1)),
            LabObjective(id: "load", title: "The load draws at least 5 mA", check: .loaded(minimumCurrent: 0.005))
        ],
        hints: [
            "FG1 goes to the two AC pins. Ground the − output, not the generator.",
            "Add a large capacitor, such as 470 µF, across the load."
        ]
    )
}
