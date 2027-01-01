import Foundation

/// Protocol for modular component packs. External modules or plugins can conform to this
/// and register entire families of components into `ComponentCatalog.shared`.
public protocol ComponentPack: Sendable {
    var packID: String { get }
    var descriptors: [ComponentDescriptor] { get }
}

/// Thread-safe, extensible registry of all available circuit components.
public final class ComponentCatalog: @unchecked Sendable {
    public static let shared = ComponentCatalog()

    private let lock = NSLock()
    private var descriptorsByID: [String: ComponentDescriptor] = [:]
    private var orderedIDs: [String] = []

    public init(includeBuiltIns: Bool = true) {
        if includeBuiltIns {
            register(pack: BuiltInPowerPack())
            register(pack: BuiltInPassivesPack())
            register(pack: BuiltInDiodesLEDsPack())
            register(pack: BuiltInSwitchesPack())
            register(pack: BuiltInSemiconductorsPack())
            register(pack: BuiltInBoardsPack())
            register(pack: BuiltInOutputsProbesPack())
            register(pack: ExpansionBoardsSensorsPack())
            register(pack: MegaComponentPack())
            register(pack: DigitalLogicPack())
            register(pack: AnalogCommPack())
            register(pack: PowerInterfacePack())
            register(pack: ProElectronicsPack())
            register(pack: ProMakerComponentPack())
        }
    }

    public func register(_ descriptor: ComponentDescriptor) {
        lock.lock()
        defer { lock.unlock() }
        if descriptorsByID[descriptor.typeID] == nil {
            orderedIDs.append(descriptor.typeID)
        }
        descriptorsByID[descriptor.typeID] = descriptor
    }

    public func register(pack: ComponentPack) {
        for desc in pack.descriptors {
            register(desc)
        }
    }

    public func descriptor(for typeID: String) -> ComponentDescriptor? {
        lock.lock()
        defer { lock.unlock() }
        if typeID.hasPrefix(SchematicSymbols.prefix) {
            return descriptorsByID[SchematicSymbols.baseTypeID(typeID)].map(SchematicSymbols.descriptor)
        }
        return descriptorsByID[typeID]
    }

    public var allDescriptors: [ComponentDescriptor] {
        lock.lock()
        defer { lock.unlock() }
        return orderedIDs.compactMap { descriptorsByID[$0] }
    }

    public func descriptors(in category: ComponentCategory) -> [ComponentDescriptor] {
        allDescriptors.filter { $0.category == category }
    }

    public func search(_ query: String) -> [ComponentDescriptor] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return allDescriptors }
        return allDescriptors
            .enumerated()
            .compactMap { index, descriptor in
                Self.rank(descriptor, for: trimmed).map { (rank: $0, index: index, descriptor: descriptor) }
            }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.descriptor)
    }

    /// How well a part answers a search, best first, or nil when it does not match at all.
    public static func rank(_ descriptor: ComponentDescriptor, for query: String) -> Int? {
        let query = query.lowercased()
        let name = descriptor.displayName.lowercased()
        if name == query { return 0 }
        if name.hasPrefix(query) { return 1 }
        if name.split(separator: " ").contains(where: { $0.hasPrefix(query) }) { return 2 }
        if name.contains(query) { return 3 }
        if descriptor.typeID.lowercased().contains(query) { return 4 }
        if descriptor.summary.lowercased().contains(query) { return 5 }
        if descriptor.category.rawValue.lowercased().contains(query) { return 6 }
        return nil
    }
}

// MARK: - Built-in Modular Component Packs

