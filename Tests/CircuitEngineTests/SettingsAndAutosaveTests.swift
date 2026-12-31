import AppKit
import CircuitCore
import Testing
@testable import BreadboardStudioApp
@testable import CircuitCanvas

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tests.autosave.\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func part(_ label: String, x: Int = 0) -> ComponentInstance {
    ComponentInstance(typeID: "resistor", label: label, position: GridPoint(x: x, y: 0))
}

struct DocumentAutosaveTests {
    @Test func writesOnlyOverWhatItLastSaw() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.breadboard")
        try Data("one".utf8).write(to: file)

        #expect(try DocumentAutosave.write(Data("two".utf8), to: file, replacing: Data("one".utf8)) == .saved)
        #expect(try Data(contentsOf: file) == Data("two".utf8))

        try Data("theirs".utf8).write(to: file)
        #expect(try DocumentAutosave.write(Data("three".utf8), to: file, replacing: Data("two".utf8)) == .changedElsewhere)
        #expect(try Data(contentsOf: file) == Data("theirs".utf8))

        try FileManager.default.removeItem(at: file)
        #expect(try DocumentAutosave.write(Data("three".utf8), to: file, replacing: Data("theirs".utf8)) == .missing)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func keepsASymbolicLink() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("real.breadboard")
        let link = folder.appendingPathComponent("link.breadboard")
        try Data("one".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

        #expect(try DocumentAutosave.write(Data("two".utf8), to: link, replacing: Data("one".utf8)) == .saved)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path)
        #expect(try Data(contentsOf: file) == Data("two".utf8))
    }

    @Test func reportsAFailedWriteAndLeavesTheFile() throws {
        let folder = try temporaryFolder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = folder.appendingPathComponent("a.breadboard")
        try Data("one".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)

        #expect(throws: (any Error).self) {
            try DocumentAutosave.write(Data("two".utf8), to: file, replacing: Data("one".utf8))
        }
        #expect(try Data(contentsOf: file) == Data("one".utf8))
    }

    @Test func leavesAReadOnlyFileAlone() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.breadboard")
        try Data("one".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)

        #expect(throws: (any Error).self) {
            try DocumentAutosave.write(Data("two".utf8), to: file, replacing: Data("one".utf8))
        }
        #expect(try Data(contentsOf: file) == Data("one".utf8))
    }

    @Test func offersOnlyReadableCopiesFromAppsThatHaveGone() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RecoveryStore(directory: folder.appendingPathComponent("Recovery"))
        #expect(store.orphans { _ in false }.isEmpty)

        let good = try CircuitDocument(components: [part("R1")]).encodeJSON()
        func record(_ process: Int32, _ data: Data, age: Double) -> RecoveryRecord {
            RecoveryRecord(id: UUID(), processID: process, title: "t", originalPath: nil,
                           date: Date(timeIntervalSinceNow: -age), document: data)
        }
        let newer = record(1, good, age: 1)
        let older = record(2, good, age: 100)
        let running = record(3, good, age: 5)
        let broken = record(4, Data("not a circuit".utf8), age: 5)
        for item in [newer, older, running, broken] { try store.save(item) }
        let junk = store.directory.appendingPathComponent("junk.recovery")
        try Data("junk".utf8).write(to: junk)

        #expect(store.orphans { $0 == 3 }.map(\.id) == [older.id, newer.id])
        // Nothing unreadable is thrown away.
        #expect(FileManager.default.fileExists(atPath: junk.path))
        store.remove(older.id)
        #expect(store.orphans { $0 == 3 }.map(\.id) == [newer.id])
    }
}

@MainActor
struct SettingsEffectTests {
    private func settings() -> StudioSettings {
        StudioSettings(defaults: UserDefaults(suiteName: "tests.settings.\(UUID().uuidString)")!)
    }

    private func edit(_ model: StudioViewModel, adding label: String) {
        var document = model.document
        document.components.append(part(label, x: document.components.count * 8))
        model.applyDocumentChange(document, recordUndo: true)
    }

    private func saved(_ model: StudioViewModel, in folder: URL) -> URL {
        let file = folder.appendingPathComponent("a.breadboard")
        model.writeDocument(to: file)
        return file
    }

    private func parts(in file: URL) throws -> Int {
        try CircuitDocument.decodeJSON(Data(contentsOf: file)).components.count
    }

