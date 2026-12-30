import AppKit
import Foundation
import Testing
@testable import BreadboardStudioApp

/// Stand-in CLIs are shell scripts, so these run without any subscription.
private struct FakeCLI {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bb-fake-\(UUID().uuidString)")
    let path: String

    init(_ body: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appendingPathComponent("fake cli").path
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private func ask(
    _ provider: AIProvider, path: String, text: String = "hi",
    attachments: [AIAttachment] = [], timeout: TimeInterval = 30
) async throws -> String {
    try await AIChatClient(timeout: timeout).send(
        messages: [AIMessage(role: .user, text: text)], attachments: attachments, circuitContext: "R1 220",
        settings: AISettings(provider: provider, cliPath: path)
    )
}

private func invocation(
    _ provider: AIProvider, model: String = "", files: [AIStagingDirectory.File] = []
) throws -> CLIInvocation {
    try CLIInvocation(
        provider: provider, model: model, system: "SYSTEM", messages: [AIMessage(role: .user, text: "Why?")],
        files: files, directory: URL(fileURLWithPath: "/private/tmp/stage", isDirectory: true)
    )
}

private func value(after flag: String, in arguments: [String]) -> String? {
    arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
}

@Suite struct CLIDiscoveryTests {
    @Test func findsFirstExecutableAndSkipsFilesAndFolders() throws {
        let fake = try FakeCLI("exit 0")
        defer { fake.remove() }
        let plain = fake.folder.appendingPathComponent("plain")
        try Data().write(to: plain)
        #expect(CLIDiscovery.find("fake cli", in: ["/nonexistent", fake.folder.path]) == fake.path)
        #expect(CLIDiscovery.find("plain", in: [fake.folder.path]) == nil)
        #expect(!CLIDiscovery.isExecutable(fake.folder.path))
    }

    @Test func customPathWinsAndNeverFallsBack() throws {
        let fake = try FakeCLI("exit 0")
        defer { fake.remove() }
        #expect(CLIDiscovery.locate(.claudeCode, customPath: "  \(fake.path) ") == fake.path)
        #expect(CLIDiscovery.locate(.claudeCode, customPath: "/nonexistent/claude") == nil)
    }

    @Test func searchPathCoversInstallFoldersOnce() {
        let folders = CLIDiscovery.searchPath(for: "/opt/homebrew/bin/codex").split(separator: ":")
        #expect(folders.first == "/opt/homebrew/bin")
        #expect(folders.contains("/usr/bin"))
        #expect(folders.contains { $0.hasSuffix("/.local/bin") })
        #expect(Set(folders).count == folders.count)
    }
}

@Suite struct CLIInvocationTests {
    @Test func claudeIsLockedDown() throws {
        let plain = try invocation(.claudeCode)
        #expect(value(after: "--tools", in: plain.arguments) == "")
        #expect(value(after: "--permission-mode", in: plain.arguments) == "dontAsk")
        #expect(value(after: "--system-prompt", in: plain.arguments) == "SYSTEM")
        #expect(plain.arguments.contains("--no-session-persistence"))
        #expect(!plain.arguments.contains("--model"))
        #expect(plain.input == "Why?")

        let file = AIStagingDirectory.File(attachment: AIAttachment(filename: "a.bin", byteCount: 1, content: .binary),
                                           path: "/private/tmp/stage/1-a.bin")
        let attached = try invocation(.claudeCode, model: " opus ", files: [file])
        #expect(value(after: "--tools", in: attached.arguments) == "Read")
        #expect(value(after: "--model", in: attached.arguments) == "opus")
        #expect(attached.input.contains("/private/tmp/stage/1-a.bin"))
    }

    @Test func codexAttachesImagesAndReadsPromptFromStdin() throws {
        let image = AIStagingDirectory.File(
            attachment: AIAttachment(filename: "p.png", byteCount: 1, content: .image(data: Data([1]), mediaType: "image/png")),
            path: "/private/tmp/stage/1-p.png")
        let command = try invocation(.codex, model: "some-model", files: [image])
        #expect(command.arguments.first == "exec")
        #expect(command.arguments.last == "-")
        #expect(value(after: "--sandbox", in: command.arguments) == "read-only")
        #expect(value(after: "--model", in: command.arguments) == "some-model")
        #expect(command.arguments.contains("--image=/private/tmp/stage/1-p.png"))
        #expect(command.input.hasPrefix("SYSTEM"))
    }

    @Test func antigravityDeniesWritesAndCommands() throws {
        let command = try invocation(.antigravity)
        let rules = try #require(value(after: "--settings", in: command.arguments))
        #expect(rules.contains("write_file(*)"))
        #expect(rules.contains("command(*)"))
        #expect(rules.contains("read_file(/private/tmp/stage)"))
        #expect(!command.arguments.contains("--dangerously-skip-permissions"))
        let line = try #require(try JSONSerialization.jsonObject(with: Data(command.input.utf8)) as? [String: Any])
        #expect(line["event"] as? String == "user")
        #expect((line["message"] as? [String: Any])?["content"] as? String == "SYSTEM\n\nWhy?")
    }

    @Test func promptCarriesHistory() {
        let text = CLIInvocation.prompt(messages: [
            AIMessage(role: .user, text: "first"), AIMessage(role: .assistant, text: "second"),
            AIMessage(role: .user, text: "third"),
        ], files: [])
        #expect(text.contains("User: first\n\nAssistant: second"))
        #expect(text.hasSuffix("third"))
    }

    @Test func errorSummaryPrefersErrorLines() {
        let noisy = "warning: deprecated\nhook: SessionStart\nuser\nmy prompt\nERROR: bad model\nERROR: bad model"
        #expect(CLIInvocation.errorSummary(noisy) == "ERROR: bad model")
        #expect(CLIInvocation.errorSummary("Warning: run claude auth login\n") == "")
    }
}

@Suite struct AIStagingTests {
    @Test func stagesOriginalBytesPrivatelyAndRemovesThem() throws {
        let stage = try AIStagingDirectory()
        let files = try stage.stage([
            AIAttachment(filename: "a.cir", byteCount: 3, content: .text("R1"), data: Data("R1\n".utf8)),
            AIAttachment(filename: "a.cir", byteCount: 2, content: .binary, data: Data([0, 1])),
            AIAttachment(filename: "..", byteCount: 1, content: .binary, data: Data([2])),
            AIAttachment(filename: "huge.bin", byteCount: 90_000_000, content: .binary),
            AIAttachment(filename: "photo.heic", byteCount: 9,
                         content: .image(data: Data([3]), mediaType: "image/jpeg"), data: Data([4])),
        ])
        let paths = files.compactMap(\.path)
        #expect(files[3].path == nil)
        #expect(Set(paths).count == 4)
        #expect(paths.allSatisfy { $0.hasPrefix(stage.url.path + "/") })
        #expect(paths.last?.hasSuffix("5-photo.jpeg") == true)
        #expect(try Data(contentsOf: URL(fileURLWithPath: paths[0])) == Data("R1\n".utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: stage.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        stage.remove()
        #expect(!FileManager.default.fileExists(atPath: stage.url.path))
    }

    @Test func stagedFilesAreGoneAfterARequest() async throws {
        let fake = try FakeCLI("cat >/dev/null; pwd -P; ls")
        defer { fake.remove() }
        let file = AIAttachment(filename: "note.txt", byteCount: 2, content: .text("hi"), data: Data("hi".utf8))
        let reply = try await ask(.claudeCode, path: fake.path, attachments: [file])
        #expect(reply.contains("1-note.txt"))
        let folder = try #require(reply.split(separator: "\n").first)
        #expect(!FileManager.default.fileExists(atPath: String(folder)))
    }
}

@Suite struct CLIRunnerTests {
    @Test func largePromptGoesThroughStdinWithoutStalling() async throws {
        let fake = try FakeCLI("cat")
        defer { fake.remove() }
        let long = String(repeating: "x", count: 2_000_000)
        #expect(try await ask(.claudeCode, path: fake.path, text: long) == long)
    }

    @Test func apiKeysAreNotPassedOn() async throws {
        setenv("ANTHROPIC_API_KEY", "not-a-real-key", 1)
        defer { unsetenv("ANTHROPIC_API_KEY") }
        let fake = try FakeCLI("echo \"[${ANTHROPIC_API_KEY}]\"")
        defer { fake.remove() }
        #expect(try await ask(.claudeCode, path: fake.path) == "[]")
    }

    @Test func parsesEachReplyFormat() async throws {
        let codex = try FakeCLI("""
        while [ $# -gt 0 ]; do [ "$1" = --output-last-message ] && out="$2"; shift; done
        echo progress; echo 'from codex' > "$out"
        """)
        let agy = try FakeCLI(#"""
        printf '%s\n' '{"event":"init"}' '{"event":"result","result":{"status":"SUCCESS","response":"from agy\n"}}'
        """#)
        defer { codex.remove(); agy.remove() }
        #expect(try await ask(.codex, path: codex.path) == "from codex")
        #expect(try await ask(.antigravity, path: agy.path) == "from agy")
    }

    @Test func missingBinary() async {
        await #expect {
            try await ask(.codex, path: "/nonexistent/codex")
        } throws: { $0.localizedDescription.contains("/nonexistent/codex") }
    }

    @Test func signedOutGivesTheLoginCommand() async throws {
        let fake = try FakeCLI("echo 'Not logged in · Please run /login'; exit 1")
        defer { fake.remove() }
        await #expect {
            try await ask(.claudeCode, path: fake.path)
        } throws: { $0.localizedDescription.contains("claude auth login") }
    }

    @Test func failureCarriesStatusAndStderr() async throws {
        let fake = try FakeCLI("echo 'ERROR: model not supported' >&2; exit 3")
        defer { fake.remove() }
        await #expect {
            try await ask(.codex, path: fake.path)
        } throws: {
            $0.localizedDescription.contains("exit 3") && $0.localizedDescription.contains("model not supported")
        }
    }

    @Test func silentSuccessIsAnError() async throws {
        let fake = try FakeCLI("exit 0")
        defer { fake.remove() }
        await #expect(throws: AIChatError.self) { try await ask(.claudeCode, path: fake.path) }
    }

    @Test func cancellingTerminatesTheProcess() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("bb-pid-\(UUID().uuidString)")
        let fake = try FakeCLI("echo $$ > '\(marker.path)'; exec sleep 60")
        defer { fake.remove(); try? FileManager.default.removeItem(at: marker) }
        let task = Task { try await ask(.claudeCode, path: fake.path) }
        var pid: pid_t = 0
        for _ in 0..<200 where pid == 0 {
            try await Task.sleep(for: .milliseconds(50))
            let text = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
            pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        try #require(pid > 0)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(kill(pid, 0) != 0)
    }

    @Test func timeoutStopsEvenACLIThatIgnoresTerminate() async throws {
        let fake = try FakeCLI("trap '' TERM; while :; do sleep 0.2; done")
        defer { fake.remove() }
        await #expect {
            try await ask(.claudeCode, path: fake.path, timeout: 0.5)
        } throws: { $0.localizedDescription.contains("too long") }
    }
}

@Suite struct AISettingsTests {
    @Test func claudeIsDefaultAndOldAPIProvidersFallBackToIt() throws {
        let name = "bb-ai-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AISettings.load(from: defaults).provider == .claudeCode)
        #expect(AISettings.load(from: defaults).model == "")
        defaults.set("anthropic", forKey: "BreadboardStudio.ai.provider")
        #expect(AISettings.load(from: defaults).provider == .claudeCode)
        AISettings(provider: .codex, cliPath: "/x/codex").save(to: defaults)
        #expect(AISettings.load(from: defaults).cliPath == "/x/codex")
        #expect(AISettings.load(provider: .claudeCode, from: defaults).cliPath == "")
    }
}

/// Real runs against the signed-in CLIs. They use subscription quota, so they are opt-in:
/// `BREADBOARD_LIVE_CLI=1 swift test --filter LiveCLITests`
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["BREADBOARD_LIVE_CLI"] == "1"))
struct LiveCLITests {
    static let providers = AIProvider.allCases.filter { $0.isCLI && CLIDiscovery.locate($0) != nil }

    @Test(arguments: providers) func repliesToATinyPrompt(_ provider: AIProvider) async throws {
        let reply = try await ask(provider, path: "", text: "Reply with OK", timeout: 180)
        print("LIVE \(provider.rawValue) at \(CLIDiscovery.locate(provider) ?? "?"): \(reply)")
        #expect(reply.contains("OK"))
    }

    @Test(arguments: providers) func readsATextAndAnImageAttachment(_ provider: AIProvider) async throws {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<64 {
            for y in 0..<64 { bitmap.setColor(.init(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) }
        }
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        // Marked binary so it is not inlined and the CLI has to open the staged copy. The
        // extension matters: Claude's Read tool refuses ones such as .dat.
        let note = Data("The secret word is MANGO.\n".utf8)
        let reply = try await ask(provider, path: "", text: "Read the attached note and image. Reply with the secret word and the image's colour.", attachments: [
            AIAttachment(filename: "note.cir", byteCount: note.count, content: .binary, data: note),
            AIAttachment(filename: "swatch.png", byteCount: png.count, content: .image(data: png, mediaType: "image/png"), data: png),
        ], timeout: 240)
        print("LIVE attachments \(provider.rawValue): \(reply)")
        #expect(reply.uppercased().contains("MANGO"))
        #expect(reply.lowercased().contains("red"))
    }
}
