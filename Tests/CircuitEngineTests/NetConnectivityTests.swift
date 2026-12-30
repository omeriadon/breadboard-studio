import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private func part(_ type: String, _ label: String, x: Int, y: Int = 100, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x, y: y), properties: properties)
}

private func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
    Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
}

private func dc(_ label: String, _ volts: Double, x: Int) -> ComponentInstance {
    part("dc_voltage_source", label, x: x, ["voltage": .double(volts), "internalResistance": .double(0.001)])
}

private func resistor(_ label: String, _ ohms: Double, x: Int, y: Int = 100) -> ComponentInstance {
    part("resistor", label, x: x, y: y, ["resistance": .double(ohms)])
}

private func netlist(_ document: CircuitDocument) -> Netlist {
    var builder = NetlistBuilder(document: document, catalog: .shared)
    return builder.build()
}

private func hole(_ board: BreadboardInstance, _ id: String) -> PinEndpoint {
    .breadboardHole(breadboardID: board.id, holeID: id)
}

private func pin(_ component: ComponentInstance, _ id: String) -> PinEndpoint {
    .componentPin(componentID: component.id, pinID: id)
}

private func volts(_ snapshot: SimulationSnapshot, _ component: ComponentInstance, _ pinID: String) throws -> Double {
    try #require(snapshot.componentTelemetry[component.id]?.pinVoltages[pinID], "\(component.label).\(pinID)")
}

@Suite struct BreadboardNetTests {
    @Test func jumperBetweenTwoBoardsMakesOneNet() throws {
        let first = BreadboardInstance(kind: .half400, label: "BB1", position: .zero)
        let second = BreadboardInstance(kind: .half400, label: "BB2", position: GridPoint(x: 50, y: 0))
        let v = dc("V1", 6, x: 0)
        let g = part("ground", "GND1", x: 20)
        // Both resistors are pushed into row A (y = 4): R1 in BB1 columns 1 and 5, R2 in BB2 columns 1 and 5.
        let r1 = resistor("R1", 1_000, x: 1, y: 3)
        let r2 = resistor("R2", 2_000, x: 51, y: 3)
        var document = CircuitDocument(breadboards: [first, second], components: [v, g, r1, r2], wires: [
            Wire(start: pin(v, "pos"), end: hole(first, "B1")),
            Wire(start: hole(first, "C5"), end: hole(second, "D1")),
            Wire(start: hole(second, "E5"), end: pin(g, "gnd")),
            wire(v, "neg", g, "gnd")
        ])
        let nets = netlist(document)
        #expect(nets.net(r1.id, "b") == nets.net(r2.id, "a"))
        #expect(nets.net(r1.id, "a") != nets.net(r1.id, "b"))

        let snapshot = CircuitSimulator().solveDC(document: document)
        #expect(abs(try volts(snapshot, r1, "b") - 4) < 1e-3)
        #expect(abs(try volts(snapshot, r2, "a") - 4) < 1e-3)
        // Untouched holes of the joined strips read the shared voltage on both boards.
        for (board, id) in [(first, "A5"), (second, "B1")] {
            let point = try #require(board.worldPosition(forHoleID: id))
            #expect(abs(try #require(snapshot.nodeVoltages[point]) - 4) < 1e-3, "\(board.label) \(id)")
        }

        document.wires.remove(at: 1)
        let open = netlist(document)
        #expect(open.net(r1.id, "b") != open.net(r2.id, "a"))
    }

    @Test func customBoardKeepsRailsAndTrenchSidesApart() throws {
        let board = BreadboardInstance(kind: .custom, label: "BB1", position: .zero, customColumns: 8)
        let ids = ["T+1", "T-1", "B+1", "B-1", "A1", "F1", "A2"]
        func key(_ net: Netlist, _ id: String) -> Int? {
            guard let strip = board.spec.holeByID[id]?.stripID else { return nil }
            return net.netOfKey[.strip(scope: NetlistBuilder.rootScope, breadboard: board.id, stripID: strip)]
        }
        // A self-loop registers each hole without joining it to anything else.
        let nets = netlist(CircuitDocument(breadboards: [board], wires: ids.map {
            Wire(start: hole(board, $0), end: hole(board, $0))
        }))
        let values = ids.compactMap { key(nets, $0) }
        #expect(values.count == ids.count)
        #expect(Set(values).count == ids.count)
    }

