import Foundation

/// Audio, power, motion and interface parts for makers and professionals.
///
/// The catalog already had a TVS diode, an LM2596 module, an MT3608 module and a rotary encoder module,
/// so this pack adds the bidirectional TVS, the two bare regulator ICs and the bare EC11 encoder.
public struct ProMakerComponentPack: ComponentPack {
    public let packID = "expansion.pro_maker"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        Self.analog + Self.power + Self.motion + Self.sensors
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

    private static func toggle(_ key: String, _ label: String, _ value: Bool = false) -> PropertySpec {
        PropertySpec(key: key, label: label, defaultValue: .bool(value), control: .toggle)
    }

    /// A two column package: the first half of `pins` runs down the left side, the rest up the right.
    private static func chip(
        _ typeID: String,
        _ displayName: String,
        _ summary: String,
        pins: [ChipPin],
        properties: [PropertySpec] = [],
        prefix: String = "U",
        category: ComponentCategory = .semiconductors,
        isInteractive: Bool = false
    ) -> ComponentDescriptor {
        let half = (pins.count + 1) / 2
        let definitions = pins.enumerated().map { index, entry in
            pin(entry.id, entry.label, index < half ? 0 : 4, index < half ? index + 1 : pins.count - index, entry.role)
        }
        return ComponentDescriptor(
            typeID: typeID,
            displayName: displayName,
            shortPrefix: prefix,
            category: category,
            summary: summary,
            bodySize: GridSize(width: 4, height: half + 1),
            pins: definitions,
            properties: properties,
            symbolKind: .customIC,
            simulationModelID: typeID,
            isInteractive: isInteractive
        )
    }

