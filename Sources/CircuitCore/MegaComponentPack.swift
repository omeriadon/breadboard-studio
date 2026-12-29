import Foundation

/// Voltage regulators, sensors, displays, actuators and interface ICs.
public struct MegaComponentPack: ComponentPack {
    public let packID = "expansion.mega"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        powerDescriptors + inputDescriptors + outputDescriptors + interfaceDescriptors
    }

    // MARK: - Layout Helpers

    private static func pin(_ id: String, _ label: String, _ x: Int, _ y: Int, _ role: PinRole = .passive) -> PinDefinition {
        PinDefinition(id: id, label: label, offset: GridPoint(x: x, y: y), role: role)
    }

    private static func part(
        _ typeID: String,
        _ displayName: String,
        _ shortPrefix: String,
        _ category: ComponentCategory,
        _ summary: String,
        size: (width: Int, height: Int),
        pins: [PinDefinition],
        properties: [PropertySpec] = [],
        symbol: SymbolKind,
        model: String,
        isInteractive: Bool = false
    ) -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: typeID,
            displayName: displayName,
            shortPrefix: shortPrefix,
            category: category,
            summary: summary,
            bodySize: GridSize(width: size.width, height: size.height),
            pins: pins,
            properties: properties,
            symbolKind: symbol,
            simulationModelID: model,
            isInteractive: isInteractive
        )
    }

    private static func toggle(_ key: String, _ label: String) -> PropertySpec {
        PropertySpec(key: key, label: label, defaultValue: .bool(false), control: .toggle)
    }

    /// A 0…1 slider shown as a percentage.
    private static func percent(_ key: String, _ label: String, _ value: Double) -> PropertySpec {
        PropertySpec(key: key, label: label, defaultValue: .double(value), control: .slider(min: 0.0, max: 1.0, unit: "%"))
    }

    private static func resistance(_ key: String, _ label: String, _ value: Double, max: Double) -> PropertySpec {
        PropertySpec(key: key, label: label, defaultValue: .double(value), control: .numeric(min: 0.01, max: max, step: 0.1, unit: "Ω"))
    }

    // MARK: - Power & Regulators

    private var powerDescriptors: [ComponentDescriptor] {
        let regulatorPins = [
            Self.pin("in", "IN", 0, 1),
            Self.pin("gnd", "GND", 2, 3, .ground),
            Self.pin("out", "OUT", 4, 1, .output)
        ]
        let supplyPins = [
            Self.pin("pos", "+", 4, 1, .powerPositive),
            Self.pin("neg", "−", 0, 1, .ground)
        ]

        return [
            Self.part(
                "regulator_lm7805", "LM7805 (5V Regulator)", "REG", .power,
                "Linear regulator: 5.0 V out from 7 V or more in, with dissipation readout.",
                size: (4, 3), pins: regulatorPins,
                symbol: .lm7805, model: "regulator_lm7805"
            ),
            Self.part(
                "regulator_ams1117_33", "AMS1117-3.3 (3.3V LDO)", "REG", .power,
                "Low-dropout regulator: 3.3 V out from 4.3 V or more in.",
                size: (4, 3), pins: regulatorPins,
                symbol: .ams1117, model: "regulator_ams1117_33"
            ),
            Self.part(
                "battery_lipo", "LiPo Battery Pack (3.7V)", "BAT", .power,
                "Rechargeable lithium polymer pack, 1S to 3S at 3.7 V per cell.",
                size: (4, 3), pins: supplyPins,
                properties: [
                    PropertySpec(key: "cells", label: "Cells", defaultValue: .string("1S"), control: .picker(options: ["1S", "2S", "3S"]))
                ],
                symbol: .lipoPack, model: "lipo_pack"
            ),
            Self.part(
                "solar_cell", "Solar Panel Cell", "PV", .power,
                "Photovoltaic panel: up to 6 V open circuit, weaker and more resistive in dim light.",
                size: (4, 3), pins: supplyPins,
                properties: [
                    Self.percent("sunlight", "Sunlight", 0.8),
                    Self.resistance("internalResistance", "Internal R", 20.0, max: 500.0)
                ],
                symbol: .solarCell, model: "solar_cell", isInteractive: true
            ),
            Self.part(
                "barrel_jack", "DC Barrel Jack (5V–12V)", "J", .power,
                "Wall adapter input through a DC barrel socket.",
                size: (4, 3), pins: supplyPins,
                properties: [
                    PropertySpec(key: "voltage", label: "Voltage", defaultValue: .double(9.0), control: .numeric(min: 5.0, max: 12.0, step: 0.5, unit: "V")),
                    Self.resistance("internalResistance", "Internal R", 0.2, max: 10.0)
                ],
                symbol: .barrelJack, model: "voltage_source"
            )
        ]
    }

    // MARK: - Sensors & Human Inputs

    private var inputDescriptors: [ComponentDescriptor] {
        let modulePins = [
            Self.pin("vcc", "VCC", 0, 1, .powerPositive),
            Self.pin("out", "OUT", 0, 2, .output),
            Self.pin("gnd", "GND", 0, 3, .ground)
        ]

        return [
            Self.part(
                "potentiometer_slide", "Slide Potentiometer", "RV", .passives,
                "Linear fader: a 10 kΩ track with an adjustable wiper.",
                size: (6, 2),
                pins: [
                    Self.pin("a", "1", 0, 1),
                    Self.pin("wiper", "W", 3, 2, .wiper),
                    Self.pin("b", "3", 6, 1)
                ],
                properties: [
                    Self.percent("wiper", "Slider", 0.5),
                    PropertySpec(key: "resistance", label: "Resistance", defaultValue: .double(10_000.0), control: .numeric(min: 100.0, max: 1_000_000.0, step: 100.0, unit: "Ω"))
                ],
                symbol: .slidePotentiometer, model: "potentiometer", isInteractive: true
            ),
            Self.part(
                "rotary_encoder", "Rotary Encoder", "ENC", .switches,
                "Incremental encoder module: each step advances the CLK/DT quadrature, with a push switch.",
                size: (5, 6),
                pins: [
                    Self.pin("clk", "CLK", 0, 1, .output),
                    Self.pin("dt", "DT", 0, 2, .output),
                    Self.pin("sw", "SW", 0, 3, .output),
                    Self.pin("vcc", "+", 0, 4, .powerPositive),
                    Self.pin("gnd", "GND", 0, 5, .ground)
                ],
                properties: [
                    PropertySpec(key: "position", label: "Step", defaultValue: .int(0), control: .numeric(min: -1_000, max: 1_000, step: 1, unit: "")),
                    Self.toggle("pressed", "Pressed")
                ],
                symbol: .rotaryEncoder, model: "rotary_encoder", isInteractive: true
            ),
            Self.part(
                "joystick_2axis", "2-Axis Analog Joystick", "JOY", .switches,
                "Two 10 kΩ dividers driving VRX and VRY, plus a push switch to ground.",
                size: (6, 6),
                pins: [
                    Self.pin("vrx", "VRX", 0, 1, .output),
                    Self.pin("vry", "VRY", 0, 2, .output),
                    Self.pin("sw", "SW", 0, 3, .output),
                    Self.pin("vcc", "+5V", 0, 4, .powerPositive),
                    Self.pin("gnd", "GND", 0, 5, .ground)
                ],
                properties: [
                    Self.percent("xAxis", "X Axis", 0.5),
                    Self.percent("yAxis", "Y Axis", 0.5),
                    Self.toggle("pressed", "Pressed")
                ],
                symbol: .joystick, model: "joystick_2axis", isInteractive: true
            ),
            Self.part(
                "sensor_pir", "PIR Motion Sensor", "PIR", .switches,
                "Passive infrared detector: OUT goes to 3.3 V while motion is detected.",
                size: (5, 4), pins: modulePins,
                properties: [Self.toggle("motionDetected", "Motion")],
                symbol: .pirSensor, model: "sensor_pir", isInteractive: true
            ),
            Self.part(
                "sensor_hcsr04", "Ultrasonic Sensor (HC-SR04)", "US", .switches,
                "Range finder: ECHO answers while TRIG is high; the pulse width follows the distance.",
                size: (6, 5),
                pins: [
                    Self.pin("vcc", "VCC", 0, 1, .powerPositive),
                    Self.pin("trig", "TRIG", 0, 2, .input),
                    Self.pin("echo", "ECHO", 0, 3, .output),
                    Self.pin("gnd", "GND", 0, 4, .ground)
                ],
                properties: [
                    PropertySpec(key: "distanceCm", label: "Distance", defaultValue: .double(50.0), control: .slider(min: 2.0, max: 400.0, unit: "cm"))
                ],
                symbol: .ultrasonicSensor, model: "sensor_hcsr04", isInteractive: true
            ),
            Self.part(
                "sensor_tmp36", "TMP36 Temperature Sensor", "TMP", .semiconductors,
                "Analog temperature sensor: VOUT = 0.5 V + 10 mV per °C.",
                size: (4, 3),
                pins: [
                    Self.pin("vcc", "VCC", 0, 1, .powerPositive),
                    Self.pin("vout", "VOUT", 2, 3, .output),
                    Self.pin("gnd", "GND", 4, 1, .ground)
                ],
                properties: [
                    PropertySpec(key: "temperatureC", label: "Temperature", defaultValue: .double(25.0), control: .slider(min: -40.0, max: 125.0, unit: "°C"))
                ],
                symbol: .tmp36, model: "sensor_tmp36", isInteractive: true
            ),
            Self.part(
                "sensor_hall", "Hall Effect Sensor", "HALL", .switches,
                "Magnetic switch: OUT is pulled up to VCC and goes low while a magnet is present.",
                size: (4, 4), pins: modulePins,
                properties: [Self.toggle("magnetPresent", "Magnet")],
                symbol: .hallSensor, model: "sensor_hall", isInteractive: true
            )
        ]
    }

    // MARK: - Displays & Actuators

    private var outputDescriptors: [ComponentDescriptor] {
        let barPins = (1...10).flatMap { index in
            [
                Self.pin("a\(index)", "A\(index)", 0, index, .anode),
                Self.pin("k\(index)", "K\(index)", 4, index, .cathode)
            ]
        }

        return [
            Self.part(
                "led_bar_graph", "10-Segment LED Bar Graph", "BAR", .diodesLEDs,
                "Ten independent LEDs with their own anode and cathode pins.",
                size: (4, 11), pins: barPins,
                properties: [
                    PropertySpec(key: "color", label: "Color", defaultValue: .string("Green"), control: .picker(options: ["Red", "Green", "Blue", "Yellow"]))
                ],
                symbol: .ledBarGraph, model: "led_bar_graph"
            ),
            Self.part(
                "neopixel_strip_8", "WS2812B NeoPixel Strip (8)", "PIX", .diodesLEDs,
                "Eight addressable RGB LEDs powered from 5 V, with data in and data out.",
                size: (10, 4),
                pins: [
                    Self.pin("vcc", "5V", 0, 1, .powerPositive),
                    Self.pin("din", "DIN", 0, 2, .input),
                    Self.pin("gnd", "GND", 0, 3, .ground),
                    Self.pin("dout", "DOUT", 10, 2, .output)
                ],
                properties: [
                    PropertySpec(key: "pattern", label: "Pattern", defaultValue: .string("Rainbow"), control: .picker(options: ["Rainbow", "Chase", "Red", "Green", "Blue", "White"])),
                    Self.percent("brightness", "Brightness", 0.5)
                ],
                symbol: .neoPixelStrip, model: "neopixel_strip"
            ),
            Self.part(
                "oled_128x64", "OLED 128×64 (I2C)", "OLED", .outputs,
                "I2C display module showing four lines of custom text when powered.",
                size: (8, 6),
                pins: [
                    Self.pin("vcc", "VCC", 0, 1, .powerPositive),
                    Self.pin("gnd", "GND", 0, 2, .ground),
                    Self.pin("scl", "SCL", 0, 3, .input),
                    Self.pin("sda", "SDA", 0, 4, .input)
                ],
                properties: [
                    PropertySpec(key: "line1", label: "Line 1", defaultValue: .string("Breadboard Studio"), control: .text),
                    PropertySpec(key: "line2", label: "Line 2", defaultValue: .string("I2C 0x3C"), control: .text),
                    PropertySpec(key: "line3", label: "Line 3", defaultValue: .string("Status: OK"), control: .text),
                    PropertySpec(key: "line4", label: "Line 4", defaultValue: .string(""), control: .text)
                ],
                symbol: .oledDisplay, model: "oled_i2c"
            ),
            Self.part(
                "stepper_28byj48", "28BYJ-48 Stepper Motor", "STP", .outputs,
                "Unipolar stepper: four 50 Ω coil phases sharing COM.",
                size: (6, 6),
                pins: [
                    Self.pin("com", "COM", 0, 1, .powerPositive),
                    Self.pin("in1", "IN1", 0, 2, .input),
                    Self.pin("in2", "IN2", 0, 3, .input),
                    Self.pin("in3", "IN3", 0, 4, .input),
                    Self.pin("in4", "IN4", 0, 5, .input)
                ],
                symbol: .stepperMotor, model: "stepper_28byj48"
            ),
            Self.part(
                "speaker_8ohm", "Speaker (8 Ω)", "SPK", .outputs,
                "8 Ω loudspeaker that shows sound waves when the signal changes.",
                size: (4, 4),
                pins: [
                    Self.pin("pos", "+", 0, 1),
                    Self.pin("neg", "−", 0, 3)
                ],
                properties: [
                    Self.resistance("resistance", "Impedance", 8.0, max: 64.0),
                    PropertySpec(key: "powerRating", label: "Rating", defaultValue: .double(1.0), control: .numeric(min: 0.1, max: 20.0, step: 0.1, unit: "W"))
                ],
                symbol: .speaker, model: "speaker"
            )
        ]
    }

    // MARK: - Drivers & Interface ICs

    private var interfaceDescriptors: [ComponentDescriptor] {
        // Package pin order: 1–8 down the left side, 9–16 up the right side.
        let driver: [(id: String, label: String, role: PinRole)] = [
            ("en1", "EN1", .input), ("in1", "IN1", .input), ("out1", "OUT1", .output), ("gnd1", "GND", .ground),
            ("gnd2", "GND", .ground), ("out2", "OUT2", .output), ("in2", "IN2", .input), ("vcc2", "VCC2", .powerPositive),
            ("en2", "EN2", .input), ("in3", "IN3", .input), ("out3", "OUT3", .output), ("gnd3", "GND", .ground),
            ("gnd4", "GND", .ground), ("out4", "OUT4", .output), ("in4", "IN4", .input), ("vcc1", "VCC1", .powerPositive)
        ]
        let driverPins = driver.enumerated().map { index, entry in
            Self.pin(entry.id, entry.label, index < 8 ? 0 : 4, index < 8 ? index + 1 : 16 - index, entry.role)
        }

        let lowSide: [(String, String, PinRole)] = [
            ("lv1", "LV1", .passive), ("lv2", "LV2", .passive), ("lv", "LV", .powerPositive),
            ("gnd1", "GND", .ground), ("lv3", "LV3", .passive), ("lv4", "LV4", .passive)
        ]
        let highSide: [(String, String, PinRole)] = [
            ("hv1", "HV1", .passive), ("hv2", "HV2", .passive), ("hv", "HV", .powerPositive),
            ("gnd2", "GND", .ground), ("hv3", "HV3", .passive), ("hv4", "HV4", .passive)
        ]
        let shifterPins = lowSide.enumerated().map { row, entry in
            Self.pin(entry.0, entry.1, 0, row + 1, entry.2)
        } + highSide.enumerated().map { row, entry in
            Self.pin(entry.0, entry.1, 5, row + 1, entry.2)
        }

        return [
            Self.part(
                "ic_l293d", "L293D Dual H-Bridge", "U", .semiconductors,
                "Motor driver in a 16-pin DIP: two bidirectional channels.",
                size: (4, 9), pins: driverPins,
                symbol: .l293d, model: "ic_l293d"
            ),
            Self.part(
                "optocoupler_pc817", "PC817 Optocoupler", "OC", .semiconductors,
                "An LED drives an electrically isolated phototransistor.",
                size: (4, 3),
                pins: [
                    Self.pin("anode", "A", 0, 1, .anode),
                    Self.pin("cathode", "K", 0, 2, .cathode),
                    Self.pin("emitter", "E", 4, 2, .emitter),
                    Self.pin("collector", "C", 4, 1, .collector)
                ],
                properties: [
                    PropertySpec(key: "ctr", label: "Transfer Ratio", defaultValue: .double(1.0), control: .numeric(min: 0.5, max: 6.0, step: 0.1, unit: "×"))
                ],
                symbol: .pc817, model: "optocoupler_pc817"
            ),
            Self.part(
                "level_shifter_4ch", "Logic Level Shifter (4-Ch)", "LS", .semiconductors,
                "Bidirectional 3.3 V ↔ 5 V translation on four channels.",
                size: (5, 7), pins: shifterPins,
                symbol: .levelShifter, model: "level_shifter_4ch"
            ),
            Self.part(
                "crystal_16mhz", "16 MHz Crystal", "Y", .passives,
                "Quartz crystal in a two-pin metal can.",
                size: (4, 2),
                pins: [
                    Self.pin("a", "1", 0, 1),
                    Self.pin("b", "2", 4, 1)
                ],
                symbol: .crystal, model: "crystal"
            )
        ]
    }
}

/// Formulas and ratings of the mega pack, shared by simulation, export and rendering.
public enum MegaPartMath {
    public static let solarOpenCircuitVoltage = 6.0
    public static let lipoCellVoltage = 3.7

    public static func lipoVoltage(cells: String) -> Double {
        let count = Int(cells.prefix(1)) ?? 1
        return Double(min(max(count, 1), 3)) * lipoCellVoltage
    }

    public static func solarVoltage(sunlight: Double) -> Double {
        solarOpenCircuitVoltage * min(max(sunlight, 0.0), 1.0)
    }

    public static func tmp36Voltage(celsius: Double) -> Double {
        0.5 + 0.01 * celsius
    }

    /// Width of the HC-SR04 echo pulse, in microseconds.
    public static func echoMicroseconds(distanceCm: Double) -> Double {
        distanceCm * 58.0
    }
}
