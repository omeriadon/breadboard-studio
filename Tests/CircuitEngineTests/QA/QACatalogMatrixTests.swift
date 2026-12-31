import Foundation
import Testing
import CircuitCore
import CircuitEngine

/// Parts whose supply pin is pushed above the only supply in the circuit. A real chip cannot do that:
/// current sunk by an output must leave through ground, not flow back into VCC.
private let knownBackfeed: Set<String> = [
    "opamp_tl072", "opamp_ne5532", "dac_mcp4725", "ota_lm13700", "hbridge_drv8833", "rs485_max485", "lipo_charger_tp4056"
]

/// The MT3608 boost module behind series resistance never converges and costs seconds per step.
private let knownRunaway = "boost_mt3608"

private func descriptor(_ typeID: String) throws -> ComponentDescriptor {
    try #require(ComponentCatalog.shared.descriptor(for: typeID))
}

/// Puts one part on a bench with every pin tied to `rail` through its own resistor.
private func stimulated(_ typeID: String, volts: Double, ohms: Double) throws -> QABench {
    let part = try descriptor(typeID)
    var bench = QABench()
    bench.add(typeID, "DUT")
    bench.supply("VS", volts)
    bench.ground()
    bench.connect("VS.neg", "GND1.gnd")
    for (index, pin) in part.pins.enumerated() {
        let isGroundPin = pin.role == .ground || pin.id == "gnd" || pin.id == "vss"
        bench.resistor("R\(index)", isGroundPin ? 0.1 : ohms)
        bench.connect("R\(index).a", "DUT.\(pin.id)")
        bench.connect("R\(index).b", isGroundPin ? "GND1.gnd" : "VS.pos")
    }
    return bench
}

@Suite("QA: catalog")
struct QACatalogShapeTests {
    @Test func catalogShipsExactly140UniqueParts() {
        #expect(qaAllTypeIDs.count == 140)
        #expect(Set(qaAllTypeIDs).count == qaAllTypeIDs.count)
    }

    @Test func everyCategoryExceptCustomAndBreadboardsHasParts() {
        for category in ComponentCategory.allCases where category != .customICs && category != .breadboards {
            #expect(!ComponentCatalog.shared.descriptors(in: category).isEmpty, "\(category.rawValue) is empty")
        }
    }

    @Test(arguments: qaAllTypeIDs)
    func namesAndPrefixAreUsable(typeID: String) throws {
        let part = try descriptor(typeID)
        #expect(!part.typeID.contains(" "))
        #expect(!part.displayName.trimmingCharacters(in: .whitespaces).isEmpty)
        #expect(!part.summary.trimmingCharacters(in: .whitespaces).isEmpty)
        #expect(!part.shortPrefix.isEmpty)
        #expect(part.shortPrefix.allSatisfy { $0.isLetter })
        #expect(SimulationStampRegistry.shared.model(for: part.simulationModelID) != nil)
    }

    @Test(arguments: qaAllTypeIDs)
    func pinsAreUniqueAndInsideTheBody(typeID: String) throws {
        let part = try descriptor(typeID)
        #expect(!part.pins.isEmpty)
        #expect(Set(part.pins.map(\.id)).count == part.pins.count, "duplicate pin ids")
        #expect(Set(part.pins.map(\.offset)).count == part.pins.count, "two pins share one grid point")
        #expect(part.bodySize.width > 0 && part.bodySize.height > 0)
        for pin in part.pins {
            #expect(!pin.id.isEmpty && !pin.label.isEmpty)
            #expect(pin.offset.x >= 0 && pin.offset.x <= part.bodySize.width, "\(pin.id) x outside body")
            #expect(pin.offset.y >= 0 && pin.offset.y <= part.bodySize.height, "\(pin.id) y outside body")
        }
    }

    @Test(arguments: qaAllTypeIDs)
    func propertyDefaultsAreValidForTheirControls(typeID: String) throws {
        let part = try descriptor(typeID)
        #expect(Set(part.properties.map(\.key)).count == part.properties.count)
        for spec in part.properties {
            #expect(!spec.label.isEmpty)
            switch spec.control {
            case let .numeric(minimum, maximum, step, _):
                let value = try #require(spec.defaultValue.doubleValue, "\(spec.key) is not numeric")
                #expect(minimum < maximum && step > 0, "\(spec.key) has a bad range")
                #expect(value >= minimum && value <= maximum, "\(spec.key) default \(value) is outside \(minimum)...\(maximum)")
            case let .slider(minimum, maximum, _):
                let value = try #require(spec.defaultValue.doubleValue, "\(spec.key) is not numeric")
                #expect(value >= minimum && value <= maximum, "\(spec.key) default is outside the slider")
            case .toggle:
                #expect(spec.defaultValue.boolValue != nil, "\(spec.key) toggle has no Bool default")
            case let .picker(options):
                let value = try #require(spec.defaultValue.stringValue)
                #expect(options.contains(value), "\(spec.key) default \(value) is not an option")
                #expect(Set(options).count == options.count)
            case .text, .code:
                #expect(spec.defaultValue.stringValue != nil)
            }
        }
    }

