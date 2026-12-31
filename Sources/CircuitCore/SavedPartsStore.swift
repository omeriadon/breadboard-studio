import Combine
import Foundation

/// Saved parts, shared by every document and kept in Application Support.
@MainActor
public final class SavedPartsStore: ObservableObject {
    public static let shared = SavedPartsStore(
        url: URL.applicationSupportDirectory.appending(path: "BreadboardStudio/SavedParts.json")
    )

    @Published public private(set) var parts: [SavedPart] = []
    private let url: URL

    public init(url: URL) {
        self.url = url
        guard let data = try? Data(contentsOf: url) else { return }
        if let stored = try? JSONDecoder().decode([SavedPart].self, from: data) {
            parts = stored
        } else {
            // Set aside, so the next save cannot overwrite what could not be read.
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
        }
    }

    public func part(id: UUID) -> SavedPart? {
        parts.first { $0.id == id }
    }

    /// Adds the part under a name no other saved part has.
    @discardableResult
    public func add(_ part: SavedPart) -> SavedPart {
        var part = part
        part.name = uniqueName(part.name)
        parts.append(part)
        write()
        return part
    }

    /// An empty name keeps the old one.
    public func rename(id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = parts.firstIndex(where: { $0.id == id }), parts[index].name != name else { return }
        parts[index].name = uniqueName(name, except: id)
        write()
    }

    public func delete(id: UUID) {
        parts.removeAll { $0.id == id }
        write()
    }

    private func uniqueName(_ wanted: String, except id: UUID? = nil) -> String {
        let taken = Set(parts.filter { $0.id != id }.map(\.name))
        guard taken.contains(wanted) else { return wanted }
        var number = 2
        while taken.contains("\(wanted) \(number)") { number += 1 }
        return "\(wanted) \(number)"
    }

    private func write() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(parts).write(to: url, options: .atomic)
        } catch {
            NSLog("Saved parts could not be written: \(error.localizedDescription)")
        }
    }
}
