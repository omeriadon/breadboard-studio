import AppKit

/// Recently opened and saved circuits, newest first.
@MainActor
final class RecentDocumentsStore {
    static let shared = RecentDocumentsStore()

    private static let key = "recentCircuitPaths"
    private let limit = 20
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Our own list, then anything only the system knows about. Missing files are left out.
    var urls: [URL] {
        let own = (defaults.stringArray(forKey: Self.key) ?? []).map { URL(fileURLWithPath: $0) }
        var seen = Set<String>()
        return (own + NSDocumentController.shared.recentDocumentURLs)
            .filter { seen.insert($0.standardizedFileURL.path).inserted }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .prefix(limit)
            .map { $0 }
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    func note(_ url: URL) {
        let path = url.standardizedFileURL.path
        var paths = defaults.stringArray(forKey: Self.key) ?? []
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        defaults.set(Array(paths.prefix(limit)), forKey: Self.key)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }
}