    @Test(arguments: qaAllTypeIDs)
    func descriptorAndInstanceSurviveJSON(typeID: String) throws {
        let part = try descriptor(typeID)
        let decodedPart = try JSONDecoder().decode(ComponentDescriptor.self, from: JSONEncoder().encode(part))
        #expect(decodedPart == part)
        let instance = ComponentInstance(
            typeID: typeID,
            label: "\(part.shortPrefix)1",
            position: GridPoint(x: -7, y: 12),
            rotation: .deg270,
            properties: part.defaultPropertyMap,
            flippedHorizontal: true,
            flippedVertical: true
        )
        let document = CircuitDocument(components: [instance])
        let decoded = try JSONDecoder().decode(CircuitDocument.self, from: JSONEncoder().encode(document))
        #expect(decoded == document)
    }

    @Test(arguments: qaAllTypeIDs)
    func everyRotationAndMirrorKeepsPinsDistinct(typeID: String) throws {
        let part = try descriptor(typeID)
        for rotation in Rotation.allCases {
            for horizontal in [false, true] {
                for vertical in [false, true] {
                    let instance = ComponentInstance(
                        typeID: typeID,
                        label: "X",
                        position: .zero,
                        rotation: rotation,
                        flippedHorizontal: horizontal,
                        flippedVertical: vertical
                    )
                    let points = part.pins.map { instance.worldPosition(for: $0) }
                    #expect(Set(points).count == points.count, "pins collide at \(rotation) h=\(horizontal) v=\(vertical)")
                }
            }
        }
    }

    @Test(arguments: qaAllTypeIDs)
    func searchFindsThePartByItsNameAndID(typeID: String) throws {
        let part = try descriptor(typeID)
        #expect(ComponentCatalog.shared.search(part.displayName).contains { $0.typeID == typeID })
        #expect(ComponentCatalog.shared.search("  \(typeID.uppercased())  ").contains { $0.typeID == typeID })
    }
}

@Suite("QA: every part in the simulator")
struct QACatalogSimulationTests {
    @Test(arguments: qaAllTypeIDs)
    func aloneAndUnwiredSolvesCleanly(typeID: String) throws {
        var bench = QABench()
        bench.add(typeID, "DUT")
        let dc = bench.solve()
        #expect(dc.isConverged)
        #expect(dc.qaIsFinite)
        #expect(!dc.diagnostics.contains { $0.severity == .error }, "\(dc.diagnostics.map(\.message))")
        for snapshot in bench.run(0.005, dt: 0.001) {
            #expect(snapshot.qaIsFinite)
        }
    }

    @Test(arguments: qaAllTypeIDs.filter { $0 != knownRunaway })
    func poweredThroughResistorsStaysFiniteAndConverges(typeID: String) throws {
        let bench = try stimulated(typeID, volts: 5, ohms: 1000)
        let dc = bench.solve()
        #expect(dc.qaIsFinite, "DC has NaN or infinity")
        #expect(dc.isConverged, "DC did not converge: \(dc.diagnostics.map(\.message))")
        let transient = bench.run(0.02, dt: 0.001)
        let isFinite = transient.allSatisfy { $0.qaIsFinite }
        #expect(isFinite, "transient has NaN or infinity")
        #expect(transient.last?.isConverged == true, "transient did not converge")
    }

    @Test func boostModuleFedThroughResistorsConvergesAndStepsQuickly() throws {
        let bench = try stimulated(knownRunaway, volts: 5, ohms: 1000)
        let simulator = CircuitSimulator()
        let start = ContinuousClock.now
        let snapshot = simulator.step(document: bench.document, dt: 0.001)
        let elapsed = ContinuousClock.now - start
        #expect(snapshot.qaIsFinite)
        withKnownIssue("BUG: boost_mt3608 does not converge and one 1 ms step takes seconds, freezing the app") {
            #expect(snapshot.isConverged)
            #expect(elapsed < .milliseconds(250), "one 1 ms step took \(elapsed)")
        }
    }

    @Test(arguments: qaAllTypeIDs.filter { $0 != knownRunaway })
    func nodeVoltagesStayNearTheOnlySupply(typeID: String) throws {
        let part = try descriptor(typeID)
        // Converters, sources and boards may legitimately create other voltages.
        let makesVoltage = part.category == .power || part.category == .boards
            || ["boost", "transformer", "inductor", "stepper", "solenoid", "relay", "crystal", "current_source"]
                .contains { typeID.contains($0) }
        guard !makesVoltage else {
            return
        }
        let bench = try stimulated(typeID, volts: 5, ohms: 1000)
        let dc = bench.solve()
        func check() {
            for (pin, volts) in bench.reading("DUT", in: dc).pinVoltages {
                #expect(volts > -0.6 && volts < 5.6, "\(typeID).\(pin) sits at \(volts) V on a 5 V circuit")
            }
        }
        if knownBackfeed.contains(typeID) {
            withKnownIssue("BUG: chip pushes a pin above the only supply voltage", check)
        } else {
            check()
        }
    }
}
