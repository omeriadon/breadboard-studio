import AppKit
import CircuitCore
import Foundation
import Testing
@testable import BreadboardStudioApp
@testable import CircuitSync

/// What belongs to a document stays with its window as tabs are switched, moved and closed.
@MainActor
@Suite(.serialized)
struct WindowOwnershipTests {
    private let hub = Loopback()

    private func makeManager() -> LiveSyncManager {
        LiveSyncManager(isEnabled: true) { [hub] document in
            var configuration = SyncSessionConfiguration()
            configuration.debounceInterval = 0
            configuration.usesTimers = false
            return DocumentSyncSession(
                document: document, transport: hub.make(),
                identity: StaticAccountTokenProvider(token: Data(repeating: 7, count: SyncAuth.tokenLength)),
                deviceName: "Test Mac", configuration: configuration
            )
        }
    }

    private func makeViewModel() -> StudioViewModel {
        let name = "BreadboardStudio.WindowOwnershipTests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = StudioSettings(defaults: defaults)
        settings.showToasts = false
        return StudioViewModel(settings: settings)
    }

    private func circuit(_ title: String) -> CircuitDocument {
        CircuitDocument(title: title, labels: [CanvasLabel(text: title, position: GridPoint(x: 0, y: 0))], id: UUID())
    }

    private func add(_ text: String, to viewModel: StudioViewModel) {
        var document = viewModel.document
        document.labels.append(CanvasLabel(text: text, position: GridPoint(x: 4, y: 0)))
        viewModel.applyDocumentChange(document)
    }

    private func liveShareIsTinted(_ controller: StudioWindowController) throws -> Bool {
        let items = try #require(controller.window?.toolbar?.items)
        let item = try #require(items.first { $0.itemIdentifier.rawValue == "liveSync" })
        guard #available(macOS 26.0, *) else { return false }
        return item.style == .prominent
    }

    /// Two tabs of one app, with another device sharing the second tab's circuit.
    private func scene() throws -> (
        first: StudioWindowController, second: StudioWindowController,
        app: LiveSyncManager, peer: LiveSyncManager, remote: StudioViewModel
    ) {
        let app = makeManager(), peer = makeManager()
        let firstModel = makeViewModel()
        firstModel.replaceDocument(circuit("First"), url: nil, isSaved: false)
        let first = StudioWindowController(viewModel: firstModel, liveSync: app) {}

        let shared = circuit("Second")
        let secondModel = makeViewModel()
        secondModel.replaceDocument(shared, url: nil, isSaved: false)
        let second = first.windows.newTab(for: secondModel, beside: first)

        let remote = makeViewModel()
        remote.replaceDocument(shared, url: nil, isSaved: false)
        peer.attach(remote)
        hub.pump()
        return (first, second, app, peer, remote)
    }

    private func close(_ controllers: [StudioWindowController]) {
        controllers.forEach { $0.window?.close() }
    }

    @Test func sharingFollowsItsDocumentThroughTabChanges() throws {
        let (first, second, app, peer, remote) = try scene()
        defer { close([first, second]); peer.stopAll() }
        let session = try #require(app.session(for: second.activeViewModel))
        let transports = hub.transports.count

        #expect(try liveShareIsTinted(second))
        #expect(try !liveShareIsTinted(first))

        first.windows.reveal(first)
        second.window?.moveTabToNewWindow(nil)
        first.windows.reveal(second)
        if let window = second.window { first.window?.addTabbedWindow(window, ordered: .above) }
        first.windows.reveal(first)

        // The same single session, never restarted or doubled.
        #expect(app.session(for: second.activeViewModel) === session)
        #expect(hub.transports.count == transports)
        #expect(try liveShareIsTinted(second))
        #expect(try !liveShareIsTinted(first))

        // Edits still arrive while its tab is behind another, and only there.
        add("from the other device", to: remote)
        hub.pump()
        #expect(second.activeViewModel.document.labels.contains { $0.text == "from the other device" })
        #expect(!first.activeViewModel.document.labels.contains { $0.text == "from the other device" })
    }

