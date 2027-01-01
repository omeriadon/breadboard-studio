import CircuitCore
import CircuitEngine
import Foundation
import Testing
@testable import BreadboardStudioApp
@testable import BreadboardStudioMCP

/// An MCP server wired straight to a live view model, as the app's local bridge does it.
@MainActor
struct QAMCPSession {
    let viewModel: StudioViewModel
    let server: MCPServer

    init(document: CircuitDocument = CircuitDocument()) {
        let model = StudioViewModel(settings: qaSettings(), document: document)
        let router = MCPBridgeRouter(viewModel: model)
        viewModel = model
        server = MCPServer(bridge: { method, params in
            try await MainActor.run {
                try router.call(method, params.objectValue ?? [:])
            }
        })
    }

    func raw(_ line: String) async throws -> JSONValue {
        let reply = try #require(await server.handle(line))
        #expect(!reply.contains("\n"))
        return try JSONValue.parse(Data(reply.utf8))
    }

    /// Calls a tool and returns its result object.
    func tool(_ name: String, _ arguments: JSONValue = [:]) async throws -> JSONValue {
        let request: JSONValue = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": ["name": .string(name), "arguments": arguments]
        ]
        let reply = try await raw(request.text)
        return reply["result"] ?? reply
    }

    /// Calls a tool that must succeed and parses its JSON text.
    func succeed(_ name: String, _ arguments: JSONValue = [:]) async throws -> JSONValue {
        let result = try await tool(name, arguments)
        let text = try #require(result["content"]?.arrayValue?.first?["text"]?.stringValue)
        try #require(result["isError"]?.boolValue != true, "\(name) failed: \(text)")
        return try JSONValue.parse(Data(text.utf8))
    }

    func fails(_ name: String, _ arguments: JSONValue) async throws -> Bool {
        let result = try await tool(name, arguments)
        return result["isError"]?.boolValue == true || result["error"] != nil
    }

    func add(_ typeID: String, x: Int, y: Int, _ properties: [String: JSONValue] = [:]) async throws -> String {
        let added = try await succeed("add_component", [
            "typeID": .string(typeID),
            "x": .int(x),
            "y": .int(y),
            "properties": .object(properties)
        ])
        return try #require(added["label"]?.stringValue)
    }

    func connect(_ from: String, _ fromPin: String, _ to: String, _ toPin: String) async throws {
        _ = try await succeed("connect_wire", [
            "start": ["type": "componentPin", "componentID": .string(from), "pinID": .string(fromPin)],
            "end": ["type": "componentPin", "componentID": .string(to), "pinID": .string(toPin)]
        ])
    }

    func voltageDrop(_ label: String) async throws -> Double {
        let state = try await succeed("get_circuit_state")
        let parts = try #require(state["telemetry"]?["components"]?.objectValue)
        let part = try #require(parts.values.first { $0["label"]?.stringValue == label })
        return try #require(part["voltageDrop"]?.doubleValue)
    }
}

@MainActor
func qaSettings() -> StudioSettings {
    let suite = "qa.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let store = SyncedSettingsStore(defaults: defaults, cloud: nil, observeSystemStore: false)
    return StudioSettings(defaults: defaults, syncedStore: store)
}

@MainActor
@Suite("QA: MCP protocol")
struct QAMCPProtocolTests {
    @Test(arguments: [
        "{", "}", "[1,2", "not json", "{\"jsonrpc\":\"2.0\",", "\u{7f}\u{1}"
    ])
    func unparseableLineIsAParseError(line: String) async throws {
        let reply = try await QAMCPSession().raw(line)
        #expect(reply["error"]?["code"] == -32700)
    }

