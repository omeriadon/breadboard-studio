import CircuitCore
import CircuitEngine
import Foundation
import Testing
@testable import BreadboardStudioApp
@testable import CircuitEngine

/// Answers chat requests in-process and keeps what was sent.
final class QAChatStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var requests: [Data] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var sent = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 {
                    break
                }
                sent.append(buffer, count: count)
            }
            stream.close()
        }
        Self.requests.append(sent)
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func client(status: Int = 200, reply: String = #"{"choices":[{"message":{"content":"ok"}}]}"#) -> AIChatClient {
        Self.status = status
        Self.body = Data(reply.utf8)
        Self.requests = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QAChatStub.self]
        return AIChatClient(session: URLSession(configuration: configuration))
    }
}

/// A shell script standing in for an assistant's command-line tool.
private func fakeCLI(_ body: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("qa-cli-\(UUID().uuidString).sh")
    try Data("#!/bin/sh\ncat >/dev/null\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

private let question = [AIMessage(role: .user, text: "Build me a bridge rectifier")]
private let ollama = AISettings(provider: .ollama, model: "test-model")

@Suite("QA: AI assistant", .serialized)
struct QAAssistantTests {
    private func sentSystemPrompt(context: String? = nil) async throws -> String {
        let client = QAChatStub.client()
        _ = try await client.send(messages: question, attachments: [], circuitContext: context, settings: ollama)
        let body = try JSONValue.parse(try #require(QAChatStub.requests.first))
        return try #require(body["messages"]?.arrayValue?.first?["content"]?.stringValue)
    }

    @Test func systemPromptAllowsEditingTheCircuit() async throws {
        let prompt = try await sentSystemPrompt()
        #expect(!prompt.contains("You cannot edit the circuit"))
        #expect(prompt.contains(AICircuitActionExecutor.blockLanguage))
    }

    @Test(arguments: ["resistor", "ic_74hc595", "bridge_rectifier_db107", "led_red", "timer_555"])
    func systemPromptNamesRealCatalogIDs(typeID: String) async throws {
        #expect(try await sentSystemPrompt().contains(typeID))
    }

    @Test @MainActor func circuitContextDescribesPartsWiresAndPosition() async throws {
        let model = StudioViewModel(settings: qaSettings(), document: TemplateLibrary.makeVoltageDivider())
        let context = model.aiCircuitContext()
        for part in model.document.components {
            #expect(context.contains(part.label), "\(part.label) missing")
        }
        #expect(context.contains("Wires ("))
        #expect(context.contains("Nets ("))
        #expect(try await sentSystemPrompt(context: context).contains("<circuit>"))
        #expect(context.contains("Occupied area"), "the assistant needs the bounding box to place parts clear of the circuit")
    }

    @Test @MainActor func wholeAssistantBatchUndoesInOneStep() throws {
        let model = StudioViewModel(settings: qaSettings(), document: TemplateLibrary.makeVoltageDivider())
        let before = model.document
        model.beginAIRequest()
        let reply = """
        Done.

        ```breadboard-actions
        [
          {"op":"add_component","ref":"A","typeID":"resistor","x":4,"y":60},
          {"op":"add_component","ref":"B","typeID":"resistor","x":20,"y":60},
          {"op":"add_wire","fromRef":"A","fromPin":"b","toRef":"B","toPin":"a"}
        ]
        ```
        """
        let finished = try #require(model.finishAIRequest(reply: reply))
        #expect(finished.report.errors.isEmpty, "\(finished.report.errors)")
        #expect(model.document.components.count == before.components.count + 2)
        #expect(!model.isSimulating)
        model.undo()
        #expect(model.document.components == before.components)
        #expect(model.document.wires == before.wires)
    }

    @Test @MainActor func longCircuitContextIsCapped() {
        let parts = (0..<500).map { ComponentInstance(typeID: "resistor", label: "R\($0)", position: GridPoint(x: $0 * 8, y: 0)) }
        let model = StudioViewModel(settings: qaSettings(), document: CircuitDocument(components: parts))
        let context = model.aiCircuitContext()
        #expect(context.contains("…and 440 more"))
        #expect(context.count < 20_000)
    }

    @Test func attachmentsGoOnlyWithTheLatestMessage() async throws {
        let client = QAChatStub.client()
        let history = [AIMessage(role: .user, text: "first"), AIMessage(role: .assistant, text: "yes"), AIMessage(role: .user, text: "second")]
        let file = AIAttachment(filename: "notes.txt", byteCount: 6, content: .text("SECRET"))
        _ = try await client.send(messages: history, attachments: [file], circuitContext: nil, settings: ollama)
        let body = try JSONValue.parse(try #require(QAChatStub.requests.first))
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages.filter { $0.text.contains("SECRET") }.count == 1)
        #expect(messages.last?.text.contains("SECRET") == true)
    }

    @Test @MainActor func attachmentsNeverReachTheSavedDocument() throws {
        let model = StudioViewModel(settings: qaSettings(), document: TemplateLibrary.makeVoltageDivider())
        _ = model.aiCircuitContext()
        let saved = String(decoding: try model.document.encodeJSON(), as: UTF8.self)
        #expect(!saved.lowercased().contains("attachment"))
    }

    @Test(arguments: [("a.txt", "hello"), ("b.cir", "R1 1 0 1k"), ("c.json", "{}"), ("d.svg", "<svg/>")])
    func textAttachmentIsReadAsText(row: (String, String)) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(row.0)")
        try Data(row.1.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let attachment = try AIAttachment(contentsOf: url)
        #expect(attachment.promptText.contains(row.1))
    }

    @Test func binaryAttachmentSendsOnlyItsName() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bin")
        try Data([0, 1, 2, 3, 0, 255]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try AIAttachment(contentsOf: url).promptText.contains("could not be read"))
    }

    @Test(arguments: [400, 401, 404, 429, 500, 503])
    func serverErrorIsReportedWithItsStatus(status: Int) async {
        let client = QAChatStub.client(status: status, reply: #"{"error":{"message":"boom"}}"#)
        await #expect {
            _ = try await client.send(messages: question, attachments: [], circuitContext: nil, settings: ollama)
        } throws: { error in
            error.localizedDescription.contains("\(status)") && error.localizedDescription.contains("boom")
        }
    }

    @Test(arguments: ["", "not json", "{}", #"{"choices":[]}"#, #"{"choices":[{"message":{}}]}"#, #"{"choices":[{"message":{"refusal":"no"}}]}"#])
    func malformedReplyIsAnError(reply: String) async {
        let client = QAChatStub.client(reply: reply)
        await #expect(throws: AIChatError.self) {
            _ = try await client.send(messages: question, attachments: [], circuitContext: nil, settings: ollama)
        }
    }

    @Test(arguments: ["", "not a url", "file:///etc/passwd", "ftp://example.com", "http://"])
    func invalidBaseURLIsRefused(base: String) async {
        let client = QAChatStub.client()
        let settings = AISettings(provider: .ollama, model: "m", customBaseURL: base)
        await #expect(throws: AIChatError.self) {
            _ = try await client.send(messages: question, attachments: [], circuitContext: nil, settings: settings)
        }
    }

    @Test(arguments: [AIProvider.claudeCode, .codex, .antigravity])
    func missingCommandLineToolIsNamed(provider: AIProvider) async {
        let settings = AISettings(provider: provider, cliPath: "/nonexistent/\(UUID().uuidString)")
        await #expect {
            _ = try await AIChatClient().send(messages: question, attachments: [], circuitContext: nil, settings: settings)
        } throws: { error in
            error.localizedDescription.contains("No runnable program")
        }
    }

    @Test(arguments: [1, 2, 127, 139])
    func crashingCommandLineToolIsReported(status: Int) async throws {
        let script = try fakeCLI("echo broken >&2\nexit \(status)")
        defer { try? FileManager.default.removeItem(at: script) }
        let settings = AISettings(provider: .claudeCode, cliPath: script.path)
        await #expect {
            _ = try await AIChatClient().send(messages: question, attachments: [], circuitContext: nil, settings: settings)
        } throws: { error in
            error.localizedDescription.contains("exit \(status)")
        }
    }

    @Test func signedOutToolTellsTheUserToSignIn() async throws {
        let script = try fakeCLI("echo 'Invalid API key · Please run /login'\nexit 1")
        defer { try? FileManager.default.removeItem(at: script) }
        let settings = AISettings(provider: .claudeCode, cliPath: script.path)
        await #expect {
            _ = try await AIChatClient().send(messages: question, attachments: [], circuitContext: nil, settings: settings)
        } throws: { error in
            error.localizedDescription.contains("not signed in")
        }
    }

    @Test func hangingToolIsStopped() async throws {
        let script = try fakeCLI("sleep 30")
        defer { try? FileManager.default.removeItem(at: script) }
        let settings = AISettings(provider: .claudeCode, cliPath: script.path)
        let start = ContinuousClock.now
        await #expect(throws: AIChatError.self) {
            _ = try await AIChatClient(timeout: 1).send(messages: question, attachments: [], circuitContext: nil, settings: settings)
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func stagedAttachmentsAreRemovedAfterTheRequest() async throws {
        // The script answers with the folder it ran in.
        let script = try fakeCLI("pwd")
        defer { try? FileManager.default.removeItem(at: script) }
        let settings = AISettings(provider: .claudeCode, cliPath: script.path)
        let file = AIAttachment(filename: "../evil.txt", byteCount: 1, content: .text("x"), data: Data("x".utf8))
        let folder = try await AIChatClient().send(messages: question, attachments: [file], circuitContext: nil, settings: settings)
        #expect(folder.contains("BreadboardStudio-ai-"))
        #expect(!FileManager.default.fileExists(atPath: folder), "the staging folder was left behind")
    }

    @Test func turningOffCircuitContextIsHonoured() {
        let settings = AISettings(includeCircuitContext: false)
        #expect(!settings.includeCircuitContext)
        let defaults = UserDefaults(suiteName: "tests.ai.context.\(UUID().uuidString)")!
        #expect(AISettings.load(from: defaults).includeCircuitContext, "shared unless turned off")
        settings.save(to: defaults)
        #expect(!AISettings.load(from: defaults).includeCircuitContext)
    }
}
