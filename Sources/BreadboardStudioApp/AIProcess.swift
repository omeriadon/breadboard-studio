import Darwin
import Foundation

/// A CLI run whose output is read as it arrives, and which can be ended with all its children.
final class AIProcess: @unchecked Sendable {
    enum Input {
        /// Written to a file first, so a large prompt cannot fill a pipe and stall.
        case file(Data)
        /// Written to while the process runs, for a two-way protocol.
        case pipe
    }

    /// Keys here would bill an API account instead of the signed-in subscription.
    private static let removedVariables = ["ANTHROPIC_API_KEY", "OPENAI_API_KEY", "CODEX_API_KEY", "GEMINI_API_KEY"]
    private static let registry = Registry()

    let output: AsyncStream<Data>
    private let outputContinuation: AsyncStream<Data>.Continuation
    private let process = Process()
    private let outputPipe = Pipe()
    private let inputPipe: Pipe?
    private let errorURL: URL
    private let writer = DispatchQueue(label: "BreadboardStudio.ai.stdin")
    private let lock = NSLock()
    private var stopped = false
    private var expired = false
    private var status: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []
    private var deadline: DispatchWorkItem?

    var timedOut: Bool { lock.withLock { expired } }

    init(executable: String, arguments: [String], directory: URL, input: Input) throws {
        (output, outputContinuation) = AsyncStream.makeStream(of: Data.self)
        let name = UUID().uuidString
        errorURL = directory.appendingPathComponent(".stderr-\(name)")
        try Data().write(to: errorURL)

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        for name in Self.removedVariables { environment[name] = nil }
        environment["PATH"] = CLIDiscovery.searchPath(for: executable)
        process.environment = environment
        process.standardOutput = outputPipe
        process.standardError = try FileHandle(forWritingTo: errorURL)
        switch input {
        case .file(let data):
            let url = directory.appendingPathComponent(".stdin-\(name)")
            try data.write(to: url)
            process.standardInput = try FileHandle(forReadingFrom: url)
            inputPipe = nil
        case .pipe:
            let pipe = Pipe()
            // Writing to a process that has gone must fail, not raise SIGPIPE in this app.
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            process.standardInput = pipe
            inputPipe = pipe
        }
    }

    func start(timeout: TimeInterval?) throws {
        let continuation = outputContinuation
        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        process.terminationHandler = { [self] ended in
            let waiting = lock.withLock {
                status = ended.terminationStatus
                defer { waiters = [] }
                return waiters
            }
            Self.registry.remove(self)
            deadline?.cancel()
            for waiter in waiting { waiter.resume(returning: ended.terminationStatus) }
            // A grandchild may hold the pipe open after the CLI itself has gone.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [outputPipe] in
                outputPipe.fileHandleForReading.readabilityHandler = nil
                continuation.finish()
            }
        }
        try lock.withLock {
            if stopped { throw CancellationError() }
            try process.run()
        }
        Self.registry.add(self)
        if let timeout {
            let item = DispatchWorkItem { [weak self] in self?.stop(timedOut: true) }
            deadline = item
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: item)
        }
    }

    func write(_ text: String) {
        guard let handle = inputPipe?.fileHandleForWriting else { return }
        writer.async { try? handle.write(contentsOf: Data(text.utf8)) }
    }

    func closeInput() {
        guard let handle = inputPipe?.fileHandleForWriting else { return }
        writer.async { try? handle.close() }
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            let ended: Int32? = lock.withLock {
                if status == nil { waiters.append(continuation) }
                return status
            }
            if let ended { continuation.resume(returning: ended) }
        }
    }

    var errorOutput: String {
        String(decoding: (try? Data(contentsOf: errorURL)) ?? Data(), as: UTF8.self)
    }

    /// Ends the process and everything it started. SIGKILL follows for whatever ignores SIGTERM.
    func stop(timedOut: Bool = false) {
        lock.withLock {
            guard !stopped else { return }
            stopped = true
            guard process.isRunning else { return }
            expired = timedOut
            // Collected first: once the parent exits its children can no longer be found.
            let family = [process.processIdentifier] + Self.descendants(of: process.processIdentifier)
            for pid in family { kill(pid, SIGTERM) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                for pid in family.dropFirst() { kill(pid, SIGKILL) }
                lock.withLock {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
    }

    /// Ends every run, for when the app quits.
    static func stopAll() {
        registry.all.forEach { $0.stop() }
    }

    private static func descendants(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 256)
        let size = Int32(buffer.count * MemoryLayout<pid_t>.stride)
        let count = proc_listchildpids(pid, &buffer, size)
        guard count > 0 else { return [] }
        let children = buffer.prefix(Int(count)).filter { $0 > 0 }
        return children + children.flatMap(descendants)
    }

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var running: [ObjectIdentifier: AIProcess] = [:]

        var all: [AIProcess] { lock.withLock { Array(running.values) } }
        func add(_ process: AIProcess) { lock.withLock { running[ObjectIdentifier(process)] = process } }
        func remove(_ process: AIProcess) { lock.withLock { running[ObjectIdentifier(process)] = nil } }
    }
}

extension AIProcess {
    /// The whole output of a short command, such as a model listing. Nil if it fails.
    static func output(of executable: String, _ arguments: [String], timeout: TimeInterval = 20) async -> String? {
        guard let stage = try? AIStagingDirectory() else { return nil }
        defer { stage.remove() }
        guard let process = try? AIProcess(executable: executable, arguments: arguments,
                                           directory: stage.url, input: .file(Data())),
              (try? process.start(timeout: timeout)) != nil else { return nil }
        var data = Data()
        await withTaskCancellationHandler {
            for await chunk in process.output { data.append(chunk) }
        } onCancel: {
            process.stop()
        }
        return await process.wait() == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
