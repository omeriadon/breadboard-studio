import Foundation

/// The unit lengths are shown in.
public enum LengthUnit: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case millimetres = "mm"
    case inches = "in"
    case mils = "mil"

    public var id: String { rawValue }
    public var symbol: String { rawValue }

    public var displayName: String {
        switch self {
        case .millimetres: "Millimetres"
        case .inches: "Inches"
        case .mils: "Mils"
        }
    }

    public var millimetresPerUnit: Double {
        switch self {
        case .millimetres: 1
        case .inches: 25.4
        case .mils: 0.0254
        }
    }

    /// Decimal places that show a 2.54 mm pitch exactly.
    public var fractionDigits: Int {
        switch self {
        case .millimetres: 2
        case .inches: 3
        case .mils: 0
        }
    }
}

/// What one grid square of a document stands for, and the unit it is shown in.
///
/// Only changes what is displayed: parts and wires stay on the same grid squares.
public struct DocumentUnits: Hashable, Codable, Sendable {
    public static let pitchMillimetres = 2.54
    public static let spacingRange: ClosedRange<Double> = 0.001...100_000
    /// Breadboard hole pitch, shown in millimetres. What a file without units means.
    public static let standard = DocumentUnits()

    public var unit: LengthUnit
    public var millimetresPerSquare: Double

    public init(unit: LengthUnit = .millimetres, millimetresPerSquare: Double = DocumentUnits.pitchMillimetres) {
        self.unit = unit
        self.millimetresPerSquare = Self.sanitised(millimetresPerSquare)
    }

    public static func sanitised(_ spacing: Double) -> Double {
        guard spacing.isFinite, spacing > 0 else { return pitchMillimetres }
        return min(spacingRange.upperBound, max(spacingRange.lowerBound, spacing))
    }

    private enum CodingKeys: String, CodingKey {
        case unit, millimetresPerSquare
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A unit from a newer version still opens.
        unit = (try values.decodeIfPresent(String.self, forKey: .unit)).flatMap(LengthUnit.init(rawValue:)) ?? .millimetres
        millimetresPerSquare = Self.sanitised(
            try values.decodeIfPresent(Double.self, forKey: .millimetresPerSquare) ?? Self.pitchMillimetres
        )
    }

    /// A length of `squares` grid squares, in `unit`.
    public func value(ofSquares squares: Double) -> Double {
        squares * millimetresPerSquare / unit.millimetresPerUnit
    }

    /// The number alone. Uses the unit's usual places, and more only when the length needs them.
    public func number(ofSquares squares: Double) -> String {
        let value = value(ofSquares: squares)
        var digits = unit.fractionDigits
        while digits < 6, abs(value - (value * pow(10, Double(digits))).rounded() / pow(10, Double(digits))) > 1e-7 {
            digits += 1
        }
        return String(format: "%.\(digits)f", value)
    }

    public func format(squares: Double) -> String {
        "\(number(ofSquares: squares)) \(unit.symbol)"
    }

    /// Both coordinates of a grid point, padded so the readout does not shift as the pointer moves.
    public func format(point: GridPoint) -> String {
        func padded(_ squares: Int) -> String {
            let text = String(format: "%.\(unit.fractionDigits)f", value(ofSquares: Double(squares)))
            // Figure spaces are as wide as a digit.
            return String(repeating: "\u{2007}", count: max(0, 6 - text.count)) + text
        }
        return "\(padded(point.x)), \(padded(point.y)) \(unit.symbol)"
    }
}
