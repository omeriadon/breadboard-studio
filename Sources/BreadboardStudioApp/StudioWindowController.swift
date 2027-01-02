import AppKit
import CircuitCanvas
import CircuitCore
import CircuitSync
import CircuitEngine
import Combine

/// One open document: its model, and a canvas of its own so zoom, pan and half-drawn
/// wires survive switching away.
@MainActor
private final class DocumentTab {
    let id = UUID()
    let viewModel: StudioViewModel
    let canvas = CircuitCanvasNSView(frame: .zero)
    var lastProbes: [ObjectIdentifier: MultimeterProbes] = [:]
    var lastFocused: NSView?
    // Made when first shown.
    private(set) var secondaryCanvas: CircuitCanvasNSView?
    private(set) var pcbCanvas: PCBCanvasNSView?
    private(set) var secondaryPCBCanvas: PCBCanvasNSView?

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        viewModel.canvasController.attach(canvas)
        canvas.callbacks = viewModel.makeCanvasCallbacks()
        canvas.onBecomeFocused = { [weak self, weak canvas] in self?.lastFocused = canvas }
        viewModel.canvasController.onBeginPlacement = { [weak viewModel] in viewModel?.leavePCBViewToPlaceParts() }
        viewModel.focusedViewMode = { [weak self] in self?.focusedMode ?? .breadboard }
    }

    /// The view in the pane last clicked into.
    private var focusedMode: CanvasViewMode {
        let secondary = lastFocused != nil && (lastFocused === secondaryCanvas || lastFocused === secondaryPCBCanvas)
        return secondary && viewModel.isSplitView ? viewModel.secondaryViewMode : viewModel.viewMode
    }

    func circuitCanvas(secondary: Bool) -> CircuitCanvasNSView {
        guard secondary else { return canvas }
        if let secondaryCanvas { return secondaryCanvas }
        let view = CircuitCanvasNSView(frame: .zero)
        view.callbacks = viewModel.makeCanvasCallbacks { [weak viewModel] in viewModel?.secondaryViewMode ?? .breadboard }
        view.onBecomeFocused = { [weak self, weak view] in self?.lastFocused = view }
        secondaryCanvas = view
        return view
    }

    func boardCanvas(secondary: Bool) -> PCBCanvasNSView {
        if let existing = secondary ? secondaryPCBCanvas : pcbCanvas { return existing }
        let view = PCBCanvasNSView(frame: .zero)
        view.callbacks = viewModel.makePCBCanvasCallbacks()
        view.onBecomeFocused = { [weak self, weak view] in self?.lastFocused = view }
        if secondary {
            secondaryPCBCanvas = view
        } else {
            pcbCanvas = view
            view.onZoomChange = { [weak viewModel] in viewModel?.canvasController.pcbZoomDidChange($0) }
        }
        return view
    }
}

/// Owns one studio window, which is one document's tab: the full-bleed canvas, the floating panels and the sheets.
@MainActor
final class StudioWindowController: NSWindowController, NSWindowDelegate {
    private let tab: DocumentTab
    let windows: StudioWindows
    private var viewModel: StudioViewModel { tab.viewModel }
    private var canvas: CircuitCanvasNSView { tab.canvas }
    /// What the main pane shows: a circuit canvas or the board.
    private var primaryContent: NSView { primaryPane.content ?? tab.canvas }
    /// This window's document, for the menu bar and the MCP bridge.
    var activeViewModel: StudioViewModel { tab.viewModel }
    private var settings: StudioSettings { viewModel.settings }
    private var isClosed = false
    /// Unsaved and simulating, as last shown on the tab.
    private var tabMarks: [Bool] = [false, false]
    private var layoutObservation: NSKeyValueObservation?
    private var isWindowOccluded = false
    /// The main pane's share of the room between the sidebars.
    private(set) var splitFraction: CGFloat = 0.5
    private var shownArrangement: String?

    private let root = StudioRootView()
    private let canvasSplit = CanvasSplitView()
    private let primaryPane = CanvasPaneView(isSecondary: false)
    private let secondaryPane = CanvasPaneView(isSecondary: true)
    private let toolbarController: StudioToolbarController
    private let toolRail: ToolRailView

    private let library: ComponentLibraryPanelView
    private let inspector: InspectorPanelView
    private let statusBar: StatusBarPanelView
    // Made when first shown.
    private var drawer: OscilloscopeDrawerPanelView?
    private var meter: MultimeterHUDPanelView?
    private var outline: OutlineNetsPanelView?
    private var savedPartsPanel: SavedPartsPanelView?
    private var billOfMaterials: BillOfMaterialsPanelView?
    private weak var aiPanel: AIPanelView?
    private var savedPartsObserver: AnyCancellable?
    private var netCache: (document: CircuitDocument, nets: [ElectricalNet])?
    private var selectedNet: Int?
    private let toastLabel = UI.label("", size: 12, weight: .semibold)
    private let toastIcon = UI.image("bolt.circle.fill", size: 13)

    private let toolbarHaze = ToolbarHazeView()
    private let playbackPill: SimulationPlaybackPillView
    private var playbackTop: NSLayoutConstraint!
    private var isPlaybackShown = false
    private let tuningPill: LiveTuningPillView
    private let libraryGlass: SidebarContainerView
    private let inspectorGlass: SidebarContainerView
    private let statusGlass: any GlassSurface
    let instrumentsPane: DockablePane
    let meterPane: DockablePane
    let analyzerPane: DockablePane
    private var analyzer: CircuitAnalyzerPanelView?
    /// The split view's second pane, minimised to a bar.
    private(set) var isSplitMinimised = false
    /// The second pane's own window, while it is torn off.
    private(set) var splitWindow: SplitPaneWindow?
    private(set) var isSplitFloating = false
    private(set) var splitBarOnLeft = false
    private var shownSidebars: (left: Bool, right: Bool)?
    private var isSlidingLeft = false
    private var isSlidingRight = false
    private var splitDrag: (pointer: NSPoint, origin: NSPoint, moved: Bool)?
    private var isHiddenTab = false
    private static let splitFloatingKey = "studio.pane.split.floating"
    private static let splitFrameKey = "studio.pane.split.frame"
    private static let splitMinimisedKey = "studio.pane.split.minimised"
    private static let splitBarOnLeftKey = "studio.pane.split.barOnLeft"
    private static let splitFractionKey = "studio.pane.split.fraction"
    private let splitDefaults: UserDefaults
    private let splitHeader = PaneHeaderView(title: "Split View", symbol: "rectangle.split.2x1")
    private let splitBar: any GlassSurface
    private var isMainClosed = false
    private let toastGlass: any GlassSurface
    private var leftHandle: ResizeHandleView!
    private var rightHandle: ResizeHandleView!

    private var palette: CommandPalettePanelView?
    private var cheatSheet: HotkeyCheatSheetController?
    private var liveSync: LiveSyncManager { windows.liveSync }
    private var liveSyncPopover: LiveSyncPopoverController?
    private let inlineValuePopover = InlineValuePopoverController()
    private let powerPortPicker = PowerPortPickerController()
    private var documentPopover: DocumentPopoverController?
    private let issuePill = IssuePillView()
    private var sheet: (kind: SheetKind, controller: StudioSheetController)?
    private var modelObserver: Coalescer?
    private var liveObserver: Coalescer?
    private var lastAppearance: String?

    private let inset: CGFloat = 10
    private let sidebarInset: CGFloat = 6
    private let playbackGap: CGFloat = 6
    static let instrumentsHeight: CGFloat = 270
    private static let playbackSlide: TimeInterval = 0.22
    /// How much of the canvas the pane docked along the bottom, and the gap above it, cover.
    private var drawerInset: CGFloat = 0

    private enum SheetKind { case templates, createIC, customBreadboard }

    /// Tab order of the two sidebars.
    enum LibraryPage: Int { case components, saved, outline }
    enum InspectorPage: Int { case properties, billOfMaterials, assistant }

