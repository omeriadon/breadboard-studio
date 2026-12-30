import Foundation
import Testing
@testable import CircuitCore

private func symbolPin(_ id: String, _ number: String) -> SymbolPin {
    SymbolPin(id: id, name: id, number: number, position: SymbolPoint(x: 0, y: 0), direction: .left)
}

private func validPart() -> CustomPartDefinition {
    CustomPartDefinition(
        name: "Sensor",
        designatorPrefix: "S",
        properties: [TypedPartProperty(key: "r", label: "R", unitKind: .resistanceOhm, value: 100, minValue: 1, maxValue: 1000)],
        shapes: [
            .rect(origin: SymbolPoint(x: 0, y: 0), width: 4, height: 2),
            .dynamicText(position: SymbolPoint(x: 2, y: 1), boundKey: "r")
        ],
        pins: [symbolPin("a", "1"), symbolPin("b", "2")]
    )
}

@Suite struct SIValueTests {
    @Test(arguments: [
        ("4.7k", 4700.0), ("100n", 1e-7), ("2.2M", 2.2e6), ("10u", 1e-5), ("100nF", 1e-7),
        ("2.2MΩ", 2.2e6), ("10uH", 1e-5), ("3.3mA", 3.3e-3), ("4.7 kΩ", 4700), ("16MHz", 1.6e7),
        ("10µF", 1e-5), ("470", 470), ("-5V", -5), ("1meg", 1e6)
    ])
    func parses(text: String, expected: Double) throws {
        let value = try #require(SIValue.parse(text))
        #expect(abs(value - expected) <= abs(expected) * 1e-12)
    }

    @Test(arguments: ["", "k", "abc", "inf", "nan", "0x10", "1.2.3"])
    func rejects(text: String) {
        #expect(SIValue.parse(text) == nil)
    }

    @Test func unitLimitsTheSuffix() {
        #expect(SIValue.parse("100nF", unit: .capacitanceFarad) == 1e-7)
        #expect(SIValue.parse("100nF", unit: .resistanceOhm) == nil)
        #expect(SIValue.parse("25°C", unit: .temperatureC) == 25)
        #expect(SIValue.parse("50%", unit: .percentage) == 50)
        #expect(SIValue.parse("5m", unit: .percentage) == nil)
    }

    @Test func formats() {
        #expect(SIValue.format(4700, unit: .resistanceOhm) == "4.7 kΩ")
        #expect(SIValue.format(1e-7, unit: .capacitanceFarad) == "100 nF")
        #expect(SIValue.format(25, unit: .temperatureC) == "25 °C")
        #expect(SIValue.parse(SIValue.format(2.2e6, unit: .resistanceOhm)) == 2.2e6)
    }
}

@Suite struct CustomPartTests {
    @Test func validPartHasNoIssues() {
        #expect(CustomPartValidator.validate(validPart()).isEmpty)
    }

    @Test func roundTripsThroughJSON() throws {
        var part = validPart()
        part.shapes += [
            .line(from: SymbolPoint(x: 0, y: 0), to: SymbolPoint(x: 1, y: 1)),
            .circle(center: SymbolPoint(x: 0, y: 0), radius: 1),
            .arc(center: SymbolPoint(x: 0, y: 0), radius: 1, startDegrees: 0, endDegrees: 90),
            .polyline(points: [SymbolPoint(x: 0, y: 0), SymbolPoint(x: 1, y: 0)])
        ]
        let decoded = try JSONDecoder().decode(CustomPartDefinition.self, from: JSONEncoder().encode(part))
        #expect(decoded == part)
    }

    @Test func emptyPartReportsEverythingMissing() {
        let codes = Set(CustomPartValidator.validate(CustomPartDefinition(name: " ", designatorPrefix: "")).map(\.code))
        #expect(codes == [.emptyName, .emptyPrefix, .noShapes, .noPins])
    }

    @Test func duplicatesRangesAndBindings() {
        var part = validPart()
        part.pins.append(symbolPin("a", "1"))
        part.properties[0].value = 5000
        part.properties.append(TypedPartProperty(key: "r", label: "Again", unitKind: .voltageVolt, minValue: 5, maxValue: 1))
        part.shapes.append(.dynamicText(position: SymbolPoint(x: 0, y: 0), boundKey: "missing"))
        part.defaultFootprintID = "NOPE"
        let codes = Set(CustomPartValidator.validate(part).map(\.code))
        #expect(codes == [.duplicatePinID, .duplicatePinNumber, .valueOutOfRange, .duplicatePropertyKey, .invalidRange, .unboundText, .unknownFootprint])
    }

