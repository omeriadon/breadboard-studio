import Foundation
import Testing
import CircuitCore
import CircuitEngine

private func ledCircuit() -> QABench {
    var bench = QABench()
    bench.supply("V1", 5)
    bench.resistor("R1", 330)
    bench.add("led_red", "LED1")
    bench.connect("V1.pos", "R1.a")
    bench.connect("R1.b", "LED1.anode")
    bench.connect("LED1.cathode", "V1.neg")
    return bench
}

private func synced() -> (QABench, CircuitDocument) {
    let bench = ledCircuit()
    var document = bench.document
    _ = PCBSyncEngine.createBoard(document: &document)
    return (bench, document)
}

/// Routes every airwire with a straight trace on alternating layers.
private func footprintParts() -> [String] {
    ComponentCatalog.shared.allDescriptors.filter { PCBFootprintLibrary.defaultFootprintID(for: $0) != nil }.map(\.typeID)
}

@Suite("QA: PCB footprints")
struct QAFootprintTests {
    @Test(arguments: footprintParts())
    func footprintHasOnePadPerPinAndNoPadCollides(typeID: String) throws {
        let descriptor = try #require(ComponentCatalog.shared.descriptor(for: typeID))
        let footprintID = try #require(PCBFootprintLibrary.defaultFootprintID(for: descriptor))
        let pads = PCBFootprintLibrary.pads(footprintID: footprintID, descriptor: descriptor)
        let connected = Set(pads.compactMap(\.pinID))
        #expect(connected == Set(descriptor.pins.map(\.id)), "pins without a pad: \(Set(descriptor.pins.map(\.id)).subtracting(connected))")
        #expect(Set(pads.map(\.number)).count == pads.count)
        for (index, pad) in pads.enumerated() {
            #expect(pad.widthMM > 0 && pad.heightMM > 0)
            #expect(pad.drillMM < min(pad.widthMM, pad.heightMM) || !pad.isThroughHole, "drill swallows pad \(pad.number)")
            for other in pads.dropFirst(index + 1) {
                let dx = abs(pad.offsetMM.x - other.offsetMM.x)
                let dy = abs(pad.offsetMM.y - other.offsetMM.y)
                let overlaps = dx < (pad.widthMM + other.widthMM) / 2 - 1e-6 && dy < (pad.heightMM + other.heightMM) / 2 - 1e-6
                #expect(!overlaps, "pads \(pad.number) and \(other.number) overlap")
            }
        }
    }

    @Test(arguments: PCBFootprintLibrary.standardIDs)
    func standardFootprintExists(id: String) throws {
        let footprint = try #require(PCBFootprintLibrary.footprint(id: id))
        #expect(!footprint.pads.isEmpty)
    }
}

@Suite("QA: PCB sync, ratsnest and DRC")
struct QAPCBWorkflowTests {
    @Test func createBoardPlacesEveryPartInsideTheOutline() throws {
        let (_, document) = synced()
        let board = try #require(document.pcbBoards.first)
        #expect(document.pcbFootprints.count == 3)
        let pitch = PCBGeometry.millimetresPerGridUnit
        for placement in document.pcbFootprints {
            #expect(placement.boardID == board.id)
            for corner in placement.courtyard() {
                #expect(corner.x >= Double(board.position.x) * pitch && corner.x <= Double(board.position.x + board.size.width) * pitch)
                #expect(corner.y >= Double(board.position.y) * pitch && corner.y <= Double(board.position.y + board.size.height) * pitch)
            }
        }
    }

    @Test func createBoardNeverMakesASecondBoard() {
        var (_, document) = synced()
        let again = PCBSyncEngine.createBoard(document: &document)
        #expect(!again)
        #expect(document.pcbBoards.count == 1)
    }

    @Test func emptySchematicCreatesNoBoard() {
        var document = CircuitDocument()
        let created = PCBSyncEngine.createBoard(document: &document)
        #expect(!created)
        #expect(document.pcbBoards.isEmpty)
    }

