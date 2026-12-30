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
        guard panes.count == 2 else {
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
    var onPickMode: ((CanvasViewMode) -> Void)?
    var onClose: (() -> Void)?

    private let modePicker = NSSegmentedControl(
        labels: CanvasViewMode.allCases.map(\.displayName), trackingMode: .selectOne, target: nil, action: nil
    )
    private var header: (any GlassSurface)?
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
        bar = StudioTheme.glass(pcbBar, radius: 10)
        super.init(frame: .zero)
        if isSecondary {
            modePicker.target = self
            modePicker.action = #selector(pickMode)
            modePicker.controlSize = .small
            let close = ActionButton.icon("xmark", label: "Close Split View", size: 10) { [weak self] in self?.onClose?() }
            let row = UI.stack([modePicker, close], spacing: 6, insets: NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6))
            let glass = StudioTheme.glass(row, radius: 10)
            header = glass
            addSubview(glass)
        }
        bar.isHidden = true
        addSubview(bar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setMode(_ mode: CanvasViewMode) {
        modePicker.selectedSegment = CanvasViewMode.allCases.firstIndex(of: mode) ?? 0
        if bar.isHidden == (mode == .pcb) {
            bar.isHidden = mode != .pcb
            layoutContent()
        }
    }

    func setInsets(left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) {
        insets = (left, right, top, bottom)
    }

    func layoutContent() {
        content?.frame = bounds
        if let circuit = content as? CircuitCanvasNSView {
            circuit.leftSidebarInset = insets.left
            circuit.rightSidebarInset = insets.right
            circuit.bottomPanelInset = insets.bottom
        }

        let middle = insets.left + max(0, bounds.width - insets.left - insets.right) / 2
        var y = insets.top
        func place(_ view: NSView, _ size: NSSize) {
            view.frame = NSRect(x: (middle - size.width / 2).rounded(), y: y, width: size.width, height: size.height)
            y += size.height + 6
        }
        if let header {
            place(header, header.contentView?.fittingSize ?? .zero)
        }
        if !bar.isHidden {
            place(bar, pcbBar.fittingSize)
        }
        if let board = content as? PCBCanvasNSView {
            board.leftSidebarInset = insets.left
            board.rightSidebarInset = insets.right
            board.topInset = y
            board.needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        layoutContent()
    }

    @objc private func pickMode() {
        onPickMode?(CanvasViewMode.allCases[modePicker.selectedSegment])
    }
}

/// Layer, routing progress and the way to sync, check, export and preview the board.
final class PCBOverlayBar: NSView {
    var onPickLayer: ((PCBCopperLayer) -> Void)?
    var onSync: (() -> Void)?
    var onPreview: (() -> Void)?

    private let layerPicker = NSSegmentedControl(labels: ["Top", "Bottom"], trackingMode: .selectOne, target: nil, action: nil)
    private let status = UI.label("", size: 11, color: .secondaryLabelColor, digits: true)

    init() {
        super.init(frame: .zero)
        layerPicker.target = self
        layerPicker.action = #selector(pickLayer)
        layerPicker.controlSize = .small
        layerPicker.toolTip = "Copper layer (/). Switching while routing drops a via."
        let sync = ActionButton("Sync / DRC / Gerber…", symbol: "arrow.triangle.2.circlepath") { [weak self] in self?.onSync?() }
        sync.controlSize = .small
        let preview = ActionButton("3D", symbol: "cube") { [weak self] in self?.onPreview?() }
        preview.controlSize = .small
        preview.toolTip = "3D PCB Preview"
        UI.pin(
            UI.stack([layerPicker, status, sync, preview], spacing: 8, insets: NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)),
            to: self
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(layer: PCBCopperLayer, openConnections: Int, completion: Double) {
        layerPicker.selectedSegment = layer == .frontCopper ? 0 : 1
        let text = openConnections == 0
            ? "All routed"
            : String(format: "%.0f%% routed · %d airwire%@", completion, openConnections, openConnections == 1 ? "" : "s")
        if status.stringValue != text {
            status.stringValue = text
            superview?.superview?.needsLayout = true
        }
    }

    @objc private func pickLayer() {
        onPickLayer?(layerPicker.selectedSegment == 0 ? .frontCopper : .backCopper)
    }
}
