import CircuitCore
import CircuitEngine
import Foundation
import Testing

private func reply(_ actions: String, prose: String = "Built it.") -> String {
    "\(prose)\n\n```breadboard-actions\n\(actions)\n```"
}

private func existing() -> CircuitDocument {
    CircuitDocument(components: [
        ComponentInstance(typeID: "dc_voltage_source", label: "V1", position: GridPoint(x: 2, y: 4)),
        ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 12, y: 4), properties: ["resistance": .double(1_000)])
    ])
}

private func apply(_ actions: String, to document: CircuitDocument = existing()) throws -> (document: CircuitDocument, report: AICircuitActionReport) {
    try #require(AICircuitActionExecutor().apply(reply: reply(actions), to: document))
}

private let bridgeActions = """
[
  {"op":"add_component","ref":"VAC","typeID":"function_generator","x":4,"y":30,"properties":{"amplitude":12,"frequency":50}},
  {"op":"add_component","ref":"D1","typeID":"diode","x":20,"y":30},
  {"op":"add_component","ref":"D2","typeID":"diode","x":20,"y":38},
  {"op":"add_component","ref":"D3","typeID":"diode","x":32,"y":30},
  {"op":"add_component","ref":"D4","typeID":"diode","x":32,"y":38},
  {"op":"add_component","ref":"RL","typeID":"resistor","x":44,"y":30,"properties":{"resistance":"1k"}},
  {"op":"add_component","ref":"G","typeID":"ground","x":44,"y":44},
  {"op":"add_wire","fromRef":"VAC","fromPin":"pos","toRef":"D1","toPin":"anode"},
  {"op":"add_wire","fromRef":"VAC","fromPin":"pos","toRef":"D3","toPin":"cathode"},
  {"op":"add_wire","fromRef":"VAC","fromPin":"neg","toRef":"D2","toPin":"anode"},
  {"op":"add_wire","fromRef":"VAC","fromPin":"neg","toRef":"D4","toPin":"cathode"},
  {"op":"add_wire","fromRef":"D1","fromPin":"cathode","toRef":"D2","toPin":"cathode"},
  {"op":"add_wire","fromRef":"D2","fromPin":"cathode","toRef":"RL","toPin":"a"},
  {"op":"add_wire","fromRef":"D3","fromPin":"anode","toRef":"D4","toPin":"anode"},
  {"op":"add_wire","fromRef":"D4","fromPin":"anode","toRef":"RL","toPin":"b"},
  {"op":"add_wire","fromRef":"RL","fromPin":"b","toRef":"G","toPin":"gnd"}
]
"""

@Suite("QA: assistant actions")
struct QAAssistantActionTests {
    @Test func buildsAWorkingBridgeRectifierBelowTheExistingCircuit() throws {
        let before = existing()
        let result = try apply(bridgeActions, to: before)
        #expect(result.report.errors.isEmpty, "\(result.report.errors)")
        #expect(result.report.componentsAdded == 7)
        #expect(result.report.wiresAdded == 9)
        let floor = try #require(AICircuitActionExecutor.bounds(of: before)).maxY
        let added = result.document.components.filter { part in !before.components.contains { $0.id == part.id } }
        #expect(added.allSatisfy { $0.position.y > floor })
        let load = try #require(added.first { $0.typeID == "resistor" })
        let simulator = CircuitSimulator()
        let values = (0..<400).map { _ in
            simulator.step(document: result.document, dt: 0.0001).componentTelemetry[load.id]?.voltageDrop ?? 0
        }
        #expect(values.max()! > 9, "the rectifier it built does not rectify")
        #expect(values.min()! > -0.5)
    }

    @Test(arguments: qaAllTypeIDs)
    func everyPartCanBeAskedForByItsDisplayName(typeID: String) throws {
        let descriptor = try #require(ComponentCatalog.shared.descriptor(for: typeID))
        let found = AICircuitActionExecutor.resolveType(descriptor.displayName, in: CircuitDocument())
        if typeID == "sensor_hall" {
            withKnownIssue("BUG: two parts share the display name \(descriptor.displayName), so one cannot be asked for by name") {
                #expect(found?.typeID == typeID)
            }
        } else {
            #expect(found?.displayName == descriptor.displayName)
        }
    }

    @Test(arguments: [("LED", "led_red"), ("555", "timer_555"), ("NE555", "timer_555"), ("1N4148", "diode"), ("opamp", "op_amp"), ("2N2222", "npn_bjt"), ("GND", "ground"), ("ac source", "function_generator"), ("Pot", "potentiometer"), ("7805", "regulator_lm7805")])
    func commonNamesResolve(row: (String, String)) {
        #expect(AICircuitActionExecutor.resolveType(row.0, in: CircuitDocument())?.typeID == row.1)
    }

