import CircuitCore
import UIKit

/// One `.breadboard` file, with coordinated reads, autosave, conflict observation,
/// and iCloud Drive support from `UIDocument`.
final class BreadboardUIDocument: UIDocument {
    var circuit = CircuitDocument()

    /// Called on the main actor when the file reloads from disk (e.g. via iCloud Drive).
    var onReload: (@MainActor (CircuitDocument) -> Void)?

    /// Called on the main actor whenever `documentState` changes (conflicts, saving errors, etc.).
    var onStateChange: (@MainActor (UIDocument.State) -> Void)?

    private var stateObserver: NSObjectProtocol?

    override init(fileURL url: URL) {
        super.init(fileURL: url)
        nonisolated(unsafe) weak let weakSelf = self
        stateObserver = NotificationCenter.default.addObserver(
            forName: UIDocument.stateChangedNotification,
            object: self,
            queue: .main
        ) { _ in
            Task { @MainActor in
                guard let doc = weakSelf else { return }
                doc.onStateChange?(doc.documentState)
            }
        }
    }

    deinit {
        if let stateObserver {
            NotificationCenter.default.removeObserver(stateObserver)
        }
    }

    /// Updates the in-memory circuit and marks the document dirty for autosave.
    func applyCircuitChange(_ updated: CircuitDocument) {
        circuit = updated
        updateChangeCount(.done)
    }

    /// Resolves iCloud / file-provider conflicts by keeping the current in-memory version.
    func resolveConflictsKeepingCurrent() {
        guard documentState.contains(.inConflict) else { return }
        if let conflictVersions = NSFileVersion.unresolvedConflictVersionsOfItem(at: fileURL) {
            for version in conflictVersions {
                version.isResolved = true
            }
        }
        try? NSFileVersion.removeOtherVersionsOfItem(at: fileURL)
        updateChangeCount(.done)
    }

    /// Set once the file turns out to be from a newer version, so this older copy is never
    /// written over it.
    private(set) var isFromNewerVersion = false

    override func contents(forType typeName: String) throws -> Any {
        if isFromNewerVersion { throw CircuitDocumentError.newerVersion }
        return try circuit.encodeJSON()
    }

    override func load(fromContents contents: Any, ofType typeName: String?) throws {
        guard let data = contents as? Data else { throw CocoaError(.fileReadCorruptFile) }
        let loaded: CircuitDocument
        do {
            loaded = try CircuitDocument.decodeJSON(data)
        } catch CircuitDocumentError.newerVersion {
            isFromNewerVersion = true
            throw CircuitDocumentError.newerVersion
        }
        isFromNewerVersion = false
        circuit = loaded
        // `UIDocument` isn't Sendable; this only carries the reference to the main actor.
        nonisolated(unsafe) weak let document = self
        Task { @MainActor in document?.onReload?(loaded) }
    }
}
