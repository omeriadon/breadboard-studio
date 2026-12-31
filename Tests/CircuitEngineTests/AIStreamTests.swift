import AppKit
import CircuitEngine
import Foundation
import Testing
@testable import BreadboardStudioApp

// Sample lines are trimmed from real runs of claude 2.1.358, codex-cli 0.180.0 and agy 1.6.6.

private func events(_ parser: some AIStreamParser, _ lines: [String]) -> [AIStreamEvent] {
    var parser = parser
    return lines.flatMap { parser.consume($0) }
}

private func transcript(_ events: [AIStreamEvent]) -> AITranscript {
    var transcript = AITranscript()
    events.forEach { transcript.apply($0) }
    return transcript
}

private func tool(_ part: AIPart) -> AIToolCall? {
    if case .tool(let call) = part { call } else { nil }
}

private let claudeSample = [
    #"{"type":"system","subtype":"init","session_id":"s","tools":["Read"],"model":"claude-haiku-5-5"}"#,
    #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_1","role":"assistant","content":[]}},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_stop","index":0},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"re"}},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"ading"}},"parent_tool_use_id":null}"#,
    #"{"type":"assistant","message":{"model":"claude-haiku-5-5","id":"msg_1","content":[{"type":"text","text":"reading"}]},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"Read","input":{}}},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"file_path\": \"/private"}},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"/tmp/note.txt\"}"}},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_stop","index":2},"parent_tool_use_id":null}"#,
    #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","content":"1\tbanana\n"}]},"parent_tool_use_id":null}"#,
    #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}"#,
    #"{"type":"something_new","surprise":[1,2]}"#,
    "not json at all",
    #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_2"}},"parent_tool_use_id":null}"#,
    #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"The word is **banana**."}},"parent_tool_use_id":null}"#,
    #"{"type":"result","subtype":"success","is_error":false,"result":"The word is **banana**."}"#,
]

@Suite struct AIStreamParserTests {
    @Test func claudeInterleavesTextAndToolsInOrder() throws {
        let all = events(ClaudeStreamParser(), claudeSample)
        let parts = transcript(all).parts
        #expect(parts.count == 3)
        #expect(parts[0] == .text("reading"))
        let call = try #require(tool(parts[1]))
        #expect(call.title == "Read file")
        #expect(call.state == .done)
        #expect(call.input.contains("/private/tmp/note.txt"))
        #expect(call.result == "1\tbanana\n")
        #expect(parts[2] == .text("The word is **banana**."))
        #expect(all.last == .finished)
    }

    @Test func claudeToolIsShownWhileItRuns() throws {
        let call = try #require(tool(transcript(events(ClaudeStreamParser(), Array(claudeSample.prefix(9)))).parts[1]))
        #expect(call.state == .running)
    }

    @Test func claudeFailuresAndToolErrors() throws {
        let all = events(ClaudeStreamParser(), [
            #"{"type":"assistant","message":{"model":"<synthetic>","id":"x","content":[{"type":"text","text":"Please run /login"}]},"error":"authentication_failed"}"#,
            #"{"type":"assistant","message":{"model":"m","id":"y","content":[{"type":"tool_use","id":"t","name":"mcp__breadboard__add_component","input":{"typeID":"led"}}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t","is_error":true,"content":[{"type":"text","text":"Unknown type"}]}]}}"#,
            #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"Please run /login"}"#,
        ])
        let parts = transcript(all).parts
        #expect(parts.count == 1)
        let call = try #require(tool(parts[0]))
        #expect(call.title == "Add part")
        #expect(call.state == .failed)
        #expect(call.result == "Unknown type")
        #expect(all.last == .failed("Please run /login"))
    }

