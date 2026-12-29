import Foundation

/// Development boards, sensors, actuators and 74HC logic ICs.
public struct ExpansionBoardsSensorsPack: ComponentPack {
    public let packID = "expansion.boards_sensors"
    public init() {}

    private typealias BoardPin = (id: String, label: String, role: PinRole)

    private static let gpioModes = ["LOW", "HIGH", "BLINK", "INPUT"]

    public var descriptors: [ComponentDescriptor] {
        [
            Self.arduinoUno(),
            Self.esp32DevKit(),
            Self.photoresistor(),
            Self.thermistor(),
            Self.relay(),
            Self.servoMotor(),
            Self.quadNAND(),
            Self.hexInverter()
        ]
    }

    // MARK: - Boards

    private static func arduinoUno() -> ComponentDescriptor {
        let left: [BoardPin] = [
            ("5v", "5V", .powerPositive),
            ("3v3", "3V3", .powerPositive),
            ("gnd1", "GND", .ground),
            ("gnd2", "GND", .ground),
            ("vin", "VIN", .passive)
        ] + (0...5).map { ("a\($0)", "A\($0)", PinRole.gpio) }
        let right: [BoardPin] = (0...13).map { ("d\($0)", "D\($0)", PinRole.gpio) }
            + [("gnd3", "GND", .ground)]

        return board(
            typeID: "arduino_uno_r3",
            displayName: "Arduino Uno R3",
            shortPrefix: "ARD",
            summary: "ATmega328P board with 5V, 3.3V, GND, digital D0–D13 and analog A0–A5 (HIGH/LOW/BLINK/INPUT).",
            left: left,
            right: right,
            width: 6,
            symbolKind: .arduinoUno,
            simulationModelID: "arduino_uno",
            defaultMode: { id in
                if id == "d13" {
                    return "BLINK"
                }
                return id.hasPrefix("a") ? "INPUT" : "LOW"
            }
        )
    }

    private static func esp32DevKit() -> ComponentDescriptor {
        // GPIO34, 35, 36 and 39 are input-only on the ESP32, so they get no mode control.
        let left: [BoardPin] = [
            ("3v3", "3V3", .powerPositive),
            ("gnd1", "GND", .ground),
            ("gpio15", "D15", .gpio),
            ("gpio2", "D2", .gpio),
            ("gpio4", "D4", .gpio),
            ("gpio16", "RX2", .gpio),
            ("gpio17", "TX2", .gpio),
            ("gpio5", "D5", .gpio),
            ("gpio18", "D18", .gpio),
            ("gpio19", "D19", .gpio),
            ("gpio21", "D21", .gpio),
            ("gpio3", "RX0", .gpio),
            ("gpio1", "TX0", .gpio),
            ("gpio22", "D22", .gpio),
            ("gpio23", "D23", .gpio)
        ]
        let right: [BoardPin] = [
            ("vin", "5V", .powerPositive),
            ("gnd2", "GND", .ground),
            ("gpio13", "D13", .gpio),
            ("gpio12", "D12", .gpio),
            ("gpio14", "D14", .gpio),
            ("gpio27", "D27", .gpio),
            ("gpio26", "D26", .gpio),
            ("gpio25", "D25", .gpio),
            ("gpio33", "D33", .gpio),
            ("gpio32", "D32", .gpio),
            ("gpio35", "D35", .input),
            ("gpio34", "D34", .input),
            ("gpio39", "VN", .input),
            ("gpio36", "VP", .input),
            ("en", "EN", .input)
        ]

        return board(
            typeID: "esp32_devkit",
            displayName: "ESP32 DevKit",
            shortPrefix: "ESP",
            summary: "ESP32 board with 3.3V, 5V, GND and interactive GPIO (HIGH/LOW/BLINK/INPUT).",
            left: left,
            right: right,
            width: 6,
            symbolKind: .esp32DevKit,
            simulationModelID: "esp32_devkit",
            defaultMode: { $0 == "gpio2" ? "BLINK" : "LOW" }
        )
    }

