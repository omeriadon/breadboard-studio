import CircuitCore
import Foundation

// MARK: - What a reply is made of

/// One tool the assistant used.
public struct AIToolCall: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case running, done, failed }

    public var id: String
    /// The tool's own name, as the provider reports it.
    public var name: String
    public var input: String
    public var result: String
    public var state: State

    public init(id: String, name: String, input: String = "", result: String = "", state: State = .running) {
        self.id = id
        self.name = name
        self.input = input
        self.result = result
        self.state = state
    }

    private static let titles = [
        "get_circuit_state": "Read circuit",
        "get_circuit_screenshot": "Look at circuit",
        "list_catalog": "Look up parts",
        "add_breadboard": "Add breadboard",
        "add_component": "Add part",
        "update_component": "Change part",
        "remove_items": "Remove items",
        "connect_wire": "Connect wire",
        "set_simulate_mode": "Set simulation",
        "run_erc_lint": "Check circuit",
        "undo": "Undo",
        "run_analysis": "Analyze circuit",
        "get_pcb_state": "Read PCB",
        "export_gerber": "Export Gerbers",
        "circuit_changes": "Change circuit",
        "load_template": "Load template",
        "import_spice": "Import SPICE netlist",
        "read": "Read file", "read_file": "Read file", "view_file": "Read file",
        "command_execution": "Run command", "run_command": "Run command", "bash": "Run command",
        "file_change": "Change files", "write_file": "Write file",
        "web_search": "Search the web", "websearch": "Search the web", "search_web": "Search the web",
        "read_url": "Read web page", "webfetch": "Read web page",
        "list_dir": "List folder", "grep_search": "Search files", "view_image": "Look at image",
    ]

    /// A plain-language name.
    public var title: String {
        var key = name
        if key.hasPrefix("mcp__") { key = key.components(separatedBy: "__").last ?? key }
        key = key.lowercased()
        if let title = Self.titles[key] { return title }
        let words = key.replacingOccurrences(of: "_", with: " ")
        return words.isEmpty ? "Tool" : words.prefix(1).uppercased() + words.dropFirst()
    }
}

public enum AIPart: Codable, Equatable, Sendable {
    case text(String)
    case tool(AIToolCall)
}

/// Something that happened while a reply was arriving.
public enum AIStreamEvent: Equatable, Sendable {
    /// More text. A new `block` starts a new paragraph.
    case text(block: String, delta: String)
    case toolStarted(id: String, name: String, input: String)
    case toolInput(id: String, input: String)
    case toolFinished(id: String, result: String, failed: Bool)
    /// The provider said the request failed.
    case failed(String)
    case finished
}

/// Builds the ordered parts of a reply from its events.
public struct AITranscript: Equatable, Sendable {
    private static let detailLimit = 20_000

    public private(set) var parts: [AIPart] = []
    private var block: String?

    public init() {}

    /// All the text, without the tools between it.
    public var text: String {
        parts.compactMap { if case .text(let text) = $0 { text } else { nil } }
            .joined(separator: "\n\n")
    }

    public var isEmpty: Bool { parts.isEmpty }

    public mutating func apply(_ event: AIStreamEvent) {
        switch event {
        case .text(let block, let delta):
            guard !delta.isEmpty else { return }
            if case .text(let existing) = parts.last {
                let gap = self.block == block ? "" : "\n\n"
                parts[parts.count - 1] = .text(existing + gap + delta)
            } else {
                parts.append(.text(delta))
            }
            self.block = block
        case .toolStarted(let id, let name, let input):
            if index(of: id) == nil {
                parts.append(.tool(AIToolCall(id: id, name: name, input: Self.clipped(input))))
            }
        case .toolInput(let id, let input):
            update(id) { $0.input = Self.clipped(input) }
        case .toolFinished(let id, let result, let failed):
            update(id) {
                $0.result = Self.clipped(result)
                $0.state = failed ? .failed : .done
            }
        case .failed, .finished:
            break
        }
    }

    /// Marks tools still running as failed, for a reply that ended early.
    public mutating func close(note: String) {
        for case .tool(let call) in parts where call.state == .running {
            update(call.id) {
                $0.state = .failed
                if $0.result.isEmpty { $0.result = note }
            }
        }
    }

    private func index(of id: String) -> Int? {
        parts.lastIndex { if case .tool(let call) = $0 { call.id == id } else { false } }
    }

