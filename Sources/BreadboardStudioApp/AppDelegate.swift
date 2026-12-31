import AppKit
import CircuitCanvas
import CircuitCore

/// A menu item that carries its own action, availability and checkmark.
private final class CommandItem: NSMenuItem {
    var run: () -> Void = {}
    var available: () -> Bool = { true }
    var checked: (() -> Bool)?
    var dynamicTitle: (() -> String)?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    /// The document the studio window opens with.
    private lazy var firstViewModel = StudioViewModel()
    /// The front tab's document.
    private var viewModel: StudioViewModel { windowController?.activeViewModel ?? firstViewModel }
    private var windowController: StudioWindowController?
    private var settingsController: SettingsWindowController?
    private var welcomeController: WelcomeWindowController?
    private var tourController: GuidedTourController?
    private weak var tourViewModel: StudioViewModel?
    private var shortcutsController: KeyboardShortcutsWindowController?
    private var aboutController: AboutWindowController?
    private let recentMenu = NSMenu(title: "Open Recent")
    private var pendingURL: URL?
    private var bridge: MCPBridgeServer?

    /// Read directly, so launch and menu state need no document.
    private var settings: StudioSettings { StudioSettings.shared }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = settings.appearance
        NSApp.mainMenu = makeMainMenu()
        if let pendingURL {
            self.pendingURL = nil
            open(pendingURL)
        } else {
            start()
        }
        RecoveryPrompt.offer { [weak self] record in self?.restore(record) ?? false }
        // Launch Services activates a bundled app itself, except when asked not to (`open -g`).
        if Bundle.main.bundleIdentifier == nil {
            NSApp.activate()
        }
        startBridge()
    }

    private func start() {
        switch settings.launchBehavior {
        case .welcome:
            showWelcome()
        case .newCircuit:
            showStudio()
        case .reopenLast:
            if let last = RecentDocumentsStore.shared.urls.first {
                open(last)
            } else {
                showWelcome()
            }
        }
    }

    /// Opens a recovery copy as an unsaved circuit, never over the file it came from.
    private func restore(_ record: RecoveryRecord) -> Bool {
        guard let document = try? CircuitDocument.decodeJSON(record.document) else { return false }
        showStudio()
        if !viewModel.isUntouched { windowController?.newTab() }
        viewModel.replaceDocument(document, url: nil, isSaved: false)
        viewModel.scheduleZoomToFit()
        return viewModel.autosaver.run() == .recovered
    }

    /// Lets the MCP server drive this instance over localhost.
    private func startBridge() {
        var router = MCPBridgeRouter { [unowned self] in viewModel }
        router.didChange = { [weak self] in self?.showStudioBehindOtherWindows() }
        let bridge = MCPBridgeServer(router: router)
        bridge.start()
        self.bridge = bridge
    }

    /// Puts the circuit on screen for an MCP edit without taking focus.
    private func showStudioBehindOtherWindows() {
        let controller = makeStudioController()
        if controller.window?.isVisible == false {
            controller.window?.orderBack(nil)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if NSApp.mainMenu == nil {
            pendingURL = urls.first
        } else {
            urls.forEach(open)
        }
    }

    private func open(_ url: URL) {
        showStudio()
        windowController?.open(url)
    }

    /// Shows the main window, creating it on first use, and dismisses the Welcome window.
    private func showStudio() {
        makeStudioController().showWindow(nil)
        welcomeController?.close()
    }

    private func makeStudioController() -> StudioWindowController {
        let controller = windowController ?? StudioWindowController(viewModel: firstViewModel) { [weak self] in
            self?.showSettings()
        }
        windowController = controller
        return controller
    }

    private func showWelcome() {
        if welcomeController == nil {
            welcomeController = WelcomeWindowController { [weak self] action in
                self?.perform(action)
            }
        }
        welcomeController?.showWindow(nil)
        welcomeController?.window?.makeKeyAndOrderFront(nil)
    }

    private func showSettings() {
        if settingsController == nil {
            settingsController = SettingsWindowController(settings: settings)
        }
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    private func showAbout() {
        let controller = aboutController ?? AboutWindowController()
        aboutController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private func startTour() {
        showStudio()
        guard let window = windowController?.window else { return }
        if tourViewModel !== viewModel { tourController = nil }
        let tour = tourController ?? GuidedTourController(viewModel: viewModel)
        tourController = tour
        tourViewModel = viewModel
        tour.start(over: window)
    }

    private func showShortcuts() {
        guard let menu = NSApp.mainMenu else { return }
        let controller = shortcutsController ?? KeyboardShortcutsWindowController(menu: menu)
        shortcutsController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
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
            _ = makeStudioController()
            if viewModel.openDocument() { showStudio() }
        case .openRecent(let url):
            if makeStudioController().open(url) { showStudio() }
        case .templates:
            showStudio()
            viewModel.showTemplatesSheet = true
        case .tour:
            startTour()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let confirmed = windowController?.confirmAllTabs(actionTitle: "quitting")
            ?? viewModel.confirmDiscardIfNeeded(actionTitle: "quitting")
        return confirmed ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A Dock click with every window closed brings back Welcome. A minimised window is left to AppKit.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, !sender.windows.contains(where: \.isMiniaturized) {
            showWelcome()
        }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: - Menu State

    private var focusedTextView: NSTextView? {
        NSApp.keyWindow?.firstResponder as? NSTextView
    }

    private var isStudioFrontmost: Bool {
        // Without the unwrap, no key window and no studio window would compare as identical.
        guard let window = windowController?.window else { return false }
        return NSApp.modalWindow == nil && NSApp.keyWindow === window && window.attachedSheet == nil
    }

    private var isUnblocked: Bool {
        NSApp.modalWindow == nil && windowController?.window?.attachedSheet == nil
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let item = item as? CommandItem else { return true }
        if let checked = item.checked { item.state = checked() ? .on : .off }
        if let title = item.dynamicTitle { item.title = title() }
        return item.available()
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        (sender as? CommandItem)?.run()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        let recents = RecentDocumentsStore.shared.urls
        for url in recents {
            let item = command(url.lastPathComponent, available: { [unowned self] in isUnblocked }) { [unowned self] in
                perform(.openRecent(url))
            }
            item.toolTip = url.path
            menu.addItem(item)
        }
        if !recents.isEmpty { menu.addItem(.separator()) }
        menu.addItem(command("Clear Menu", available: { !recents.isEmpty }) {
            RecentDocumentsStore.shared.clear()
        })
    }

    // MARK: - Item Builders

    private func command(
        _ title: String,
        _ key: String = "",
        _ mask: NSEvent.ModifierFlags = .command,
        available: @escaping () -> Bool = { true },
        checked: (() -> Bool)? = nil,
        run: @escaping () -> Void
    ) -> CommandItem {
        let item = CommandItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = mask
        item.target = self
        item.available = available
        item.checked = checked
        item.run = run
        return item
    }

    /// A command that needs the studio window in front.
    private func studio(
        _ title: String,
        _ key: String = "",
        _ mask: NSEvent.ModifierFlags = .command,
        when: @escaping () -> Bool = { true },
        checked: (() -> Bool)? = nil,
        run: @escaping () -> Void
    ) -> CommandItem {
        command(title, key, mask, available: { [unowned self] in isStudioFrontmost && when() }, checked: checked, run: run)
    }

    private func setting(
        _ title: String,
        _ path: ReferenceWritableKeyPath<StudioSettings, Bool>,
        _ key: String = ""
    ) -> CommandItem {
        studio(title, key, checked: { [unowned self] in settings[keyPath: path] }) { [unowned self] in
            viewModel.setSetting(path, !settings[keyPath: path])
        }
    }

    /// An item sent down the responder chain.
    private func chain(
        _ title: String,
        _ action: Selector,
        _ key: String = "",
        _ mask: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mask
        return item
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        return holder
    }

    // MARK: - Menu Bar

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let services = NSMenu(title: "Services")
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        NSApp.servicesMenu = services

        let window = submenu("Window", [
            chain("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            chain("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            command("Welcome to Breadboard Studio", "1", [.command, .shift]) { [unowned self] in showWelcome() },
            .separator(),
            chain("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = window.submenu

        let help = submenu("Help", [
            command("Interactive Guided Tour…", available: { [unowned self] in isUnblocked }) { [unowned self] in startTour() },
            command("Guided Electronics Labs…", available: { [unowned self] in isUnblocked }) { [unowned self] in
                perform(.templates)
            },
            command("Keyboard Shortcuts", "/") { [unowned self] in showShortcuts() },
            studio("Shortcut Cheat Sheet", "?", [], when: { [unowned self] in focusedTextView == nil && isUnblocked }) {
                [unowned self] in viewModel.showCheatSheet.toggle()
            },
            .separator(),
            command("Breadboard Studio on GitHub") {
                if let url = URL(string: "https://github.com/omeriadon/breadboard-studio") {
                    NSWorkspace.shared.open(url)
                }
            },
        ])
        NSApp.helpMenu = help.submenu

        [
            submenu("Breadboard Studio", [
                command("About Breadboard Studio") { [unowned self] in showAbout() },
                .separator(),
                command("Settings…", ",") { [unowned self] in showSettings() },
                command("Interactive Guided Tour…", available: { [unowned self] in isUnblocked }) { [unowned self] in
                    startTour()
                },
                .separator(),
                servicesItem,
                .separator(),
                chain("Hide Breadboard Studio", #selector(NSApplication.hide(_:)), "h"),
                chain("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                chain("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                chain("Quit Breadboard Studio", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            fileMenu(),
            editMenu(),
            circuitMenu(),
            simulationMenu(),
            viewMenu(),
            window,
            help,
        ].forEach(main.addItem)
        return main
    }

    private func fileMenu() -> NSMenuItem {
        let unblocked: () -> Bool = { [unowned self] in isUnblocked }
        recentMenu.delegate = self
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = recentMenu

        return submenu("File", [
            command("New Circuit", "n", available: unblocked) { [unowned self] in perform(.newFreeForm) },
            command("New Breadboard Circuit", "n", [.command, .shift], available: unblocked) { [unowned self] in
                perform(.newBreadboard)
            },
            command("New Tab", "t", available: unblocked) { [unowned self] in
                showStudio()
                windowController?.newTab()
            },
            command("New from Template…", "n", [.command, .option], available: unblocked) { [unowned self] in
                perform(.templates)
            },
            command("Open…", "o", available: unblocked) { [unowned self] in perform(.open) },
            recent,
            .separator(),
            closeItem(),
            command("Close Window", "w", [.command, .shift], available: { NSApp.keyWindow != nil }) {
                NSApp.keyWindow?.performClose(nil)
            },
            studio("Save", "s") { [unowned self] in viewModel.saveDocument() },
            studio("Save As…", "s", [.command, .shift]) { [unowned self] in viewModel.saveDocumentAs() },
            studio("Rename…") { [unowned self] in windowController?.showDocumentPopover() },
            studio("Move To…") { [unowned self] in viewModel.chooseFolderAndMoveDocument() },
            studio("Live Share…") { [unowned self] in windowController?.showLiveShare() },
            studio("Revert to Saved", when: { [unowned self] in viewModel.canRevert }) { [unowned self] in
                viewModel.revertToSaved()
            },
            .separator(),
            command("Import SPICE Netlist or Model…", available: unblocked) { [unowned self] in
                showStudio()
                viewModel.importSPICENetlist()
            },
            submenu("Export", [
                studio("PNG…") { [unowned self] in viewModel.exportPNG() },
                studio("PDF…") { [unowned self] in viewModel.exportPDF() },
                studio("SVG…") { [unowned self] in viewModel.exportSVG() },
                .separator(),
                studio("SPICE Netlist (.cir)…") { [unowned self] in viewModel.exportSPICE() },
                studio("BOM (Markdown)…") { [unowned self] in viewModel.exportBOM(.markdown) },
                studio("BOM (CSV)…") { [unowned self] in viewModel.exportBOM(.csv) },
            ]),
            studio("Show Bill of Materials") { [unowned self] in viewModel.showEngineering(.bom) },
        ])
    }

    /// ⌘W closes a tab in the studio window and the window everywhere else.
    private func closeItem() -> NSMenuItem {
        let studioIsKey: () -> Bool = { [unowned self] in
            windowController?.window != nil && NSApp.keyWindow === windowController?.window
        }
        let item = command("Close", "w", available: { NSApp.keyWindow != nil && NSApp.modalWindow == nil }) { [unowned self] in
            if studioIsKey() {
                windowController?.closeActiveTab()
            } else {
                NSApp.keyWindow?.performClose(nil)
            }
        }
        item.dynamicTitle = { studioIsKey() ? "Close Tab" : "Close" }
        return item
    }

    private func editMenu() -> NSMenuItem {
        let selected: () -> Bool = { [unowned self] in viewModel.hasSelection }
        return submenu("Edit", [
            command("Undo", "z", available: { [unowned self] in
                focusedTextView?.undoManager?.canUndo ?? (isStudioFrontmost && viewModel.canUndo)
            }) { [unowned self] in
                if let text = focusedTextView { text.undoManager?.undo() } else { viewModel.undo() }
            },
            command("Redo", "z", [.command, .shift], available: { [unowned self] in
                focusedTextView?.undoManager?.canRedo ?? (isStudioFrontmost && viewModel.canRedo)
            }) { [unowned self] in
                if let text = focusedTextView { text.undoManager?.redo() } else { viewModel.redo() }
            },
            .separator(),
            chain("Cut", #selector(NSText.cut(_:)), "x"),
            chain("Copy", #selector(NSText.copy(_:)), "c"),
            chain("Paste", #selector(NSText.paste(_:)), "v"),
            studio("Duplicate", "d", when: selected) { [unowned self] in viewModel.duplicateSelected() },
            studio("Repeat Last Placement", "d", .shift, when: { [unowned self] in
                focusedTextView == nil && viewModel.canRepeatPlacement
            }) { [unowned self] in viewModel.repeatLastPlacement() },
            studio("Move (Detach Wires)", "m", [], when: { [unowned self] in
                focusedTextView == nil && !viewModel.selection.componentIDs.isEmpty
            }) { [unowned self] in viewModel.canvasController.canvasView?.beginGrab(.detach) },
            studio("Drag (Stretch Wires)", "g", [], when: { [unowned self] in
                focusedTextView == nil && !viewModel.selection.componentIDs.isEmpty
            }) { [unowned self] in viewModel.canvasController.canvasView?.beginGrab(.rubberBand) },
            command("Delete", "\u{8}", available: { [unowned self] in
                focusedTextView != nil || (isStudioFrontmost && viewModel.hasSelection)
            }) { [unowned self] in
                if let text = focusedTextView { text.deleteToBeginningOfLine(nil) } else { viewModel.deleteSelected() }
            },
            .separator(),
            chain("Select All", #selector(NSText.selectAll(_:)), "a"),
            studio("Select All Components") { [unowned self] in viewModel.selectAllComponents() },
            studio("Select All Wires") { [unowned self] in viewModel.selectAllWires() },
            studio("Deselect All", "a", [.command, .shift], when: selected) { [unowned self] in
                viewModel.selection.clear()
            },
            .separator(),
            studio("Command Palette", "p", [.command, .shift]) { [unowned self] in viewModel.toggleCommandPalette() },
        ])
    }

    private func circuitMenu() -> NSMenuItem {
        // Bare-letter shortcuts must never steal typing.
        let rotatable: () -> Bool = { [unowned self] in
            focusedTextView == nil && !viewModel.selection.componentIDs.isEmpty
        }

        let boards: [(String, BreadboardKind)] = BreadboardKind.allCases
            .filter { $0 != .custom }
            .map { ($0.displayName, $0) }
        let boardItems = boards.map { title, kind in
            studio(title) { [unowned self] in viewModel.addBreadboard(kind: kind) }
        } + [studio("Custom Size Breadboard…") { [unowned self] in viewModel.showCustomBreadboardSheet = true }]

        let parts: [(String, String)] = [
            ("Resistor", "resistor"), ("Red LED", "led_red"), ("Capacitor", "capacitor_electrolytic"),
            ("9V Battery", "battery_9v"), ("Ground", "ground"), ("Toggle Switch", "switch_spst"),
            ("NPN 2N2222", "npn_bjt"), ("Raspberry Pi 4", "raspberry_pi_4"),
            ("Raspberry Pi Pico", "raspberry_pi_pico"), ("Arduino Uno", "arduino_uno_r3"), ("ESP32", "esp32_devkit"),
        ]
        let partItems = parts.map { title, typeID in
            studio(title) { [unowned self] in viewModel.addComponent(typeID: typeID) }
        }

        let align = ComponentAlignment.allCases.map { alignment in
            studio(alignment.title, when: { [unowned self] in viewModel.canAlignSelection }) { [unowned self] in
                viewModel.alignSelected(alignment)
            }
        }
        let distribute = [true, false].map { horizontally in
            studio(horizontally ? "Horizontally" : "Vertically",
                   when: { [unowned self] in viewModel.canDistributeSelection }) { [unowned self] in
                viewModel.distributeSelected(horizontally: horizontally)
            }
        }
        let routing = WireRoutingStyle.allCases.map { style in
            studio(style.rawValue, checked: { [unowned self] in settings.wireRoutingStyle == style }) { [unowned self] in
                viewModel.applyWireStyle(routingStyle: style)
            }
        }
        let colors = WireColor.allCases.map { color in
            let item = studio(color.rawValue, checked: { [unowned self] in settings.wireColor == color }) { [unowned self] in
                viewModel.applyWireStyle(color: color)
            }
            item.image = StudioTheme.swatch(color)
            return item
        }

        return submenu("Circuit", [
            setting("Allow Free-Form Placement", \.allowFreeFormPlacement),
            .separator(),
            studio("Quick Add Component…", "a", [], when: { [unowned self] in focusedTextView == nil }) { [unowned self] in
                viewModel.openAddComponentPalette()
            },
            submenu("Add Breadboard", boardItems),
            submenu("Add Component", partItems),
            studio("Add Label", "t", [], when: { [unowned self] in focusedTextView == nil }) { [unowned self] in
                viewModel.addLabel()
            },
            studio("Add Net Label", "l", [], when: { [unowned self] in focusedTextView == nil }) { [unowned self] in
                viewModel.addNetLabel()
            },
            studio("Add Power Port…", "p", .shift, when: { [unowned self] in focusedTextView == nil }) { [unowned self] in
                viewModel.requestPowerPort()
            },
            studio("Add Equation Block") { [unowned self] in viewModel.addEquationBlock() },
            studio("Quick Edit Value…", "e", [], when: { [unowned self] in
                focusedTextView == nil && viewModel.primaryEditableProperty != nil
            }) { [unowned self] in
                viewModel.requestInlineValueEdit()
            },
            .separator(),
            studio("Rotate Clockwise", "r", [], when: rotatable) { [unowned self] in
                viewModel.rotateSelected(clockwise: true)
            },
            studio("Rotate Counter-Clockwise", "r", .shift, when: rotatable) { [unowned self] in
                viewModel.rotateSelected(clockwise: false)
            },
            studio("Flip Horizontal", "x", [], when: rotatable) { [unowned self] in
                viewModel.flipSelected(horizontal: true)
            },
            studio("Flip Vertical", "y", [], when: rotatable) { [unowned self] in
                viewModel.flipSelected(horizontal: false)
            },
            studio("Probe Tool", "p", [], when: { [unowned self] in focusedTextView == nil }) { [unowned self] in
                viewModel.tool = viewModel.tool == .probe ? .select : .probe
            },
            submenu("Align", align),
            submenu("Distribute", distribute),
            studio("Package Selection as Custom IC…", when: { [unowned self] in
                !viewModel.selection.componentIDs.isEmpty
            }) { [unowned self] in viewModel.showCreateICSheet = true },
            studio("Part Designer…") { [unowned self] in PartDesignerSheetController.present(viewModel: viewModel) },
            studio("Update Board from Circuit") { [unowned self] in viewModel.updateBoardFromCircuit() },
            studio("Auto-Route Board") { [unowned self] in viewModel.toggleAutoRoute() },
            studio("Arrange Board Parts") { [unowned self] in viewModel.arrangeBoardParts() },
            studio("Check Board") { [unowned self] in viewModel.checkBoard() },
            studio("Export for Manufacturing…") { [unowned self] in viewModel.exportForManufacturing() },
            studio("3D PCB Preview…") { [unowned self] in PCB3DPreviewWindowController.present(viewModel: viewModel) },
            .separator(),
            submenu("Wire Routing Style", routing),
            submenu("Wire Color", colors),
            studio("Reset Selected Wire Waypoints", when: { [unowned self] in
                !viewModel.selection.wireIDs.isEmpty
            }) { [unowned self] in viewModel.resetSelectedWaypoints() },
            studio("Tidy Wires") { [unowned self] in
                viewModel.canvasController.canvasView?.tidyWires()
            },
            studio("Clean Up Wires") { [unowned self] in
                viewModel.canvasController.canvasView?.cleanUpWires()
            },
            studio("Bundle / Unbundle Bus", "b", when: { [unowned self] in
                viewModel.canBundleSelection || viewModel.selectionHasBus
            }) { [unowned self] in viewModel.toggleBundleSelection() },
        ])
    }

    private func simulationMenu() -> NSMenuItem {
        let speeds = [0.25, 0.5, 1.0, 2.0].map { speed in
            studio("\(speed.formatted())×", checked: { [unowned self] in viewModel.simulationSpeed == speed }) { [unowned self] in
                viewModel.simulationSpeed = speed
            }
        }
        let pause = studio("Pause", "p", [.command, .option], when: { [unowned self] in viewModel.isSimulating }) {
            [unowned self] in viewModel.togglePause()
        }
        pause.dynamicTitle = { [unowned self] in viewModel.isPaused ? "Resume" : "Pause" }

        return submenu("Simulation", [
            studio("Toggle Edit / Simulate Mode", "p", checked: { [unowned self] in viewModel.isSimulating }) {
                [unowned self] in viewModel.toggleSimulation()
            },
            pause,
            studio("Single Step", "p", [.command, .option, .shift]) { [unowned self] in viewModel.stepOnce() },
            studio("Reset Simulation", "k", [.command, .shift]) { [unowned self] in viewModel.resetSimulation() },
            submenu("Simulation Speed", speeds),
            .separator(),
            studio("Benchtop Multimeter", "m", [.command, .shift], checked: { [unowned self] in viewModel.showMultimeter }) {
                [unowned self] in viewModel.setMultimeterVisible(!viewModel.showMultimeter)
            },
            command("Circuit Analyzer…", "a", [.command, .option], available: { [unowned self] in isUnblocked }) {
                [unowned self] in viewModel.showCircuitAnalyzer()
            },
            studio("Testbench…") { [unowned self] in TestbenchSheetController.present(viewModel: viewModel) },
            studio("Check Lab Work…") { [unowned self] in LabCheckSheetController.present(viewModel: viewModel) },
            studio("Run Electrical Rules Check (ERC)") { [unowned self] in viewModel.runRulesCheck() },
            studio("Clear Oscilloscope") { [unowned self] in viewModel.clearOscilloscope() },
        ])
    }

    private func viewMenu() -> NSMenuItem {
        let themes = CanvasThemePreset.allCases.map { preset in
            studio(preset.displayName, checked: { [unowned self] in settings.themePreset == preset }) { [unowned self] in
                viewModel.setSetting(\.themePreset, preset)
            }
        }
        let renderStyles = ComponentRenderStyle.allCases.map { style in
            studio(style.displayName, checked: { [unowned self] in settings.renderStyle == style }) { [unowned self] in
                viewModel.setSetting(\.renderStyle, style)
            }
        }
        let grids = CanvasGridStyle.allCases.map { style in
            studio(style.displayName, checked: { [unowned self] in settings.gridStyle == style }) { [unowned self] in
                viewModel.setSetting(\.gridStyle, style)
            }
        }

        let crosshairs = CanvasCrosshairMode.allCases.map { mode in
            studio(mode.rawValue.capitalized, checked: { [unowned self] in viewModel.crosshairMode == mode }) { [unowned self] in
                viewModel.crosshairMode = mode
            }
        }

        let views = CanvasViewMode.allCases.enumerated().map { index, mode in
            studio("\(mode.displayName) View", "\(index + 1)", [.command, .control],
                   checked: { [unowned self] in viewModel.viewMode == mode }) { [unowned self] in
                viewModel.setViewMode(mode)
            }
        }

        return submenu("View", views + [
            studio("Side-by-Side Split View", "s", [.command, .option], checked: { [unowned self] in viewModel.isSplitView }) {
                [unowned self] in viewModel.toggleSplitView()
            },
            studio("3D PCB Preview…") { [unowned self] in PCB3DPreviewWindowController.present(viewModel: viewModel) },
            .separator(),
            studio("Toggle Library", "1") { [unowned self] in viewModel.showLeftSidebar.toggle() },
            studio("Toggle Inspector", "2") { [unowned self] in viewModel.showRightSidebar.toggle() },
            studio("Toggle Oscilloscope", "3") { [unowned self] in viewModel.showOscilloscopeDrawer.toggle() },
            setting("Toggle Mini-Map", \.showMiniMap, "4"),
            .separator(),
            submenu("Color Theme", themes),
            submenu("Render Style", renderStyles),
            submenu("Grid Style", grids),
            .separator(),
            setting("Snap to Grid", \.snapToGrid),
            submenu("Alignment Crosshairs", crosshairs),
            setting("Pin Labels", \.showPinLabels),
            setting("Reference Designators", \.showReferenceDesignators),
            setting("Component Values", \.showComponentValues),
            setting("Current Flow Animation", \.showCurrentFlow),
            setting("Voltage Heat-Map", \.showVoltageColors),
            .separator(),
            studio("Zoom In", "+") { [unowned self] in viewModel.canvasController.zoomIn() },
            studio("Zoom Out", "-") { [unowned self] in viewModel.canvasController.zoomOut() },
            studio("Actual Size", "0") { [unowned self] in viewModel.canvasController.resetZoom() },
            studio("Zoom to Fit", "9") { [unowned self] in viewModel.zoomToFit() },
            .separator(),
            chain("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
    }
}
