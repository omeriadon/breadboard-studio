import CircuitCore
import CircuitSync
import Combine
import LinkPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@available(iOS 18.0, *)
extension UIDocument.CreationIntent {
    static let newCircuit = UIDocument.CreationIntent("com.breadboardstudio.intent.newCircuit")
    static let fromTemplate = UIDocument.CreationIntent("com.breadboardstudio.intent.fromTemplate")
}

/// Native iOS 18+ / 26+ / 27+ `UIDocumentViewController` root for Breadboard Studio.
/// Presents Apple's Pages/Keynote/Freeform-style launch experience (`launchOptions` +
/// `UIDocumentBrowserViewController`), and embeds `AdaptiveWorkspaceView` with full native
/// `UINavigationBar` document title menu (Rename, Move, Duplicate, Export, Share, Print)
/// when a `.breadboard` circuit is open.
@MainActor
final class BreadboardDocumentViewController: UIDocumentViewController {
    private lazy var browser: UIDocumentBrowserViewController = {
        let browser = UIDocumentBrowserViewController(forOpening: [.breadboard])
        browser.allowsDocumentCreation = true
        browser.allowsPickingMultipleItems = false
        browser.delegate = self
        // From iOS 18 the launch screen around the browser has its own Join button.
        if #unavailable(iOS 18.0) {
            browser.additionalTrailingNavigationBarButtonItems = [joinNetworkItem()]
        }
        return browser
    }()
    private var workspaceHost: UIHostingController<AdaptiveWorkspaceView>?
    private var editorModel: EditorModel?
    private var chromeController: WorkspaceChromeController?
    private var workspaceObservers: Set<AnyCancellable> = []
    /// Popovers hang from these.
    private weak var syncItem: UIBarButtonItem?
    private weak var settingsItem: UIBarButtonItem?
    /// The way back to the circuits before iOS 18.
    private weak var circuitsItem: UIBarButtonItem?
    private var settingsObserver: AnyCancellable?
    private var hasPresentedLegacyBrowser = false
    private var hasConfiguredLaunchOptions = false
    /// A session that joined a host, waiting for its file to open.
    private var pendingJoin: DocumentSyncSession?
    /// Monotonically increasing counter so superseded async opens are discarded cleanly.
    private var openGeneration = 0
    /// A file handed over from outside, waiting for the screen to be up.
    private var pendingExternalFile: (url: URL, inPlace: Bool)?
    private var isOpeningExternalFile = false
    private var hasAppeared = false
    /// Security-scoped access to the open file, when it lives outside the app's folders.
    private var scopedURL: URL?

    override var document: UIDocument? {
        didSet {
            if oldValue !== document {
                teardownActiveWorkspace()
                let container: UIViewController = navigationController ?? self
                container.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
    }

    /// On its side a phone is too short for the launch screen, and the system shows a bare file
    /// browser without the app's own buttons. An open circuit turns freely, and so does a phone
    /// that unfolds to a larger screen.
    var allowedOrientations: UIInterfaceOrientationMask {
        guard UIDevice.current.userInterfaceIdiom == .phone, document == nil else { return .all }
        let screen = viewIfLoaded?.window?.windowScene?.screen.bounds.size ?? UIScreen.main.bounds.size
        return min(screen.width, screen.height) < 500 ? .portrait : .all
    }

    override init(document: UIDocument? = nil) {
        super.init(document: document)
        configureLaunchOptionsIfNeeded()
    }

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        configureLaunchOptionsIfNeeded()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        edgesForExtendedLayout = .all
        extendedLayoutIncludesOpaqueBars = true
        observeThemePreference()
        navigationItem.rightBarButtonItem = joinNetworkItem()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        makeNavigationBarTransparent()
    }

    /// Leaves only the floating bar buttons over the canvas.
    private func makeNavigationBarTransparent() {
        guard let bar = navigationController?.navigationBar else { return }
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        bar.standardAppearance = appearance
        bar.compactAppearance = appearance
        bar.scrollEdgeAppearance = appearance
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        // After the launch screen has finished appearing, or it can cover the document again.
        Task { @MainActor [weak self] in self?.openPendingExternalFile() }
        if #unavailable(iOS 18.0), document == nil, !isOpeningExternalFile,
           !hasPresentedLegacyBrowser, presentedViewController == nil {
            hasPresentedLegacyBrowser = true
            presentBrowser(animated: false)
        }
    }

    /// Before iOS 18 `UIDocumentViewController` offers a plain file picker, which can neither make a
    /// new circuit nor show the templates. The app's own browser takes its place.
    override func present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
        if #unavailable(iOS 18.0), controller !== browser,
           controller is UIDocumentPickerViewController || controller is UIDocumentBrowserViewController {
            // With a circuit open or on its way, the browser would only cover it.
            if document == nil, !isOpeningExternalFile {
                hasPresentedLegacyBrowser = true
                presentBrowser(animated: false)
            }
            completion?()
            return
        }
        super.present(controller, animated: animated, completion: completion)
    }

    /// Before iOS 18 there is no launch screen, so the file browser covers the window instead.
    private func presentBrowser(animated: Bool) {
        browser.modalPresentationStyle = .fullScreen
        present(browser, animated: animated)
    }

    private func dismissBrowser() {
        guard presentedViewController === browser, !browser.isBeingDismissed else { return }
        // UIKit ignores a dismissal while the browser is still on its way in.
        if browser.isBeingPresented, let coordinator = browser.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, document != nil else { return }
                    dismissBrowser()
                }
            }
        } else {
            browser.dismiss(animated: true)
        }
    }

    /// A file that would not open leaves nothing on screen before iOS 18.
    private func presentBrowserIfEmpty() {
        guard #unavailable(iOS 18.0), document == nil, presentedViewController == nil else { return }
        hasPresentedLegacyBrowser = true
        presentBrowser(animated: false)
    }

    private func returnToBrowser() {
        let closing = document
        let scope = scopedURL
        scopedURL = nil
        document = nil
        if let closing, !closing.documentState.contains(.closed) {
            close(closing, releasing: scope)
        } else {
            scope?.stopAccessingSecurityScopedResource()
        }
        if presentedViewController != nil {
            dismiss(animated: false) { [weak self] in self?.presentBrowser(animated: true) }
        } else {
            presentBrowser(animated: true)
        }
    }

    // MARK: - Launch Options (iOS 18+ / 27+)

    private func configureLaunchOptionsIfNeeded() {
        guard !hasConfiguredLaunchOptions else { return }
        hasConfiguredLaunchOptions = true
        guard #available(iOS 18.0, *) else { return }

        let options = UIDocumentViewController.LaunchOptions()

        // `LaunchHeroView` shows the icon and name instead.
        options.title = ""
        if #available(iOS 27.0, *) {
            options.subtitle = nil
        }

        options.browserViewController = browser

        let newCircuitAction = UIDocumentViewController.LaunchOptions.createDocumentAction(withIntent: .newCircuit)
        newCircuitAction.title = "New Circuit"
        options.primaryAction = newCircuitAction

        let templatesAction = UIDocumentViewController.LaunchOptions.createDocumentAction(withIntent: .fromTemplate)
        templatesAction.title = "Starter Templates"
        options.secondaryAction = templatesAction

        var backgroundConfig = UIBackgroundConfiguration.clear()
        backgroundConfig.customView = LaunchBackgroundView()
        options.background = backgroundConfig

        let hero = LaunchHeroView()
        hero.onJoin = { [weak self] in self?.presentJoinNetwork(from: nil) }
        options.foregroundAccessoryView = hero

        self.launchOptions = options
    }

    private func observeThemePreference() {
        applyThemePreference()
        settingsObserver = StudioSettings.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyThemePreference()
            }
    }

    private func applyThemePreference() {
        let style: UIUserInterfaceStyle = switch StudioSettings.shared.effectiveTheme {
        case .system: .unspecified
        case .dark: .dark
        case .light: .light
        }
        overrideUserInterfaceStyle = style
        navigationController?.overrideUserInterfaceStyle = style
    }

    // MARK: - Document Lifecycle

    override func documentDidOpen() {
        super.documentDidOpen()
        guard let breadboardDoc = document as? BreadboardUIDocument else { return }
        mountWorkspaceIfNeeded(for: breadboardDoc)
    }

    private func mountWorkspaceIfNeeded(for breadboardDoc: BreadboardUIDocument) {
        if editorModel?.file === breadboardDoc {
            refreshDocumentNavigationItem()
            return
        }

        teardownActiveWorkspace()

        let joined = pendingJoin?.documentID == breadboardDoc.circuit.id ? pendingJoin : nil
        if joined != nil { pendingJoin = nil }
        // A join for some other circuit must not stay connected behind this one.
        pendingJoin?.stop()
        pendingJoin = nil
        let model = EditorModel(file: breadboardDoc, joined: joined)
        let chrome = WorkspaceChromeController()
        model.sync.presenter = { [weak self] in
            guard let self, view.window != nil else { return nil }
            return topmostViewController(from: self)
        }
        breadboardDoc.onStateChange = { [weak self, weak breadboardDoc] state in
            guard let self, let breadboardDoc else { return }
            if state.contains(.inConflict) {
                breadboardDoc.resolveConflictsKeepingCurrent()
            }
            self.refreshDocumentNavigationItem()
        }

        let workspace = AdaptiveWorkspaceView(model: model, settings: model.settings, chrome: chrome)

        let host = UIHostingController(rootView: workspace)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear

        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)

        self.editorModel = model
        self.chromeController = chrome
        self.workspaceHost = host

        observeWorkspaceToolbar(model: model, chrome: chrome)
        refreshDocumentNavigationItem()
        refreshWorkspaceToolbar()
    }

    override func navigationItemDidUpdate() {
        super.navigationItemDidUpdate()
        refreshDocumentNavigationItem()
        // Before iOS 18 each update puts a "Documents" button in place of the app's own.
        if #unavailable(iOS 18.0), editorModel != nil,
           circuitsItem == nil || navigationItem.leftBarButtonItems?.first !== circuitsItem {
            refreshWorkspaceToolbar()
        }
    }

    private func refreshDocumentNavigationItem() {
        guard let fileURL = document?.fileURL else { return }

        let properties = navigationItem.documentProperties ?? UIDocumentProperties(url: fileURL)
        // An icon makes Quick Look render the file's raw JSON over the navigation bar.
        properties.wantsIconRepresentation = false
        // The title menu's header would otherwise show the same JSON as a thumbnail.
        let metadata = LPLinkMetadata()
        metadata.originalURL = fileURL
        metadata.url = fileURL
        metadata.title = fileURL.deletingPathExtension().lastPathComponent
        if let icon = UIImage(systemName: "cpu") {
            metadata.iconProvider = NSItemProvider(object: icon)
        }
        properties.metadata = metadata
        properties.activityViewControllerProvider = {
            UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        }
        properties.dragItemsProvider = { _ in
            let provider = NSItemProvider(contentsOf: fileURL) ?? NSItemProvider()
            return [UIDragItem(itemProvider: provider)]
        }
        navigationItem.documentProperties = properties
        if #unavailable(iOS 18.0) {
            navigationItem.title = metadata.title
        }
    }

    private func teardownActiveWorkspace() {
        workspaceObservers.removeAll()
        chromeController = nil
        editorModel?.detach()
        editorModel = nil

        if let host = workspaceHost {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            workspaceHost = nil
        }
        navigationItem.leftBarButtonItems = nil
        navigationItem.rightBarButtonItems = nil
        navigationItem.pinnedTrailingGroup = nil
        syncItem = nil
        settingsItem = nil
    }

    private func observeWorkspaceToolbar(model: EditorModel, chrome: WorkspaceChromeController) {
        workspaceObservers.removeAll()
        let scheduleRefresh: () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshWorkspaceToolbar()
            }
        }
        chrome.objectWillChange
            .sink { _ in scheduleRefresh() }
            .store(in: &workspaceObservers)
        model.$canUndo
            .removeDuplicates()
            .sink { _ in scheduleRefresh() }
            .store(in: &workspaceObservers)
        model.$canRedo
            .removeDuplicates()
            .sink { _ in scheduleRefresh() }
            .store(in: &workspaceObservers)
        model.sync.objectWillChange
            .sink { _ in scheduleRefresh() }
            .store(in: &workspaceObservers)
    }

    private func refreshWorkspaceToolbar() {
        guard let model = editorModel, let chrome = chromeController else { return }

        let activeTint = UIColor(red: 0, green: 0.478, blue: 1.0, alpha: 1.0)
        navigationItem.leftItemsSupplementBackButton = true

        func item(
            _ title: String,
            _ symbol: String,
            isOn: Bool = false,
            isEnabled: Bool = true,
            action: @escaping () -> Void
        ) -> UIBarButtonItem {
            let item = UIBarButtonItem(
                image: UIImage(systemName: symbol),
                primaryAction: UIAction(title: title) { _ in action() }
            )
            item.isEnabled = isEnabled
            item.tintColor = isOn ? activeTint : nil
            if isOn, #available(iOS 26.0, *) { item.style = .prominent }
            item.accessibilityLabel = title
            // Setting traits replaces the ones UIKit derives, so a disabled button has to say so itself.
            var traits: UIAccessibilityTraits = [.button]
            if isOn { traits.insert(.selected) }
            if !isEnabled { traits.insert(.notEnabled) }
            item.accessibilityTraits = traits
            return item
        }

        let syncSymbol = model.sync.errorMessage != nil
            ? "exclamationmark.triangle"
            : model.sync.isRunning
                ? "antenna.radiowaves.left.and.right"
                : "antenna.radiowaves.left.and.right.slash"
        let sync = item("Live Share", syncSymbol) { [weak self] in self?.presentLiveShare() }
        if model.sync.errorMessage != nil {
            sync.tintColor = .systemOrange
        } else if model.sync.isActive {
            if #available(iOS 26.0, *) { sync.style = .prominent }
            sync.tintColor = activeTint
        }
        sync.isSelected = model.sync.isActive
        let settings = item("Settings", "gearshape") { [weak self] in self?.presentSettings() }
        syncItem = sync
        settingsItem = settings

        var leading: [UIBarButtonItem] = []
        var trailing: [UIBarButtonItem] = []
        var pinned: [UIBarButtonItem] = []
        // UIKit lays out right bar button items right to left.
        if chrome.arrangement == .wide {
            leading = [item("Library", "sidebar.left", isOn: chrome.showsLibrary) { [weak chrome] in
                chrome?.showsLibrary.toggle()
            }]
            trailing = [
                item("Inspector", "sidebar.right", isOn: chrome.showsInspector) { [weak chrome] in
                    chrome?.showsInspector.toggle()
                },
                .fixedSpace(12), settings, sync
            ]
        } else {
            // Pinned items never move into the overflow menu; a long circuit name shortens instead.
            pinned = [
                item("Panels", "list.bullet.rectangle", isOn: chrome.showsPanel) { [weak chrome] in
                    chrome?.showsPanel.toggle()
                },
                sync, settings
            ]
        }
        // A smaller window has these in its bar of tools.
        if chrome.canEdit, chrome.arrangement == .wide {
            let undo = item("Undo", "arrow.uturn.backward", isEnabled: model.canUndo) { [weak model] in model?.undo() }
            let redo = item("Redo", "arrow.uturn.forward", isEnabled: model.canRedo) { [weak model] in model?.redo() }
            trailing += [.fixedSpace(12), redo, undo]
        }
        // From iOS 18 the system puts its own way back to the circuits here.
        if #unavailable(iOS 18.0) {
            let circuits = item("Circuits", "chevron.backward") { [weak self] in self?.returnToBrowser() }
            circuitsItem = circuits
            leading.insert(circuits, at: 0)
        }
        navigationItem.leftBarButtonItems = leading.isEmpty ? nil : leading
        navigationItem.rightBarButtonItems = trailing
        navigationItem.pinnedTrailingGroup = pinned.isEmpty
            ? nil : UIBarButtonItemGroup(barButtonItems: pinned, representativeItem: nil)
    }

    // MARK: - Popovers

    /// A popover from the button on a wide window; UIKit makes it a sheet on a narrow one.
    private func presentAttached(_ host: UIViewController, to item: UIBarButtonItem?, size: CGSize) {
        host.preferredContentSize = size
        host.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        let present = { [weak self] in
            guard let self else { return }
            if let item, item.image != nil {
                host.modalPresentationStyle = .popover
                host.popoverPresentationController?.sourceItem = item
            } else {
                host.modalPresentationStyle = .formSheet
            }
            self.present(host, animated: true)
        }
        // The panels sheet gives way.
        chromeController?.showsPanel = false
        if presentedViewController != nil {
            dismiss(animated: true, completion: present)
        } else {
            present()
        }
    }

    private func presentLiveShare() {
        guard let model = editorModel else { return }
        model.sync.refresh()
        weak var sheetHost: UIViewController?
        let sheet = LiveSyncSheet(
            sync: model.sync,
            isOn: Binding(get: { [weak model] in model?.isSharing ?? false }, set: { [weak model] in model?.setSharing($0) })
        ) { [weak self] session in
            // The circuit is swapped only once the popover is gone.
            sheetHost?.dismiss(animated: true) { self?.openJoined(session) }
        }
        let host = UIHostingController(rootView: sheet)
        sheetHost = host
        presentAttached(host, to: syncItem, size: CGSize(width: 380, height: 520))
    }

    private func presentSettings() {
        guard let model = editorModel else { return }
        let host = UIHostingController(rootView: LuminareIOSSettingsView(
            model: model, settings: model.settings,
            isWide: traitCollection.horizontalSizeClass == .regular && view.bounds.width >= 600
        ))
        presentAttached(host, to: settingsItem, size: CGSize(width: 700, height: 680))
    }

    // MARK: - Opening Documents

    /// Opens a `.breadboard` file that was picked, imported, or created for a joined session.
    ///
    /// Opens the `BreadboardUIDocument` before assigning `self.document` so `UIDocumentViewController`
    /// never races its own internal open on `com.apple.uikit.documentviewcontroller` against an
    /// explicit `openDocument(completionHandler:)` call (which triggers an assertion crash in
    /// `-[UIDocument openWithCompletionHandler:]` when the view controller is already visible).
    func openDocument(at url: URL, scopedURL newScope: URL? = nil) {
        openGeneration += 1
        let generation = openGeneration
        Task { @MainActor [weak self] in
            // `UIDocument` isn't Sendable; ownership stays exclusively within this task until
            // `open()` finishes and hands the opened document to `self.document`.
            nonisolated(unsafe) let doc = BreadboardUIDocument(fileURL: url)
            let success = await doc.open()
            guard let self, self.openGeneration == generation else {
                if success { _ = await doc.close() }
                newScope?.stopAccessingSecurityScopedResource()
                return
            }
            self.isOpeningExternalFile = false
            guard success else {
                newScope?.stopAccessingSecurityScopedResource()
                self.pendingJoin?.stop()
                self.pendingJoin = nil
                self.presentBrowserIfEmpty()
                self.showError(doc.isFromNewerVersion
                    ? CircuitDocumentError.newerVersion.localizedDescription
                    : "“\(url.lastPathComponent)” couldn’t be opened.")
                return
            }
            self.dismissBrowser()
            let previous = self.document
            let previousScope = self.scopedURL
            self.scopedURL = newScope
            self.document = doc
            self.mountWorkspaceIfNeeded(for: doc)
            if let previous, !previous.documentState.contains(.closed) {
                // Its last changes are saved on closing, so access ends after that.
                self.close(previous, releasing: previousScope)
            } else {
                previousScope?.stopAccessingSecurityScopedResource()
            }
        }
    }

    /// A file's last changes are saved on closing, so access to it ends after that.
    private func close(_ document: UIDocument, releasing scope: URL?) {
        document.close { _ in scope?.stopAccessingSecurityScopedResource() }
    }

    /// Handles `.breadboard` URLs delivered from Files, AirDrop or Mail via `SceneDelegate`.
    /// At a cold launch they arrive before the screen is up, so they wait for it.
    func openExternalDocument(at url: URL, inPlace: Bool) {
        pendingExternalFile = (url, inPlace)
        isOpeningExternalFile = true
        openPendingExternalFile()
    }

    private func openPendingExternalFile() {
        guard hasAppeared, let file = pendingExternalFile else { return }
        pendingExternalFile = nil
        let isScoped = file.url.startAccessingSecurityScopedResource()
        do {
            // A file that can be edited where it is never gets copied.
            let target = try file.inPlace ? file.url : importedCopy(of: file.url)
            let keepsScope = isScoped && file.inPlace
            if isScoped, !keepsScope { file.url.stopAccessingSecurityScopedResource() }
            if let document, !document.documentState.contains(.closed),
               document.fileURL.resolvingSymlinksInPath() == target.resolvingSymlinksInPath() {
                if keepsScope { file.url.stopAccessingSecurityScopedResource() }
                isOpeningExternalFile = false
                return
            }
            openDocument(at: target, scopedURL: keepsScope ? file.url : nil)
        } catch {
            if isScoped { file.url.stopAccessingSecurityScopedResource() }
            isOpeningExternalFile = false
            presentBrowserIfEmpty()
            showError(error.localizedDescription)
        }
    }

    /// Copies a file the system only lends into Documents, reusing an identical earlier copy
    /// and never overwriting any other file.
    private func importedCopy(of source: URL) throws -> URL {
        let documents = URL.documentsDirectory.resolvingSymlinksInPath()
        let inbox = documents.appending(path: "Inbox").path + "/"
        let path = source.resolvingSymlinksInPath().path
        let isInInbox = path.hasPrefix(inbox)
        if path.hasPrefix(documents.path + "/"), !isInInbox { return source }

        let data = try Data(contentsOf: source)
        let base = source.deletingPathExtension().lastPathComponent
        var target = documents.appending(path: source.lastPathComponent)
        var number = 2
        while FileManager.default.fileExists(atPath: target.path), (try? Data(contentsOf: target)) != data {
            target = documents.appending(path: "\(base) \(number).\(source.pathExtension)")
            number += 1
        }
        if !FileManager.default.fileExists(atPath: target.path) {
            try data.write(to: target, options: .withoutOverwriting)
        }
        // The Inbox copy is the system's handover, not a file anyone keeps.
        if isInInbox { try? FileManager.default.removeItem(at: source) }
        return target
    }

    // MARK: - Join Network

    private func joinNetworkItem() -> UIBarButtonItem {
        // With a title alone the file browser folds this into its overflow menu.
        let item = UIBarButtonItem(
            title: "Join a Circuit",
            image: UIImage(systemName: "person.2.wave.2"),
            primaryAction: nil
        )
        item.primaryAction = UIAction(title: "Join a Circuit") { [weak self, weak item] _ in
            self?.presentJoinNetwork(from: item)
        }
        item.accessibilityLabel = "Join a Circuit"
        return item
    }

    private func presentJoinNetwork(from item: UIBarButtonItem?) {
        weak var sheetHost: UIHostingController<JoinNetworkSheet>?
        let sheet = JoinNetworkSheet(
            onJoined: { [weak self] session in
                if let host = sheetHost, !host.isBeingDismissed {
                    host.dismiss(animated: true) {
                        Task { @MainActor in
                            guard let self else {
                                session.stop()
                                return
                            }
                            self.openJoined(session)
                        }
                    }
                } else {
                    Task { @MainActor in
                        guard let self else {
                            session.stop()
                            return
                        }
                        self.openJoined(session)
                    }
                }
            },
            onCancel: {
                sheetHost?.dismiss(animated: true)
            }
        )
        let host = UIHostingController(rootView: sheet)
        sheetHost = host
        host.preferredContentSize = CGSize(width: 380, height: 480)
        host.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        let presenter = topmostViewController(from: self)
        guard !presenter.isBeingDismissed, !presenter.isBeingPresented else { return }
        host.modalPresentationStyle = .popover
        // On the launch screen the button's bar belongs to the file browser, and a popover
        // anchored to it never appears.
        if let item, document != nil {
            host.popoverPresentationController?.sourceItem = item
        } else {
            host.modalPresentationStyle = .formSheet
        }
        presenter.present(host, animated: true)
    }

    /// The host's circuit opens as a file of its own, so it stays after the session ends.
    private func openJoined(_ session: DocumentSyncSession) {
        do {
            let url = try writeSharedDocument(session.document)
            pendingJoin?.stop()
            pendingJoin = session
            guard let current = document else { return openDocument(at: url) }
            teardownActiveWorkspace()
            current.close { [weak self] _ in
                Task { @MainActor in
                    guard let self else {
                        session.stop()
                        return
                    }
                    self.openDocument(at: url)
                }
            }
        } catch {
            session.stop()
            showError(error.localizedDescription)
        }
    }

    /// Reuses the earlier copy of the same circuit, and never overwrites any other file.
    private func writeSharedDocument(_ circuit: CircuitDocument) throws -> URL {
        let title = circuit.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (title.isEmpty ? "Shared Circuit" : title) + " (Shared)"
        var url = URL.documentsDirectory.appending(path: base + ".breadboard")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path),
              (try? CircuitDocument.decodeJSON(Data(contentsOf: url)))?.id != circuit.id {
            url = URL.documentsDirectory.appending(path: "\(base) \(number).breadboard")
            number += 1
        }
        try circuit.encodeJSON().write(to: url, options: .atomic)
        return url
    }

    // MARK: - Template Picker & File Creation

    private func presentStarterTemplates(
        from presenter: UIViewController,
        importHandler: @escaping (URL?, UIDocumentBrowserViewController.ImportMode) -> Void
    ) {
        var didComplete = false
        let finish: (URL?, UIDocumentBrowserViewController.ImportMode) -> Void = { url, mode in
            guard !didComplete else { return }
            didComplete = true
            importHandler(url, mode)
        }

        var sheetHost: UIHostingController<StarterTemplatesSheet>?
        let sheet = StarterTemplatesSheet(
            onSelect: { [weak self] template in
                sheetHost?.dismiss(animated: true) {
                    MainActor.assumeIsolated {
                        guard let self else {
                            finish(nil, .none)
                            return
                        }
                        do {
                            let url = try self.writeTemporaryDocument(from: template)
                            finish(url, .move)
                        } catch {
                            self.showError(error.localizedDescription)
                            finish(nil, .none)
                        }
                    }
                }
            },
            onCancel: {
                sheetHost?.dismiss(animated: true) {
                    finish(nil, .none)
                }
            }
        )

        let host = UIHostingController(rootView: sheet)
        host.modalPresentationStyle = .formSheet
        host.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        let dismissDelegate = SheetDismissCoordinator {
            finish(nil, .none)
        }
        host.presentationController?.delegate = dismissDelegate
        // Retain the dismiss delegate for the lifetime of the presented sheet.
        objc_setAssociatedObject(
            host,
            &SheetDismissCoordinator.associatedKey,
            dismissDelegate,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        sheetHost = host

        let anchor = topmostViewController(from: presenter)
        anchor.present(host, animated: true)
    }

    private func writeBlankTemporaryDocument() throws -> URL {
        var document = CircuitDocument(title: "Untitled Circuit")
        // A new circuit gets a random identity, so two blank files never sync with each other.
        document.id = UUID()
        document.resolvedUnits = StudioSettings.shared.newDocumentUnits
        let url = URL.temporaryDirectory.appending(path: "Untitled Circuit.breadboard")
        try document.encodeJSON().write(to: url, options: .atomic)
        return url
    }

    private func writeTemporaryDocument(from template: CircuitTemplate) throws -> URL {
        var document = template.build()
        document.id = UUID()
        document.resolvedUnits = StudioSettings.shared.newDocumentUnits
        let sanitized = template.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let filename = (sanitized.isEmpty ? "Starter Circuit" : sanitized) + ".breadboard"
        let url = URL.temporaryDirectory.appending(path: filename)
        try document.encodeJSON().write(to: url, options: .atomic)
        return url
    }

    private func topmostViewController(from root: UIViewController) -> UIViewController {
        var current: UIViewController = root.view.window != nil ? root : (view.window?.rootViewController ?? self)
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: "Couldn’t Open Circuit", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        topmostViewController(from: self).present(alert, animated: true)
    }
}

