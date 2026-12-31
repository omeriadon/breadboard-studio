import AppKit
import CircuitCore

/// Renaming and moving the open document, and keeping up with changes made in Finder.
extension StudioViewModel {
    /// The name shown in the tab and the rename field.
    var documentDisplayName: String {
        if let url = currentFileURL { return url.deletingPathExtension().lastPathComponent }
        return document.title.isEmpty ? "Untitled" : document.title
    }

    /// Adopts the file's new location if it was renamed or moved outside the app.
    @discardableResult
    func syncFileLocation() -> URL? {
        guard let old = currentFileURL, let tracker = fileTracker else { return currentFileURL }
        let url = tracker.resolveCurrentURL()
        // `URL ==` compares the strings, so a case-only change counts.
        guard url != old else { return old }
        adopt(url, replacing: old)
        return url
    }

    /// Renames the file on disk, or just the title of a circuit that has never been saved.
    @discardableResult
    func renameDocument(to newName: String) -> Bool {
        let old = syncFileLocation()
        guard newName != documentDisplayName else { return true }
        do {
            guard let old else {
                let name = try DocumentFileOperations.validatedBaseName(newName)
                retitle(name)
                isRenamed = true
                return true
            }
            let url = try DocumentFileOperations.rename(old, to: newName)
            guard url != old else { return true }
            // Rewriting the title changes the file, which must not then look like an outside change.
            let wasCurrent = diskData.map { DocumentAutosave.isUnchanged(url, from: $0) } ?? false
            // Best effort: the rename stands, and the next save writes the title anyway.
            try? DocumentFileOperations.storeTitle(url.deletingPathExtension().lastPathComponent, at: url)
            if wasCurrent { diskData = try? Data(contentsOf: url) }
            adopt(url, replacing: old)
            return true
        } catch {
            presentError(title: "Couldn’t Rename Circuit", message: error.localizedDescription)
            return false
        }
    }

    /// Asks for a folder and moves the file there; an unsaved circuit is saved into it.
    func chooseFolderAndMoveDocument() {
        let panel = NSOpenPanel()
        panel.title = "Move Circuit"
        panel.prompt = "Move Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = syncFileLocation()?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        moveDocument(toFolder: folder)
    }

    private func moveDocument(toFolder folder: URL) {
        // The file may have been renamed while the panel was open.
        if let old = syncFileLocation() {
            do {
                let url = try DocumentFileOperations.move(old, toFolder: folder)
                if url != old { adopt(url, replacing: old) }
            } catch {
                presentError(title: "Couldn’t Move Circuit", message: error.localizedDescription)
            }
            return
        }
        let name = sanitizedFilename(document.title)
        if let url = try? DocumentFileOperations.destination(named: name, in: folder) {
            saveNewDocument(to: url)
            return
        }
        // Taken (or unusable): the save panel asks for another name and confirms any replacement.
        let panel = NSSavePanel()
        panel.title = "Save Circuit Document"
        panel.message = "“\(name).breadboard” can’t be used in “\(folder.lastPathComponent)”. Choose another name."
        panel.allowedContentTypes = [.breadboard]
        panel.directoryURL = folder
        panel.nameFieldStringValue = "\(name) 2.breadboard"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        saveNewDocument(to: url)
    }

    private func saveNewDocument(to url: URL) {
        let previous = document.title
        retitle(url.deletingPathExtension().lastPathComponent)
        writeDocument(to: url)
        if currentFileURL == nil { retitle(previous) }
    }

    private func adopt(_ url: URL, replacing old: URL) {
        if url.lastPathComponent != old.lastPathComponent {
            retitle(url.deletingPathExtension().lastPathComponent)
        }
        currentFileURL = url
        RecentDocumentsStore.shared.note(url)
    }
}