    private mutating func update(_ id: String, _ change: (inout AIToolCall) -> Void) {
        guard let index = index(of: id), case .tool(var call) = parts[index] else { return }
        change(&call)
        parts[index] = .tool(call)
    }

    private static func clipped(_ text: String) -> String {
        text.count > detailLimit ? String(text.prefix(detailLimit)) + "\n…" : text
    }
}

// MARK: - Lines

/// Splits a byte stream into lines. Bytes are only decoded once a line is whole, so a character
/// split between two reads survives.
struct LineBuffer: Sendable {
    private var data = Data()
    /// How much of `data` is already known to hold no newline.
    private var scanned = 0

    mutating func append(_ chunk: Data) -> [String] {
        data.append(chunk)
        var lines: [String] = []
        var start = data.startIndex
        var from = data.startIndex + scanned
        while let end = data[from...].firstIndex(of: 0x0A) {
            lines.append(Self.decode(data[start..<end]))
            start = data.index(after: end)
            from = start
        }
        data = Data(data[start...])
        scanned = data.count
        return lines
    }

    /// The last line, when the stream ended without a newline.
    mutating func finish() -> String? {
        defer { data = Data(); scanned = 0 }
        return data.isEmpty ? nil : Self.decode(data)
    }

    private static func decode(_ bytes: Data) -> String {
        var text = String(decoding: bytes, as: UTF8.self)
        if text.hasSuffix("\r") { text.removeLast() }
        return text
    }
}

// MARK: - Parsers

/// Reads one provider's output a line at a time. Anything unknown is ignored.
protocol AIStreamParser: Sendable {
    mutating func consume(_ line: String) -> [AIStreamEvent]
}

private func object(_ line: String) -> [String: Any]? {
    guard line.hasPrefix("{") else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
}

/// Compact, stable JSON for the tool details.
func aiJSONText(_ value: Any?) -> String {
    switch value {
    case nil, is NSNull: return ""
    case let text as String: return text
    case let value?:
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "\(value)" }
        let text = String(decoding: data, as: UTF8.self)
        return text == "{\n\n}" ? "" : text
    }
}

/// Tool results arrive as a string or as a list of content blocks.
private func resultText(_ value: Any?) -> String {
    guard let blocks = value as? [[String: Any]] else { return aiJSONText(value) }
    return blocks.map { block in
        switch block["type"] as? String {
        case "text": block["text"] as? String ?? ""
        case "image": "[Image]"
        default: aiJSONText(block)
        }
    }.joined(separator: "\n")
}

/// `claude -p --output-format stream-json --verbose --include-partial-messages`
struct ClaudeStreamParser: AIStreamParser {
    /// False until a line of the expected format is seen, so plain output can be used instead.
    private(set) var recognised = false
    private var message = ""
    /// Messages already delivered piece by piece; their final copies are skipped.
    private var streamed: Set<String> = []
    private var tools: [Int: (id: String, json: String)] = [:]

