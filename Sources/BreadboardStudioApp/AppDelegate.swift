import AppKit
import CircuitCanvas
import CircuitCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private lazy var viewModel = StudioViewModel()
    private var windowController: StudioWindowController?
    private var settingsController: SettingsWindowController?
    private var welcomeController: WelcomeWindowController?
    private var pendingURL: URL?

    private var settings: StudioSettings { viewModel.settings }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = settings.appearance
        NSApp.mainMenu = makeMainMenu()
        if let pendingURL {
            self.pendingURL = nil
            showStudio()
            viewModel.openDocument(at: pendingURL)
        } else if WelcomeWindowController.showsOnLaunch {
            showWelcome(nil)
        } else {
            showStudio()
        }
        NSApp.activate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        if NSApp.mainMenu == nil {
            pendingURL = url
        } else {
            showStudio()
            viewModel.openDocument(at: url)
        }
    }

    /// Shows the main window, creating it on first use, and dismisses the Welcome window.
    private func showStudio() {
        let controller = windowController ?? StudioWindowController(viewModel: viewModel) { [weak self] in
            self?.showSettings(nil)
        }
        windowController = controller
        controller.showWindow(nil)
        welcomeController?.close()
    }

    @objc private func showWelcome(_ sender: Any?) {
        if welcomeController == nil {
            welcomeController = WelcomeWindowController { [weak self] action in
                self?.perform(action)
            }
        }
        welcomeController?.showWindow(sender)
        welcomeController?.window?.makeKeyAndOrderFront(sender)
    }

    private func perform(_ action: WelcomeAction) {
        switch action {
        case .newFreeForm:
            showStudio()
            viewModel.newFreeFormDocument()
        case .newBreadboard:
            showStudio()
            viewModel.newBreadboardDocument()
        case .open:
            if viewModel.openDocument() { showStudio() }
        case .openRecent(let url):
            if viewModel.openDocument(at: url) { showStudio() }
        case .templates:
            showStudio()
            viewModel.showTemplatesSheet = true
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        viewModel.confirmDiscardIfNeeded(actionTitle: "quitting") ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: - Menu

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        /// An item handled by this delegate.
        func own(_ title: String, _ action: Selector, _ key: String = "", _ mask: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mask
            item.target = self
            return item
        }
        /// An item sent down the responder chain.
        func chain(_ title: String, _ action: Selector, _ key: String = "", _ mask: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mask
            return item
        }

        _ = submenu("Breadboard Studio", [
            chain("About Breadboard Studio", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            own("Settings…", #selector(showSettings(_:)), ","),
            .separator(),
            chain("Hide Breadboard Studio", #selector(NSApplication.hide(_:)), "h"),
            chain("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            chain("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            chain("Quit Breadboard Studio", #selector(NSApplication.terminate(_:)), "q"),
        ])

        let exportMenu = NSMenu(title: "Export")
        [
            own("Export as PNG…", #selector(exportPNG)),
            own("Export as PDF…", #selector(exportPDF)),
            own("Export as SVG…", #selector(exportSVG)),
            .separator(),
            own("Export SPICE Netlist (.cir)…", #selector(exportSPICE)),
            own("Export BOM (Markdown)…", #selector(exportBOMMarkdown)),
            own("Export BOM (CSV)…", #selector(exportBOMCSV)),
        ].forEach(exportMenu.addItem)
        let exportItem = NSMenuItem(title: "Export", action: nil, keyEquivalent: "")
        exportItem.submenu = exportMenu

        _ = submenu("File", [
            own("New Free-Form Circuit", #selector(newFreeFormCircuit), "n"),
            own("New Breadboard Circuit", #selector(newBreadboardCircuit), "n", [.command, .shift]),
            own("New from Template or Lab…", #selector(showTemplates), "n", [.command, .option]),
            own("Open…", #selector(openCircuit), "o"),
            own("Import SPICE Netlist (.cir)…", #selector(importSPICE)),
            .separator(),
            chain("Close", #selector(NSWindow.performClose(_:)), "w"),
            own("Save", #selector(saveCircuit), "s"),
            own("Save As…", #selector(saveCircuitAs), "s", [.command, .shift]),
            .separator(),
            exportItem,
            own("View BOM & SPICE…", #selector(showEngineering)),
        ])

        _ = submenu("Edit", [
            own("Undo", #selector(performUndo), "z"),
            own("Redo", #selector(performRedo), "z", [.command, .shift]),
            .separator(),
            chain("Cut", #selector(NSText.cut(_:)), "x"),
            chain("Copy", #selector(NSText.copy(_:)), "c"),
            chain("Paste", #selector(NSText.paste(_:)), "v"),
            chain("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            own("Duplicate", #selector(duplicate), "d"),
            own("Rotate Clockwise", #selector(rotateClockwise), "r", []),
            own("Rotate Counter-Clockwise", #selector(rotateCounterClockwise), "r", .shift),
            own("Delete", #selector(deleteItems), "\u{8}"),
            .separator(),
            own("Package Selection as Custom IC…", #selector(packageIC)),
        ])

        _ = submenu("View", [
            own("Toggle Library", #selector(toggleLibrary), "1"),
            own("Toggle Inspector", #selector(toggleInspector), "2"),
            own("Toggle Oscilloscope", #selector(toggleScope), "3"),
            own("Toggle Mini-Map", #selector(toggleMiniMap)),
            .separator(),
            own("Show Grid", #selector(toggleGrid)),
            own("Snap to Grid", #selector(toggleSnap)),
            own("Full-Screen Crosshair", #selector(toggleCrosshair)),
            own("Show Current Flow", #selector(toggleCurrentFlow)),
            own("Show Voltage Heat-Map", #selector(toggleVoltageColors)),
            .separator(),
            own("Zoom In", #selector(zoomIn), "+"),
            own("Zoom Out", #selector(zoomOut), "-"),
            own("Actual Size", #selector(actualSize), "0"),
            own("Zoom to Fit", #selector(zoomToFit), "9"),
            .separator(),
            own("Command Palette…", #selector(toggleCommandPalette), "k"),
            chain("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])

        _ = submenu("Simulation", [
            own("Simulate Mode", #selector(toggleSimulate), "p"),
            own("Pause Simulation", #selector(togglePause), "p", [.command, .shift]),
            own("Step Once", #selector(stepOnce), "]"),
            own("Reset Simulation", #selector(resetSimulation), "k", [.command, .shift]),
            .separator(),
            own("Benchtop Multimeter", #selector(toggleMultimeter), "m", [.command, .shift]),
            own("Circuit Analyzer…", #selector(showAnalyzer), "a", [.command, .shift]),
        ])

        NSApp.windowsMenu = submenu("Window", [
            chain("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            chain("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            own("Welcome to Breadboard Studio", #selector(showWelcome(_:)), "1", [.command, .shift]),
            chain("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        return main
    }

    // MARK: - Validation

    private var focusedTextView: NSTextView? {
        NSApp.keyWindow?.firstResponder as? NSTextView
    }

    private var isStudioFrontmost: Bool {
        NSApp.modalWindow == nil && NSApp.keyWindow === windowController?.window
            && windowController?.window?.attachedSheet == nil
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let studio = isStudioFrontmost
        switch item.action {
        case #selector(showSettings(_:)), #selector(showWelcome(_:)):
            return true
        case #selector(newFreeFormCircuit), #selector(newBreadboardCircuit), #selector(openCircuit),
             #selector(showTemplates), #selector(importSPICE):
            return NSApp.modalWindow == nil && windowController?.window?.attachedSheet == nil
        case #selector(showAnalyzer):
            return NSApp.modalWindow == nil && windowController?.window?.attachedSheet == nil
        case #selector(performUndo):
            return focusedTextView?.undoManager?.canUndo ?? (studio && viewModel.canUndo)
        case #selector(performRedo):
            return focusedTextView?.undoManager?.canRedo ?? (studio && viewModel.canRedo)
        case #selector(deleteItems):
            return focusedTextView != nil || (studio && viewModel.hasSelection)
        case #selector(duplicate):
            return studio && viewModel.hasSelection
        case #selector(rotateClockwise), #selector(rotateCounterClockwise):
            // Bare-letter shortcuts must never steal typing.
            return studio && focusedTextView == nil && !viewModel.selection.componentIDs.isEmpty
        case #selector(packageIC):
            return studio && !viewModel.selection.componentIDs.isEmpty
        case #selector(toggleMiniMap):
            item.state = settings.showMiniMap ? .on : .off
        case #selector(toggleGrid):
            item.state = viewModel.showsGrid ? .on : .off
        case #selector(toggleSnap):
            item.state = settings.snapToGrid ? .on : .off
        case #selector(toggleCrosshair):
            item.state = settings.showFullCrosshair ? .on : .off
        case #selector(toggleCurrentFlow):
            item.state = settings.showCurrentFlow ? .on : .off
        case #selector(toggleVoltageColors):
            item.state = settings.showVoltageColors ? .on : .off
        case #selector(toggleSimulate):
            item.state = viewModel.isSimulating ? .on : .off
        case #selector(togglePause):
            item.title = viewModel.isPaused ? "Resume Simulation" : "Pause Simulation"
            return studio && viewModel.isSimulating
        case #selector(toggleMultimeter):
            item.state = viewModel.showMultimeter ? .on : .off
        default:
            break
        }
        return studio
    }

    // MARK: - Actions

    @objc func showSettings(_ sender: Any?) {
        if settingsController == nil {
            settingsController = SettingsWindowController(settings: settings)
        }
        settingsController?.showWindow(sender)
        settingsController?.window?.makeKeyAndOrderFront(sender)
    }

    @objc private func performUndo() {
        if let text = focusedTextView { text.undoManager?.undo() } else { viewModel.undo() }
    }

    @objc private func performRedo() {
        if let text = focusedTextView { text.undoManager?.redo() } else { viewModel.redo() }
    }

    @objc private func deleteItems() {
        if let text = focusedTextView {
            text.deleteToBeginningOfLine(nil)
        } else {
            viewModel.deleteSelected()
        }
    }

    @objc private func newFreeFormCircuit() { perform(.newFreeForm) }
    @objc private func newBreadboardCircuit() { perform(.newBreadboard) }
    @objc private func showTemplates() { perform(.templates) }
    @objc private func openCircuit() { perform(.open) }
    @objc private func importSPICE() {
        showStudio()
        viewModel.importSPICENetlist()
    }
    @objc private func saveCircuit() { viewModel.saveDocument() }
    @objc private func saveCircuitAs() { viewModel.saveDocumentAs() }
    @objc private func exportPNG() { viewModel.exportPNG() }
    @objc private func exportPDF() { viewModel.exportPDF() }
    @objc private func exportSVG() { viewModel.exportSVG() }
    @objc private func exportSPICE() { viewModel.exportSPICE() }
    @objc private func exportBOMMarkdown() { viewModel.exportBOM(.markdown) }
    @objc private func exportBOMCSV() { viewModel.exportBOM(.csv) }
    @objc private func showEngineering() { viewModel.showEngineering(.bom) }
    @objc private func duplicate() { viewModel.duplicateSelected() }
    @objc private func rotateClockwise() { viewModel.rotateSelected(clockwise: true) }
    @objc private func rotateCounterClockwise() { viewModel.rotateSelected(clockwise: false) }
    @objc private func packageIC() { viewModel.showCreateICSheet = true }
    @objc private func toggleLibrary() { viewModel.showLeftSidebar.toggle() }
    @objc private func toggleInspector() { viewModel.showRightSidebar.toggle() }
    @objc private func toggleScope() { viewModel.showOscilloscopeDrawer.toggle() }
    @objc private func toggleMiniMap() { viewModel.setSetting(\.showMiniMap, !settings.showMiniMap) }
    @objc private func toggleGrid() { viewModel.showsGrid.toggle() }
    @objc private func toggleSnap() { viewModel.setSetting(\.snapToGrid, !settings.snapToGrid) }
    @objc private func toggleCrosshair() { viewModel.setSetting(\.showFullCrosshair, !settings.showFullCrosshair) }
    @objc private func toggleCurrentFlow() { viewModel.setSetting(\.showCurrentFlow, !settings.showCurrentFlow) }
    @objc private func toggleVoltageColors() { viewModel.setSetting(\.showVoltageColors, !settings.showVoltageColors) }
    @objc private func zoomIn() { viewModel.canvasController.zoomIn() }
    @objc private func zoomOut() { viewModel.canvasController.zoomOut() }
    @objc private func actualSize() { viewModel.canvasController.resetZoom() }
    @objc private func zoomToFit() { viewModel.zoomToFit() }
    @objc private func toggleCommandPalette() { viewModel.toggleCommandPalette() }
    @objc private func toggleSimulate() { viewModel.toggleSimulation() }
    @objc private func togglePause() { viewModel.togglePause() }
    @objc private func stepOnce() { viewModel.stepOnce() }
    @objc private func resetSimulation() { viewModel.resetSimulation() }
    @objc private func showAnalyzer() { viewModel.showCircuitAnalyzer() }
    @objc private func toggleMultimeter() { viewModel.setMultimeterVisible(!viewModel.showMultimeter) }
}
