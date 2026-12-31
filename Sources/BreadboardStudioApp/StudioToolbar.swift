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
    static let zoomFit = Self("zoomFit")
    static let palette = Self("palette")
    static let zoom = Self("zoom")
    static let inspector = Self("inspector")
    static let liveSync = Self("liveSync")
}

/// The window's native unified toolbar.
@MainActor
final class StudioToolbarController: NSObject, NSToolbarDelegate, NSMenuDelegate {
    let toolbar = NSToolbar(identifier: "StudioToolbar")

    private var viewModel: StudioViewModel
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    private let boardMenu = NSMenu()
    private let zoomMenu = NSMenu()

    var onShowDocumentPopover: (() -> Void)?
    var onShowLiveSync: ((NSView) -> Void)?
    private var liveSyncStatus = LiveSyncStatus()
    private weak var liveSyncButton: NSButton?
    private weak var documentTitleLabel: NSTextField?
    /// Anchors the rename and move popover.
    var documentItem: NSToolbarItem? { items[.documentMenu] }

    private var settings: StudioSettings { viewModel.settings }

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init()

        zoomMenu.delegate = self
        menuNeedsUpdate(zoomMenu)
        buildBoardMenu()

        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.simulate]
    }

    func bind(_ viewModel: StudioViewModel) {
        self.viewModel = viewModel
        update()
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The set never changes: playback controls float in their own pill. Anything that can turn
        // prominent sits between spaces, so AppKit never merges it into a neighbour's glass capsule.
        // The document chevron is the first item after the title, which follows the navigational ones;
        // the flexible space after it keeps it there instead of beside the add button.
        [.library, .documentMenu, .flexibleSpace,
         .addBoard, .viewMode, .splitView,
         .flexibleSpace, .simulate, .flexibleSpace,
         .liveSync, .space, .multimeter, .space, .scope, .space, .analyzer, .space,
         .zoomFit, .zoom, .space, .palette, .space, .inspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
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
            item = documentChevron(identifier)
        case .liveSync:
            item = liveSyncItem(identifier)
        case .addBoard:
            let menuItem = NSMenuToolbarItem(itemIdentifier: identifier)
            menuItem.label = "Add Breadboard"
            menuItem.image = StudioTheme.symbol("plus.rectangle", size: 14, description: "Add Breadboard")
            menuItem.menu = boardMenu
            menuItem.toolTip = "Add Breadboard"
            item = menuItem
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
            item = button(identifier, "Simulate", "play.fill", "Simulate (⌘P)", #selector(toggleSimulation))
            item.possibleLabels = ["Simulate", "Edit"]
            item.visibilityPriority = .high
        case .multimeter:
            item = button(identifier, "Multimeter", StudioTheme.multimeterSymbol, "Benchtop Multimeter (⇧⌘M)", #selector(toggleMeter))
        case .scope:
            item = button(identifier, "Instruments", StudioTheme.oscilloscopeSymbol, "Oscilloscope & Logic Analyzer (⌘3)", #selector(toggleScope))
        case .analyzer:
            item = button(identifier, "Circuit Analyzer", "chart.xyaxis.line", "Circuit Analyzer (⌥⌘A)", #selector(showAnalyzer))
        case .zoomFit:
            item = button(identifier, "Zoom to Fit", "arrow.up.left.and.arrow.down.right", "Zoom to Fit (⌘9)", #selector(zoomToFit))
        case .palette:
            item = button(identifier, "Commands", "command", "Command Palette (⇧⌘P)", #selector(togglePalette))
        case .zoom:
            let menuItem = NSMenuToolbarItem(itemIdentifier: identifier)
            menuItem.label = "Zoom"
            menuItem.title = "100%"
            menuItem.menu = zoomMenu
            menuItem.toolTip = "Zoom"
            item = menuItem
        case .inspector:
            item = button(identifier, "Inspector", "sidebar.right", "Toggle Inspector (⌘2)", #selector(toggleInspector))
        default:
            return nil
        }
        if flag { items[identifier] = item }
        update()
        return item
    }

    /// Document title paired directly with its compact 20×20pt rename/move chevron so the
    /// chevron stays hugged right beside the title on the leading side of the unified toolbar.
    private func documentChevron(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let title = "Rename or Move Document"
        let label = UI.label(viewModel.documentDisplayName, size: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        let click = NSClickGestureRecognizer(target: self, action: #selector(showDocumentPopover))
        label.addGestureRecognizer(click)
        documentTitleLabel = label

        let button = NSButton(
            image: StudioTheme.symbol("chevron.down", size: 10, weight: .semibold, description: title),
            target: self,
            action: #selector(showDocumentPopover)
        )
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.contentTintColor = .secondaryLabelColor
        button.setAccessibilityLabel(title)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 20).isActive = true
        button.heightAnchor.constraint(equalToConstant: 20).isActive = true

        let container = UI.stack([label, button], spacing: 4, insets: NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0))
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
        // The primary action is always prominent; its title and symbol say what a click does.
        if let simulate = items[.simulate] {
            let title = simulating ? "Edit" : "Simulate"
            simulate.title = title
            simulate.label = title
            simulate.image = StudioTheme.symbol(simulating ? "pencil" : "play.fill", size: 14, description: title)
            simulate.toolTip = simulating ? "Back to Edit (⌘P)" : "Simulate (⌘P)"
            highlight(.simulate, true, symbol: simulating ? "pencil" : "play.fill")
        }
        if let group = items[.viewMode] as? NSToolbarItemGroup {
            group.selectedIndex = Self.viewSymbols.firstIndex { $0.mode == viewModel.viewMode } ?? 0
        }
        highlight(.splitView, viewModel.isSplitView, symbol: "rectangle.split.2x1")

        updateLiveSync(liveSyncStatus)
        highlight(.multimeter, viewModel.showMultimeter, symbol: StudioTheme.multimeterSymbol)
        highlight(.scope, viewModel.showOscilloscopeDrawer, symbol: StudioTheme.oscilloscopeSymbol)
        (items[.zoom] as? NSMenuToolbarItem)?.title = "\(viewModel.canvasController.zoomPercentage)%"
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
    @objc private func togglePalette() { viewModel.toggleCommandPalette() }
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

    private var viewModel: StudioViewModel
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

    func bind(_ viewModel: StudioViewModel) {
        self.viewModel = viewModel
        update()
    }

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
