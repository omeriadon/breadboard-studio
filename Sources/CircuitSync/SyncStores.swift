import CircuitCore
import CryptoKit
import Foundation

/// The devices the user removed from a document. They stay out until approved again.
@MainActor
public protocol RemovedDeviceStore: AnyObject {
    func contains(_ device: UUID, in document: UUID) -> Bool
    func insert(_ device: UUID, in document: UUID)
    func remove(_ device: UUID, from document: UUID)
}

@MainActor
public final class MemoryRemovedDeviceStore: RemovedDeviceStore {
    private var removed: [UUID: Set<UUID>] = [:]

    public init() {}

    public func contains(_ device: UUID, in document: UUID) -> Bool { removed[document]?.contains(device) == true }
    public func insert(_ device: UUID, in document: UUID) { removed[document, default: []].insert(device) }
    public func remove(_ device: UUID, from document: UUID) { removed[document]?.remove(device) }
}

/// Keeps removals across relaunches.
@MainActor
public final class DefaultsRemovedDeviceStore: RemovedDeviceStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ document: UUID) -> String { "circuitsync.removed.\(document.uuidString)" }
    private func devices(_ document: UUID) -> Set<String> { Set(defaults.stringArray(forKey: key(document)) ?? []) }

    public func contains(_ device: UUID, in document: UUID) -> Bool { devices(document).contains(device.uuidString) }

    public func insert(_ device: UUID, in document: UUID) {
        defaults.set(devices(document).union([device.uuidString]).sorted(), forKey: key(document))
    }

    public func remove(_ device: UUID, from document: UUID) {
        defaults.set(devices(document).subtracting([device.uuidString]).sorted(), forKey: key(document))
    }
}

/// Keeps a document's edit history between launches, so edits and deletions made before
/// quitting still win over another device's older copy.
@MainActor
public protocol SyncStateStore: AnyObject {
    /// Returns the saved history only if `document` is exactly what it was saved with. A file
    /// that changed since, or was closed without saving, must not be mistaken for new edits.
    func state(for document: CircuitDocument) -> DocumentSyncState?
    func save(_ state: DocumentSyncState, for document: CircuitDocument)
}

@MainActor
public final class FileSyncStateStore: SyncStateStore {
    private struct Saved: Codable {
        var fingerprint: Data
        var state: DocumentSyncState
    }

    private let directory: URL

    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "BreadboardStudio/Sharing")) {
        self.directory = directory
    }

    private func url(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString).json") }

    private static func fingerprint(_ document: CircuitDocument) -> Data? {
        (try? SyncCoding.encode(document)).map { Data(SHA256.hash(data: $0)) }
    }

    public func state(for document: CircuitDocument) -> DocumentSyncState? {
        guard let id = document.id, let data = try? Data(contentsOf: url(id)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.fingerprint == Self.fingerprint(document) else { return nil }
        return saved.state
    }

    public func save(_ state: DocumentSyncState, for document: CircuitDocument) {
        guard let id = document.id, let fingerprint = Self.fingerprint(document),
              let data = try? JSONEncoder().encode(Saved(fingerprint: fingerprint, state: state)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(id), options: .atomic)
    }
}
