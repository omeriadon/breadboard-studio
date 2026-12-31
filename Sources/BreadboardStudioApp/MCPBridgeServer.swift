import CircuitCore
import Foundation
import Network

/// A tiny HTTP server on 127.0.0.1 that lets the MCP server drive the running app.
///
/// Serves `GET /health` and `POST /rpc`. Browser pages can reach localhost too, so requests
/// carrying an `Origin`, a foreign `Host` or a non-JSON body are refused.
@MainActor
final class MCPBridgeServer {
    static let defaultPort: UInt16 = 47892
    private static let requestLimit = 4_000_000

    private let router: MCPBridgeRouter
    private var listener: NWListener?
    private(set) var isListening = false
    /// The port this process's bridge is serving, if any.
    private(set) static var listeningPort: UInt16?

    init(router: MCPBridgeRouter) {
        self.router = router
    }

    static var configuredPort: UInt16 {
        ProcessInfo.processInfo.environment["BREADBOARD_STUDIO_MCP_PORT"].flatMap { UInt16($0) } ?? defaultPort
    }

    /// Does nothing if the port is taken, e.g. by another instance of the app.
    func start(port: UInt16 = MCPBridgeServer.configuredPort) {
        guard listener == nil, let port = NWEndpoint.Port(rawValue: port) else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        // Lets a relaunch bind while the previous run's connections are still in TIME_WAIT.
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else { return }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready:
                    self?.isListening = true
                    Self.listeningPort = port.rawValue
                case .failed, .cancelled: self?.stop()
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    func stop() {
        if isListening { Self.listeningPort = nil }
        isListening = false
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        // Drops clients that never finish their request.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { connection.cancel() }
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                var buffer = buffer
                buffer.append(data ?? Data())
                if buffer.count > Self.requestLimit {
                    self.send(413, ["ok": false, "error": "Request too large"], on: connection)
                } else if let request = HTTPRequest(buffer) {
                    let (status, body) = self.respond(to: request)
                    self.send(status, body, on: connection)
                } else if isComplete || error != nil {
                    connection.cancel()
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private func respond(to request: HTTPRequest) -> (Int, JSONValue) {
        let host = request.headers["host"]?.split(separator: ":").first.map(String.init)
        guard request.headers["origin"] == nil, host == "127.0.0.1" || host == "localhost" else {
            return (403, ["ok": false, "error": "Forbidden"])
        }
        switch (request.method, request.path) {
        case ("GET", "/health"):
            return (200, ["status": "ok", "app": "Breadboard Studio",
                          "pid": .int(Int(ProcessInfo.processInfo.processIdentifier))])
        case ("POST", "/rpc"):
            guard request.headers["content-type"]?.hasPrefix("application/json") == true else {
                return (415, ["ok": false, "error": "Content-Type must be application/json"])
            }
            guard let body = try? JSONValue.parse(request.body), let method = body["method"]?.stringValue else {
                return (400, ["ok": false, "error": "Expected {\"method\": …, \"params\": {…}}"])
            }
            do {
                let result = try router.call(method, body["params"]?.objectValue ?? [:],
                                             document: body["document"]?.stringValue)
                return (200, ["ok": true, "result": result])
            } catch {
                return (200, ["ok": false, "error": .string(error.localizedDescription)])
            }
        default:
            return (404, ["ok": false, "error": "Not found"])
        }
    }

    private func send(_ status: Int, _ body: JSONValue, on connection: NWConnection) {
        let payload = body.encoded()
        let reason = status == 200 ? "OK" : "Error"
        var response = Data(("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(payload.count)\r\nConnection: close\r\n\r\n").utf8)
        response.append(payload)
        connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// A complete HTTP/1.1 request; `nil` while bytes are still missing.
private struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String] = [:]
    var body: Data

    init?(_ data: Data) {
        guard let separator = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[data.startIndex..<separator.lowerBound], as: UTF8.self)
            .components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        guard start.count >= 2 else { return nil }
        method = String(start[0])
        path = String(start[1])
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = max(0, headers["content-length"].flatMap { Int($0) } ?? 0)
        let rest = data[separator.upperBound...]
        guard rest.count >= length else { return nil }
        body = Data(rest.prefix(length))
    }
}