    @Test func footprintNeedsEnoughPads() {
        var part = validPart()
        part.defaultFootprintID = "0805"
        part.pins.append(symbolPin("c", "3"))
        #expect(CustomPartValidator.validate(part).map(\.code) == [.footprintTooSmall])
    }
}

@Suite struct FootprintLibraryTests {
    @Test func everyStandardFootprintExists() {
        for id in PCBFootprintLibrary.standardIDs {
            #expect(PCBFootprintLibrary.footprint(id: id) != nil, "\(id)")
        }
    }

    @Test func everyBuiltInPartHasADefaultFootprintWithAPadPerPin() {
        for descriptor in ComponentCatalog.shared.allDescriptors where descriptor.typeID != "ground" {
            guard let id = PCBFootprintLibrary.defaultFootprintID(for: descriptor) else {
                Issue.record("\(descriptor.typeID) has no footprint")
                continue
            }
            let pads = PCBFootprintLibrary.pads(footprintID: id, descriptor: descriptor)
            #expect(Set(pads.compactMap(\.pinID)) == Set(descriptor.pins.map(\.id)), "\(descriptor.typeID) \(id)")
        }
    }

    @Test func chipsFollowPackagePinNumbers() throws {
        let chip = try #require(ComponentCatalog.shared.descriptor(for: "ic_74hc00"))
        let pads = PCBFootprintLibrary.pads(footprintID: "DIP-14", descriptor: chip)
        #expect(pads[0].pinID == "1a")
        #expect(pads[6].pinID == "gnd")
        #expect(pads[7].pinID == "3y")
        #expect(pads[13].pinID == "vcc")
    }

    @Test func documentsWithoutFootprintsStillDecode() throws {
        let old = CircuitDocument(title: "Old")
        var object = try #require(try JSONSerialization.jsonObject(with: old.encodeJSON()) as? [String: Any])
        object.removeValue(forKey: "pcbFootprints")
        let decoded = try CircuitDocument.decodeJSON(JSONSerialization.data(withJSONObject: object))
        #expect(decoded.pcbFootprints.isEmpty)
    }

    @Test func tracesWithoutLeadsStillDecode() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","layer":"F.Cu","widthMM":0.4,"points":[],"netName":"A"}"#
        let trace = try JSONDecoder().decode(PCBTrace.self, from: Data(json.utf8))
        #expect(trace.leadInMM == nil && trace.leadOutMM == nil)
    }
}

@Suite struct SolderMaskTests {
    private let board = PCBBoardInstance(label: "PCB1", position: .zero, size: GridSize(width: 20, height: 10))

    private func document(side: PCBCopperLayer, footprint: String) -> CircuitDocument {
        let resistor = ComponentInstance(typeID: "resistor", label: "R1", position: .zero)
        let descriptor = ComponentCatalog.shared.descriptor(for: "resistor")!
        let placement = PCBFootprintPlacement(
            componentID: resistor.id,
            footprintID: footprint,
            boardID: board.id,
            positionMM: PCBPointMM(x: 10, y: 10),
            side: side,
            pads: PCBFootprintLibrary.pads(footprintID: footprint, descriptor: descriptor)
        )
        return CircuitDocument(components: [resistor], pcbBoards: [board], pcbFootprints: [placement])
    }

    @Test func masksHaveHeadersAndExpandedOpenings() {
        let package = GerberExporter.export(document: document(side: .frontCopper, footprint: "AXIAL-0.4"))
        for file in [package.topSolderMaskGTS, package.bottomSolderMaskGBS] {
            #expect(file.contains("%FSLAX46Y46*%"))
            #expect(file.contains("%MOMM*%"))
            #expect(file.contains("Soldermask"))
            // 1.8 mm pad plus 0.05 mm each side.
            #expect(file.contains("C,1.900000*%"))
            #expect(file.contains("D03*"))
            #expect(file.hasSuffix("M02*\n"))
        }
    }

    @Test func surfaceMountPadsOpenOnlyTheirSide() {
        let package = GerberExporter.export(document: document(side: .backCopper, footprint: "0805"))
        #expect(package.bottomSolderMaskGBS.contains("R,1.100000X1.400000*%"))
        #expect(!package.topSolderMaskGTS.contains("R,"))
        #expect(!package.frontCopperGTL.contains("R,"))
    }

    @Test func silkscreenCarriesTheReference() {
        let labelled = GerberExporter.export(document: document(side: .frontCopper, footprint: "AXIAL-0.4")).frontSilkscreenGTO
        // Outline (4 draws) plus the strokes of "R1".
        #expect(labelled.components(separatedBy: "D01*").count - 1 > 8)
    }
}
