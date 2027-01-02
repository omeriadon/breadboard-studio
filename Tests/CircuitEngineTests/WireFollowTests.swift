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
}
