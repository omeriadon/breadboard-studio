import CircuitCanvas
import CircuitCore
import Foundation
import Testing

@Suite("Copied pieces of a circuit")
struct CircuitFragmentTests {
    private func pair() -> CircuitDocument {
        var document = CircuitDocument()
        for (label, x) in [("R1", 0), ("R2", 10), ("R3", 20)] {
            document.components.append(ComponentInstance(
                typeID: "resistor", label: label, position: GridPoint(x: x, y: 0), rotation: .deg0
            ))
        }
        let ids = document.components.map(\.id)
        document.wires = [
            Wire(start: .componentPin(componentID: ids[0], pinID: "b"), end: .componentPin(componentID: ids[1], pinID: "a")),
            Wire(start: .componentPin(componentID: ids[1], pinID: "b"), end: .componentPin(componentID: ids[2], pinID: "a")),
        ]
        return document
    }

    @Test func copiesPartsAndOnlyTheWiresBetweenThem() {
        var document = pair()
        let original = document
        let chosen = Set(document.components.prefix(2).map(\.id))
        let copied = document.insert(
            CircuitFragment(of: CanvasSelection(componentIDs: chosen), in: document), offset: GridPoint(x: 3, y: 3))

        #expect(copied.componentIDs.count == 2)
        #expect(copied.wireIDs.count == 1)
        #expect(copied.componentIDs.isDisjoint(with: chosen))
        #expect(document.components.count == 5)
        #expect(Set(document.components.map(\.label)).count == 5, "a copy kept a name already in use")
        #expect(Array(document.components.prefix(3)) == original.components)
        #expect(Array(document.wires.prefix(2)) == original.wires)
        let wire = document.wires.last
        for end in [wire?.start, wire?.end] {
            guard case .componentPin(let id, _)? = end else { Issue.record("the copied wire lost an end"); continue }
            #expect(copied.componentIDs.contains(id), "the copied wire is still tied to the original")
        }
    }

    @Test func aLooseWireIsNotCopied() {
        var document = pair()
        let before = document
        let selection = CanvasSelection(wireIDs: [document.wires[0].id])
        let copied = document.insert(CircuitFragment(of: selection, in: document), offset: GridPoint(x: 3, y: 3))
        #expect(copied.isEmpty)
        #expect(document == before)
    }
}
