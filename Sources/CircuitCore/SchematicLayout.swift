import Foundation

// The schematic view has its own part positions. Connectivity always comes from the stored
// (breadboard) layout, so the schematic edits a projected copy, which is then merged back.

extension ComponentInstance {
    /// Whether the schematic draws this part somewhere other than the breadboard does.
    public var isPlacedSeparatelyInSchematic: Bool {
        (schematicPosition ?? position) != position || (schematicRotation ?? rotation) != rotation
    }
}

extension CircuitDocument {
    public var hasSchematicLayout: Bool {
        components.contains { $0.schematicPosition != nil || $0.schematicRotation != nil }
    }

    /// The document as `mode` draws it. Only the schematic differs from the stored layout.
    public func projected(for mode: CanvasViewMode, catalog: ComponentCatalog = .shared) -> CircuitDocument {
        guard mode == .schematic, hasSchematicLayout else { return self }
        var view = self
        for index in view.components.indices {
            let component = view.components[index]
            view.components[index].position = component.schematicPosition ?? component.position
            view.components[index].rotation = component.schematicRotation ?? component.rotation
        }

        // Wire ends and net labels that touch a moved part's pin by position travel with it.
        var movedPins: [GridPoint: (componentID: UUID, pinID: String, to: GridPoint)] = [:]
        var separate: Set<UUID> = []
        for (stored, shown) in zip(components, view.components) where stored.isPlacedSeparatelyInSchematic {
            separate.insert(stored.id)
            for pin in descriptor(for: stored.typeID, catalog: catalog)?.pins ?? [] {
                movedPins[stored.worldPosition(for: pin)] = (stored.id, pin.id, shown.worldPosition(for: pin))
            }
        }
        func follow(_ endpoint: PinEndpoint) -> PinEndpoint {
            guard case .gridJunction(let point) = endpoint, let pin = movedPins[point] else { return endpoint }
            return .componentPin(componentID: pin.componentID, pinID: pin.pinID)
        }
        for index in view.wires.indices {
            view.wires[index].start = follow(view.wires[index].start)
            view.wires[index].end = follow(view.wires[index].end)
            let wire = view.wires[index]
            view.wires[index].waypoints = wire.schematicWaypoints
                ?? (wire.touches(separate) ? [] : wire.waypoints)
        }
        for index in view.netLabels.indices {
            if let pin = movedPins[view.netLabels[index].position] {
                view.netLabels[index].position = pin.to
            }
        }
        return view
    }

    /// The stored document after `edited`, a changed copy of `projected(for: mode)`.
    ///
    /// A schematic edit moves parts in the schematic only. A breadboard edit leaves an arranged
    /// schematic where it was.
    public func mergingViewEdit(
        _ edited: CircuitDocument,
        from mode: CanvasViewMode,
        catalog: ComponentCatalog = .shared
    ) -> CircuitDocument {
        switch mode {
        case .breadboard: return freezingSchematic(in: edited)
        case .schematic: return mergingSchematicEdit(edited, catalog: catalog)
        case .pcb: return edited
        }
    }

    private func freezingSchematic(in edited: CircuitDocument) -> CircuitDocument {
        guard hasSchematicLayout else { return edited }
        var result = edited
        let stored = Dictionary(components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var frozen: Set<UUID> = []
        for index in result.components.indices {
            let component = result.components[index]
            guard let old = stored[component.id],
                  component.position != old.position || component.rotation != old.rotation else { continue }
            result.components[index].schematicPosition = old.schematicPosition ?? old.position
            result.components[index].schematicRotation = old.schematicRotation ?? old.rotation
            if !old.isPlacedSeparatelyInSchematic { frozen.insert(component.id) }
        }
        let storedWires = Dictionary(wires.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in result.wires.indices where result.wires[index].touches(frozen) {
            if let old = storedWires[result.wires[index].id], old.schematicWaypoints == nil {
                result.wires[index].schematicWaypoints = old.waypoints
            }
        }
        return result
    }

    private func mergingSchematicEdit(_ edited: CircuitDocument, catalog: ComponentCatalog) -> CircuitDocument {
        let view = projected(for: .schematic, catalog: catalog)
        var result = edited

        let stored = Dictionary(components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shown = Dictionary(view.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in result.components.indices {
            var component = result.components[index]
            guard let old = stored[component.id], let before = shown[component.id] else {
                component.schematicPosition = nil
                component.schematicRotation = nil
                result.components[index] = component
                continue
            }
            if component.position != before.position {
                component.schematicPosition = component.position == old.position ? nil : component.position
            }
            if component.rotation != before.rotation {
                component.schematicRotation = component.rotation == old.rotation ? nil : component.rotation
            }
            component.position = old.position
            component.rotation = old.rotation
            result.components[index] = component
        }

        // A moved breadboard carries the parts plugged into it, wherever the schematic draws them.
        for board in result.breadboards {
            guard let old = breadboard(id: board.id), old.position != board.position else { continue }
            let delta = GridPoint(x: board.position.x - old.position.x, y: board.position.y - old.position.y)
            for index in result.components.indices {
                guard let part = stored[result.components[index].id],
                      let pins = descriptor(for: part.typeID, catalog: catalog)?.pins,
                      pins.contains(where: { old.hole(atWorldPoint: part.worldPosition(for: $0)) != nil }) else { continue }
                if result.components[index].schematicPosition == nil {
                    result.components[index].schematicPosition = shown[part.id]?.position
                }
                result.components[index].position = part.position + delta
            }
        }

        let separate = Set(result.components.filter(\.isPlacedSeparatelyInSchematic).map(\.id))
        let storedWires = Dictionary(wires.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shownWires = Dictionary(view.wires.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in result.wires.indices {
            var wire = result.wires[index]
            guard let old = storedWires[wire.id], let before = shownWires[wire.id] else {
                if wire.touches(separate) {
                    wire.schematicWaypoints = wire.waypoints
                    wire.waypoints = []
                }
                result.wires[index] = wire
                continue
            }
            if wire == before {
                result.wires[index] = old
                continue
            }
            if wire.start == before.start { wire.start = old.start }
            if wire.end == before.end { wire.end = old.end }
            if wire.touches(separate) || old.schematicWaypoints != nil {
                wire.schematicWaypoints = wire.waypoints == before.waypoints ? old.schematicWaypoints : wire.waypoints
                wire.waypoints = old.waypoints
            }
            result.wires[index] = wire
        }

        let storedLabels = Dictionary(netLabels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shownLabels = Dictionary(view.netLabels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in result.netLabels.indices {
            let label = result.netLabels[index]
            if let old = storedLabels[label.id], label.position == shownLabels[label.id]?.position {
                result.netLabels[index].position = old.position
            }
        }
        return result
    }
}

extension Wire {
    /// Whether either end is a pin of one of these parts.
    public func touches(_ componentIDs: Set<UUID>) -> Bool {
        [start, end].contains {
            if case .componentPin(let id, _) = $0 { return componentIDs.contains(id) }
            return false
        }
    }
}
