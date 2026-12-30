import CircuitCore
import Foundation
import Testing
@testable import CircuitEngine

struct EquationEvaluatorTests {
    private struct Values: EquationContext {
        var nets: [String: Double] = [:]
        var currents: [String: Double] = [:]
        var powers: [String: Double] = [:]
        func voltage(net: String) -> Double? { nets[net] }
        func current(part: String) -> Double? { currents[part] }
        func power(part: String) -> Double? { powers[part] }
    }

    private let values = Values(
        nets: ["OUT": 2.5, "IN": 5, "V+": 9, "-5V": -5, "N(1)": 1, "ZERO": 0],
        currents: ["R1": 0.002], powers: ["R1": 0.01]
    )

    private func value(_ expression: String) throws -> Double {
        try EquationEvaluator.evaluate(expression, context: values).get()
    }

    private func error(_ expression: String) -> EquationError? {
        if case .failure(let error) = EquationEvaluator.evaluate(expression, context: values) { return error }
        return nil
    }

    @Test(arguments: [
        ("1 + 2 * 3", 7.0), ("(1 + 2) * 3", 9), ("10 - 4 - 3", 3), ("24 / 4 / 2", 3),
        ("2 ^ 3 ^ 2", 512), ("-2 ^ 2", -4), ("(-2) ^ 2", 4), ("2 ^ -1", 0.5), ("2 * -3", -6),
        ("--4", 4), ("+4", 4), ("1.5e3 + .5", 1500.5), ("2E-3 * 1000", 2), (" 6 × 7 ÷ 2 ", 21),
    ])
    func arithmeticPrecedence(expression: String, expected: Double) throws {
        #expect(abs(try value(expression) - expected) < 1e-9, "\(expression)")
    }

    @Test(arguments: [
        ("abs(-3)", 3.0), ("sqrt(16)", 4), ("log10(1000)", 3), ("ln(1)", 0), ("sin(0)", 0), ("cos(0)", 1),
        ("db(10)", 20), ("db(-0.1)", -20), ("SQRT(abs(-4)) + 1", 3), ("20*log10(V(OUT)/V(IN))", -6.020599913279624),
    ])
    func functions(expression: String, expected: Double) throws {
        #expect(abs(try value(expression) - expected) < 1e-9, "\(expression)")
    }

    @Test func variables() throws {
        #expect(try value("V(OUT) / V(IN)") == 0.5)
        #expect(try value("I(R1) * 1000") == 2)
        #expect(try value("P( R1 ) * 1000") == 10)
        // Names are taken verbatim, so signs and brackets in them survive.
        #expect(try value("V(V+) + V(-5V)") == 4)
        #expect(try value("V(N(1))") == 1)
        #expect(error("V(NOPE)") == .unknownNet("NOPE"))
        #expect(error("I(R9)") == .unknownPart("R9"))
        #expect(error("P(R9)") == .unknownPart("R9"))
    }

    @Test func divisionByZeroAndDomainErrors() {
        #expect(error("1 / 0") == .divisionByZero)
        #expect(error("V(OUT) / V(ZERO)") == .divisionByZero)
        #expect(error("0 ^ -1") == .divisionByZero)
        #expect(error("sqrt(-1)") == .domain("sqrt of a negative number"))
        #expect(error("log10(0)") == .domain("log10 of zero or less"))
        #expect(error("ln(-2)") == .domain("ln of zero or less"))
        #expect(error("db(0)") == .domain("dB of zero"))
        #expect(error("10 ^ 1000") == .notFinite)
        #expect(error("(-8) ^ 0.5") == .notFinite)
    }

    @Test(arguments: ["1 +", "(1 + 2", "1 2", ")", "2 *** 3", "foo(1)", "v(OUT)", "abs 1", "V()", "V(OUT", "1..2", "$", "3 = 3"])
    func malformedExpressions(expression: String) {
        #expect(error(expression) != nil, "\(expression)")
        #expect(error(expression)?.message.isEmpty == false)
    }

    @Test func limits() {
        #expect(error("") == .empty)
        #expect(error("   ") == .empty)
        #expect(error(String(repeating: "(", count: 200) + "1") == .tooDeep)
        #expect(error(String(repeating: "-", count: 200) + "1") == .tooDeep)
        #expect(error(String(repeating: "1+", count: 400) + "1") == .tooLong)
    }

    @Test func labelDetection() {
        #expect(EquationEvaluator.expression(inLabel: " = V(OUT) * 2 ") == "V(OUT) * 2")
        #expect(EquationEvaluator.expression(inLabel: "Vout = 5V") == nil)
    }

    @Test func contextResolvesNetLabelsAndParts() throws {
        var resistor = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 0, y: 0))
        resistor.properties = ComponentCatalog.shared.descriptor(for: "resistor")!.defaultPropertyMap
        let position = GridPoint(x: 40, y: 40)
        let document = CircuitDocument(
            components: [resistor], netLabels: [NetLabel(name: "Out", position: position)]
        )
        let snapshot = SimulationSnapshot(
            nodeVoltages: [position: 3.3],
            componentTelemetry: [resistor.id: ComponentTelemetry(current: 0.01, power: 0.1)]
        )
        let context = CircuitEquationContext(
            document: document, nets: CircuitSimulator.electricalNets(document: document), snapshot: snapshot
        )
        #expect(context.voltage(net: "OUT") == 3.3)
        #expect(context.voltage(net: "gnd") == 0)
        #expect(context.current(part: "r1") == 0.01)
        #expect(context.power(part: "R1") == 0.1)
        #expect(context.voltage(net: "missing") == nil)
    }
}