    @Test func syncIsStableWhenNothingChanged() {
        let (_, document) = synced()
        #expect(PCBSyncEngine.computeECO(document: document).isEmpty)
    }

    @Test func addingAPartProducesAnAddFootprintChange() {
        var (_, document) = synced()
        document.components.append(ComponentInstance(typeID: "resistor", label: "R9", position: GridPoint(x: 300, y: 300)))
        let changes = PCBSyncEngine.computeECO(document: document)
        #expect(changes.contains { $0.kind == .addFootprint && $0.reference == "R9" })
        PCBSyncEngine.applyECO(changes, to: &document)
        #expect(document.pcbFootprints.contains { $0.reference == "R9" })
        #expect(PCBSyncEngine.computeECO(document: document).isEmpty)
    }

    @Test func deletingAPartProducesARemoveFootprintChange() {
        var (bench, document) = synced()
        document.components.removeAll { $0.id == bench.id("R1") }
        let changes = PCBSyncEngine.computeECO(document: document)
        #expect(changes.contains { $0.kind == .removeFootprint && $0.componentID == bench.id("R1") })
        PCBSyncEngine.applyECO(changes, to: &document)
        #expect(!document.pcbFootprints.contains { $0.componentID == bench.id("R1") })
    }

    @Test func changingAValueIsSyncedToTheFootprint() {
        var (bench, document) = synced()
        if let index = document.components.firstIndex(where: { $0.id == bench.id("R1") }) {
            document.components[index].properties["resistance"] = .double(1_000)
        }
        let changes = PCBSyncEngine.computeECO(document: document)
        #expect(changes.contains { $0.kind == .updateValue })
        PCBSyncEngine.applyECO(changes, to: &document)
        #expect(PCBSyncEngine.computeECO(document: document).isEmpty)
    }

    @Test func unroutedBoardShowsAirwiresAndDRCErrors() {
        let (_, document) = synced()
        let report = PCBSyncEngine.ratsnestReport(document: document)
        #expect(report.airwires.count == 3)
        #expect(report.completionPercentage < 1)
        #expect(!PCBDRCEngine.check(document: document).isEmpty)
    }

    private func routed() -> CircuitDocument {
        var (_, document) = synced()
        for airwire in PCBSyncEngine.computeRatsnest(document: document) {
            var draft = PCBRouteDraft(start: airwire.from.positionMM, layer: .frontCopper, netName: airwire.netName)
            draft.extend(to: airwire.to.positionMM)
            draft.commit(to: &document)
        }
        return document
    }

    @Test func routingEveryAirwireClearsTheRatsnest() {
        let document = routed()
        #expect(PCBSyncEngine.computeRatsnest(document: document).isEmpty, "airwires remain after tracing each one")
    }

    @Test func aViaJoinsTopAndBottomCopper() throws {
        var (_, document) = synced()
        let airwire = try #require(PCBSyncEngine.computeRatsnest(document: document).first)
        var draft = PCBRouteDraft(start: airwire.from.positionMM, layer: .frontCopper, netName: airwire.netName)
        let middle = PCBPointMM(x: (airwire.from.positionMM.x + airwire.to.positionMM.x) / 2, y: airwire.from.positionMM.y + 5.08)
        draft.extend(to: PCBEditing.snapped(middle))
        draft.switchLayer(to: .backCopper)
        draft.extend(to: airwire.to.positionMM)
        draft.commit(to: &document)
        #expect(document.pcbVias.count == 1)
        #expect(Set(document.pcbTraces.map(\.layer)) == [.frontCopper, .backCopper])
        #expect(PCBSyncEngine.computeRatsnest(document: document).count == 2)
    }

    @Test func overlappingPartsAreADRCViolation() {
        var (bench, document) = synced()
        let target = document.pcbFootprints.first { $0.componentID == bench.id("R1") }
        if let target {
            PCBEditing.moveFootprint(componentID: bench.id("LED1"), to: target.positionMM, in: &document)
        }
        #expect(PCBDRCEngine.check(document: document).contains { $0.severity == .error })
    }

