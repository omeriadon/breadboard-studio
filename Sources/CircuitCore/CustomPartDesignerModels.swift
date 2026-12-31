import Foundation

/// The physical quantity a typed property holds.
public enum PartUnitKind: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case resistanceOhm
    case capacitanceFarad
    case inductanceHenry
    case voltageVolt
    case currentAmp
    case frequencyHz
    case powerWatt
    case temperatureC
    case percentage
    case dimensionless
    case text

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .resistanceOhm: return "Ω"
        case .capacitanceFarad: return "F"
        case .inductanceHenry: return "H"
        case .voltageVolt: return "V"
        case .currentAmp: return "A"
        case .frequencyHz: return "Hz"
        case .powerWatt: return "W"
        case .temperatureC: return "°C"
        case .percentage: return "%"
        case .dimensionless, .text: return ""
        }
    }

    /// Spellings accepted after a number, longest first.
    var suffixes: [String] {
        switch self {
        case .resistanceOhm: return ["ohms", "ohm", "Ω", "\u{2126}"]
        case .capacitanceFarad: return ["F"]
        case .inductanceHenry: return ["H"]
        case .voltageVolt: return ["V", "v"]
        case .currentAmp: return ["A"]
        case .frequencyHz: return ["Hz", "hz"]
        case .powerWatt: return ["W"]
        case .temperatureC: return ["°C", "℃", "C"]
        case .percentage: return ["%"]
        case .dimensionless, .text: return []
        }
    }

    var usesPrefixes: Bool {
        switch self {
        case .temperatureC, .percentage, .dimensionless, .text: return false
        default: return true
        }
    }
}

/// Parsing and formatting of values with SI prefixes, such as `4.7k` or `100nF`.
public enum SIValue {
    /// `M` is mega and `m` is milli. With no `unit`, any known unit suffix is accepted.
    public static func parse(_ text: String, unit: PartUnitKind? = nil) -> Double? {
        var body = text.filter { !$0.isWhitespace }
        let suffixes = unit.map(\.suffixes) ?? PartUnitKind.allCases.flatMap(\.suffixes).sorted { $0.count > $1.count }
        if let suffix = suffixes.first(where: { body.hasSuffix($0) }) {
            body.removeLast(suffix.count)
        }
        // `1,000`: commas only where they group thousands.
        if body.wholeMatch(of: /[+\-]?\d{1,3}(,\d{3})+(\.\d+)?/) != nil {
            body.removeAll { $0 == "," }
        }
        var scale = 1.0
        // `4k7` and `2R2`, where the prefix or `R` stands for the decimal point.
        if unit?.usesPrefixes ?? true,
           let match = body.wholeMatch(of: /([+\-]?\d+)([pnuµμmkKMGR])(\d+)/) {
            body = "\(match.1).\(match.3)\(match.2 == "R" ? "" : String(match.2))"
        }
        if unit?.usesPrefixes ?? true {
            let prefixes: [(String, Double)] = [
                ("p", 1e-12), ("n", 1e-9), ("u", 1e-6), ("µ", 1e-6), ("μ", 1e-6),
                ("m", 1e-3), ("k", 1e3), ("K", 1e3), ("M", 1e6), ("G", 1e9)
            ]
            // `meg` in any case is mega, so it must be matched before the single-letter `M`, `m` and `G`.
            if body.lowercased().hasSuffix("meg") {
                body.removeLast(3)
                scale = 1e6
            } else if let prefix = prefixes.first(where: { body.hasSuffix($0.0) }) {
                body.removeLast(prefix.0.count)
                scale = prefix.1
            }
        }
        // Rejects "inf", "nan" and hexadecimal, which `Double` would otherwise accept.
        guard !body.isEmpty, body.allSatisfy({ "0123456789.+-eE".contains($0) }),
              let number = Double(body), (number * scale).isFinite else {
            return nil
        }
        // Dividing by a power of ten rounds better than multiplying by its inverse.
        return scale < 1 ? number / (1 / scale).rounded() : number * scale
    }

    public static func format(_ value: Double, unit: PartUnitKind) -> String {
        if unit.usesPrefixes {
            return EngineeringFormatter.format(value, unit: unit.symbol)
        }
        let number = value == value.rounded() && abs(value) < 1e15
            ? String(format: "%.0f", value)
            : String(value)
        return unit.symbol.isEmpty ? number : "\(number) \(unit.symbol)"
    }
}

/// A property of a user-designed part, with its unit and allowed range.
public struct TypedPartProperty: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { key }
    public var key: String
    public var label: String
    public var unitKind: PartUnitKind
    /// The number in base units. Unused for `.text`.
    public var value: Double
    /// The content of a `.text` property.
    public var text: String
    public var minValue: Double?
    public var maxValue: Double?
    public var warnOnEdit: Bool
    public var showOnCanvas: Bool

    public init(
        key: String,
        label: String,
        unitKind: PartUnitKind,
        value: Double = 0,
        text: String = "",
        minValue: Double? = nil,
        maxValue: Double? = nil,
        warnOnEdit: Bool = false,
        showOnCanvas: Bool = false
    ) {
        self.key = key
        self.label = label
        self.unitKind = unitKind
        self.value = value
        self.text = text
        self.minValue = minValue
        self.maxValue = maxValue
        self.warnOnEdit = warnOnEdit
        self.showOnCanvas = showOnCanvas
    }

    public var formattedValue: String {
        unitKind == .text ? text : SIValue.format(value, unit: unitKind)
    }
}

