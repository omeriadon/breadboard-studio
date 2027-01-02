import AppKit
import CircuitCanvas
import CircuitCore

private extension NSToolbarItem.Identifier {
    static let library = Self("library")
    static let documentMenu = Self("documentMenu")
    static let addBoard = Self("addBoard")
    static let viewMode = Self("viewMode")
    static let splitView = Self("splitView")
    static let simulate = Self("simulate")
    static let multimeter = Self("multimeter")
    static let scope = Self("scope")
    static let analyzer = Self("analyzer")
    static let zoom = Self("zoom")
    static let inspector = Self("inspector")
    static let liveSync = Self("liveSync")
    static let undoRedo = Self("undoRedo")
    static let quickAdd = Self("quickAdd")
    static let arrange = Self("arrange")
    static let rulesCheck = Self("rulesCheck")
    static let preview3D = Self("preview3D")
    // Offered in Customize Toolbar, not shown by default.
    static let newTab = Self("newTab")
    static let save = Self("save")
    static let export = Self("export")
    static let updateBoard = Self("updateBoard")
    static let checkBoard = Self("checkBoard")
}

/// The window's native unified toolbar.
@MainActor
final class StudioToolbarController: NSObject, NSToolbarDelegate, NSMenuDelegate {
    let toolbar = NSToolbar(identifier: "StudioToolbar.2")

    private let viewModel: StudioViewModel
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    private let boardMenu = NSMenu()
    private let zoomMenu = NSMenu()
    private let exportMenu = NSMenu()
    private weak var zoomControl: NSButton?

    var onNewTab: (() -> Void)?
    var onShowDocumentPopover: (() -> Void)?
    var onShowLiveSync: ((NSToolbarItem?) -> Void)?
    private var liveSyncStatus = LiveSyncStatus()
    private weak var documentTitleLabel: NSTextField?
    /// The arrow beside the title, which the rename and move popover comes out of. Nil while
    /// the toolbar doesn't show it.
    private(set) weak var documentChevron: NSButton?

    /// The button showing it has a fixed width, so the number of digits doesn't move the toolbar.
    static func zoomText(_ percentage: Int) -> String {
        "\(percentage)%"
    }

    /// Whether the window is the app's main one, which its toolbar is drawn to show.
    var isWindowMain = false {
        didSet { if isWindowMain != oldValue { update() } }
    }

    private static let zoomFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    private static func setZoomTitle(_ percentage: Int, on button: NSButton) {
        button.attributedTitle = NSAttributedString(
            string: zoomText(percentage),
            attributes: [.font: zoomFont, .foregroundColor: NSColor.labelColor]
        )
        button.setAccessibilityValue(zoomText(percentage))
    }

    private static let arrangeSymbols: [(title: String, symbol: String, keys: String)] = [
        ("Rotate", "rotate.right", "R"),
        ("Flip", "arrow.left.and.right.righttriangle.left.righttriangle.right", "X"),
        ("Delete", "trash", "⌘⌫"),
    ]

    private var settings: StudioSettings { viewModel.settings }

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init()