    /// - Parameter liveSync: replaces the Bonjour sessions, e.g. in tests.
    convenience init(viewModel: StudioViewModel, liveSync: LiveSyncManager? = nil, paneDefaults: UserDefaults = .standard,
                     showSettings: @escaping () -> Void) {
        self.init(viewModel: viewModel, windows: StudioWindows(
            liveSync: liveSync, settings: viewModel.settings, paneDefaults: paneDefaults, showSettings: showSettings
        ))
    }

    /// - Parameter joined: a sync session that already shows another device's circuit.
    init(viewModel: StudioViewModel, windows: StudioWindows, joined: DocumentSyncSession? = nil) {
        let first = DocumentTab(viewModel: viewModel)
        tab = first
        self.windows = windows
        let paneDefaults = windows.paneDefaults
        toolbarController = StudioToolbarController(viewModel: viewModel)
        toolRail = ToolRailView(viewModel: viewModel)
        library = ComponentLibraryPanelView(viewModel: viewModel)
        inspector = InspectorPanelView(viewModel: viewModel)
        statusBar = StatusBarPanelView(viewModel: viewModel)
        func page(_ tab: SidebarTab, _ view: NSView?) -> (String, String, NSView?) { (tab.symbol, tab.title, view) }
        libraryGlass = SidebarContainerView([
            page(.components, library),
            page(.savedParts, nil),
            page(.outline, nil),
        ])
        inspectorGlass = SidebarContainerView([
            page(.properties, inspector),
            page(.billOfMaterials, nil),
            ("sparkles", "AI Assistant", nil),
        ])
        playbackPill = SimulationPlaybackPillView(viewModel: viewModel)
        tuningPill = LiveTuningPillView(viewModel: viewModel)
        statusGlass = StudioTheme.glass(statusBar)
        var closeInstruments: () -> Void = {}
        var closeMeter: () -> Void = {}
        instrumentsPane = DockablePane(
            id: "instruments", title: "Instruments", symbol: StudioTheme.oscilloscopeSymbol,
            initialPosition: PanePosition(x: 0.5, y: 1),
            metrics: .init(size: { CGSize(width: 680, height: Self.instrumentsHeight) }, spansBottom: true,
                           isResizable: true, minimumSize: CGSize(width: 600, height: 230)),
            defaults: paneDefaults, onClose: { closeInstruments() }
        )
        var meterHeight: () -> CGFloat = { 300 }
        meterPane = DockablePane(
            id: "multimeter", title: "Multimeter", symbol: StudioTheme.multimeterSymbol,
            initialPosition: PanePosition(x: 0, y: 1),
            metrics: .init(size: { CGSize(width: 290, height: meterHeight()) }),
            defaults: paneDefaults, onClose: { closeMeter() }
        )
        var closeAnalyzer: () -> Void = {}
        analyzerPane = DockablePane(
            id: "analyzer", title: "Circuit Analyzer", symbol: "chart.xyaxis.line",
            initialPosition: PanePosition(x: 0.5, y: 0.5),
            metrics: .init(size: { CGSize(width: 820, height: 600) }, isResizable: true,
                           minimumSize: CGSize(width: 460, height: 320)),
            defaults: paneDefaults, onClose: { closeAnalyzer() }
        )
        splitBar = StudioTheme.glass(splitHeader)
        splitDefaults = paneDefaults
        isSplitFloating = paneDefaults.bool(forKey: Self.splitFloatingKey)
        isSplitMinimised = paneDefaults.bool(forKey: Self.splitMinimisedKey)
        splitBarOnLeft = paneDefaults.bool(forKey: Self.splitBarOnLeftKey)
        if let storedFraction = (paneDefaults.object(forKey: Self.splitFractionKey) as? NSNumber)?.doubleValue,
           storedFraction.isFinite {
            splitFraction = min(0.8, max(0.2, CGFloat(storedFraction)))
        }

        let toast = UI.stack([toastIcon, toastLabel], spacing: 7, insets: NSEdgeInsets(top: 7, left: 12, bottom: 7, right: 12))
        toastGlass = StudioTheme.glass(toast, radius: StudioTheme.cardRadius, interactive: false)

        WindowCorners.install()
        let window = MainStudioWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1380, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)

        closeInstruments = { [weak self] in self?.activeViewModel.showOscilloscopeDrawer = false }
        closeMeter = { [weak self] in self?.activeViewModel.setMultimeterVisible(false) }
        closeAnalyzer = { [weak self] in self?.activeViewModel.showCircuitAnalyzerPane = false }
        meterHeight = { [weak self] in
            PaneHeaderView.height + 1 + (self?.meter?.fittingSize.height ?? 300)
        }
        for pane in [instrumentsPane, meterPane, analyzerPane] {
            pane.mainWindow = { [weak self] in
                guard let self, !isMainClosed, let window = self.window, window.isVisible else { return nil }
                return window
            }
            pane.dockArea = { [weak self] in self?.paneArea ?? .zero }
            pane.onChange = { [weak self] in
                guard let self else { return }
                updateOcclusion()
                root.needsLayout = true
            }
        }
        splitHeader.isMinimised = true
        splitHeader.onRestore = { [weak self] in self?.setSplitMinimised(false) }

        window.delegate = self
        window.minSize = NSSize(width: 1100, height: 700)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.tabbingMode = .automatic
        window.tabbingIdentifier = StudioWindows.tabbingIdentifier
        window.toolbar = toolbarController.toolbar
        toolbarController.onNewTab = { [weak self] in self?.newTab() }
        toolbarController.onShowDocumentPopover = { [weak self] in self?.showDocumentPopover() }
        toolbarController.onShowLiveSync = { [weak self] item in self?.showLiveShare(from: item) }

        buildViewHierarchy()
        window.contentView = root
        window.center()
        window.setFrameUsingName(StudioWindows.frameName)
        window.setFrameAutosaveName(StudioWindows.frameName)
        window.initialFirstResponder = canvas

