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
    // Offered in Customize Toolbar, not shown by default.
    static let newTab = Self("newTab")
    static let save = Self("save")
    static let export = Self("export")
    static let undoRedo = Self("undoRedo")
    static let quickAdd = Self("quickAdd")
    static let rulesCheck = Self("rulesCheck")
    static let preview3D = Self("preview3D")
    static let pcbSync = Self("pcbSync")
}

/// The window's native unified toolbar.
@MainActor
final class StudioToolbarController: NSObject, NSToolbarDelegate, NSMenuDelegate {
    let toolbar = NSToolbar(identifier: "StudioToolbar")

    private let viewModel: StudioViewModel
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    private let boardMenu = NSMenu()
    private let zoomMenu = NSMenu()
    private let exportMenu = NSMenu()
    private weak var zoomControl: NSSegmentedControl?

    var onNewTab: (() -> Void)?
    var onShowDocumentPopover: (() -> Void)?
    var onShowLiveSync: ((NSView) -> Void)?
    private var liveSyncStatus = LiveSyncStatus()
    private weak var liveSyncButton: NSButton?
    private weak var documentTitleLabel: NSTextField?
    /// The arrow beside the title, which the rename and move popover comes out of. Nil while
    /// the toolbar doesn't show it.
    private(set) weak var documentChevron: NSButton?