    private static func board(
        typeID: String,
        displayName: String,
        shortPrefix: String,
        summary: String,
        left: [BoardPin],
        right: [BoardPin],
        width: Int,
        symbolKind: SymbolKind,
        simulationModelID: String,
        defaultMode: (String) -> String
    ) -> ComponentDescriptor {
        var pins: [PinDefinition] = []
        var properties: [PropertySpec] = [
            PropertySpec(key: "powered", label: "USB Power", defaultValue: .bool(true), control: .toggle)
        ]
        for (x, side) in [(0, left), (width, right)] {
            for (row, pin) in side.enumerated() {
                pins.append(PinDefinition(id: pin.id, label: pin.label, offset: GridPoint(x: x, y: row + 1), role: pin.role))
                if pin.role == .gpio {
                    properties.append(PropertySpec(
                        key: "mode_\(pin.id)",
                        label: pin.label,
                        defaultValue: .string(defaultMode(pin.id)),
                        control: .picker(options: gpioModes)
                    ))
                }
            }
        }

        properties += BoardScript.properties
        return ComponentDescriptor(
            typeID: typeID,
            displayName: displayName,
            shortPrefix: shortPrefix,
            category: .boards,
            summary: summary,
            bodySize: GridSize(width: width, height: max(left.count, right.count) + 2),
            pins: pins,
            properties: properties,
            symbolKind: symbolKind,
            simulationModelID: simulationModelID,
            isInteractive: true
        )
    }

    // MARK: - Sensors & Actuators

