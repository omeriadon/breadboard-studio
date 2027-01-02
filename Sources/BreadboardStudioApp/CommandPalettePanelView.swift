import AppKit
import CircuitCanvas
import CircuitCore

private struct PaletteCommand {
    let title: String
    let category: String
    let symbol: String
    var keywords = ""
    var shortcut: String?
    let run: @MainActor () -> Void
}

/// `⇧⌘P` launcher over every part, board, template and studio action.
@MainActor
final class CommandPalettePanelView: FlippedView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let viewModel: StudioViewModel
    let mode: CommandPaletteMode
    private let search = NSTextField()
    private let table = NSTableView()
    private let empty = UI.label("No matches", size: 12, color: .secondaryLabelColor)
    private var glass: (any GlassSurface)!
    private var results: [PaletteCommand] = []
    private lazy var commands: [PaletteCommand] = {
        switch mode {
        case .all:
            return actionCommands + boardCommands + templateCommands + partCommands
        case .addComponent:
            return prioritizedPartCommands
        }
    }()

    init(viewModel: StudioViewModel, mode: CommandPaletteMode = .all) {
        self.viewModel = viewModel
        self.mode = mode
        super.init(frame: .zero)

        search.placeholderString = mode == .addComponent
            ? "Add component… (click canvas to place, R to rotate)"
            : "Search parts, boards, templates and actions"
        search.font = .systemFont(ofSize: 15)
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.delegate = self

        let column = NSTableColumn(identifier: .init("command"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .inset
        table.rowHeight = 30
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let header = UI.stack([UI.image("magnifyingglass", size: StudioMetrics.toolbarIconSize), search], spacing: StudioMetrics.spaceMD,
                              insets: NSEdgeInsets(top: 0, left: StudioMetrics.panelHorizontal + 2, bottom: 0, right: StudioMetrics.panelHorizontal + 2))
        header.heightAnchor.constraint(equalToConstant: StudioMetrics.panelHeaderHeight).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 336).isActive = true

        let body = FlippedView()
        UI.pin(UI.column([header, UI.divider(), scroll], spacing: 0), to: body)
        empty.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(empty)
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        glass = StudioTheme.glass(body)
        addSubview(glass)
        setAccessibilityModal(true)
        filter()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        let size = NSSize(width: 480, height: StudioMetrics.panelHeaderHeight + 1 + 336)
        glass.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: (bounds.height * 0.14).rounded(),
                             width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill(using: .sourceOver)
    }

    /// Clicking the scrim closes the palette.
    override func mouseDown(with event: NSEvent) {
        if !glass.frame.contains(convert(event.locationInWindow, from: nil)) {
            viewModel.closeCommandPalette()
        }
    }

    override func scrollWheel(with event: NSEvent) {}

    func focusSearch() {
        window?.makeFirstResponder(search)
    }

    // MARK: - Keyboard

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            move(-1)
        case #selector(NSResponder.moveDown(_:)):
            move(1)
        case #selector(NSResponder.insertNewline(_:)):
            execute(table.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)):
            viewModel.closeCommandPalette()
        default:
            return false
        }
        return true
    }

    private func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        select((table.selectedRow + delta + results.count) % results.count)
    }

    private func select(_ row: Int) {
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func clicked() {
        execute(table.clickedRow)
    }

    private func execute(_ row: Int) {
        guard results.indices.contains(row) else { return }
        let command = results[row]
        viewModel.closeCommandPalette()
        // Let the palette leave the screen (and focus return to the canvas) first.
        DispatchQueue.main.async {
            DispatchQueue.main.async { command.run() }
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let command = results[row]
        let title = UI.label(command.title, size: 12.5, weight: .medium)
        let icon = UI.image(command.symbol, size: 12)
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        var views: [NSView] = [icon, title, UI.spacer()]
        if let shortcut = command.shortcut {
            views.append(UI.label(shortcut, color: .secondaryLabelColor))
        }
        views.append(UI.label(command.category, size: 9.5, weight: .semibold, color: .tertiaryLabelColor))
        let cell = NSTableCellView()
        let stack = UI.stack(views, spacing: 9)
        cell.addSubview(stack)
        cell.textField = title
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // MARK: - Search

    private func filter() {
        let tokens = search.stringValue.lowercased().split(separator: " ").map(String.init)
        if tokens.isEmpty {
            results = commands
        } else {
            results = commands.enumerated()
                .compactMap { offset, command -> (Int, Int, PaletteCommand)? in
                    let title = command.title.lowercased()
                    let extra = "\(command.category) \(command.keywords)".lowercased()
                    var total = 0
                    for token in tokens {
                        guard let score = Self.score(token, title: title, extra: extra) else { return nil }
                        total += score
                    }
                    return (total, offset, command)
                }
                .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
                .map(\.2)
        }
        empty.isHidden = !results.isEmpty
        table.reloadData()
        if !results.isEmpty { select(0) }
    }

    /// Ranks word starts above substrings, substrings above scattered letters.
    private static func score(_ token: String, title: String, extra: String) -> Int? {
        if title.hasPrefix(token) { return 100 }
        if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(token) }) { return 80 }
        if title.contains(token) { return 60 }
        if extra.contains(token) { return 30 }
        var remaining = token[...]
        for character in title where character == remaining.first {
            remaining = remaining.dropFirst()
        }
        return remaining.isEmpty ? 10 : nil
    }

    // MARK: - Commands

    private var actionCommands: [PaletteCommand] {
        func action(_ title: String, _ symbol: String, _ shortcut: String? = nil, keywords: String = "",
                    run: @escaping @MainActor () -> Void) -> PaletteCommand {
            PaletteCommand(title: title, category: "Action", symbol: symbol, keywords: keywords, shortcut: shortcut, run: run)
        }

        let viewModel = viewModel
        var commands = [
            action("Toggle Simulate Mode", "bolt.circle", "⌘P", keywords: "run edit") { viewModel.toggleSimulation() },
            action("Circuit Analyzer…", "chart.xyaxis.line", "⌥⌘A", keywords: "dc sweep bode frequency truth table parametric monte carlo tolerance logic timing pwm uart spi i2c") {
                viewModel.showCircuitAnalyzer()
            },
            action("Part Designer…", "square.and.pencil", keywords: "custom part symbol footprint create draw") {
                PartDesignerSheetController.present(viewModel: viewModel)
            },
            action("Testbench…", "checklist", keywords: "test assert check pass fail measure") {
                TestbenchSheetController.present(viewModel: viewModel)
            },
            action("Check Lab Work…", "graduationcap", keywords: "guided lab objectives grade verify") {
                LabCheckSheetController.present(viewModel: viewModel)
            },
            action("Update Board from Circuit", "arrow.triangle.2.circlepath", keywords: "pcb eco sync footprint layout") {
                viewModel.updateBoardFromCircuit()
            },
            action("Auto-Route Board", "point.topleft.down.to.point.bottomright.curvepath", keywords: "pcb tracks traces copper ratsnest") {
                viewModel.toggleAutoRoute()
            },
            action("Arrange Board Parts", "square.grid.2x2", keywords: "pcb place footprints layout") {
                viewModel.arrangeBoardParts()
            },
            action("Check Board", "checkmark.circle", keywords: "pcb drc design rules clearance problems") {
                viewModel.checkBoard()
            },
            action("Export for Manufacturing…", "square.and.arrow.up", keywords: "pcb gerber drill fabrication svg") {
                viewModel.exportForManufacturing()
            },
            action("3D PCB Preview", "cube", keywords: "board render scenekit three dimensional") {
                PCB3DPreviewWindowController.present(viewModel: viewModel)
            },
            action("Breadboard View", StudioTheme.breadboardSymbol, "⌃⌘1", keywords: "physical layout") {
                viewModel.setViewMode(.breadboard)
            },
            action("Schematic View", "point.3.connected.trianglepath.dotted", "⌃⌘2", keywords: "diagram symbols") {
                viewModel.setViewMode(.schematic)
            },
            action("Lay Out on Breadboard", "wand.and.stars", keywords: "auto layout freeform organise place wire jumpers") {
                viewModel.layOutOnBreadboard()
            },
            action("Arrange Schematic", "rectangle.3.group", keywords: "schematic layout tidy reset positions") {
                viewModel.arrangeSchematic()
            },
            action("PCB View", "cpu", "⌃⌘3", keywords: "board footprint route trace ratsnest") {
                viewModel.setViewMode(.pcb)
            },
            action("Side-by-Side Split View", "rectangle.split.2x1", "⌥⌘S", keywords: "two panes cross probe") {
                viewModel.toggleSplitView()
            },
            action("Selection: Crossing", BoxSelectionRule.touching.systemImage, keywords: "select mode box rectangle touch") {
                viewModel.setSetting(\.boxSelection, .touching)
            },
            action("Selection: Window", BoxSelectionRule.enclosed.systemImage, keywords: "select mode box rectangle inside") {
                viewModel.setSetting(\.boxSelection, .enclosed)
            },
            action("Selection: By Direction", BoxSelectionRule.byDirection.systemImage, keywords: "select mode box rectangle") {
                viewModel.setSetting(\.boxSelection, .byDirection)
            },
            action("Selection: Lasso", BoxSelectionRule.lasso.systemImage, keywords: "select mode freehand loop") {
                viewModel.setSetting(\.boxSelection, .lasso)
            },
            action("Add Label", "textformat", "T", keywords: "text annotation note") { viewModel.addLabel() },
            action("Add Net Label", "tag", "L", keywords: "net name power port ground flag") { viewModel.addNetLabel() },
            action("Add Power Port…", "bolt.fill", "⇧P", keywords: "gnd ground vcc supply rail 3.3v 5v 12v vbat") {
                viewModel.requestPowerPort()
            },
            action("Tidy Wires", "point.topleft.down.curvedto.point.bottomright.up", keywords: "router auto-route obstacle avoid neat") {
                viewModel.canvasController.canvasView?.tidyWires()
            },
            action("Clean Up Wires", "wand.and.stars", keywords: "merge stubs junction tidy") {
                viewModel.canvasController.canvasView?.cleanUpWires()
            },
            action("Bundle / Unbundle Bus", "rectangle.compress.vertical", "⌘B", keywords: "signal bundle group wires") {
                viewModel.toggleBundleSelection()
            },
            action("Add Equation Block", "function", keywords: "math formula live readout gain db insert") {
                viewModel.addEquationBlock()
            },
            action("Shortcut Cheat Sheet", "keyboard", "?", keywords: "hotkeys keys help") {
                viewModel.showCheatSheet = true
            },
            action("Flip Horizontal", "arrow.left.and.right", "X", keywords: "mirror") {
                viewModel.flipSelected(horizontal: true)
            },
            action("Flip Vertical", "arrow.up.and.down", "Y", keywords: "mirror") {
                viewModel.flipSelected(horizontal: false)
            },
            action("Quick Add Component…", "plus.circle", "A", keywords: "place part insert") {
                viewModel.openAddComponentPalette()
            },
            action("Zoom to Fit", "arrow.up.left.and.arrow.down.right", "⌘9") { viewModel.zoomToFit() },
            action("Toggle Oscilloscope", StudioTheme.oscilloscopeSymbol, "⌘3", keywords: "scope instruments logic analyzer vcd") {
                viewModel.showOscilloscopeDrawer.toggle()
            },
            action("View Bill of Materials", "list.bullet.rectangle", keywords: "bom parts csv markdown viewer") {
                viewModel.showBillOfMaterials()
            },
            action("Export SPICE Netlist…", "doc.plaintext", keywords: "cir") { viewModel.exportSPICE() },
            action("Export PNG…", "photo") { viewModel.exportPNG() },
            action("Export PDF…", "doc.richtext") { viewModel.exportPDF() },
            action("Export SVG…", "square.on.circle") { viewModel.exportSVG() },
        ]
        commands += CanvasCrosshairMode.allCases.map { mode in
            action("Crosshairs: \(mode.rawValue.capitalized)", "scope", keywords: "alignment guides cursor") {
                viewModel.crosshairMode = mode
            }
        }
        commands.append(action("Probe Tool", "waveform.path.ecg", "P", keywords: "multimeter voltmeter ohm scope voltage current power differential measure") {
            viewModel.tool = .probe
        })
        if viewModel.canRepeatPlacement {
            commands.append(action("Repeat Last Placement", "plus.square.on.square", "⇧D", keywords: "duplicate part again") {
                viewModel.repeatLastPlacement()
            })
        }
        if !viewModel.selection.componentIDs.isEmpty {
            commands.append(action("Move (Detach Wires)", "arrow.up.and.down.and.arrow.left.and.right", "M", keywords: "grab disconnect") {
                viewModel.canvasController.canvasView?.beginGrab(.detach)
            })
            commands.append(action("Drag (Stretch Wires)", "hand.draw", "G", keywords: "grab rubber band move") {
                viewModel.canvasController.canvasView?.beginGrab(.rubberBand)
            })
        }
        if viewModel.primaryEditableProperty != nil {
            commands.append(action("Quick Edit Value…", "slider.horizontal.3", "E", keywords: "value resistance voltage capacitance") {
                viewModel.requestInlineValueEdit()
            })
        }
        if !viewModel.selection.componentIDs.isEmpty {
            commands.append(action("Create Custom IC…", "shippingbox", keywords: "package subcircuit") {
                viewModel.showCreateICSheet = true
            })
        }
        if viewModel.canAlignSelection {
            commands += ComponentAlignment.allCases.map { alignment in
                action(alignment.title, alignment.systemImage, keywords: "selection arrange") {
                    viewModel.alignSelected(alignment)
                }
            }
        }
        if viewModel.canDistributeSelection {
            commands += [
                action("Distribute Horizontally", "distribute.horizontal", keywords: "align selection") {
                    viewModel.distributeSelected(horizontally: true)
                },
                action("Distribute Vertically", "distribute.vertical", keywords: "align selection") {
                    viewModel.distributeSelected(horizontally: false)
                },
            ]
        }
        return commands
    }

    private var boardCommands: [PaletteCommand] {
        let viewModel = viewModel
        let custom = PaletteCommand(title: "Custom Size Breadboard…", category: "Breadboard", symbol: StudioTheme.breadboardSymbol) {
            viewModel.showCustomBreadboardSheet = true
        }
        return BreadboardKind.allCases.filter { $0 != .custom }.map { kind in
            PaletteCommand(title: kind.displayName, category: "Breadboard", symbol: StudioTheme.breadboardSymbol, keywords: kind.shortName) {
                viewModel.canvasController.beginInteractiveBreadboardPlacement(kind: kind)
            }
        } + [custom]
    }

    private var templateCommands: [PaletteCommand] {
        let viewModel = viewModel
        return TemplateLibrary.all.map { template in
            PaletteCommand(title: template.title, category: "Template", symbol: "sparkles.rectangle.stack", keywords: template.category) {
                viewModel.loadTemplate(template)
            }
        }
    }

    private var partCommands: [PaletteCommand] {
        let viewModel = viewModel
        let builtIn = ComponentCatalog.shared.allDescriptors
        let builtInIDs = Set(builtIn.map(\.typeID))
        let custom = viewModel.document.localDescriptors
            .filter { !builtInIDs.contains($0.typeID) }

        return (builtIn + custom).map { descriptor in
            PaletteCommand(
                title: descriptor.displayName, category: descriptor.category.rawValue,
                symbol: StudioTheme.symbolName(for: descriptor.symbolKind),
                keywords: "\(descriptor.typeID) \(descriptor.summary)"
            ) {
                // The part follows the cursor: R rotates it, a click drops it.
                viewModel.canvasController.beginInteractivePlacement(typeID: descriptor.typeID)
            }
        }
    }

    /// Lists favorited and recently used components first for instant `A` quick-add.
    private var prioritizedPartCommands: [PaletteCommand] {
        let viewModel = viewModel
        let builtIn = ComponentCatalog.shared.allDescriptors
        let builtInIDs = Set(builtIn.map(\.typeID))
        let custom = viewModel.document.localDescriptors
            .filter { !builtInIDs.contains($0.typeID) }
        let all = builtIn + custom
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.typeID, $0) })

        let favs = Set(viewModel.favoriteComponentIDs)
        var ordered: [ComponentDescriptor] = []
        var seen = Set<String>()

        for id in viewModel.favoriteComponentIDs {
            if seen.insert(id).inserted, let desc = byID[id] { ordered.append(desc) }
        }
        for id in viewModel.recentComponentIDs {
            if seen.insert(id).inserted, let desc = byID[id] { ordered.append(desc) }
        }
        for desc in all where seen.insert(desc.typeID).inserted {
            ordered.append(desc)
        }

        return ordered.map { descriptor in
            let isFav = favs.contains(descriptor.typeID)
            return PaletteCommand(
                title: descriptor.displayName,
                category: isFav ? "★ \(descriptor.category.rawValue)" : descriptor.category.rawValue,
                symbol: StudioTheme.symbolName(for: descriptor.symbolKind),
                keywords: "\(descriptor.typeID) \(descriptor.summary)"
            ) {
                viewModel.canvasController.beginInteractivePlacement(typeID: descriptor.typeID)
            }
        }
    }
}