    mutating func consume(_ line: String) -> [AIStreamEvent] {
        guard let event = object(line), let type = event["type"] as? String else { return [] }
        recognised = true
        // Subagent output belongs to the tool that started it.
        if event["parent_tool_use_id"] is String { return [] }
        switch type {
        case "stream_event":
            return partial(event["event"] as? [String: Any] ?? [:])
        case "assistant":
            return whole(event)
        case "user":
            let content = (event["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return content.compactMap { block in
                guard block["type"] as? String == "tool_result", let id = block["tool_use_id"] as? String
                else { return nil }
                return .toolFinished(id: id, result: resultText(block["content"]),
                                     failed: block["is_error"] as? Bool == true)
            }
        case "result":
            if event["is_error"] as? Bool == true {
                let reason = event["result"] as? String
                    ?? (event["errors"] as? [String])?.joined(separator: "\n")
                    ?? event["subtype"] as? String ?? "The request failed."
                return [.failed(reason)]
            }
            return [.finished]
        default:
            return []
        }
    }

    private mutating func partial(_ event: [String: Any]) -> [AIStreamEvent] {
        let index = event["index"] as? Int ?? 0
        switch event["type"] as? String {
        case "message_start":
            message = (event["message"] as? [String: Any])?["id"] as? String ?? UUID().uuidString
            streamed.insert(message)
            tools = [:]
        case "content_block_start":
            guard let block = event["content_block"] as? [String: Any], block["type"] as? String == "tool_use",
                  let id = block["id"] as? String else { return [] }
            tools[index] = (id, "")
            return [.toolStarted(id: id, name: block["name"] as? String ?? "tool", input: "")]
        case "content_block_delta":
            let delta = event["delta"] as? [String: Any]
            if delta?["type"] as? String == "text_delta", let text = delta?["text"] as? String {
                return [.text(block: "\(message)-\(index)", delta: text)]
            }
            if delta?["type"] as? String == "input_json_delta" {
                tools[index]?.json += delta?["partial_json"] as? String ?? ""
            }
        case "content_block_stop":
            guard let tool = tools.removeValue(forKey: index), !tool.json.isEmpty else { return [] }
            let parsed = try? JSONSerialization.jsonObject(with: Data(tool.json.utf8))
            return [.toolInput(id: tool.id, input: parsed.map { aiJSONText($0) } ?? tool.json)]
        default:
            break
        }
        return []
    }

    /// A complete message, for a version of the CLI that sends no partial ones.
    private func whole(_ event: [String: Any]) -> [AIStreamEvent] {
        guard let message = event["message"] as? [String: Any], let id = message["id"] as? String,
              !streamed.contains(id), event["error"] == nil, message["model"] as? String != "<synthetic>",
              let content = message["content"] as? [[String: Any]] else { return [] }
        return content.enumerated().compactMap { index, block in
            switch block["type"] as? String {
            case "text":
                .text(block: "\(id)-\(index)", delta: block["text"] as? String ?? "")
            case "tool_use":
                .toolStarted(id: block["id"] as? String ?? "\(id)-\(index)",
                             name: block["name"] as? String ?? "tool", input: aiJSONText(block["input"]))
            default:
                nil
            }
        }
    }
}

/// `codex exec --json`: whole messages, but tools as they start and finish.
struct CodexExecStreamParser: AIStreamParser {
    private(set) var recognised = false

    mutating func consume(_ line: String) -> [AIStreamEvent] {
        guard let event = object(line), let type = event["type"] as? String else { return [] }
        recognised = true
        switch type {
        case "item.started", "item.updated", "item.completed":
            guard let item = event["item"] as? [String: Any], let id = item["id"] as? String,
                  let kind = item["type"] as? String else { return [] }
            let done = type == "item.completed"
            if kind == "agent_message" {
                guard done, let text = item["text"] as? String else { return [] }
                return [.text(block: id, delta: text)]
            }
            return CodexItem(kind: kind, fields: item).events(id: id, done: done)
        case "turn.completed":
            return [.finished]
        case "turn.failed", "error":
            let message = (event["error"] as? [String: Any])?["message"] as? String ?? event["message"] as? String
            return [.failed(message ?? "The request failed.")]
        default:
            return []
        }
    }
}

/// A tool item from either of Codex's formats, which differ only in spelling.
private struct CodexItem {
    let kind: String
    let fields: [String: Any]

    func events(id: String, done: Bool) -> [AIStreamEvent] {
        let name: String
        let input: String
        var result = ""
        switch kind {
        case "command_execution", "commandExecution":
            name = "command_execution"
            input = fields["command"] as? String ?? ""
            result = (fields["aggregated_output"] ?? fields["aggregatedOutput"]) as? String ?? ""
        case "mcp_tool_call", "mcpToolCall", "dynamicToolCall":
            name = fields["tool"] as? String ?? "tool"
            input = aiJSONText(fields["arguments"])
            let value = fields["result"] as? [String: Any]
            result = resultText(value?["content"] ?? fields["result"] ?? fields["contentItems"])
            if let error = fields["error"] as? [String: Any] { result = error["message"] as? String ?? aiJSONText(error) }
        case "file_change", "fileChange":
            name = "file_change"
            input = aiJSONText(fields["changes"])
        case "web_search", "webSearch":
            name = "web_search"
            input = fields["query"] as? String ?? ""
        case "imageView", "image_view":
            name = "view_image"
            input = fields["path"] as? String ?? ""
        default:
            // Messages, reasoning, warnings and Codex's own wrappers.
            return []
        }
        let started = AIStreamEvent.toolStarted(id: id, name: name, input: input)
        guard done else { return [started] }
        let exit = (fields["exit_code"] ?? fields["exitCode"]) as? Int
        let status = fields["status"] as? String
        let failed = status == "failed" || status == "declined" || (exit ?? 0) != 0
            || fields["error"] is [String: Any] || fields["success"] as? Bool == false
        // A search's query is only known once it has finished.
        return [started, .toolInput(id: id, input: input), .toolFinished(id: id, result: result, failed: failed)]
    }
}

/// The notifications of `codex app-server`, which stream text as it is written.
struct CodexAppStreamParser: AIStreamParser {
    private var streamed: Set<String> = []