    @Test(arguments: [
        "[]", "42", "\"text\"", "null", "{}", "{\"id\":1}", "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":5}"
    ])
    func wellFormedButInvalidRequestIsRejected(line: String) async throws {
        let reply = try await QAMCPSession().raw(line)
        #expect(reply["error"]?["code"] == -32600)
    }

    @Test(arguments: ["tools/nope", "resources/list", "prompts/list", "", "TOOLS/LIST"])
    func unknownMethodIsReported(method: String) async throws {
        let request: JSONValue = ["jsonrpc": "2.0", "id": 3, "method": .string(method)]
        let reply = try await QAMCPSession().raw(request.text)
        #expect(reply["error"]?["code"] == -32601)
        #expect(reply["id"] == 3)
    }

    @Test(arguments: ["", "rm", "ADD_COMPONENT", "add_component ", "../add_component"])
    func unknownToolNameIsRejected(name: String) async throws {
        let request: JSONValue = ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": .string(name)]]
        let reply = try await QAMCPSession().raw(request.text)
        #expect(reply["error"]?["code"] == -32602)
    }

    @Test(arguments: ["add_component", "connect_wire", "set_simulate_mode", "import_spice", "update_component"])
    func missingRequiredArgumentsAreAnErrorNotACrash(tool: String) async throws {
        let session = QAMCPSession()
        #expect(try await session.fails(tool, [:]))
        #expect(session.viewModel.document.components.isEmpty)
    }

    @Test(arguments: [
        ["typeID": "no_such_part"],
        ["typeID": "resistor", "x": 1],
        ["typeID": "resistor", "x": 1.5, "y": 2],
        ["typeID": "resistor", "x": 1_000_000, "y": 2],
        ["typeID": "resistor", "x": "left", "y": "top"],
        ["typeID": "resistor", "rotation": 45],
        ["typeID": "resistor", "properties": "330"],
        ["typeID": "resistor", "properties": ["resistance": "lots"]],
        ["typeID": "switch_spst", "properties": ["closed": 1]]
    ] as [JSONValue])
    func badPartArgumentsAreRejected(arguments: JSONValue) async throws {
        let session = QAMCPSession()
        #expect(try await session.fails("add_component", arguments), "accepted \(arguments.text)")
        #expect(session.viewModel.document.components.isEmpty)
    }

    @Test(arguments: [
        "00000000-0000-0000-0000-000000000000", "not-a-uuid", "R99", ""
    ])
    func unknownReferenceRemovesNothing(reference: String) async throws {
        let session = QAMCPSession()
        _ = try await session.add("resistor", x: 2, y: 2)
        #expect(try await session.fails("remove_items", ["componentIDs": ["R1", .string(reference)]]))
        #expect(session.viewModel.document.components.count == 1, "a partly bad batch must remove nothing")
    }

    @Test func wireToAMissingPinIsRejected() async throws {
        let session = QAMCPSession()
        let label = try await session.add("resistor", x: 2, y: 2)
        #expect(try await session.fails("connect_wire", [
            "start": ["type": "componentPin", "componentID": .string(label), "pinID": "a"],
            "end": ["type": "componentPin", "componentID": .string(label), "pinID": "z"]
        ]))
        #expect(session.viewModel.document.wires.isEmpty)
    }

    @Test func circularSubcircuitImportIsAnError() async throws {
        let session = QAMCPSession()
        let netlist = ".subckt loop a b\nX1 a b loop\n.ends\nX2 1 0 loop\n.end\n"
        #expect(try await session.fails("import_spice", ["netlist": .string(netlist), "discardUnsavedChanges": true]))
    }

    @Test func fiftyConcurrentRequestsAllAnswer() async throws {
        let session = QAMCPSession()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask {
                    _ = try await session.succeed("add_component", ["typeID": "resistor", "label": .string("Q\(index)")])
                }
            }
            try await group.waitForAll()
        }
        #expect(Set(session.viewModel.document.components.map(\.label)).count == 50)
    }

    @Test func everyToolHasADescriptionAndSchema() {
        for tool in MCPTool.all {
            #expect(!tool.description.isEmpty, "\(tool.name)")
            #expect(tool.json["inputSchema"]?["type"] == "object", "\(tool.name)")
        }
    }

    @Test(arguments: ["export_gerber", "undo", "run_analysis", "get_pcb_state"])
    func agentCanReachTheWholeApp(name: String) {
        #expect(MCPTool.all.contains { $0.name == name })
    }
}

@MainActor
@Suite("QA: MCP workflows")
struct QAMCPWorkflowTests {
    @Test(arguments: qaAllTypeIDs)
    func everyCatalogPartCanBePlacedAndRemoved(typeID: String) async throws {
        let session = QAMCPSession()
        let label = try await session.add(typeID, x: 4, y: 4)
        #expect(session.viewModel.document.components.map(\.typeID) == [typeID])
        _ = try await session.succeed("remove_items", ["componentIDs": [.string(label)]])
        #expect(session.viewModel.document.components.isEmpty)
    }

    private func divider() async throws -> QAMCPSession {
        let session = QAMCPSession()
        let source = try await session.add("dc_voltage_source", x: 0, y: 0, ["voltage": 12])
        let top = try await session.add("resistor", x: 20, y: 0, ["resistance": 1_000])
        let bottom = try await session.add("resistor", x: 40, y: 0, ["resistance": 1_000])
        let ground = try await session.add("ground", x: 0, y: 20)
        try await session.connect(source, "pos", top, "a")
        try await session.connect(top, "b", bottom, "a")
        try await session.connect(bottom, "b", source, "neg")
        try await session.connect(source, "neg", ground, "gnd")
        return session
    }