    @Test func autosaveWritesATitledCircuit() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = StudioViewModel(settings: settings(), document: CircuitDocument())
        let store = RecoveryStore(directory: folder.appendingPathComponent("Recovery"))
        model.autosaver.recovery = store
        let file = saved(model, in: folder)

        edit(model, adding: "R1")
        #expect(model.autosaver.run() == .saved)
        #expect(try parts(in: file) == 1)
        #expect(!model.hasUnsavedChanges)
        #expect(store.orphans { _ in false }.isEmpty)
        #expect(model.autosaver.run() == .idle)
    }

    @Test func revertsToTheVersionThatWasOpenedAfterAutosaving() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.breadboard")
        try CircuitDocument(components: [part("R1")]).encodeJSON().write(to: file)
        let model = StudioViewModel(settings: settings(), document: CircuitDocument())
        #expect(model.openDocument(at: file))
        #expect(!model.canRevertToOpened)

        edit(model, adding: "R2")
        #expect(model.autosaver.run() == .saved)
        #expect(model.canRevertToOpened)
        model.revertToOpened()
        #expect(model.document.components.map(\.label) == ["R1"])
        model.undo()
        #expect(model.document.components.count == 2)
    }

    @Test func twoWindowsOnOneFileNeverOverwriteEachOther() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.breadboard")
        try CircuitDocument().encodeJSON().write(to: file)
        let first = StudioViewModel(settings: settings(), document: CircuitDocument())
        let second = StudioViewModel(settings: settings(), document: CircuitDocument())
        #expect(first.openDocument(at: file))
        #expect(second.openDocument(at: file))

        edit(first, adding: "R1")
        #expect(first.autosaver.run() == .saved)
        edit(second, adding: "R2")
        #expect(second.autosaver.run() != .saved)
        #expect(try CircuitDocument.decodeJSON(Data(contentsOf: file)).components.map(\.label) == ["R1"])
        #expect(second.hasUnsavedChanges)
    }

    @Test func autosaveLeavesAnotherAppsChangesAndKeepsACopy() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = StudioViewModel(settings: settings(), document: CircuitDocument())
        let store = RecoveryStore(directory: folder.appendingPathComponent("Recovery"))
        model.autosaver.recovery = store
        let file = saved(model, in: folder)
        try Data("theirs".utf8).write(to: file)

        edit(model, adding: "R1")
        #expect(model.autosaver.run() == .recovered)
        #expect(try Data(contentsOf: file) == Data("theirs".utf8))
        #expect(model.hasUnsavedChanges)
        let copy = try #require(store.orphans { _ in false }.first)
        #expect(try CircuitDocument.decodeJSON(copy.document).components.count == 1)
    }

    @Test func untitledAndSwitchedOffCircuitsOnlyGetARecoveryCopy() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let preferences = settings()
        let model = StudioViewModel(settings: preferences, document: CircuitDocument())
        let store = RecoveryStore(directory: folder.appendingPathComponent("Recovery"))
        model.autosaver.recovery = store
        edit(model, adding: "R1")
        #expect(model.autosaver.run() == .recovered)
        #expect(store.orphans { _ in false }.count == 1)

        let file = saved(model, in: folder)
        #expect(store.orphans { _ in false }.isEmpty, "saving makes the copy redundant")
        preferences.autosave = false
        edit(model, adding: "R2")
        #expect(model.autosaver.run() == .recovered)
        #expect(try parts(in: file) == 1)
    }

    @Test func aRecoveryCopyThatCannotBeWrittenIsReported() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let blocker = folder.appendingPathComponent("file")
        try Data().write(to: blocker)
        let model = StudioViewModel(settings: settings(), document: CircuitDocument())
        model.autosaver.recovery = RecoveryStore(directory: blocker.appendingPathComponent("Recovery"))
        edit(model, adding: "R1")
        #expect(model.autosaver.run() == .failed)
        #expect(model.hasUnsavedChanges)
    }

    @Test func onlyTheSharedSettingsKeepRecoveryCopies() {
        #expect(StudioViewModel(settings: settings()).autosaver.recovery == nil)
    }

    @Test func intervalAndUndoDepthApplyAtOnce() async throws {
        let preferences = settings()
        let model = StudioViewModel(settings: preferences, document: CircuitDocument())
        #expect(model.autosaver.scheduledInterval == 30)
        preferences.autosaveInterval = 60
        preferences.undoDepth = 3
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.autosaver.scheduledInterval == 60)
        for index in 1...6 { edit(model, adding: "R\(index)") }
        for _ in 0..<10 { model.undo() }
        #expect(model.document.components.count == 3)
    }

    @Test func newSettingsPersistAndReset() {
        let name = "tests.settings.persist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let first = StudioSettings(defaults: defaults)
        first.boxSelection = .byDirection
        first.pcbTrackWidth = 0.8
        first.newDocumentKind = .breadboard
        first.newBreadboardKind = .mini170
        let again = StudioSettings(defaults: defaults)
        #expect(again.boxSelection == .byDirection)
        #expect(again.canvasOptions.boxSelection == .byDirection)
        #expect(again.pcbRules.trackWidthMM == 0.8)
        #expect(StudioViewModel(settings: again).document.breadboards.map(\.kind) == [.mini170])
        again.reset([.boxSelection])
        #expect(again.boxSelection == .touching)
        #expect(again.pcbTrackWidth == 0.8)
    }

    @Test func openPanesRecentPartsAndProbesComeBack() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = "tests.settings.session.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let file = folder.appendingPathComponent("a.breadboard")
        let resistor = part("R1")
        try CircuitDocument(components: [resistor]).encodeJSON().write(to: file)

        let first = StudioViewModel(settings: StudioSettings(defaults: defaults))
        #expect(first.openDocument(at: file))
        first.addProbeChannel(.current(componentID: resistor.id))
        first.showMultimeter = true
        first.addComponent(typeID: "resistor")

        let again = StudioViewModel(settings: StudioSettings(defaults: defaults))
        #expect(again.showOscilloscopeDrawer)
        #expect(again.showMultimeter)
        #expect(again.recentComponentIDs == ["resistor"])
        #expect(again.openDocument(at: file))
        #expect(again.probeRecorder.channels.map(\.quantity) == [.current(componentID: resistor.id)])
    }

    @Test func boxSelectionRules() {
        #expect(!BoxSelectionRule.touching.needsEnclosure(leftward: false))
        #expect(BoxSelectionRule.enclosed.needsEnclosure(leftward: true))
        #expect(BoxSelectionRule.byDirection.needsEnclosure(leftward: false))
        #expect(!BoxSelectionRule.byDirection.needsEnclosure(leftward: true))
    }

    @Test func viaHoleAlwaysLeavesARing() {
        #expect(PCBRules(viaDiameterMM: 0.6, viaDrillMM: 0.6).viaDrillMM == 0.3)
    }

    @Test func wiringPreviewsOnlyAnimateWhileSeen() {
        _ = NSApplication.shared
        let look = WiringPreviewLook(theme: CanvasTheme.current(for: NSAppearance(named: .aqua)))
        let view = WiringPreviewPlatformView(model: .current(direction: .conventional, speed: 1, look: look))
        #expect(!view.isAnimating, "not in a window")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        #expect(!view.isAnimating, "the window was never shown")
        view.isHidden = true
        #expect(!view.isAnimating)
        view.removeFromSuperview()
        #expect(!view.isAnimating)
    }

    @Test(arguments: [
        ("pins", CanvasPreviewScene.parts), ("designators", .parts), ("values", .parts),
        ("tooltips", .partUnderPointer), ("net", .wireUnderPointer), ("voltage", .simulating), ("miniMap", .overview),
    ])
    func everyCanvasPreviewShowsADifference(_ name: String, _ scene: CanvasPreviewScene) {
        _ = NSApplication.shared
        var options = settings().canvasOptions
        options.showCurrentFlow = false
        var other = options
        switch name {
        case "pins": other.showPinLabels.toggle()
        case "designators": other.showReferenceDesignators.toggle()
        case "values": other.showComponentValues.toggle()
        case "tooltips": other.showHoverTooltips.toggle()
        case "net": other.highlightConnectedNet.toggle()
        case "voltage": other.showVoltageColors.toggle()
        default: other.showMiniMap.toggle()
        }
        let view = CanvasSettingPreviewView(frame: NSRect(x: 0, y: 0, width: 270, height: 124))
        view.appearance = NSAppearance(named: .aqua)
        view.show(scene: scene, options: options, alternative: other, isOn: true)
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        #expect(!view.changedAreas.isEmpty)
    }
}
