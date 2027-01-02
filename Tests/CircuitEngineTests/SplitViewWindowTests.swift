import AppKit
import CircuitCore
import CircuitEngine
import Foundation
import Testing
@testable import BreadboardStudioApp

@MainActor @Suite struct SplitViewWindowTests {
    private func isolatedDefaults() throws -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "split.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (suiteName, defaults)
    }

    private func findViews<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        var found: [T] = []
        if let match = view as? T { found.append(match) }
        for child in view.subviews {
            found += findViews(of: type, in: child)
        }
        return found
    }

    /// Opening the split once recursed through window layout until AppKit threw,
    /// and then opened with the main pane squeezed to its minimum.
    @Test(arguments: CanvasViewMode.allCases)
    func splitViewLaysOutEvenPanes(secondary: CanvasViewMode) async throws {
        let (suiteName, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let viewModel = StudioViewModel(settings: StudioSettings(defaults: defaults))
        viewModel.showLeftSidebar = false
        viewModel.showRightSidebar = false
        let controller = StudioWindowController(
            viewModel: viewModel, liveSync: LiveSyncManager(isEnabled: false), paneDefaults: defaults
        ) {}
        defer { controller.window?.close() }
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1200, height: 800))
        let root = try #require(window.contentView)

        viewModel.toggleSplitView()
        viewModel.setSecondaryViewMode(secondary)
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(100))
            root.layoutSubtreeIfNeeded()
        }

        let split = try #require(root.subviews.compactMap { $0 as? CanvasSplitView }.first)
        let widths = split.arrangedSubviews.map(\.frame.width)
        #expect(widths.count == 2)
        #expect(widths.allSatisfy { abs($0 - root.bounds.width / 2) <= 2 })
    }

    @Test func theSecondPaneTearsOffAndDocksBack() async throws {
        let (suiteName, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let viewModel = StudioViewModel(settings: StudioSettings(defaults: defaults))
        let controller = StudioWindowController(
            viewModel: viewModel, liveSync: LiveSyncManager(isEnabled: false), paneDefaults: defaults
        ) {}
        defer { controller.window?.close() }
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1200, height: 800))
        let root = try #require(window.contentView)
        func settle() async throws {
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(100))
                root.layoutSubtreeIfNeeded()
            }
        }
        func docked() throws -> Int {
            try #require(root.subviews.compactMap { $0 as? CanvasSplitView }.first).arrangedSubviews.count
        }

        viewModel.toggleSplitView()
        try await settle()
        controller.setSplitFloating(true)
        try await settle()
        #expect(try docked() == 1)
        let torn = try #require(controller.splitWindow?.window)
        #expect(torn.contentView is CanvasPaneView)

        controller.setSplitMinimised(true)
        try await settle()
        #expect(controller.splitWindow == nil)
        controller.setSplitMinimised(false)
        try await settle()
        #expect(controller.splitWindow != nil)

        controller.setSplitFloating(false)
        try await settle()
        #expect(controller.splitWindow == nil)
        #expect(try docked() == 2)

        controller.setSplitFloating(true)
        viewModel.toggleSplitView()
        try await settle()
        #expect(controller.splitWindow == nil)
        #expect(try docked() == 1)
    }

    @Test func splitPaneWindowReportsMovesAndResizes() async throws {
        let standalone = SplitPaneWindow(content: NSView(), frame: NSRect(x: 120, y: 140, width: 500, height: 400))
        defer { standalone.close() }
        var frameChanges = 0
        standalone.onFrameChange = { frameChanges += 1 }
        standalone.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: standalone.window))
        standalone.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: standalone.window))
        #expect(frameChanges == 2)

        let (suiteName, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let viewModel = StudioViewModel(settings: StudioSettings(defaults: defaults))
        let controller = StudioWindowController(
            viewModel: viewModel, liveSync: LiveSyncManager(isEnabled: false), paneDefaults: defaults
        ) {}
        defer { controller.window?.close() }
        let root = try #require(controller.window?.contentView)

        viewModel.toggleSplitView()
        controller.setSplitFloating(true)
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(100))
            root.layoutSubtreeIfNeeded()
        }

        let splitWindow = try #require(controller.splitWindow)
        splitWindow.window.setFrame(NSRect(x: 180, y: 210, width: 560, height: 440), display: false)
        splitWindow.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: splitWindow.window))
        let storedAfterMove = NSRectFromString(try #require(defaults.string(forKey: "studio.pane.split.frame")))
        #expect(storedAfterMove == splitWindow.window.frame)

        splitWindow.window.setFrame(NSRect(x: 200, y: 220, width: 640, height: 480), display: false)
        splitWindow.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: splitWindow.window))
        let storedAfterResize = NSRectFromString(try #require(defaults.string(forKey: "studio.pane.split.frame")))
        #expect(storedAfterResize == splitWindow.window.frame)
    }

    @Test func splitViewSessionPersistsAndRestoresAcrossLaunches() async throws {
        let (suiteName, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let firstViewModel = StudioViewModel(settings: StudioSettings(defaults: defaults))
        #expect(!firstViewModel.isSplitView)
        firstViewModel.showLeftSidebar = false
        firstViewModel.showRightSidebar = false
        let firstController = StudioWindowController(
            viewModel: firstViewModel, liveSync: LiveSyncManager(isEnabled: false), paneDefaults: defaults
        ) {}
        defer { firstController.window?.close() }
        let firstWindow = try #require(firstController.window)
        firstWindow.setFrame(NSRect(x: 400, y: 100, width: 1200, height: 800), display: false)
        let firstRoot = try #require(firstWindow.contentView)

        firstViewModel.toggleSplitView()
        firstViewModel.setSecondaryViewMode(.pcb)
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(100))
            firstRoot.layoutSubtreeIfNeeded()
        }

        let split = try #require(firstRoot.subviews.compactMap { $0 as? CanvasSplitView }.first)
        _ = split.splitView(split, constrainSplitPosition: 360, ofSubviewAt: 0)
        let expectedFraction = firstController.splitFraction
        #expect(abs(expectedFraction - 0.5) > 0.05)

        firstController.setSplitFloating(true)
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(100))
            firstRoot.layoutSubtreeIfNeeded()
        }
        let torn = try #require(firstController.splitWindow?.window)
        torn.setFrame(NSRect(x: 0, y: 100, width: 420, height: 360), display: false)
        firstController.setSplitMinimised(true)

        #expect(defaults.bool(forKey: "studio.pane.split.active"))
        #expect(defaults.string(forKey: "studio.pane.split.secondaryMode") == CanvasViewMode.pcb.rawValue)
        #expect(defaults.bool(forKey: "studio.pane.split.minimised"))
        #expect(defaults.bool(forKey: "studio.pane.split.barOnLeft"))
        #expect(abs(defaults.double(forKey: "studio.pane.split.fraction") - Double(expectedFraction)) < 0.0001)

        let restoredViewModel = StudioViewModel(settings: StudioSettings(defaults: defaults))
        #expect(restoredViewModel.isSplitView)
        #expect(restoredViewModel.secondaryViewMode == .pcb)
        let restoredController = StudioWindowController(
            viewModel: restoredViewModel, liveSync: LiveSyncManager(isEnabled: false), paneDefaults: defaults
        ) {}
        defer { restoredController.window?.close() }
        #expect(restoredController.isSplitFloating)
        #expect(restoredController.isSplitMinimised)
        #expect(restoredController.splitBarOnLeft)
        #expect(abs(restoredController.splitFraction - expectedFraction) < 0.0001)
        #expect(restoredController.splitWindow == nil)

        restoredController.setSplitMinimised(false)
        #expect(!restoredController.isSplitMinimised)
        #expect(!defaults.bool(forKey: "studio.pane.split.minimised"))
        #expect(restoredController.splitWindow != nil)

        restoredViewModel.toggleSplitView()
        #expect(!restoredViewModel.isSplitView)
        #expect(!defaults.bool(forKey: "studio.pane.split.active"))
    }

    @Test func markSavedPersistsProbesAddedBeforeFirstSaveAndSaveAs() throws {
        let (suiteName, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("split.probes.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let resistor = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 4, y: 4))
        let viewModel = StudioViewModel(
            settings: StudioSettings(defaults: defaults),
            document: CircuitDocument(components: [resistor])
        )
        #expect(viewModel.currentFileURL == nil)

        let probe: ProbeQuantity = .current(componentID: resistor.id)
        viewModel.addProbeChannel(probe)

        let firstURL = folder.appendingPathComponent("first.breadboard")
        viewModel.writeDocument(to: firstURL)
        let reopenedFirst = StudioViewModel(settings: StudioSettings(defaults: defaults))
        #expect(reopenedFirst.openDocument(at: firstURL))
        #expect(reopenedFirst.probeRecorder.channels.map(\.quantity) == [probe])

        let copyURL = folder.appendingPathComponent("copy.breadboard")
        viewModel.writeDocument(to: copyURL)
        let reopenedCopy = StudioViewModel(settings: StudioSettings(defaults: defaults))
        #expect(reopenedCopy.openDocument(at: copyURL))
        #expect(reopenedCopy.probeRecorder.channels.map(\.quantity) == [probe])
    }

    @Test func sidebarUsesGlassSegmentedControlAndFilenameSanitizesMarkup() throws {
        let (suiteName, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let viewModel = StudioViewModel(settings: StudioSettings(defaults: defaults))
        #expect(viewModel.sanitizedFilename("V_{CC} Supply") == "VCC Supply")
        #expect(viewModel.sanitizedFilename("my_file") == "my_file")

        var selectedPages: [Int] = []
        let sidebar = SidebarContainerView([
            (symbol: "cpu", title: "Components", view: FlippedView()),
            (symbol: "list.bullet", title: "Outline", view: nil),
        ])
        sidebar.makePage = { _ in FlippedView() }
        sidebar.onSelectPage = { selectedPages.append($0) }

        let strip = try #require(findViews(of: GlassSegmentedControl.self, in: sidebar).first)
        #expect(strip.controlSize == .large)
        #expect(strip.segmentCount == 2)
        sidebar.select(1)
        #expect(sidebar.selectedPage == 1)
        #expect(strip.selectedSegment == 1)
        #expect(selectedPages == [1])
    }
}