public struct BuiltInPowerPack: ComponentPack {
    public let packID = "builtin.power"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        [
            ComponentDescriptor(
                typeID: "dc_voltage_source",
                displayName: "DC Power Supply",
                shortPrefix: "V",
                category: .power,
                summary: "Adjustable regulated DC voltage source (0–30 V).",
                bodySize: GridSize(width: 4, height: 3),
                pins: [
                    PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 4, y: 1), role: .powerPositive),
                    PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 0, y: 1), role: .ground)
                ],
                properties: [
                    PropertySpec(key: "voltage", label: "Voltage", defaultValue: .double(5.0), control: .numeric(min: 0.0, max: 30.0, step: 0.1, unit: "V")),
                    PropertySpec(key: "internalResistance", label: "Internal R", defaultValue: .double(0.01), control: .numeric(min: 0.001, max: 100.0, step: 0.01, unit: "Ω"))
                ],
                symbolKind: .voltageSource,
                simulationModelID: "voltage_source"
            ),
            ComponentDescriptor(
                typeID: "battery_9v",
                displayName: "9V Battery",
                shortPrefix: "BAT",
                category: .power,
                summary: "Standard 9V alkaline rectangular battery.",
                bodySize: GridSize(width: 4, height: 3),
                pins: [
                    PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 4, y: 1), role: .powerPositive),
                    PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 0, y: 1), role: .ground)
                ],
                properties: [
                    PropertySpec(key: "voltage", label: "Voltage", defaultValue: .double(9.0), control: .numeric(min: 1.0, max: 12.0, step: 0.1, unit: "V")),
                    PropertySpec(key: "internalResistance", label: "Internal R", defaultValue: .double(1.5), control: .numeric(min: 0.01, max: 50.0, step: 0.1, unit: "Ω"))
                ],
                symbolKind: .battery9V,
                simulationModelID: "voltage_source"
            ),
            ComponentDescriptor(
                typeID: "battery_pack_aa",
                displayName: "AA Battery Pack",
                shortPrefix: "PACK",
                category: .power,
                summary: "Configurable 1x–6x AA cell holder (1.5V per cell).",
                bodySize: GridSize(width: 5, height: 3),
                pins: [
                    PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 5, y: 1), role: .powerPositive),
                    PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 0, y: 1), role: .ground)
                ],
                properties: [
                    PropertySpec(key: "cellCount", label: "Cells (1.5V)", defaultValue: .int(4), control: .numeric(min: 1, max: 6, step: 1, unit: "cells")),
                    PropertySpec(key: "voltage", label: "Total Voltage", defaultValue: .double(6.0), control: .numeric(min: 1.5, max: 9.0, step: 1.5, unit: "V")),
                    PropertySpec(key: "internalResistance", label: "Internal R", defaultValue: .double(0.4), control: .numeric(min: 0.01, max: 20.0, step: 0.05, unit: "Ω"))
                ],
                symbolKind: .batteryPackAA,
                simulationModelID: "voltage_source"
            ),
            ComponentDescriptor(
                typeID: "coin_cell_3v",
                displayName: "CR2032 Coin Cell (3V)",
                shortPrefix: "CELL",
                category: .power,
                summary: "Compact 3V lithium coin cell battery.",
                bodySize: GridSize(width: 3, height: 3),
                pins: [
                    PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 3, y: 1), role: .powerPositive),
                    PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 0, y: 1), role: .ground)
                ],
                properties: [
                    PropertySpec(key: "voltage", label: "Voltage", defaultValue: .double(3.0), control: .numeric(min: 1.5, max: 3.6, step: 0.1, unit: "V")),
                    PropertySpec(key: "internalResistance", label: "Internal R", defaultValue: .double(10.0), control: .numeric(min: 0.1, max: 100.0, step: 0.5, unit: "Ω"))
                ],
                symbolKind: .coinCell,
                simulationModelID: "voltage_source"
            ),
            ComponentDescriptor(
                typeID: "usb_5v",
                displayName: "USB 5V Rail",
                shortPrefix: "USB",
                category: .power,
                summary: "Regulated 5V USB power breakout.",
                bodySize: GridSize(width: 3, height: 2),
                pins: [
                    PinDefinition(id: "pos", label: "5V", offset: GridPoint(x: 3, y: 0), role: .powerPositive),
                    PinDefinition(id: "neg", label: "GND", offset: GridPoint(x: 3, y: 2), role: .ground)
                ],
                properties: [
                    PropertySpec(key: "voltage", label: "Voltage", defaultValue: .double(5.0), control: .numeric(min: 3.3, max: 20.0, step: 0.1, unit: "V"))
                ],
                symbolKind: .usbPower,
                simulationModelID: "voltage_source"
            ),
            ComponentDescriptor(
                typeID: "ground",
                displayName: "Ground (0V)",
                shortPrefix: "GND",
                category: .power,
                summary: "Reference 0V electrical ground node.",
                bodySize: GridSize(width: 2, height: 2),
                pins: [
                    PinDefinition(id: "gnd", label: "GND", offset: GridPoint(x: 1, y: 0), role: .ground)
                ],
                properties: [],
                symbolKind: .ground,
                simulationModelID: "ground"
            ),
            ComponentDescriptor(
                typeID: "function_generator",
                displayName: "Function Generator",
                shortPrefix: "FG",
                category: .power,
                summary: "Time-varying Sine, Square, or Triangle AC/DC signal generator.",
                bodySize: GridSize(width: 4, height: 3),
                pins: [
                    PinDefinition(id: "pos", label: "OUT", offset: GridPoint(x: 4, y: 1), role: .output),
                    PinDefinition(id: "neg", label: "GND", offset: GridPoint(x: 0, y: 1), role: .ground)
                ],
                properties: [
                    PropertySpec(key: "waveform", label: "Waveform", defaultValue: .string("Sine"), control: .picker(options: ["Sine", "Square", "Triangle"])),
                    PropertySpec(key: "amplitude", label: "Amplitude", defaultValue: .double(5.0), control: .numeric(min: 0.1, max: 24.0, step: 0.1, unit: "V")),
                    PropertySpec(key: "frequency", label: "Frequency", defaultValue: .double(2.0), control: .numeric(min: 0.1, max: 10000.0, step: 0.5, unit: "Hz")),
                    PropertySpec(key: "dcOffset", label: "DC Offset", defaultValue: .double(0.0), control: .numeric(min: -12.0, max: 12.0, step: 0.1, unit: "V"))
                ],
                symbolKind: .functionGenerator,
                simulationModelID: "function_generator"
            )
        ]
    }
}

