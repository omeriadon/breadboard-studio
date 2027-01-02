import CircuitCore
@testable import CircuitEngine
import Foundation
import Testing

@Suite("Wires follow a dragged part")
struct WireFollowTests {
    /// A laid-out circuit, and the same with one part moved as a drag would move it.
    private func drag(_ label: String, by delta: GridPoint) throws -> (before: CircuitDocument, after: CircuitDocument) {
        let before = try BreadboardAutoLayout.layOut(TemplateLibrary.makeFreeFormLED()).document
        var after = before
        let index = try #require(after.components.firstIndex { $0.label == label })
        after.components[index].position = after.components[index].position + delta
        after.carryWireEnds(from: before, movingComponents: [after.components[index].id])
        return (before, after)
    }

    @Test
    func jumpersMoveWithTheResistor() throws {
        let (before, after) = try drag("R1", by: GridPoint(x: 12, y: 0))
        #expect(after.wires != before.wires)
        #expect(BreadboardAutoLayout.connections(of: after) == BreadboardAutoLayout.connections(of: before))
    }

    @Test
    func movingOffTheBoardKeepsTheWiresOnTheLegs() throws {
        let (before, after) = try drag("R1", by: GridPoint(x: 0, y: 40))
        #expect(BreadboardAutoLayout.connections(of: after) == BreadboardAutoLayout.connections(of: before))
    }

    @Test
    func draggingBackPutsEveryEndWhereItWas() throws {
        let (before, moved) = try drag("R1", by: GridPoint(x: 12, y: 0))
        var back = moved
        let index = try #require(back.components.firstIndex { $0.label == "R1" })
        back.components[index].position = before.components[index].position
        back.carryWireEnds(from: before, movingComponents: [back.components[index].id])
        #expect(back.wires == before.wires)
    }

    @Test
    func replugsToAlternateHoleWhenWantedHoleIsOccupied() throws {
        var before = try BreadboardAutoLayout.layOut(TemplateLibrary.makeFreeFormLED()).document
        let board = try #require(before.breadboards.first)
        let r1Index = try #require(before.components.firstIndex { $0.label == "R1" })
        let r1ID = before.components[r1Index].id
        let following = before.followingWireEnds(movingComponents: [r1ID])
        let tracked = try #require(following.first)
        let trackedWire = try #require(before.wires.first { $0.id == tracked.key.wireID })
        let oldEnd = tracked.key.isStart ? trackedWire.start : trackedWire.end
        let oldPoint = try #require(before.worldPosition(for: oldEnd))

        let delta = GridPoint(x: 12, y: 0)
        let wantedPoint = oldPoint + delta
        let wantedHole = try #require(board.hole(atWorldPoint: wantedPoint))
        let anchorHole = try #require(board.spec.holes.first { $0.kind == .terminalStrip && $0.stripID != wantedHole.stripID && $0.localOffset.x == board.spec.columns })
        before.wires.append(Wire(
            start: .breadboardHole(breadboardID: board.id, holeID: wantedHole.id),
            end: .breadboardHole(breadboardID: board.id, holeID: anchorHole.id)
        ))

        var after = before
        after.components[r1Index].position = after.components[r1Index].position + delta
        after.carryWireEnds(from: before, movingComponents: [r1ID])

        let movedWire = try #require(after.wires.first { $0.id == tracked.key.wireID })
        let movedEnd = tracked.key.isStart ? movedWire.start : movedWire.end
        let movedPoint = try #require(after.worldPosition(for: movedEnd))
        let movedHole = try #require(board.hole(atWorldPoint: movedPoint))
        #expect(movedHole.stripID == wantedHole.stripID)
        #expect(movedPoint != wantedPoint)
    }

    @Test
    func fallsBackToComponentPinWhenDestinationStripIsFull() throws {
        var before = try BreadboardAutoLayout.layOut(TemplateLibrary.makeFreeFormLED()).document
        let board = try #require(before.breadboards.first)
        let r1Index = try #require(before.components.firstIndex { $0.label == "R1" })
        let r1ID = before.components[r1Index].id
        let following = before.followingWireEnds(movingComponents: [r1ID])
        let tracked = try #require(following.first)
        guard case .componentPin(_, let pinID) = tracked.value else {
            Issue.record("Expected componentPin for following wire end")
            return
        }
        let legBefore = try #require(before.worldPosition(for: tracked.value))
        let delta = GridPoint(x: 12, y: 0)
        let legAfter = legBefore + delta
        let destLegHole = try #require(board.hole(atWorldPoint: legAfter))
        let anchorHole = try #require(board.spec.holes.first { $0.kind == .terminalStrip && $0.stripID != destLegHole.stripID && $0.localOffset.x == board.spec.columns })

        for hole in board.spec.holes where hole.stripID == destLegHole.stripID && hole.id != destLegHole.id {
            before.wires.append(Wire(
                start: .breadboardHole(breadboardID: board.id, holeID: hole.id),
                end: .breadboardHole(breadboardID: board.id, holeID: anchorHole.id)
            ))
        }

        var after = before
        after.components[r1Index].position = after.components[r1Index].position + delta
        after.carryWireEnds(from: before, movingComponents: [r1ID])

        let movedWire = try #require(after.wires.first { $0.id == tracked.key.wireID })
        let movedEnd = tracked.key.isStart ? movedWire.start : movedWire.end
        #expect(movedEnd == .componentPin(componentID: r1ID, pinID: pinID))
        #expect(after.worldPosition(for: movedEnd) == legAfter)
    }
}
