import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine
import Combine

/// Owns the studio window: the full-bleed canvas, the floating panels and the sheets.
@MainActor
final class StudioWindowController: NSWindowController, NSWindowDelegate {
    private let viewModel: StudioViewModel
    private var settings: StudioSettings { viewModel.settings }

    private let root = StudioRootView()
    private let canvas = CircuitCanvasNSView(frame: .zero)
    private let toolbarController: StudioToolbarController

    private let library: ComponentLibraryPanelView
    private let inspector: InspectorPanelView
    private let statusBar: StatusBarPanelView
    private let drawer: OscilloscopeDrawerPanelView
    private let meter: MultimeterHUDPanelView
    private let toastLabel = UI.label("", size: 12, weight: .semibold)
    private let toastIcon = UI.image("bolt.circle.fill", size: 13)

    private let libraryGlass: NSGlassEffectView
    private let inspectorGlass: NSGlassEffectView
    private let statusGlass: NSGlassEffectView
    private let drawerGlass: NSGlassEffectView
    private let meterGlass: NSGlassEffectView
    private let toastGlass: NSGlassEffectView
    private var leftHandle: ResizeHandleView!
    private var rightHandle: ResizeHandleView!

    private var palette: CommandPalettePanelView?
    private var sheet: (kind: SheetKind, controller: StudioSheetController)?
    private var modelObserver: Coalescer?
    private var liveObserver: Coalescer?
    private var lastProbes: MultimeterProbes?
    private var lastTheme: ThemeChoice?

    private let inset: CGFloat = 10

    private enum SheetKind { case templates, createIC, engineering }

    init(viewModel: StudioViewModel, showSettings: @escaping () -> Void) {
        self.viewModel = viewModel
        toolbarController = StudioToolbarController(viewModel: viewModel, showSettings: showSettings)
        library = ComponentLibraryPanelView(viewModel: viewModel)
        inspector = InspectorPanelView(viewModel: viewModel)
        statusBar = StatusBarPanelView(viewModel: viewModel)
        drawer = OscilloscopeDrawerPanelView(viewModel: viewModel)
        meter = MultimeterHUDPanelView(viewModel: viewModel)
        libraryGlass = StudioTheme.glass(library)
        inspectorGlass = StudioTheme.glass(inspector)
        statusGlass = StudioTheme.glass(statusBar, radius: StudioTheme.cardRadius)
        drawerGlass = StudioTheme.glass(drawer)
        meterGlass = StudioTheme.glass(meter)

        let toast = UI.stack([toastIcon, toastLabel], spacing: 7, insets: NSEdgeInsets(top: 7, left: 12, bottom: 7, right: 12))
        toastGlass = StudioTheme.glass(toast, radius: StudioTheme.cardRadius, interactive: false)

        let window = StudioWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1380, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)

        window.delegate = self
        window.minSize = NSSize(width: 1100, height: 700)
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.toolbar = toolbarController.toolbar

        buildViewHierarchy()
        window.contentView = root
        window.center()
        window.setFrameAutosaveName("StudioWindow")
        window.initialFirstResponder = canvas

        viewModel.canvasController.attach(canvas)
        canvas.callbacks = viewModel.makeCanvasCallbacks()

