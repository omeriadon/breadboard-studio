import CircuitCore
import Foundation
import Testing
@testable import CircuitEngine

private let board = PCBBoardInstance(label: "PCB1", position: .zero, size: GridSize(width: 30, height: 20))

private func resistor(_ label: String, x: Int, y: Int = 5, ohms: Double = 100) -> ComponentInstance {
    ComponentInstance(typeID: "resistor", label: label, position: GridPoint(x: x, y: y), properties: ["resistance": .double(ohms)])
}

private func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
    Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
}

/// R1.b wired to R2.a. Without footprints the pads sit under the pins: (6,6) and (12,6).
private func pair() -> CircuitDocument {
    let first = resistor("R1", x: 2)
    let second = resistor("R2", x: 12)
    return CircuitDocument(components: [first, second], wires: [wire(first, "b", second, "a")], pcbBoards: [board])
}

private func trace(_ points: [(Int, Int)], _ layer: PCBCopperLayer = .frontCopper, net: String = "") -> PCBTrace {
    PCBTrace(layer: layer, points: points.map { GridPoint(x: $0.0, y: $0.1) }, netName: net)
}

private func errors(_ document: CircuitDocument) -> [String] {
    PCBDRCEngine.check(document: document).filter { $0.severity == .error }.map(\.message)
}

@Suite struct ECOTests {
    @Test func smartSyncAddsEveryPartAndThenIsClean() {
        var document = pair()
        let changes = PCBSyncEngine.smartSync(document: &document)
        #expect(changes.map(\.kind) == [.addFootprint, .addFootprint])
        #expect(document.pcbFootprints.map(\.footprintID) == ["AXIAL-0.4", "AXIAL-0.4"])
        #expect(document.pcbFootprints[0].pads[1].netName.hasPrefix("Net-(R1-"))
        #expect(document.pcbFootprints[0].pads[1].netName == document.pcbFootprints[1].pads[0].netName)
        #expect(PCBSyncEngine.computeECO(document: document).isEmpty)
    }

    @Test func autoPlacedPartsPassTheDesignRules() {
        var document = pair()
        PCBSyncEngine.smartSync(document: &document)
        #expect(errors(document).isEmpty)
    }

    @Test func reportsValueFootprintNetAndRemoval() {
        var document = pair()
        PCBSyncEngine.smartSync(document: &document)
        document.components[0].properties["resistance"] = .double(4700)
        document.components[0].properties["footprint"] = .string("0805")
        document.wires = []
        document.components.remove(at: 1)
        let changes = PCBSyncEngine.computeECO(document: document)
        #expect(Set(changes.map(\.kind)) == [.updateValue, .updateFootprint, .netChanged, .removeFootprint])
    }

    @Test func selectiveApplyLeavesTheRestPending() {
        var document = pair()
        PCBSyncEngine.smartSync(document: &document)
        document.components[0].properties["resistance"] = .double(4700)
        document.components[1].properties["footprint"] = .string("0603")
        let changes = PCBSyncEngine.computeECO(document: document)
        PCBSyncEngine.applyECO(changes.filter { $0.kind == .updateValue }, to: &document)
        #expect(document.pcbFootprints[0].value == "4.7 kΩ")
        #expect(document.pcbFootprints[1].footprintID == "AXIAL-0.4")
        #expect(PCBSyncEngine.computeECO(document: document).map(\.kind) == [.updateFootprint])
        PCBSyncEngine.smartSync(document: &document)
        #expect(document.pcbFootprints[1].footprintID == "0603")
        #expect(PCBSyncEngine.computeECO(document: document).isEmpty)
    }

    @Test func renamingAPartRenamesItsTraces() {
        var document = pair()
        PCBSyncEngine.smartSync(document: &document)
        let old = document.pcbFootprints[0].pads[1].netName
        document.pcbTraces = [trace([(1, 1), (2, 1)], net: old)]
        document.components[0].label = "R9"
        PCBSyncEngine.smartSync(document: &document)
        #expect(document.pcbTraces[0].netName != old)
        #expect(document.pcbTraces[0].netName == document.pcbFootprints[0].pads[1].netName)
    }
}

@Suite struct RatsnestTests {
    @Test func unroutedCircuitListsTheMissingAirwire() throws {
        let report = PCBSyncEngine.ratsnestReport(document: pair())
        #expect(report.airwires.count == 1)
        let airwire = try #require(report.airwires.first)
        #expect([airwire.from.reference, airwire.to.reference].sorted() == ["R1", "R2"])
        #expect(abs(airwire.lengthMM - 6 * 2.54) < 1e-9)
        #expect(report.unroutedNetCount == 1)
        #expect(report.completionPercentage == 0)
    }

