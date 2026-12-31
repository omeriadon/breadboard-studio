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
        browser.additionalTrailingNavigationBarButtonItems = [joinNetworkItem()]
        return browser
    }()
    private var workspaceHost: UIHostingController<AdaptiveWorkspaceView>?
    private var editorModel: EditorModel?
    private var chromeController: WorkspaceChromeController?
    private var workspaceObservers: Set<AnyCancellable> = []
    private var settingsObserver: AnyCancellable?
    private var hasPresentedLegacyBrowser = false
    private var hasConfiguredLaunchOptions = false
    /// A session that joined a host, waiting for its file to open.
    private var pendingJoin: DocumentSyncSession?
    /// Monotonically increasing counter so superseded async opens are discarded cleanly.
    private var openGeneration = 0

    override var document: UIDocument? {
        didSet {
            if oldValue !== document {
                teardownActiveWorkspace()
            }
        }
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
        if #unavailable(iOS 18.0), document == nil, !hasPresentedLegacyBrowser, presentedViewController == nil {
            hasPresentedLegacyBrowser = true
            browser.modalPresentationStyle = .fullScreen
            present(browser, animated: false)
        }
    }

    // MARK: - Launch Options (iOS 18+ / 27+)

    private func configureLaunchOptionsIfNeeded() {
        guard !hasConfiguredLaunchOptions else { return }
        hasConfiguredLaunchOptions = true
        guard #available(iOS 18.0, *) else { return }

        let options = UIDocumentViewController.LaunchOptions()

        // Clear the plain default title/subtitle so our custom-crafted hero lockup
        // (app icon + gradient display title + SF Mono STUDIO badge + tagline) owns the hero space.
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
        backgroundConfig.customView = LaunchBlueprintBackgroundView()
        options.background = backgroundConfig

        options.foregroundAccessoryView = LaunchHeroLockupView()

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

        let workspace = AdaptiveWorkspaceView(
            model: model,
            settings: model.settings,
            chrome: chrome,
            showsNavigationChrome: false,
            onClose: { [weak self] in
                self?.closeCurrentDocument()
            },
            onJoined: { [weak self] session in
                self?.openJoined(session)
            }
        )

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

        if chrome.mode == .fullEditor {
            let libraryItem = UIBarButtonItem(
                image: UIImage(systemName: "sidebar.left"),
                primaryAction: UIAction(title: "Library") { [weak chrome] _ in
                    chrome?.onToggleLibrary?()
                }
            )
            libraryItem.tintColor = chrome.showsLibrary ? activeTint : nil
            libraryItem.accessibilityLabel = "Library"
            libraryItem.accessibilityTraits = chrome.showsLibrary ? [.button, .selected] : [.button]
            navigationItem.leftBarButtonItems = [libraryItem]
        } else {
            navigationItem.leftBarButtonItems = nil
        }

        let syncSymbol = model.sync.errorMessage != nil
            ? "exclamationmark.triangle"
            : model.sync.isRunning
                ? "antenna.radiowaves.left.and.right"
                : "antenna.radiowaves.left.and.right.slash"
        let syncItem = UIBarButtonItem(
            image: UIImage(systemName: syncSymbol),
            primaryAction: UIAction(title: "Live Share") { [weak chrome] _ in
                chrome?.onShowSync?()
            }
        )
        if model.sync.errorMessage != nil {
            syncItem.tintColor = .systemOrange
        } else if model.sync.isActive {
            if #available(iOS 26.0, *) { syncItem.style = .prominent }
            syncItem.tintColor = activeTint
        }
        syncItem.accessibilityLabel = "Live Share"
        syncItem.isSelected = model.sync.isActive

        let zoomItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.up.left.and.down.right.magnifyingglass"),
            primaryAction: UIAction(title: "Zoom to Fit") { [weak chrome] _ in
                chrome?.onZoomToFit?()
            }
        )
        zoomItem.accessibilityLabel = "Zoom to Fit"

        let outlineItem = UIBarButtonItem(
            image: UIImage(systemName: "list.bullet.rectangle"),
            primaryAction: UIAction(title: "Outline") { [weak chrome] _ in
                chrome?.onShowOutline?()
            }
        )
        outlineItem.accessibilityLabel = "Outline"

        let settingsItem = UIBarButtonItem(
            image: UIImage(systemName: "gearshape"),
            primaryAction: UIAction(title: "Settings") { [weak chrome] _ in
                chrome?.onShowSettings?()
            }
        )
        settingsItem.accessibilityLabel = "Settings"

        if chrome.mode == .fullEditor {
            let undoItem = UIBarButtonItem(
                image: UIImage(systemName: "arrow.uturn.backward"),
                primaryAction: UIAction(title: "Undo") { [weak model] _ in
                    model?.undo()
                }
            )
            undoItem.isEnabled = model.canUndo
            undoItem.accessibilityLabel = "Undo"

            let redoItem = UIBarButtonItem(
                image: UIImage(systemName: "arrow.uturn.forward"),
                primaryAction: UIAction(title: "Redo") { [weak model] _ in
                    model?.redo()
                }
            )
            redoItem.isEnabled = model.canRedo
            redoItem.accessibilityLabel = "Redo"

            let inspectorItem = UIBarButtonItem(
                image: UIImage(systemName: "sidebar.right"),
                primaryAction: UIAction(title: "Inspector") { [weak chrome] _ in
                    chrome?.onToggleInspector?()
                }
            )
            inspectorItem.tintColor = chrome.showsInspector ? activeTint : nil
            inspectorItem.accessibilityLabel = "Inspector"
            inspectorItem.accessibilityTraits = chrome.showsInspector ? [.button, .selected] : [.button]

            // UIKit lays out rightBarButtonItems right-to-left; fixedSpace splits them into clean Liquid Glass groups.
            navigationItem.rightBarButtonItems = [
                inspectorItem,
                .fixedSpace(12),
                settingsItem,
                outlineItem,
                zoomItem,
                syncItem,
                .fixedSpace(12),
                redoItem,
                undoItem
            ]
        } else {
            navigationItem.rightBarButtonItems = [
                settingsItem,
                outlineItem,
                zoomItem,
                syncItem
            ]
        }
    }

    private func closeCurrentDocument() {
        teardownActiveWorkspace()
        navigationItem.rightBarButtonItem = joinNetworkItem()
        if let current = document {
            current.close { [weak self] _ in
                Task { @MainActor in
                    self?.document = nil
                    if #unavailable(iOS 18.0), let self, self.presentedViewController == nil {
                        self.browser.modalPresentationStyle = .fullScreen
                        self.present(self.browser, animated: true)
                    }
                }
            }
        }
    }

    // MARK: - Opening Documents

    /// Opens a `.breadboard` file that was picked, imported, or created for a joined session.
    ///
    /// Opens the `BreadboardUIDocument` before assigning `self.document` so `UIDocumentViewController`
    /// never races its own internal open on `com.apple.uikit.documentviewcontroller` against an
    /// explicit `openDocument(completionHandler:)` call (which triggers an assertion crash in
    /// `-[UIDocument openWithCompletionHandler:]` when the view controller is already visible).
    func openDocument(at url: URL) {
        openGeneration += 1
        let generation = openGeneration
        Task { @MainActor [weak self] in
            // `UIDocument` isn't Sendable; ownership stays exclusively within this task until
            // `open()` finishes and hands the opened document to `self.document`.
            nonisolated(unsafe) let doc = BreadboardUIDocument(fileURL: url)
            let success = await doc.open()
            guard let self, self.openGeneration == generation else {
                if success { _ = await doc.close() }
                return
            }
            guard success else {
                self.pendingJoin?.stop()
                self.pendingJoin = nil
                self.showError("“\(url.lastPathComponent)” couldn’t be opened.")
                return
            }
            if self.presentedViewController === self.browser, !self.browser.isBeingDismissed {
                self.browser.dismiss(animated: true)
            }
            self.document = doc
            self.mountWorkspaceIfNeeded(for: doc)
        }
    }

    /// Handles `.breadboard` URLs delivered from Files, AirDrop, or Mail via `SceneDelegate`.
    func openExternalDocument(at url: URL) {
        browser.revealDocument(at: url, importIfNeeded: true) { [weak self] revealedURL, error in
            Task { @MainActor in
                guard let self else { return }
                if let targetURL = revealedURL ?? (error == nil ? url : nil) {
                    self.openDocument(at: targetURL)
                } else {
                    self.showError(error?.localizedDescription ?? "“\(url.lastPathComponent)” couldn’t be opened.")
                }
            }
        }
    }

    // MARK: - Join Network

    private func joinNetworkItem() -> UIBarButtonItem {
        let item = UIBarButtonItem(
            title: "Join a Circuit",
            image: nil,
            primaryAction: UIAction(title: "Join a Circuit") { [weak self] _ in self?.presentJoinNetwork() }
        )
        item.accessibilityLabel = "Join a Circuit"
        return item
    }

    private func presentJoinNetwork() {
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
        host.modalPresentationStyle = .formSheet
        sheetHost = host
        let presenter = topmostViewController(from: self)
        guard !presenter.isBeingDismissed, !presenter.isBeingPresented else { return }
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