// MARK: - UIDocumentBrowserViewControllerDelegate

extension BreadboardDocumentViewController: @MainActor UIDocumentBrowserViewControllerDelegate {
    func documentBrowser(
        _ controller: UIDocumentBrowserViewController,
        didRequestDocumentCreationWithHandler importHandler: @escaping (URL?, UIDocumentBrowserViewController.ImportMode) -> Void
    ) {
        if #available(iOS 18.0, *), controller.activeDocumentCreationIntent == .fromTemplate {
            presentStarterTemplates(from: controller, importHandler: importHandler)
            return
        }
        // Before iOS 18 the browser has one button for both.
        if #unavailable(iOS 18.0) {
            let choice = UIAlertController(title: "New Circuit", message: nil, preferredStyle: .alert)
            choice.addAction(UIAlertAction(title: "Blank Circuit", style: .default) { [weak self] _ in
                self?.createBlankDocument(importHandler)
            })
            choice.addAction(UIAlertAction(title: "Starter Templates", style: .default) { [weak self] _ in
                self?.presentStarterTemplates(from: controller, importHandler: importHandler)
            })
            choice.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in importHandler(nil, .none) })
            controller.present(choice, animated: true)
            return
        }
        createBlankDocument(importHandler)
    }

    private func createBlankDocument(_ importHandler: (URL?, UIDocumentBrowserViewController.ImportMode) -> Void) {
        do {
            let url = try writeBlankTemporaryDocument()
            importHandler(url, .move)
        } catch {
            showError(error.localizedDescription)
            importHandler(nil, .none)
        }
    }

    func documentBrowser(_ controller: UIDocumentBrowserViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        openDocument(at: url)
    }

    func documentBrowser(
        _ controller: UIDocumentBrowserViewController,
        didImportDocumentAt sourceURL: URL,
        toDestinationURL destinationURL: URL
    ) {
        openDocument(at: destinationURL)
    }

    func documentBrowser(
        _ controller: UIDocumentBrowserViewController,
        failedToImportDocumentAt documentURL: URL,
        error: (any Error)?
    ) {
        showError(error?.localizedDescription ?? "The circuit couldn’t be imported.")
    }
}

// MARK: - Sheet Dismiss Coordinator

@MainActor
private final class SheetDismissCoordinator: NSObject, UIAdaptivePresentationControllerDelegate {
    nonisolated(unsafe) static var associatedKey: UInt8 = 0
    private let onDismiss: () -> Void

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        onDismiss()
    }
}