    /// Zoom readouts always show at least three digits, so they don't change width.
    static func zoomText(_ percentage: Int) -> String {
        String(format: "%03d%%", percentage)
    }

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
        [.library, .documentMenu, .flexibleSpace,
         .addBoard, .viewMode, .splitView,
         .flexibleSpace, .simulate, .flexibleSpace,
         .liveSync, .space, .multimeter, .space, .scope, .space, .analyzer, .space,
         .zoom, .space, .inspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
            + [.newTab, .save, .export, .undoRedo, .quickAdd, .rulesCheck, .preview3D, .pcbSync]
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
            let shown = liveSyncButton
            item = liveSyncItem(identifier)
            if !flag {
                // The palette's copy is only a picture.
                (item.view as? NSButton)?.image = StudioTheme.symbol(
                    "dot.radiowaves.left.and.right", size: 13, description: "Live Sync"
                )
                liveSyncButton = shown
            }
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
            group.subitems.first?.toolTip = "Undo (⌘Z)"
            group.subitems.last?.toolTip = "Redo (⇧⌘Z)"
            group.subitems.forEach { $0.autovalidates = false }
            item = group
        case .quickAdd:
            item = button(identifier, "Add Component", "plus.circle", "Quick Add Component (A)", #selector(quickAdd))
        case .rulesCheck:
            item = button(identifier, "Rules Check", "checkmark.shield", "Run Electrical Rules Check", #selector(checkRules))
        case .preview3D:
            item = button(identifier, "3D Preview", "cube", "3D PCB Preview", #selector(showPreview3D))
        case .pcbSync:
            item = button(identifier, "PCB Sync", "cpu", "PCB Sync & Design Rules", #selector(showPCBSync))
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
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .momentary
        control.font = font
        control.setImage(StudioTheme.symbol(
            "arrow.up.left.and.arrow.down.right", size: 13, description: "Zoom to Fit"
        ), forSegment: 0)
        control.setToolTip("Zoom to Fit (⌘9)", forSegment: 0)
        control.setLabel(Self.zoomText(viewModel.canvasController.zoomPercentage), forSegment: 1)
        control.setToolTip("Zoom", forSegment: 1)
        // Room for four digits.
        control.setWidth(ceil(("0000%" as NSString).size(withAttributes: [.font: font]).width) + 16, forSegment: 1)
        control.setWidth(34, forSegment: 0)
        control.target = self
        control.action = #selector(pickZoom)
        control.setAccessibilityLabel("Zoom")

        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Zoom"
        item.view = control
        let overflow = NSMenuItem(title: "Zoom", action: nil, keyEquivalent: "")
        overflow.submenu = zoomMenu.copy() as? NSMenu
        item.menuFormRepresentation = overflow
        if inToolbar { zoomControl = control }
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
        button.contentTintColor = .tertiaryLabelColor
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

    /// An icon that grows a green dot and a peer count while other devices are connected.
    private func liveSyncItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let button = NSButton(title: "", target: self, action: #selector(showLiveSync))
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.imageScaling = .scaleNone
        button.font = .systemFont(ofSize: 11, weight: .semibold)
        liveSyncButton = button

        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Live Sync"
        item.view = button
        item.isBordered = false
        let overflow = NSMenuItem(title: "Live Sync…", action: #selector(showLiveSync), keyEquivalent: "")
        overflow.target = self
        item.menuFormRepresentation = overflow
        return item
    }

    func updateLiveSync(_ status: LiveSyncStatus) {
        liveSyncStatus = status
        guard let button = liveSyncButton else { return }
        let connected = !status.peers.isEmpty
        let symbol = status.errorMessage != nil && !connected ? "exclamationmark.triangle" : "dot.radiowaves.left.and.right"
        button.image = StudioTheme.symbol(symbol, size: 13, description: "Live Sync")
        button.title = connected ? "● \(status.indicatorTitle)" : ""
        button.imagePosition = connected ? .imageLeading : .imageOnly
        if connected {
            let title = NSMutableAttributedString(string: button.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.labelColor,
            ])
            title.addAttribute(.foregroundColor, value: NSColor.systemGreen, range: NSRange(location: 0, length: 1))
            button.attributedTitle = title
        }
        button.contentTintColor = !status.isEnabled || status.isPaused ? .tertiaryLabelColor
            : connected ? .labelColor : .secondaryLabelColor
        button.toolTip = status.summary
        button.setAccessibilityLabel("Live Sync: \(status.summary)")
        button.sizeToFit()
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
        if documentTitleLabel?.stringValue != displayTitle {
            documentTitleLabel?.stringValue = displayTitle
            documentTitleLabel?.toolTip = displayTitle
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

        updateLiveSync(liveSyncStatus)
        highlight(.multimeter, viewModel.showMultimeter, symbol: StudioTheme.multimeterSymbol)
        highlight(.scope, viewModel.showOscilloscopeDrawer, symbol: StudioTheme.oscilloscopeSymbol)
        zoomControl?.setLabel(Self.zoomText(viewModel.canvasController.zoomPercentage), forSegment: 1)
    }

    private func highlight(_ identifier: NSToolbarItem.Identifier, _ on: Bool, symbol: String) {
        guard let item = items[identifier] else { return }
        if #available(macOS 26.0, *) {
            item.style = on ? .prominent : .plain
            item.backgroundTintColor = on ? settings.accentColor : nil
        } else {
            // No prominent toolbar items before macOS 26, so the glyph itself takes the accent.
            let image = StudioTheme.symbol(symbol, size: 14, description: item.label)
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
    @objc private func showLiveSync() {
        if let liveSyncButton { onShowLiveSync?(liveSyncButton) }
    }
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
    @objc private func pickZoom(_ control: NSSegmentedControl) {
        guard control.selectedSegment == 1 else { return zoomToFit() }
        zoomMenu.popUp(positioning: nil, at: NSPoint(x: control.width(forSegment: 0), y: control.bounds.maxY + 6),
                       in: control)
    }
    @objc private func newTab() { onNewTab?() }
    @objc private func save() { viewModel.saveDocument() }
    @objc private func quickAdd() { viewModel.openAddComponentPalette() }
    @objc private func checkRules() { viewModel.runRulesCheck() }
    @objc private func showPreview3D() { PCB3DPreviewWindowController.present(viewModel: viewModel) }
    @objc private func showPCBSync() { PCBSyncSheetController.present(viewModel: viewModel) }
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
            case .probe: button.toolTip = "Probe (P): click for V or I, drag for V(A)−V(B), ⌥-click a part for power"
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