    @Test func threeWiresAtOneJunctionFormOneNet() throws {
        let v = dc("V1", 9, x: 0)
        let g = part("ground", "GND1", x: 20)
        let feed = resistor("R1", 1_000, x: 40)
        let left = resistor("R2", 2_000, x: 60)
        let right = resistor("R3", 2_000, x: 80)
        let junction = PinEndpoint.gridJunction(GridPoint(x: 55, y: 140))
        let branches = [feed, left, right].map { Wire(start: pin($0, $0.label == "R1" ? "b" : "a"), end: junction) }
        let document = CircuitDocument(components: [v, g, feed, left, right], wires: branches + [
            wire(v, "pos", feed, "a"), wire(left, "b", g, "gnd"), wire(right, "b", g, "gnd"), wire(v, "neg", g, "gnd")
        ])
        let nets = netlist(document)
        #expect(Set([nets.net(feed.id, "b"), nets.net(left.id, "a"), nets.net(right.id, "a")]).count == 1)

        let snapshot = CircuitSimulator().solveDC(document: document)
        #expect(abs(try volts(snapshot, left, "a") - 4.5) < 1e-3)
        // The feed branch carries the sum of the other two into the junction.
        let currents = try branches.map { try #require(snapshot.wireTelemetry[$0.id]).current }
        #expect(abs(currents[0] - 0.0045) < 1e-6)
        #expect(abs(currents[1] + 0.00225) < 1e-6)
        #expect(abs(currents[2] + 0.00225) < 1e-6)
    }
}

@Suite struct SubcircuitFlatteningTests {
    /// A two-resistor divider packaged as an IC with pins in, tap and ref.
    private func dividerIC() -> SubcircuitDefinition {
        let top = resistor("RT", 1_000, x: 0, y: 0)
        let bottom = resistor("RB", 3_000, x: 20, y: 0)
        return SubcircuitDefinition(
            name: "Divider", components: [top, bottom], wires: [wire(top, "b", bottom, "a")],
            pinMappings: [
                SubcircuitPinMapping(externalPinID: "in", externalLabel: "IN", internalComponentID: top.id, internalPinID: "a"),
                SubcircuitPinMapping(externalPinID: "ref", externalLabel: "REF", internalComponentID: bottom.id, internalPinID: "b"),
                SubcircuitPinMapping(externalPinID: "tap", externalLabel: "TAP", internalComponentID: top.id, internalPinID: "b", side: .right)
            ]
        )
    }

    @Test func twoInstancesInCascadeStayIndependent() throws {
        let sub = dividerIC()
        let v = dc("V1", 16, x: 0)
        let g = part("ground", "GND1", x: 20)
        let first = part(sub.typeID, "IC1", x: 40)
        let second = part(sub.typeID, "IC2", x: 60)
        let document = CircuitDocument(components: [v, g, first, second], wires: [
            wire(v, "pos", first, "in"), wire(first, "tap", second, "in"),
            wire(first, "ref", g, "gnd"), wire(second, "ref", g, "gnd"), wire(v, "neg", g, "gnd")
        ], subcircuits: [sub])
        let snapshot = CircuitSimulator().solveDC(document: document)
        // The second divider (4 kΩ) loads the first tap: 3k ∥ 4k = 12/7 kΩ.
        let tap = 16 * (12.0 / 7) / (1 + 12.0 / 7)
        #expect(abs(try volts(snapshot, first, "tap") - tap) < 1e-3)
        #expect(abs(try volts(snapshot, second, "tap") - tap * 0.75) < 1e-3)
    }