    @Test(arguments: [(1_000.0, 6.0), (3_000, 9), (500, 4)])
    func changingAResistorChangesTheReading(row: (Double, Double)) async throws {
        let session = try await divider()
        _ = try await session.succeed("set_simulate_mode", ["enabled": true])
        _ = try await session.succeed("update_component", ["label": "R2", "properties": ["resistance": .number(row.0)]])
        _ = try await session.succeed("set_simulate_mode", ["enabled": false])
        _ = try await session.succeed("set_simulate_mode", ["enabled": true])
        #expect(abs(try await session.voltageDrop("R2") - row.1) < 0.05)
    }

    @Test func undoStepsBackOneChangeAndSaysWhenThereIsNone() async throws {
        let session = QAMCPSession()
        #expect(try await session.fails("undo", [:]))
        _ = try await session.add("resistor", x: 2, y: 2)
        _ = try await session.succeed("undo")
        #expect(session.viewModel.document.components.isEmpty)
    }

    @Test func dcAndTransientAnalysisReadTheDividerWithoutChangingIt() async throws {
        let session = try await divider()
        let before = session.viewModel.document
        let direct = try await session.succeed("run_analysis", ["kind": "dc"])
        #expect(direct["telemetry"] != nil)
        let timed = try await session.succeed("run_analysis", ["kind": "transient", "probe": "R2", "duration": 0.01])
        let last = try #require(timed["samples"]?.arrayValue?.last)
        #expect(abs((last["voltage"]?.doubleValue ?? 0) - 6) < 0.05)
        #expect(session.viewModel.document == before)
    }

    @Test(arguments: ["", "sweep"])
    func anUnknownAnalysisIsRefused(kind: String) async throws {
        let session = try await divider()
        #expect(try await session.fails("run_analysis", ["kind": .string(kind)]))
    }

    @Test func gerbersNeedABoardAndThePCBCanBeRead() async throws {
        let session = QAMCPSession()
        #expect(try await session.fails("export_gerber", [:]))
        let state = try await session.succeed("get_pcb_state")
        #expect(state["boards"]?.arrayValue?.isEmpty == true)
    }

    @Test func rulesCheckIsCleanForAGoodCircuit() async throws {
        let session = try await divider()
        let report = try await session.succeed("run_erc_lint")
        #expect(report["issueCount"] == 0, "\(report.text)")
    }

    @Test func stateCarriesNetlistAndBillOfMaterials() async throws {
        let session = try await divider()
        let state = try await session.succeed("get_circuit_state")
        #expect(state["spiceNetlist"]?.stringValue?.contains("R1") == true)
        #expect(state["bomMarkdown"]?.stringValue?.contains("R2") == true)
        #expect(state["components"]?.arrayValue?.count == 4)
        #expect(state["wires"]?.arrayValue?.count == 4)
    }

    @Test func screenshotIsAPNG() async throws {
        let session = try await divider()
        let result = try await session.tool("get_circuit_screenshot")
        let data = try #require(result["content"]?.arrayValue?.first?["data"]?.stringValue)
        let png = try #require(Data(base64Encoded: data))
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    /// The assistant builds four diodes under an existing circuit with tool calls.
    @Test func toolBuiltPartsGoBelowAndUndoInOneStep() async throws {
        let session = QAMCPSession(document: TemplateLibrary.makeVoltageDivider())
        let before = session.viewModel.document
        let floor = before.components.map(\.position.y).max() ?? 0
        session.viewModel.beginAIRequest()
        for index in 0..<4 {
            _ = try await session.add("diode", x: index * 10, y: floor + 30)
        }
        let finished = session.viewModel.finishAIRequest(reply: "Built it.")
        #expect(finished?.report.componentsAdded == 4)
        let existing = Set(before.components.map(\.id))
        let added = session.viewModel.document.components.filter { !existing.contains($0.id) }
        #expect(added.count == 4)
        #expect(added.allSatisfy { $0.position.y > floor })
        session.viewModel.undo()
        #expect(session.viewModel.document.components == before.components)
    }

    @Test(arguments: TemplateLibrary.all.map(\.id))
    func everyTemplateLoadsAndPassesTheRulesCheck(id: String) async throws {
        let session = QAMCPSession()
        _ = try await session.succeed("load_template", ["templateID": .string(id), "discardUnsavedChanges": true])
        let report = try await session.succeed("run_erc_lint")
        let errors = report["diagnostics"]?.arrayValue?.filter { $0["severity"] == "error" } ?? []
        #expect(errors.isEmpty, "\(report.text)")
    }

    @Test func unsavedWorkIsNotReplacedWithoutPermission() async throws {
        let session = QAMCPSession()
        _ = try await session.add("resistor", x: 2, y: 2)
        #expect(try await session.fails("load_template", ["templateID": .string(TemplateLibrary.all[0].id)]))
        #expect(try await session.fails("import_spice", ["netlist": "R1 1 0 1k\n.end\n"]))
        #expect(session.viewModel.document.components.count == 1)
    }
}
