import CircuitCore
import Foundation

// MARK: - Grab (KiCad M / G)

public enum GrabMode: String, Sendable {
    /// `M`: parts move on their own and wires stay where they were.
    case detach
    /// `G`: connected wire ends stretch along with the parts.
    case rubberBand
}

extension CircuitDocument {
    /// The same circuit with wire ends re-tied so that moving `componentIDs` behaves as `mode` asks.
    /// Nothing moves here. Wires between two moving parts, and selected wires, travel with them.
    public func preparedForGrab(
        _ mode: GrabMode,
        componentIDs: Set<UUID>,
        selectedWireIDs: Set<UUID> = []
    ) -> CircuitDocument {
        var pinAt: [GridPoint: PinEndpoint] = [:]
        for component in components where componentIDs.contains(component.id) {
            for pin in descriptor(for: component.typeID)?.pins ?? [] {
                pinAt[component.worldPosition(for: pin)] = .componentPin(componentID: component.id, pinID: pin.id)
            }
        }
        func isMovingPin(_ endpoint: PinEndpoint) -> Bool {
            if case .componentPin(let id, _) = endpoint { return componentIDs.contains(id) }
            return false
        }
        /// The fixed spot under a pin: the breadboard hole it sits in, otherwise a bare junction.
        func anchor(_ endpoint: PinEndpoint) -> PinEndpoint {
            guard let point = worldPosition(for: endpoint) else { return endpoint }
            for board in breadboards {
                if let hole = board.hole(atWorldPoint: point) {
                    return .breadboardHole(breadboardID: board.id, holeID: hole.id)
                }
            }
            return .gridJunction(point)
        }

        var result = self
        for index in result.wires.indices {
            let wire = result.wires[index]
            switch mode {
            case .detach:
                if selectedWireIDs.contains(wire.id) || (isMovingPin(wire.start) && isMovingPin(wire.end)) { continue }
                if isMovingPin(wire.start) { result.wires[index].start = anchor(wire.start) }
                if isMovingPin(wire.end) { result.wires[index].end = anchor(wire.end) }
            case .rubberBand:
                if !isMovingPin(wire.start), let point = worldPosition(for: wire.start), let pin = pinAt[point] {
                    result.wires[index].start = pin
                }
                if !isMovingPin(wire.end), let point = worldPosition(for: wire.end), let pin = pinAt[point] {
                    result.wires[index].end = pin
                }
            }
        }
        return result
    }
}

// MARK: - Repeat Placement (⇧D)

extension CircuitDocument {
    /// Another copy of `template` with the next free designator, stepped down and to the right until
    /// it clears every existing part. `accepts` can further restrict where it may land.
    public func repeatPlacement(
        of template: ComponentInstance,
        accepts: (ComponentInstance) -> Bool = { _ in true }
    ) -> ComponentInstance? {
        guard let descriptor = descriptor(for: template.typeID) else { return nil }
        let occupied = components.compactMap { component -> GridRect? in
            self.descriptor(for: component.typeID).map { Self.footprint(of: component, $0) }
        }
        var copy = template
        copy.id = UUID()
        copy.label = nextLabel(forPrefix: descriptor.shortPrefix)
        for step in 1...60 {
            copy.position = template.position + GridPoint(x: 2 * step, y: 2 * step)
            let footprint = Self.footprint(of: copy, descriptor)
            let collides = occupied.contains {
                footprint.minX <= $0.maxX && $0.minX <= footprint.maxX
                    && footprint.minY <= $0.maxY && $0.minY <= footprint.maxY
            }
            if !collides && accepts(copy) { return copy }
        }
        return nil
    }

    private struct GridRect {
        var minX, minY, maxX, maxY: Int
    }

    private static func footprint(of component: ComponentInstance, _ descriptor: ComponentDescriptor) -> GridRect {
        let pins = descriptor.pins.map { component.worldPosition(for: $0) }
        let size = descriptor.bodySize
        let corners = [
            GridPoint.zero, GridPoint(x: size.width, y: 0),
            GridPoint(x: 0, y: size.height), GridPoint(x: size.width, y: size.height),
        ].map { component.position + $0.rotated(by: component.rotation) }
        // Pins decide the footprint where they exist; bodies overhang them only decoratively.
        let points = pins.count > 1 ? pins : corners
        return GridRect(
            minX: points.map(\.x).min() ?? component.position.x,
            minY: points.map(\.y).min() ?? component.position.y,
            maxX: points.map(\.x).max() ?? component.position.x,
            maxY: points.map(\.y).max() ?? component.position.y
        )
    }
}
