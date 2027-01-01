import AppKit
import CircuitCore
import CircuitSync
import Combine

/// Every open studio window. Each shows one document; macOS's own window tabbing groups them,
/// so a tab can be reordered, pulled out or moved to another window with its document intact.
@MainActor
final class StudioWindows {
    static let tabbingIdentifier = "StudioWindow"
    static let frameName = "StudioWindow"

    /// The most recently used window first.
    private(set) var controllers: [StudioWindowController] = []
    /// One manager for every window, so two tabs never find each other as another device.
    let liveSync: LiveSyncManager
    let paneDefaults: UserDefaults
    let showSettings: () -> Void
    private var liveSyncSetting: AnyCancellable?
    private var deviceNameSetting: AnyCancellable?
    private var quitObserver: AnyCancellable?

    private static let sharingUsedKey = "studio.sync.hasBeenUsed"

    /// Call when the user opens Live Share or joins a circuit.
    func noteSharingUsed() {
        guard !paneDefaults.bool(forKey: Self.sharingUsedKey) else { return }
        paneDefaults.set(true, forKey: Self.sharingUsedKey)
        liveSync.startWaiting()
    }

    init(liveSync: LiveSyncManager? = nil, settings: StudioSettings = .shared, paneDefaults: UserDefaults = .standard,
         showSettings: @escaping () -> Void) {
        let isOwnManager = liveSync == nil
        let liveSync = liveSync ?? LiveSyncManager(isEnabled: settings.liveLANSync)
        self.liveSync = liveSync
        if isOwnManager {
            liveSync.allowsHosting = { paneDefaults.bool(forKey: Self.sharingUsedKey) }
        }
        self.paneDefaults = paneDefaults
        self.showSettings = showSettings

        liveSync.onStatusChange = { [weak self] in self?.controllers.forEach { $0.refreshLiveSync() } }
        liveSync.onJoinRequest = { [weak self] viewModel in
            self?.controller(showing: viewModel)?.presentJoinRequest()
        }
        liveSync.onUnrecoverableError = { [weak self] viewModel, lastGood in
            self?.controller(showing: viewModel)?.offerRevert(to: lastGood)
        }
        // The host's circuit opens in a tab of its own.
        liveSync.onJoinedSession = { [weak self] session in
            self?.noteSharingUsed()
            self?.open(joined: session)
        }
        liveSyncSetting = settings.$liveLANSync.dropFirst().sink { [weak liveSync] enabled in
            liveSync?.setEnabled(enabled)
        }
        // Sends any edit still waiting on the debounce.
        deviceNameSetting = settings.$shareDeviceName.dropFirst().removeDuplicates().sink { [weak liveSync] _ in
            // Published before the new value is stored.
            DispatchQueue.main.async { liveSync?.deviceNameDidChange() }
        }
        quitObserver = NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak liveSync] _ in MainActor.assumeIsolated { liveSync?.stopAll() } }
    }

    /// The window commands act on.
    var front: StudioWindowController? { controllers.first }

    func controller(for window: NSWindow?) -> StudioWindowController? {
        controllers.first { $0.window === window && window != nil }
    }

    /// The controller whose torn-off split view this is.
    func owner(ofSplitWindow window: NSWindow?) -> StudioWindowController? {
        controllers.first { $0.splitWindow?.window === window && window != nil }
    }

    func controller(showing viewModel: StudioViewModel) -> StudioWindowController? {
        controllers.first { $0.activeViewModel === viewModel }
    }

    // MARK: - Opening

    /// Makes a window for `viewModel` without showing it.
    func makeController(for viewModel: StudioViewModel, joined: DocumentSyncSession? = nil) -> StudioWindowController {
        StudioWindowController(viewModel: viewModel, windows: self, joined: joined)
    }

    /// Called by every controller as it is created.
    func add(_ controller: StudioWindowController) {
        controllers.append(controller)
    }

    /// Shows a document in a window of its own, never as a tab.
    @discardableResult
    func newWindow(for viewModel: StudioViewModel = StudioViewModel()) -> StudioWindowController {
        let previous = front
        let controller = makeController(for: viewModel)
        guard let window = controller.window else { return controller }
        if let previous {
            controller.adoptSidebars(of: previous)
            if let old = previous.window {
                window.setFrame(old.frame.offsetBy(dx: 24, dy: -24), display: false)
            }
        }
        window.tabbingMode = .disallowed
        controller.showWindow(nil)
        window.tabbingMode = .automatic
        becameMain(controller)
        return controller
    }

    /// Adds a document as a tab after `host`'s, or in a new window when there is no host.
    @discardableResult
    func newTab(
        for viewModel: StudioViewModel = StudioViewModel(), beside host: StudioWindowController? = nil,
        joined: DocumentSyncSession? = nil
    ) -> StudioWindowController {
        let host = host ?? front
        let controller = makeController(for: viewModel, joined: joined)
        guard let window = controller.window else { return controller }
        if let host, let hostWindow = host.window {
            controller.adoptSidebars(of: host)
            window.setFrame(hostWindow.frame, display: false)
            hostWindow.addTabbedWindow(window, ordered: .above)
            hostWindow.tabGroup?.selectedWindow = window
            if hostWindow.isVisible { window.makeKeyAndOrderFront(nil) }
        } else {
            controller.showWindow(nil)
        }
        becameMain(controller)
        return controller
    }

    /// Opens a file: brings forward the tab already showing it, fills an untouched tab, or adds one.
    @discardableResult
    func open(_ url: URL, from host: StudioWindowController? = nil) -> Bool {
        let target = url.standardizedFileURL
        // Synced first, so a file renamed in Finder is still recognised as already open.
        if let existing = controllers.first(where: { $0.activeViewModel.syncFileLocation()?.standardizedFileURL == target }) {
            reveal(existing)
            return true
        }
        let host = host ?? front
        if let host, host.activeViewModel.isUntouched { return host.activeViewModel.openDocument(at: url) }
        let viewModel = StudioViewModel()
        guard viewModel.openDocument(at: url) else { return false }
        if host == nil { newWindow(for: viewModel) } else { newTab(for: viewModel, beside: host) }
        return true
    }

    private func open(joined session: DocumentSyncSession) {
        let viewModel = StudioViewModel()
        viewModel.replaceDocument(session.document, url: nil, isSaved: false)
        newTab(for: viewModel, joined: session)
        viewModel.scheduleZoomToFit()
    }

    /// Selects a window's tab and brings it forward, if it is on screen at all.
    func reveal(_ controller: StudioWindowController) {
        if let window = controller.window {
            window.tabGroup?.selectedWindow = window
            if window.isVisible { window.makeKeyAndOrderFront(nil) }
        }
        becameMain(controller)
    }

    // MARK: - Window state

    func becameMain(_ controller: StudioWindowController) {
        guard let index = controllers.firstIndex(where: { $0 === controller }) else { return }
        // Switching tabs keeps the sidebars as they were: they belong to the window.
        if index != 0, let previous = front, let window = controller.window,
           previous.window?.tabbedWindows?.contains(window) == true {
            controller.adoptSidebars(of: previous)
        }
        controllers.remove(at: index)
        controllers.insert(controller, at: 0)
        controllers.forEach { $0.updateTabVisibility() }
    }

    func didClose(_ controller: StudioWindowController) {
        controllers.removeAll { $0 === controller }
        controllers.forEach { $0.updateTabVisibility() }
    }

    // MARK: - Closing

    /// Asks about every unsaved document in `candidates`. On Cancel, nothing is discarded.
    func confirm(_ candidates: [StudioWindowController], actionTitle: String) -> Bool {
        var discarded: [StudioViewModel] = []
        for controller in candidates where controller.activeViewModel.hasUnsavedChanges {
            reveal(controller)
            let viewModel = controller.activeViewModel
            guard viewModel.confirmDiscardIfNeeded(actionTitle: actionTitle) else {
                discarded.forEach { $0.hasUnsavedChanges = true }
                return false
            }
            if !viewModel.matchesSavedFile { discarded.append(viewModel) }
        }
        return true
    }

    /// Closes a window with all of its tabs.
    func closeAllTabs(with controller: StudioWindowController) {
        guard let window = controller.window else { return }
        let group = (window.tabbedWindows ?? [window]).compactMap(self.controller(for:))
        guard confirm(group, actionTitle: "closing") else { return }
        group.forEach { $0.window?.close() }
    }
}