        wirePanes()
        wireSidebars()
        connect(viewModel)
        startLiveSync(for: first, joined: joined)
        windows.add(self)
        observeModel()
        // The tab bar appearing or going moves everything below it.
        layoutObservation = window.observe(\.contentLayoutRect) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.root.needsLayout = true }
        }
        refresh()
        refreshLive()
        window.makeFirstResponder(canvas)

        // Fit once the window has its real size.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.viewModel.zoomToFit()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func buildViewHierarchy() {
        leftHandle = ResizeHandleView(
            range: StudioSettings.leftWidthRange, direction: 1,
            width: { [weak self] in self?.settings.leftSidebarWidth ?? 252 },
            setWidth: { [weak self] in
                self?.settings.leftSidebarWidth = $0
                self?.root.needsLayout = true
            }
        )
        rightHandle = ResizeHandleView(
            range: StudioSettings.rightWidthRange, direction: -1,
            width: { [weak self] in self?.settings.rightSidebarWidth ?? 290 },
            setWidth: { [weak self] in
                self?.settings.rightSidebarWidth = $0
                self?.root.needsLayout = true
            }
        )
        if #available(macOS 26.0, *) { inspector.prefersCompactControlSizeMetrics = true }

        primaryPane.content = canvas
        canvasSplit.addArrangedSubview(primaryPane)

        for view in [canvasSplit, toolbarHaze, statusGlass, tuningPill, toolRail,
                     instrumentsPane.surface, meterPane.surface, analyzerPane.surface, splitBar, issuePill, toastGlass,
                     libraryGlass, inspectorGlass, leftHandle!, rightHandle!] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            root.addSubview(view)
        }
        tuningPill.isHidden = true
        // The resize strips only take the pointer; alpha hides their grip without affecting hit-testing.
        leftHandle.alphaValue = 0
        rightHandle.alphaValue = 0
        installPlaybackPill()
        issuePill.onSelect = { [weak self] id in
            guard let self else { return }
            select(CanvasSelection(componentIDs: [id]))
            syncCanvas()
            viewModel.canvasController.reveal(componentID: id)
        }
        root.onLayout = { [weak self] in self?.layoutPanels() }
    }

    /// The pill slides out from behind the toolbar.
    private func installPlaybackPill() {
        playbackPill.translatesAutoresizingMaskIntoConstraints = false
        playbackPill.isHidden = true
        playbackPill.alphaValue = 0
        root.addSubview(playbackPill, positioned: .below, relativeTo: statusGlass)
        playbackTop = playbackPill.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: -20)
        NSLayoutConstraint.activate([
            playbackTop,
            playbackPill.centerXAnchor.constraint(equalTo: root.centerXAnchor),
        ])
        isPlaybackShown = false
    }

    // MARK: - Model Callbacks

    private func connect(_ viewModel: StudioViewModel) {
        viewModel.onStatusTextChange = { [weak self] in self?.statusBar.updateStatusText() }
        viewModel.openInTab = { [weak self] url in self?.open(url) ?? false }
        viewModel.onRequestInlineValueEdit = { [weak self] in self?.presentInlineValuePopover() }
        viewModel.onRequestPowerPortPicker = { [weak self] in self?.presentPowerPortPicker() }
        viewModel.onShowSavedPart = { [weak self] id in self?.showSavedPart(id) }
        viewModel.onShowBillOfMaterials = { [weak self] in self?.showInspectorPage(.billOfMaterials) }
        viewModel.onShowDiagnostics = { [weak self] in
            // After the refresh that shows the pill and gives it a frame.
            DispatchQueue.main.async {
                self?.root.layoutSubtreeIfNeeded()
                self?.issuePill.showList()
            }
        }
    }

    /// At the pointer when it is over the canvas, so the port lands there; otherwise mid-canvas.
    private func presentPowerPortPicker() {
        guard let canvasView = viewModel.canvasController.canvasView else { return }
        let pointer = canvasView.pointerGridPoint
        let anchor = canvasView.viewRect(for: pointer ?? canvasView.visibleCenterGridPoint)
        let options = viewModel.displayOptions
        powerPortPicker.present(
            theme: CanvasTheme.current(
                for: canvasView.effectiveAppearance,
                override: options.appearanceOverride,
                accentHex: options.accentHex,
                themePreset: options.themePreset
            ),
            relativeTo: anchor,
            of: canvasView,
            restoreResponder: canvasView
        ) { [weak self] rail in
            self?.viewModel.addPowerPort(rail, at: pointer)
        }
    }

    // MARK: - Live Share

    private func startLiveSync(for tab: DocumentTab, joined: DocumentSyncSession? = nil) {
        let apply: (CircuitDocument) -> Void = { [weak canvas = tab.canvas, weak viewModel = tab.viewModel] document in
            guard let viewModel, viewModel.circuitViewMode == .schematic else {
                canvas?.document = document
                return
            }
            canvas?.document = viewModel.drawnDocument(.schematic)
        }
        if let joined {
            liveSync.attach(tab.viewModel, joined: joined, onRemoteDocument: apply)
        } else {
            liveSync.attach(tab.viewModel, onRemoteDocument: apply)
        }
    }

    /// The request is answered in the popover, which comes out of the window showing that
    /// circuit. It stays there, with the button tinted, until it is answered or expires.
    func presentJoinRequest() {
        windows.reveal(self)
        // A closed or minimised window would hide the question until it timed out.
        window?.makeKeyAndOrderFront(nil)
        NSApp.requestUserAttention(.informationalRequest)
        if !isShowingLiveShare { showLiveShare() }
    }

    /// The circuit could not be kept the same everywhere.
    func offerRevert(to lastGood: CircuitDocument) {
        guard let window else { return }
        windows.reveal(self)
        let alert = NSAlert()
        alert.messageText = "Live Share stopped"
        alert.informativeText = "“\(LabelMarkup.plainText(viewModel.documentDisplayName))” couldn’t be kept the same on all your devices."
        alert.addButton(withTitle: "Revert to Last Good Version")
        alert.addButton(withTitle: "Keep Current").keyEquivalent = "\u{1b}"
        window.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            liveSync.revert(viewModel, to: lastGood)
        }
    }

    var isShowingLiveShare: Bool { liveSyncPopover?.isShown == true }

    func refreshLiveSync() {
        toolbarController.updateLiveSync(liveSync.status(for: viewModel))
        if liveSyncPopover?.isShown == true { liveSyncPopover?.rebuild() }
    }

    func showLiveShare() { showLiveShare(from: toolbarController.liveShareItem) }

    private func showLiveShare(from item: NSToolbarItem?) {
        windows.noteSharingUsed()
        liveSyncPopover?.close()
        let popover = LiveSyncPopoverController(manager: liveSync, viewModel: viewModel)
        liveSyncPopover = popover
        popover.show(from: item, fallback: root)
    }

    private func syncCheatSheet() {
        if viewModel.showCheatSheet {
            guard cheatSheet == nil else { return }
            let controller = HotkeyCheatSheetController { [weak self] in self?.viewModel.showCheatSheet = false }
            controller.view.frame = root.bounds
            root.addSubview(controller.view)
            cheatSheet = controller
            window?.makeFirstResponder(controller.view)
        } else if let controller = cheatSheet {
            cheatSheet = nil
            controller.view.removeFromSuperview()
            window?.makeFirstResponder(primaryContent)
        }
    }

    private func presentInlineValuePopover() {
        guard let target = viewModel.primaryEditableProperty else { return }
        let leftWidth = viewModel.showLeftSidebar ? CGFloat(settings.leftSidebarWidth) + sidebarInset : 0
        let rightWidth = viewModel.showRightSidebar ? CGFloat(settings.rightSidebarWidth) + sidebarInset : 0
        let centerX = leftWidth + (root.bounds.width - leftWidth - rightWidth) / 2
        let centerY = root.bounds.height * 0.42
        let anchorRect = NSRect(x: centerX.rounded() - 1, y: centerY.rounded() - 1, width: 2, height: 2)
        inlineValuePopover.present(
            for: target,
            viewModel: viewModel,
            relativeTo: anchorRect,
            of: root,
            restoreResponder: window?.firstResponder ?? primaryContent
        )
    }

    private func observeModel() {
        modelObserver = Coalescer([viewModel.objectWillChange, viewModel.canvasController.objectWillChange]) { [weak self] in
            self?.refresh()
        }
        liveObserver = Coalescer([viewModel.simulationStore.objectWillChange]) { [weak self] in
            self?.refreshLive()
        }
    }

    // MARK: - Tabs

    @discardableResult
    func newTab() -> StudioWindowController {
        windows.newTab(beside: self)
    }

    /// The tab bar's + button, and what makes AppKit show it.
    @objc override func newWindowForTab(_ sender: Any?) {
        newTab()
    }

    /// Opens a file in its own tab, reusing an untouched one or a tab already showing it.
    @discardableResult
    func open(_ url: URL) -> Bool {
        windows.open(url, from: self)
    }

    func closeActiveTab() {
        guard windowShouldClose() else { return }
        window?.close()
    }

    /// The sidebars, pane places and split width are part of the window, not of any one document.
    func adoptSidebars(of other: StudioWindowController) {
        instrumentsPane.adopt(other.instrumentsPane)
        meterPane.adopt(other.meterPane)
        analyzerPane.adopt(other.analyzerPane)
        splitFraction = other.splitFraction
        viewModel.showLeftSidebar = other.viewModel.showLeftSidebar
        viewModel.showRightSidebar = other.viewModel.showRightSidebar
    }

    /// A tab behind another takes its torn-off panes with it.
    func updateTabVisibility() {
        let isHiddenTab = window.map { window in
            window.tabGroup.map { $0.windows.count > 1 && $0.selectedWindow !== window } ?? false
        } ?? false
        instrumentsPane.isSuspended = isMainClosed || isHiddenTab
        meterPane.isSuspended = isMainClosed || isHiddenTab
        analyzerPane.isSuspended = isMainClosed || isHiddenTab
        self.isHiddenTab = isHiddenTab
        splitWindow?.setShown(!isMainClosed && !isHiddenTab)
        if isHiddenTab { liveSyncPopover?.close() }
    }

    /// What the tab says beside its title: simulating, and unsaved changes.
    private func updateTabMarks() {
        let marks = [viewModel.isSimulating, viewModel.hasUnsavedChanges]
        window?.tab.toolTip = viewModel.currentFileURL?.path ?? LabelMarkup.plainText(viewModel.documentDisplayName)
        guard marks != tabMarks else { return }
        tabMarks = marks
        let text = NSMutableAttributedString()
        let dots: [(Bool, NSColor, String)] = [
            (marks[0], .systemGreen, "Simulating"), (marks[1], .studioSecondary, "Unsaved changes"),
        ]
        for (shown, color, _) in dots where shown {
            text.append(NSAttributedString(string: "●", attributes: [
                .font: NSFont.systemFont(ofSize: 8), .foregroundColor: color,
            ]))
        }
        guard text.length > 0 else {
            window?.tab.accessoryView = nil
            return
        }
        let label = NSTextField(labelWithAttributedString: text)
        label.toolTip = dots.filter(\.0).map(\.2).joined(separator: ", ")
        label.setAccessibilityLabel(label.toolTip)
        window?.tab.accessoryView = label
    }

    // MARK: - Sidebars

    private func wireSidebars() {
        toolRail.onAddLabel = { [weak self] in self?.activeViewModel.addLabel() }
        libraryGlass.onSelectPage = { [weak self] _ in self?.refresh() }
        inspectorGlass.onSelectPage = { [weak self] _ in self?.refresh() }

        libraryGlass.makePage = { [weak self] index in
            switch LibraryPage(rawValue: index) {
            case .saved:   self?.makeSavedParts() ?? NSView()
            case .outline: self?.makeOutline() ?? NSView()
            default:       NSView()
            }
        }
        inspectorGlass.makePage = { [weak self] index in
            guard let self else { return NSView() }
            let current: () -> StudioViewModel = { [unowned self] in viewModel }
            switch InspectorPage(rawValue: index) {
            case .billOfMaterials:
                let view = BillOfMaterialsPanelView(viewModel: current)
                billOfMaterials = view
                return view
            case .assistant:
                return makeAIPanel()
            default:
                return NSView()
            }
        }
        // A part saved or renamed anywhere shows at once.
        savedPartsObserver = viewModel.savedParts.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.savedPartsPanel?.update() } }
    }

    private func makeSavedParts() -> SavedPartsPanelView {
        let panel = SavedPartsPanelView(store: viewModel.savedParts) { [unowned self] in viewModel }
        savedPartsPanel = panel
        return panel
    }

    private func showSavedPart(_ id: UUID) {
        viewModel.showLeftSidebar = true
        libraryGlass.isHidden = false
        libraryGlass.select(LibraryPage.saved.rawValue)
        // Gives a sidebar that was hidden its width before the field takes the keyboard.
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        savedPartsPanel?.beginRenaming(id)
    }

    var libraryPage: LibraryPage { LibraryPage(rawValue: libraryGlass.selectedPage) ?? .components }
    var inspectorPage: InspectorPage { InspectorPage(rawValue: inspectorGlass.selectedPage) ?? .properties }

    func showLibraryPage(_ page: LibraryPage) {
        viewModel.showLeftSidebar = true
        libraryGlass.isHidden = false
        libraryGlass.select(page.rawValue)
    }

    /// Opens the parts list if needed and puts the keyboard in its search field.
    func focusComponentSearch() {
        showLibraryPage(.components)
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        library.focusSearch()
    }

    func showInspectorPage(_ page: InspectorPage) {
        viewModel.showRightSidebar = true
        inspectorGlass.isHidden = false
        inspectorGlass.select(page.rawValue)
    }

    private func makeOutline() -> OutlineNetsPanelView {
        let outline = OutlineNetsPanelView(frame: .zero)
        outline.onSelectComponent = { [weak self] id in self?.select(CanvasSelection(componentIDs: [id])) }
        outline.onSelectBreadboard = { [weak self] id in self?.select(CanvasSelection(breadboardIDs: [id])) }
        outline.onSelectLabel = { [weak self] id in self?.select(CanvasSelection(labelIDs: [id])) }
        outline.onSelectNet = { [weak self] net in
            guard let self else { return }
            viewModel.selection.clear()
            selectedNet = net
            viewModel.probedNetID = net
            let found = electricalNets().first { $0.id == net }
            highlight(found, on: canvas)
            tab.secondaryCanvas.map { highlight(found, on: $0) }
        }
        self.outline = outline
        return outline
    }

    private func makeAIPanel() -> AIPanelView {
        let panel = AIPanelView(
            circuitContextProvider: { [weak self] in self?.viewModel.aiCircuitContext() ?? "" },
            viewModelProvider: { [weak self] in self?.viewModel },
            onOpenSettings: { [weak self] in self?.windows.showSettings() }
        )
        aiPanel = panel
        return panel
    }

    /// Makes the instruments and meter the first time they are asked for. Call while their panes are
    /// still hidden, so unhiding them reaches them.
    private func makeShownPanels() {
        if viewModel.showCircuitAnalyzerPane, analyzer == nil {
            let view = CircuitAnalyzerPanelView(viewModel: viewModel)
            analyzer = view
            analyzerPane.setContent(view)
        }
        if viewModel.showOscilloscopeDrawer, drawer == nil {
            let view = OscilloscopeDrawerPanelView(viewModel: viewModel)
            drawer = view
            instrumentsPane.setContent(view, accessories: view.headerControls)
        }
        if viewModel.showMultimeter, meter == nil {
            let view = MultimeterHUDPanelView(viewModel: viewModel)
            meter = view
            meterPane.setContent(view)
            view.onSizeChange = { [weak self] in
                self?.meterPane.resizeWindow()
                self?.root.needsLayout = true
            }
        }
    }

    private func select(_ selection: CanvasSelection) {
        clearSelectedNet()
        viewModel.selection = selection
    }

    private func clearSelectedNet() {
        selectedNet = nil
        if viewModel.probedNetID != nil { viewModel.probedNetID = nil }
        canvas.highlightedNet = nil
        tab.secondaryCanvas?.highlightedNet = nil
        outline?.setSelectedNet(nil)
    }

    private var isOutlineVisible: Bool {
        viewModel.showLeftSidebar && libraryGlass.selectedPage == LibraryPage.outline.rawValue
    }

    /// Nets are rebuilt only when the document changes; voltages come from the live snapshot.
    private func electricalNets() -> [ElectricalNet] {
        if netCache?.document != viewModel.document {
            netCache = (viewModel.document, CircuitSimulator.electricalNets(document: viewModel.document))
        }
        let nets = netCache?.nets ?? []
        return viewModel.isSimulating ? CircuitSimulator.applyingVoltages(to: nets, snapshot: viewModel.snapshot) : nets
    }

    private func syncOutline() {
        // Net numbers move when the circuit changes, and a canvas selection replaces the net.
        if selectedNet != nil, netCache?.document != viewModel.document || !viewModel.selection.isEmpty {
            clearSelectedNet()
        }
        guard isOutlineVisible else { return }
        updateOutlineRows()
        if selectedNet == nil {
            let selection = viewModel.selection
            let ids = Array(selection.componentIDs) + Array(selection.breadboardIDs) + Array(selection.labelIDs)
                + Array(selection.netLabelIDs)
            outline?.setSelection(id: ids.count == 1 ? ids.first : nil)
        }
    }

    private func updateOutlineRows() {
        outline?.update(document: viewModel.document, nets: electricalNets().map {
            OutlineNetEntry(
                id: $0.id, name: $0.name, pinCount: $0.pinCount,
                voltage: $0.voltage.map { String(format: "%.2f V", $0) }
            )
        })
    }

    // MARK: - Layout

    /// The room between the sidebars, toolbar and status bar that docked panes share.
    private var paneArea: CGRect {
        let top = root.safeAreaInsets.top + inset
        let left = viewModel.showLeftSidebar ? sidebarInset + CGFloat(settings.leftSidebarWidth) + inset : inset
        let right = viewModel.showRightSidebar ? sidebarInset + CGFloat(settings.rightSidebarWidth) + inset : inset
        return CGRect(x: left, y: top, width: max(0, root.bounds.width - left - right),
                      height: max(0, root.bounds.height - inset - 38 - top))
    }

    /// Places the panes docked in this window and returns their frames.
    private func layoutDockedPanes(in area: CGRect) -> [CGRect] {
        // The full-width pane first: the others stay above it.
        var rest = area
        rest.size.height = max(0, rest.height - drawerInset)
        var frames: [CGRect] = []
        for pane in [instrumentsPane, meterPane, analyzerPane] {
            pane.resizeWindow()
            guard pane.isShown, !pane.isFloating else { continue }
            var frame = pane.dockedFrame(in: pane.bottomCoverage(in: area) > 0 ? area : rest)
            // Two bars, or a bar and a pane, sent to the same edge stack up.
            if pane.isMinimised, let other = frames.first(where: { $0.intersects(frame) }) {
                frame.origin.y = max(area.minY, other.minY - frame.height - 6)
            }
            pane.surface.frame = frame
            frames.append(frame)
        }
        splitBar.isHidden = !(viewModel.isSplitView && isSplitMinimised)
        if !splitBar.isHidden {
            let size = splitHeader.fittingSize
            var frame = CGRect(x: splitBarOnLeft ? rest.minX : rest.maxX - size.width,
                               y: rest.maxY - PaneHeaderView.height,
                               width: size.width, height: PaneHeaderView.height)
            while let other = frames.first(where: { $0.intersects(frame) }), other.minY - frame.height - 6 >= area.minY {
                frame.origin.y = other.minY - frame.height - 6
            }
            splitBar.frame = frame
            frames.append(frame)
        }
        return frames
    }

    private func layoutPanels() {
        let bounds = root.bounds
        let top = root.safeAreaInsets.top + inset
        let coverage = instrumentsPane.bottomCoverage(in: paneArea)
        drawerInset = coverage > 0 ? coverage + 8 : 0
        let leftWidth = viewModel.showLeftSidebar ? CGFloat(settings.leftSidebarWidth) : 0
        let rightWidth = viewModel.showRightSidebar ? CGFloat(settings.rightSidebarWidth) : 0
        let edge = sidebarInset
        let sidebarTop = root.safeAreaInsets.top + edge
        let height = max(0, bounds.height - sidebarTop - edge)

        layoutCanvases(leftInset: leftWidth > 0 ? leftWidth + 10 : 0, rightInset: rightWidth > 0 ? rightWidth + 10 : 0)

        toolbarHaze.frame = NSRect(x: 0, y: 0, width: bounds.width, height: root.safeAreaInsets.top)
        let libraryFrame = sidebarFrame(isLeft: true, shown: viewModel.showLeftSidebar)
        let inspectorFrame = sidebarFrame(isLeft: false, shown: viewModel.showRightSidebar)
        // A sidebar mid-slide is placed by its animation.
        if !isSlidingLeft { libraryGlass.frame = libraryFrame }
        if !isSlidingRight { inspectorGlass.frame = inspectorFrame }
        leftHandle.frame = NSRect(x: libraryFrame.maxX - 2, y: sidebarTop, width: 8, height: height)
        rightHandle.frame = NSRect(x: inspectorFrame.minX - 6, y: sidebarTop, width: 8, height: height)

        let minX = leftWidth > 0 ? edge + leftWidth + inset : inset
        let maxX = rightWidth > 0 ? bounds.width - edge - rightWidth - inset : bounds.width - inset
        let width = max(0, maxX - minX)
        var bottom = bounds.height - inset
        statusGlass.frame = NSRect(x: minX, y: bottom - 30, width: width, height: 30)
        bottom -= 38
        let visibleTop = root.safeAreaInsets.top
        // A pane docked at the top goes below the playback pill, never over pause, step and speed.
        let dockTop = isPlaybackShown
            ? max(top, visibleTop + playbackGap + SimulationPlaybackPillView.height + 8)
            : top
        let area = CGRect(x: minX, y: dockTop, width: width, height: max(0, bottom - dockTop))
        let docked = layoutDockedPanes(in: area)
        bottom -= drawerInset
        if !tuningPill.isHidden {
            let pillSize = tuningPill.fittingSize
            let pillWidth = min(max(pillSize.width, 320), max(0, width - 16))
            let pillX = (minX + (width - pillWidth) / 2).rounded()
            let pillY = (bottom - LiveTuningPillView.height).rounded()
            tuningPill.frame = NSRect(x: pillX, y: pillY, width: pillWidth, height: LiveTuningPillView.height)
        }
        // The tool rail is centred between the toolbar and whatever runs along the bottom, and only
        // moves if a docked pane would otherwise sit under it. With no room to move, the pane steps
        // aside instead: the rail is what opens the multimeter, so it must stay reachable.
        let rail = ToolRailView.size
        let visibleBottom = statusGlass.frame.minY - drawerInset
        var railFrame = NSRect(origin: NSPoint(x: (leftWidth > 0 ? leftWidth + 10 : 0) + 10,
                                               y: ((visibleTop + visibleBottom - rail.height) / 2).rounded()), size: rail)
        if let covering = docked.first(where: { $0.intersects(railFrame.insetBy(dx: -8, dy: -8)) }) {
            if covering.minY - 8 - rail.height >= top {
                railFrame.origin.y = covering.minY - 8 - rail.height
            } else if covering.maxY + 8 + rail.height <= visibleBottom {
                railFrame.origin.y = covering.maxY + 8
            } else {
                for pane in [instrumentsPane.surface, meterPane.surface, analyzerPane.surface, splitBar] as [NSView]
                where !pane.isHidden && pane.frame.intersects(railFrame.insetBy(dx: -8, dy: -8)) {
                    pane.frame.origin.x = railFrame.maxX + 8
                    // Narrower rather than under the far sidebar.
                    pane.frame.size.width = min(pane.frame.width, max(0, maxX - pane.frame.minX))
                }
            }
        }
        toolRail.frame = railFrame

        let toastSize = toastGlass.contentView?.fittingSize ?? .zero
        let toastWidth = min(toastSize.width, width)
        // Clear of the playback pill, which hangs `playbackGap` below the toolbar.
        var toastY = isPlaybackShown
            ? visibleTop + playbackGap + SimulationPlaybackPillView.height + 14
            : top
        // Below the split view's top bar rather than across it.
        if viewModel.isSplitView, !isSplitMinimised, splitWindow == nil {
            toastY = max(toastY, secondaryPane.headerBottom + 6)
        }
        place(toast: NSRect(x: (minX + (width - toastWidth) / 2).rounded(), y: toastY, width: toastWidth, height: toastSize.height))
        palette?.frame = bounds
        cheatSheet?.view.frame = bounds

        // Top right of the middle column, dropping below the playback pill if they would meet.
        if issuePill.isHidden {
            issuePill.frame = .zero
        } else {
            let pillWidth = min(issuePill.fittingSize.width, width)
            let meetsPlayback = isPlaybackShown
                && maxX - pillWidth < playbackPill.frame.maxX + 8
            let pillY = meetsPlayback
                ? visibleTop + playbackGap + SimulationPlaybackPillView.height + 8
                : visibleTop + playbackGap
            issuePill.frame = NSRect(x: maxX - pillWidth, y: pillY, width: pillWidth, height: IssuePillView.height)
        }

    }

    /// A toast already on screen slides when the playback pill comes or goes above it, on the
    /// pill's own timing.
    private func place(toast target: NSRect) {
        let moves = !toastGlass.isHidden && toastGlass.frame.height > 0 && toastGlass.frame.minY != target.minY
            && window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard moves else {
            toastGlass.frame = target
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.playbackSlide
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            toastGlass.animator().frame = target
        }
    }

    // MARK: - Model → Views

    private func refresh() {
        let appearance = "\(settings.theme.rawValue)|\(settings.themePreset.rawValue)"
        if lastAppearance != appearance {
            lastAppearance = appearance
            NSApp.appearance = settings.appearance
        }
        syncCanvas()

        window?.title = LabelMarkup.plainText(viewModel.documentDisplayName)
        updateTabMarks()
        window?.subtitle = viewModel.currentFileURL?.lastPathComponent ?? ""
        // Drives the native proxy icon and path menu.
        if window?.representedURL != viewModel.currentFileURL { window?.representedURL = viewModel.currentFileURL }
        window?.isDocumentEdited = viewModel.hasUnsavedChanges

        syncSidebars()
        makeShownPanels()
        instrumentsPane.isShown = viewModel.showOscilloscopeDrawer
        meterPane.isShown = viewModel.showMultimeter
        analyzerPane.isShown = viewModel.showCircuitAnalyzerPane
        if !viewModel.isSplitView, isSplitMinimised {
            isSplitMinimised = false
            splitDefaults.set(false, forKey: Self.splitMinimisedKey)
        }
        toastGlass.isHidden = viewModel.statusToast == nil
        toastLabel.stringValue = viewModel.statusToast ?? ""
        toastIcon.contentTintColor = settings.accentColor

        toolbarController.update()
        toolRail.update()
        if viewModel.showLeftSidebar { library.update() }
        syncOutline()
        if viewModel.showRightSidebar {
            inspector.update()
            switch InspectorPage(rawValue: inspectorGlass.selectedPage) {
            case .billOfMaterials: billOfMaterials?.update()
            default:               break
            }
        }
        if viewModel.showLeftSidebar, libraryGlass.selectedPage == LibraryPage.saved.rawValue { savedPartsPanel?.update() }
        statusBar.update()
        if viewModel.showOscilloscopeDrawer { drawer?.update() }
        meter?.update()
        // Here as well as in layout, which a hidden or minimised main window skips.
        meterPane.resizeWindow()

        syncPlaybackPill()
        issuePill.update(viewModel.snapshot.diagnostics)
        tuningPill.isHidden = !tuningPill.update()
        syncPalette()
        syncSheet()
        syncCheatSheet()
        refreshLiveSync()
        root.needsLayout = true
    }

    /// The solver's readings, placed on whatever the canvas draws.
    private func showReadings(on canvas: CircuitCanvasNSView) {
        canvas.snapshot = viewModel.drawnSnapshot(canvas.displayOptions.renderStyle == .schematic ? .schematic : .breadboard)
    }

    private func highlight(_ net: ElectricalNet?, on canvas: CircuitCanvasNSView) {
        let isSchematic = canvas.displayOptions.renderStyle == .schematic
        canvas.highlightedNet = isSchematic ? net.map(viewModel.schematicSheet.drawn) : net
    }

    /// Solver ticks only touch the views that show readings.
    private func refreshLive() {
        showReadings(on: canvas)
        tab.secondaryCanvas.map(showReadings)
        if issuePill.update(viewModel.snapshot.diagnostics) { root.needsLayout = true }
        if isOutlineVisible, viewModel.isSimulating { updateOutlineRows() }
        if isPlaybackShown { playbackPill.update() }
        if !tuningPill.isHidden { tuningPill.update() }
        if viewModel.showRightSidebar { inspector.update() }
        statusBar.update()
        if viewModel.showOscilloscopeDrawer { drawer?.update() }
        if viewModel.showMultimeter { meter?.update() }
    }

    /// Each sidebar slides in from, and out to, its own edge of the window.
    private func syncSidebars() {
        let shown = (left: viewModel.showLeftSidebar, right: viewModel.showRightSidebar)
        leftHandle.isHidden = !shown.left
        rightHandle.isHidden = !shown.right
        let previous = shownSidebars
        shownSidebars = shown
        let animates = previous != nil && window?.isVisible == true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard animates, let previous else {
            if !isSlidingLeft { libraryGlass.isHidden = !shown.left }
            if !isSlidingRight { inspectorGlass.isHidden = !shown.right }
            return
        }
        if previous.left != shown.left { slideSidebar(libraryGlass, isLeft: true, shown: shown.left) }
        if previous.right != shown.right { slideSidebar(inspectorGlass, isLeft: false, shown: shown.right) }
    }

    private func sidebarFrame(isLeft: Bool, shown: Bool) -> NSRect {
        let width = CGFloat(isLeft ? settings.leftSidebarWidth : settings.rightSidebarWidth)
        let top = root.safeAreaInsets.top + sidebarInset
        let height = max(0, root.bounds.height - top - sidebarInset)
        let x: CGFloat
        if isLeft {
            x = shown ? sidebarInset : -width - sidebarInset
        } else {
            x = shown ? root.bounds.width - sidebarInset - width : root.bounds.width + sidebarInset
        }
        return NSRect(x: x, y: top, width: width, height: height)
    }

    private func slideSidebar(_ sidebar: SidebarContainerView, isLeft: Bool, shown: Bool) {
        if isLeft { isSlidingLeft = true } else { isSlidingRight = true }
        if sidebar.isHidden {
            sidebar.frame = sidebarFrame(isLeft: isLeft, shown: false)
            sidebar.isHidden = false
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sidebar.animator().frame = sidebarFrame(isLeft: isLeft, shown: shown)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let current = self.shownSidebars else { return }
                let isShown = isLeft ? current.left : current.right
                // A second toggle during the slide leaves the newer animation to finish.
                guard isShown == shown else { return }
                if isLeft { self.isSlidingLeft = false } else { self.isSlidingRight = false }
                sidebar.isHidden = !shown
                self.root.needsLayout = true
            }
        })
    }

    /// Slides and fades the floating playback controls in or out with Simulate mode.
    private func syncPlaybackPill() {
        let shown = viewModel.isSimulating
        if shown { playbackPill.update() }
        guard shown != isPlaybackShown else { return }
        isPlaybackShown = shown
        // Docked panes move out of the pill's way.
        root.needsLayout = true
        if shown {
            playbackPill.isHidden = false
            root.layoutSubtreeIfNeeded()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.playbackSlide
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            playbackTop.animator().constant = shown ? playbackGap : -20
            playbackPill.animator().alphaValue = shown ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isPlaybackShown else { return }
                self.playbackPill.isHidden = true
            }
        })
    }

    private func syncPalette() {
        if viewModel.showCommandPalette {
            if let existing = palette, existing.mode != viewModel.commandPaletteMode {
                existing.removeFromSuperview()
                palette = nil
            }
            if palette == nil {
                let view = CommandPalettePanelView(viewModel: viewModel, mode: viewModel.commandPaletteMode)
                view.frame = root.bounds
                root.addSubview(view)
                palette = view
                view.focusSearch()
            }
        } else if let view = palette {
            view.removeFromSuperview()
            palette = nil
        }
    }

    private func syncSheet() {
        let wanted: SheetKind? = viewModel.showTemplatesSheet ? .templates
            : viewModel.showCreateICSheet ? .createIC
            : viewModel.showCustomBreadboardSheet ? .customBreadboard
            : nil
        guard wanted != sheet?.kind else { return }
        if let current = sheet {
            sheet = nil
            current.controller.onClose = nil
            current.controller.dismiss()
        }
        guard let wanted, let window else { return }
        let controller: StudioSheetController
        switch wanted {
        case .templates:   controller = TemplatesSheetController(viewModel: viewModel)
        case .createIC:    controller = CreateSubcircuitSheetController(viewModel: viewModel)
        case .customBreadboard: controller = CustomBreadboardSheetController(viewModel: viewModel)
        }
        controller.onClose = { [weak self] in
            guard let self else { return }
            sheet = nil
            viewModel.showTemplatesSheet = false
            viewModel.showCreateICSheet = false
            viewModel.showCustomBreadboardSheet = false
        }
        sheet = (wanted, controller)
        controller.present(on: window)
    }

    // MARK: - Document

    func showDocumentPopover() {
        documentPopover?.close()
        let popover = DocumentPopoverController(viewModel: viewModel)
        documentPopover = popover
        if let chevron = toolbarController.documentChevron, chevron.window != nil, !chevron.isHiddenOrHasHiddenAncestor {
            popover.show(relativeTo: chevron.bounds, of: chevron)
        } else {
            // Taken out of the toolbar, or pushed into its overflow: drop from the top of the window.
            let top = NSRect(x: root.bounds.midX - 1, y: root.safeAreaInsets.top, width: 2, height: 2)
            popover.show(relativeTo: top, of: root)
        }
    }

    // MARK: - Window

    func windowDidBecomeKey(_ notification: Notification) {
        viewModel.syncFileLocation()
        windows.becameMain(self)
        root.needsLayout = true
    }

    func windowDidBecomeMain(_ notification: Notification) {
        toolbarController.isWindowMain = true
        windows.becameMain(self)
    }

    func windowDidResignMain(_ notification: Notification) {
        toolbarController.isWindowMain = false
    }

    /// Ends everything the document had running and takes its torn-off panes with it.
    func windowWillClose(_ notification: Notification) {
        guard !isClosed else { return }
        isClosed = true
        window?.saveFrame(usingName: StudioWindows.frameName)
        modelObserver = nil
        liveObserver = nil
        layoutObservation = nil
        isMainClosed = true
        updateTabVisibility()
        closeSplitWindow()
        liveSyncPopover?.close()
        documentPopover?.close()
        inlineValuePopover.dismiss()
        issuePill.closeList()
        liveSync.detach(viewModel)
        aiPanel?.cancelRequest()
        viewModel.setSimulating(false, announce: false)
        windows.didClose(self)
        // AppKit is still closing the window this controller owns.
        DispatchQueue.main.async { _ = self }
    }

    /// The simulation only idles when nothing that shows it is on screen.
    private func updateOcclusion() {
        guard !isClosed else { return }
        let occluded = isWindowOccluded && !instrumentsPane.isFloatingVisible && !meterPane.isFloatingVisible
            && !analyzerPane.isFloatingVisible && splitWindow?.isVisible != true
        if viewModel.isWindowOccluded != occluded { viewModel.isWindowOccluded = occluded }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        isWindowOccluded = !window.occlusionState.contains(.visible)
        updateTabVisibility()
        updateOcclusion()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        windowShouldClose()
    }

    private func windowShouldClose() -> Bool {
        viewModel.confirmDiscardIfNeeded(actionTitle: "closing")
    }

    // MARK: - Standard Edit Actions

    // A focused text view sits earlier in the responder chain and handles these itself.

    @objc func cut(_ sender: Any?) { viewModel.cutSelected() }
    @objc func copy(_ sender: Any?) { viewModel.copySelected() }
    @objc func paste(_ sender: Any?) { viewModel.pasteClipboard() }
    @objc override func selectAll(_ sender: Any?) { viewModel.selectAll() }
}

