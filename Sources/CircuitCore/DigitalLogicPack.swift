import Foundation

/// 74HC and CD4000 logic chips, a character LCD, a logic probe and a clock source.
public struct DigitalLogicPack: ComponentPack {
    public let packID = "expansion.digital_logic"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        chipDescriptors + [Self.characterLCD(), Self.logicProbe(), Self.clockGenerator()]
    }

    private typealias ChipPin = (id: String, label: String, role: PinRole)

    /// A DIP package: the first half of `pins` runs down the left side, the rest up the right side.
    private static func chip(
        _ typeID: String,
        _ displayName: String,
        _ summary: String,
        pins: [ChipPin],
        symbol: SymbolKind,
        model: String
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
            symbolKind: symbol,
            simulationModelID: model
        )
    }

    private var chipDescriptors: [ComponentDescriptor] {
        [
            Self.chip(
                "ic_74hc08", "74HC08 Quad AND",
                "Four 2-input AND gates in a 14-pin DIP.",
                pins: [
                    ("1a", "1A", .input),
                    ("1b", "1B", .input),
                    ("1y", "1Y", .output),
                    ("2a", "2A", .input),
                    ("2b", "2B", .input),
                    ("2y", "2Y", .output),
                    ("gnd", "GND", .ground),
                    ("3y", "3Y", .output),
                    ("3a", "3A", .input),
                    ("3b", "3B", .input),
                    ("4y", "4Y", .output),
                    ("4a", "4A", .input),
                    ("4b", "4B", .input),
                    ("vcc", "VCC", .powerPositive)
                ],
                symbol: .ic74HC08, model: "ic_74hc08"
            ),
            Self.chip(
                "ic_74hc32", "74HC32 Quad OR",
                "Four 2-input OR gates in a 14-pin DIP.",
                pins: [
                    ("1a", "1A", .input),
                    ("1b", "1B", .input),
                    ("1y", "1Y", .output),
                    ("2a", "2A", .input),
                    ("2b", "2B", .input),
                    ("2y", "2Y", .output),
                    ("gnd", "GND", .ground),
                    ("3y", "3Y", .output),
                    ("3a", "3A", .input),
                    ("3b", "3B", .input),
                    ("4y", "4Y", .output),
                    ("4a", "4A", .input),
                    ("4b", "4B", .input),
                    ("vcc", "VCC", .powerPositive)
                ],
                symbol: .ic74HC32, model: "ic_74hc32"
            ),
            Self.chip(
                "ic_74hc86", "74HC86 Quad XOR",
                "Four 2-input XOR gates in a 14-pin DIP.",
                pins: [
                    ("1a", "1A", .input),
                    ("1b", "1B", .input),
                    ("1y", "1Y", .output),
                    ("2a", "2A", .input),
                    ("2b", "2B", .input),
                    ("2y", "2Y", .output),
                    ("gnd", "GND", .ground),
                    ("3y", "3Y", .output),
                    ("3a", "3A", .input),
                    ("3b", "3B", .input),
                    ("4y", "4Y", .output),
                    ("4a", "4A", .input),
                    ("4b", "4B", .input),
                    ("vcc", "VCC", .powerPositive)
                ],
                symbol: .ic74HC86, model: "ic_74hc86"
            ),
            Self.chip(
                "ic_74hc02", "74HC02 Quad NOR",
                "Four 2-input NOR gates in a 14-pin DIP.",
                pins: [
                    ("1y", "1Y", .output),
                    ("1a", "1A", .input),
                    ("1b", "1B", .input),
                    ("2y", "2Y", .output),
                    ("2a", "2A", .input),
                    ("2b", "2B", .input),
                    ("gnd", "GND", .ground),
                    ("3a", "3A", .input),
                    ("3b", "3B", .input),
                    ("3y", "3Y", .output),
                    ("4a", "4A", .input),
                    ("4b", "4B", .input),
                    ("4y", "4Y", .output),
                    ("vcc", "VCC", .powerPositive)
                ],
                symbol: .ic74HC02, model: "ic_74hc02"
            ),
            Self.chip(
                "ic_74hc74", "74HC74 Dual D Flip-Flop",
                "Two rising-edge D flip-flops with active-low SET and RST.",
                pins: [
                    ("1rst", "1RST", .input),
                    ("1d", "1D", .input),
                    ("1clk", "1CLK", .input),
                    ("1set", "1SET", .input),
                    ("1q", "1Q", .output),
                    ("1nq", "1Q̄", .output),
                    ("gnd", "GND", .ground),
                    ("2nq", "2Q̄", .output),
                    ("2q", "2Q", .output),
                    ("2set", "2SET", .input),
                    ("2clk", "2CLK", .input),
                    ("2d", "2D", .input),
                    ("2rst", "2RST", .input),
                    ("vcc", "VCC", .powerPositive)
                ],
                symbol: .ic74HC74, model: "ic_74hc74"
            ),
            Self.chip(
                "ic_74hc595", "74HC595 Shift Register",
                "8-bit serial-in, parallel-out shift register with an output latch.",
                pins: [
                    ("q1", "Q1", .output),
                    ("q2", "Q2", .output),
                    ("q3", "Q3", .output),
                    ("q4", "Q4", .output),
                    ("q5", "Q5", .output),
                    ("q6", "Q6", .output),
                    ("q7", "Q7", .output),
                    ("gnd", "GND", .ground),
                    ("q7s", "Q7'", .output),
                    ("srclr", "CLR", .input),
                    ("srclk", "SRCLK", .input),
                    ("rclk", "RCLK", .input),
                    ("oe", "OE", .input),
                    ("ser", "SER", .input),
                    ("q0", "Q0", .output),
                    ("vcc", "VCC", .powerPositive)
                ],
                symbol: .ic74HC595, model: "ic_74hc595"
            ),
            Self.chip(
                "ic_74hc161", "74HC161 4-Bit Counter",
                "Synchronous binary counter with asynchronous clear, parallel load and carry out.",
                pins: [
                    ("clr", "CLR", .input),
                    ("clk", "CLK", .input),
                    ("d0", "D0", .input),
                    ("d1", "D1", .input),
                    ("d2", "D2", .input),
                    ("d3", "D3", .input),
                    ("en", "EN", .input),
                    ("gnd", "GND", .ground),
                    ("load", "LOAD", .input),
                    ("ent", "ENT", .input),
                    ("q3", "Q3", .output),
                    ("q2", "Q2", .output),
                    ("q1", "Q1", .output),
                    ("q0", "Q0", .output),
                    ("rco", "RCO", .output),
                    ("vcc", "VCC", .powerPositive)
                ],
                symbol: .ic74HC161, model: "ic_74hc161"
            ),
            Self.chip(
                "ic_74hc138", "74HC138 3-to-8 Decoder",
                "Drives one of eight active-low outputs from a 3-bit address.",
                pins: [
                    ("a0", "A0", .input),
                    ("a1", "A1", .input),
                    ("a2", "A2", .input),
                    ("e1", "E1̄", .input),
                    ("e2", "E2̄", .input),
                    ("e3", "E3", .input),
                    ("y7", "Y7", .output),
                    ("gnd", "GND", .ground),
                    ("y6", "Y6", .output),
                    ("y5", "Y5", .output),
                    ("y4", "Y4", .output),
                    ("y3", "Y3", .output),
                    ("y2", "Y2", .output),
                    ("y1", "Y1", .output),
                    ("y0", "Y0", .output),
                    ("vcc", "VCC", .powerPositive)
                ],
                symbol: .ic74HC138, model: "ic_74hc138"
            ),
            Self.chip(
                "ic_cd4511", "CD4511 BCD to 7-Segment",
                "BCD latch, decoder and driver for a common-cathode 7-segment display.",
                pins: [
                    ("in_b", "B", .input),
                    ("in_c", "C", .input),
                    ("lt", "LT", .input),
                    ("bl", "BL", .input),
                    ("le", "LE", .input),
                    ("in_d", "D", .input),
                    ("in_a", "A", .input),
                    ("gnd", "GND", .ground),
                    ("e", "e", .output),
                    ("d", "d", .output),
                    ("c", "c", .output),
                    ("b", "b", .output),
                    ("a", "a", .output),
                    ("g", "g", .output),
                    ("f", "f", .output),
                    ("vcc", "VCC", .powerPositive)
                ],
                symbol: .cd4511, model: "ic_cd4511"
            )
        ]
    }

    // MARK: - Displays, Probes & Sources

    private static func characterLCD() -> ComponentDescriptor {
        let names: [ChipPin] = [
            ("vss", "VSS", .ground), ("vdd", "VDD", .powerPositive), ("vo", "VO", .passive),
            ("rs", "RS", .input), ("rw", "RW", .input), ("e", "E", .input),
            ("d4", "D4", .input), ("d5", "D5", .input), ("d6", "D6", .input), ("d7", "D7", .input)
        ]
        return ComponentDescriptor(
            typeID: "lcd_1602",
            displayName: "16×2 Character LCD (HD44780)",
            shortPrefix: "LCD",
            category: .outputs,
            summary: "Backlit 2×16 dot-matrix display showing your own two lines of text when powered.",
            bodySize: GridSize(width: 12, height: 6),
            pins: names.enumerated().map { index, pin in
                PinDefinition(id: pin.id, label: pin.label, offset: GridPoint(x: index + 1, y: 6), role: pin.role)
            },
            properties: [
                PropertySpec(key: "line1", label: "Line 1", defaultValue: .string("Hello, World!"), control: .text),
                PropertySpec(key: "line2", label: "Line 2", defaultValue: .string("Breadboard"), control: .text),
                PropertySpec(key: "backlight", label: "Backlight", defaultValue: .string("Green"), control: .picker(options: ["Green", "Blue"]))
            ],
            symbolKind: .lcd1602,
            simulationModelID: "lcd_1602"
        )
    }

    private static func logicProbe() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "logic_probe",
            displayName: "Logic Probe",
            shortPrefix: "LP",
            category: .outputs,
            summary: "One-pin probe showing HIGH, LOW, FLOAT or PULSE while simulating.",
            bodySize: GridSize(width: 3, height: 2),
            pins: [
                PinDefinition(id: "in", label: "IN", offset: GridPoint(x: 0, y: 1), role: .probe)
            ],
            symbolKind: .logicProbe,
            simulationModelID: "logic_probe"
        )
    }

    private static func clockGenerator() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "clock_generator",
            displayName: "Clock Generator",
            shortPrefix: "CLK",
            category: .power,
            summary: "3.3 V or 5 V square wave with adjustable frequency and duty cycle.",
            bodySize: GridSize(width: 4, height: 3),
            pins: [
                PinDefinition(id: "out", label: "OUT", offset: GridPoint(x: 4, y: 1), role: .output),
                PinDefinition(id: "gnd", label: "GND", offset: GridPoint(x: 0, y: 1), role: .ground)
            ],
            properties: [
                PropertySpec(key: "frequencyHz", label: "Frequency", defaultValue: .double(1.0), control: .numeric(min: 0.1, max: 1_000.0, step: 0.1, unit: "Hz")),
                PropertySpec(key: "dutyCycle", label: "Duty Cycle", defaultValue: .double(0.5), control: .slider(min: 0.05, max: 0.95, unit: "%")),
                PropertySpec(key: "voltage", label: "Voltage", defaultValue: .string("5V"), control: .picker(options: ["3.3V", "5V"]))
            ],
            symbolKind: .clockGenerator,
            simulationModelID: "clock_generator"
        )
    }
}
