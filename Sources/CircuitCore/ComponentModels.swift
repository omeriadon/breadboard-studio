import Foundation

public enum ComponentCategory: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case breadboards = "Breadboards"
    case power = "Power & Sources"
    case passives = "Passives"
    case diodesLEDs = "Diodes & LEDs"
    case switches = "Switches & Input"
    case semiconductors = "Transistors & ICs"
    case boards = "Boards & MCUs"
    case outputs = "Outputs & Probes"
    case customICs = "Custom ICs"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .breadboards: return "square.grid.3x3.fill"
        case .power: return "bolt.batteryblock.fill"
        case .passives: return "waveform.path.ecg"
        case .diodesLEDs: return "lightbulb.led.fill"
        case .switches: return "switch.2"
        case .semiconductors: return "cpu"
        case .boards: return "memorychip.fill"
        case .outputs: return "gauge.with.dots.needle.67percent"
        case .customICs: return "shippingbox.fill"
        }
    }
}

public enum PinRole: String, Codable, Hashable, Sendable {
    case passive
    case powerPositive
    case ground
    case anode
    case cathode
    case base
    case collector
    case emitter
    case gate
    case drain
    case source
    case input
    case output
    case gpio
    case wiper
    case probe
}

public struct PinDefinition: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var offset: GridPoint
    public var role: PinRole

    public init(id: String, label: String, offset: GridPoint, role: PinRole = .passive) {
        self.id = id
        self.label = label
        self.offset = offset
        self.role = role
    }
}

public enum PropertyValue: Hashable, Codable, Sendable {
    case double(Double)
    case int(Int)
    case bool(Bool)
    case string(String)

    public var doubleValue: Double? {
        switch self {
        case .double(let v): return v
        case .int(let v): return Double(v)
        default: return nil
        }
    }