    @Test(arguments: ["", "   ", "flux capacitor", "resistorr", "💥"])
    func unknownPartIsReportedAndSkipped(name: String) throws {
        let result = try apply("[{\"op\":\"add_component\",\"ref\":\"X\",\"typeID\":\"\(name)\"}]")
        #expect(result.document.components.count == 2)
        #expect(!result.report.errors.isEmpty)
    }

    @Test(arguments: [
        #"[{"op":"add_wire","fromRef":"R1","fromPin":"zz","toRef":"V1","toPin":"pos"}]"#,
        #"[{"op":"add_wire","fromRef":"R9","fromPin":"a","toRef":"V1","toPin":"pos"}]"#,
        #"[{"op":"delete_component","ref":"Q7"}]"#,
        #"[{"op":"update_component","ref":"Q7"}]"#,
        #"[{"op":"format_disk"}]"#,
        #"[{}]"#,
        #"[42]"#,
        #"[{"op":"add_component","ref":"X","typeID":"resistor","x":1e99,"y":0}]"#,
        #"[{"op":"add_component","ref":"X","typeID":"resistor","rotation":17}]"#,
        "[{",
        "not json",
        "{\"op\":\"add_component\"}"
    ])
    func badActionIsReportedAndChangesNothing(actions: String) throws {
        let before = existing()
        let result = try apply(actions, to: before)
        #expect(!result.report.errors.isEmpty, "silently accepted \(actions)")
        #expect(result.document.components == before.components)
        #expect(result.document.wires == before.wires)
    }

    @Test(arguments: [("4.7k", 4_700.0), ("1Meg", 1e6), ("220", 220), ("10K", 10_000)])
    func updatingAValueAcceptsEngineeringNotation(row: (String, Double)) throws {
        let result = try apply("[{\"op\":\"update_component\",\"ref\":\"R1\",\"properties\":{\"resistance\":\"\(row.0)\"}}]")
        #expect(result.report.errors.isEmpty, "\(result.report.errors)")
        #expect(result.document.components.first { $0.label == "R1" }?.properties["resistance"] == .double(row.1))
    }

    @Test func deletingAPartRemovesItsWires() throws {
        var document = existing()
        document.wires = [Wire(start: .componentPin(componentID: document.components[0].id, pinID: "pos"), end: .componentPin(componentID: document.components[1].id, pinID: "a"))]
        let result = try apply(#"[{"op":"delete_component","ref":"R1"}]"#, to: document)
        #expect(result.document.components.map(\.label) == ["V1"])
        #expect(result.document.wires.isEmpty)
    }

    @Test func oneBadActionDoesNotLoseTheOthers() throws {
        let result = try apply(#"[{"op":"add_component","ref":"A","typeID":"nope"},{"op":"add_component","ref":"B","typeID":"resistor"}]"#)
        #expect(result.report.componentsAdded == 1)
        #expect(result.report.errors.count == 1)
    }

    @Test func cutOffReplyAppliesNothing() throws {
        let cut = "Sure.\n```breadboard-actions\n[{\"op\":\"add_component\",\"ref\":\"A\",\"typeID\":\"resistor\"}"
        let result = try #require(AICircuitActionExecutor().apply(reply: cut, to: existing()))
        #expect(result.document.components.count == 2)
        #expect(!result.report.errors.isEmpty)
    }

    @Test func plainAnswerChangesNothingAndActionsAreHidden() {
        #expect(AICircuitActionExecutor().apply(reply: "Ohm's law is V = IR.", to: existing()) == nil)
        let split = AICircuitActionExecutor.split(reply("[]", prose: "Here you go."))
        #expect(split.text == "Here you go.")
        #expect(split.blocks == ["[]"])
    }

    @Test func runawayReplyIsCapped() throws {
        let one = #"{"op":"add_component","typeID":"resistor","ref":"X"}"#
        let result = try apply("[" + Array(repeating: one, count: 800).joined(separator: ",") + "]")
        #expect(result.document.components.count <= 502)
        #expect(!result.report.errors.isEmpty)
    }

    @Test func addedPartsDoNotStackWhenTheModelOmitsPositions() throws {
        let one = (0..<8).map { "{\"op\":\"add_component\",\"ref\":\"N\($0)\",\"typeID\":\"resistor\"}" }
        let result = try apply("[\(one.joined(separator: ","))]")
        #expect(Set(result.document.components.map(\.position)).count == result.document.components.count)
    }
}
