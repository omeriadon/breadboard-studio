import CircuitCore
import Foundation

/// A copied piece of a circuit: the selected items and the wires that run between them.
public struct CircuitFragment: Sendable {
    public let components: [ComponentInstance]
    public let breadboards: [BreadboardInstance]
    public let wires: [Wire]
    public let labels: [CanvasLabel]
    public let netLabels: [NetLabel]
    public let wireBuses: [WireBus]

    public init(of selection: CanvasSelection, in document: CircuitDocument) {
        func isInside(_ endpoint: PinEndpoint) -> Bool {
            switch endpoint {
            case .componentPin(let id, _): selection.componentIDs.contains(id)
            case .breadboardHole(let id, _): selection.breadboardIDs.contains(id)
            case .gridJunction: false
            }
        }
        components = document.components.filter { selection.componentIDs.contains($0.id) }
        breadboards = document.breadboards.filter { selection.breadboardIDs.contains($0.id) }
        let wires = document.wires.filter { isInside($0.start) && isInside($0.end) }
        self.wires = wires
        labels = document.labels.filter { selection.labelIDs.contains($0.id) }
        netLabels = document.netLabels.filter { selection.netLabelIDs.contains($0.id) }
        wireBuses = document.wireBuses.filter { Set($0.wireIDs).isSubset(of: wires.map(\.id)) }
    }
}

extension CircuitDocument {
    /// Adds a copy of the fragment with new names, and returns what was added.
    public mutating func insert(_ fragment: CircuitFragment, offset: GridPoint) -> CanvasSelection {
        var compMap: [UUID: UUID] = [:]
        var boardMap: [UUID: UUID] = [:]
        var newCompIDs: Set<UUID> = []
        var newBoardIDs: Set<UUID> = []
        var newWireIDs: Set<UUID> = []

        for bb in fragment.breadboards {
            let newID = UUID()
            boardMap[bb.id] = newID
            let label = nextBreadboardLabel()
            var board = bb
            board.id = newID
            board.label = label
            board.position = bb.position + offset
            breadboards.append(board)
            newBoardIDs.insert(newID)
        }

        for comp in fragment.components {
            let newID = UUID()
            compMap[comp.id] = newID
            let prefix = descriptor(for: comp.typeID)?.shortPrefix ?? "U"
            let label = nextLabel(forPrefix: prefix)
            var copy = comp
            copy.id = newID
            copy.label = label
            copy.position = comp.position + offset
            copy.schematicPosition = comp.schematicPosition.map { $0 + offset }
            components.append(copy)
            newCompIDs.insert(newID)
        }

        func remapped(_ endpoint: PinEndpoint) -> PinEndpoint {
            switch endpoint {
            case .componentPin(let id, let pin): .componentPin(componentID: compMap[id] ?? id, pinID: pin)
            case .breadboardHole(let id, let hole): .breadboardHole(breadboardID: boardMap[id] ?? id, holeID: hole)
            case .gridJunction(let point): .gridJunction(point + offset)
            }
        }

        var wireMap: [UUID: UUID] = [:]
        for wire in fragment.wires {
            let newID = UUID()
            wireMap[wire.id] = newID
            let mappedStart = remapped(wire.start)
            let mappedEnd = remapped(wire.end)
            wires.append(Wire(
                id: newID,
                start: mappedStart,
                end: mappedEnd,
                color: wire.color,
                routingStyle: wire.routingStyle,
                waypoints: wire.waypoints.map { $0 + offset },
                label: wire.label
            ))
            newWireIDs.insert(newID)
        }

        for bus in fragment.wireBuses {
            var copy = bus
            copy.id = UUID()
            copy.wireIDs = bus.wireIDs.compactMap { wireMap[$0] }
            wireBuses.append(copy)
        }
        pruneWireBuses()

        var newLabelIDs: Set<UUID> = []
        for label in fragment.labels {
            var copy = label
            copy.id = UUID()
            copy.position = label.position + offset
            labels.append(copy)
            newLabelIDs.insert(copy.id)
        }

        var newNetLabelIDs: Set<UUID> = []
        for label in fragment.netLabels {
            var copy = label
            copy.id = UUID()
            copy.position = label.position + offset
            netLabels.append(copy)
            newNetLabelIDs.insert(copy.id)
        }

        return CanvasSelection(
            componentIDs: newCompIDs, breadboardIDs: newBoardIDs, wireIDs: newWireIDs, labelIDs: newLabelIDs,
            netLabelIDs: newNetLabelIDs
        )
    }
}
