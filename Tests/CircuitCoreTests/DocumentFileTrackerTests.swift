import Foundation
import Testing
import CircuitCore

@Suite struct DocumentFileTrackerTests {
    private let files = FileManager.default

    private func inTemporaryFolder(_ body: (URL) throws -> Void) throws {
        let folder = files.temporaryDirectory.appendingPathComponent("tracker-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        try body(folder)
    }

    @discardableResult
    private func makeDocument(_ name: String, in folder: URL, title: String = "Original") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try CircuitDocument(title: title).encodeJSON().write(to: url, options: .atomic)
        return url
    }

    private func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) }

    @Test func unmovedFileResolvesToItself() throws {
        try inTemporaryFolder { folder in
            let url = try makeDocument("a.breadboard", in: folder)
            #expect(DocumentFileTracker(url: url).resolveCurrentURL() == url)
        }
    }

    @Test func externalRenameIsFollowedSoNoGhostFileIsWritten() throws {
        try inTemporaryFolder { folder in
            let old = try makeDocument("old.breadboard", in: folder)
            let tracker = DocumentFileTracker(url: old)
            let new = folder.appendingPathComponent("new.breadboard")
            try files.moveItem(at: old, to: new)

            let resolved = tracker.resolveCurrentURL()
            #expect(resolved.path == new.path)
            try CircuitDocument(title: "new").encodeJSON().write(to: resolved, options: .atomic)
            #expect(try files.contentsOfDirectory(atPath: folder.path) == ["new.breadboard"])
        }
    }

    @Test func referenceURLFollowsAMoveToAnotherFolder() throws {
        try inTemporaryFolder { folder in
            let old = try makeDocument("a.breadboard", in: folder)
            let tracker = DocumentFileTracker(url: old)
            let sub = folder.appendingPathComponent("sub", isDirectory: true)
            try files.createDirectory(at: sub, withIntermediateDirectories: true)
            try files.moveItem(at: old, to: sub.appendingPathComponent("b.breadboard"))
            #expect(tracker.resolveCurrentURL().resolvingSymlinksInPath().path
                == sub.appendingPathComponent("b.breadboard").resolvingSymlinksInPath().path)
        }
    }

    @Test func sameFolderScanWorksWithoutAReferenceURL() throws {
        try inTemporaryFolder { folder in
            let old = try makeDocument("old.breadboard", in: folder)
            var tracker = DocumentFileTracker(url: old)
            tracker.fileReferenceURL = nil
            try makeDocument("decoy.breadboard", in: folder)
            let new = folder.appendingPathComponent("new.breadboard")
            try files.moveItem(at: old, to: new)
            #expect(tracker.resolveCurrentURL().path == new.path)
        }
    }

    @Test func renamedFileIsFollowedWhenAnotherTakesItsPlace() throws {
        try inTemporaryFolder { folder in
            let old = try makeDocument("old.breadboard", in: folder)
            let tracker = DocumentFileTracker(url: old)
            let new = folder.appendingPathComponent("new.breadboard")
            try files.moveItem(at: old, to: new)
            try makeDocument("old.breadboard", in: folder, title: "Impostor")
            #expect(tracker.resolveCurrentURL().path == new.path)
        }
    }

    @Test func backupLeftByAnotherEditorIsNotAdopted() throws {
        try inTemporaryFolder { folder in
            let url = try makeDocument("a.breadboard", in: folder)
            let tracker = DocumentFileTracker(url: url)
            try files.moveItem(at: url, to: folder.appendingPathComponent("a.breadboard~"))
            try makeDocument("a.breadboard", in: folder)
            #expect(tracker.resolveCurrentURL() == url)
        }
    }

    @Test func deletedOrTrashedFileKeepsItsOriginalPath() throws {
        try inTemporaryFolder { folder in
            let url = try makeDocument("a.breadboard", in: folder)
            let tracker = DocumentFileTracker(url: url)
            let trash = folder.appendingPathComponent(".Trash", isDirectory: true)
            try files.createDirectory(at: trash, withIntermediateDirectories: true)
            try files.moveItem(at: url, to: trash.appendingPathComponent("a.breadboard"))
            #expect(tracker.resolveCurrentURL() == url)
            try files.removeItem(at: trash)
            #expect(tracker.resolveCurrentURL() == url)
        }
    }

    @Test func externalCaseOnlyRenameIsAdopted() throws {
        try inTemporaryFolder { folder in
            let url = try makeDocument("circuit.breadboard", in: folder)
            let tracker = DocumentFileTracker(url: url)
            try files.moveItem(at: url, to: folder.appendingPathComponent("Circuit.breadboard"))
            #expect(tracker.resolveCurrentURL().lastPathComponent == "Circuit.breadboard")
        }
    }

    @Test func renameKeepsExtensionAndStoresTitle() throws {
        try inTemporaryFolder { folder in
            let url = try makeDocument("a.breadboard", in: folder)
            let renamed = try DocumentFileOperations.rename(url, to: "  Blinker.breadboard ")
            #expect(renamed.lastPathComponent == "Blinker.breadboard")
            #expect(!exists(url))
            try DocumentFileOperations.storeTitle("Blinker", at: renamed)
            #expect(try CircuitDocument.decodeJSON(Data(contentsOf: renamed)).title == "Blinker")
            let recased = try DocumentFileOperations.rename(renamed, to: "blinker")
            #expect(try files.contentsOfDirectory(atPath: folder.path) == [recased.lastPathComponent])
        }
    }

    @Test(arguments: ["", "   ", ".breadboard", "a/b", "a:b", ".hidden"])
    func invalidNamesAreRejected(name: String) throws {
        try inTemporaryFolder { folder in
            let url = try makeDocument("a.breadboard", in: folder)
            #expect(throws: DocumentFileError.self) { try DocumentFileOperations.rename(url, to: name) }
            #expect(exists(url))
        }
    }

    @Test func collisionsNeverClobber() throws {
        try inTemporaryFolder { folder in
            let url = try makeDocument("a.breadboard", in: folder, title: "A")
            let other = try makeDocument("b.breadboard", in: folder, title: "B")
            let sub = folder.appendingPathComponent("sub", isDirectory: true)
            try files.createDirectory(at: sub, withIntermediateDirectories: true)
            let occupant = try makeDocument("a.breadboard", in: sub, title: "C")

            #expect(throws: DocumentFileError.alreadyExists(other)) { try DocumentFileOperations.rename(url, to: "b") }
            #expect(throws: DocumentFileError.alreadyExists(occupant)) {
                try DocumentFileOperations.move(url, toFolder: sub)
            }
            #expect(throws: DocumentFileError.alreadyExists(occupant)) {
                try DocumentFileOperations.destination(named: "a", in: sub)
            }
            for (file, title) in [(url, "A"), (other, "B"), (occupant, "C")] {
                #expect(try CircuitDocument.decodeJSON(Data(contentsOf: file)).title == title)
            }
        }
    }

    @Test func moveKeepsTheFileName() throws {
        try inTemporaryFolder { folder in
            let url = try makeDocument("a.breadboard", in: folder)
            #expect(try DocumentFileOperations.move(url, toFolder: folder) == url)
            let sub = folder.appendingPathComponent("sub", isDirectory: true)
            try files.createDirectory(at: sub, withIntermediateDirectories: true)
            let moved = try DocumentFileOperations.move(url, toFolder: sub)
            #expect(moved.lastPathComponent == "a.breadboard")
            #expect(exists(moved) && !exists(url))
        }
    }
}