    @Test func codexAppServerStreamsDeltasAndCommands() throws {
        let all = events(CodexAppStreamParser(), [
            #"{"id":3,"result":{"turn":{"id":"t"}}}"#,
            #"{"method":"item/started","params":{"item":{"type":"userMessage","id":"u"}}}"#,
            #"{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"reading"}}"#,
            #"{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":" now"}}"#,
            #"{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m1","text":"reading now"}}}"#,
            #"{"method":"item/started","params":{"item":{"type":"commandExecution","id":"e1","command":"/bin/zsh -lc 'cat note.txt'","status":"inProgress"}}}"#,
            #"{"method":"item/completed","params":{"item":{"type":"commandExecution","id":"e1","command":"/bin/zsh -lc 'cat note.txt'","status":"completed","aggregatedOutput":"banana\n","exitCode":0}}}"#,
            #"{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m2","text":"banana"}}}"#,
            #"{"method":"turn/completed","params":{"turn":{"status":"completed"}}}"#,
        ])
        let parts = transcript(all).parts
        #expect(parts.count == 3)
        #expect(parts[0] == .text("reading now"))
        #expect(tool(parts[1])?.state == .done)
        #expect(tool(parts[1])?.result == "banana\n")
        #expect(parts[2] == .text("banana"))
        #expect(all.last == .finished)
    }

    @Test func codexExecFallbackFormat() throws {
        let all = events(CodexExecStreamParser(), [
            #"{"type":"thread.started","thread_id":"x"}"#,
            #"{"type":"item.completed","item":{"id":"item_0","type":"error","message":"a warning"}}"#,
            #"{"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"reading"}}"#,
            #"{"type":"item.started","item":{"id":"item_3","type":"tool_call","tool":"exec"}}"#,
            #"{"type":"item.started","item":{"id":"item_4","type":"command_execution","command":"cat no","aggregated_output":"","exit_code":null,"status":"in_progress"}}"#,
            #"{"type":"item.completed","item":{"id":"item_4","type":"command_execution","command":"cat no","aggregated_output":"no such file\n","exit_code":1,"status":"completed"}}"#,
            #"{"type":"turn.completed","usage":{}}"#,
        ])
        let parts = transcript(all).parts
        #expect(parts.count == 2)
        #expect(tool(parts[1])?.title == "Run command")
        #expect(tool(parts[1])?.state == .failed)
    }

    @Test func antigravitySteps() throws {
        let all = events(AntigravityStreamParser(), [
            #"{"event":"init","init":{"model":"gemini-4-carbon-low"}}"#,
            #"{"event":"step_update","step_update":{"step_index":0,"state":"DONE","step_type":"user_input"}}"#,
            #"{"event":"step_update","step_update":{"step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"reading"}}"#,
            #"{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"agent_response","text_delta":"\n"}}"#,
            #"{"event":"step_update","step_update":{"step_index":2,"state":"ACTIVE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"/tmp/note.txt"}}}}"#,
            #"{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"/tmp/note.txt"},"output":"1 lines, 7 bytes"}}}"#,
            #"{"event":"step_update","step_update":{"step_index":3,"state":"ACTIVE","step_type":"agent_response","text_delta":"It is `banana`."}}"#,
            #"{"event":"result","result":{"status":"SUCCESS","response":"reading\nIt is `banana`.\n"}}"#,
        ])
        let parts = transcript(all).parts
        #expect(parts.count == 3)
        #expect(parts[0] == .text("reading"))
        #expect(tool(parts[1])?.result == "1 lines, 7 bytes")
        #expect(tool(parts[1])?.state == .done)
        #expect(parts[2] == .text("It is `banana`."))
    }

    @Test func openAIServerSentEvents() {
        let all = events(OpenAIStreamParser(), [
            ": keep-alive",
            #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"Hel"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"lo"},"finish_reason":"stop"}]}"#,
            "data: {broken",
            "data: [DONE]",
        ])
        #expect(transcript(all).text == "Hello")
        #expect(all.last == .finished)
    }

    @Test func linesAndCharactersSplitAcrossReads() {
        let bytes = Array("Ω resistor\r\n{\"a\":\"µF\"}\nlast ✓".utf8)
        for size in 1...7 {
            var buffer = LineBuffer()
            var lines: [String] = []
            for start in stride(from: 0, to: bytes.count, by: size) {
                lines += buffer.append(Data(bytes[start..<min(start + size, bytes.count)]))
            }
            if let line = buffer.finish() { lines.append(line) }
            #expect(lines == ["Ω resistor", "{\"a\":\"µF\"}", "last ✓"])
        }
    }