    public var intValue: Int? {
        switch self {
        case .int(let v): return v
        case .double(let v): return Int(v)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    public var stringValue: String? {
        if case .string(let v) = self { return v }
        return nil
    }
}

public enum PropertyControlKind: Hashable, Codable, Sendable {
    case numeric(min: Double, max: Double, step: Double, unit: String)
    case slider(min: Double, max: Double, unit: String)
    case toggle
    case picker(options: [String])
    case text
    /// Multi-line monospaced text.
    case code
}

public struct PropertySpec: Hashable, Codable, Sendable, Identifiable {
    public var id: String { key }
    public var key: String
    public var label: String
    public var defaultValue: PropertyValue
    public var control: PropertyControlKind

    public init(key: String, label: String, defaultValue: PropertyValue, control: PropertyControlKind) {
        self.key = key
        self.label = label
        self.defaultValue = defaultValue
        self.control = control
    }
}

public enum SymbolKind: String, Codable, Hashable, Sendable {
    case voltageSource
    case battery9V
    case batteryPackAA
    case coinCell
    case usbPower
    case ground
    case functionGenerator
    case resistor
    case potentiometer
    case capacitorElectrolytic
    case capacitorCeramic
    case inductor
    case fuse
    case diode
    case zenerDiode
    case led
    case rgbLed
    case sevenSegment
    case switchSPST
    case pushbutton
    case switchSPDT
    case dipSwitch4
    case npnTransistor
    case pnpTransistor
    case nMosfet
    case pMosfet
    case opAmp
    case timer555
    case raspberryPiHeader
    case raspberryPiPico
    case buzzer
    case dcMotor
    case voltmeter
    case ammeter
    case oscilloscopeProbe
    case customIC
    case arduinoUno
    case esp32DevKit
    case photoresistor
    case thermistor
    case relaySPDT
    case servoMotor
    case ic74HC00
    case ic74HC04
    case lm7805
    case ams1117
    case lipoPack
    case solarCell
    case barrelJack
    case slidePotentiometer
    case rotaryEncoder
    case joystick
    case pirSensor
    case ultrasonicSensor
    case tmp36
    case hallSensor
    case ledBarGraph
    case neoPixelStrip
    case oledDisplay
    case stepperMotor
    case speaker
    case l293d
    case pc817
    case levelShifter
    case crystal
    case ic74HC08
    case ic74HC32
    case ic74HC86
    case ic74HC02
    case ic74HC74
    case ic74HC595
    case ic74HC161
    case ic74HC138
    case cd4511
    case lcd1602
    case logicProbe
    case clockGenerator
    case cd4017
    case ic74HC14
    case lm358
    case lm339
    case lm386
    case bridgeRectifier
    case transformer
    case solidStateRelay
    case quadSevenSegment
    case electretMicrophone
    case lm317
    case schottkyDiode
    case tl431
    case acs712
    case ic74HC4051
    case ic74HC165
    case irLED
    case irPhotodiode
    case eeprom24LC256
    case ds3231
}

/// Modular, data-driven definition of a circuit component.
/// New components can be added simply by registering a new `ComponentDescriptor` in `ComponentCatalog`.
public struct ComponentDescriptor: Hashable, Codable, Sendable, Identifiable {
    public var id: String { typeID }
    public var typeID: String
    public var displayName: String
    public var shortPrefix: String
    public var category: ComponentCategory
    public var summary: String
    public var bodySize: GridSize
    public var pins: [PinDefinition]
    public var properties: [PropertySpec]
    public var symbolKind: SymbolKind
    public var simulationModelID: String
    public var isInteractive: Bool
    /// Vector artwork for a part drawn in the part designer. `nil` for every other part.
    public var artwork: PartArtwork? = nil

    public init(
        typeID: String,
        displayName: String,
        shortPrefix: String,
        category: ComponentCategory,
        summary: String,
        bodySize: GridSize,
        pins: [PinDefinition],
        properties: [PropertySpec] = [],
        symbolKind: SymbolKind,
        simulationModelID: String,
        isInteractive: Bool = false
    ) {
        self.typeID = typeID
        self.displayName = displayName
        self.shortPrefix = shortPrefix
        self.category = category
        self.summary = summary
        self.bodySize = bodySize
        self.pins = pins
        self.properties = properties
        self.symbolKind = symbolKind
        self.simulationModelID = simulationModelID
        self.isInteractive = isInteractive
    }

    public var defaultPropertyMap: [String: PropertyValue] {
        var map: [String: PropertyValue] = [:]
        for prop in properties {
            map[prop.key] = prop.defaultValue
        }
        return map
    }
}

/// An instantiated component placed on the canvas.
public struct ComponentInstance: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var typeID: String
    public var label: String
    public var position: GridPoint
    public var rotation: Rotation
    public var properties: [String: PropertyValue]
    /// Grid offset of the reference / value text from its default spot above the component.
    public var labelOffset: GridPoint?
    /// Mirrors the pins left to right within the area they cover, before rotation.
    public var flippedHorizontal: Bool = false
    /// Mirrors the pins top to bottom within the area they cover, before rotation.
    public var flippedVertical: Bool = false
    /// Where the part sits in the schematic view; `nil` follows `position`.
    public var schematicPosition: GridPoint?
    /// The part's turn in the schematic view; `nil` follows `rotation`.
    public var schematicRotation: Rotation?
    /// The part's mirroring in the schematic view; `nil` follows the breadboard's.
    public var schematicFlippedHorizontal: Bool?
    public var schematicFlippedVertical: Bool?
    /// Where the schematic draws the name and value, when dragged.
    public var schematicLabelOffset: GridPoint?
    /// Set on the parts of a schematic view, whose symbols are slimmer than their bodies. Not saved.
    public var isSchematicSymbol = false

    public init(
        id: UUID = UUID(),
        typeID: String,
        label: String,
        position: GridPoint,
        rotation: Rotation = .deg0,
        properties: [String: PropertyValue] = [:],
        labelOffset: GridPoint? = nil,
        flippedHorizontal: Bool = false,
        flippedVertical: Bool = false,
        schematicPosition: GridPoint? = nil,
        schematicRotation: Rotation? = nil
    ) {
        self.id = id
        self.typeID = typeID
        self.label = label
        self.position = position
        self.rotation = rotation
        self.properties = properties
        self.labelOffset = labelOffset
        self.flippedHorizontal = flippedHorizontal
        self.flippedVertical = flippedVertical
        self.schematicPosition = schematicPosition
        self.schematicRotation = schematicRotation
    }

    private enum CodingKeys: String, CodingKey {
        case id, typeID, label, position, rotation, properties, labelOffset
        case flippedHorizontal, flippedVertical, schematicPosition, schematicRotation
        case schematicFlippedHorizontal, schematicFlippedVertical, schematicLabelOffset
    }

    /// Files saved before mirroring existed lack the flip keys; they decode as not flipped.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        typeID = try values.decode(String.self, forKey: .typeID)
        label = try values.decode(String.self, forKey: .label)
        position = try values.decode(GridPoint.self, forKey: .position)
        rotation = try values.decode(Rotation.self, forKey: .rotation)
        properties = try values.decode([String: PropertyValue].self, forKey: .properties)
        labelOffset = try values.decodeIfPresent(GridPoint.self, forKey: .labelOffset)
        flippedHorizontal = try values.decodeIfPresent(Bool.self, forKey: .flippedHorizontal) ?? false
        flippedVertical = try values.decodeIfPresent(Bool.self, forKey: .flippedVertical) ?? false
        schematicPosition = try values.decodeIfPresent(GridPoint.self, forKey: .schematicPosition)
        schematicRotation = try values.decodeIfPresent(Rotation.self, forKey: .schematicRotation)
        schematicFlippedHorizontal = try values.decodeIfPresent(Bool.self, forKey: .schematicFlippedHorizontal)
        schematicFlippedVertical = try values.decodeIfPresent(Bool.self, forKey: .schematicFlippedVertical)
        schematicLabelOffset = try values.decodeIfPresent(GridPoint.self, forKey: .schematicLabelOffset)
    }