public struct BuiltInPassivesPack: ComponentPack {
    public let packID = "builtin.passives"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        [
            ComponentDescriptor(
                typeID: "resistor",
                displayName: "Resistor",
                shortPrefix: "R",
                category: .passives,
                summary: "Fixed axial resistor.",
                bodySize: GridSize(width: 4, height: 2),
                pins: [
                    PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1), role: .passive),
                    PinDefinition(id: "b", label: "2", offset: GridPoint(x: 4, y: 1), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "resistance", label: "Resistance", defaultValue: .double(330.0), control: .numeric(min: 0.1, max: 10_000_000.0, step: 10.0, unit: "Ω")),
                    PropertySpec(key: "powerRating", label: "Max Power", defaultValue: .double(0.25), control: .numeric(min: 0.125, max: 10.0, step: 0.125, unit: "W"))
                ],
                symbolKind: .resistor,
                simulationModelID: "resistor"
            ),
            ComponentDescriptor(
                typeID: "potentiometer",
                displayName: "Potentiometer",
                shortPrefix: "POT",
                category: .passives,
                summary: "3-terminal variable resistor / voltage divider knob.",
                bodySize: GridSize(width: 4, height: 3),
                pins: [
                    PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 2), role: .passive),
                    PinDefinition(id: "wiper", label: "W", offset: GridPoint(x: 2, y: 0), role: .wiper),
                    PinDefinition(id: "b", label: "3", offset: GridPoint(x: 4, y: 2), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "resistance", label: "Total R", defaultValue: .double(10_000.0), control: .numeric(min: 10.0, max: 1_000_000.0, step: 100.0, unit: "Ω")),
                    PropertySpec(key: "wiper", label: "Wiper Position", defaultValue: .double(0.5), control: .slider(min: 0.01, max: 0.99, unit: "%"))
                ],
                symbolKind: .potentiometer,
                simulationModelID: "potentiometer",
                isInteractive: true
            ),
            ComponentDescriptor(
                typeID: "capacitor_electrolytic",
                displayName: "Electrolytic Capacitor",
                shortPrefix: "C",
                category: .passives,
                summary: "Polarized capacitor with transient charge/discharge dynamics.",
                bodySize: GridSize(width: 4, height: 2),
                pins: [
                    PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 0, y: 1), role: .anode),
                    PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 4, y: 1), role: .cathode)
                ],
                properties: [
                    PropertySpec(key: "capacitance", label: "Capacitance", defaultValue: .double(0.0001), control: .numeric(min: 1e-9, max: 1.0, step: 0.00001, unit: "F")),
                    PropertySpec(key: "maxVoltage", label: "Voltage Rating", defaultValue: .double(25.0), control: .numeric(min: 3.3, max: 100.0, step: 1.0, unit: "V"))
                ],
                symbolKind: .capacitorElectrolytic,
                simulationModelID: "capacitor"
            ),
            ComponentDescriptor(
                typeID: "capacitor_ceramic",
                displayName: "Ceramic Capacitor",
                shortPrefix: "C",
                category: .passives,
                summary: "Non-polarized ceramic disc capacitor for filtering & decoupling.",
                bodySize: GridSize(width: 4, height: 2),
                pins: [
                    PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1), role: .passive),
                    PinDefinition(id: "b", label: "2", offset: GridPoint(x: 4, y: 1), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "capacitance", label: "Capacitance", defaultValue: .double(0.000001), control: .numeric(min: 1e-12, max: 0.01, step: 1e-7, unit: "F"))
                ],
                symbolKind: .capacitorCeramic,
                simulationModelID: "capacitor"
            ),
            ComponentDescriptor(
                typeID: "inductor",
                displayName: "Inductor",
                shortPrefix: "L",
                category: .passives,
                summary: "Magnetic coil storing energy in a magnetic field.",
                bodySize: GridSize(width: 4, height: 2),
                pins: [
                    PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1), role: .passive),
                    PinDefinition(id: "b", label: "2", offset: GridPoint(x: 4, y: 1), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "inductance", label: "Inductance", defaultValue: .double(0.01), control: .numeric(min: 1e-6, max: 10.0, step: 0.001, unit: "H")),
                    PropertySpec(key: "seriesResistance", label: "Coil R", defaultValue: .double(1.0), control: .numeric(min: 0.01, max: 100.0, step: 0.1, unit: "Ω"))
                ],
                symbolKind: .inductor,
                simulationModelID: "inductor"
            ),
            ComponentDescriptor(
                typeID: "fuse",
                displayName: "Fuse",
                shortPrefix: "F",
                category: .passives,
                summary: "Overcurrent protection fuse that opens when current exceeds rating.",
                bodySize: GridSize(width: 4, height: 2),
                pins: [
                    PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1), role: .passive),
                    PinDefinition(id: "b", label: "2", offset: GridPoint(x: 4, y: 1), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "maxCurrent", label: "Trip Current", defaultValue: .double(0.5), control: .numeric(min: 0.01, max: 20.0, step: 0.05, unit: "A")),
                    PropertySpec(key: "blown", label: "Blown", defaultValue: .bool(false), control: .toggle),
                    PropertySpec(key: "meltingI2t", label: "Melting I²t (0 = auto)", defaultValue: .double(0), control: .numeric(min: 0, max: 1000, step: 0.001, unit: "A²s"))
                ],
                symbolKind: .fuse,
                simulationModelID: "fuse",
                isInteractive: true
            )
        ]
    }
}

