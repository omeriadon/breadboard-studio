import Foundation
import Testing
@testable import CircuitCore

private let resistorID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
private let ledID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
private let otherID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

private func part(_ id: UUID, _ label: String, at x: Int) -> ComponentInstance {
    ComponentInstance(id: id, typeID: "resistor", label: label, position: GridPoint(x: x, y: 0))
}

private func pin(_ id: UUID, _ index: Int) -> PinEndpoint {
    let pins = ComponentCatalog.shared.descriptor(for: "resistor")!.pins
    return .componentPin(componentID: id, pinID: pins[index].id)
}

private func circuit() -> CircuitDocument {
    CircuitDocument(
        components: [part(resistorID, "R1", at: 0), part(ledID, "R2", at: 10), part(otherID, "R3", at: 20)],
        wires: [Wire(start: pin(resistorID, 1), end: pin(ledID, 0), waypoints: [GridPoint(x: 6, y: 3)])]
    )
}

@Suite("Cross-probing")
struct CrossProbeTests {
    private let nets: [CrossProbeNet]
    private let document: CircuitDocument

    init() {
        var document = circuit()
        let pinIDs = ComponentCatalog.shared.descriptor(for: "resistor")!.pins.map(\.id)
        document.pcbFootprints = [(resistorID, pinIDs[1]), (ledID, pinIDs[0]), (otherID, pinIDs[0])].map { id, pinID in
            PCBFootprintPlacement(
                componentID: id,
                footprintID: "AXIAL-0.4",
                positionMM: PCBPointMM(x: 0, y: 0),
                pads: [PCBFootprintPad(
                    number: "1", pinID: pinID, offsetMM: PCBPointMM(x: 0, y: 0), widthMM: 1.8, heightMM: 1.8,
                    netName: id == otherID ? "OTHER" : "MID"
                )]
            )
        }
        document.pcbTraces = [
            PCBTrace(layer: .frontCopper, points: [.zero, GridPoint(x: 2, y: 0)], netName: "MID"),
            PCBTrace(layer: .backCopper, points: [GridPoint(x: 0, y: 4), GridPoint(x: 2, y: 4)], netName: "OTHER")
        ]
        document.pcbVias = [PCBVia(position: GridPoint(x: 2, y: 0)), PCBVia(position: GridPoint(x: 9, y: 9))]
        self.document = document
        nets = [CrossProbeNet(
            id: 1,
            pins: [CrossProbePin(componentID: resistorID, pinID: pinIDs[1]), CrossProbePin(componentID: ledID, pinID: pinIDs[0])],
            wireIDs: [document.wires[0].id]
        )]
    }

    @Test func pickingAPartLightsItsConnectionsAndDimsOtherParts() throws {
        let lit = try #require(CrossProbeHighlight.compute(
            CrossProbeQuery(componentIDs: [resistorID]), document: document, nets: nets
        ))
        #expect(lit.componentIDs == [resistorID])
        #expect(lit.dimmedComponentIDs(in: document) == [ledID, otherID])
        #expect(lit.wireIDs == [document.wires[0].id])
        #expect(lit.pcbNetNames == ["MID"])
        #expect(lit.traceIDs == [document.pcbTraces[0].id])
        #expect(lit.viaIDs == [document.pcbVias[0].id])
    }

    @Test(arguments: [0, 1, 2])
    func pickingAWireNetOrTraceLightsEveryPartOnIt(kind: Int) throws {
        let queries = [
            CrossProbeQuery(wireIDs: [document.wires[0].id]),
            CrossProbeQuery(netIDs: [1]),
            CrossProbeQuery(traceIDs: [document.pcbTraces[0].id])
        ]
        let lit = try #require(CrossProbeHighlight.compute(queries[kind], document: document, nets: nets))
        #expect(lit.componentIDs == [resistorID, ledID])
        #expect(lit.dimmedComponentIDs(in: document) == [otherID])
        #expect(lit.dimmedWireIDs(in: document).isEmpty)
    }

    @Test func nothingPickedDimsNothing() {
        #expect(CrossProbeHighlight.compute(CrossProbeQuery(), document: document, nets: nets) == nil)
        #expect(CrossProbeHighlight.compute(CrossProbeQuery(componentIDs: [UUID()]), document: document, nets: nets) == nil)
    }
}

@Suite("PCB route drafting")
struct PCBRouteDraftTests {
    @Test func offGridEndsKeepTheirExactPositions() {
        var draft = PCBRouteDraft(start: PCBPointMM(x: 0, y: 0), layer: .frontCopper, netName: "A")
        draft.extend(to: PCBPointMM(x: 12.7, y: 5))
        var document = CircuitDocument()
        draft.commit(to: &document)
        #expect(document.pcbTraces.count == 1)
        #expect(document.pcbTraces[0].pointsMM.last == PCBPointMM(x: 12.7, y: 5))
        #expect(document.pcbVias.isEmpty)
    }

    @Test func switchingLayerDropsAViaAndSwitchingBackTakesItAway() {
        var draft = PCBRouteDraft(start: PCBPointMM(x: 0, y: 0), layer: .frontCopper, netName: "A")
        draft.extend(to: PCBPointMM(x: 5.08, y: 0))
        draft.switchLayer(to: .backCopper)
        #expect(draft.vias == [PCBPointMM(x: 5.08, y: 0)])
        draft.switchLayer(to: .frontCopper)
        #expect(draft.vias.isEmpty)
        draft.switchLayer(to: .backCopper)
        draft.extend(to: PCBPointMM(x: 10.16, y: 0))
        var document = CircuitDocument()
        draft.commit(to: &document)
        #expect(document.pcbTraces.map(\.layer) == [.frontCopper, .backCopper])
        #expect(document.pcbVias.count == 1)
    }
}
