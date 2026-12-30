import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private func solve(_ netlist: String) throws -> (result: SPICECircuitResult, snapshot: SimulationSnapshot) {
    let result = SPICESubcircuitEngine.importNetlist(netlist)
    try #require(!result.hasErrors, "\(result.diagnostics)")
    let snapshot = CircuitSimulator().solveDC(document: result.document)
    try #require(snapshot.isConverged)
    return (result, snapshot)
}

private func volts(_ netlist: String, _ net: String) throws -> Double {
    let solved = try solve(netlist)
    return try #require(AnalysisProbe.net(net).voltage(in: solved.snapshot, document: solved.result.document))
}

private func expectVolts(_ netlist: String, _ net: String, _ expected: Double, within tolerance: Double = 0.01) throws {
    let value = try volts(netlist, net)
    #expect(abs(value - expected) <= tolerance, "\(net) = \(value), expected \(expected)")
}

private func errors(_ netlist: String) -> String {
    SPICESubcircuitEngine.importNetlist(netlist).diagnostics
        .filter { $0.severity == .error }
        .map(\.message)
        .joined(separator: " ")
}

@Suite struct SPICEExpressionTests {
    @Test(arguments: [
        ("1+2*3", 7.0), ("(1+2)*3", 9), ("2^3^2", 512), ("-2^2", -4), ("2**3", 8), ("10/4", 2.5),
        ("1k+1", 1_001), ("2.2u*1meg", 2.2), ("{ 3 * pi }", 3 * Double.pi), ("sqrt(16)+abs(-2)", 6),
        ("max(2,min(9,5))", 5), ("limit(7,0,5)", 5), ("2>1 ? 10 : 20", 10), ("if(0, 1, 2)", 2),
        ("1e-3*1000", 1), ("!0 && 1", 1), ("pow(2,10)", 1_024), ("log10(100)", 2)
    ])
    func evaluates(_ text: String, _ expected: Double) throws {
        #expect(abs(try SPICEExpression(text).value() - expected) < 1e-9)
    }

    @Test func readsVariablesWithoutCaringAboutCase() throws {
        #expect(try SPICEExpression("Rbase*2").value(variables: ["rbase": 50]) == 100)
    }

    @Test func rejectsNonsense() {
        #expect(throws: SPICEExpression.Failure.self) { try SPICEExpression("1+").value() }
        #expect(throws: SPICEExpression.Failure.self) { try SPICEExpression("missing").value() }
        #expect(throws: SPICEExpression.Failure.self) { try SPICEExpression("nope(1)").value() }
    }
}

@Suite struct SPICESubcircuitTests {
    @Test func flattensASubcircuit() throws {
        try expectVolts("""
        divider test
        .SUBCKT HALF in out
        R1 in out 1k
        R2 out 0 1k
        .ENDS HALF
        V1 src 0 DC 10
        X1 src mid HALF
        .end
        """, "mid", 5)
    }

    @Test func flattensNestedCalls() throws {
        try expectVolts("""
        * two dividers in a chain
        .subckt half in out
        R1 in out 1k
        R2 out 0 1k
        .ends
        .subckt quarter in out
        X1 in a half
        E1 b 0 a 0 1
        X2 b out half
        .ends
        V1 src 0 8
        X9 src out quarter
        """, "out", 2)
    }

    @Test func readsSubcircuitsDefinedInsideOthers() throws {
        try expectVolts("""
        * local definition
        .subckt outer in out
        .subckt inner a b
        R1 a b 1k
        .ends
        X1 in out inner
        R2 out 0 3k
        .ends
        V1 src 0 4
        X1 src out outer
        """, "out", 3)
    }

    @Test func detectsSubcircuitCycles() {
        let message = errors("""
        * loop
        .subckt a p
        X1 p b
        .ends
        .subckt b p
        X1 p a
        .ends
        X1 n a
        """)
        #expect(message.contains("a → b → a"))
    }