    @Test func closingATabEndsOnlyItsOwnSharing() throws {
        let (first, second, app, peer, remote) = try scene()
        defer { close([first, second]); peer.stopAll() }
        let secondModel = second.activeViewModel
        let firstSession = try #require(app.session(for: first.activeViewModel))

        secondModel.hasUnsavedChanges = false
        second.window?.close()
        hub.pump()

        #expect(app.session(for: secondModel) == nil)
        #expect(peer.status(for: remote).devices.isEmpty)
        #expect(app.session(for: first.activeViewModel) === firstSession)
        #expect(try !liveShareIsTinted(first))
        // Nothing starts it again once its window has gone.
        add("after closing", to: secondModel)
        #expect(app.session(for: secondModel) == nil)
    }

    @Test func toolCallsStayWithTheDocumentTheyWereAskedAbout() throws {
        let first = StudioWindowController(viewModel: makeViewModel(), liveSync: LiveSyncManager(isEnabled: false)) {}
        let second = first.newTab()
        defer { close([first, second]) }
        let windows = first.windows
        var router = MCPBridgeRouter { windows.front!.activeViewModel }
        router.documentViewModel = { id in
            windows.controllers.first { $0.activeViewModel.bridgeID == id }?.activeViewModel
        }
        let asked = first.activeViewModel
        windows.reveal(second)

        _ = try router.call("add_breadboard", [:], document: asked.bridgeID)
        #expect(asked.document.breadboards.count == 1)
        #expect(second.activeViewModel.document.breadboards.isEmpty)

        asked.hasUnsavedChanges = false
        first.window?.close()
        #expect(throws: (any Error).self) { try router.call("add_breadboard", [:], document: asked.bridgeID) }
        #expect(second.activeViewModel.document.breadboards.isEmpty)
    }

    @Test func pauseAndBoardResultsAreEachWindowsOwn() throws {
        let first = StudioWindowController(viewModel: makeViewModel(), liveSync: LiveSyncManager(isEnabled: false)) {}
        let second = first.newTab()
        defer { close([first, second]) }
        first.activeViewModel.setSimulating(true)
        second.activeViewModel.setSimulating(true)
        second.activeViewModel.togglePause()
        second.activeViewModel.pcbPanel = .check

        #expect(first.activeViewModel.isPaused)
        #expect(!second.activeViewModel.isPaused)
        #expect(first.activeViewModel.pcbPanel == nil)
        first.activeViewModel.setSimulating(false)
        second.activeViewModel.setSimulating(false)
    }

    @Test func switchingTabsLeavesPanesWhereTheyWere() throws {
        let name = "BreadboardStudio.WindowOwnershipPaneTests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let first = StudioWindowController(
            viewModel: makeViewModel(), liveSync: LiveSyncManager(isEnabled: false), paneDefaults: defaults
        ) {}
        let second = first.newTab()
        defer { close([first, second]) }

        second.meterPane.setMinimised(true)
        first.windows.reveal(first)
        #expect(first.meterPane.isMinimised)
    }

    @Test func choosingProbeOpensTheMultimeter() {
        let viewModel = makeViewModel()
        #expect(!viewModel.showMultimeter)
        viewModel.tool = .probe
        #expect(viewModel.showMultimeter)
        viewModel.setMultimeterVisible(false)
        viewModel.tool = .probe
        #expect(viewModel.showMultimeter)
        // Putting the tool down leaves the readings on screen.
        viewModel.tool = .select
        #expect(viewModel.showMultimeter)
    }

    @Test(arguments: [700.0, 860, 1100])
    func theMultimeterNeverCoversTheToolThatOpensIt(height: Double) throws {
        let name = "BreadboardStudio.WindowOwnershipRailTests\(Int(height))"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = StudioWindowController(
            viewModel: makeViewModel(), liveSync: LiveSyncManager(isEnabled: false), paneDefaults: defaults
        ) {}
        defer { close([controller]) }
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1380, height: height))
        controller.activeViewModel.tool = .probe
        controller.activeViewModel.showOscilloscopeDrawer = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let root = try #require(window.contentView)
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        let rail = try #require(root.subviews.first { $0 is ToolRailView })
        #expect(!controller.meterPane.surface.isHidden)
        #expect(!rail.frame.intersects(controller.meterPane.surface.frame))
    }

    @Test func theMultimeterIsAnOptionalToolbarItem() {
        let toolbar = StudioToolbarController(viewModel: makeViewModel())
        let identifier = NSToolbarItem.Identifier("multimeter")
        #expect(!toolbar.toolbarDefaultItemIdentifiers(toolbar.toolbar).contains(identifier))
        #expect(toolbar.toolbarAllowedItemIdentifiers(toolbar.toolbar).contains(identifier))
    }
}
