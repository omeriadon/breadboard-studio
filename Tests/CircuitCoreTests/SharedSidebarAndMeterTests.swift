import CircuitCanvas
import CircuitCore
import CircuitEngine
import Testing

struct SharedSidebarAndMeterTests {
    private func circuit() -> CircuitDocument {
        var document = CircuitDocument()
        document.components = [
            ComponentInstance(typeID: "resistor", label: "R10", position: GridPoint(x: 0, y: 0),
                              properties: ["resistance": .double(1000)]),
            ComponentInstance(typeID: "resistor", label: "R2", position: GridPoint(x: 0, y: 10),
                              properties: ["resistance": .double(4700)])
        ]
        return document
    }

    @Test func outlineSortsAndFilters() {
        let groups = CircuitOutline.groups(of: circuit())
        #expect(groups.map(\.name) == ["Components"])
        #expect(groups[0].entries.map(\.title) == ["R2", "R10"])
        #expect(CircuitOutline.groups(of: circuit(), matching: "r10")[0].entries.count == 1)
        #expect(CircuitOutline.groups(of: circuit(), matching: "capacitor").isEmpty)
    }

    @Test func sidebarPagesFollowTheMacOrder() {
        #expect(SidebarTab.library == [.components, .savedParts, .outline])
        #expect(SidebarTab.inspector == [.properties, .billOfMaterials, .netlist])
    }

    @Test func savedPartSummaryNamesTheValue() {
        let document = circuit()
        let part = SavedPart(name: "Pull-up", component: document.components[1], in: document)
        #expect(part.summary(in: CircuitDocument()).contains("4.7"))
    }

    @Test func meterAsksForBothProbesThenMeasuresResistance() {
        let document = circuit()
        let id = document.components[0].id
        let red = PinEndpoint.componentPin(componentID: id, pinID: "a")
        let black = PinEndpoint.componentPin(componentID: id, pinID: "b")

        let waiting = MeterReading(document: document, snapshot: .empty, mode: .resistance,
                                   red: red, black: nil, isSimulating: false)
        #expect(waiting.note == "Place both probes")

        let measured = MeterReading(document: document, snapshot: .empty, mode: .resistance,
                                    red: red, black: black, isSimulating: false)
        #expect(measured.value == EngineeringFormatter.format(1000, unit: "Ω"))

        let shorted = MeterReading(document: document, snapshot: .empty, mode: .resistance,
                                   red: red, black: red, isSimulating: false)
        #expect(shorted.tag == .continuity)
    }
}

@Test @MainActor func boardPicksThePartUnderAPoint() throws {
    var document = CircuitDocument()
    document.components = [ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 4, y: 4))]
    PCBSyncEngine.prepareBoard(document: &document)
    let copper = PCBCopperModel(document: document)
    let scene = PCBBoardScene(
        document: document, copper: copper, silkLabels: [], airwires: [], activeLayer: .frontCopper, zoom: 1
    )
    let pad = try #require(copper.pads.first)
    #expect(scene.componentID(at: pad.center, reachMM: 0) == document.components[0].id)
    #expect(scene.componentID(at: PCBPointMM(x: pad.center.x + 500, y: pad.center.y), reachMM: 1) == nil)
}
