import CircuitCore
import Foundation

/// Boards laid out by earlier versions, which filled the first free grid position part by part.
/// One that still matches that layout exactly has never been moved by hand, so it can be laid out again.
extension PCBSyncEngine {
    /// Whether every footprint is still where an earlier version put it, with no copper drawn.
    public static func isUntouchedLegacyBoard(_ document: CircuitDocument) -> Bool {
        guard document.pcbBoards.count == 1, document.pcbFootprints.count > 1,
              document.pcbTraces.isEmpty, document.pcbVias.isEmpty,
              document.pcbFootprints.allSatisfy({ $0.rotationDegrees == 0 && $0.side == .frontCopper }) else {
            return false
        }
        return matchesLegacyLayout(document.pcbFootprints, board: document.pcbBoards[0])
    }

    /// Lays an untouched old board out again. Returns false, changing nothing, for any other board.
    @discardableResult
    public static func rearrangeUntouchedLegacyBoard(document: inout CircuitDocument) -> Bool {
        guard isUntouchedLegacyBoard(document) else { return false }
        return arrangeParts(document: &document)
    }

    /// As above, but only the first time for each board, so undoing it is respected from then on.
    public static func rearrangeLegacyBoardOnce(document: inout CircuitDocument, defaults: UserDefaults) -> Bool {
        let key = "studio.pcb.relaidBoards"
        let done = defaults.stringArray(forKey: key) ?? []
        guard let board = document.pcbBoards.first, !done.contains(board.id.uuidString),
              rearrangeUntouchedLegacyBoard(document: &document) else {
            return false
        }
        defaults.set(Array((done + [board.id.uuidString]).suffix(200)), forKey: key)
        return true
    }

    /// Replays the old placement: at each step one of the remaining parts must be the one that
    /// lands exactly where it is. The order is not saved, so the usual one, largest first, is tried first.
    private static func matchesLegacyLayout(_ footprints: [PCBFootprintPlacement], board: PCBBoardInstance) -> Bool {
        let areas = footprints.map { footprint in
            let box = legacyBounds(footprint)
            return ((box.maxX - box.minX) * (box.maxY - box.minY)).rounded()
        }
        var waiting = footprints.indices.sorted { (areas[$0], $1) > (areas[$1], $0) }
        var placed: [PCBFootprintPlacement] = []
        while !waiting.isEmpty {
            let next = waiting.firstIndex { index in
                var candidate = footprints[index]
                candidate.positionMM = PCBPointMM(x: 0, y: 0)
                legacyPlace(&candidate, board: board, others: placed)
                return candidate.positionMM.distance(to: footprints[index].positionMM) < 0.001
            }
            guard let next else { return false }
            placed.append(footprints[waiting.remove(at: next)])
        }
        return true
    }

    private static func legacyBounds(
        _ footprint: PCBFootprintPlacement
    ) -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let points = footprint.courtyard()
        return (
            points.map(\.x).min() ?? 0, points.map(\.y).min() ?? 0,
            points.map(\.x).max() ?? 0, points.map(\.y).max() ?? 0
        )
    }

    /// The placement rule of earlier versions, unchanged.
    private static func legacyPlace(
        _ placement: inout PCBFootprintPlacement,
        board: PCBBoardInstance,
        others: [PCBFootprintPlacement]
    ) {
        let taken = others.map(legacyBounds)
        let base = legacyBounds(placement)
        let pitch = PCBGeometry.millimetresPerGridUnit
        let holes = board.mountingHolePositions.map { PCBPointMM($0) }
        let origin = PCBPointMM(board.position)
        let end = PCBPointMM(board.position + GridPoint(x: board.size.width, y: board.size.height))
        for y in board.position.y...(board.position.y + max(board.size.height, 0)) {
            for x in board.position.x...(board.position.x + max(board.size.width, 0)) {
                let dx = Double(x) * pitch
                let dy = Double(y) * pitch
                guard base.minX + dx >= origin.x, base.minY + dy >= origin.y,
                      base.maxX + dx <= end.x, base.maxY + dy <= end.y,
                      !taken.contains(where: {
                          base.minX + dx < $0.maxX && base.maxX + dx > $0.minX
                              && base.minY + dy < $0.maxY && base.maxY + dy > $0.minY
                      }) else {
                    continue
                }
                let clearsHoles = holes.allSatisfy { hole in
                    hypot(
                        max(base.minX + dx - hole.x, 0, hole.x - base.maxX - dx),
                        max(base.minY + dy - hole.y, 0, hole.y - base.maxY - dy)
                    ) > PCBGeometry.mountingHoleDrillMM / 2
                }
                if clearsHoles {
                    placement.positionMM = PCBPointMM(x: dx, y: dy)
                    return
                }
            }
        }
        let rightmost = (taken.map(\.maxX) + [PCBPointMM(board.position + GridPoint(x: board.size.width, y: 0)).x]).max() ?? 0
        let x = ((rightmost - base.minX) / pitch).rounded(.up) + 1
        placement.positionMM = PCBPointMM(x: x * pitch, y: 0)
    }
}