    @Test func threePadsNeedTwoAirwires() {
        var document = pair()
        let third = resistor("R3", x: 20)
        document.wires.append(wire(document.components[1], "a", third, "a"))
        document.components.append(third)
        let airwires = PCBSyncEngine.computeRatsnest(document: document)
        #expect(airwires.count == 2)
        #expect(airwires.allSatisfy { $0.lengthMM < 9 * 2.54 })
    }

    @Test func traceAndViaRouteTheNet() {
        var document = pair()
        document.pcbTraces = [trace([(6, 6), (9, 6)]), trace([(9, 6), (12, 6)], .backCopper)]
        #expect(PCBSyncEngine.computeRatsnest(document: document).count == 1)
        document.pcbVias = [PCBVia(position: GridPoint(x: 9, y: 6))]
        let report = PCBSyncEngine.ratsnestReport(document: document)
        #expect(report.airwires.isEmpty)
        #expect(report.completionPercentage == 100)
        #expect(PCBDRCEngine.check(document: document).isEmpty)
    }

    @Test func leadInReachesASurfaceMountPad() {
        var document = pair()
        for index in document.components.indices {
            document.components[index].properties["footprint"] = .string("0805")
        }
        PCBSyncEngine.smartSync(document: &document)
        let from = document.pcbFootprints[0].worldPosition(of: document.pcbFootprints[0].pads[1].offsetMM)
        let to = document.pcbFootprints[1].worldPosition(of: document.pcbFootprints[1].pads[0].offsetMM)
        let row = Int((from.y / 2.54).rounded()) + 2
        var path = PCBTrace(layer: .frontCopper, points: [GridPoint(x: Int((from.x / 2.54).rounded()), y: row), GridPoint(x: Int((to.x / 2.54).rounded()), y: row)])
        path.leadInMM = from
        path.leadOutMM = to
        document.pcbTraces = [path]
        #expect(PCBSyncEngine.computeRatsnest(document: document).isEmpty)
    }
}

@Suite struct PCBDRCv2Tests {
    @Test func cleanRoutedBoardPasses() {
        var document = pair()
        document.pcbTraces = [trace([(6, 6), (12, 6)])]
        #expect(PCBDRCEngine.check(document: document).isEmpty)
    }

    @Test func traceJoiningTwoNetsIsAShort() {
        var document = pair()
        // R1.a at (2,6) to R2.b at (16,6) are different nets; route below the other pads.
        document.pcbTraces = [trace([(2, 6), (2, 8), (16, 8), (16, 6)])]
        #expect(errors(document).contains { $0.hasPrefix("Copper shorts") })
    }

    @Test func traceCrossingAForeignPadIsFlagged() {
        var document = pair()
        document.pcbTraces = [trace([(16, 4), (16, 8)], net: "other")]
        #expect(errors(document).contains { $0.contains("R2 pad 2") && $0.contains("touch") })
    }

    @Test func traceTooCloseToAForeignPad() {
        var document = pair()
        var close = trace([(14, 7), (18, 7)], net: "other")
        // Pad edge is 2.54 - 0.85 = 1.69 mm from the trace centre line.
        close.widthMM = 3.2
        document.pcbTraces = [close]
        #expect(errors(document).contains { $0.contains("R2 pad 2") && $0.contains("apart") })
    }

    @Test func traceThroughAMountingHole() {
        let document = CircuitDocument(pcbBoards: [board], pcbTraces: [trace([(1, 0), (1, 3)], net: "A")])
        #expect(errors(document).contains { $0.contains("mounting hole") })
    }

    @Test func viaClearance() {
        let vias = CircuitDocument(
            pcbBoards: [board],
            pcbVias: [
                PCBVia(position: GridPoint(x: 5, y: 5), outerDiameterMM: 4.2),
                PCBVia(position: GridPoint(x: 6, y: 5))
            ]
        )
        #expect(errors(vias).contains { $0.contains("via") && $0.contains("apart") })
        var viaAndTrace = CircuitDocument(pcbBoards: [board], pcbVias: [PCBVia(position: GridPoint(x: 5, y: 5), outerDiameterMM: 4.7)])
        viaAndTrace.pcbTraces = [trace([(4, 6), (8, 6)], net: "A")]
        #expect(errors(viaAndTrace).contains { $0.contains("via") })
    }

    @Test func drillAnnularRingAndEdge() {
        let document = CircuitDocument(
            pcbBoards: [board],
            pcbTraces: [trace([(0, 5), (4, 5)], net: "A")],
            pcbVias: [PCBVia(position: GridPoint(x: 10, y: 10), drillMM: 0.2, outerDiameterMM: 0.3)]
        )
        let found = errors(document)
        #expect(found.contains { $0.contains("drill") })
        #expect(found.contains { $0.contains("annular ring") })
        #expect(found.contains { $0.contains("board edge") })
    }

    @Test func unroutedNetsWarn() {
        let found = PCBDRCEngine.check(document: pair())
        #expect(found.contains { $0.severity == .warning && $0.message.hasPrefix("Unrouted on PCB1") })
    }
}