public struct BuiltInDiodesLEDsPack: ComponentPack {
    public let packID = "builtin.diodes_leds"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        [
            ComponentDescriptor(
                typeID: "diode",
                displayName: "Diode (1N4148)",
                shortPrefix: "D",
                category: .diodesLEDs,
                summary: "Silicon rectifier / switching diode (~0.7V forward drop).",
                bodySize: GridSize(width: 4, height: 2),
                pins: [
                    PinDefinition(id: "anode", label: "A", offset: GridPoint(x: 0, y: 1), role: .anode),
                    PinDefinition(id: "cathode", label: "K", offset: GridPoint(x: 4, y: 1), role: .cathode)
                ],
                properties: [
                    PropertySpec(key: "forwardVoltage", label: "Forward Vf", defaultValue: .double(0.7), control: .numeric(min: 0.2, max: 1.5, step: 0.05, unit: "V"))
                ],
                symbolKind: .diode,
                simulationModelID: "diode"
            ),
            ComponentDescriptor(
                typeID: "zener_diode",
                displayName: "Zener Diode (5.1V)",
                shortPrefix: "ZD",
                category: .diodesLEDs,
                summary: "Voltage-regulating Zener diode with reverse breakdown.",
                bodySize: GridSize(width: 4, height: 2),
                pins: [
                    PinDefinition(id: "anode", label: "A", offset: GridPoint(x: 0, y: 1), role: .anode),
                    PinDefinition(id: "cathode", label: "K", offset: GridPoint(x: 4, y: 1), role: .cathode)
                ],
                properties: [
                    PropertySpec(key: "forwardVoltage", label: "Forward Vf", defaultValue: .double(0.7), control: .numeric(min: 0.2, max: 1.2, step: 0.05, unit: "V")),
                    PropertySpec(key: "zenerVoltage", label: "Zener Vz", defaultValue: .double(5.1), control: .numeric(min: 1.8, max: 24.0, step: 0.1, unit: "V"))
                ],
                symbolKind: .zenerDiode,
                simulationModelID: "zener_diode"
            ),
            Self.makeLED(typeID: "led_red", name: "Red LED", color: "Red", vf: 2.0),
            Self.makeLED(typeID: "led_green", name: "Green LED", color: "Green", vf: 2.2),
            Self.makeLED(typeID: "led_blue", name: "Blue LED", color: "Blue", vf: 3.1),
            Self.makeLED(typeID: "led_yellow", name: "Yellow LED", color: "Yellow", vf: 2.1),
            Self.makeLED(typeID: "led_white", name: "White LED", color: "White", vf: 3.2),
            ComponentDescriptor(
                typeID: "rgb_led",
                displayName: "RGB LED (Common Cathode)",
                shortPrefix: "RGB",
                category: .diodesLEDs,
                summary: "4-pin Red/Green/Blue LED with shared cathode pin.",
                bodySize: GridSize(width: 4, height: 3),
                pins: [
                    PinDefinition(id: "r", label: "R", offset: GridPoint(x: 0, y: 3), role: .anode),
                    PinDefinition(id: "cathode", label: "K", offset: GridPoint(x: 1, y: 3), role: .cathode),
                    PinDefinition(id: "g", label: "G", offset: GridPoint(x: 2, y: 3), role: .anode),
                    PinDefinition(id: "b", label: "B", offset: GridPoint(x: 3, y: 3), role: .anode)
                ],
                properties: [
                    PropertySpec(key: "maxCurrent", label: "Max Current/Ch", defaultValue: .double(0.03), control: .numeric(min: 0.01, max: 0.1, step: 0.005, unit: "A"))
                ],
                symbolKind: .rgbLed,
                simulationModelID: "rgb_led"
            ),
            ComponentDescriptor(
                typeID: "seven_segment",
                displayName: "7-Segment Display",
                shortPrefix: "DISP",
                category: .diodesLEDs,
                summary: "Common-cathode 7-segment numeric LED display.",
                bodySize: GridSize(width: 5, height: 6),
                pins: [
                    PinDefinition(id: "a", label: "A", offset: GridPoint(x: 1, y: 0), role: .anode),
                    PinDefinition(id: "b", label: "B", offset: GridPoint(x: 2, y: 0), role: .anode),
                    PinDefinition(id: "f", label: "F", offset: GridPoint(x: 3, y: 0), role: .anode),
                    PinDefinition(id: "g", label: "G", offset: GridPoint(x: 4, y: 0), role: .anode),
                    PinDefinition(id: "e", label: "E", offset: GridPoint(x: 1, y: 6), role: .anode),
                    PinDefinition(id: "d", label: "D", offset: GridPoint(x: 2, y: 6), role: .anode),
                    PinDefinition(id: "c", label: "C", offset: GridPoint(x: 3, y: 6), role: .anode),
                    PinDefinition(id: "com", label: "GND", offset: GridPoint(x: 4, y: 6), role: .cathode)
                ],
                properties: [
                    PropertySpec(key: "color", label: "Color", defaultValue: .string("Red"), control: .picker(options: ["Red", "Green", "Blue", "Yellow"]))
                ],
                symbolKind: .sevenSegment,
                simulationModelID: "seven_segment"
            )
        ]
    }

    private static func makeLED(typeID: String, name: String, color: String, vf: Double) -> ComponentDescriptor {
        ComponentDescriptor(
            typeID: typeID,
            displayName: name,
            shortPrefix: "LED",
            category: .diodesLEDs,
            summary: "\(color) light-emitting diode (Vf ≈ \(vf)V, max 30mA).",
            bodySize: GridSize(width: 3, height: 2),
            pins: [
                PinDefinition(id: "anode", label: "+", offset: GridPoint(x: 0, y: 1), role: .anode),
                PinDefinition(id: "cathode", label: "−", offset: GridPoint(x: 3, y: 1), role: .cathode)
            ],
            properties: [
                PropertySpec(key: "color", label: "Color", defaultValue: .string(color), control: .picker(options: ["Red", "Green", "Blue", "Yellow", "White"])),
                PropertySpec(key: "forwardVoltage", label: "Forward Vf", defaultValue: .double(vf), control: .numeric(min: 1.5, max: 4.0, step: 0.1, unit: "V")),
                PropertySpec(key: "maxCurrent", label: "Max Current", defaultValue: .double(0.03), control: .numeric(min: 0.005, max: 0.2, step: 0.005, unit: "A"))
            ],
            symbolKind: .led,
            simulationModelID: "led"
        )
    }
}