    @Test(arguments: [0.05, 0.1, 0.15])
    func traceBelowMinimumWidthIsAnError(width: Double) {
        var document = routed()
        document.pcbTraces[0].widthMM = width
        #expect(PCBDRCEngine.check(document: document).contains { $0.severity == .error && $0.message.contains("wide") })
    }

    @Test(arguments: [true, false])
    func rotatingAFootprintFourTimesReturnsItsPads(clockwise: Bool) {
        var (bench, document) = synced()
        let before = document.pcbFootprints.first { $0.componentID == bench.id("R1") }
        for _ in 0..<4 {
            PCBEditing.rotateFootprints(componentIDs: [bench.id("R1")], clockwise: clockwise, in: &document)
        }
        let after = document.pcbFootprints.first { $0.componentID == bench.id("R1") }
        #expect(before?.rotationDegrees.truncatingRemainder(dividingBy: 360) == after?.rotationDegrees.truncatingRemainder(dividingBy: 360))
    }

    @Test func crossProbingASchematicPartDimsTheOthers() throws {
        let (bench, document) = synced()
        let nets = CircuitSimulator.electricalNets(document: document).map { net in
            CrossProbeNet(id: net.id, pins: Set(net.pins.map { CrossProbePin(componentID: $0.componentID, pinID: $0.pinID) }), wireIDs: net.wireIDs)
        }
        let highlight = try #require(CrossProbeHighlight.compute(CrossProbeQuery(componentIDs: [bench.id("R1")]), document: document, nets: nets))
        #expect(highlight.componentIDs.contains(bench.id("R1")))
        #expect(!highlight.dimmedComponentIDs(in: document).contains(bench.id("R1")))
        #expect(!highlight.dimmedComponentIDs(in: document).isEmpty)
    }

    @Test func schematicPositionIsIndependentOfTheBreadboardPosition() {
        var bench = ledCircuit()
        bench.set("R1", "resistance", .double(330))
        var document = bench.document
        document.components[1].schematicPosition = GridPoint(x: 500, y: 500)
        #expect(document.projected(for: .schematic).components[1].position == GridPoint(x: 500, y: 500))
        #expect(document.projected(for: .breadboard).components[1].position == bench.document.components[1].position)
    }
}

@Suite("QA: Gerber and drill output")
struct QAGerberTests {
    private func package() -> GerberPackage {
        var (_, document) = synced()
        for airwire in PCBSyncEngine.computeRatsnest(document: document) {
            var draft = PCBRouteDraft(start: airwire.from.positionMM, layer: .frontCopper, netName: airwire.netName)
            draft.extend(to: airwire.to.positionMM)
            draft.commit(to: &document)
        }
        return GerberExporter.export(document: document)
    }

    private func layers(_ package: GerberPackage) -> [String: String] {
        [
            "GTL": package.frontCopperGTL,
            "GBL": package.backCopperGBL,
            "GTO": package.frontSilkscreenGTO,
            "GTS": package.topSolderMaskGTS,
            "GBS": package.bottomSolderMaskGBS,
            "GM1": package.boardOutlineGM1
        ]
    }

    @Test(arguments: ["GTL", "GBL", "GTO", "GTS", "GBS", "GM1"])
    func layerIsWellFormedRS274X(name: String) throws {
        let text = try #require(layers(package())[name])
        #expect(text.contains("%FSLAX46Y46*%"))
        #expect(text.contains("%MOMM*%"))
        #expect(text.hasSuffix("M02*\n"))
        let apertures = text.matches(of: /%ADD(\d+)[CRO]?/).compactMap { Int($0.1) }
        #expect(!apertures.isEmpty, "no apertures defined")
        #expect(Set(apertures).count == apertures.count, "aperture defined twice")
        let selected = text.split(separator: "\n").compactMap { line -> Int? in
            guard line.hasPrefix("D"), line.hasSuffix("*"), let code = Int(line.dropFirst().dropLast()), code >= 10 else {
                return nil
            }
            return code
        }
        #expect(selected.allSatisfy { apertures.contains($0) }, "uses an undefined aperture")
        for line in text.split(separator: "\n") where line.hasPrefix("X") {
            #expect(line.wholeMatch(of: /X-?\d+Y-?\d+(I-?\d+J-?\d+)?D0[123]\*/) != nil, "bad coordinate line \(line)")
        }
    }

