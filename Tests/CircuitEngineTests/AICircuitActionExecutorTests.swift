import CircuitCore
import CircuitEngine
import Foundation
import Testing
@testable import BreadboardStudioApp

private func reply(_ actions: String, prose: String = "Built it.") -> String {
    "\(prose)\n\n```breadboard-actions\n\(actions)\n```"
}

/// A small DC circuit for new parts to go underneath.
private func existingDocument() -> CircuitDocument {
    CircuitDocument(components: [
        ComponentInstance(typeID: "dc_voltage_source", label: "V1", position: GridPoint(x: 2, y: 4)),
        ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 12, y: 4),
                          properties: ["resistance": .double(1000)])
    ])
}

/// Full-bridge rectifier: seven parts, six wires, with the DC rails joined by net labels.
private let bridge = """
[
  {"op":"add_component","ref":"VAC","typeID":"ac_source","x":4,"y":24,"properties":{"amplitude":12,"frequency":50}},
  {"op":"add_component","ref":"D1","typeID":"1N4007","x":14,"y":22},
  {"op":"add_component","ref":"D2","typeID":"diode","x":14,"y":28},
  {"op":"add_component","ref":"D3","typeID":"diode","x":24,"y":22},
  {"op":"add_component","ref":"D4","typeID":"diode","x":24,"y":28},
  {"op":"add_component","ref":"C1","typeID":"capacitor_electrolytic","x":34,"y":24,"properties":{"value":"470u"}},
  {"op":"add_component","ref":"R9","typeID":"resistor","x":44,"y":24,"properties":{"resistance":"1k"}},
  {"op":"add_wire","fromRef":"VAC","fromPin":"+","toRef":"D1","toPin":"anode"},
  {"op":"add_wire","fromRef":"D1","fromPin":"A","toRef":"D3","toPin":"cathode"},
  {"op":"add_wire","fromRef":"VAC","fromPin":"-","toRef":"D2","toPin":"anode"},
  {"op":"add_wire","fromRef":"D2","fromPin":"1","toRef":"D4","toPin":"K"},
  {"op":"add_wire","fromRef":"D1","fromPin":"cathode","toRef":"D2","toPin":"cathode"},
  {"op":"add_wire","fromRef":"D3","fromPin":"anode","toRef":"D4","toPin":"anode"},
  {"op":"add_net_label","name":"VOUT","ref":"D1","pin":"cathode"},
  {"op":"add_net_label","name":"VOUT","ref":"C1","pin":"+"},
  {"op":"add_net_label","name":"VOUT","ref":"R9","pin":"1"},
  {"op":"add_net_label","name":"GND","style":"powerPort","ref":"D3","pin":"anode"},
  {"op":"add_net_label","name":"GND","ref":"C1","pin":"-"},
  {"op":"add_net_label","name":"GND","ref":"R9","pin":"2"},
]
"""

