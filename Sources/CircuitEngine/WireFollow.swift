import CircuitCore
import Foundation

/// A wire end that should travel with a part's leg.
public struct FollowingWireEnd: Hashable, Sendable {
    public let wireID: UUID
    public let isStart: Bool

    public init(wireID: UUID, isStart: Bool) {
        self.wireID = wireID
        self.isStart = isStart
    }
}

extension CircuitDocument {
    /// Wire ends plugged into the same breadboard row as a leg of a moving part, and into no row a
    /// part staying put also uses. Ends on a leg itself already follow it, and power rails stay.
    public func followingWireEnds(movingComponents ids: Set<UUID>, movingBoards: Set<UUID> = []) -> [FollowingWireEnd: PinEndpoint] {
        var legs: [String: [(componentID: UUID, pinID: String, point: GridPoint)]] = [:]
        var held: Set<String> = []
        for component in components {
            for pin in descriptor(for: component.typeID)?.pins ?? [] {
                let point = component.worldPosition(for: pin)
                for board in breadboards where !movingBoards.contains(board.id) {
                    guard let hole = board.hole(atWorldPoint: point), hole.kind == .terminalStrip else { continue }
                    let strip = "\(board.id.uuidString) \(hole.stripID)"
                    if ids.contains(component.id) {
                        legs[strip, default: []].append((component.id, pin.id, point))
                    } else {
                        held.insert(strip)
                    }
                }
            }
        }

        var result: [FollowingWireEnd: PinEndpoint] = [:]
        for wire in wires {
            for (isStart, end) in [(true, wire.start), (false, wire.end)] {
                guard case .breadboardHole(let boardID, let holeID) = end,
                      let board = breadboard(id: boardID),
                      let hole = board.spec.holeByID[holeID] else { continue }
                let strip = "\(boardID.uuidString) \(hole.stripID)"
                guard !held.contains(strip) else { continue }
                let point = board.worldPosition(for: hole)
                guard let leg = legs[strip]?.min(by: {
                    $0.point.manhattanDistance(to: point) < $1.point.manhattanDistance(to: point)
                }) else { continue }
                result[FollowingWireEnd(wireID: wire.id, isStart: isStart)] = .componentPin(componentID: leg.componentID, pinID: leg.pinID)
            }
        }
        return result
    }

    /// Re-plugs the wire ends that follow `ids`, after the parts have moved from where they are in
    /// `original`. Each end lands beside its leg's new hole, or on the leg itself when the leg is off
    /// the board or its new row is full.
    public mutating func carryWireEnds(from original: CircuitDocument, movingComponents ids: Set<UUID>, movingBoards: Set<UUID> = []) {
        let following = original.followingWireEnds(movingComponents: ids, movingBoards: movingBoards)
        guard !following.isEmpty else { return }
        let originals = Dictionary(original.wires.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var taken: Set<GridPoint> = []
        for component in components {
            for pin in descriptor(for: component.typeID)?.pins ?? [] {
                taken.insert(component.worldPosition(for: pin))
            }
        }
        for wire in wires {
            for (isStart, end) in [(true, wire.start), (false, wire.end)]
            where following[FollowingWireEnd(wireID: wire.id, isStart: isStart)] == nil {
                if let point = worldPosition(for: end) { taken.insert(point) }
            }
        }

        for index in wires.indices {
            let wireID = wires[index].id
            guard let old = originals[wireID] else { continue }
            for isStart in [true, false] {
                guard case .componentPin(let componentID, let pinID)? = following[FollowingWireEnd(wireID: wireID, isStart: isStart)],
                      let before = original.worldPosition(for: .componentPin(componentID: componentID, pinID: pinID)),
                      let after = worldPosition(for: .componentPin(componentID: componentID, pinID: pinID)),
                      let oldPoint = original.worldPosition(for: isStart ? old.start : old.end) else { continue }
                let moved = replugged(from: isStart ? old.start : old.end, at: oldPoint + (after - before), beside: after, taken: taken)
                    ?? .componentPin(componentID: componentID, pinID: pinID)
                if let point = worldPosition(for: moved) { taken.insert(point) }
                if isStart {
                    wires[index].start = moved
                } else {
                    wires[index].end = moved
                }
            }
        }
    }

    private func replugged(from old: PinEndpoint, at wanted: GridPoint, beside leg: GridPoint, taken: Set<GridPoint>) -> PinEndpoint? {
        for board in breadboards {
            guard let legHole = board.hole(atWorldPoint: leg), legHole.kind == .terminalStrip else { continue }
            if let hole = board.hole(atWorldPoint: wanted), hole.stripID == legHole.stripID {
                // The move may bring the end back exactly where it was.
                if !taken.contains(wanted) { return .breadboardHole(breadboardID: board.id, holeID: hole.id) }
            }
            let free = board.spec.holes
                .filter { $0.stripID == legHole.stripID && !taken.contains(board.worldPosition(for: $0)) }
                .min { board.worldPosition(for: $0).manhattanDistance(to: wanted) < board.worldPosition(for: $1).manhattanDistance(to: wanted) }
            return free.map { .breadboardHole(breadboardID: board.id, holeID: $0.id) }
        }
        return nil
    }
}