    @Test(arguments: ["GTL", "GTS", "GBS", "GM1", "GTO"])
    func layerActuallyDrawsSomething(name: String) throws {
        let text = try #require(layers(package())[name])
        #expect(text.contains("D01*") || text.contains("D03*"))
    }

    @Test func drillFileIsValidExcellon() {
        let drill = package().excellonDrillDRL
        #expect(drill.hasPrefix("M48"))
        #expect(drill.contains("METRIC"))
        #expect(drill.contains("T1C") || drill.contains("T01C"))
        #expect(drill.hasSuffix("M30\n"))
        #expect(drill.split(separator: "\n").contains { $0.hasPrefix("X") && $0.contains("Y") })
    }

    @Test func layeredSVGIsWellFormed() {
        let (_, document) = synced()
        let svg = GerberExporter.exportLayeredSVG(document: document)
        #expect(svg.contains("<svg"))
        #expect(svg.hasSuffix("</svg>\n") || svg.hasSuffix("</svg>"))
        #expect(!svg.contains("nan") && !svg.contains("inf"))
    }

    @Test func emptyDocumentExportsWithoutCrashing() {
        #expect(GerberExporter.export(document: CircuitDocument()).boardOutlineGM1.hasSuffix("M02*\n"))
    }
}

@Suite("QA: SPICE and BOM export")
struct QAEngineeringExportTests {
    @Test(arguments: qaAllTypeIDs)
    func everyPartSurvivesSPICEAndBOMExport(typeID: String) throws {
        let descriptor = try #require(ComponentCatalog.shared.descriptor(for: typeID))
        let label = "\(descriptor.shortPrefix)7"
        let document = CircuitDocument(components: [ComponentInstance(typeID: typeID, label: label, position: .zero)])
        let netlist = SPICEExporter.export(document: document)
        #expect(netlist.lowercased().contains(".end"))
        #expect(!netlist.contains("nan"))
        // Ground is a net, not a purchasable or netlisted part.
        if typeID != "ground" {
            #expect(BOMExporter.exportCSV(document: document).contains(label))
            #expect(BOMExporter.exportMarkdown(document: document).contains(label))
        }
    }

    @Test func exportedNetlistSimulatesTheSameAfterReimport() throws {
        var bench = QABench()
        bench.supply("V1", 12)
        bench.resistor("R1", 1_000)
        bench.resistor("R2", 3_000)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "R2.a")
        bench.connect("R2.b", "V1.neg", "GND1.gnd")
        let netlist = SPICEExporter.export(document: bench.document)
        let imported = SPICEImporter.importNetlist(netlist).document
        let snapshot = CircuitSimulator().solveDC(document: imported)
        let resistor = try #require(imported.components.first { $0.label == "R2" }, "R2 lost: \(netlist)")
        #expect(qaClose(abs(snapshot.componentTelemetry[resistor.id]?.voltageDrop ?? 0), 9, within: 0.01))
    }

    @Test(arguments: [("10k", 1e4), ("4.7u", 4.7e-6), ("100n", 1e-7), ("22p", 2.2e-11), ("1meg", 1e6), ("1MEG", 1e6), ("1m", 1e-3), ("2.2K", 2_200.0), ("1e-6", 1e-6), ("5V", 5), ("10uF", 1e-5), ("1G", 1e9), ("3f", 3e-15), ("1T", 1e12)])
    func spiceNumberSuffixes(row: (String, Double)) throws {
        let value = try #require(SPICEImporter.value(row.0))
        #expect(abs(value - row.1) <= row.1 * 1e-9, "\(row.0) parsed as \(value)")
    }
}
