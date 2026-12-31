import Foundation

/// How a net label is drawn and how far its name reaches.
public enum NetLabelStyle: String, CaseIterable, Codable, Hashable, Sendable {
    case local
    case globalPower
    case ground
}

/// A named connection point. Everything touching labels with the same name is one net.
public struct NetLabel: Identifiable, Hashable, Codable, Equatable, Sendable {
    /// The name shared by every ground connection.
    public static let groundName = "GND"

    public var id: UUID
    public var name: String
    public var position: GridPoint
    public var isGlobalPower: Bool
    public var style: NetLabelStyle
    /// How the schematic draws a generated name: as a flag even when it is a supply or ground,
    /// and which way the flag points. Neither is saved.
    public var drawsAsFlag = false
    public var drawsAsSymbol = false
    public var pointsLeft = false

    public init(
        id: UUID = UUID(),
        name: String,
        position: GridPoint,
        isGlobalPower: Bool = false,
        style: NetLabelStyle = .local
    ) {
        self.id = id
        self.name = name
        self.position = position
        self.isGlobalPower = isGlobalPower
        self.style = style
    }

    /// The name used for merging: surrounding space is ignored, and case matters.
    public var normalizedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    public var isGround: Bool {
        style == .ground || normalizedName == Self.groundName || normalizedName == "0"
            || (isPowerPort && normalizedName.uppercased() == Self.groundName)
    }

    /// The net this label joins, or `nil` when it has no name and joins nothing.
    public var netName: String? {
        if isGround {
            return Self.groundName
        }
        if normalizedName.isEmpty {
            return nil
        }
        // Power rails are one net however they are capitalised; signal names keep their case.
        return isPowerPort ? normalizedName.uppercased() : normalizedName
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, position, isGlobalPower, style
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        position = try values.decode(GridPoint.self, forKey: .position)
        isGlobalPower = try values.decodeIfPresent(Bool.self, forKey: .isGlobalPower) ?? false
        style = try values.decodeIfPresent(NetLabelStyle.self, forKey: .style) ?? .local
    }
}

extension CircuitDocument {
    public func netLabel(id: UUID) -> NetLabel? {
        netLabels.first { $0.id == id }
    }

    /// Removes net labels by ID.
    public mutating func removeNetLabels(ids: Set<UUID>) {
        netLabels.removeAll { ids.contains($0.id) }
    }
}
