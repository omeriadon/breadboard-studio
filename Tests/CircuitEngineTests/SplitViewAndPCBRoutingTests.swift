import CircuitCore
import CircuitEngine
import Foundation
import Testing

private func circuit() -> CircuitDocument {
    let pins = ComponentCatalog.shared.descriptor(for: "resistor")!.pins
    let a = ComponentInstance(typeID: "resistor", label: "R1", position: .zero)
    let b = ComponentInstance(typeID: "resistor", label: "R2", position: GridPoint(x: 10, y: 0))
    return CircuitDocument(components: [a, b], wires: [Wire(
        start: .componentPin(componentID: a.id, pinID: pins[1].id),
        end: .componentPin(componentID: b.id, pinID: pins[0].id)
    )])
}

@Suite("PCB editing and ratsnest")
struct SplitViewAndPCBRoutingTests {
    @Test func preparingPlacesEveryPartOnANewBoardOnce() {
        var document = circuit()
        #expect(PCBSyncEngine.prepareBoard(document: &document))
        #expect(document.pcbBoards.count == 1)
        #expect(document.pcbFootprints.count == 2)
        #expect(!PCBSyncEngine.prepareBoard(document: &document))
    }

    @Test(arguments: [false, true])
    func routingTheAirwireClearsIt(throughVia: Bool) throws {
        var document = circuit()
        PCBSyncEngine.prepareBoard(document: &document)
        PCBEditing.moveFootprint(
            componentID: document.components[1].id, to: PCBPointMM(x: 25.4, y: 12.7), in: &document
        )
        let airwire = try #require(PCBSyncEngine.computeRatsnest(document: document).first)

        var draft = PCBRouteDraft(start: airwire.from.positionMM, layer: .frontCopper, netName: airwire.netName)
        if throughVia {
            draft.extend(to: PCBPointMM(x: 15.24, y: 15.24))
            draft.switchLayer(to: .backCopper)
        }
        draft.extend(to: airwire.to.positionMM)
        draft.commit(to: &document)

        #expect(PCBSyncEngine.computeRatsnest(document: document).isEmpty)
        #expect(document.pcbVias.count == (throughVia ? 1 : 0))
    }

    @Test func movingAFootprintOffItsTraceBringsTheAirwireBack() throws {
        var document = circuit()
        PCBSyncEngine.prepareBoard(document: &document)
        let airwire = try #require(PCBSyncEngine.computeRatsnest(document: document).first)
        var draft = PCBRouteDraft(start: airwire.from.positionMM, layer: .frontCopper, netName: airwire.netName)
        draft.extend(to: airwire.to.positionMM)
        draft.commit(to: &document)

        let id = document.components[1].id
        let old = try #require(document.pcbFootprints.first { $0.componentID == id }).positionMM
        PCBEditing.moveFootprint(componentID: id, to: PCBPointMM(x: old.x, y: old.y + 12.7), in: &document)
        #expect(PCBSyncEngine.computeRatsnest(document: document).count == 1)
    }
}
