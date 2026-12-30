import CircuitCore
import UIKit

/// One `.breadboard` file, with coordinated reads, autosave and iCloud Drive support from `UIDocument`.
final class BreadboardUIDocument: UIDocument {
    var circuit = CircuitDocument()
    /// Called when the file was read again because something else changed it.
    var onReload: (@MainActor (CircuitDocument) -> Void)?

    override func contents(forType typeName: String) throws -> Any {
        try circuit.encodeJSON()
    }

    override func load(fromContents contents: Any, ofType typeName: String?) throws {
        guard let data = contents as? Data else { throw CocoaError(.fileReadCorruptFile) }
        let loaded = try CircuitDocument.decodeJSON(data)
        circuit = loaded
        // `UIDocument` isn't Sendable; this only carries the reference to the main actor.
        nonisolated(unsafe) weak let document = self
        Task { @MainActor in document?.onReload?(loaded) }
    }
}