        modelObserver = Coalescer([viewModel.objectWillChange, viewModel.canvasController.objectWillChange]) { [weak self] in
            self?.refresh()
        }
        liveObserver = Coalescer([viewModel.simulationStore.objectWillChange]) { [weak self] in
            self?.refreshLive()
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
        inspector.prefersCompactControlSizeMetrics = true

        for view in [canvas, statusGlass, drawerGlass, meterGlass, toastGlass,
                     libraryGlass, inspectorGlass, leftHandle!, rightHandle!] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            root.addSubview(view)
        }
        root.onLayout = { [weak self] in self?.layoutPanels() }
    }

    // MARK: - Layout

    private func layoutPanels() {
        let bounds = root.bounds
        let top = root.safeAreaInsets.top + inset
        let leftWidth = viewModel.showLeftSidebar ? CGFloat(settings.leftSidebarWidth) : 0
        let rightWidth = viewModel.showRightSidebar ? CGFloat(settings.rightSidebarWidth) : 0
        let height = max(0, bounds.height - top - inset)

        canvas.frame = bounds
        canvas.leftSidebarInset = leftWidth > 0 ? leftWidth + 16 : 0
        canvas.rightSidebarInset = rightWidth > 0 ? rightWidth + 16 : 0

        canvas.bottomPanelInset = viewModel.showOscilloscopeDrawer ? 213 : 0

        libraryGlass.frame = NSRect(x: inset, y: top, width: leftWidth, height: height)
        inspectorGlass.frame = NSRect(x: bounds.width - inset - rightWidth, y: top, width: rightWidth, height: height)
        leftHandle.frame = NSRect(x: libraryGlass.frame.maxX - 2, y: top, width: 10, height: height)
        rightHandle.frame = NSRect(x: inspectorGlass.frame.minX - 8, y: top, width: 10, height: height)

        let minX = leftWidth > 0 ? inset + leftWidth + inset : inset
        let maxX = rightWidth > 0 ? bounds.width - inset - rightWidth - inset : bounds.width - inset
        let width = max(0, maxX - minX)

        var bottom = bounds.height - inset
        statusGlass.frame = NSRect(x: minX, y: bottom - 30, width: width, height: 30)
        bottom -= 38
        if viewModel.showOscilloscopeDrawer {
            drawerGlass.frame = NSRect(x: minX, y: bottom - 205, width: width, height: 205)
            bottom -= 213
        }
        if viewModel.showMultimeter {
            let size = meter.fittingSize
            let meterHeight = min(size.height, max(0, bottom - top))
            meterGlass.frame = NSRect(x: minX, y: bottom - meterHeight, width: 290, height: meterHeight)
        }
        let toastSize = toastGlass.contentView?.fittingSize ?? .zero
        let toastWidth = min(toastSize.width, width)
        toastGlass.frame = NSRect(x: (minX + (width - toastWidth) / 2).rounded(), y: top, width: toastWidth, height: toastSize.height)
        palette?.frame = bounds

        viewModel.canvasSize = bounds.size
        viewModel.unobstructedCanvasSize = CGSize(
            width: bounds.width - leftWidth - rightWidth - inset * 4,
            height: bounds.height - top - (viewModel.showOscilloscopeDrawer ? 213 : 0) - 60
        )
    }

    // MARK: - Model → Views

    private func refresh() {
        if lastTheme != settings.theme {
            lastTheme = settings.theme
            NSApp.appearance = settings.theme.appearance
        }
        syncCanvas()

        window?.title = viewModel.document.title.isEmpty ? "Breadboard Studio" : viewModel.document.title
        window?.subtitle = viewModel.currentFileURL?.lastPathComponent ?? ""
        window?.isDocumentEdited = viewModel.hasUnsavedChanges

        libraryGlass.isHidden = !viewModel.showLeftSidebar
        leftHandle.isHidden = !viewModel.showLeftSidebar
        inspectorGlass.isHidden = !viewModel.showRightSidebar
        rightHandle.isHidden = !viewModel.showRightSidebar
        drawerGlass.isHidden = !viewModel.showOscilloscopeDrawer
        meterGlass.isHidden = !viewModel.showMultimeter
        toastGlass.isHidden = viewModel.statusToast == nil
        toastLabel.stringValue = viewModel.statusToast ?? ""
        toastIcon.contentTintColor = settings.accentColor

        toolbarController.update()
        if viewModel.showLeftSidebar { library.update() }
        if viewModel.showRightSidebar { inspector.update() }
        statusBar.update()
        if viewModel.showOscilloscopeDrawer { drawer.update() }
        meter.update()

        syncPalette()
        syncSheet()
        root.needsLayout = true
    }

    /// Solver ticks only touch the views that show readings.
    private func refreshLive() {
        canvas.snapshot = viewModel.snapshot
        if viewModel.showRightSidebar { inspector.update() }
        statusBar.update()
        if viewModel.showOscilloscopeDrawer { drawer.update() }
        if viewModel.showMultimeter { meter.update() }
    }

    private func syncCanvas() {
        if canvas.tool != viewModel.tool { canvas.tool = viewModel.tool }
        var options = viewModel.displayOptions
        options.isSimulating = viewModel.isSimulating
        if canvas.displayOptions != options { canvas.displayOptions = options }
        if canvas.isSimulating != viewModel.isSimulating { canvas.isSimulating = viewModel.isSimulating }
        let probes = viewModel.showMultimeter ? viewModel.multimeterProbes : MultimeterProbes()
        if lastProbes != probes {
            lastProbes = probes
            canvas.multimeterProbes = probes
        }
        if canvas.document != viewModel.document { canvas.document = viewModel.document }
        if canvas.selection != viewModel.selection { canvas.selection = viewModel.selection }
    }

    private func syncPalette() {
        if viewModel.showCommandPalette, palette == nil {
            let view = CommandPalettePanelView(viewModel: viewModel)
            view.frame = root.bounds
            root.addSubview(view)
            palette = view
            view.focusSearch()
        } else if !viewModel.showCommandPalette, let view = palette {
            view.removeFromSuperview()
            palette = nil
        }
    }

    private func syncSheet() {
        let wanted: SheetKind? = viewModel.showTemplatesSheet ? .templates
            : viewModel.showCreateICSheet ? .createIC
            : viewModel.showEngineeringSheet ? .engineering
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
        case .engineering: controller = EngineeringExportSheetController(viewModel: viewModel)
        }
        controller.onClose = { [weak self] in
            guard let self else { return }
            sheet = nil
            viewModel.showTemplatesSheet = false
            viewModel.showCreateICSheet = false
            viewModel.showEngineeringSheet = false
        }
        sheet = (wanted, controller)
        controller.present(on: window)
    }

    // MARK: - Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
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
