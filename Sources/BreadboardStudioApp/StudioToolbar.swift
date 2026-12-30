import AppKit
import CircuitCanvas
import CircuitCore

private extension NSToolbarItem.Identifier {
    static let library = Self("library")
    static let templates = Self("templates")
    static let mode = Self("mode")
    static let pause = Self("pause")
    static let step = Self("step")
    static let reset = Self("reset")
    static let tool = Self("tool")
    static let wire = Self("wire")
    static let multimeter = Self("multimeter")
    static let scope = Self("scope")
    static let palette = Self("palette")
    static let zoom = Self("zoom")
    static let settings = Self("settings")
    static let inspector = Self("inspector")
}

/// The window's native unified toolbar.
@MainActor
final class StudioToolbarController: NSObject, NSToolbarDelegate, NSMenuDelegate {
    let toolbar = NSToolbar(identifier: "StudioToolbar")

    private let viewModel: StudioViewModel
    private let showSettings: () -> Void
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    private let modeControl = NSSegmentedControl()
    private let toolControl = NSSegmentedControl()
    private let wireMenu = NSMenu()
    private let zoomMenu = NSMenu()

    private var settings: StudioSettings { viewModel.settings }

    init(viewModel: StudioViewModel, showSettings: @escaping () -> Void) {
        self.viewModel = viewModel
        self.showSettings = showSettings
        super.init()

        modeControl.segmentCount = 2
        modeControl.trackingMode = .selectOne
        modeControl.setLabel("Edit", forSegment: 0)
        modeControl.setLabel("Simulate", forSegment: 1)
        modeControl.setWidth(64, forSegment: 0)
        modeControl.setWidth(76, forSegment: 1)
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.toolTip = "Edit or Simulate (⌘P)"

        toolControl.segmentCount = CanvasTool.allCases.count
        toolControl.trackingMode = .selectOne
        for (index, tool) in CanvasTool.allCases.enumerated() {
            toolControl.setImage(StudioTheme.symbol(tool.systemImage, size: 13, description: tool.displayName), forSegment: index)
            toolControl.setWidth(34, forSegment: index)
        }
        toolControl.target = self
        toolControl.action = #selector(toolChanged)

        wireMenu.delegate = self
        zoomMenu.delegate = self
        menuNeedsUpdate(zoomMenu)

        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.mode, .pause, .step, .reset, .tool]
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.library, .templates, .flexibleSpace,
         .mode, .pause, .step, .reset, .space, .tool,
         .flexibleSpace,
         .wire, .multimeter, .scope, .palette, .space, .zoom, .space, .settings, .inspector]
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
        case .templates:
            item = button(identifier, "Templates", "sparkles.rectangle.stack", "Starter Templates (⇧⌘N)", #selector(showTemplates))
            item.isNavigational = true
        case .mode:
            item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Mode"
            item.view = modeControl
        case .pause:
            item = button(identifier, "Pause", "pause.fill", "Pause Simulation (⇧⌘P)", #selector(togglePause))
        case .step:
            item = button(identifier, "Step", "forward.frame.fill", "Step Once (⌘])", #selector(step))
        case .reset:
            item = button(identifier, "Reset", "arrow.counterclockwise", "Reset Simulation (⇧⌘K)", #selector(reset))
        case .tool:
            item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Tool"
            item.view = toolControl
        case .wire:
            let menuItem = NSMenuToolbarItem(itemIdentifier: identifier)
            menuItem.label = "Wire Style"
            menuItem.menu = wireMenu
            menuItem.image = StudioTheme.swatch(settings.wireColor)
            item = menuItem
        case .multimeter:
            item = button(identifier, "Multimeter", StudioTheme.multimeterSymbol, "Benchtop Multimeter (⇧⌘M)", #selector(toggleMeter))
        case .scope:
            item = button(identifier, "Oscilloscope", StudioTheme.oscilloscopeSymbol, "Oscilloscope & Diagnostics (⌘3)", #selector(toggleScope))
        case .palette:
            item = button(identifier, "Commands", "command", "Command Palette (⌘K)", #selector(togglePalette))
        case .zoom:
            let menuItem = NSMenuToolbarItem(itemIdentifier: identifier)
            menuItem.label = "Zoom"
            menuItem.title = "100%"
            menuItem.menu = zoomMenu
            menuItem.toolTip = "Zoom"
            item = menuItem
        case .settings:
            item = button(identifier, "Settings", "gearshape", "Settings (⌘,)", #selector(openSettings))
        case .inspector:
            item = button(identifier, "Inspector", "sidebar.right", "Toggle Inspector (⌘2)", #selector(toggleInspector))
        default:
            return nil
        }
        if flag { items[identifier] = item }
        update()
        return item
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
        let simulating = viewModel.isSimulating
        modeControl.selectedSegment = simulating ? 1 : 0
        modeControl.selectedSegmentBezelColor = simulating ? settings.accentColor : nil

        for identifier in [NSToolbarItem.Identifier.pause, .step, .reset] {
            items[identifier]?.isHidden = !simulating
        }
        if let pause = items[.pause] {
            let title = viewModel.isPaused ? "Resume" : "Pause"
            pause.label = title
            pause.image = StudioTheme.symbol(viewModel.isPaused ? "play.fill" : "pause.fill", size: 14, description: title)
            pause.toolTip = "\(title) Simulation (⇧⌘P)"
        }

        toolControl.selectedSegment = CanvasTool.allCases.firstIndex(of: viewModel.tool) ?? 0
        let select = settings.autoWireOnNodeClick ? "Select + Node Wiring (V)" : "Select (V)"
        toolControl.toolTip = "\(select) · Wire (W) · Pan (H)"

        if let wire = items[.wire] {
            wire.image = StudioTheme.swatch(settings.wireColor)
            wire.toolTip = "Wire: \(settings.wireColor.rawValue), \(settings.wireRoutingStyle.rawValue)"
        }
        highlight(.multimeter, viewModel.showMultimeter)
        highlight(.scope, viewModel.showOscilloscopeDrawer)
        (items[.zoom] as? NSMenuToolbarItem)?.title = "\(viewModel.canvasController.zoomPercentage)%"
    }

    private func highlight(_ identifier: NSToolbarItem.Identifier, _ on: Bool) {
        guard let item = items[identifier] else { return }
        item.style = on ? .prominent : .plain
        item.backgroundTintColor = on ? settings.accentColor : nil
    }

    // MARK: - Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, object: Any? = nil, on: Bool = false, image: NSImage? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = object
            item.state = on ? .on : .off
            item.image = image
            menu.addItem(item)
        }
        if menu === zoomMenu {
            add("Zoom In", #selector(zoomIn))
            add("Zoom Out", #selector(zoomOut))
            add("Actual Size", #selector(actualSize))
            add("Zoom to Fit", #selector(zoomToFit))
            return
        }
        menu.addItem(.sectionHeader(title: "Wire Color"))
        for color in WireColor.allCases {
            add(color.rawValue, #selector(pickColor), object: color.rawValue,
                on: color == settings.wireColor, image: StudioTheme.swatch(color))
        }
        menu.addItem(.sectionHeader(title: "Routing"))
        for style in WireRoutingStyle.allCases {
            add(style.rawValue, #selector(pickRouting), object: style.rawValue, on: style == settings.wireRoutingStyle)
        }
        menu.addItem(.sectionHeader(title: "Simulation Overlays"))
        add("Current Flow Animation", #selector(toggleFlow), on: settings.showCurrentFlow)
        add("Voltage Heat-Map", #selector(toggleHeat), on: settings.showVoltageColors)
        menu.addItem(.sectionHeader(title: "Canvas"))
        add("Show Grid", #selector(toggleGrid), on: viewModel.showsGrid)
        add("Snap to Grid", #selector(toggleSnap), on: settings.snapToGrid)
    }

    // MARK: - Actions

    @objc private func toggleLibrary() { viewModel.showLeftSidebar.toggle() }
    @objc private func toggleInspector() { viewModel.showRightSidebar.toggle() }
    @objc private func showTemplates() { viewModel.showTemplatesSheet = true }
    @objc private func modeChanged() { viewModel.setSimulating(modeControl.selectedSegment == 1) }
    @objc private func toolChanged() {
        let index = toolControl.selectedSegment
        if CanvasTool.allCases.indices.contains(index) { viewModel.tool = CanvasTool.allCases[index] }
    }
    @objc private func togglePause() { viewModel.togglePause() }
    @objc private func step() { viewModel.stepOnce() }
    @objc private func reset() { viewModel.resetSimulation() }
    @objc private func toggleMeter() { viewModel.setMultimeterVisible(!viewModel.showMultimeter) }
    @objc private func toggleScope() { viewModel.showOscilloscopeDrawer.toggle() }
    @objc private func togglePalette() { viewModel.toggleCommandPalette() }
    @objc private func openSettings() { showSettings() }
    @objc private func zoomIn() { viewModel.canvasController.zoomIn() }
    @objc private func zoomOut() { viewModel.canvasController.zoomOut() }
    @objc private func actualSize() { viewModel.canvasController.resetZoom() }
    @objc private func zoomToFit() { viewModel.zoomToFit() }
    @objc private func pickColor(_ item: NSMenuItem) {
        if let color = (item.representedObject as? String).flatMap(WireColor.init(rawValue:)) {
            viewModel.setSetting(\.wireColor, color)
        }
    }
    @objc private func pickRouting(_ item: NSMenuItem) {
        if let style = (item.representedObject as? String).flatMap(WireRoutingStyle.init(rawValue:)) {
            viewModel.setSetting(\.wireRoutingStyle, style)
        }
    }
    @objc private func toggleFlow() { viewModel.setSetting(\.showCurrentFlow, !settings.showCurrentFlow) }
    @objc private func toggleHeat() { viewModel.setSetting(\.showVoltageColors, !settings.showVoltageColors) }
    @objc private func toggleGrid() { viewModel.showsGrid.toggle() }
    @objc private func toggleSnap() { viewModel.setSetting(\.snapToGrid, !settings.snapToGrid) }
}
