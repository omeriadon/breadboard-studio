import Foundation
import Testing
import CircuitCore

// Electrical net and voltage checks need the engine, which this target does not link;
// they are in CircuitEngineTests/NetConnectivityTests.swift.

private func part(_ type: String, _ label: String, _ x: Int, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x * 12, y: 0), properties: properties)
}

private func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
    Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
}

@Suite struct BreadboardIsolationTests {
    @Test(arguments: [4, 17, 100])
    func customBoardRailsAndStripsAreIsolated(columns: Int) throws {
        let spec = BreadboardInstance(kind: .custom, label: "BB1", position: .zero, customColumns: columns).spec
        let strips = Dictionary(grouping: spec.holes, by: \.stripID)
        // Four rails, plus an upper and a lower strip per column.
        #expect(strips.count == 4 + 2 * columns)
        #expect(spec.holes.count == 14 * columns)
        for rail in ["rail_top_neg", "rail_top_pos", "rail_bot_pos", "rail_bot_neg"] {
            #expect(strips[rail]?.count == columns, "\(rail)")
        }
        for column in 1...columns {
            let upper = try #require(spec.holeByID["E\(column)"])
            let lower = try #require(spec.holeByID["F\(column)"])
            #expect(upper.stripID != lower.stripID, "trench is bridged in column \(column)")
            #expect(lower.localOffset.y - upper.localOffset.y == 2)
            #expect(Set(try #require(strips[upper.stripID]).map(\.id)) == Set(["A", "B", "C", "D", "E"].map { "\($0)\(column)" }))
        }
    }

    @Test(arguments: [(-5, 4), (0, 4), (4, 4), (100, 100), (5_000, 100)])
    func customColumnCountIsClamped(requested: Int, expected: Int) {
        let board = BreadboardInstance(kind: .custom, label: "BB1", position: .zero, customColumns: requested)
        #expect(board.spec.columns == expected)
    }

    @Test(arguments: BreadboardKind.allCases)
    func everyHoleHasItsOwnPositionAndRoundTripsThroughWorldSpace(kind: BreadboardKind) {
        let board = BreadboardInstance(kind: kind, label: "BB1", position: GridPoint(x: -7, y: 13))
        let holes = board.spec.holes
        #expect(Set(holes.map(\.localOffset)).count == holes.count)
        #expect(Set(holes.map(\.id)).count == holes.count)
        #expect(holes.allSatisfy { board.hole(atWorldPoint: board.worldPosition(for: $0))?.id == $0.id })
    }

    @Test func removingOneBoardKeepsWiresThatDoNotTouchIt() {
        let first = BreadboardInstance(kind: .mini170, label: "BB1", position: .zero)
        let second = BreadboardInstance(kind: .mini170, label: "BB2", position: GridPoint(x: 40, y: 0))
        let bridge = Wire(start: .breadboardHole(breadboardID: first.id, holeID: "A1"),
                          end: .breadboardHole(breadboardID: second.id, holeID: "A1"))
        let local = Wire(start: .breadboardHole(breadboardID: first.id, holeID: "A2"),
                         end: .breadboardHole(breadboardID: first.id, holeID: "A3"))
        var document = CircuitDocument(breadboards: [first, second], wires: [bridge, local])
        document.removeBreadboards(ids: [second.id])
        #expect(document.wires == [local])
    }
}

@Suite struct SPICETopologyRoundTripTests {
    /// The groups of "label.pin" joined by wires, ignoring ground symbols.
    private func nets(_ document: CircuitDocument, rename: (String) -> String = { $0 }) -> Set<Set<String>> {
        var groups: [Set<PinEndpoint>] = []
        for wire in document.wires {
            var merged: Set<PinEndpoint> = [wire.start, wire.end]
            for group in groups where !group.isDisjoint(with: merged) {
                merged.formUnion(group)
            }
            groups.removeAll { !$0.isDisjoint(with: merged) }
            groups.append(merged)
        }
        return Set(groups.map { group in
            Set(group.compactMap { endpoint -> String? in
                guard case let .componentPin(id, pin) = endpoint,
                      let component = document.component(id: id), component.typeID != "ground" else {
                    return nil
                }
                return "\(rename(component.label)).\(pin)"
            })
        })
    }

    @Test func exportThenImportKeepsTypesValuesAndNets() throws {
        let v = part("dc_voltage_source", "V1", 0, ["voltage": .double(9), "internalResistance": .double(0)])
        let r = part("resistor", "R1", 1, ["resistance": .double(4_700)])
        let c = part("capacitor_ceramic", "C1", 2, ["capacitance": .double(2.2e-6)])
        let q = part("npn_bjt", "Q1", 3, ["beta": .double(220)])
        let d = part("diode", "D1", 4)
        let g = part("ground", "GND1", 5)
        let original = CircuitDocument(title: "Round trip", components: [v, r, c, q, d, g], wires: [
            wire(v, "pos", r, "a"), wire(r, "b", q, "base"), wire(r, "b", c, "a"),
            wire(v, "pos", d, "anode"), wire(d, "cathode", q, "collector"),
            wire(q, "emitter", g, "gnd"), wire(c, "b", g, "gnd"), wire(v, "neg", g, "gnd")
        ])

        let result = SPICEImporter.importNetlist(SPICEExporter.export(document: original))
        let imported = result.document
        #expect(result.warnings.isEmpty, "\(result.warnings)")
        #expect(imported.title == "Round trip")

        func only(_ typeID: String) throws -> ComponentInstance {
            let matches = imported.components.filter { $0.typeID == typeID }
            try #require(matches.count == 1, "\(typeID)")
            return matches[0]
        }
        #expect(imported.components.count == original.components.count)
        #expect(try only("dc_voltage_source").doubleProperty("voltage", default: 0) == 9)
        #expect(try only("resistor").doubleProperty("resistance", default: 0) == 4_700)
        #expect(abs(try only("capacitor_ceramic").doubleProperty("capacitance", default: 0) - 2.2e-6) < 1e-15)
        #expect(try only("npn_bjt").doubleProperty("beta", default: 0) == 220)
        #expect(abs(try only("diode").doubleProperty("forwardVoltage", default: 0) - 0.7) < 0.001)
        #expect(nets(imported) == nets(original))
    }
}