    mutating func consume(_ line: String) -> [AIStreamEvent] {
        guard let message = object(line), let method = message["method"] as? String,
              let params = message["params"] as? [String: Any] else { return [] }
        switch method {
        case "item/agentMessage/delta":
            guard let id = params["itemId"] as? String, let delta = params["delta"] as? String else { return [] }
            streamed.insert(id)
            return [.text(block: id, delta: delta)]
        case "item/started", "item/completed":
            guard let item = params["item"] as? [String: Any], let id = item["id"] as? String,
                  let kind = item["type"] as? String else { return [] }
            let done = method == "item/completed"
            if kind == "agentMessage" {
                guard done, !streamed.contains(id), let text = item["text"] as? String else { return [] }
                return [.text(block: id, delta: text)]
            }
            return CodexItem(kind: kind, fields: item).events(id: id, done: done)
        case "turn/completed":
            let turn = params["turn"] as? [String: Any]
            if turn?["status"] as? String == "failed" {
                let error = turn?["error"] as? [String: Any]
                return [.failed(error?["message"] as? String ?? "The request failed.")]
            }
            return [.finished]
        case "error":
            guard params["willRetry"] as? Bool != true else { return [] }
            let error = params["error"] as? [String: Any]
            return [.failed(error?["message"] as? String ?? "The request failed.")]
        default:
            return []
        }
    }
}

/// `agy --output-format stream-json`
struct AntigravityStreamParser: AIStreamParser {
    private var hasText = false

    mutating func consume(_ line: String) -> [AIStreamEvent] {
        guard let event = object(line) else { return [] }
        switch event["event"] as? String {
        case "step_update":
            guard let step = event["step_update"] as? [String: Any], let index = step["step_index"] as? Int
            else { return [] }
            let state = step["state"] as? String
            switch step["step_type"] as? String {
            case "agent_response":
                guard let delta = step["text_delta"] as? String, !delta.isEmpty else { return [] }
                // Every step ends with a newline of its own.
                if delta.allSatisfy(\.isNewline), state == "DONE" { return [] }
                hasText = true
                return [.text(block: "step-\(index)", delta: delta)]
            case "tool":
                let info = step["tool_info"] as? [String: Any]
                let id = "step-\(index)"
                var events: [AIStreamEvent] = [.toolStarted(
                    id: id, name: step["tool_name"] as? String ?? info?["name"] as? String ?? "tool",
                    input: aiJSONText(info?["parameters"]))]
                if state != "ACTIVE" {
                    let error = info?["error"] ?? step["error"]
                    events.append(.toolFinished(id: id, result: aiJSONText(error ?? info?["output"]),
                                                failed: state != "DONE" || error != nil))
                }
                return events
            default:
                return []
            }
        case "result":
            guard let result = event["result"] as? [String: Any] else { return [] }
            guard result["status"] as? String == "SUCCESS" else {
                return [.failed(result["error"] as? String ?? "The request failed.")]
            }
            let response = result["response"] as? String ?? ""
            return (hasText || response.isEmpty ? [] : [.text(block: "result", delta: response)]) + [.finished]
        default:
            return []
        }
    }
}

/// Server-sent events from an OpenAI-compatible `/chat/completions`.
struct OpenAIStreamParser: AIStreamParser {
    private(set) var recognised = false
    private(set) var refusal = ""

    mutating func consume(_ line: String) -> [AIStreamEvent] {
        guard line.hasPrefix("data:") else { return [] }
        recognised = true
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return [.finished] }
        guard let chunk = object(payload) else { return [] }
        if let error = chunk["error"] {
            return [.failed((error as? [String: Any])?["message"] as? String ?? aiJSONText(error))]
        }
        let choice = (chunk["choices"] as? [[String: Any]])?.first
        let delta = choice?["delta"] as? [String: Any]
        refusal += delta?["refusal"] as? String ?? ""
        var events: [AIStreamEvent] = []
        if let text = delta?["content"] as? String, !text.isEmpty {
            events.append(.text(block: "reply", delta: text))
        }
        if choice?["finish_reason"] as? String == "length" {
            events.append(.text(block: "cut", delta: "[Reply cut off at the length limit.]"))
        }
        return events
    }
}