extension StudioWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(cut(_:)), #selector(copy(_:)):
            return !viewModel.selection.componentIDs.isEmpty || !viewModel.selection.breadboardIDs.isEmpty
        case #selector(paste(_:)):
            return viewModel.hasClipboard
        default:
            return true
        }
    }
}

// MARK: - Canvas Panes

extension StudioWindowController {
    private func wirePanes() {
        canvasSplit.onUserDrag = { [weak self] proposed in
            guard let self else { return proposed }
            let span = unobstructedSpan()
            guard span.width > 0 else { return proposed }
            let half = canvasSplit.dividerThickness / 2
            splitFraction = min(0.8, max(0.2, (proposed + half - span.minX) / span.width))
            splitDefaults.set(Double(splitFraction), forKey: Self.splitFractionKey)
            root.needsLayout = true
            return (span.minX + span.width * splitFraction - half).rounded()
        }
        secondaryPane.onPickMode = { [weak self] mode in self?.activeViewModel.setSecondaryViewMode(mode) }
        secondaryPane.onClose = { [weak self] in self?.activeViewModel.toggleSplitView() }
        secondaryPane.onMinimise = { [weak self] in self?.setSplitMinimised(true) }
        secondaryPane.paneHeader?.onToggleFloating = { [weak self] in
            guard let self else { return }
            setSplitFloating(!isSplitFloating)
        }
        secondaryPane.paneHeader?.onDragBegan = { [weak self] in self?.beginSplitDrag(at: $0) }
        secondaryPane.paneHeader?.onDragMoved = { [weak self] in self?.dragSplit(to: $0) }
        secondaryPane.paneHeader?.onDragEnded = { [weak self] in self?.endSplitDrag(at: $0) }
        for pane in [primaryPane, secondaryPane] {
            pane.pcbBar.onPickLayer = { [weak self] layer in self?.activeViewModel.pcbRouteLayer = layer }
            pane.pcbBar.onAction = { [weak self] action in
                guard let self else { return }
                switch action {
                case .autoRoute: activeViewModel.toggleAutoRoute()
                case .updateFromCircuit: activeViewModel.updateBoardFromCircuit()
                case .check: activeViewModel.checkBoard()
                case .export: activeViewModel.exportForManufacturing()
                case .preview: PCB3DPreviewWindowController.present(viewModel: activeViewModel)
                case .arrange: activeViewModel.arrangeBoardParts()
                case .fit: activeViewModel.fitBoardOutline()
                }
            }
            pane.boardPanel.onClose = { [weak self] in self?.activeViewModel.pcbPanel = nil }
        }
    }

