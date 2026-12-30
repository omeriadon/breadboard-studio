import Foundation
import Testing
@testable import CircuitCore

@Suite struct SPICEImporterTests {
    @Test(arguments: [
        ("1k", 1_000.0), ("4.7k", 4_700.0), ("10meg", 10e6), ("10MEG", 10e6), ("5m", 0.005),
        ("100u", 100e-6), ("100uF", 100e-6), ("22n", 22e-9), ("15p", 15e-12), ("2f", 2e-15),
        ("1e3", 1_000.0), ("-5", -5.0), ("10kohm", 10_000.0)
    ])
    func parsesEngineeringSuffixes(token: String, expected: Double) throws {
        let value = try #require(SPICEImporter.value(token))
        #expect(abs(value - expected) <= abs(expected) * 1e-9)
    }

    @Test func rejectsText() {
        #expect(SPICEImporter.value("abc") == nil)
        #expect(SPICEImporter.value("1k2") == nil)
    }

    @Test func parsesEveryElementType() throws {
        let netlist = """
        Mixed test circuit
        * a comment
        V1 in 0 DC 5 ; trailing comment
        V2 s 0 SIN(0 1 50)
        V3 p 0 PULSE(0 5 0 1n 1n 5m 10m)
        R1 in out 4.7k
        C1 out 0 100n
        L1 out l 10m
        D1 l 0 DMOD
        Q1 c b 0 QMOD
        M1 d g 0 0 MMOD
        .model DMOD D(IS=1e-14 N=1.8)
        .model QMOD PNP(BF=250)
        .model MMOD NMOS(VTO=1.5 KP=1 RD=0.3)
        .end
        """
        let result = SPICEImporter.importNetlist(netlist)
        #expect(result.warnings.isEmpty, "\(result.warnings)")
        #expect(result.document.title == "Mixed test circuit")
        let types = Dictionary(uniqueKeysWithValues: result.document.components.map { ($0.label, $0.typeID) })
        #expect(types["V1"] == "dc_voltage_source")
        #expect(types["V2"] == "function_generator")
        #expect(types["V3"] == "function_generator")
        #expect(types["R1"] == "resistor")
        #expect(types["C1"] == "capacitor_ceramic")
        #expect(types["L1"] == "inductor")
        #expect(types["D1"] == "diode")
        #expect(types["Q1"] == "pnp_bjt")
        #expect(types["M1"] == "n_mosfet")
        #expect(types["GND1"] == "ground")
        let resistor = try #require(result.document.components.first { $0.label == "R1" })
        #expect(resistor.doubleProperty("resistance", default: 0) == 4_700)
        let mosfet = try #require(result.document.components.first { $0.label == "M1" })
        #expect(mosfet.doubleProperty("vThreshold", default: 0) == 1.5)
    }

    @Test func placesPartsWithoutOverlapAndWiresSharedNets() {
        let text = (1...30).map { "R\($0) n\($0) n\($0 + 1) 1k" }.joined(separator: "\n") + "\nV1 n1 0 5"
        let document = SPICEImporter.importNetlist(text).document
        var positions: Set<GridPoint> = []
        var pinCount = 0
        for component in document.components {
            let descriptor = ComponentCatalog.shared.descriptor(for: component.typeID)
            for pin in descriptor?.pins ?? [] {
                positions.insert(component.worldPosition(for: pin))
                pinCount += 1
            }
        }
        #expect(positions.count == pinCount)
        #expect(document.wires.allSatisfy { $0.routingStyle == .orthogonal })
        // n2...n30 join two resistors, n1 and n31/0 join one resistor or ground to the source.
        #expect(document.wires.count == 29 + 1 + 1)
    }

    @Test func warnsAboutWhatItCannotImport() {
        let netlist = """
        R1 a 0 1k
        X1 a b amp
        .subckt amp in out
        R9 in out 1k
        .ends
        D1 a 0 MISSING
        R2 a 0 zero
        """
        let result = SPICEImporter.importNetlist(netlist)
        #expect(result.document.components.map(\.label).sorted() == ["D1", "GND1", "R1"])
        #expect(result.warnings.count == 4, "\(result.warnings)")
    }

    @Test func continuationLinesAndGndAlias() {
        let result = SPICEImporter.importNetlist("* Title here\nV1 a GND\n+ DC 3\nR1 a gnd 1k\n")
        #expect(result.warnings.isEmpty, "\(result.warnings)")
        #expect(result.document.title == "Title here")
        #expect(result.document.wires.count == 3)
    }

    @Test func emptyNetlistStillReturnsADocument() {
        let result = SPICEImporter.importNetlist("")
        #expect(result.document.components.isEmpty)
        #expect(!result.warnings.isEmpty)
    }
}

@Suite struct CircuitLabDefinitionTests {
    @Test func eightLabsWithUniqueIDsAndKnownParts() {
        #expect(CircuitLabs.all.count == 8)
        #expect(Set(CircuitLabs.all.map(\.id)).count == 8)
        for lab in CircuitLabs.all {
            #expect(!lab.objectives.isEmpty && !lab.hints.isEmpty, "\(lab.id)")
            #expect(Set(lab.objectives.map(\.id)).count == lab.objectives.count, "\(lab.id)")
            #expect(lab.starterDocument.wires.isEmpty)
            for component in lab.starterDocument.components {
                #expect(ComponentCatalog.shared.descriptor(for: component.typeID) != nil, "\(lab.id): \(component.typeID)")
            }
        }
    }
}

@Suite struct AnalogCommCatalogTests {
    @Test func packIsRegisteredWithUniquePins() {
        for descriptor in AnalogCommPack().descriptors {
            #expect(ComponentCatalog().descriptor(for: descriptor.typeID) != nil)
            #expect(Set(descriptor.pins.map(\.id)).count == descriptor.pins.count, "\(descriptor.typeID)")
            #expect(Set(descriptor.pins.map(\.offset)).count == descriptor.pins.count, "\(descriptor.typeID)")
        }
    }

    @Test(arguments: [
        (0.0, "0.000"), (3.3, "3.300"), (12.5, "12.50"), (-1.25, "-1.25"),
        (9999.0, "9999"), (10_000.0, " OFL"), (999.95, "999.9"), (-0.0001, "0.000")
    ])
    func formatsFourDigits(value: Double, text: String) {
        // 999.95 may round either way at one decimal; accept the four-digit result.
        let result = SevenSegmentText.text(for: value)
        if value == 999.95 {
            #expect(result == "999.9" || result == "1000")
        } else {
            #expect(result == text)
        }
    }
}