@Suite struct AICircuitActionExecutorTests {
    @Test func buildsAFullBridgeRectifierUnderTheExistingCircuit() throws {
        let before = existingDocument()
        let floor = try #require(AICircuitActionExecutor.bounds(of: before)).maxY
        let result = try #require(AICircuitActionExecutor().apply(reply: reply(bridge), to: before))
        let document = result.document

        #expect(result.report.errors == [])
        #expect(result.report.summary == "+7 parts, +6 wires, +6 net labels")
        let added = document.components.dropFirst(before.components.count)
        #expect(added.map(\.label) == ["VAC", "D1", "D2", "D3", "D4", "C1", "R9"])
        #expect(added.allSatisfy { $0.position.y > floor })
        #expect(added.first?.typeID == "function_generator")
        #expect(document.components.first { $0.label == "D1" }?.typeID == "diode")
        #expect(document.components.first { $0.label == "C1" }?.properties["capacitance"] == .double(0.00047))
        #expect(document.components.first { $0.label == "R9" }?.properties["resistance"] == .double(1000))
        #expect(document.wires.count == 6)
        #expect(document.wires.allSatisfy {
            document.worldPosition(for: $0.start) != nil && document.worldPosition(for: $0.end) != nil
        })

        // Four nets: two AC inputs and the two DC rails, plus the untouched parts' pins.
        func pin(_ label: String, _ id: String) throws -> GridPoint {
            let part = try #require(document.components.first { $0.label == label })
            return try #require(document.worldPosition(for: .componentPin(componentID: part.id, pinID: id)))
        }

        let simulator = CircuitSimulator()
        var snapshot = simulator.step(document: document, dt: 0.0005)
        for _ in 0..<400 {
            snapshot = simulator.step(document: document, dt: 0.0005)
            #expect(snapshot.isConverged)
        }
        #expect(!snapshot.diagnostics.contains { $0.severity == .error })
        let output = try #require(snapshot.nodeVoltages[pin("R9", "a")])
        let ground = try #require(snapshot.nodeVoltages[pin("R9", "b")])
        // 12 V peak less two diode drops, held up by the capacitor.
        #expect(output - ground > 8 && output - ground < 11.5)
    }

    @Test func resolvesPartAndPinAliases() throws {
        let document = CircuitDocument()
        for (name, type) in [("1N4007", "diode"), ("1n4148", "diode"), ("AC_Voltage_Source", "function_generator"),
                             ("GND", "ground"), ("Electrolytic Capacitor", "capacitor_electrolytic"), ("LED", "led_red")] {
            #expect(AICircuitActionExecutor.resolveType(name, in: document)?.typeID == type, "\(name)")
        }
        let diode = try #require(document.descriptor(for: "diode"))
        for name in ["anode", "A", "+", "1"] {
            #expect(AICircuitActionExecutor.resolvePin(name, of: diode)?.id == "anode", "\(name)")
        }
        for name in ["cathode", "K", "-", "−", "2"] {
            #expect(AICircuitActionExecutor.resolvePin(name, of: diode)?.id == "cathode", "\(name)")
        }
        let resistor = try #require(document.descriptor(for: "resistor"))
        #expect(AICircuitActionExecutor.resolvePin("a", of: resistor)?.id == "a")
        #expect(AICircuitActionExecutor.resolvePin("anode", of: resistor) == nil)
        #expect(AICircuitActionExecutor.resolvePin("9", of: resistor) == nil)
    }

    @Test func reportsBadActionsAndAppliesTheRest() throws {
        let actions = """
        [{"op":"add_component","ref":"X","typeID":"flux_capacitor"},
         {"op":"add_component","ref":"R1","typeID":"resistor"},
         {"op":"add_wire","fromRef":"R1","fromPin":"gate","toRef":"V1","toPin":"+"},
         {"op":"add_wire","fromRef":"X","fromPin":"1","toRef":"V1","toPin":"+"},
         {"op":"explode"}, 7,
         {"op":"add_component","typeID":"diode","x":1e300,"y":0},
         {"op":"update_component","ref":"V1","properties":{"voltage":9}},
         {"op":"delete_component","ref":"nobody"}]
        """
        let result = try #require(AICircuitActionExecutor().apply(reply: reply(actions), to: existingDocument()))
        #expect(result.report.componentsAdded == 1)
        #expect(result.report.componentsUpdated == 1)
        #expect(result.report.errors.count == 7)
        #expect(result.report.errors.first?.contains("flux_capacitor") == true)
        // The ref was taken by an existing part, so the new one got the next free label.
        #expect(result.document.components.map(\.label) == ["V1", "R1", "R2"])
    }

    @Test func deletesAndSplitsReplies() throws {
        var document = existingDocument()
        document.wires = [Wire(start: .componentPin(componentID: document.components[0].id, pinID: "pos"),
                               end: .componentPin(componentID: document.components[1].id, pinID: "a"))]
        let result = try #require(AICircuitActionExecutor().apply(
            reply: reply(#"{"actions":[{"op":"delete_component","ref":"R1"}]}"#), to: document))
        #expect(result.report.summary == "−1 part, −1 wire")

        #expect(AICircuitActionExecutor().apply(reply: "Just an answer.\n```json\n[]\n```", to: document) == nil)
        #expect(AICircuitActionExecutor.split(reply("[]", prose: "Done!")).text == "Done!")
        let cut = try #require(AICircuitActionExecutor().apply(reply: "Here:\n```breadboard-actions\n[{", to: document))
        #expect(cut.document == document)
        #expect(cut.report.errors.count == 1)
        let garbage = try #require(AICircuitActionExecutor().apply(reply: reply("not json"), to: document))
        #expect(garbage.document == document)
        #expect(garbage.report.errors.count == 1)
    }

    @Test func promptTellsTheModelItCanEdit() {
        let system = AIChatClient.system(circuitContext: "R1", document: CircuitDocument(), usesMCP: false)
        #expect(system.contains("YOU CAN AND MUST DIRECTLY EDIT"))
        #expect(!system.contains("cannot edit the circuit yourself"))
        for type in ["function_generator(pos,neg)", "diode(anode,cathode)", "capacitor_electrolytic(pos,neg)", "ground(gnd)"] {
            #expect(system.contains(type))
        }
        #expect(!system.contains("mcp__breadboard__"))
        #expect(AIChatClient.system(circuitContext: nil, document: CircuitDocument(), usesMCP: true)
            .contains("mcp__breadboard__"))
    }

    @Test func claudeGetsTheMCPServerWhenThereIsOne() throws {
        let stage = try AIStagingDirectory()
        defer { stage.remove() }
        let config = try AIMCPServer(executable: "/x/BreadboardStudioMCP", port: 1234).writeConfig(in: stage.url)
        let json = try JSONValue.parse(Data(contentsOf: config))
        let server = json["mcpServers"]?["breadboard"]
        #expect(server?["command"]?.stringValue == "/x/BreadboardStudioMCP")
        #expect(server?["env"]?["BREADBOARD_STUDIO_MCP_PORT"]?.stringValue == "1234")
        let command = try CLIInvocation(provider: .claudeCode, model: "", system: "S",
                                        messages: [AIMessage(role: .user, text: "hi")], files: [],
                                        directory: stage.url, mcpConfig: config)
        #expect(command.arguments.contains("--mcp-config"))
        #expect(command.arguments.contains("mcp__breadboard__*"))
        #expect(command.arguments.contains("--strict-mcp-config"))
        // Safe mode would silently drop the server.
        #expect(!command.arguments.contains("--safe-mode"))
    }
}