    private static func photoresistor() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "photoresistor",
            displayName: "Photoresistor (LDR)",
            shortPrefix: "LDR",
            category: .passives,
            summary: "Light-dependent resistor: 100 kΩ in the dark, 500 Ω in bright light.",
            bodySize: GridSize(width: 4, height: 2),
            pins: [
                PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1), role: .passive),
                PinDefinition(id: "b", label: "2", offset: GridPoint(x: 4, y: 1), role: .passive)
            ],
            properties: [
                PropertySpec(key: "lightLevel", label: "Light Level", defaultValue: .double(0.5), control: .slider(min: 0.0, max: 1.0, unit: "%")),
                PropertySpec(key: "darkResistance", label: "Dark R", defaultValue: .double(100_000.0), control: .numeric(min: 1_000.0, max: 10_000_000.0, step: 1_000.0, unit: "Ω")),
                PropertySpec(key: "brightResistance", label: "Bright R", defaultValue: .double(500.0), control: .numeric(min: 10.0, max: 100_000.0, step: 10.0, unit: "Ω"))
            ],
            symbolKind: .photoresistor,
            simulationModelID: "photoresistor",
            isInteractive: true
        )
    }

    private static func thermistor() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "thermistor_ntc",
            displayName: "NTC Thermistor (10 kΩ)",
            shortPrefix: "TH",
            category: .passives,
            summary: "Temperature sensor whose resistance falls as it warms (10 kΩ at 25 °C).",
            bodySize: GridSize(width: 4, height: 2),
            pins: [
                PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1), role: .passive),
                PinDefinition(id: "b", label: "2", offset: GridPoint(x: 4, y: 1), role: .passive)
            ],
            properties: [
                PropertySpec(key: "temperature", label: "Temperature", defaultValue: .double(25.0), control: .slider(min: -40.0, max: 125.0, unit: "°C")),
                PropertySpec(key: "nominalResistance", label: "R at 25 °C", defaultValue: .double(10_000.0), control: .numeric(min: 100.0, max: 1_000_000.0, step: 100.0, unit: "Ω")),
                PropertySpec(key: "beta", label: "Beta", defaultValue: .double(3_950.0), control: .numeric(min: 2_000.0, max: 5_000.0, step: 10.0, unit: "K"))
            ],
            symbolKind: .thermistor,
            simulationModelID: "thermistor",
            isInteractive: true
        )
    }

    private static func relay() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "relay_spdt",
            displayName: "Relay (SPDT)",
            shortPrefix: "K",
            category: .switches,
            summary: "Electromagnetic relay: the coil moves COM from NC to NO above 3 V.",
            bodySize: GridSize(width: 4, height: 4),
            pins: [
                PinDefinition(id: "coil1", label: "A1", offset: GridPoint(x: 0, y: 1), role: .passive),
                PinDefinition(id: "coil2", label: "A2", offset: GridPoint(x: 0, y: 3), role: .passive),
                PinDefinition(id: "com", label: "COM", offset: GridPoint(x: 4, y: 2), role: .passive),
                PinDefinition(id: "no", label: "NO", offset: GridPoint(x: 4, y: 1), role: .passive),
                PinDefinition(id: "nc", label: "NC", offset: GridPoint(x: 4, y: 3), role: .passive)
            ],
            properties: [
                PropertySpec(key: "pullInVoltage", label: "Pull-in V", defaultValue: .double(3.0), control: .numeric(min: 1.0, max: 24.0, step: 0.1, unit: "V")),
                PropertySpec(key: "coilResistance", label: "Coil R", defaultValue: .double(70.0), control: .numeric(min: 10.0, max: 2_000.0, step: 10.0, unit: "Ω"))
            ],
            symbolKind: .relaySPDT,
            simulationModelID: "relay_spdt"
        )
    }

    private static func servoMotor() -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: "servo_motor",
            displayName: "Servo Motor",
            shortPrefix: "SRV",
            category: .outputs,
            summary: "Hobby servo with VCC, GND and signal leads and a shaft angle readout.",
            bodySize: GridSize(width: 4, height: 4),
            pins: [
                PinDefinition(id: "signal", label: "SIG", offset: GridPoint(x: 0, y: 1), role: .input),
                PinDefinition(id: "vcc", label: "VCC", offset: GridPoint(x: 0, y: 2), role: .powerPositive),
                PinDefinition(id: "gnd", label: "GND", offset: GridPoint(x: 0, y: 3), role: .ground)
            ],
            properties: [
                PropertySpec(key: "maxAngle", label: "Travel", defaultValue: .double(180.0), control: .numeric(min: 90.0, max: 270.0, step: 10.0, unit: "°"))
            ],
            symbolKind: .servoMotor,
            simulationModelID: "servo_motor"
        )
    }

    // MARK: - 74HC Logic

    private static func quadNAND() -> ComponentDescriptor {
        dip14(
            typeID: "ic_74hc00",
            displayName: "74HC00 Quad NAND",
            summary: "Four 2-input NAND gates in a 14-pin DIP.",
            labels: ["1A", "1B", "1Y", "2A", "2B", "2Y", "GND", "3Y", "3A", "3B", "4Y", "4A", "4B", "VCC"],
            symbolKind: .ic74HC00,
            simulationModelID: "ic_74hc00"
        )
    }

    private static func hexInverter() -> ComponentDescriptor {
        dip14(
            typeID: "ic_74hc04",
            displayName: "74HC04 Hex Inverter",
            summary: "Six inverters in a 14-pin DIP.",
            labels: ["1A", "1Y", "2A", "2Y", "3A", "3Y", "GND", "4Y", "4A", "5Y", "5A", "6Y", "6A", "VCC"],
            symbolKind: .ic74HC04,
            simulationModelID: "ic_74hc04"
        )
    }

    /// Lays out pins 1–7 down the left side and 8–14 up the right side.
    /// `labels` is in package pin order, and each pin ID is its lowercased label.
    private static func dip14(
        typeID: String,
        displayName: String,
        summary: String,
        labels: [String],
        symbolKind: SymbolKind,
        simulationModelID: String
    ) -> ComponentDescriptor {
        let pins = labels.enumerated().map { index, label in
            let isLeft = index < 7
            let role: PinRole
            if label == "VCC" {
                role = .powerPositive
            } else if label == "GND" {
                role = .ground
            } else {
                role = label.hasSuffix("Y") ? .output : .input
            }
            return PinDefinition(
                id: label.lowercased(),
                label: label,
                offset: GridPoint(x: isLeft ? 0 : 4, y: isLeft ? index + 1 : 14 - index),
                role: role
            )
        }

        return ComponentDescriptor(
            typeID: typeID,
            displayName: displayName,
            shortPrefix: "U",
            category: .semiconductors,
            summary: summary,
            bodySize: GridSize(width: 4, height: 8),
            pins: pins,
            properties: [],
            symbolKind: symbolKind,
            simulationModelID: simulationModelID
        )
    }
}

/// Resistance curves and thresholds of the sensors, shared by simulation and export.
public enum SensorMath {
    /// Logarithmic interpolation from `dark` (level 0) to `bright` (level 1).
    public static func photoresistance(lightLevel: Double, dark: Double = 100_000.0, bright: Double = 500.0) -> Double {
        let fraction = min(max(lightLevel, 0.0), 1.0)
        return dark * pow(bright / dark, fraction)
    }

    /// Beta-equation NTC resistance, referenced to 25 °C.
    public static func thermistorResistance(celsius: Double, nominal: Double = 10_000.0, beta: Double = 3_950.0) -> Double {
        let kelvin = celsius + 273.15
        return nominal * exp(beta * (1.0 / kelvin - 1.0 / 298.15))
    }
}
