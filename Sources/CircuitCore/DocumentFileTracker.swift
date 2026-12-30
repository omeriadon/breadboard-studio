import Foundation

/// Follows a saved document through renames and moves made outside the app.
///
/// Nothing is watched or polled: call `resolveCurrentURL()` just before the path matters.
public struct DocumentFileTracker {
    public private(set) var fileURL: URL
    /// A path-independent `file:///.file/id=…` URL. Held as `NSURL` because bridging one to `URL`
    /// turns it back into a plain path, which would not follow a rename.
    public var fileReferenceURL: NSURL?
    public private(set) var fileResourceIdentifier: NSObject?

    public init(url: URL) {
        fileURL = url
        fileReferenceURL = CFURLCreateFileReferenceURL(nil, url as CFURL, nil).map { $0.takeRetainedValue() as NSURL }
        fileResourceIdentifier = Self.identifier(of: url)
    }

    /// Where the tracked file is now. Returns `fileURL` when it has not moved, and also when it is
    /// gone altogether (deleted or trashed), so that saving recreates it in its original place.
    public func resolveCurrentURL() -> URL {
        var probe = fileURL
        probe.removeAllCachedResourceValues()
        let values = try? probe.resourceValues(forKeys: [.fileResourceIdentifierKey, .nameKey])
        let occupied = values != nil
        if let values {
            guard let recorded = fileResourceIdentifier else { return fileURL }
            if recorded.isEqual(values.fileResourceIdentifier) {
                // A case-insensitive volume still finds the old spelling after a case-only rename.
                let name = fileURL.lastPathComponent
                if let actual = values.name, actual != name, actual.lowercased() == name.lowercased() {
                    return fileURL.deletingLastPathComponent().appendingPathComponent(actual)
                }
                return fileURL
            }
        }

        // The reference URL follows the file anywhere on its volume.
        if let found = fileReferenceURL?.filePathURL, isAcceptable(found, originalOccupied: occupied) {
            return normalised(found)
        }

        // Fallback: the same folder only.
        if fileResourceIdentifier != nil {
            let siblings = (try? FileManager.default.contentsOfDirectory(
                at: fileURL.deletingLastPathComponent(),
                includingPropertiesForKeys: [.fileResourceIdentifierKey]
            )) ?? []
            if let found = siblings.first(where: {
                isAcceptable($0, originalOccupied: occupied) && matchesIdentifier($0)
            }) {
                return normalised(found)
            }
        }
        return fileURL
    }

    private func isAcceptable(_ url: URL, originalOccupied: Bool) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" })
        else { return false }
        let ext = url.pathExtension.lowercased()
        if ext == "breadboard" || ext == fileURL.pathExtension.lowercased() { return true }
        // When something else now sits at the old path, a differently named file is likely a backup.
        return !originalOccupied && matchesIdentifier(url)
    }

    private func matchesIdentifier(_ url: URL) -> Bool {
        fileResourceIdentifier?.isEqual(Self.identifier(of: url)) ?? false
    }

    /// Keeps the folder spelled as before (`/var` vs `/private/var`) if the file is still in it.
    private func normalised(_ url: URL) -> URL {
        let folder = fileURL.deletingLastPathComponent()
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path
        else { return url }
        return folder.appendingPathComponent(url.lastPathComponent)
    }

    static func identifier(of url: URL) -> NSObject? {
        var probe = url
        probe.removeAllCachedResourceValues()
        return (try? probe.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }
}

public enum DocumentFileError: LocalizedError, Equatable {
    case invalidName(String)
    case alreadyExists(URL)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let name):
            return name.isEmpty
                ? "The name can’t be empty."
                : "“\(name)” can’t be used as a name. Names can’t start with a period or contain “/” or “:”."
        case .alreadyExists(let url):
            return "“\(url.lastPathComponent)” already exists in “\(url.deletingLastPathComponent().lastPathComponent)”. "
                + "Choose a different name or folder."
        }
    }
}

/// Renaming and moving document files without ever overwriting another one.
public enum DocumentFileOperations {
    /// The name without surrounding space or a typed `.breadboard` extension.
    public static func validatedBaseName(_ raw: String) throws -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".breadboard") {
            name = String(name.dropLast(".breadboard".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains(where: { $0 == "/" || $0 == ":" || $0 == "\0" })
        else { throw DocumentFileError.invalidName(name) }
        return name
    }

    /// A free `<name>.breadboard` path in `folder`.
    public static func destination(named name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(try validatedBaseName(name) + ".breadboard", isDirectory: false)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw DocumentFileError.alreadyExists(url) }
        return url
    }

    /// Renames in place, keeping the file's extension.
    public static func rename(_ url: URL, to name: String) throws -> URL {
        let ext = url.pathExtension.isEmpty ? "breadboard" : url.pathExtension
        let fileName = try validatedBaseName(name) + "." + ext
        return try relocate(url, to: url.deletingLastPathComponent().appendingPathComponent(fileName, isDirectory: false))
    }

    public static func move(_ url: URL, toFolder folder: URL) throws -> URL {
        if folder.resolvingSymlinksInPath().path == url.deletingLastPathComponent().resolvingSymlinksInPath().path {
            return url
        }
        return try relocate(url, to: folder.appendingPathComponent(url.lastPathComponent, isDirectory: false))
    }

    /// Writes `title` into the file, leaving the rest of the saved circuit as it is on disk.
    public static func storeTitle(_ title: String, at url: URL) throws {
        var document = try CircuitDocument.decodeJSON(Data(contentsOf: url))
        guard document.title != title else { return }
        document.title = title
        try document.encodeJSON().write(to: url, options: .atomic)
    }

    private static func relocate(_ source: URL, to target: URL) throws -> URL {
        guard source.lastPathComponent != target.lastPathComponent
            || source.deletingLastPathComponent().path != target.deletingLastPathComponent().path
        else { return source }
        // On a case-insensitive volume a case-only rename "collides" with the file itself.
        let isCaseChange = source.path.lowercased() == target.path.lowercased()
        if FileManager.default.fileExists(atPath: target.path) {
            guard isCaseChange,
                  let identifier = DocumentFileTracker.identifier(of: source),
                  identifier.isEqual(DocumentFileTracker.identifier(of: target))
            else { throw DocumentFileError.alreadyExists(target) }
        }
        try FileManager.default.moveItem(at: source, to: target)
        return target
    }
}
