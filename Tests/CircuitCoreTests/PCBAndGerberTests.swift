import Foundation
import Testing
@testable import CircuitCore

private func board(groundPlane: Bool = false, mountingHoles: Bool = true) -> PCBBoardInstance {
    PCBBoardInstance(label: "PCB1", position: .zero, size: GridSize(width: 20, height: 10), hasGroundPlane: groundPlane, mountingHoles: mountingHoles)
}

private func layout(groundPlane: Bool = false) -> CircuitDocument {
    let resistor = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 4, y: 3))
    return CircuitDocument(
        title: "PCB",
        components: [resistor],
        pcbBoards: [board(groundPlane: groundPlane)],
        pcbTraces: [
            PCBTrace(layer: .frontCopper, widthMM: 0.5, points: [GridPoint(x: 4, y: 4), GridPoint(x: 4, y: 7)], netName: "VCC"),
            PCBTrace(layer: .backCopper, widthMM: 0.4, points: [GridPoint(x: 8, y: 4), GridPoint(x: 12, y: 4)], netName: "GND")
        ],
        pcbVias: [PCBVia(position: GridPoint(x: 4, y: 7))]
    )
}

@Suite struct PCBDocumentTests {
    @Test func filesWithoutPCBKeysStillDecode() throws {
        let old = CircuitDocument(
            title: "Old",
            components: [ComponentInstance(typeID: "resistor", label: "R1", position: .zero)]
        )
        var object = try #require(try JSONSerialization.jsonObject(with: old.encodeJSON()) as? [String: Any])
        for key in ["pcbBoards", "pcbTraces", "pcbVias"] {
            object.removeValue(forKey: key)
        }
        let decoded = try CircuitDocument.decodeJSON(JSONSerialization.data(withJSONObject: object))
        #expect(decoded == old)
        #expect(decoded.pcbBoards.isEmpty && decoded.pcbTraces.isEmpty && decoded.pcbVias.isEmpty)
    }

    @Test func pcbLayoutRoundTrips() throws {
        let document = layout(groundPlane: true)
        #expect(try CircuitDocument.decodeJSON(document.encodeJSON()) == document)
    }

    @Test func layerNamesAndMasks() {
        #expect(PCBCopperLayer.frontCopper.rawValue == "F.Cu")
        #expect(PCBCopperLayer.backCopper.rawValue == "B.Cu")
        #expect(PCBSolderMaskColor.allCases.count == 6)
    }
}

@Suite struct GerberExporterTests {
    @Test func gerberFilesHaveHeadersAndTrailer() {
        let package = GerberExporter.export(document: layout())
        for file in [package.frontCopperGTL, package.backCopperGBL, package.frontSilkscreenGTO, package.boardOutlineGM1] {
            #expect(file.contains("%FSLAX46Y46*%"))
            #expect(file.contains("%MOMM*%"))
            #expect(file.contains("%ADD10"))
            #expect(file.hasSuffix("M02*\n"))
        }
    }

    @Test func coordinatesAreMillimetresWithYUp() {
        let front = GerberExporter.export(document: layout()).frontCopperGTL
        // Grid (4, 4) on a 10-unit-tall board is 10.16 mm across and 15.24 mm up.
        #expect(front.contains("X10160000Y15240000D02*"))
        #expect(front.contains("%ADD10C,0.500000*%"))
    }

    @Test func drillFileIsExcellon() {
        let drill = GerberExporter.export(document: layout()).excellonDrillDRL
        #expect(drill.hasPrefix("M48\n"))
        #expect(drill.hasSuffix("M30\n"))
        #expect(drill.contains("METRIC"))
        #expect(drill.contains("C0.400"))
        #expect(drill.contains("C3.200"))
    }

    @Test func groundPlaneIsPouredAndCleared() {
        let package = GerberExporter.export(document: layout(groundPlane: true))
        for file in [package.frontCopperGTL, package.backCopperGBL] {
            #expect(file.contains("G36*"))
            #expect(file.contains("%LPC*%"))
            #expect(file.contains("%LPD*%"))
        }
    }

    @Test func layeredSVGNamesEachLayer() {
        let svg = GerberExporter.exportLayeredSVG(document: layout())
        for id in ["Board", "F.Cu", "B.Cu", "F.SilkS", "Pads", "Drill"] {
            #expect(svg.contains("id=\"\(id)\""))
        }
        #expect(svg.hasSuffix("</svg>\n"))
    }
}