    /// Mirrors the part as seen on screen. The flip flags apply before rotation,
    /// so a quarter-turned part swaps which flag a screen direction maps to.
    public mutating func toggleMirror(screenHorizontal: Bool) {
        let isQuarterTurned = rotation == .deg90 || rotation == .deg270
        if screenHorizontal != isQuarterTurned {
            flippedHorizontal.toggle()
        } else {
            flippedVertical.toggle()
        }
    }

    public func worldPosition(for pin: PinDefinition) -> GridPoint {
        position + localOffset(for: pin).rotated(by: rotation)
    }

    /// The pin's offset after mirroring and before rotation.
    ///
    /// The mirror axis is the middle of the area covered by the part's pins, so a flipped part keeps
    /// its footprint. Only parts in the shared catalog can be mirrored; custom ICs ignore the flags.
    public func localOffset(for pin: PinDefinition) -> GridPoint {
        guard flippedHorizontal || flippedVertical,
              let pins = ComponentCatalog.shared.descriptor(for: typeID)?.pins else {
            return pin.offset
        }
        var offset = pin.offset
        if flippedHorizontal, let low = pins.map(\.offset.x).min(), let high = pins.map(\.offset.x).max() {
            offset.x = low + high - offset.x
        }
        if flippedVertical, let low = pins.map(\.offset.y).min(), let high = pins.map(\.offset.y).max() {
            offset.y = low + high - offset.y
        }
        return offset
    }

    public func doubleProperty(_ key: String, default fallback: Double) -> Double {
        properties[key]?.doubleValue ?? fallback
    }

    public func boolProperty(_ key: String, default fallback: Bool) -> Bool {
        properties[key]?.boolValue ?? fallback
    }

    public func stringProperty(_ key: String, default fallback: String) -> String {
        properties[key]?.stringValue ?? fallback
    }

    public func intProperty(_ key: String, default fallback: Int) -> Int {
        properties[key]?.intValue ?? fallback
    }
}

/// Endpoints for wires: either a component pin, a breadboard tie-point hole, or a free grid junction.
public enum PinEndpoint: Hashable, Codable, Sendable {
    case componentPin(componentID: UUID, pinID: String)
    case breadboardHole(breadboardID: UUID, holeID: String)
    case gridJunction(GridPoint)
}

public enum WireColor: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case red = "Red"
    case black = "Black"
    case blue = "Blue"
    case green = "Green"
    case yellow = "Yellow"
    case orange = "Orange"
    case purple = "Purple"
    case cyan = "Cyan"
    case white = "White"

    public var id: String { rawValue }
}

public enum WireRoutingStyle: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case orthogonal = "Orthogonal"
    case jumperCurved = "Jumper"
    case straight = "Straight"

    public var id: String { rawValue }
}

public struct Wire: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var start: PinEndpoint
    public var end: PinEndpoint
    public var color: WireColor
    public var routingStyle: WireRoutingStyle
    public var waypoints: [GridPoint]
    public var label: String

    public init(
        id: UUID = UUID(),
        start: PinEndpoint,
        end: PinEndpoint,
        color: WireColor = .green,
        routingStyle: WireRoutingStyle = .orthogonal,
        waypoints: [GridPoint] = [],
        label: String = ""
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.color = color
        self.routingStyle = routingStyle
        self.waypoints = waypoints
        self.label = label
    }
}

/// Standard electrical value formatting helper (e.g., 4700 -> "4.7 kΩ").
public enum EngineeringFormatter {
    public static func format(_ value: Double, unit: String, precision: Int = 2) -> String {
        let absVal = abs(value)
        if !absVal.isFinite || absVal < 1e-15 {
            return "0 \(unit)"
        }
        let prefixes: [(Double, String)] = [
            (1e9, "G"),
            (1e6, "M"),
            (1e3, "k"),
            (1.0, ""),
            (1e-3, "m"),
            (1e-6, "µ"),
            (1e-9, "n"),
            (1e-12, "p")
        ]
        for (scale, prefix) in prefixes {
            if absVal >= scale * 0.9999 {
                let scaled = value / scale
                let rounded = abs(scaled) < 0.005 ? 0 : scaled
                let formatted: String
                if abs(rounded - rounded.rounded()) < 0.005 {
                    formatted = String(format: "%.0f", rounded)
                } else {
                    formatted = String(format: "%.\(precision)f", rounded)
                        .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
                        .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
                }
                return "\(formatted) \(prefix)\(unit)"
            }
        }
        return String(format: "%.2e \(unit)", value)
    }
}
