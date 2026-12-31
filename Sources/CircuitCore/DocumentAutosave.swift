import Foundation

/// Saving a circuit without being asked, which must never cost anyone their work.
public enum DocumentAutosave {
    public enum Outcome: Equatable, Sendable {
        case saved
        /// The file no longer holds what was last read or written here, so it was left alone.
        case changedElsewhere
        /// The file was deleted or moved out of reach, and is not brought back.
        case missing
    }

    /// Replaces the file at `url` with `data` only if it still holds `expected`.
    ///
    /// The check and the atomic write happen inside one file coordination, so apps that
    /// coordinate their writes cannot slip in between.
    public static func write(_ data: Data, to url: URL, replacing expected: Data) throws -> Outcome {
        // An atomic write through a link would replace the link with a file.
        let target = url.resolvingSymlinksInPath()
        var coordinationError: NSError?
        var result: Result<Outcome, Error> = .success(.missing)
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { granted in
            result = Result {
                guard FileManager.default.fileExists(atPath: granted.path) else { return .missing }
                guard try Data(contentsOf: granted) == expected else { return .changedElsewhere }
                // An atomic write renames over the file, which would replace a read-only one.
                guard FileManager.default.isWritableFile(atPath: granted.path) else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: granted.path])
                }
                try data.write(to: granted, options: .atomic)
                return .saved
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    /// Whether the file still holds `expected`. A file that cannot be read does not.
    public static func isUnchanged(_ url: URL, from expected: Data) -> Bool {
        (try? Data(contentsOf: url)) == expected
    }
}

/// A copy of unsaved work, kept outside the user's files.
public struct RecoveryRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    /// The app that wrote it. While that one runs, the copy is not offered to another.
    public var processID: Int32
    public var title: String
    public var originalPath: String?
    public var date: Date
    public var document: Data

    public init(id: UUID, processID: Int32, title: String, originalPath: String?, date: Date, document: Data) {
        self.id = id
        self.processID = processID
        self.title = title
        self.originalPath = originalPath
        self.date = date
        self.document = document
    }
}

/// The folder of recovery copies, one file per open circuit.
public struct RecoveryStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var standard: RecoveryStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return RecoveryStore(directory: support.appendingPathComponent("BreadboardStudio/Recovery", isDirectory: true))
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".recovery", isDirectory: false)
    }

    public func save(_ record: RecoveryRecord) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try PropertyListEncoder().encode(record).write(to: file(record.id), options: .atomic)
    }

    public func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
    }

    /// Copies left behind by apps that are no longer running, oldest first. Unreadable files and
    /// circuits that no longer open are left where they are.
    public func orphans(isRunning: (Int32) -> Bool) -> [RecoveryRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "recovery" }
            .compactMap { try? PropertyListDecoder().decode(RecoveryRecord.self, from: Data(contentsOf: $0)) }
            .filter { !isRunning($0.processID) && (try? CircuitDocument.decodeJSON($0.document)) != nil }
            .sorted { $0.date < $1.date }
    }
}