        zoomMenu.delegate = self
        menuNeedsUpdate(zoomMenu)
        buildBoardMenu()
        buildExportMenu()

        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        // Saved between launches, and shared by every window's toolbar.
        toolbar.autosavesConfiguration = true
        toolbar.centeredItemIdentifiers = [.simulate]
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // Anything that can turn prominent sits between spaces, so AppKit never merges it into a
        // neighbour's glass capsule. The document item follows the navigational ones; the flexible
        // space after it keeps it there instead of beside the add button.
        [.library, .documentMenu, .space, .undoRedo, .flexibleSpace,
         .quickAdd, .addBoard, .space, .arrange, .space, .viewMode, .splitView, .preview3D,
         .flexibleSpace, .simulate, .flexibleSpace,
         .liveSync, .space, .scope, .space, .analyzer, .space, .rulesCheck, .space,
         .zoom, .space, .inspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The customise sheet shows one tile per entry, so each spacer is listed once.
        var seen: Set<NSToolbarItem.Identifier> = []
        let everything = toolbarDefaultItemIdentifiers(toolbar)
            + [.multimeter, .newTab, .save, .export, .updateBoard, .checkBoard]
        return everything.filter { seen.insert($0).inserted }
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item: NSToolbarItem
        switch identifier {
        case .library:
            item = button(identifier, "Library", "sidebar.left", "Toggle Component Library (⌘1)", #selector(toggleLibrary))
            item.isNavigational = true
        case .documentMenu:
            item = documentItem(identifier, inToolbar: flag)
        case .liveSync:
            item = button(identifier, "Live Share", Self.liveShareSymbol, "Live Share", #selector(showLiveSync))
        case .addBoard:
            item = menuItem(identifier, "Add Breadboard", "plus.rectangle", boardMenu)
        case .viewMode:
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier,
                images: Self.viewSymbols.map { StudioTheme.symbol($0.symbol, size: 14, description: $0.mode.displayName) },
                selectionMode: .selectOne,
                labels: Self.viewSymbols.map(\.mode.displayName),
                target: self,
                action: #selector(pickViewMode)
            )
            group.label = "View"
            // Collapsed, the customise sheet draws the group as an empty pop-up.
            group.controlRepresentation = .expanded
            group.selectedIndex = Self.viewSymbols.firstIndex { $0.mode == viewModel.viewMode } ?? 0
            for (subitem, entry) in zip(group.subitems, Self.viewSymbols) {
                subitem.toolTip = "\(entry.mode.displayName) View"
            }
            group.visibilityPriority = .high
            item = group
        case .splitView:
            item = button(identifier, "Split View", "rectangle.split.2x1", "Side-by-Side Split View (⌥⌘S)", #selector(toggleSplit))
        case .simulate:
            item = button(identifier, "Simulate", "bolt.fill", "Simulate Mode (⌘P)", #selector(toggleSimulation))
            item.title = "Simulate"
            item.possibleLabels = ["Simulate", "Edit"]
            item.visibilityPriority = .high
        case .multimeter:
            item = button(identifier, "Multimeter", StudioTheme.multimeterSymbol, "Benchtop Multimeter (⇧⌘M)", #selector(toggleMeter))
        case .scope:
            item = button(identifier, "Instruments", StudioTheme.oscilloscopeSymbol, "Oscilloscope & Logic Analyzer (⌘3)", #selector(toggleScope))
        case .analyzer:
            item = button(identifier, "Circuit Analyzer", "chart.xyaxis.line", "Circuit Analyzer (⌥⌘A)", #selector(showAnalyzer))
        case .zoom:
            item = zoomItem(identifier, inToolbar: flag)
        case .inspector:
            item = button(identifier, "Inspector", "sidebar.right", "Toggle Inspector (⌘2)", #selector(toggleInspector))
        case .newTab:
            item = button(identifier, "New Tab", "plus.square.on.square", "New Tab (⌘T)", #selector(newTab))
        case .save:
            item = button(identifier, "Save", "square.and.arrow.down", "Save (⌘S)", #selector(save))
        case .export:
            item = menuItem(identifier, "Export", "square.and.arrow.up", exportMenu)
        case .undoRedo:
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier,
                images: [
                    StudioTheme.symbol("arrow.uturn.backward", size: 14, description: "Undo"),
                    StudioTheme.symbol("arrow.uturn.forward", size: 14, description: "Redo"),
                ],
                selectionMode: .momentary,
                labels: ["Undo", "Redo"],
                target: self,
                action: #selector(undoOrRedo)
            )
            group.label = "Undo and Redo"
            group.controlRepresentation = .expanded
            group.subitems.first?.toolTip = "Undo (⌘Z)"
            group.subitems.last?.toolTip = "Redo (⇧⌘Z)"
            group.subitems.forEach { $0.autovalidates = false }
            item = group
        case .arrange:
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier,
                images: Self.arrangeSymbols.map { StudioTheme.symbol($0.symbol, size: 14, description: $0.title) },
                selectionMode: .momentary,
                labels: Self.arrangeSymbols.map(\.title),
                target: self,
                action: #selector(arrangeSelection)
            )
            group.label = "Arrange"
            group.controlRepresentation = .expanded
            for (subitem, entry) in zip(group.subitems, Self.arrangeSymbols) {
                subitem.toolTip = "\(entry.title) (\(entry.keys))"
                subitem.autovalidates = false
            }
            item = group
        case .quickAdd:
            item = button(identifier, "Add Component", "plus.circle", "Quick Add Component (A)", #selector(quickAdd))
        case .rulesCheck:
            item = button(identifier, "Rules Check", "checkmark.shield", "Run Electrical Rules Check", #selector(checkRules))
        case .preview3D:
            item = button(identifier, "3D Preview", "cube", "3D PCB Preview", #selector(showPreview3D))
        case .updateBoard:
            item = button(identifier, "Update Board", "arrow.triangle.2.circlepath", "Update Board from Circuit", #selector(updateBoard))
        case .checkBoard:
            item = button(identifier, "Check Board", "checklist", "Check Board Against Design Rules", #selector(checkBoard))
        default:
            return nil
        }
        item.paletteLabel = item.label
        if flag {
            items[identifier] = item
            update()
        }
        return item
    }

    private func menuItem(
        _ identifier: NSToolbarItem.Identifier, _ label: String, _ symbol: String, _ menu: NSMenu
    ) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.image = StudioTheme.symbol(symbol, size: 14, description: label)
        item.menu = menu
        item.toolTip = label
        return item
    }

    /// Zoom to Fit and the percentage, which opens the zoom menu, as one control.
    private func zoomItem(_ identifier: NSToolbarItem.Identifier, inToolbar: Bool) -> NSToolbarItem {
        let fit = NSButton(
            image: StudioTheme.symbol("arrow.up.left.and.arrow.down.right", size: 13, description: "Zoom to Fit"),
            target: self,
            action: #selector(zoomToFit)
        )
        fit.bezelStyle = .toolbar
        fit.toolTip = "Zoom to Fit (⌘9)"
        fit.setAccessibilityLabel("Zoom to Fit")

        // A segmented control draws its labels in the system font whatever it is told, so the
        // readout is a button of its own.
        let percentage = NSButton(title: "", target: self, action: #selector(showZoomMenu))
        percentage.bezelStyle = .toolbar
        percentage.toolTip = "Zoom"
        percentage.setAccessibilityLabel("Zoom")
        Self.setZoomTitle(viewModel.canvasController.zoomPercentage, on: percentage)
        percentage.translatesAutoresizingMaskIntoConstraints = false
        // Room for four digits.
        let width = ceil(("0000%" as NSString).size(withAttributes: [.font: Self.zoomFont]).width) + 16
        percentage.widthAnchor.constraint(equalToConstant: width).isActive = true

        let control = UI.stack([fit, percentage], spacing: 0)
        control.setHuggingPriority(.required, for: .horizontal)

        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Zoom"
        item.view = control
        let overflow = NSMenuItem(title: "Zoom", action: nil, keyEquivalent: "")
        overflow.submenu = zoomMenu.copy() as? NSMenu
        item.menuFormRepresentation = overflow
        if inToolbar { zoomControl = percentage }
        return item
    }

    /// Document title paired directly with a small arrow for rename and move.
    private func documentItem(_ identifier: NSToolbarItem.Identifier, inToolbar: Bool) -> NSToolbarItem {
        let title = "Rename or Move Document"
        let label = UI.label(viewModel.documentDisplayName, size: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        let click = NSClickGestureRecognizer(target: self, action: #selector(showDocumentPopover))
        label.addGestureRecognizer(click)

        let button = NSButton(
            image: StudioTheme.symbol("chevron.down", size: 8, weight: .bold, description: title),
            target: self,
            action: #selector(showDocumentPopover)
        )
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.contentTintColor = .studioSecondary
        // The toolbar draws borderless button glyphs at full strength whatever their tint.
        button.alphaValue = 0.5
        button.setAccessibilityLabel(title)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 16).isActive = true
        button.heightAnchor.constraint(equalToConstant: 16).isActive = true
        if inToolbar {
            documentTitleLabel = label
            documentChevron = button
        }

        let container = UI.stack([label, button], spacing: 2, insets: NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0))
        container.setHuggingPriority(.required, for: .horizontal)

        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Document"
        item.toolTip = title
        item.view = container
        item.isBordered = false
        item.isNavigational = true
        let overflow = NSMenuItem(title: title, action: #selector(showDocumentPopover), keyEquivalent: "")
        overflow.target = self
        item.menuFormRepresentation = overflow
        return item
    }

    private static let liveShareSymbol = "dot.radiowaves.left.and.right"

    var liveShareItem: NSToolbarItem? { items[.liveSync] }

    /// The whole button is tinted while a device is connected or asking to be.
    func updateLiveSync(_ status: LiveSyncStatus) {
        liveSyncStatus = status
        guard let item = items[.liveSync] else { return }
        let symbol = status.errorMessage != nil && status.devices.isEmpty
            ? "exclamationmark.triangle" : Self.liveShareSymbol
        item.image = StudioTheme.symbol(symbol, size: 14, description: "Live Share")
        item.toolTip = status.errorMessage ?? "Live Share"
        highlight(.liveSync, status.isActive, symbol: symbol)
    }

    private func button(
        _ identifier: NSToolbarItem.Identifier,
        _ label: String,
        _ symbol: String,
        _ tip: String,
        _ action: Selector
    ) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.image = StudioTheme.symbol(symbol, size: 14, description: label)
        item.toolTip = tip
        item.isBordered = true
        item.target = self
        item.action = action
        item.autovalidates = false
        return item
    }

    // MARK: - State

    func update() {
        let displayTitle = viewModel.document.title.isEmpty ? "Breadboard Studio" : viewModel.document.title
        if let label = documentTitleLabel, label.toolTip != LabelMarkup.plainText(displayTitle) {
            UI.setMarkup(displayTitle, on: label)
            label.toolTip = LabelMarkup.plainText(displayTitle)
        }
        let simulating = viewModel.isSimulating
        // Never tinted: it switches mode, and Play runs the simulation.
        if let simulate = items[.simulate] {
            let title = simulating ? "Edit" : "Simulate"
            simulate.title = title
            simulate.label = title
            simulate.image = StudioTheme.symbol(simulating ? "pencil" : "bolt.fill", size: 14, description: title)
            simulate.toolTip = simulating ? "Back to Edit (⌘P)" : "Simulate Mode (⌘P)"
        }
        if let group = items[.viewMode] as? NSToolbarItemGroup {
            group.selectedIndex = Self.viewSymbols.firstIndex { $0.mode == viewModel.viewMode } ?? 0
        }
        if let group = items[.undoRedo] as? NSToolbarItemGroup, group.subitems.count == 2 {
            group.subitems[0].isEnabled = viewModel.canUndo
            group.subitems[1].isEnabled = viewModel.canRedo
        }
        highlight(.splitView, viewModel.isSplitView, symbol: "rectangle.split.2x1")
        highlightSidebar(.library, viewModel.showLeftSidebar, name: "Component Library", symbol: "sidebar.left", keys: "⌘1")
        highlightSidebar(.inspector, viewModel.showRightSidebar, name: "Inspector", symbol: "sidebar.right", keys: "⌘2")

        updateLiveSync(liveSyncStatus)
        highlight(.multimeter, viewModel.showMultimeter, symbol: StudioTheme.multimeterSymbol)
        highlight(.scope, viewModel.showOscilloscopeDrawer, symbol: StudioTheme.oscilloscopeSymbol)
        if let zoomControl {
            Self.setZoomTitle(viewModel.canvasController.zoomPercentage, on: zoomControl)
        }
        if let group = items[.arrange] as? NSToolbarItemGroup {
            let canArrange = !viewModel.selection.componentIDs.isEmpty
            for (subitem, entry) in zip(group.subitems, Self.arrangeSymbols) {
                subitem.isEnabled = entry.title == "Delete" ? viewModel.hasSelection : canArrange
            }
        }
    }

    /// Prominent while its sidebar is open, and says so to VoiceOver.
    private func highlightSidebar(
        _ identifier: NSToolbarItem.Identifier,
        _ isOpen: Bool,
        name: String,
        symbol: String,
        keys: String
    ) {
        guard let item = items[identifier] else { return }
        item.image = StudioTheme.symbol(symbol, size: 14, description: "\(name), \(isOpen ? "shown" : "hidden")")
        item.toolTip = "\(isOpen ? "Hide" : "Show") \(name) (\(keys))"
        highlight(identifier, isOpen, symbol: symbol)
    }

    private func highlight(_ identifier: NSToolbarItem.Identifier, _ on: Bool, symbol: String) {
        guard let item = items[identifier] else { return }
        let description = item.image?.accessibilityDescription ?? item.label
        let image = StudioTheme.symbol(symbol, size: 14, description: description)
        if #available(macOS 26.0, *) {
            item.style = on ? .prominent : .plain
            item.backgroundTintColor = on ? settings.accentColor : nil
            // Behind another window a prominent item loses its tint but keeps its white glyph,
            // which vanishes on the pale disc left in light mode. Dark mode needs it white.
            let isPaleDisc = on && !isWindowMain && !NSApp.effectiveAppearance.isDarkAqua
            item.image = isPaleDisc ? image.tinted(settings.accentColor) : image
        } else {
            // No prominent toolbar items before macOS 26, so the glyph itself takes the accent.
            item.image = on ? image.tinted(settings.accentColor) : image
        }
    }

    // MARK: - Menus

    private func buildBoardMenu() {
        for kind in BreadboardKind.allCases where kind != .custom {
            let item = NSMenuItem(title: kind.displayName, action: #selector(addBoard), keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            boardMenu.addItem(item)
        }
        boardMenu.addItem(.separator())
        let custom = NSMenuItem(title: "Custom Size Breadboard…", action: #selector(addCustomBoard), keyEquivalent: "")
        custom.target = self
        boardMenu.addItem(custom)
    }

    private func buildExportMenu() {
        let entries: [(String, Selector)] = [
            ("PNG…", #selector(exportPNG)), ("PDF…", #selector(exportPDF)), ("SVG…", #selector(exportSVG)),
            ("SPICE Netlist (.cir)…", #selector(exportSPICE)),
            ("Bill of Materials (Markdown)…", #selector(exportMarkdownBOM)),
            ("Bill of Materials (CSV)…", #selector(exportCSVBOM)),
            ("PCB Gerber & Drill Files…", #selector(exportManufacturing)),
        ]
        for (title, action) in entries {
            exportMenu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add("Zoom In", #selector(zoomIn))
        add("Zoom Out", #selector(zoomOut))
        add("Actual Size", #selector(actualSize))
        add("Zoom to Fit", #selector(zoomToFit))
    }

    // MARK: - Actions

    @objc private func showDocumentPopover() { onShowDocumentPopover?() }
    @objc private func showLiveSync() { onShowLiveSync?(items[.liveSync]) }
    @objc private func toggleLibrary() { viewModel.showLeftSidebar.toggle() }
    @objc private func toggleInspector() { viewModel.showRightSidebar.toggle() }
    @objc private func toggleSimulation() { viewModel.setSimulating(!viewModel.isSimulating) }
    private static let viewSymbols: [(mode: CanvasViewMode, symbol: String)] = [
        (.breadboard, StudioTheme.breadboardSymbol),
        (.schematic, "point.3.connected.trianglepath.dotted"),
        (.pcb, "cpu"),
    ]

    @objc private func pickViewMode(_ group: NSToolbarItemGroup) {
        viewModel.setViewMode(Self.viewSymbols[group.selectedIndex].mode)
        update()
    }
    @objc private func toggleSplit() { viewModel.toggleSplitView() }
    @objc private func addBoard(_ item: NSMenuItem) {
        if let kind = (item.representedObject as? String).flatMap(BreadboardKind.init(rawValue:)) {
            viewModel.addBreadboard(kind: kind)
        }
    }
    @objc private func addCustomBoard() { viewModel.showCustomBreadboardSheet = true }
    @objc private func showAnalyzer() { viewModel.showCircuitAnalyzer() }
    @objc private func toggleMeter() { viewModel.setMultimeterVisible(!viewModel.showMultimeter) }
    @objc private func toggleScope() { viewModel.showOscilloscopeDrawer.toggle() }
    @objc private func showZoomMenu(_ button: NSButton) {
        zoomMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 6), in: button)
    }
    @objc private func arrangeSelection(_ group: NSToolbarItemGroup) {
        switch group.selectedIndex {
        case 0: viewModel.rotateSelected(clockwise: true)
        case 1: viewModel.flipSelected(horizontal: true)
        default: viewModel.deleteSelected()
        }
    }
    @objc private func newTab() { onNewTab?() }
    @objc private func save() { viewModel.saveDocument() }
    @objc private func quickAdd() { viewModel.openAddComponentPalette() }
    @objc private func checkRules() { viewModel.runRulesCheck() }
    @objc private func showPreview3D() { PCB3DPreviewWindowController.present(viewModel: viewModel) }
    @objc private func updateBoard() { viewModel.updateBoardFromCircuit() }
    @objc private func checkBoard() { viewModel.checkBoard() }
    @objc private func exportManufacturing() { viewModel.exportForManufacturing() }
    @objc private func undoOrRedo(_ group: NSToolbarItemGroup) {
        if group.selectedIndex == 0 { viewModel.undo() } else { viewModel.redo() }
    }
    @objc private func exportPNG() { viewModel.exportPNG() }
    @objc private func exportPDF() { viewModel.exportPDF() }
    @objc private func exportSVG() { viewModel.exportSVG() }
    @objc private func exportSPICE() { viewModel.exportSPICE() }
    @objc private func exportMarkdownBOM() { viewModel.exportBOM(.markdown) }
    @objc private func exportCSVBOM() { viewModel.exportBOM(.csv) }
    @objc private func zoomIn() { viewModel.canvasController.zoomIn() }
    @objc private func zoomOut() { viewModel.canvasController.zoomOut() }
    @objc private func actualSize() { viewModel.canvasController.resetZoom() }
    @objc private func zoomToFit() { viewModel.zoomToFit() }
}

/// The vertical tool pane floating along the canvas's left edge.
@MainActor
final class ToolRailView: NSView {
    /// Five 36pt buttons, 4pt apart, 8pt in from the edges, plus room for the separator above Add Label.
    static let size = NSSize(width: 52, height: 217)
    /// Concentric with the pane's corners.
    private static let buttonRadius = StudioMetrics.paneRadius - 8

    /// Add Label is a one-off action rather than a canvas mode, so the owner performs it.
    var onAddLabel: (() -> Void)?

    private let viewModel: StudioViewModel
    private var buttons: [(tool: CanvasTool, button: NSButton)] = []

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: NSRect(origin: .zero, size: Self.size))

        let content = NSView(frame: bounds)
        let tools: [(CanvasTool, String)] = [(.select, "cursorarrow"), (.wire, "line.diagonal"), (.pan, "hand.raised"), (.probe, "waveform.path.ecg")]
        for (index, (tool, symbol)) in tools.enumerated() {
            let button = NSButton(
                image: StudioTheme.symbol(symbol, size: 15, description: tool.displayName),
                target: self,
                action: #selector(pickTool)
            )
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.refusesFirstResponder = true // The canvas keeps the V / W / H keys.
            button.wantsLayer = true
            button.layer?.cornerRadius = Self.buttonRadius
            button.tag = index
            // Unflipped coordinates: the first tool sits on top.
            button.frame = NSRect(x: 8, y: Self.size.height - 44 - CGFloat(index) * 40, width: 36, height: 36)
            content.addSubview(button)
            buttons.append((tool, button))
        }

        let separator = NSBox(frame: NSRect(x: 14, y: 48, width: 24, height: 1))
        separator.boxType = .separator
        content.addSubview(separator)

        let labelButton = NSButton(
            image: StudioTheme.symbol("textformat", size: 15, description: "Add Label"),
            target: self,
            action: #selector(addLabel)
        )
        labelButton.isBordered = false
        labelButton.imagePosition = .imageOnly
        labelButton.refusesFirstResponder = true
        labelButton.contentTintColor = .labelColor
        labelButton.toolTip = "Add Label (T)"
        labelButton.frame = NSRect(x: 8, y: 8, width: 36, height: 36)
        content.addSubview(labelButton)

        let glass = StudioTheme.glass(content)
        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Canvas tools")
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update() {
        let settings = viewModel.settings
        for (tool, button) in buttons {
            let active = tool == viewModel.tool
            button.layer?.backgroundColor = active ? settings.accentColor.cgColor : nil
            button.contentTintColor = active ? .white : .labelColor
            button.setAccessibilityValue(active ? "Selected" : "")
            switch tool {
            case .select: button.toolTip = "Select (V)"
            case .wire: button.toolTip = "Wire Only (W)"
            case .pan: button.toolTip = "Pan (H)"
            case .probe: button.toolTip = "Probe (P): opens the multimeter. Click for V or I, drag for V(A)−V(B), ⌥-click a part for power"
            }
        }
    }

    @objc private func addLabel() {
        onAddLabel?()
    }

    @objc private func pickTool(_ sender: NSButton) {
        viewModel.tool = buttons[sender.tag].tool
        update()
    }
}

private extension NSImage {
    /// A non-template copy of a template image, filled with `color`.
    func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: size, flipped: false) { [self] rect in
            draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}