    // MARK: - Split view in its own window

    func setSplitFloating(_ floating: Bool) {
        guard floating != isSplitFloating else { return }
        if !floating {
            rememberSplitFrame()
        }
        isSplitFloating = floating
        splitDefaults.set(floating, forKey: Self.splitFloatingKey)
        refresh()
        root.needsLayout = true
    }

    /// Puts the second pane in its window or back beside the first, as the state asks.
    private func placeSplitPane() {
        let isSplit = viewModel.isSplitView
        let floats = isSplit && isSplitFloating && !isSplitMinimised && !isClosed
        secondaryPane.paneHeader?.isFloating = floats

        if floats, splitWindow == nil {
            secondaryPane.removeFromSuperview()
            canvasSplit.adjustSubviews()
            let host = SplitPaneWindow(content: secondaryPane, frame: splitWindowFrame())
            host.onClose = { [weak self] in self?.setSplitFloating(false) }
            host.onBecomeKey = { [weak self] in
                guard let self else { return }
                windows.becameMain(self)
            }
            host.onChange = { [weak self] in self?.updateOcclusion() }
            host.onFrameChange = { [weak self] in
                guard let self, splitDrag == nil else { return }
                rememberSplitFrame()
            }
            splitWindow = host
            host.setShown(!isMainClosed && !isHiddenTab)
        } else if !floats {
            closeSplitWindow()
        }

        if isSplit, !floats, secondaryPane.superview == nil {
            secondaryPane.autoresizingMask = []
            secondaryPane.frame = NSRect(x: root.bounds.midX, y: 0, width: root.bounds.midX, height: root.bounds.height)
            canvasSplit.addArrangedSubview(secondaryPane)
        } else if !isSplit, secondaryPane.superview != nil {
            secondaryPane.content = nil
            secondaryPane.removeFromSuperview()
            canvasSplit.adjustSubviews()
        } else if !isSplit {
            secondaryPane.content = nil
        }
    }