public struct BuiltInSwitchesPack: ComponentPack {
    public let packID = "builtin.switches"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        [
            ComponentDescriptor(
                typeID: "switch_spst",
                displayName: "Toggle Switch (SPST)",
                shortPrefix: "SW",
                category: .switches,
                summary: "Single-pole single-throw latching switch. Click to toggle.",
                bodySize: GridSize(width: 3, height: 2),
                pins: [
                    PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1), role: .passive),
                    PinDefinition(id: "b", label: "2", offset: GridPoint(x: 3, y: 1), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "closed", label: "Closed", defaultValue: .bool(true), control: .toggle)
                ],
                symbolKind: .switchSPST,
                simulationModelID: "switch_spst",
                isInteractive: true
            ),
            ComponentDescriptor(
                typeID: "pushbutton",
                displayName: "Pushbutton (Tactile)",
                shortPrefix: "BTN",
                category: .switches,
                summary: "Momentary normally-open tactile button. Click/hold to close.",
                bodySize: GridSize(width: 3, height: 2),
                pins: [
                    PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1), role: .passive),
                    PinDefinition(id: "b", label: "2", offset: GridPoint(x: 3, y: 1), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "closed", label: "Pressed", defaultValue: .bool(false), control: .toggle)
                ],
                symbolKind: .pushbutton,
                simulationModelID: "switch_spst",
                isInteractive: true
            ),
            ComponentDescriptor(
                typeID: "switch_spdt",
                displayName: "Slide Switch (SPDT)",
                shortPrefix: "SW",
                category: .switches,
                summary: "Single-pole double-throw selector switch (A or B).",
                bodySize: GridSize(width: 3, height: 3),
                pins: [
                    PinDefinition(id: "com", label: "COM", offset: GridPoint(x: 0, y: 1), role: .passive),
                    PinDefinition(id: "a", label: "A", offset: GridPoint(x: 3, y: 0), role: .passive),
                    PinDefinition(id: "b", label: "B", offset: GridPoint(x: 3, y: 2), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "position", label: "Throw", defaultValue: .string("A"), control: .picker(options: ["A", "B"]))
                ],
                symbolKind: .switchSPDT,
                simulationModelID: "switch_spdt",
                isInteractive: true
            ),
            ComponentDescriptor(
                typeID: "dip_switch_4",
                displayName: "4-Way DIP Switch",
                shortPrefix: "DIP",
                category: .switches,
                summary: "Bank of 4 independent breadboard-friendly SPST switches.",
                bodySize: GridSize(width: 5, height: 3),
                pins: [
                    PinDefinition(id: "a1", label: "1A", offset: GridPoint(x: 1, y: 0), role: .passive),
                    PinDefinition(id: "a2", label: "2A", offset: GridPoint(x: 2, y: 0), role: .passive),
                    PinDefinition(id: "a3", label: "3A", offset: GridPoint(x: 3, y: 0), role: .passive),
                    PinDefinition(id: "a4", label: "4A", offset: GridPoint(x: 4, y: 0), role: .passive),
                    PinDefinition(id: "b1", label: "1B", offset: GridPoint(x: 1, y: 3), role: .passive),
                    PinDefinition(id: "b2", label: "2B", offset: GridPoint(x: 2, y: 3), role: .passive),
                    PinDefinition(id: "b3", label: "3B", offset: GridPoint(x: 3, y: 3), role: .passive),
                    PinDefinition(id: "b4", label: "4B", offset: GridPoint(x: 4, y: 3), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "sw1", label: "Switch 1", defaultValue: .bool(true), control: .toggle),
                    PropertySpec(key: "sw2", label: "Switch 2", defaultValue: .bool(false), control: .toggle),
                    PropertySpec(key: "sw3", label: "Switch 3", defaultValue: .bool(false), control: .toggle),
                    PropertySpec(key: "sw4", label: "Switch 4", defaultValue: .bool(false), control: .toggle)
                ],
                symbolKind: .dipSwitch4,
                simulationModelID: "dip_switch_4",
                isInteractive: true
            )
        ]
    }
}

