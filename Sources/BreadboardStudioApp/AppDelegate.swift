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
    private lazy var windows = StudioWindows { [weak self] in self?.showSettings() }
    /// Held for the next window while none is open, so the MCP bridge can edit before one shows.
    private var spare: StudioViewModel?
    private var spareViewModel: StudioViewModel {
        let viewModel = spare ?? StudioViewModel()
        spare = viewModel
        return viewModel
    }
    /// The front window's document.
    private var viewModel: StudioViewModel { windows.front?.activeViewModel ?? spareViewModel }
    private var settingsController: SettingsWindowController?
    private var welcomeController: WelcomeWindowController?
    private var tourController: GuidedTourController?
    private weak var tourViewModel: StudioViewModel?
    private var shortcutsController: KeyboardShortcutsWindowController?
    private var aboutController: AboutWindowController?
    private let recentMenu = NSMenu(title: "Open Recent")
    /// Files handed over before the app finished launching.
    private var pendingURLs: [URL] = []
    private var hasFinishedLaunching = false
    private var hasOpenedFile = false
    private var bridge: MCPBridgeServer?

    /// Read directly, so launch and menu state need no document.
    private var settings: StudioSettings { StudioSettings.shared }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = settings.appearance
        NSApp.mainMenu = makeMainMenu()
        hasFinishedLaunching = true
        pendingURLs.forEach(open)
        pendingURLs = []
        // A file opened from Finder can also arrive just after this, so the Welcome window waits
        // a turn of the run loop before it decides there is nothing to show.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !hasOpenedFile { start() }
            RecoveryPrompt.offer { [weak self] record in self?.restore(record) ?? false }
        }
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
        let controller = showStudio()
        if !controller.activeViewModel.isUntouched { controller.newTab() }
        viewModel.replaceDocument(document, url: nil, isSaved: false)
        viewModel.scheduleZoomToFit()
        return viewModel.autosaver.run() == .recovered
    }

    /// Lets the MCP server drive this instance over localhost.
    private func startBridge() {
        var router = MCPBridgeRouter { [unowned self] in viewModel }
        router.documentViewModel = { [weak self] id in
            self?.windows.controllers.first { $0.activeViewModel.bridgeID == id }?.activeViewModel
        }
        router.didChange = { [weak self] in self?.showStudioBehindOtherWindows() }
        let bridge = MCPBridgeServer(router: router)
        bridge.start()
        self.bridge = bridge
    }

    /// Puts the circuit on screen for an MCP edit without taking focus.
    private func showStudioBehindOtherWindows() {
        let controller = frontController()
        if controller.window?.isVisible == false {
            controller.window?.orderBack(nil)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        hasOpenedFile = hasOpenedFile || !urls.isEmpty
        if !hasFinishedLaunching {
            pendingURLs += urls
        } else {
            urls.forEach(open)
        }
    }

    private func open(_ url: URL) {
        showStudio()
        windows.open(url)
    }

    /// The front studio window, made when there is none.
    private func frontController() -> StudioWindowController {
        if let front = windows.front { return front }
        let controller = windows.makeController(for: spareViewModel)
        spare = nil
        return controller
    }

    /// Shows the front window, creating it on first use, and dismisses the Welcome window.
    @discardableResult
    private func showStudio() -> StudioWindowController {
        let controller = frontController()
        controller.showWindow(nil)
        welcomeController?.close()
        return controller
    }

    /// An untouched front window, or else a new one, to start a circuit in.
    private func blankWindow() -> StudioWindowController {
        if let front = windows.front, !front.activeViewModel.isUntouched {
            windows.newWindow()
        }
        return showStudio()
    }

    private func newWindow(_ prepare: (StudioViewModel) -> Void) {
        welcomeController?.close()
        let controller = windows.front == nil ? showStudio() : windows.newWindow()
        prepare(controller.activeViewModel)
    }

    private func newTab() {
        welcomeController?.close()
        if windows.front == nil {
            showStudio()
        } else {
            showStudio().newTab()
        }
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
        guard let window = showStudio().window else { return }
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
            blankWindow().activeViewModel.newFreeFormDocument()
        case .newBreadboard:
            blankWindow().activeViewModel.newBreadboardDocument()
        case .newCustomBreadboard:
            let viewModel = blankWindow().activeViewModel
            viewModel.newFreeFormDocument()
            viewModel.showCustomBreadboardSheet = true
        case .open:
            _ = frontController()
            if viewModel.openDocument() { showStudio() }
        case .openRecent(let url):
            _ = frontController()
            if windows.open(url) { showStudio() }
        case .templates:
            showStudio()
            viewModel.showTemplatesSheet = true
        case .tour:
            startTour()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        windows.confirm(windows.controllers, actionTitle: "quitting") ? .terminateNow : .terminateCancel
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
        guard NSApp.modalWindow == nil,
              let controller = windows.controller(for: NSApp.keyWindow)
                ?? windows.owner(ofSplitWindow: NSApp.keyWindow) else { return false }
        return controller.window?.attachedSheet == nil
    }

    private var isUnblocked: Bool {
        NSApp.modalWindow == nil && windows.front?.window?.attachedSheet == nil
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
        _ key: String = "",
        _ mask: NSEvent.ModifierFlags = .command
    ) -> CommandItem {
        studio(title, key, mask, checked: { [unowned self] in settings[keyPath: path] }) { [unowned self] in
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

    func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let services = NSMenu(title: "Services")
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        NSApp.servicesMenu = services

        let window = submenu("Window", [
            chain("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            chain("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            chain("Show Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), "\u{19}", [.control, .shift]),
            chain("Show Next Tab", #selector(NSWindow.selectNextTab(_:)), "\t", .control),
            chain("Move Tab to New Window", #selector(NSWindow.moveTabToNewWindow(_:))),
            chain("Merge All Windows", #selector(NSWindow.mergeAllWindows(_:))),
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
            arrangeMenu(),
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
            command("New Circuit", "n", available: unblocked) { [unowned self] in
                newWindow { $0.newFreeFormDocument() }
            },
            command("New Tab", "t", available: unblocked) { [unowned self] in newTab() },
            command("New Breadboard Circuit", "n", [.command, .shift], available: unblocked) { [unowned self] in
                newWindow { $0.newBreadboardDocument() }
            },
            command("New from Template…", "n", [.command, .option], available: unblocked) { [unowned self] in
                perform(.templates)
            },
            command("Open…", "o", available: unblocked) { [unowned self] in perform(.open) },
            recent,
            .separator(),
            closeItem(),
            command("Close Window", "w", [.command, .shift], available: { NSApp.keyWindow != nil }) { [unowned self] in
                if let controller = windows.controller(for: NSApp.keyWindow) {
                    windows.closeAllTabs(with: controller)
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            },
            studio("Save", "s") { [unowned self] in viewModel.saveDocument() },
            studio("Save As…", "s", [.command, .shift]) { [unowned self] in viewModel.saveDocumentAs() },
            studio("Rename…") { [unowned self] in windows.front?.showDocumentPopover() },
            studio("Move To…") { [unowned self] in viewModel.chooseFolderAndMoveDocument() },
            studio("Live Share…") { [unowned self] in windows.front?.showLiveShare() },
            studio("Revert to Saved", when: { [unowned self] in viewModel.canRevert }) { [unowned self] in
                viewModel.revertToSaved()
            },
            studio("Revert to Version Opened", when: { [unowned self] in viewModel.canRevertToOpened }) { [unowned self] in
                viewModel.revertToOpened()
            },
            studio("Show in Finder", when: { [unowned self] in viewModel.currentFileURL != nil }) { [unowned self] in
                if let url = viewModel.syncFileLocation() {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            },
            .separator(),
            command("Import SPICE Netlist or Model…", available: unblocked) { [unowned self] in
                showStudio()
                viewModel.importSPICENetlist()
            },
            submenu("Export", [
                studio("PNG…", "e", [.command, .shift]) { [unowned self] in viewModel.exportPNG() },
                studio("PDF…") { [unowned self] in viewModel.exportPDF() },
                studio("SVG…") { [unowned self] in viewModel.exportSVG() },
                .separator(),
                studio("SPICE Netlist (.cir)…") { [unowned self] in viewModel.exportSPICE() },
                studio("Bill of Materials (Markdown)…") { [unowned self] in viewModel.exportBOM(.markdown) },
                studio("Bill of Materials (CSV)…") { [unowned self] in viewModel.exportBOM(.csv) },
                .separator(),
                studio("PCB Gerber & Drill Files…") { [unowned self] in viewModel.exportForManufacturing() },
            ]),
        ])
    }

    /// ⌘W closes the key window, which for a tabbed studio window is just its front tab.
    private func closeItem() -> NSMenuItem {
        let item = command("Close", "w", available: { NSApp.keyWindow != nil && NSApp.modalWindow == nil }) {
            NSApp.keyWindow?.performClose(nil)
        }
        item.dynamicTitle = { (NSApp.keyWindow?.tabbedWindows?.count ?? 0) > 1 ? "Close Tab" : "Close" }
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
            studio("Find Component", "f") { [unowned self] in windows.front?.focusComponentSearch() },
            .separator(),
            chain("Select All", #selector(NSText.selectAll(_:)), "a"),
            studio("Select All Components") { [unowned self] in viewModel.selectAllComponents() },
            studio("Select All Wires") { [unowned self] in viewModel.selectAllWires() },
            submenu("Selection Mode", BoxSelectionRule.allCases.map { rule in
                studio(rule.title, checked: { [unowned self] in settings.boxSelection == rule }) { [unowned self] in
                    viewModel.setSetting(\.boxSelection, rule)
                }
            }),
            studio("Deselect All", "a", [.command, .shift], when: selected) { [unowned self] in
                viewModel.selection.clear()
            },
        ])
    }

    /// Bare-letter shortcuts must never steal typing.
    private var isNotTyping: Bool { focusedTextView == nil }

    private var hasRotatableSelection: Bool { isNotTyping && !viewModel.selection.componentIDs.isEmpty }

    private func circuitMenu() -> NSMenuItem {
        let boards = BreadboardKind.allCases.filter { $0 != .custom }.map { kind in
            studio(kind.displayName) { [unowned self] in viewModel.addBreadboard(kind: kind) }
        } + [.separator(), studio("Custom Size Breadboard…") { [unowned self] in viewModel.showCustomBreadboardSheet = true }]

        let parts: [(String, String)] = [
            ("Resistor", "resistor"), ("Red LED", "led_red"), ("Capacitor", "capacitor_electrolytic"),
            ("9V Battery", "battery_9v"), ("Ground", "ground"), ("Toggle Switch", "switch_spst"),
            ("NPN 2N2222", "npn_bjt"), ("Raspberry Pi 4", "raspberry_pi_4"),
            ("Raspberry Pi Pico", "raspberry_pi_pico"), ("Arduino Uno", "arduino_uno_r3"), ("ESP32", "esp32_devkit"),
        ]
        let partItems = parts.map { title, typeID in
            studio(title) { [unowned self] in viewModel.addComponent(typeID: typeID) }
        }

        let tools: [(CanvasTool, String)] = [(.select, "v"), (.wire, "w"), (.pan, "h"), (.probe, "p")]
        let toolItems = tools.map { tool, key in
            studio(tool.displayName, key, [], when: { [unowned self] in isNotTyping },
                   checked: { [unowned self] in viewModel.tool == tool }) { [unowned self] in
                viewModel.tool = tool
            }
        }

        let layers: [(String, PCBCopperLayer)] = [("Front Copper", .frontCopper), ("Back Copper", .backCopper)]
        let layerItems = layers.map { title, layer in
            studio(title, when: { [unowned self] in viewModel.viewMode == .pcb },
                   checked: { [unowned self] in viewModel.pcbRouteLayer == layer }) { [unowned self] in
                viewModel.pcbRouteLayer = layer
            }
        }

        return submenu("Circuit", [
            studio("Quick Add Component…", "a", [], when: { [unowned self] in isNotTyping }) { [unowned self] in
                viewModel.openAddComponentPalette()
            },
            submenu("Add Breadboard", boards),
            submenu("Add Component", partItems),
            studio("Add Label", "t", [], when: { [unowned self] in isNotTyping }) { [unowned self] in
                viewModel.addLabel()
            },
            studio("Add Net Label", "l", [], when: { [unowned self] in isNotTyping }) { [unowned self] in
                viewModel.addNetLabel()
            },
            studio("Add Power Port…", "p", .shift, when: { [unowned self] in isNotTyping }) { [unowned self] in
                viewModel.requestPowerPort()
            },
            studio("Add Equation Block") { [unowned self] in viewModel.addEquationBlock() },
            .separator(),
            submenu("Tool", toolItems),
            studio("Quick Edit Value…", "e", [], when: { [unowned self] in
                isNotTyping && viewModel.primaryEditableProperty != nil
            }) { [unowned self] in
                viewModel.requestInlineValueEdit()
            },
            setting("Allow Free-Form Placement", \.allowFreeFormPlacement),
            .separator(),
            studio("Save Selected Part", when: { [unowned self] in viewModel.selection.componentIDs.count == 1 }) {
                [unowned self] in
                if let id = viewModel.selection.componentIDs.first { viewModel.savePart(componentID: id) }
            },
            studio("Package Selection as Custom IC…", when: { [unowned self] in
                !viewModel.selection.componentIDs.isEmpty
            }) { [unowned self] in viewModel.showCreateICSheet = true },
            studio("Part Designer…") { [unowned self] in PartDesignerSheetController.present(viewModel: viewModel) },
            .separator(),
            studio("Update Board from Circuit") { [unowned self] in viewModel.updateBoardFromCircuit() },
            studio("Auto-Route Board") { [unowned self] in viewModel.toggleAutoRoute() },
            studio("Arrange Board Parts") { [unowned self] in viewModel.arrangeBoardParts() },
            studio("Lay Out on Breadboard", when: { [unowned self] in !viewModel.document.components.isEmpty }) {
                [unowned self] in viewModel.layOutOnBreadboard()
            },
            studio("Arrange Schematic") { [unowned self] in viewModel.arrangeSchematic() },
            studio("Check Board") { [unowned self] in viewModel.checkBoard() },
            submenu("PCB Routing Layer", layerItems),
        ])
    }

    private func arrangeMenu() -> NSMenuItem {
        let rotatable: () -> Bool = { [unowned self] in hasRotatableSelection }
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

        return submenu("Arrange", [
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
            .separator(),
            submenu("Align", align),
            submenu("Distribute", distribute),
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
        let simulating: () -> Bool = { [unowned self] in viewModel.isSimulating }
        let speeds = [0.25, 0.5, 0.75, 1.0, 1.5, 2.0].map { speed in
            studio("\(speed.formatted())×", checked: { [unowned self] in viewModel.simulationSpeed == speed }) { [unowned self] in
                viewModel.simulationSpeed = speed
            }
        }
        let play = studio("Play", "p", [.command, .option], when: simulating) { [unowned self] in viewModel.togglePause() }
        play.dynamicTitle = { [unowned self] in viewModel.isSimulating && !viewModel.isPaused ? "Pause" : "Play" }

        let scopes: [(String, DrawerTab, String)] = [("Oscilloscope", .oscilloscope, "3"), ("Logic Analyzer", .logicAnalyzer, "")]
        let scopeItems = scopes.map { title, tab, key in
            studio(title, key, checked: { [unowned self] in
                viewModel.showOscilloscopeDrawer && viewModel.drawerTab == tab
            }) { [unowned self] in
                let shown = viewModel.showOscilloscopeDrawer && viewModel.drawerTab == tab
                viewModel.drawerTab = tab
                viewModel.showOscilloscopeDrawer = !shown
            }
        }
        let meterShown: () -> Bool = { [unowned self] in viewModel.showMultimeter }

        return submenu("Simulation", [
            studio("Simulate Mode", "p", checked: simulating) { [unowned self] in viewModel.toggleSimulation() },
            play,
            studio("Step Once", "p", [.command, .option, .shift]) { [unowned self] in viewModel.stepOnce() },
            studio("Reset Simulation", "k", [.command, .shift], when: simulating) { [unowned self] in
                viewModel.resetSimulation()
            },
            submenu("Simulation Speed", speeds),
            .separator(),
        ] + scopeItems + [
            studio("Clear Oscilloscope") { [unowned self] in viewModel.clearOscilloscope() },
            .separator(),
            studio("Place Red Probe (+)", when: meterShown) { [unowned self] in viewModel.toggleProbePlacement(.placingRed) },
            studio("Place Black Probe (−)", when: meterShown) { [unowned self] in viewModel.toggleProbePlacement(.placingBlack) },
            studio("Swap Probes", when: meterShown) { [unowned self] in viewModel.swapProbes() },
            studio("Clear Probes", when: meterShown) { [unowned self] in viewModel.clearProbes() },
            .separator(),
            command("Circuit Analyzer…", "a", [.command, .option], available: { [unowned self] in isUnblocked }) {
                [unowned self] in viewModel.showCircuitAnalyzer()
            },
            studio("Testbench…") { [unowned self] in TestbenchSheetController.present(viewModel: viewModel) },
            studio("Check Lab Work…") { [unowned self] in LabCheckSheetController.present(viewModel: viewModel) },
            studio("Run Electrical Rules Check") { [unowned self] in viewModel.runRulesCheck() },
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

        let libraryPages: [(String, StudioWindowController.LibraryPage)] = [
            ("Components", .components), ("Saved Parts", .saved), ("Outline & Connections", .outline),
        ]
        let libraryItems = libraryPages.map { title, page in
            studio(title, checked: { [unowned self] in
                viewModel.showLeftSidebar && windows.front?.libraryPage == page
            }) { [unowned self] in windows.front?.showLibraryPage(page) }
        }
        let inspectorPages: [(String, StudioWindowController.InspectorPage, String)] = [
            ("Properties", .properties, ""), ("Bill of Materials", .billOfMaterials, "b"), ("AI Assistant", .assistant, "i"),
        ]
        let inspectorItems = inspectorPages.map { title, page, key in
            studio(title, key, [.command, .option], checked: { [unowned self] in
                viewModel.showRightSidebar && windows.front?.inspectorPage == page
            }) { [unowned self] in windows.front?.showInspectorPage(page) }
        }

        return submenu("View", views + [
            studio("Side-by-Side Split View", "s", [.command, .option], checked: { [unowned self] in viewModel.isSplitView }) {
                [unowned self] in viewModel.toggleSplitView()
            },
            studio("3D PCB Preview…", "4", [.command, .control]) { [unowned self] in PCB3DPreviewWindowController.present(viewModel: viewModel) },
            .separator(),
            studio("Command Palette…", "p", [.command, .shift]) { [unowned self] in viewModel.toggleCommandPalette() },
            .separator(),
            studio("Library Sidebar", "1", checked: { [unowned self] in viewModel.showLeftSidebar }) { [unowned self] in
                viewModel.showLeftSidebar.toggle()
            },
            studio("Inspector Sidebar", "2", checked: { [unowned self] in viewModel.showRightSidebar }) { [unowned self] in
                viewModel.showRightSidebar.toggle()
            },
            studio("Multimeter", "m", [.command, .shift], checked: { [unowned self] in viewModel.showMultimeter }) {
                [unowned self] in viewModel.setMultimeterVisible(!viewModel.showMultimeter)
            },
            setting("Mini-Map", \.showMiniMap, "m", [.command, .control]),
            submenu("Library", libraryItems),
            submenu("Inspector", inspectorItems),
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
            chain("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]),
            chain("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:))),
            chain("Show Tab Bar", #selector(NSWindow.toggleTabBar(_:)), "t", [.command, .shift]),
            chain("Show All Tabs", #selector(NSWindow.toggleTabOverview(_:)), "\\", [.command, .shift]),
            .separator(),
            chain("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
    }
}