    @Test func reportsAWrongNumberOfPorts() {
        #expect(errors("""
        * ports
        .subckt two a b
        R1 a b 1
        .ends
        X1 n two
        """).contains("2 ports"))
    }

    @Test func reportsAnUnknownSubcircuit() {
        #expect(errors("* none\nX1 a b nothing").contains("not defined"))
    }

    @Test func callValuesOverrideDefaultsAndGlobalParameters() throws {
        let netlist = """
        * params
        .param rtop=1k
        .subckt div in out PARAMS: rbot=1k
        R1 in out {rtop}
        R2 out 0 {rbot}
        .ends
        V1 src 0 10
        X1 src a div
        X2 src b div PARAMS: rbot=4k
        """
        try expectVolts(netlist, "a", 5)
        try expectVolts(netlist, "b", 8)
    }

    @Test func parametersMayReferToLaterOnes() throws {
        try expectVolts("""
        * order
        .param total={half*2}
        .param half=2.5
        V1 out 0 {total}
        R1 out 0 1k
        """, "out", 5)
    }

    @Test func subcircuitLocalParametersUseThePassedValue() throws {
        try expectVolts("""
        * local
        .subckt src out params: g=1
        .param v={g*3}
        V1 out 0 {v}
        .ends
        X1 out src g=2
        R1 out 0 1k
        """, "out", 6)
    }

    @Test func reportsAnUndefinedParameter() {
        #expect(errors("* bad\nR1 a 0 {missing}\nV1 a 0 1").contains("missing"))
    }

    @Test func voltageControlledVoltageSource() throws {
        try expectVolts("* e\nV1 in 0 0.5\nE1 out 0 in 0 6\nR1 out 0 1k", "out", 3)
    }

    @Test func voltageControlledCurrentSource() throws {
        // 2 V × 1 mS drawn out of the node through 1 kΩ to ground.
        try expectVolts("* g\nV1 in 0 2\nG1 0 out in 0 1m\nR1 out 0 1k", "out", 2)
    }

    @Test func currentControlledCurrentSource() throws {
        // 1 mA through Vsense, mirrored ten times into 100 Ω.
        try expectVolts("""
        * f
        V1 a 0 1
        R1 a b 1k
        Vsense b 0 0
        F1 0 out Vsense 10
        R2 out 0 100
        """, "out", 1)
    }

    @Test func currentControlledVoltageSource() throws {
        try expectVolts("* h\nV1 a 0 1\nR1 a b 1k\nVs b 0 0\nH1 out 0 Vs 2k\nR2 out 0 1k", "out", 2)
    }

    @Test func behavioralVoltageSource() throws {
        try expectVolts("* b\nV1 a 0 3\nV2 b 0 2\nB1 out 0 V={V(a)*V(b)+1}\nR1 out 0 1k", "out", 7)
    }

    @Test func behavioralCurrentSourceReadingADifference() throws {
        try expectVolts("* b\nV1 a 0 3\nV2 b 0 1\nB1 0 out I={V(a,b)*1m}\nR1 out 0 1k", "out", 2)
    }

    @Test func nonlinearBehavioralSourceInAFeedbackLoop() throws {
        // v = 1 − v², so v is the golden ratio's reciprocal.
        try expectVolts("* loop\nB1 out 0 V={1-V(out)*V(out)}\nR1 out 0 1k", "out", 0.618, within: 0.005)
    }

    @Test func behavioralSourceReadingACurrent() throws {
        try expectVolts("* i\nV1 a 0 1\nR1 a b 1k\nVs b 0 0\nB1 out 0 V={I(Vs)*3000}\nR2 out 0 1k", "out", 3)
    }

    @Test func eSourceWithValueAndLimit() throws {
        try expectVolts("* v\nV1 in 0 2\nE1 out 0 VALUE={limit(V(in)*10, -5, 5)}\nR1 out 0 1k", "out", 5)
    }

    @Test func polynomialSources() throws {
        // 1 + 2·va + 3·vb
        try expectVolts("* p\nV1 a 0 1\nV2 b 0 2\nE1 out 0 POLY(2) a 0 b 0 1 2 3\nR1 out 0 1k", "out", 9)
    }

    @Test func currentControlledPolynomial() throws {
        try expectVolts("* p\nV1 a 0 1\nR1 a b 1k\nVs b 0 0\nF1 0 out POLY(1) Vs 1m 2\nR2 out 0 1k", "out", 3)
    }

    @Test func currentSourceFollowsTheSPICESignConvention() throws {
        try expectVolts("* i\nI1 0 out 2m\nR1 out 0 1k", "out", 2)
    }

    @Test func diodeModelParametersReachTheJunction() throws {
        let low = try volts("* d\nV1 a 0 5\nR1 a k 1k\nD1 k 0 DX\n.model DX D(IS=1e-12 N=1)", "k")
        let high = try volts("* d\nV1 a 0 5\nR1 a k 1k\nD1 k 0 DX\n.model DX D(IS=1e-12 N=2)", "k")
        #expect(abs(high - 2 * low) < 0.05)
        #expect(low > 0.5 && low < 0.65)
    }

    @Test func zenerBreakdownVoltage() throws {
        try expectVolts("* z\nV1 a 0 12\nR1 a k 1k\nD1 0 k DZ\n.model DZ D(BV=5.6)", "k", 5.6, within: 0.15)
    }

    @Test func bipolarModelParameters() throws {
        let solved = try solve("""
        * npn
        V1 vcc 0 10
        RB vcc b 930k
        RC vcc c 1k
        Q1 c b 0 QN
        .model QN NPN(IS=1e-14 BF=200)
        """)
        let q = try #require(solved.result.document.components.first { $0.typeID == "npn_bjt" })
        #expect(q.doubleProperty("beta", default: 0) == 200)
        let collector = try #require(AnalysisProbe.net("c").voltage(in: solved.snapshot, document: solved.result.document))
        // 10 µA of base current times a gain of 200 drops 2 V.
        #expect(abs(collector - 8) < 0.1)
    }

    @Test func earlyVoltageRaisesCollectorCurrent() throws {
        func collector(_ vaf: String) throws -> Double {
            try volts("* q\nV1 vcc 0 10\nRB vcc b 930k\nRC vcc c 1k\nQ1 c b 0 QN\n.model QN NPN(IS=1e-14 BF=200 \(vaf))", "c")
        }
        #expect(try collector("VAF=50") < collector("") - 0.2)
    }

    @Test func pnpModel() throws {
        try expectVolts("""
        * pnp follower
        V1 vcc 0 10
        V2 b 0 5
        RE vcc e 1k
        Q1 0 b e QP
        .model QP PNP(BF=100)
        """, "e", 5.81, within: 0.05)
    }

    @Test func mosfetModelThresholdAndTransconductance() throws {
        // Saturated: ½ · 2 mA/V² · (3 − 1)² = 4 mA through 1 kΩ.
        try expectVolts("""
        * nmos
        V1 vdd 0 10
        V2 g 0 3
        RD vdd d 1k
        M1 d g 0 0 NM W=2u L=1u
        .model NM NMOS(VTO=1 KP=1m)
        """, "d", 6, within: 0.05)
    }

    @Test func jfetModel() throws {
        // Idss = β·Vto² = 4 mA at zero gate voltage.
        try expectVolts("* j\nV1 vdd 0 10\nRD vdd d 1k\nJ1 d 0 0 JN\n.model JN NJF(VTO=-2 BETA=1m)", "d", 6, within: 0.1)
    }

    @Test func modelsInsideASubcircuitAreLocal() throws {
        try expectVolts("""
        * local model
        .subckt clamp k
        D1 k 0 DL
        .model DL D(BV=50 IS=1e-14)
        .ends
        V1 a 0 5
        R1 a k 1k
        X1 k clamp
        """, "k", 0.69, within: 0.1)
    }

    @Test func rejectsAMissingModel() {
        #expect(errors("* q\nD1 a 0 NOPE\nV1 a 0 1").contains("NOPE"))
    }

    /// A single pole op-amp macromodel in the style vendors publish.
    private static let macromodel = """
    * OPAMP1 macromodel  inputs: non-inverting inverting, supplies, output
    .SUBCKT OPAMP1 inp inn vcc vee out PARAMS: gain=100k gbw=1meg
    .PARAM rp=1k
    RIN inp inn 2meg
    G1 0 pole inp inn {1/rp}
    R1 pole 0 {rp*gain}
    C1 pole 0 {gain/(2*pi*gbw*rp*gain)}
    E1 buf 0 VALUE={limit(V(pole), V(vee)+1.5, V(vcc)-1.5)}
    ROUT buf out 75
    .ENDS OPAMP1
    """

    @Test func realOpAmpMacromodelAmplifies() throws {
        let netlist = Self.macromodel + """

        V1 vcc 0 12
        V2 vee 0 -12
        VIN in 0 0.5
        X1 in fb vcc vee out OPAMP1
        RF out fb 9k
        RG fb 0 1k
        RL out 0 10k
        """
        try expectVolts(netlist, "out", 5, within: 0.01)
    }

    @Test func realOpAmpMacromodelClipsAtTheRail() throws {
        let netlist = Self.macromodel + """

        V1 vcc 0 9
        V2 vee 0 -9
        VIN in 0 3
        X1 in fb vcc vee out OPAMP1
        RF out fb 9k
        RG fb 0 1k
        """
        let value = try volts(netlist, "out")
        #expect(value > 7 && value <= 7.5)
    }

    @Test func realOpAmpMacromodelHasAPole() throws {
        let netlist = Self.macromodel + """

        V1 vcc 0 12
        V2 vee 0 -12
        VIN in 0 SIN(0 0.01 1k)
        X1 in fb vcc vee out OPAMP1
        RF out fb 9k
        RG fb 0 1k
        RL out 0 10k
        """
        let result = SPICESubcircuitEngine.importNetlist(netlist)
        let document = result.document
        let source = try #require(document.components.first { $0.label == "VIN" })
        let load = try #require(document.components.first { $0.label == "RL" })
        let sweep = CircuitAnalyzer.runFrequencySweep(
            document: document, sourceComponentID: source.id, startHz: 100, endHz: 10_000_000,
            pointsPerDecade: 10, probeComponentID: load.id
        )
        // Gain of 10 with a 1 MHz gain-bandwidth product rolls off near 100 kHz.
        #expect(abs((sweep.points.first?.gainDB ?? 0) - 20) < 0.3)
        let cutoff = try #require(sweep.cutoffHz)
        #expect(cutoff > 70_000 && cutoff < 140_000)
    }

    @Test func importsAVendorLibraryAsACustomIC() throws {
        let library = SPICESubcircuitEngine.parse(Self.macromodel)
        #expect(library.subcircuits["opamp1"]?.ports == ["inp", "inn", "vcc", "vee", "out"])
        let made = try SPICESubcircuitEngine.makeDefinition(named: "OPAMP1", from: library)
        #expect(made.definition.pinMappings.map(\.externalLabel) == ["inp", "inn", "vcc", "vee", "out"])

        let supply = ComponentInstance(typeID: "dc_voltage_source", label: "V1", position: GridPoint(x: 0, y: 0), properties: ["voltage": .double(12)])
        let input = ComponentInstance(typeID: "dc_voltage_source", label: "V2", position: GridPoint(x: 20, y: 0), properties: ["voltage": .double(2)])
        let chip = ComponentInstance(typeID: made.definition.typeID, label: "U1", position: GridPoint(x: 40, y: 0))
        let ground = ComponentInstance(typeID: "ground", label: "G", position: GridPoint(x: 60, y: 0))
        func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
            Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
        }
        let document = CircuitDocument(
            components: [supply, input, chip, ground],
            wires: [
                wire(supply, "neg", ground, "gnd"), wire(input, "neg", ground, "gnd"), wire(chip, "p4", ground, "gnd"),
                wire(supply, "pos", chip, "p3"), wire(input, "pos", chip, "p1"), wire(chip, "p2", chip, "p5")
            ],
            subcircuits: made.definitions
        )
        let snapshot = CircuitSimulator().solveDC(document: document)
        let output = try #require(snapshot.componentTelemetry[chip.id]?.pinVoltages["p5"])
        #expect(abs(output - 2) < 0.01)

        // The definition survives a round trip through the document format.
        let decoded = try CircuitDocument.decodeJSON(document.encodeJSON())
        #expect(decoded == document)
    }

    @Test func instanceParametersMakeSeparateDefinitions() throws {
        let result = SPICESubcircuitEngine.importNetlist("""
        * two sizes
        .subckt load a params: r=1k
        R1 a 0 {r}
        .ends
        V1 a 0 1
        X1 a load
        X2 a load r=2k
        X3 a load r=2k
        """)
        #expect(result.document.subcircuits.count == 2)
    }

    @Test func pulseSourcesStepInTime() throws {
        let result = SPICESubcircuitEngine.importNetlist("* p\nV1 out 0 PULSE(0 5 1m 1u 1u 1m 4m)\nR1 out 0 1k")
        let simulator = CircuitSimulator()
        func level(after dt: Double) throws -> Double {
            let snapshot = simulator.step(document: result.document, dt: dt)
            return try #require(AnalysisProbe.net("out").voltage(in: snapshot, document: result.document))
        }
        #expect(abs(try level(after: 0.5e-3)) < 0.01)
        #expect(abs(try level(after: 1e-3) - 5) < 0.01)
        #expect(abs(try level(after: 1e-3)) < 0.01)
    }

    @Test func piecewiseLinearSourceInterpolates() {
        #expect(SPICESourceModel.level("pwl", [0, 0, 1, 10, 2, 0], at: 0.5) == 5)
        #expect(SPICESourceModel.level("pwl", [0, 0, 1, 10, 2, 0], at: 5) == 0)
    }

    @Test func continuationLinesAndCommentsAreHandled() throws {
        try expectVolts("""
        * comment
        V1 in 0 ; trailing comment
        + DC 4
        R1 in out
        + 1k $ another
        R2 out 0 1k
        """, "out", 2)
    }

    @Test func unsupportedElementsWarnButImport() {
        let result = SPICESubcircuitEngine.importNetlist("* w\nV1 a 0 1\nR1 a 0 1k\nS1 a 0 a 0 sw")
        #expect(!result.hasErrors)
        #expect(result.diagnostics.contains { $0.message.contains("unsupported") })
    }

    @Test func primitivesStayOutOfTheLibrary() {
        #expect(ComponentCatalog.shared.descriptor(for: SPICEPrimitives.behavioralTypeID) == nil)
        #expect(CircuitDocument().descriptor(for: SPICEPrimitives.behavioralTypeID) != nil)
    }
}

@Suite struct SPICEImportRegressionTests {
    private let divider = """
    * divider
    .subckt div in out params: top=1k bottom=1k
    R1 in out {top}
    R2 out 0 {bottom}
    .ends
    """

    @Test func repeatedCallsGiveDistinctDefinitionIDs() throws {
        let library = SPICESubcircuitEngine.parse(divider)
        let first = try SPICESubcircuitEngine.makeDefinition(named: "div", parameters: ["top": 1_000], from: library)
        let second = try SPICESubcircuitEngine.makeDefinition(named: "div", parameters: ["top": 3_000], from: library)
        #expect(first.definition.typeID != second.definition.typeID)

        var document = CircuitDocument()
        document.subcircuits = first.definitions + second.definitions
        #expect(Set(document.subcircuits.map(\.typeID)).count == 2)
    }

    @Test(arguments: [
        "V={cgain*V(in)}",
        "V={c1*V(in)}",
        "V={V(in) > 0 ? 1 : cgain}",
    ])
    func undefinedNamesStartingWithCAreReported(_ source: String) {
        let result = SPICESubcircuitEngine.importNetlist("* b\nV1 in 0 1\nB1 out 0 \(source)\nR1 out 0 1k")
        #expect(result.hasErrors)
        #expect(result.diagnostics.contains { $0.message.contains("is not defined") })
    }

    @Test func definedNamesStartingWithCStillWork() throws {
        try expectVolts("* b\n.param cgain=3\nV1 in 0 2\nB1 out 0 V={cgain*V(in)}\nR1 out 0 1k", "out", 6)
    }
}

@Suite struct SPICEFileLoadingTests {
    @Test func aLibraryOfSubcircuitsBecomesParts() {
        let contents = SPICESubcircuitEngine.load("""
        * vendor library
        .subckt buf in out
        E1 out 0 in 0 1
        .ends
        """)
        guard case .parts(let definitions, _) = contents else {
            Issue.record("expected parts")
            return
        }
        #expect(definitions.map(\.name) == ["buf"])
    }

    @Test func loneModelCardsBecomeParts() {
        let contents = SPICESubcircuitEngine.load("""
        .model D1N4148 D(IS=2.5n N=1.75 RS=0.6)
        .model Q2N2222 NPN(IS=14f BF=200)
        .model M2N7000 NMOS(VTO=2 KP=0.1)
        .model J2N5457 NJF(VTO=-2 BETA=1m)
        """)
        guard case .parts(let definitions, let warnings) = contents else {
            Issue.record("expected parts")
            return
        }
        #expect(warnings.isEmpty)
        #expect(definitions.count == 4)
        #expect(definitions.map(\.pinMappings.count).sorted() == [2, 3, 3, 3])
    }

    @Test func netlistsStillBecomeCircuits() {
        for netlist in ["* plain\nV1 a 0 5\nR1 a 0 1k", "* calls\n.subckt l a\nR1 a 0 1k\n.ends\nV1 a 0 5\nX1 a l"] {
            guard case .circuit = SPICESubcircuitEngine.load(netlist) else {
                Issue.record("expected a circuit from \(netlist)")
                continue
            }
        }
    }

    @Test func anEmptyFileImportsNothing() {
        guard case .nothing = SPICESubcircuitEngine.load("* nothing here") else {
            Issue.record("expected nothing")
            return
        }
    }
}