public struct BuiltInSemiconductorsPack: ComponentPack {
    public let packID = "builtin.semiconductors"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        [
            ComponentDescriptor(
                typeID: "npn_bjt",
                displayName: "NPN Transistor (2N2222)",
                shortPrefix: "Q",
                category: .semiconductors,
                summary: "General-purpose NPN bipolar junction transistor (β ≈ 100).",
                bodySize: GridSize(width: 3, height: 3),
                pins: [
                    PinDefinition(id: "collector", label: "C", offset: GridPoint(x: 2, y: 0), role: .collector),
                    PinDefinition(id: "base", label: "B", offset: GridPoint(x: 0, y: 1), role: .base),
                    PinDefinition(id: "emitter", label: "E", offset: GridPoint(x: 2, y: 3), role: .emitter)
                ],
                properties: [
                    PropertySpec(key: "beta", label: "Gain (hFE)", defaultValue: .double(100.0), control: .numeric(min: 10.0, max: 500.0, step: 10.0, unit: "")),
                    PropertySpec(key: "betaReverse", label: "Reverse gain", defaultValue: .double(2.0), control: .numeric(min: 0.1, max: 20.0, step: 0.1, unit: ""))
                ],
                symbolKind: .npnTransistor,
                simulationModelID: "npn_bjt"
            ),
            ComponentDescriptor(
                typeID: "pnp_bjt",
                displayName: "PNP Transistor (2N3906)",
                shortPrefix: "Q",
                category: .semiconductors,
                summary: "General-purpose PNP bipolar junction transistor (β ≈ 100).",
                bodySize: GridSize(width: 3, height: 3),
                pins: [
                    PinDefinition(id: "emitter", label: "E", offset: GridPoint(x: 2, y: 0), role: .emitter),
                    PinDefinition(id: "base", label: "B", offset: GridPoint(x: 0, y: 1), role: .base),
                    PinDefinition(id: "collector", label: "C", offset: GridPoint(x: 2, y: 3), role: .collector)
                ],
                properties: [
                    PropertySpec(key: "beta", label: "Gain (hFE)", defaultValue: .double(100.0), control: .numeric(min: 10.0, max: 500.0, step: 10.0, unit: "")),
                    PropertySpec(key: "betaReverse", label: "Reverse gain", defaultValue: .double(2.0), control: .numeric(min: 0.1, max: 20.0, step: 0.1, unit: ""))
                ],
                symbolKind: .pnpTransistor,
                simulationModelID: "pnp_bjt"
            ),
            ComponentDescriptor(
                typeID: "n_mosfet",
                displayName: "N-Channel MOSFET",
                shortPrefix: "M",
                category: .semiconductors,
                summary: "Enhancement-mode N-MOSFET switching transistor.",
                bodySize: GridSize(width: 3, height: 3),
                pins: [
                    PinDefinition(id: "drain", label: "D", offset: GridPoint(x: 2, y: 0), role: .drain),
                    PinDefinition(id: "gate", label: "G", offset: GridPoint(x: 0, y: 1), role: .gate),
                    PinDefinition(id: "source", label: "S", offset: GridPoint(x: 2, y: 3), role: .source)
                ],
                properties: [
                    PropertySpec(key: "vThreshold", label: "Vth", defaultValue: .double(2.0), control: .numeric(min: 0.5, max: 5.0, step: 0.1, unit: "V")),
                    PropertySpec(key: "rdsOn", label: "Rds(on)", defaultValue: .double(0.2), control: .numeric(min: 0.01, max: 10.0, step: 0.05, unit: "Ω")),
                    PropertySpec(key: "kp", label: "Kp (0 = from Rds)", defaultValue: .double(0.0), control: .numeric(min: 0.0, max: 100.0, step: 0.1, unit: "A/V²")),
                    PropertySpec(key: "lambda", label: "Lambda", defaultValue: .double(0.01), control: .numeric(min: 0.0, max: 0.2, step: 0.005, unit: "1/V"))
                ],
                symbolKind: .nMosfet,
                simulationModelID: "n_mosfet"
            ),
            ComponentDescriptor(
                typeID: "p_mosfet",
                displayName: "P-Channel MOSFET",
                shortPrefix: "M",
                category: .semiconductors,
                summary: "Enhancement-mode P-MOSFET. Pull the gate below the source to switch it on.",
                bodySize: GridSize(width: 3, height: 3),
                pins: [
                    PinDefinition(id: "source", label: "S", offset: GridPoint(x: 2, y: 0), role: .source),
                    PinDefinition(id: "gate", label: "G", offset: GridPoint(x: 0, y: 1), role: .gate),
                    PinDefinition(id: "drain", label: "D", offset: GridPoint(x: 2, y: 3), role: .drain)
                ],
                properties: [
                    PropertySpec(key: "vThreshold", label: "|Vth|", defaultValue: .double(2.0), control: .numeric(min: 0.5, max: 5.0, step: 0.1, unit: "V")),
                    PropertySpec(key: "rdsOn", label: "Rds(on)", defaultValue: .double(0.2), control: .numeric(min: 0.01, max: 10.0, step: 0.05, unit: "Ω")),
                    PropertySpec(key: "kp", label: "Kp (0 = from Rds)", defaultValue: .double(0.0), control: .numeric(min: 0.0, max: 100.0, step: 0.1, unit: "A/V²")),
                    PropertySpec(key: "lambda", label: "Lambda", defaultValue: .double(0.01), control: .numeric(min: 0.0, max: 0.2, step: 0.005, unit: "1/V"))
                ],
                symbolKind: .pMosfet,
                simulationModelID: "p_mosfet"
            ),
            ComponentDescriptor(
                typeID: "op_amp",
                displayName: "Op-Amp (LM741)",
                shortPrefix: "U",
                category: .semiconductors,
                summary: "Operational amplifier: swings to within 1–2 V of its rails and gives up to 25 mA.",
                bodySize: GridSize(width: 4, height: 4),
                pins: [
                    PinDefinition(id: "inPos", label: "+", offset: GridPoint(x: 0, y: 1), role: .input),
                    PinDefinition(id: "inNeg", label: "−", offset: GridPoint(x: 0, y: 3), role: .input),
                    PinDefinition(id: "out", label: "OUT", offset: GridPoint(x: 4, y: 2), role: .output),
                    PinDefinition(id: "vcc", label: "V+", offset: GridPoint(x: 2, y: 0), role: .powerPositive),
                    PinDefinition(id: "vee", label: "V−", offset: GridPoint(x: 2, y: 4), role: .ground)
                ],
                properties: [
                    PropertySpec(key: "openLoopGain", label: "Gain", defaultValue: .double(200_000.0), control: .numeric(min: 100.0, max: 1_000_000.0, step: 1000.0, unit: ""))
                ],
                symbolKind: .opAmp,
                simulationModelID: "op_amp"
            ),
            ComponentDescriptor(
                typeID: "timer_555",
                displayName: "555 Timer IC",
                shortPrefix: "U",
                category: .semiconductors,
                summary: "Classic 8-pin DIP 555 timer IC (astable/monostable oscillator).",
                bodySize: GridSize(width: 4, height: 5),
                pins: [
                    PinDefinition(id: "gnd", label: "GND", offset: GridPoint(x: 0, y: 1), role: .ground),
                    PinDefinition(id: "trig", label: "TRIG", offset: GridPoint(x: 0, y: 2), role: .input),
                    PinDefinition(id: "out", label: "OUT", offset: GridPoint(x: 0, y: 3), role: .output),
                    PinDefinition(id: "rst", label: "RST", offset: GridPoint(x: 0, y: 4), role: .input),
                    PinDefinition(id: "vcc", label: "VCC", offset: GridPoint(x: 4, y: 1), role: .powerPositive),
                    PinDefinition(id: "dis", label: "DIS", offset: GridPoint(x: 4, y: 2), role: .passive),
                    PinDefinition(id: "thr", label: "THR", offset: GridPoint(x: 4, y: 3), role: .input),
                    PinDefinition(id: "ctrl", label: "CTRL", offset: GridPoint(x: 4, y: 4), role: .passive)
                ],
                properties: [],
                symbolKind: .timer555,
                simulationModelID: "timer_555"
            )
        ]
    }
}