    private func closeSplitWindow() {
        guard let host = splitWindow else { return }
        rememberSplitFrame()
        splitWindow = nil
        host.close()
    }

    private func rememberSplitFrame() {
        guard let frame = splitWindow?.window.frame else { return }
        splitDefaults.set(NSStringFromRect(frame), forKey: Self.splitFrameKey)
    }

    private func splitWindowFrame() -> NSRect {
        let main = window?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let stored = splitDefaults.string(forKey: Self.splitFrameKey).map(NSRectFromString)
        let frame = stored.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
            ?? NSRect(x: main.midX, y: main.minY + 40,
                      width: max(420, main.width / 2), height: max(320, main.height - 80))
        return PaneGeometry.onScreen(frame, screens: NSScreen.screens.map(\.visibleFrame))
    }

    private func beginSplitDrag(at point: NSPoint) {
        splitDrag = (point, splitWindow?.window.frame.origin ?? .zero, false)
    }

    private func dragSplit(to point: NSPoint) {
        guard var drag = splitDrag else { return }
        if !drag.moved, hypot(point.x - drag.pointer.x, point.y - drag.pointer.y) < 3 { return }
        drag.moved = true
        if splitWindow == nil, let main = window, !main.frame.contains(point) {
            setSplitFloating(true)
            if let torn = splitWindow?.window {
                torn.setFrameTopLeftPoint(NSPoint(x: point.x - 80, y: point.y + 40))
                drag.pointer = point
                drag.origin = torn.frame.origin
            }
        }
        splitDrag = drag
        splitWindow?.window.setFrameOrigin(NSPoint(x: drag.origin.x + point.x - drag.pointer.x,
                                                   y: drag.origin.y + point.y - drag.pointer.y))
    }

