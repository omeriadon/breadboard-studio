import AppKit
import CircuitCanvas
import CircuitCore

/// The vertical split holding one or two canvases.
final class CanvasSplitView: NSSplitView, NSSplitViewDelegate {
    /// The user is dragging the divider; returns where it may go.
    var onUserDrag: ((CGFloat) -> CGFloat)?
    private var divider: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isVertical = true
        dividerStyle = .thin
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var dividerThickness: CGFloat { 4 }

    override func drawDivider(in rect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        rect.fill()
        NSColor.labelColor.withAlphaComponent(0.28).setFill()
        NSRect(x: rect.midX - 1, y: rect.minY, width: 2, height: rect.height).fill()
        // A grip, to show the line can be dragged.
        NSColor.studioSecondary.setFill()
        let grip = NSRect(x: rect.midX - 2.5, y: rect.midY - 22, width: 5, height: 44)
        NSBezierPath(roundedRect: grip, xRadius: 2.5, yRadius: 2.5).fill()
    }

    /// A grab area comfortably wider than the line.
    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                   forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        drawnRect.insetBy(dx: -6, dy: 0)
    }

    /// Never `setPosition`: it lays out synchronously, which recurses when
    /// called from the window's own layout pass.
    func place(divider: CGFloat) {
        self.divider = divider
        layOutPanes()
    }

    /// Implementing this keeps the split view frame-based; its constraint-based
    /// layout would keep fighting the frames set here.
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        layOutPanes()
    }

    private func layOutPanes() {
        let panes = arrangedSubviews
        guard panes.count == 2, !panes[1].isHidden else {
            panes.first?.frame = bounds
            return
        }
        let secondX = divider + dividerThickness
        panes[0].frame = NSRect(x: 0, y: 0, width: divider, height: bounds.height)
        panes[1].frame = NSRect(x: secondX, y: 0, width: max(0, bounds.width - secondX), height: bounds.height)
        needsDisplay = true
    }

    /// Asked only for a drag, unlike the resize notifications, which adding a
    /// pane also sends.
    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        divider = onUserDrag?(proposedPosition) ?? proposedPosition
        return divider
    }
}

/// One canvas with the controls that float over it.
final class CanvasPaneView: FlippedView {
    let isSecondary: Bool
    let pcbBar = PCBOverlayBar()
    let boardPanel = PCBBoardPanelView()
    private let boardPanelGlass: any GlassSurface
    var onPickMode: ((CanvasViewMode) -> Void)?
    var onClose: (() -> Void)?

    var onMinimise: (() -> Void)?

    /// The split view's top bar; `nil` for the main pane.
    private(set) var paneHeader: PaneHeaderView?

    private let modePicker = GlassSegmentedControl(
        CanvasViewMode.allCases.map { .init($0.displayName, symbol: $0.symbolName, toolTip: $0.explanation) },
        controlSize: .small, fillsEqually: false
    )
    private var header: (any GlassSurface)?
    /// The header's width with everything in it, then without the view names.
    private lazy var headerWidths: (full: CGFloat, symbols: CGFloat) = {
        guard let paneHeader else { return (0, 0) }
        modePicker.showsTitles = true
        let full = paneHeader.fittingSize.width
        modePicker.showsTitles = false
        return (full, paneHeader.fittingSize.width)
    }()
    private let bar: any GlassSurface
    private var insets = (left: CGFloat(0), right: CGFloat(0), top: CGFloat(0), bottom: CGFloat(0))

    var content: NSView? {
        didSet {
            guard content !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let content {
                content.translatesAutoresizingMaskIntoConstraints = true
                addSubview(content, positioned: .below, relativeTo: nil)
                layoutContent()
            }
        }
    }

    init(isSecondary: Bool) {
        self.isSecondary = isSecondary
        bar = StudioTheme.glass(pcbBar)
        boardPanelGlass = StudioTheme.glass(boardPanel)
        super.init(frame: .zero)
        if isSecondary {
            modePicker.onSelect = { [weak self] in self?.onPickMode?(CanvasViewMode.allCases[$0]) }
            modePicker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let paneHeader = PaneHeaderView(title: "Split View")
            paneHeader.setAccessories([modePicker])
            paneHeader.onMinimise = { [weak self] in self?.onMinimise?() }
            paneHeader.onClose = { [weak self] in self?.onClose?() }
            let glass = StudioTheme.glass(paneHeader)
            header = glass
            self.paneHeader = paneHeader
            addSubview(glass)
        }
        bar.isHidden = true
        addSubview(bar)
        boardPanelGlass.isHidden = true
        addSubview(boardPanelGlass)
        boardPanel.onReveal = { [weak self] problem in
            guard let position = problem.position else { return }
            (self?.content as? PCBCanvasNSView)?.reveal(point: position, componentID: problem.componentID)
        }
    }