public struct BuiltInBoardsPack: ComponentPack {
    public let packID = "builtin.boards"
    public init() {}

    /// Authentic Raspberry Pi 40-pin GPIO header layout (2 columns x 20 rows).
    public static let raspberryPiPinout: [(id: String, label: String, role: PinRole)] = [
        // Row 0..19, left column (odd pins 1..39), right column (even pins 2..40)
        ("pin1", "3V3", .powerPositive),    ("pin2", "5V", .powerPositive),
        ("gpio2", "GP2", .gpio),            ("pin4", "5V", .powerPositive),
        ("gpio3", "GP3", .gpio),            ("pin6", "GND", .ground),
        ("gpio4", "GP4", .gpio),            ("gpio14", "GP14", .gpio),
        ("pin9", "GND", .ground),           ("gpio15", "GP15", .gpio),
        ("gpio17", "GP17", .gpio),          ("gpio18", "GP18", .gpio),
        ("gpio27", "GP27", .gpio),          ("pin14", "GND", .ground),
        ("gpio22", "GP22", .gpio),          ("gpio23", "GP23", .gpio),
        ("pin17", "3V3", .powerPositive),   ("gpio24", "GP24", .gpio),
        ("gpio10", "GP10", .gpio),          ("pin20", "GND", .ground),
        ("gpio9", "GP9", .gpio),            ("gpio25", "GP25", .gpio),
        ("gpio11", "GP11", .gpio),          ("gpio8", "GP8", .gpio),
        ("pin25", "GND", .ground),          ("gpio7", "GP7", .gpio),
        ("gpio0", "ID_SD", .gpio),          ("gpio1", "ID_SC", .gpio),
        ("gpio5", "GP5", .gpio),            ("pin30", "GND", .ground),
        ("gpio6", "GP6", .gpio),            ("gpio12", "GP12", .gpio),
        ("gpio13", "GP13", .gpio),          ("pin34", "GND", .ground),
        ("gpio19", "GP19", .gpio),          ("gpio16", "GP16", .gpio),
        ("gpio26", "GP26", .gpio),          ("gpio20", "GP20", .gpio),
        ("pin39", "GND", .ground),          ("gpio21", "GP21", .gpio)
    ]

    public var descriptors: [ComponentDescriptor] {
        var rpiPins: [PinDefinition] = []
        var rpiProps: [PropertySpec] = [
            PropertySpec(key: "powered", label: "Board Power", defaultValue: .bool(true), control: .toggle)
        ]

        // Place 40 pins along right edge (2 cols x 20 rows) so the green Pi PCB sits nicely to the left.
        for row in 0..<20 {
            let left = Self.raspberryPiPinout[row * 2]
            let right = Self.raspberryPiPinout[row * 2 + 1]
            rpiPins.append(PinDefinition(id: left.id, label: left.label, offset: GridPoint(x: 6, y: row + 1), role: left.role))
            rpiPins.append(PinDefinition(id: right.id, label: right.label, offset: GridPoint(x: 8, y: row + 1), role: right.role))
        }

        // Expose interactive controls for key popular GPIOs (and any GPIO can be toggled via inspector)
        let featuredGPIOs = ["gpio17", "gpio18", "gpio27", "gpio22", "gpio23", "gpio24", "gpio25", "gpio4", "gpio5", "gpio6", "gpio12", "gpio13", "gpio16", "gpio19", "gpio20", "gpio21", "gpio26"]
        for gpio in featuredGPIOs {
            let defaultMode = (gpio == "gpio17") ? "HIGH" : (gpio == "gpio18" ? "BLINK" : "LOW")
            rpiProps.append(PropertySpec(
                key: "mode_\(gpio)",
                label: gpio.uppercased(),
                defaultValue: .string(defaultMode),
                control: .picker(options: ["LOW", "HIGH", "BLINK", "INPUT"])
            ))
        }

        // Raspberry Pi Pico (compact breadboard-mountable 10-row-per-side subset with real GP0..GP15, 3V3, VBUS, GND)
        let picoLeft: [(String, String, PinRole)] = [
            ("gp0", "GP0", .gpio), ("gp1", "GP1", .gpio), ("gnd1", "GND", .ground),
            ("gp2", "GP2", .gpio), ("gp3", "GP3", .gpio), ("gp4", "GP4", .gpio),
            ("gp5", "GP5", .gpio), ("gnd2", "GND", .ground), ("gp6", "GP6", .gpio), ("gp7", "GP7", .gpio)
        ]
        let picoRight: [(String, String, PinRole)] = [
            ("vbus", "5V", .powerPositive), ("vsys", "VSYS", .powerPositive), ("gnd3", "GND", .ground),
            ("3v3", "3V3", .powerPositive), ("gp15", "GP15", .gpio), ("gp14", "GP14", .gpio),
            ("gp13", "GP13", .gpio), ("gnd4", "GND", .ground), ("gp12", "GP12", .gpio), ("gp11", "GP11", .gpio)
        ]
        var picoPins: [PinDefinition] = []
        var picoProps: [PropertySpec] = [
            PropertySpec(key: "powered", label: "USB Power", defaultValue: .bool(true), control: .toggle)
        ]
        for i in 0..<10 {
            picoPins.append(PinDefinition(id: picoLeft[i].0, label: picoLeft[i].1, offset: GridPoint(x: 0, y: i + 1), role: picoLeft[i].2))
            picoPins.append(PinDefinition(id: picoRight[i].0, label: picoRight[i].1, offset: GridPoint(x: 4, y: i + 1), role: picoRight[i].2))
            if picoLeft[i].2 == .gpio {
                let def = (picoLeft[i].0 == "gp0") ? "HIGH" : "LOW"
                picoProps.append(PropertySpec(key: "mode_\(picoLeft[i].0)", label: picoLeft[i].1, defaultValue: .string(def), control: .picker(options: ["LOW", "HIGH", "BLINK", "INPUT"])))
            }
            if picoRight[i].2 == .gpio {
                let def = (picoRight[i].0 == "gp15") ? "BLINK" : "LOW"
                picoProps.append(PropertySpec(key: "mode_\(picoRight[i].0)", label: picoRight[i].1, defaultValue: .string(def), control: .picker(options: ["LOW", "HIGH", "BLINK", "INPUT"])))
            }
        }

        rpiProps += BoardScript.properties
        picoProps += BoardScript.properties

        return [
            ComponentDescriptor(
                typeID: "raspberry_pi_4",
                displayName: "Raspberry Pi 4 (40-Pin GPIO)",
                shortPrefix: "RPI",
                category: .boards,
                summary: "Raspberry Pi with full 40-pin header: 3.3V, 5V, GND, and interactive GPIO (HIGH/LOW/BLINK/INPUT).",
                bodySize: GridSize(width: 9, height: 22),
                pins: rpiPins,
                properties: rpiProps,
                symbolKind: .raspberryPiHeader,
                simulationModelID: "raspberry_pi",
                isInteractive: true
            ),
            ComponentDescriptor(
                typeID: "raspberry_pi_pico",
                displayName: "Raspberry Pi Pico",
                shortPrefix: "PICO",
                category: .boards,
                summary: "Breadboard-friendly RP2040 microcontroller with 3.3V, 5V VBUS, GND, and interactive GPIO pins.",
                bodySize: GridSize(width: 4, height: 12),
                pins: picoPins,
                properties: picoProps,
                symbolKind: .raspberryPiPico,
                simulationModelID: "raspberry_pi_pico",
                isInteractive: true
            )
        ]
    }
}