    private func endSplitDrag(at point: NSPoint) {
        guard let drag = splitDrag else { return }
        splitDrag = nil
        guard drag.moved, splitWindow != nil else { return }
        if let main = window, main.frame.contains(point) {
            setSplitFloating(false)
        } else {
            rememberSplitFrame()
        }
    }

    func setSplitMinimised(_ minimised: Bool) {
        // The bar goes to the edge the pane was nearest.
        if minimised {
            if let torn = splitWindow?.window, let main = window {
                splitBarOnLeft = torn.frame.midX < main.frame.midX
            } else {
                splitBarOnLeft = false
            }
            splitDefaults.set(splitBarOnLeft, forKey: Self.splitBarOnLeftKey)
        }
        isSplitMinimised = minimised
        splitDefaults.set(minimised, forKey: Self.splitMinimisedKey)
        secondaryPane.isHidden = minimised
        // Commands follow the focused pane, which must be one on screen.
        if minimised { window?.makeFirstResponder(primaryContent) }
        refresh()
    }

    /// The part of the window between the sidebars.
    private func unobstructedSpan() -> (minX: CGFloat, width: CGFloat) {
        let left = viewModel.showLeftSidebar ? CGFloat(settings.leftSidebarWidth) + 10 : 0
        let right = viewModel.showRightSidebar ? CGFloat(settings.rightSidebarWidth) + 10 : 0
        return (left, max(0, root.bounds.width - left - right))
    }