    @Test func toolsLeftRunningFailWhenAReplyEndsEarly() {
        var reply = transcript([.toolStarted(id: "a", name: "connect_wire", input: "{}")])
        reply.close(note: "Stopped")
        #expect(tool(reply.parts[0])?.state == .failed)
        #expect(tool(reply.parts[0])?.result == "Stopped")
    }
}

// MARK: - Models and command lines

private func arguments(_ provider: AIProvider, model: String, effort: String) throws -> [String] {
    try CLIInvocation(
        provider: provider, model: model, effort: effort, system: "S",
        messages: [AIMessage(role: .user, text: "hi")], files: [],
        directory: URL(fileURLWithPath: "/private/tmp/stage", isDirectory: true)
    ).arguments
}

private func value(after flag: String, in arguments: [String]) -> String? {
    arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
}

@Suite struct AIModelTests {
    @Test func claudeAndCodexTakeModelAndEffortFlags() throws {
        let claude = try arguments(.claudeCode, model: "claude-opus-5-6", effort: "xhigh")
        #expect(value(after: "--model", in: claude) == "claude-opus-5-6")
        #expect(value(after: "--effort", in: claude) == "xhigh")
        #expect(value(after: "--output-format", in: claude) == "stream-json")
        #expect(claude.contains("--include-partial-messages"))
        #expect(claude.contains("--verbose"))
        let codex = try arguments(.codex, model: "gpt-6-luna", effort: "low")
        #expect(value(after: "--model", in: codex) == "gpt-6-luna")
        #expect(value(after: "--effort", in: codex) == "low")
        #expect(codex.contains("--json"))
        #expect(codex.last == "-")
        #expect(try !arguments(.claudeCode, model: "", effort: "").contains("--effort"))
        #expect(try !arguments(.codex, model: "", effort: "").contains("--model"))
    }

    @Test func antigravityEffortIsPartOfTheModelName() throws {
        let command = try arguments(.antigravity, model: "gemini-4-neon", effort: "high")
        #expect(value(after: "--model", in: command) == "gemini-4-neon-high")
        #expect(!command.contains("--effort"))
        let whole = try arguments(.antigravity, model: "gemini-4-neon-low", effort: "low")
        #expect(value(after: "--model", in: whole) == "gemini-4-neon-low")
    }

    @Test func codexServerRequestsCarryModelAndEffort() throws {
        let requests = CodexServerRequests(
            settings: AISettings(provider: .codex, model: "gpt-6-luna", effort: "max"), system: "SYSTEM",
            directory: URL(fileURLWithPath: "/private/tmp/stage"), prompt: "hi", files: [])
        func objects(_ text: String) throws -> [[String: Any]] {
            try text.split(separator: "\n").map {
                try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
            }
        }
        let thread = try #require(try objects(requests.startThread).last?["params"] as? [String: Any])
        #expect(thread["model"] as? String == "gpt-6-luna")
        #expect(thread["sandbox"] as? String == "read-only")
        #expect(thread["approvalPolicy"] as? String == "never")
        #expect(thread["developerInstructions"] as? String == "SYSTEM")
        #expect(thread["ephemeral"] as? Bool == true)
        let turn = try #require(try objects(requests.startTurn("T")).first?["params"] as? [String: Any])
        #expect(turn["threadId"] as? String == "T")
        #expect(turn["effort"] as? String == "max")
    }

    @Test func ollamaRequestStreamsWithEffort() throws {
        let request = try AIChatClient.openAIRequest(
            url: URL(string: "http://localhost:11434/v1/chat/completions")!, messages: [],
            settings: AISettings(provider: .ollama, model: "qwen3", effort: "none"))
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        #expect(body["model"] as? String == "qwen3")
        #expect(body["stream"] as? Bool == true)
        #expect(body["reasoning_effort"] as? String == "none")
    }