public struct BuiltInOutputsProbesPack: ComponentPack {
    public let packID = "builtin.outputs_probes"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        [
            ComponentDescriptor(
                typeID: "buzzer",
                displayName: "Piezo Buzzer",
                shortPrefix: "BZ",
                category: .outputs,
                summary: "Active piezo sounder that activates above 2.0V.",
                bodySize: GridSize(width: 3, height: 3),
                pins: [
                    PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 0, y: 1), role: .anode),
                    PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 3, y: 1), role: .cathode)
                ],
                properties: [
                    PropertySpec(key: "resistance", label: "Impedance", defaultValue: .double(150.0), control: .numeric(min: 16.0, max: 2000.0, step: 10.0, unit: "Ω"))
                ],
                symbolKind: .buzzer,
                simulationModelID: "buzzer"
            ),
            ComponentDescriptor(
                typeID: "dc_motor",
                displayName: "DC Motor",
                shortPrefix: "MOT",
                category: .outputs,
                summary: "Brushed DC motor that spins proportionally to applied voltage.",
                bodySize: GridSize(width: 4, height: 3),
                pins: [
                    PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 0, y: 1), role: .passive),
                    PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 4, y: 1), role: .passive)
                ],
                properties: [
                    PropertySpec(key: "resistance", label: "Armature R", defaultValue: .double(12.0), control: .numeric(min: 1.0, max: 200.0, step: 1.0, unit: "Ω")),
                    PropertySpec(key: "ratedVoltage", label: "Rated V", defaultValue: .double(6.0), control: .numeric(min: 1.5, max: 24.0, step: 0.5, unit: "V"))
                ],
                symbolKind: .dcMotor,
                simulationModelID: "dc_motor"
            ),
            ComponentDescriptor(
                typeID: "voltmeter",
                displayName: "Voltmeter",
                shortPrefix: "VM",
                category: .outputs,
                summary: "High-impedance (10 MΩ) live voltage readout between + and − probes.",
                bodySize: GridSize(width: 3, height: 3),
                pins: [
                    PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 0, y: 1), role: .probe),
                    PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 3, y: 1), role: .probe)
                ],
                properties: [],
                symbolKind: .voltmeter,
                simulationModelID: "voltmeter"
            ),
            ComponentDescriptor(
                typeID: "ammeter",
                displayName: "Ammeter",
                shortPrefix: "AM",
                category: .outputs,
                summary: "Low-impedance (0.001 Ω) inline current meter.",
                bodySize: GridSize(width: 3, height: 3),
                pins: [
                    PinDefinition(id: "pos", label: "+", offset: GridPoint(x: 0, y: 1), role: .probe),
                    PinDefinition(id: "neg", label: "−", offset: GridPoint(x: 3, y: 1), role: .probe)
                ],
                properties: [],
                symbolKind: .ammeter,
                simulationModelID: "ammeter"
            ),
            ComponentDescriptor(
                typeID: "oscilloscope_probe",
                displayName: "Oscilloscope Probe",
                shortPrefix: "CH",
                category: .outputs,
                summary: "Plots live node voltage over time in the bottom Oscilloscope drawer.",
                bodySize: GridSize(width: 2, height: 2),
                pins: [
                    PinDefinition(id: "probe", label: "IN", offset: GridPoint(x: 0, y: 1), role: .probe)
                ],
                properties: [
                    PropertySpec(key: "channelColor", label: "Trace Color", defaultValue: .string("Blue"), control: .picker(options: ["Blue", "Green", "Yellow", "Red", "Cyan"]))
                ],
                symbolKind: .oscilloscopeProbe,
                simulationModelID: "oscilloscope_probe"
            )
        ]
    }
}