    func showBoardPanel(_ content: PCBPanelContent?, document: CircuitDocument, clearanceMM: Double) {
        let changed = content.map { boardPanel.show($0, document: document, clearanceMM: clearanceMM) } ?? false
        if changed || boardPanelGlass.isHidden != (content == nil) {
            boardPanelGlass.isHidden = content == nil
            needsLayout = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setMode(_ mode: CanvasViewMode) {
        modePicker.selectedSegment = CanvasViewMode.allCases.firstIndex(of: mode) ?? 0
        if mode != .pcb { boardPanelGlass.isHidden = true }
        if bar.isHidden == (mode == .pcb) {
            bar.isHidden = mode != .pcb
            layoutContent()
        }
    }

    var headerBottom: CGFloat { header?.frame.maxY ?? 0 }

    /// Width the tool rail takes beside the left sidebar in this pane.
    var leadingToolInset: CGFloat = 0

    /// Width the issue pill takes at the top right, beside the board's bar.
    var trailingPillInset: CGFloat = 0

    func setInsets(left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) {
        insets = (left, right, top, bottom)
    }

    func layoutContent() {
        content?.frame = bounds
        if let circuit = content as? CircuitCanvasNSView {
            circuit.leftSidebarInset = insets.left
            circuit.rightSidebarInset = insets.right
            circuit.bottomPanelInset = insets.bottom
            circuit.topPanelInset = insets.top
            circuit.leadingToolInset = leadingToolInset
        }

        let middle = insets.left + max(0, bounds.width - insets.left - insets.right) / 2
        var y = insets.top
        func place(_ view: NSView, _ size: NSSize) {
            view.frame = NSRect(x: (middle - size.width / 2).rounded(), y: y, width: size.width, height: size.height)
            y += size.height + 6
        }
        if let header {
            let left = insets.left + 8
            let width = max(0, bounds.width - insets.right - left - 8)
            fitHeader(width: width)
            header.frame = NSRect(x: left, y: y, width: width, height: PaneHeaderView.height)
            y += PaneHeaderView.height + 6
        }
        if !bar.isHidden {
            let left = insets.left + 8, right = bounds.width - insets.right - 8 - trailingPillInset
            pcbBar.fit(width: right - left)
            place(bar, pcbBar.fittingSize)
            bar.frame.origin.x = max(left, min(bar.frame.minX, right - bar.frame.width))
        }
        if !boardPanelGlass.isHidden {
            let width = min(PCBBoardPanelView.width, max(0, bounds.width - insets.left - insets.right - 16))
            boardPanelGlass.frame = NSRect(x: bounds.width - insets.right - width - 8, y: y, width: width, height: 200)
            boardPanelGlass.layoutSubtreeIfNeeded()
            let room = max(0, bounds.height - y - insets.bottom - 64)
            boardPanelGlass.frame.size.height = min(boardPanel.idealHeight, room, 420)
        }
        if let board = content as? PCBCanvasNSView {
            board.leftSidebarInset = insets.left
            board.rightSidebarInset = insets.right
            board.topInset = y
            board.needsLayout = true
        }
    }

    /// Drops the view names, then the title, when `width` cannot hold them.
    private func fitHeader(width: CGFloat) {
        // A pane without a size yet says nothing about the room there will be.
        guard let paneHeader, width > 0 else { return }
        let widths = headerWidths
        modePicker.showsTitles = widths.full <= width
        let showsTitle = widths.symbols <= width
        if paneHeader.showsTitle != showsTitle { paneHeader.showsTitle = showsTitle }
    }

    override func layout() {
        super.layout()
        layoutContent()
    }
}

enum PCBBarAction: CaseIterable {
    case autoRoute, updateFromCircuit, check, export, preview, arrange, fit

    var title: String {
        switch self {
        case .autoRoute: return "Auto-Route"
        case .updateFromCircuit: return "Update from Circuit"
        case .check: return "Check Board"
        case .export: return "Export for Manufacturing…"
        case .preview: return "3D"
        case .arrange: return "Arrange Parts"
        case .fit: return "Fit Board to Parts"
        }
    }

    var symbol: String {
        switch self {
        case .autoRoute: return "point.topleft.down.to.point.bottomright.curvepath"
        case .updateFromCircuit: return "arrow.triangle.2.circlepath"
        case .check: return "checkmark.circle"
        case .export: return "square.and.arrow.up"
        case .preview: return "cube"
        case .arrange: return "square.grid.2x2"
        case .fit: return "arrow.down.right.and.arrow.up.left"
        }
    }
}

/// Layer, what is left to route, and the board actions.
final class PCBOverlayBar: NSView {
    var onPickLayer: ((PCBCopperLayer) -> Void)?
    var onAction: ((PCBBarAction) -> Void)?

    private let layerPicker = GlassSegmentedControl([.init("Top"), .init("Bottom")], controlSize: .small)
    private let status = UI.label("", size: 11, color: .studioSecondary, digits: true)
    private var buttons: [PCBBarAction: ActionButton] = [:]
    private var isRouting = false
    private let column = NSStackView()
    private var leading = NSStackView()
    private var actions = NSStackView()
    private let overflow = UI.stack([], spacing: 8)
    private var arranged = Density.full
    /// How the bar fits: titled buttons, symbols alone, or symbols in one or two rows of their
    /// own. Nothing moves into a menu.
    private enum Density: CaseIterable { case full, symbols, stacked, wrapped }
    private var density = Density.full
    /// The width `density` was chosen for, until the status or a title changes.
    private var fittedWidth: CGFloat?

    init() {
        super.init(frame: .zero)
        layerPicker.onSelect = { [weak self] in self?.onPickLayer?($0 == 0 ? .frontCopper : .backCopper) }
        layerPicker.toolTip = "Copper layer (/). Switching while routing drops a via."

        for action in PCBBarAction.allCases {
            let button = ActionButton(action.title, symbol: action.symbol) { [weak self] in self?.onAction?(action) }
            button.controlSize = .small
            button.toolTip = action == .preview ? "3D Preview" : action.title
            button.setAccessibilityLabel(action.title)
            buttons[action] = button
        }

        leading = UI.stack([layerPicker, status], spacing: 8)
        actions = UI.stack(PCBBarAction.allCases.compactMap { buttons[$0] }, spacing: 8)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        column.setViews([UI.stack([leading, actions], spacing: 8)], in: .leading)
        UI.pin(column, to: self)
        relabel()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func relabel() {
        for (action, button) in buttons {
            let title = action == .autoRoute && isRouting ? "Cancel Routing" : action.title
            button.title = density == .full ? title : ""
            button.imagePosition = density == .full ? .imageLeading : .imageOnly
            button.toolTip = action == .preview ? "3D Preview" : title
            button.setAccessibilityLabel(title)
        }
        arrange()
        buttons[.autoRoute]?.image = SFGiantIconBridge.image(
            named: isRouting ? "stop.circle" : PCBBarAction.autoRoute.symbol
        )
    }

    /// One row, or the actions under the layer and status.
    private func arrange() {
        guard arranged != density else { return }
        arranged = density
        let shown = PCBBarAction.allCases.compactMap { buttons[$0] }
        let firstRow = density == .wrapped ? (shown.count + 1) / 2 : shown.count
        actions.setViews(Array(shown.prefix(firstRow)), in: .leading)
        overflow.setViews(Array(shown.dropFirst(firstRow)), in: .leading)
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch density {
        case .full, .symbols: column.setViews([UI.stack([leading, actions], spacing: 8)], in: .leading)
        case .stacked: column.setViews([leading, actions], in: .leading)
        case .wrapped: column.setViews([leading, actions, overflow], in: .leading)
        }
    }

    /// Leaves out as little as `width` allows.
    func fit(width: CGFloat) {
        guard width != fittedWidth else { return }
        fittedWidth = width
        for candidate in Density.allCases {
            if density != candidate {
                density = candidate
                relabel()
            }
            if fittingSize.width <= width { return }
        }
    }

    func update(layer: PCBCopperLayer, openConnections: Int, isRouting: Bool) {
        layerPicker.selectedSegment = layer == .frontCopper ? 0 : 1
        let text = isRouting ? "Routing…" : openConnections == 0 ? "All routed" : "\(openConnections) to route"
        if status.stringValue != text || self.isRouting != isRouting {
            status.stringValue = text
            self.isRouting = isRouting
            fittedWidth = nil
            relabel()
            superview?.superview?.needsLayout = true
        }
    }
}

@MainActor
extension CanvasViewMode {
    var symbolName: String {
        switch self {
        case .breadboard: return StudioTheme.breadboardSymbol
        case .schematic:  return "point.3.connected.trianglepath.dotted"
        case .pcb:        return "cpu"
        }
    }

    var explanation: String {
        switch self {
        case .breadboard: return "Breadboard: parts and wires as built on the bench"
        case .schematic:  return "Schematic: circuit symbols and their connections"
        case .pcb:        return "PCB: copper traces and footprints of the printed board"
        }
    }
}