@MainActor
@Suite struct AIEditTransactionTests {
    private func makeViewModel() -> StudioViewModel {
        let name = "BreadboardStudio.AIEditTransactionTests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = StudioSettings(defaults: defaults)
        settings.showToasts = false
        return StudioViewModel(settings: settings, document: existingDocument())
    }

    @Test func wholeReplyUndoesAsOneStep() throws {
        let viewModel = makeViewModel()
        let before = viewModel.document
        viewModel.beginAIRequest()
        let outcome = try #require(viewModel.finishAIRequest(reply: reply(bridge)))
        #expect(outcome.report.componentsAdded == 7)
        #expect(viewModel.document == outcome.result)
        viewModel.undo()
        #expect(viewModel.document == before)
        #expect(!viewModel.canUndo)
    }

    @Test func toolEditsAndReplyActionsUndoTogether() throws {
        let viewModel = makeViewModel()
        let before = viewModel.document
        let router = MCPBridgeRouter(viewModel: viewModel)
        viewModel.beginAIRequest()
        _ = try router.call("add_component", ["typeID": "diode"])
        _ = try router.call("add_component", ["typeID": "resistor"])
        let outcome = try #require(viewModel.finishAIRequest(
            reply: reply(#"[{"op":"add_component","typeID":"ground"}]"#)))
        #expect(outcome.report.componentsAdded == 3)
        viewModel.undo()
        #expect(viewModel.document == before)
    }

    @Test func userEditsDuringARequestKeepTheirOwnUndoStep() throws {
        let viewModel = makeViewModel()
        viewModel.beginAIRequest()
        viewModel.addComponent(typeID: "inductor", at: GridPoint(x: 40, y: 4))
        let mine = viewModel.document
        _ = viewModel.finishAIRequest(reply: reply(#"[{"op":"add_component","typeID":"diode"}]"#))
        viewModel.undo()
        #expect(viewModel.document == mine)
        #expect(viewModel.canUndo)
    }

    @Test func aPlainAnswerChangesNothing() {
        let viewModel = makeViewModel()
        viewModel.beginAIRequest()
        #expect(viewModel.finishAIRequest(reply: "Ohm's law is V = IR.") == nil)
        #expect(!viewModel.canUndo)
    }
}
