import Foundation

/// Maps an external pin of a custom reusable IC to an internal component pin inside the subcircuit.
public struct SubcircuitPinMapping: Hashable, Codable, Sendable, Identifiable {
    public var id: String { externalPinID }
    public var externalPinID: String
    public var externalLabel: String
    public var internalComponentID: UUID
    public var internalPinID: String
    public var side: SubcircuitPinSide

    public init(
        externalPinID: String,
        externalLabel: String,
        internalComponentID: UUID,
        internalPinID: String,
        side: SubcircuitPinSide = .left
    ) {
        self.externalPinID = externalPinID
        self.externalLabel = externalLabel
        self.internalComponentID = internalComponentID
        self.internalPinID = internalPinID
        self.side = side
    }
}

public enum SubcircuitPinSide: String, CaseIterable, Codable, Hashable, Sendable {
    case left
    case right
    case top
    case bottom
}

/// A reusable subcircuit / custom IC chip definition stored inside a document or library.
public struct SubcircuitDefinition: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var typeID: String
    public var name: String
    public var summary: String
    public var components: [ComponentInstance]
    public var wires: [Wire]
    public var breadboards: [BreadboardInstance]
    public var pinMappings: [SubcircuitPinMapping]

    public init(
        id: UUID = UUID(),
        typeID: String? = nil,
        name: String,
        summary: String = "Custom reusable IC subcircuit",
        components: [ComponentInstance],
        wires: [Wire],
        breadboards: [BreadboardInstance] = [],
        pinMappings: [SubcircuitPinMapping]
    ) {
        self.id = id
        self.typeID = typeID ?? "custom_ic_\(id.uuidString.prefix(8).lowercased())"
        self.name = name
        self.summary = summary
        self.components = components
        self.wires = wires
        self.breadboards = breadboards
        self.pinMappings = pinMappings
    }

    /// Generates a `ComponentDescriptor` so this custom IC behaves identically to any built-in component.
    public func makeDescriptor() -> ComponentDescriptor {
        let leftPins = pinMappings.filter { $0.side == .left || $0.side == .top }
        let rightPins = pinMappings.filter { $0.side == .right || $0.side == .bottom }
        let rows = max(max(leftPins.count, rightPins.count), 2)
        let width = 4
        let height = rows + 1

        var pinDefs: [PinDefinition] = []
        for (idx, mapping) in leftPins.enumerated() {
            pinDefs.append(PinDefinition(
                id: mapping.externalPinID,
                label: mapping.externalLabel,
                offset: GridPoint(x: 0, y: idx + 1),
                role: .passive
            ))
        }
        for (idx, mapping) in rightPins.enumerated() {
            pinDefs.append(PinDefinition(
                id: mapping.externalPinID,
                label: mapping.externalLabel,
                offset: GridPoint(x: width, y: idx + 1),
                role: .passive
            ))
        }

        return ComponentDescriptor(
            typeID: typeID,
            displayName: name,
            shortPrefix: "IC",
            category: .customICs,
            summary: summary,
            bodySize: GridSize(width: width, height: height),
            pins: pinDefs,
            properties: [],
            symbolKind: .customIC,
            simulationModelID: "subcircuit",
            isInteractive: false
        )
    }
}
