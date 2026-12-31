import Foundation

/// A part kept with its adjusted settings, to place again in any document.
public struct SavedPart: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// Type, settings, turn and mirroring. Its ID, label and position are not used.
    public var template: ComponentInstance
    /// Definitions of custom ICs and designed parts the template needs, so it works elsewhere.
    public var subcircuits: [SubcircuitDefinition]
    public var customParts: [CustomPartDefinition]

    public init(name: String, component: ComponentInstance, in document: CircuitDocument) {
        id = UUID()
        self.name = name

        var template = component
        template.label = ""
        template.position = GridPoint(x: 0, y: 0)
        template.labelOffset = nil
        template.schematicPosition = nil
        template.schematicRotation = nil
        template.schematicFlippedHorizontal = nil
        template.schematicFlippedVertical = nil
        template.schematicLabelOffset = nil
        // A part saved while blown comes back whole.
        template.properties["blown"] = nil
        self.template = template

        // A custom IC can contain other custom parts, so follow the types all the way down.
        var pending = [component.typeID]
        var seen = Set<String>()
        var subcircuits: [SubcircuitDefinition] = []
        var customParts: [CustomPartDefinition] = []
        while let typeID = pending.popLast() {
            guard seen.insert(typeID).inserted else { continue }
            if let definition = document.subcircuit(typeID: typeID) {
                subcircuits.append(definition)
                pending += definition.components.map(\.typeID)
            } else if let part = document.customParts.first(where: { $0.typeID == typeID }) {
                customParts.append(part)
            }
        }
        self.subcircuits = subcircuits
        self.customParts = customParts
    }

    public var typeID: String { template.typeID }

    /// What the part is, for a list row, e.g. "Resistor · 10 kΩ".
    public func summary(in document: CircuitDocument) -> String {
        guard let descriptor = installingDefinitions(in: document).descriptor(for: typeID) else {
            return "Unknown part"
        }
        let value = descriptor.valueText(for: template)
        return value.isEmpty ? descriptor.displayName : "\(descriptor.displayName) · \(value)"
    }

    /// `document` with any definitions this part needs and it lacks.
    public func installingDefinitions(in document: CircuitDocument) -> CircuitDocument {
        var updated = document
        updated.subcircuits += subcircuits.filter { needed in
            !document.subcircuits.contains { $0.typeID == needed.typeID }
        }
        updated.customParts += customParts.filter { needed in
            !document.customParts.contains { $0.typeID == needed.typeID }
        }
        return updated
    }

    /// A new component with these settings.
    public func instance(label: String, position: GridPoint, rotation: Rotation? = nil) -> ComponentInstance {
        var component = template
        component.id = UUID()
        component.label = label
        component.position = position
        component.rotation = rotation ?? template.rotation
        return component
    }

    // MARK: - Dragging

    private static let payloadPrefix = "savedpart:"

    /// The string a drag onto the canvas carries.
    public var dragPayload: String {
        Self.payloadPrefix + ((try? JSONEncoder().encode(self))?.base64EncodedString() ?? "")
    }

    public init?(dragPayload: String) {
        guard dragPayload.hasPrefix(Self.payloadPrefix),
              let data = Data(base64Encoded: String(dragPayload.dropFirst(Self.payloadPrefix.count))),
              let part = try? JSONDecoder().decode(SavedPart.self, from: data) else { return nil }
        self = part
    }
}
