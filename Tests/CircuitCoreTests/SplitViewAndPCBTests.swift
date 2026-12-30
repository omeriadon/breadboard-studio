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

@Suite("Schematic layout")
struct SchematicLayoutTests {
    @Test func positionsRoundTrip() throws {
        var document = circuit()
        document.components[0].schematicPosition = GridPoint(x: 4, y: 9)
        document.components[0].schematicRotation = .deg90
        document.wires[0].schematicWaypoints = [GridPoint(x: 1, y: 1)]
        #expect(try CircuitDocument.decodeJSON(document.encodeJSON()) == document)
    }

    @Test func legacyFilesDecodeWithoutSchematicKeys() throws {
        let data = try circuit().encodeJSON()
        #expect(!String(decoding: data, as: UTF8.self).contains("schematic"))
        let decoded = try CircuitDocument.decodeJSON(data)
        #expect(decoded.components.allSatisfy { $0.schematicPosition == nil && $0.schematicRotation == nil })
        #expect(!decoded.hasSchematicLayout)
        #expect(decoded.projected(for: .schematic) == decoded)
    }

    @Test func movingInSchematicLeavesTheBreadboardAlone() {
        let document = circuit()
        var view = document.projected(for: .schematic)
        view.components[0].position = GridPoint(x: 0, y: 12)
        view.components[0].rotation = .deg90
        let merged = document.mergingViewEdit(view, from: .schematic)

        #expect(merged.components[0].position == .zero)
        #expect(merged.components[0].rotation == .deg0)
        #expect(merged.components[0].schematicPosition == GridPoint(x: 0, y: 12))
        #expect(merged.components[0].schematicRotation == .deg90)
        #expect(merged.wires[0].waypoints == document.wires[0].waypoints)
        #expect(merged.projected(for: .schematic).components[0].position == GridPoint(x: 0, y: 12))
        // The wire was routed for the breadboard, so the schematic routes it afresh.
        #expect(merged.projected(for: .schematic).wires[0].waypoints.isEmpty)
    }

    @Test func movingOnTheBreadboardLeavesAnArrangedSchematicAlone() {
        var document = circuit()
        document.components[0].schematicPosition = GridPoint(x: 0, y: 12)
        var edited = document
        edited.components[1].position = GridPoint(x: 10, y: 5)
        let merged = document.mergingViewEdit(edited, from: .breadboard)

        #expect(merged.components[1].position == GridPoint(x: 10, y: 5))
        #expect(merged.projected(for: .schematic).components[1].position == GridPoint(x: 10, y: 0))
        #expect(merged.wires[0].schematicWaypoints == document.wires[0].waypoints)
    }

    @Test func unarrangedSchematicFollowsTheBreadboard() {
        let document = circuit()
        var edited = document
        edited.components[1].position = GridPoint(x: 10, y: 5)
        #expect(document.mergingViewEdit(edited, from: .breadboard) == edited)
    }

    @Test func junctionOnAPinTravelsWithThePartAndIsStoredUnchanged() {
        var document = circuit()
        let at = document.worldPosition(for: pin(resistorID, 0))!
        document.wires.append(Wire(start: .gridJunction(at), end: pin(otherID, 0)))
        document.components[0].schematicPosition = GridPoint(x: 0, y: 8)
        let view = document.projected(for: .schematic)
        #expect(view.wires[1].start == pin(resistorID, 0))
        #expect(document.mergingViewEdit(view, from: .schematic) == document)
    }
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
