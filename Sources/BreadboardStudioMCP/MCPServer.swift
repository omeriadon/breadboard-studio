import CircuitCore
import Foundation

struct BridgeFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// MCP over JSON-RPC 2.0: one message in, at most one message out.
struct MCPServer: Sendable {
    static let protocolVersion = "2024-11-05"
    /// The MCP binary sits in the app's Contents/MacOS, so the main bundle is the app.
    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"

    /// Runs a method in the app and returns its result.
    var bridge: @Sendable (_ method: String, _ params: JSONValue) async throws -> JSONValue = MCPServer.callApp

    /// The reply to one line of input; `nil` for notifications and blank lines.
    func handle(_ line: String) async -> String? {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let message = try? JSONValue.parse(Data(line.utf8)) else {
            return Self.failure(.null, -32700, "Parse error")
        }
        guard message.objectValue != nil, let method = message["method"]?.stringValue else {
            // Responses to requests this server never sends are ignored.
            return message["result"] != nil || message["error"] != nil
                ? nil : Self.failure(message["id"] ?? .null, -32600, "Invalid request")
        }
        guard let id = message["id"] else { return nil }

        switch method {
        case "initialize":
            return Self.success(id, [
                "protocolVersion": .string(Self.protocolVersion),
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "breadboard-studio", "version": .string(Self.appVersion)]
            ])
        case "ping":
            return Self.success(id, [:])
        case "tools/list":
            return Self.success(id, ["tools": .array(MCPTool.all.map(\.json))])
        case "tools/call":
            let params = message["params"]
            guard let name = params?["name"]?.stringValue, MCPTool.all.contains(where: { $0.name == name }) else {
                return Self.failure(id, -32602, "Unknown tool")
            }
            return Self.success(id, await call(name, params?["arguments"] ?? [:]))
        default:
            return Self.failure(id, -32601, "Method not found: \(method)")
        }
    }

    private func call(_ name: String, _ arguments: JSONValue) async -> JSONValue {
        do {
            // The catalog is compiled in, so it works without the app.
            let result = name == "list_catalog"
                ? ComponentCatalog.shared.listing(query: arguments["query"]?.stringValue,
                                                  category: arguments["category"]?.stringValue)
                : try await bridge(name, arguments)
            if name == "get_circuit_screenshot", let data = result["base64"]?.stringValue {
                return ["content": [
                    ["type": "image", "data": .string(data), "mimeType": "image/png"],
                    ["type": "text", "text": "Screenshot of the circuit open in Breadboard Studio."]
                ]]
            }
            return ["content": [["type": "text", "text": .string(result.text)]]]
        } catch {
            return ["content": [["type": "text", "text": .string(error.localizedDescription)]], "isError": true]
        }
    }

    private static func success(_ id: JSONValue, _ result: JSONValue) -> String {
        JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).text
    }

    private static func failure(_ id: JSONValue, _ code: Int, _ message: String) -> String {
        JSONValue.object(["jsonrpc": "2.0", "id": id,
                          "error": ["code": .int(code), "message": .string(message)]]).text
    }

    @Sendable static func callApp(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        let port = ProcessInfo.processInfo.environment["BREADBOARD_STUDIO_MCP_PORT"].flatMap { UInt16($0) } ?? 47892
        guard let url = URL(string: "http://127.0.0.1:\(port)/rpc") else {
            throw BridgeFailure(message: "Invalid port")
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: JSONValue] = ["method": .string(method), "params": params]
        if let document = ProcessInfo.processInfo.environment["BREADBOARD_STUDIO_MCP_DOCUMENT"] {
            body["document"] = .string(document)
        }
        request.httpBody = JSONValue.object(body).encoded()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        do {
            (data, _) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw BridgeFailure(message: "Breadboard Studio isn't running (nothing on 127.0.0.1:\(port)). "
                + "Open the app, e.g. `open -g -a \"Breadboard Studio\"`, and try again.")
        } catch {
            throw BridgeFailure(message: "Could not reach Breadboard Studio: \(error.localizedDescription). "
                + "It may be waiting on a dialog.")
        }
        let reply = try JSONValue.parse(data)
        guard reply["ok"]?.boolValue == true, let result = reply["result"] else {
            throw BridgeFailure(message: reply["error"]?.stringValue ?? "Breadboard Studio rejected the request")
        }
        return result
    }
}
