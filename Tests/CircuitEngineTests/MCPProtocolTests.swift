import CircuitCore
import Foundation
import Testing
@testable import BreadboardStudioApp
@testable import BreadboardStudioMCP

@Suite struct MCPProtocolTests {
    private let server = MCPServer(bridge: { _, _ in throw BridgeFailure(message: "app not running") })

    private func send(_ request: String) async throws -> JSONValue {
        let reply = try #require(await server.handle(request))
        #expect(!reply.contains("\n"))
        return try JSONValue.parse(Data(reply.utf8))
    }

    @Test func initialize() async throws {
        let reply = try await send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        #expect(reply["id"] == 1)
        #expect(reply["result"]?["protocolVersion"] == "2024-11-05")
        #expect(reply["result"]?["capabilities"]?["tools"] != nil)
        #expect(await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func toolsList() async throws {
        let reply = try await send(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#)
        let tools = try #require(reply["result"]?["tools"]?.arrayValue)
        #expect(tools.compactMap { $0["name"]?.stringValue } == [
            "get_circuit_state", "get_circuit_screenshot", "list_catalog", "add_breadboard", "add_component",
            "update_component", "remove_items", "connect_wire", "set_simulate_mode", "run_erc_lint",
            "undo", "run_analysis", "get_pcb_state", "export_gerber", "load_template", "import_spice"
        ])
        #expect(tools.allSatisfy { $0["inputSchema"]?["type"] == "object" })
    }

    @Test func listCatalogWorksWithoutTheApp() async throws {
        let reply = try await send(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_catalog","arguments":{"query":"resistor"}}}"#)
        let text = try #require(reply["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        let listing = try JSONValue.parse(Data(text.utf8))
        #expect(listing["components"]?.arrayValue?.contains { $0["typeID"] == "resistor" } == true)
    }

    @Test func errors() async throws {
        let offline = try await send(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_circuit_state"}}"#)
        #expect(offline["result"]?["isError"] == true)
        #expect(try await send(#"{"jsonrpc":"2.0","id":4,"method":"nope"}"#)["error"]?["code"] == -32601)
        #expect(try await send("{oops")["error"]?["code"] == -32700)
    }
}

@MainActor
@Suite struct MCPBridgeTests {
    private func makeRouter() -> MCPBridgeRouter {
        MCPBridgeRouter(viewModel: StudioViewModel(document: CircuitDocument()))
    }

    @Test func buildsSimulatesAndUndoes() throws {
        let router = makeRouter()
        let battery = try router.call("add_component", ["typeID": "dc_voltage_source", "x": 2, "y": 2])
        let resistor = try router.call("add_component",
                                       ["typeID": "resistor", "x": 12, "y": 2, "properties": ["resistance": 1000]])
        let source = try #require(battery["id"])
        let load = try #require(resistor["id"])
        for (from, to) in [("pos", "a"), ("neg", "b")] {
            _ = try router.call("connect_wire", [
                "start": ["type": "componentPin", "componentID": source, "pinID": .string(from)],
                "end": ["type": "componentPin", "componentID": load, "pinID": .string(to)]
            ])
        }
        let board = try router.call("add_breadboard", ["kind": "custom", "customColumns": 10])
        _ = try router.call("update_component", ["id": load, "label": "RLOAD", "rotation": 180])
        _ = try router.call("set_simulate_mode", ["enabled": true])

        let state = try router.call("get_circuit_state", [:])
        #expect(state["wires"]?.arrayValue?.count == 2)
        let reading = state["telemetry"]?["components"]?[try #require(load.stringValue)]
        #expect(abs(reading?["current"]?.doubleValue ?? 0) > 0.001)
        #expect(state["spiceNetlist"]?.stringValue?.isEmpty == false)
        _ = try JSONValue.parse(state.encoded())

        _ = try router.call("remove_items", ["componentIDs": ["RLOAD"], "breadboardIDs": [try #require(board["id"])]])
        #expect(router.viewModel.document.components.count == 1)
        #expect(router.viewModel.document.wires.isEmpty)
        router.viewModel.undo()
        #expect(router.viewModel.document.wires.count == 2)

        let screenshot = try router.call("get_circuit_screenshot", [:])
        #expect(Data(base64Encoded: screenshot["base64"]?.stringValue ?? "")?.starts(with: [0x89, 0x50]) == true)
    }

    @Test func refusesBadInputAndUnsavedReplacement() throws {
        let router = makeRouter()
        #expect(throws: MCPBridgeError.self) { try router.call("add_component", ["typeID": "nope"]) }
        #expect(throws: MCPBridgeError.self) { try router.call("add_component", ["typeID": "resistor", "x": 1.5, "y": 0]) }
        _ = try router.call("add_component", ["typeID": "resistor"])
        #expect(throws: MCPBridgeError.self) { try router.call("load_template", ["templateID": "rc_charging"]) }
        _ = try router.call("load_template", ["templateID": "rc_charging", "discardUnsavedChanges": true])
        _ = try router.call("import_spice", ["netlist": "test\nV1 1 0 5\nR1 1 0 1k\n.end"])
        #expect(router.viewModel.document.components.count >= 2)
        _ = try router.call("run_erc_lint", [:])
    }

    @Test func servesHTTPOnLoopback() async throws {
        let port = UInt16.random(in: 50_000...60_000)
        let server = MCPBridgeServer(router: makeRouter())
        server.start(port: port)
        defer { server.stop() }
        for _ in 0..<100 where !server.isListening {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(server.isListening)

        // A second instance on the same port gives up quietly.
        let second = MCPBridgeServer(router: makeRouter())
        second.start(port: port)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!second.isListening)

        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/health")))
        let (_, health) = try await URLSession.shared.data(for: request)
        #expect((health as? HTTPURLResponse)?.statusCode == 200)

        request.setValue("https://example.com", forHTTPHeaderField: "Origin")
        let (_, refused) = try await URLSession.shared.data(for: request)
        #expect((refused as? HTTPURLResponse)?.statusCode == 403)

        var rpc = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/rpc")))
        rpc.httpMethod = "POST"
        rpc.setValue("application/json", forHTTPHeaderField: "Content-Type")
        rpc.httpBody = Data(#"{"method":"add_component","params":{"typeID":"resistor"}}"#.utf8)
        let (body, _) = try await URLSession.shared.data(for: rpc)
        #expect(try JSONValue.parse(body)["ok"] == true)
    }
}