    private func layoutCanvases(leftInset: CGFloat, rightInset: CGFloat) {
        let split = viewModel.isSplitView && !isSplitMinimised && splitWindow == nil
        // Clear of the playback and issue pills, which float at the same height.
        let pills = isPlaybackShown || !issuePill.isHidden
        let isUnderPlayback = isPlaybackShown && viewModel.viewMode == .pcb
        let top = root.safeAreaInsets.top + 6 + ((split && pills) || isUnderPlayback ? 40 : 0)
        canvasSplit.frame = root.bounds

        primaryPane.leadingToolInset = ToolRailView.size.width + 14
        primaryPane.setInsets(left: leftInset, right: split ? 0 : rightInset, top: top, bottom: drawerInset)
        primaryPane.trailingPillInset = split || issuePill.isHidden ? 0 : issuePill.fittingSize.width + 8
        secondaryPane.setInsets(left: 0, right: rightInset, top: top, bottom: drawerInset)
        if split {
            let span = unobstructedSpan()
            canvasSplit.place(divider: (span.minX + span.width * splitFraction - canvasSplit.dividerThickness / 2).rounded())
        } else {
            primaryPane.frame = canvasSplit.bounds
            canvasSplit.needsDisplay = true
        }
        primaryPane.layoutContent()
        if split {
            secondaryPane.layoutContent()
        } else if splitWindow != nil {
            // In its own window nothing floats over the pane.
            secondaryPane.setInsets(left: 0, right: 0, top: 0, bottom: 0)
            secondaryPane.needsLayout = true
        }
    }

    private func syncCanvas() {
        let isSplit = viewModel.isSplitView
        secondaryPane.isHidden = isSplitMinimised
        placeSplitPane()
        let highlight = isSplitMinimised ? nil : viewModel.crossProbeHighlight()
        sync(primaryPane, mode: viewModel.viewMode, highlight: highlight)
        if isSplit { sync(secondaryPane, mode: viewModel.secondaryViewMode, highlight: highlight) }
        viewModel.canvasController.pcbView = viewModel.viewMode == .pcb ? tab.pcbCanvas : nil
        refitPanesIfRearranged()
    }

    /// Refits when a pane appears, goes, or changes drawing, once it has its new size.
    private func refitPanesIfRearranged() {
        let arrangement = "\(splitWindow != nil)|\(viewModel.isSplitView && !isSplitMinimised)|\(viewModel.isSplitView ? viewModel.secondaryViewMode.rawValue : "")"
        let previous = shownArrangement
        shownArrangement = arrangement
        guard let previous, previous != arrangement else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            root.layoutSubtreeIfNeeded()
            for pane in viewModel.isSplitView ? [primaryPane, secondaryPane] : [primaryPane] {
                (pane.content as? CircuitCanvasNSView)?.zoomToFitVisibleArea()
                (pane.content as? PCBCanvasNSView)?.zoomToFit()
            }
        }
    }

    private func sync(_ pane: CanvasPaneView, mode: CanvasViewMode, highlight: CrossProbeHighlight?) {
        let shown = pane.content
        let content: NSView
        if mode == .pcb {
            let board = tab.boardCanvas(secondary: pane.isSecondary)
            content = board
            pane.content = board
            var options = viewModel.displayOptions
            options.isSimulating = false
            if board.theme != options { board.theme = options }
            if board.tool != viewModel.tool { board.tool = viewModel.tool }
            if board.activeLayer != viewModel.pcbRouteLayer { board.activeLayer = viewModel.pcbRouteLayer }
            board.document = viewModel.document
            board.selectedComponentIDs = viewModel.selection.componentIDs
            board.selectedTraceIDs = viewModel.pcbTraceSelection
            board.selectedViaIDs = viewModel.pcbViaSelection
            board.crossProbe = highlight
            pane.pcbBar.update(
                layer: viewModel.pcbRouteLayer,
                openConnections: board.airwires.count,
                isRouting: viewModel.isAutoRouting
            )
            pane.showBoardPanel(viewModel.pcbPanel, document: viewModel.document,
                                clearanceMM: viewModel.settings.pcbRules.clearanceMM)
        } else {
            let circuit = tab.circuitCanvas(secondary: pane.isSecondary)
            content = circuit
            pane.content = circuit
            if circuit.tool != viewModel.tool { circuit.tool = viewModel.tool }
            var options = viewModel.displayOptions
            options.isSimulating = viewModel.isSimulating
            options.renderStyle = mode == .schematic ? .schematic : .physical
            if circuit.displayOptions != options { circuit.displayOptions = options }
            if circuit.isSimulating != viewModel.isSimulating { circuit.isSimulating = viewModel.isSimulating }
            circuit.isSimulationPaused = viewModel.isPaused
            var probes = viewModel.showMultimeter ? viewModel.multimeterProbes : MultimeterProbes()
            if mode == .schematic {
                let sheet = viewModel.schematicSheet
                probes.redEndpoint = probes.redEndpoint.flatMap(sheet.viewEndpoint)
                probes.blackEndpoint = probes.blackEndpoint.flatMap(sheet.viewEndpoint)
            }
            if tab.lastProbes[ObjectIdentifier(circuit)] != probes {
                tab.lastProbes[ObjectIdentifier(circuit)] = probes
                circuit.multimeterProbes = probes
            }
            // While something is being dragged on the schematic, the canvas's own copy leads.
            if mode != .schematic || !viewModel.holdsSchematicStill {
                let document = viewModel.drawnDocument(mode)
                if circuit.document != document { circuit.document = document }
            }
            if circuit.selection != viewModel.selection { circuit.selection = viewModel.selection }
            circuit.crossProbe = mode == .schematic ? highlight.map(viewModel.schematicSheet.drawn) : highlight
            showReadings(on: circuit)
        }
        pane.setMode(mode)
        // Swapping a pane's view takes the keyboard with it.
        if let shown, shown !== content, window?.firstResponder === window {
            window?.makeFirstResponder(content)
        }
    }
}
