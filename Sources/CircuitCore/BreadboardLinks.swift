import Foundation

/// A connection a breadboard strip makes by itself, which a schematic has to draw as a line.
public struct BreadboardLink: Equatable, Sendable {
    public let from: PinEndpoint
    public let to: PinEndpoint

    public init(from: PinEndpoint, to: PinEndpoint) {
        self.from = from
        self.to = to
    }
}

extension CircuitDocument {
    /// Chains together the pins and wire ends that share a breadboard strip.
    public func breadboardLinks(catalog: ComponentCatalog = .shared) -> [BreadboardLink] {
        guard !breadboards.isEmpty else { return [] }
        var terminals: [(endpoint: PinEndpoint, point: GridPoint)] = []
        for component in components {
            for pin in descriptor(for: component.typeID, catalog: catalog)?.pins ?? [] {
                terminals.append((.componentPin(componentID: component.id, pinID: pin.id),
                                  component.worldPosition(for: pin)))
            }
        }
        for end in wires.flatMap({ [$0.start, $0.end] }) {
            // Wire ends on a pin are that pin's terminal already.
            if case .componentPin = end { continue }
            if let point = worldPosition(for: end, catalog: catalog) { terminals.append((end, point)) }
        }

        return breadboards.flatMap { board -> [BreadboardLink] in
            var strips: [String: [(endpoint: PinEndpoint, point: GridPoint)]] = [:]
            for terminal in terminals {
                if let hole = board.hole(atWorldPoint: terminal.point) {
                    strips[hole.stripID, default: []].append(terminal)
                }
            }
            return strips.sorted { $0.key < $1.key }.flatMap { _, shared -> [BreadboardLink] in
                let ordered = shared.sorted { ($0.point.x, $0.point.y) < ($1.point.x, $1.point.y) }
                // Ends sharing a hole are joined already.
                return zip(ordered, ordered.dropFirst()).compactMap { first, second in
                    first.point == second.point ? nil : BreadboardLink(from: first.endpoint, to: second.endpoint)
                }
            }
        }
    }
}