    private static func twoLead(
        _ typeID: String,
        _ displayName: String,
        _ summary: String,
        prefix: String,
        category: ComponentCategory,
        symbol: SymbolKind,
        pins: (ChipPin, ChipPin),
        properties: [PropertySpec]
    ) -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: typeID,
            displayName: displayName,
            shortPrefix: prefix,
            category: category,
            summary: summary,
            bodySize: GridSize(width: 4, height: 2),
            pins: [pin(pins.0.id, pins.0.label, 0, 1, pins.0.role), pin(pins.1.id, pins.1.label, 4, 1, pins.1.role)],
            properties: properties,
            symbolKind: symbol,
            simulationModelID: typeID
        )
    }

    // MARK: - Audio and precision analog

    private static let dualOpAmpPins: [ChipPin] = [
        ("1out", "1OUT", .output), ("1neg", "1IN−", .input), ("1pos", "1IN+", .input), ("vee", "V−", .ground),
        ("2pos", "2IN+", .input), ("2neg", "2IN−", .input), ("2out", "2OUT", .output), ("vcc", "V+", .powerPositive)
    ]

    private static var analog: [ComponentDescriptor] {
        [
            chip("opamp_tl072", "TL072 Dual JFET Op-Amp", "Low noise JFET input pair; needs a few volts of headroom.", pins: dualOpAmpPins),
            chip("opamp_ne5532", "NE5532 Dual Audio Op-Amp", "Low noise bipolar audio op-amp pair.", pins: dualOpAmpPins),
            chip(
                "ota_lm13700", "LM13700 Dual Transconductance Amp",
                "Output current is the input difference times a gain set by the bias current.",
                pins: [
                    ("1bias", "1IABC", .input), ("1diode", "1DBIAS", .input), ("1pos", "1IN+", .input), ("1neg", "1IN−", .input),
                    ("1out", "1OUT", .output), ("vee", "V−", .ground), ("1bufin", "1BUFIN", .input), ("1bufout", "1BUFOUT", .output),
                    ("2bufout", "2BUFOUT", .output), ("2bufin", "2BUFIN", .input), ("vcc", "V+", .powerPositive),
                    ("2out", "2OUT", .output), ("2neg", "2IN−", .input), ("2pos", "2IN+", .input),
                    ("2diode", "2DBIAS", .input), ("2bias", "2IABC", .input)
                ]
            ),
            chip(
                "dac_mcp4725", "MCP4725 12-Bit I²C DAC", "OUT is VCC × code / 4096. The I²C bus itself is not simulated.",
                pins: [
                    ("vout", "VOUT", .output), ("gnd", "VSS", .ground), ("vcc", "VDD", .powerPositive),
                    ("sda", "SDA", .passive), ("scl", "SCL", .input), ("a0", "A0", .input)
                ],
                properties: [numeric("code", "Code", 2048, 0, 4095, 1, "")]
            ),
            chip(
                "adc_ads1115", "ADS1115 16-Bit I²C ADC",
                "Reads one input or a difference. ALERT pulls low above the threshold. The I²C bus is not simulated.",
                pins: [
                    ("addr", "ADDR", .input), ("alrt", "ALRT", .output), ("gnd", "GND", .ground), ("a0", "A0", .input),
                    ("a1", "A1", .input), ("a2", "A2", .input), ("a3", "A3", .input), ("vcc", "VDD", .powerPositive),
                    ("sda", "SDA", .passive), ("scl", "SCL", .input)
                ],
                properties: [
                    PropertySpec(key: "channel", label: "Input", defaultValue: .string("A0"), control: .picker(options: ["A0", "A1", "A2", "A3", "A0-A1", "A2-A3"])),
                    numeric("fullScale", "Full scale", 4.096, 0.256, 6.144, 0.001, "V"),
                    numeric("threshold", "Alert above", 3, -6.144, 6.144, 0.01, "V")
                ]
            ),
            chip(
                "analog_mux_cd4051", "CD4051 Analog Mux / Demux",
                "Connects Z to the one of Y0–Y7 picked by the address pins while EN is low.",
                pins: [
                    ("y4", "Y4", .passive), ("y6", "Y6", .passive), ("z", "Z", .passive), ("y7", "Y7", .passive),
                    ("y5", "Y5", .passive), ("en", "EN", .input), ("vee", "VEE", .passive), ("gnd", "VSS", .ground),
                    ("s2", "C", .input), ("s1", "B", .input), ("s0", "A", .input), ("y3", "Y3", .passive),
                    ("y0", "Y0", .passive), ("y1", "Y1", .passive), ("y2", "Y2", .passive), ("vcc", "VDD", .powerPositive)
                ]
            )
        ]
    }

    // MARK: - Power and protection

    private static func regulatorIC(_ typeID: String, _ displayName: String, _ summary: String, reference: Double) -> ComponentDescriptor {
        chip(
            typeID, displayName, summary,
            pins: [
                ("in", "VIN", .powerPositive), ("en", "EN", .input), ("gnd", "GND", .ground),
                ("fb", "FB", .input), ("out", "OUT", .output)
            ],
            properties: [
                numeric("reference", "Feedback reference", reference, 0.3, 3, 0.01, "V"),
                numeric("efficiency", "Efficiency", 0.85, 0.5, 0.99, 0.01, "")
            ],
            category: .power
        )
    }

    private static var power: [ComponentDescriptor] {
        [
            twoLead(
                "fuse_ptc", "PTC Polyfuse", "Heats and trips on overcurrent, then recovers as it cools.",
                prefix: "F", category: .passives, symbol: .fuse,
                pins: (("a", "1", .passive), ("b", "2", .passive)),
                properties: [
                    numeric("holdCurrent", "Hold current", 0.5, 0.05, 20, 0.05, "A"),
                    numeric("tripCurrent", "Trip current", 1, 0.1, 40, 0.05, "A"),
                    numeric("resistance", "Cold R", 0.3, 0.01, 10, 0.01, "Ω"),
                    numeric("thermalTime", "Thermal time", 1, 0.001, 30, 0.1, "s")
                ]
            ),
            twoLead(
                "tvs_diode_bidirectional", "Bidirectional TVS (P6KE6.8CA)", "Clamps surges of either polarity.",
                prefix: "D", category: .diodesLEDs, symbol: .zenerDiode,
                pins: (("anode", "1", .passive), ("cathode", "2", .passive)),
                properties: [
                    numeric("breakdownVoltage", "Breakdown", 6.8, 3, 400, 0.1, "V"),
                    numeric("dynamicResistance", "Clamp R", 0.5, 0.01, 50, 0.1, "Ω"),
                    toggle("bidirectional", "Bidirectional", true)
                ]
            ),
            twoLead(
                "varistor_mov", "Metal Oxide Varistor", "Conducts hard once either polarity passes its clamping voltage.",
                prefix: "MOV", category: .passives, symbol: .zenerDiode,
                pins: (("anode", "1", .passive), ("cathode", "2", .passive)),
                properties: [
                    numeric("breakdownVoltage", "Clamp", 18, 5, 1000, 1, "V"),
                    numeric("dynamicResistance", "Clamp R", 1, 0.01, 100, 0.1, "Ω"),
                    toggle("bidirectional", "Bidirectional", true)
                ]
            ),
            regulatorIC("buck_lm2596_regulator", "LM2596-ADJ Buck Regulator IC", "Adjustable 3 A step down: FB is held at 1.23 V.", reference: 1.23),
            regulatorIC("boost_mt3608_ic", "MT3608 Boost Regulator IC", "Step up converter: FB is held at 0.6 V.", reference: 0.6),
            chip(
                "lipo_charger_tp4056", "TP4056 LiPo Charger",
                "Constant current then constant voltage charging to 4.2 V, set by the PROG resistor.",
                pins: [
                    ("in", "VCC", .powerPositive), ("prog", "PROG", .passive), ("gnd", "GND", .ground),
                    ("bat", "BAT", .output), ("stdby", "STDBY", .output), ("chrg", "CHRG", .output)
                ],
                category: .power
            ),
            chip(
                "load_switch_tps22919", "TPS22919 Load Switch", "Connects IN to OUT while ON is high; QOD discharges the output.",
                pins: [
                    ("in", "IN", .powerPositive), ("gnd", "GND", .ground), ("on", "ON", .input),
                    ("qod", "QOD", .passive), ("out", "OUT", .output)
                ],
                category: .power
            )
        ]
    }

    // MARK: - Motors and actuators

    private static var motion: [ComponentDescriptor] {
        [
            chip(
                "hbridge_drv8833", "DRV8833 Dual H-Bridge", "Two bridges: each IN pair sets direction, brake or coast.",
                pins: [
                    ("nsleep", "nSLEEP", .input), ("aout1", "AOUT1", .output), ("aout2", "AOUT2", .output),
                    ("bout2", "BOUT2", .output), ("bout1", "BOUT1", .output), ("gnd", "GND", .ground),
                    ("vm", "VM", .powerPositive), ("bin1", "BIN1", .input), ("bin2", "BIN2", .input),
                    ("ain2", "AIN2", .input), ("ain1", "AIN1", .input)
                ]
            ),
            chip(
                "stepper_driver_a4988", "A4988 Stepper Driver", "Each rising STEP edge advances the coils in the DIR direction.",
                pins: [
                    ("en", "EN", .input), ("ms1", "MS1", .input), ("ms2", "MS2", .input), ("ms3", "MS3", .input),
                    ("step", "STEP", .input), ("dir", "DIR", .input), ("gnd", "GND", .ground), ("vcc", "VDD", .powerPositive),
                    ("b1", "1B", .output), ("a1", "1A", .output), ("a2", "2A", .output), ("b2", "2B", .output),
                    ("vm", "VMOT", .powerPositive)
                ]
            ),
            chip(
                "stepper_motor_nema17", "NEMA17 Bipolar Stepper", "200 step motor: the rotor follows the field of its two coils.",
                pins: [("a1", "A+", .passive), ("a2", "A−", .passive), ("b1", "B+", .passive), ("b2", "B−", .passive)],
                properties: [
                    numeric("coilResistance", "Coil R", 2.3, 0.1, 100, 0.1, "Ω"),
                    numeric("coilInductance", "Coil L", 0.0032, 0.0001, 0.1, 0.0001, "H")
                ],
                prefix: "M", category: .outputs
            ),
            twoLead(
                "solenoid", "Solenoid", "Inductive actuator: switching it off kicks back a high voltage.",
                prefix: "SOL", category: .outputs, symbol: .inductor,
                pins: (("a", "+", .passive), ("b", "−", .passive)),
                properties: [
                    numeric("seriesResistance", "Coil R", 24, 0.5, 1000, 0.5, "Ω"),
                    numeric("inductance", "Coil L", 0.05, 0.001, 5, 0.001, "H"),
                    numeric("pullInCurrent", "Pull-in current", 0.25, 0.01, 10, 0.01, "A")
                ]
            )
        ]
    }

    // MARK: - Sensors and interfaces

    private static let i2cPins: [ChipPin] = [
        ("vcc", "VCC", .powerPositive), ("gnd", "GND", .ground), ("scl", "SCL", .input), ("sda", "SDA", .passive)
    ]

    private static var sensors: [ComponentDescriptor] {
        [
            chip(
                "temp_sensor_tmp36", "TMP36 Temperature Sensor", "10 mV per °C, 0.75 V at 25 °C.",
                pins: [("vcc", "VS", .powerPositive), ("vout", "VOUT", .output), ("gnd", "GND", .ground)],
                properties: [numeric("temperatureC", "Temperature", 25, -40, 125, 0.5, "°C")],
                category: .boards
            ),
            chip(
                "imu_mpu6050", "MPU6050 6-Axis IMU", "INT goes high when the acceleration leaves 1 g by the threshold.",
                pins: i2cPins + [("int", "INT", .output), ("ad0", "AD0", .input)],
                properties: [
                    numeric("accelX", "Accel X", 0, -16, 16, 0.1, "g"),
                    numeric("accelY", "Accel Y", 0, -16, 16, 0.1, "g"),
                    numeric("accelZ", "Accel Z", 1, -16, 16, 0.1, "g"),
                    numeric("motionThreshold", "Motion threshold", 0.5, 0.05, 8, 0.05, "g")
                ],
                category: .boards
            ),
            chip(
                "env_sensor_bme280", "BME280 Environment Sensor", "Temperature, humidity and pressure over I²C (bus not simulated).",
                pins: i2cPins + [("csb", "CSB", .input), ("sdo", "SDO", .passive)],
                properties: [
                    numeric("temperatureC", "Temperature", 25, -40, 85, 0.5, "°C"),
                    numeric("humidity", "Humidity", 50, 0, 100, 1, "%"),
                    numeric("pressure", "Pressure", 1013.25, 300, 1100, 0.25, "hPa")
                ],
                category: .boards
            ),
            chip(
                "rotary_encoder_ec11", "EC11 Rotary Encoder", "Bare encoder: A and B close to C in quadrature, plus a push switch.",
                pins: [("a", "A", .passive), ("c", "C", .passive), ("b", "B", .passive), ("s1", "S1", .passive), ("s2", "S2", .passive)],
                properties: [
                    PropertySpec(key: "position", label: "Quarter steps", defaultValue: .int(0), control: .numeric(min: -1000, max: 1000, step: 1, unit: "")),
                    numeric("speed", "Turning speed", 0, -100, 100, 1, "cycles/s"),
                    toggle("pressed", "Pressed")
                ],
                prefix: "ENC", category: .switches, isInteractive: true
            ),
            chip(
                "hall_effect_sensor", "Hall Effect Switch (A3144)", "Open drain output that pulls low near a magnet.",
                pins: [("vcc", "VCC", .powerPositive), ("gnd", "GND", .ground), ("out", "OUT", .output)],
                properties: [toggle("magnetPresent", "Magnet present")],
                category: .boards, isInteractive: true
            ),
            chip(
                "current_sensor_ina219", "INA219 Current Monitor", "High side 0.1 Ω shunt with current and power readings.",
                pins: i2cPins + [("vinp", "VIN+", .input), ("vinm", "VIN−", .output)],
                properties: [numeric("shunt", "Shunt", 0.1, 0.001, 10, 0.001, "Ω")],
                category: .boards
            ),
            chip(
                "can_transceiver_mcp2551", "MCP2551 CAN Transceiver", "TXD low drives the bus dominant; RXD follows the bus.",
                pins: [
                    ("txd", "TXD", .input), ("gnd", "VSS", .ground), ("vcc", "VDD", .powerPositive), ("rxd", "RXD", .output),
                    ("vref", "VREF", .output), ("canl", "CANL", .passive), ("canh", "CANH", .passive), ("rs", "RS", .input)
                ]
            ),
            chip(
                "rs485_max485", "MAX485 RS-485 Transceiver", "Half duplex differential driver and receiver.",
                pins: [
                    ("ro", "RO", .output), ("re", "RE", .input), ("de", "DE", .input), ("di", "DI", .input),
                    ("gnd", "GND", .ground), ("a", "A", .passive), ("b", "B", .passive), ("vcc", "VCC", .powerPositive)
                ]
            )
        ]
    }
}