/// A point in a symbol's own coordinates, in grid units with Y downward.
public struct SymbolPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// One vector primitive of a schematic symbol.
public enum SymbolShape: Codable, Equatable, Hashable, Sendable {
    case line(from: SymbolPoint, to: SymbolPoint)
    case rect(origin: SymbolPoint, width: Double, height: Double)
    case circle(center: SymbolPoint, radius: Double)
    case arc(center: SymbolPoint, radius: Double, startDegrees: Double, endDegrees: Double)
    case polyline(points: [SymbolPoint])
    /// Shows the value of the property named `boundKey`.
    case dynamicText(position: SymbolPoint, boundKey: String)
}

public enum SymbolPinDirection: String, CaseIterable, Codable, Hashable, Sendable {
    case left
    case right
    case up
    case down
}

public struct SymbolPin: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var number: String
    public var position: SymbolPoint
    public var direction: SymbolPinDirection
    public var length: Double

    public init(
        id: String,
        name: String,
        number: String,
        position: SymbolPoint,
        direction: SymbolPinDirection,
        length: Double = 1
    ) {
        self.id = id
        self.name = name
        self.number = number
        self.position = position
        self.direction = direction
        self.length = length
    }
}

/// A part designed visually, stored as data.
public struct CustomPartDefinition: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var designatorPrefix: String
    public var category: ComponentCategory
    public var description: String
    public var defaultFootprintID: String
    public var properties: [TypedPartProperty]
    public var shapes: [SymbolShape]
    public var pins: [SymbolPin]

    public init(
        id: UUID = UUID(),
        name: String,
        designatorPrefix: String,
        category: ComponentCategory = .customICs,
        description: String = "",
        defaultFootprintID: String = "DIP-8",
        properties: [TypedPartProperty] = [],
        shapes: [SymbolShape] = [],
        pins: [SymbolPin] = []
    ) {
        self.id = id
        self.name = name
        self.designatorPrefix = designatorPrefix
        self.category = category
        self.description = description
        self.defaultFootprintID = defaultFootprintID
        self.properties = properties
        self.shapes = shapes
        self.pins = pins
    }
}

public struct CustomPartValidationIssue: Equatable, Hashable, Sendable {
    public enum Code: String, Sendable {
        case emptyName
        case emptyPrefix
        case noShapes
        case noPins
        case duplicatePinID
        case duplicatePinNumber
        case emptyPropertyKey
        case duplicatePropertyKey
        case invalidRange
        case valueOutOfRange
        case unboundText
        case unknownFootprint
        case footprintTooSmall
    }

    public var code: Code
    public var message: String
}

public enum CustomPartValidator {
    public static func validate(_ part: CustomPartDefinition) -> [CustomPartValidationIssue] {
        var issues: [CustomPartValidationIssue] = []
        func add(_ code: CustomPartValidationIssue.Code, _ message: String) {
            issues.append(CustomPartValidationIssue(code: code, message: message))
        }
        func isBlank(_ text: String) -> Bool {
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        if isBlank(part.name) {
            add(.emptyName, "The part needs a name.")
        }
        if isBlank(part.designatorPrefix) {
            add(.emptyPrefix, "The part needs a designator prefix.")
        }
        if part.shapes.isEmpty {
            add(.noShapes, "The symbol needs at least one shape.")
        }
        if part.pins.isEmpty {
            add(.noPins, "The symbol needs at least one pin.")
        }

        var ids: Set<String> = []
        var numbers: Set<String> = []
        for pin in part.pins {
            if !ids.insert(pin.id).inserted {
                add(.duplicatePinID, "Pin ID \(pin.id) is used twice.")
            }
            if !numbers.insert(pin.number).inserted {
                add(.duplicatePinNumber, "Pin number \(pin.number) is used twice.")
            }
        }

        var keys: Set<String> = []
        for property in part.properties {
            if isBlank(property.key) {
                add(.emptyPropertyKey, "A property has no key.")
            } else if !keys.insert(property.key).inserted {
                add(.duplicatePropertyKey, "Property \(property.key) is defined twice.")
            }
            guard property.unitKind != .text else {
                continue
            }
            let low = property.minValue ?? -.greatestFiniteMagnitude
            let high = property.maxValue ?? .greatestFiniteMagnitude
            if !low.isFinite || !high.isFinite || low > high {
                add(.invalidRange, "\(property.label): the minimum is above the maximum or not a number.")
            } else if !property.value.isFinite || property.value < low || property.value > high {
                add(.valueOutOfRange, "\(property.label): \(property.formattedValue) is outside its range.")
            }
        }

        for case .dynamicText(_, let key) in part.shapes where !keys.contains(key) {
            add(.unboundText, "Text is bound to \(key), which is not a property.")
        }

        if let footprint = PCBFootprintLibrary.footprint(id: part.defaultFootprintID) {
            if footprint.pads.count < part.pins.count {
                add(.footprintTooSmall, "\(footprint.id) has \(footprint.pads.count) pads for \(part.pins.count) pins.")
            }
        } else {
            add(.unknownFootprint, "Footprint \(part.defaultFootprintID) does not exist.")
        }
        return issues
    }
}