    @Test func readsEachModelListing() {
        let codex = AIModelCatalog.codexModels(#"""
        {"models":[{"slug":"gpt-reserve","visibility":"hide"},
        {"slug":"gpt-6-luna","display_name":"GPT-6-Luna","visibility":"list",
         "supported_reasoning_levels":[{"effort":"low"},{"effort":"max"}]}]}
        """#)
        #expect(codex == [AIModelOption(id: "gpt-6-luna", name: "GPT-6-Luna", efforts: ["low", "max"])])
        let agy = AIModelCatalog.antigravityModels(
            "Fetching available models...\ngemini-neon-high\tGemini Neon (High)\ngemini-neon-low\tGemini Neon (Low)\norchestrator\tOrchestrator (Carbon)\n")
        #expect(agy == [AIModelOption(id: "gemini-neon", name: "Gemini Neon", efforts: ["low", "high"]),
                        AIModelOption(id: "orchestrator", name: "Orchestrator (Carbon)")])
        #expect(AIModelCatalog.ollamaEfforts(["thinking": ["values": [false, true]]]) == ["none", "medium"])
        #expect(AIModelCatalog.ollamaEfforts(["thinking": ["values": ["low", "high"]]]) == ["low", "high"])
        #expect(AIModelCatalog.ollamaEfforts(["thinking": ["values": [false]]]) == [])
        #expect(AIModelCatalog.ollamaEfforts([:]) == [])
    }

    @Test func offersOnlyLevelsTheModelAccepts() {
        func efforts(_ provider: AIProvider, _ model: String, _ options: [AIModelOption]) -> [String] {
            AIModelCatalog.efforts(provider: provider, model: model, options: options)
        }
        #expect(efforts(.claudeCode, "claude-opus-4-6", AIModelCatalog.claude) == ["low", "medium", "high", "max"])
        #expect(efforts(.claudeCode, "claude-haiku-4-5", AIModelCatalog.claude) == [])
        #expect(efforts(.claudeCode, "claude-sonnet-5-6", AIModelCatalog.claude).count == 5)
        let codex = [AIModelOption(id: "a", name: "a", efforts: ["low", "high"]),
                     AIModelOption(id: "b", name: "b", efforts: ["high", "max"])]
        #expect(efforts(.codex, "", codex) == ["high"])
        #expect(efforts(.codex, "unlisted", codex) == [])
        #expect(efforts(.antigravity, "", []) == [])
        #expect(AIModelCatalog.defaultEffort(provider: .antigravity, efforts: ["low", "medium"]) == "medium")
        #expect(AIModelCatalog.defaultEffort(provider: .codex, efforts: ["low"]) == "")
    }

    @Test func effortIsKeptPerProvider() throws {
        let name = "BreadboardStudio.AIModelTests"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        AISettings(provider: .codex, effort: "high").save(to: defaults)
        #expect(AISettings.load(provider: .codex, from: defaults).effort == "high")
        #expect(AISettings.load(provider: .claudeCode, from: defaults).effort == "")
        defaults.removePersistentDomain(forName: name)
    }
}

// MARK: - Streaming from a process

private struct Script {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bb-stream-\(UUID().uuidString)")
    let path: String

    init(_ body: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appendingPathComponent("cli").path
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor
private final class Recorder {
    var events: [AIStreamEvent] = []
}

@MainActor
private func send(_ provider: AIProvider, _ script: Script, to recorder: Recorder) async throws -> String {
    try await AIChatClient(timeout: 30).send(
        messages: [AIMessage(role: .user, text: "hi")], attachments: [], circuitContext: nil,
        settings: AISettings(provider: provider, cliPath: script.path)
    ) { recorder.events.append($0) }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
}

@Suite struct AIStreamingProcessTests {
    @MainActor @Test func textArrivesBeforeTheProcessEnds() async throws {
        // The script waits for the test, so an event can only arrive while it is still running.
        let gate = FileManager.default.temporaryDirectory.appendingPathComponent("bb-gate-\(UUID().uuidString)")
        let script = try Script("""
        cat >/dev/null
        echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"first"}}}'
        while [ ! -f '\(gate.path)' ]; do sleep 0.05; done
        echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" second"}}}'
        echo '{"type":"result","is_error":false}'
        """)
        defer { script.remove(); try? FileManager.default.removeItem(at: gate) }
        let recorder = Recorder()
        let task = Task { try await send(.claudeCode, script, to: recorder) }
        try await waitUntil { !recorder.events.isEmpty }
        #expect(recorder.events.count == 1)
        try Data().write(to: gate)
        #expect(try await task.value == "first second")
        #expect(recorder.events.last == .finished)
    }

    @MainActor @Test func codexAppServerConversation() async throws {
        let script = try Script(#"""
        [ "$1" = app-server ] || exit 9
        read a; echo '{"id":1,"result":{}}'
        read b; read c; echo '{"id":2,"result":{"thread":{"id":"T"}}}'
        read d
        echo '{"id":"x","method":"item/commandExecution/requestApproval","params":{}}'
        read e
        case "$e" in *decline*) ;; *) exit 8 ;; esac
        echo '{"method":"item/agentMessage/delta","params":{"itemId":"m","delta":"streamed"}}'
        echo '{"method":"turn/completed","params":{"turn":{"status":"completed"}}}'
        cat >/dev/null
        """#)
        defer { script.remove() }
        #expect(try await send(.codex, script, to: Recorder()) == "streamed")
    }

    @MainActor @Test func stoppingEndsTheCLIAndItsChildren() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("bb-pids-\(UUID().uuidString)")
        let script = try Script("sleep 60 & echo $$ $! > '\(marker.path)'; wait")
        defer { script.remove(); try? FileManager.default.removeItem(at: marker) }
        let task = Task { try await send(.claudeCode, script, to: Recorder()) }
        var pids: [pid_t] = []
        try await waitUntil {
            pids = ((try? String(contentsOf: marker, encoding: .utf8)) ?? "")
                .split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
            return pids.count == 2
        }
        try #require(pids.count == 2)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await waitUntil { pids.allSatisfy { kill($0, 0) != 0 } }
        #expect(pids.allSatisfy { kill($0, 0) != 0 })
    }

    @MainActor @Test func earlyExitKeepsWhatArrivedAndReportsIt() async throws {
        let script = try Script("""
        cat >/dev/null
        printf '%s\\n' '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"half"}}}'
        echo 'error: connection lost' >&2
        exit 2
        """)
        defer { script.remove() }
        let recorder = Recorder()
        await #expect {
            try await send(.claudeCode, script, to: recorder)
        } throws: { $0.localizedDescription.contains("connection lost") }
        #expect(recorder.events == [.text(block: "-0", delta: "half")])
    }
}

// MARK: - Saved chats and Markdown

@MainActor
@Suite struct AIChatStoreTests {
    @Test @MainActor func twoWindowsOnOneChatKeepEveryReply() {
        let store = AIChatStore(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent("bb-chats-\(UUID().uuidString)"))
        var first = AIChat()
        first.messages = [AIMessage(role: .user, text: "one")]
        store.save(first)
        var second = first

        first.messages.append(AIMessage(role: .assistant, text: "reply to one"))
        store.save(first)
        second.messages.append(AIMessage(role: .user, text: "two"))
        let merged = store.save(second)

        #expect(merged.messages.map(\.text).sorted() == ["one", "reply to one", "two"])
        #expect(AIChatStore(folder: store.folder).chats.first?.messages.count == 3)

        store.remove(messages: [second.messages[1].id], from: first.id)
        #expect(store.chat(first.id)?.messages.map(\.text) == ["one", "reply to one"])
    }

    private func temporaryStore() -> AIChatStore {
        AIChatStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("bb-chats-\(UUID().uuidString)"))
    }

    @Test func titleIsTheFirstFiveWords() {
        #expect(AIChat.title(for: "Add an LED  to the\nboard please") == "Add an LED to the…")
        #expect(AIChat.title(for: "Why?") == "Why?")
        #expect(AIChat.title(for: String(repeating: "a", count: 90)).count == 61)
    }

    @Test func chatsSurviveARelaunchAndCanBeDeleted() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.folder) }
        var report = AICircuitActionReport()
        report.componentsAdded = 2
        var chat = AIChat(title: "First", documentTitle: "Blinker")
        store.save(chat)
        #expect(store.chats.isEmpty)
        chat.messages = [
            AIMessage(role: .user, text: "hi"),
            AIMessage(role: .assistant, text: "done", parts: [
                .text("done"), .tool(AIToolCall(id: "t", name: "add_component", input: "{}", result: "ok", state: .done)),
            ], applied: report),
        ]
        chat.attachments = [AIAttachment(filename: "a.txt", byteCount: 1, content: .text("x"), data: Data("x".utf8))]
        store.save(chat)
        var newer = AIChat(title: "Second")
        newer.updated = chat.updated.addingTimeInterval(10)
        newer.messages = [AIMessage(role: .user, text: "yo")]
        store.save(newer)

        let reloaded = AIChatStore(folder: store.folder)
        #expect(reloaded.chats.map(\.title) == ["Second", "First"])
        let saved = try #require(reloaded.chat(chat.id))
        #expect(saved.messages.map(\.id) == chat.messages.map(\.id))
        #expect(saved.messages[1].parts == chat.messages[1].parts)
        #expect(saved.messages[1].applied == report)
        #expect(saved.attachments.map(\.filename) == ["a.txt"])
        let history = saved.messages[1].historyText
        #expect(history.contains("Tools used: Add part"))
        #expect(history.contains("applied"))

        reloaded.delete(chat.id)
        #expect(AIChatStore(folder: store.folder).chats.map(\.title) == ["Second"])
    }
}

@MainActor
@Suite struct AIMarkdownTests {
    @Test func blocks() {
        let blocks = Markdown.blocks("""
        # Title
        Some **bold** text
        - one
          - two
        1. three

        | A | B |
        |:--|--:|
        | `x|y` | 2 |

        ```swift
        let a = 1
        ```
        > quoted
        ---
        """)
        #expect(blocks == [
            .heading(1, "Title"),
            .paragraph("Some **bold** text"),
            .item(depth: 0, marker: "•", text: "one"),
            .item(depth: 1, marker: "•", text: "two"),
            .item(depth: 0, marker: "1.", text: "three"),
            .table(header: ["A", "B"], alignments: [.natural, .right], rows: [["`x|y`", "2"]]),
            .code(language: "swift", text: "let a = 1", closed: true),
            .quote("quoted"),
            .rule,
        ])
    }

    @Test func halfWrittenTextIsStable() {
        let full = "Intro\n\n```python\nprint(1)\nprint(2)\n```\n\n| a |\n|---|\n| 1 |\n\n[link](https://example.com)"
        for length in 0...full.count {
            _ = Markdown.attributed(Markdown.blocks(String(full.prefix(length))))
        }
        #expect(Markdown.blocks("```sh\nls") == [.code(language: "sh", text: "ls", closed: false)])
    }

    @Test func onlyWebAndMailLinksOpen() throws {
        let text = Markdown.inline("[a](https://example.com) [b](file:///etc/passwd) see http://x.org",
                                   font: .systemFont(ofSize: 12), color: .labelColor)
        var links: [String] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let url = value as? URL { links.append(url.absoluteString) }
        }
        #expect(links == ["https://example.com", "http://x.org"])
    }

    @Test func actionBlocksAreShownAsAToolInPlace() throws {
        let message = AIMessage(role: .assistant, text: "", parts: [.text("Adding it.\n```breadboard-actions\n[]\n```\nDone.")])
        let items = AIMessageView.items(for: message, streaming: true)
        #expect(items.count == 3)
        guard case .tool(let call) = items[1] else { Issue.record("expected a tool row"); return }
        #expect(call.title == "Change circuit")
        #expect(call.state == .running)
    }
}