    @Test func nestedCustomICsFlattenThroughBothLevels() throws {
        let inner = dividerIC()
        let chip = part(inner.typeID, "U", x: 0, y: 0)
        let outer = SubcircuitDefinition(
            name: "Outer", components: [chip], wires: [],
            pinMappings: ["in", "ref", "tap"].map {
                SubcircuitPinMapping(externalPinID: "o_\($0)", externalLabel: $0, internalComponentID: chip.id, internalPinID: $0)
            }
        )
        let v = dc("V1", 8, x: 0)
        let g = part("ground", "GND1", x: 20)
        let ic = part(outer.typeID, "IC1", x: 40)
        let document = CircuitDocument(components: [v, g, ic], wires: [
            wire(v, "pos", ic, "o_in"), wire(ic, "o_ref", g, "gnd"), wire(v, "neg", g, "gnd")
        ], subcircuits: [inner, outer])
        let snapshot = CircuitSimulator().solveDC(document: document)
        #expect(!snapshot.diagnostics.contains { $0.severity == .error })
        #expect(abs(try volts(snapshot, ic, "o_tap") - 6) < 1e-3)
    }

    @Test func selfContainingICIsReportedInsteadOfRecursing() {
        var sub = dividerIC()
        let inside = part(sub.typeID, "SELF", x: 40, y: 0)
        sub.components.append(inside)
        let ic = part(sub.typeID, "IC1", x: 40)
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [ic], subcircuits: [sub]))
        #expect(snapshot.diagnostics.contains { $0.severity == .error && $0.message.contains("contains itself") })
    }
}

@Suite struct SPICEElectricalRoundTripTests {
    @Test(arguments: [true, false])
    func potentiometerAndSwitchSurviveTheRoundTrip(closed: Bool) throws {
        let v = dc("V1", 10, x: 0)
        let g = part("ground", "GND1", x: 20)
        let pot = part("potentiometer", "RV1", x: 40, ["resistance": .double(10_000), "wiper": .double(0.3)])
        let sw = part("switch_spst", "SW1", x: 60, ["closed": .bool(closed)])
        let load = resistor("R1", 4_700, x: 80)
        let document = CircuitDocument(components: [v, g, pot, sw, load], wires: [
            wire(v, "pos", pot, "a"), wire(pot, "b", g, "gnd"), wire(pot, "wiper", sw, "a"),
            wire(sw, "b", load, "a"), wire(load, "b", g, "gnd"), wire(v, "neg", g, "gnd")
        ])
        let result = SPICEImporter.importNetlist(SPICEExporter.export(document: document))
        #expect(result.warnings.isEmpty, "\(result.warnings)")
        let importedLoad = try #require(result.document.components.first { $0.label == "R1" })
        let before = try volts(CircuitSimulator().solveDC(document: document), load, "a")
        let after = try volts(CircuitSimulator().solveDC(document: result.document), importedLoad, "a")
        #expect(abs(before - after) < 1e-3, "\(before) vs \(after)")
        #expect(closed ? before > 2 : before < 0.01)
    }

    @Test func breadboardConnectionsReachTheExportedNetlist() throws {
        let board = BreadboardInstance(kind: .half400, label: "BB1", position: .zero)
        let v = dc("V1", 5, x: 0)
        let g = part("ground", "GND1", x: 20)
        // R1 and R2 share column 5 only through the board's copper.
        let r1 = resistor("R1", 1_000, x: 1, y: 3)
        let r2 = resistor("R2", 1_000, x: 5, y: 4)
        let document = CircuitDocument(breadboards: [board], components: [v, g, r1, r2], wires: [
            Wire(start: pin(v, "pos"), end: hole(board, "C1")),
            Wire(start: hole(board, "D9"), end: pin(g, "gnd")),
            wire(v, "neg", g, "gnd")
        ])
        #expect(abs(try volts(CircuitSimulator().solveDC(document: document), r1, "b") - 2.5) < 1e-3)

        let result = SPICEImporter.importNetlist(SPICEExporter.export(document: document))
        let imported = try #require(result.document.components.first { $0.label == "R1" })
        let after = try volts(CircuitSimulator().solveDC(document: result.document), imported, "b")
        #expect(abs(after - 2.5) < 1e-3, "\(after)")
    }
}
