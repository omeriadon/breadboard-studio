import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine
import Combine

/// Hover readout, cursor hole, mode, total power.
@MainActor
final class StatusBarPanelView: FlippedView {
    private let viewModel: StudioViewModel
    private let message = UI.label("", size: 11, mono: true)
    private let cursor = UI.label("", size: 11, weight: .semibold, mono: true)
    private let dot = BoxView(fill: .studioSecondary, radius: 3)
    private let state = UI.label("", size: 10.5, weight: .semibold)
    private let power = UI.label("", size: 10.5, weight: .medium, color: .studioSecondary, mono: true)
    private var freeForm: ActionButton!
    /// Its width with the title.
    private var freeFormWidth: CGFloat = 0
    private var scale: ActionButton!
    private let position = UI.label("", size: 11, weight: .semibold, mono: true)
    private let routing = GlassSegmentedControl(
        WireRoutingMode.allCases.map { .init($0.title) }, controlSize: .small
    )
    /// Everything that is never cut short, Free-Form aside.
    private var fixedViews: [NSView] = []
    private var scalePopover: DocumentScalePopoverController?
    private var observers: Set<AnyCancellable> = []

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)

        freeForm = ActionButton("Free-Form", symbol: "square.dashed") { [weak viewModel] in
            guard let viewModel else { return }
            viewModel.setSetting(\.allowFreeFormPlacement, !viewModel.settings.allowFreeFormPlacement)
        }
        freeForm.bezelStyle = .accessoryBarAction
        freeForm.controlSize = .small
        freeForm.setButtonType(.pushOnPushOff)
        freeForm.toolTip = "Allow Free-Form Placement"
        freeForm.setAccessibilityLabel("Free-Form")
        freeForm.setContentCompressionResistancePriority(.required, for: .horizontal)
        freeFormWidth = freeForm.fittingSize.width

        scale = ActionButton("", symbol: nil) { [weak self] in self?.showScalePopover() }
        scale.bezelStyle = .accessoryBarAction
        scale.controlSize = .small
        scale.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        scale.toolTip = "Scale and Units"
        scale.setContentCompressionResistancePriority(.required, for: .horizontal)

        routing.toolTip = "Wire Routing"
        routing.setAccessibilityLabel("Wire Routing")
        routing.setContentCompressionResistancePriority(.required, for: .horizontal)
        routing.onSelect = { [weak viewModel] index in
            viewModel?.setSetting(\.wireRoutingMode, WireRoutingMode.allCases[index])
        }

        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 6).isActive = true

        message.lineBreakMode = .byTruncatingMiddle
        for label in [cursor, position, state, power] {
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let modeGroup = UI.stack([dot, state], spacing: 5)
        modeGroup.setHuggingPriority(.required, for: .horizontal)
        fixedViews = [cursor, position, scale, routing, modeGroup, power]
        let row = UI.stack([message, UI.spacer(), cursor, position, scale, routing, freeForm, modeGroup, power], spacing: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        // The grid's spacing on screen changes with the zoom, not only with the document.
        viewModel.canvasController.$zoomPercentage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateScale() }
            .store(in: &observers)
    }

    /// Free-Form keeps only its symbol where its title would be cut short.
    override func layout() {
        let needed = fixedViews.filter { !$0.isHidden }.reduce(30 + freeFormWidth + 24) {
            $0 + $1.fittingSize.width + 12
        }
        let title = needed > bounds.width ? "" : "Free-Form"
        if freeForm.title != title {
            freeForm.title = title
            freeForm.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        super.layout()
    }

    private func updateScale() {
        let settings = viewModel.settings
        // The board layout has no grid lines of its own.
        scale.isHidden = viewModel.canvasController.pcbView != nil
        let step = CanvasGrid.visibleStep(
            style: settings.gridStyle,
            zoom: CGFloat(viewModel.canvasController.zoomPercentage) / 100,
            majorInterval: settings.majorGridInterval
        )
        let title = "Grid \(viewModel.document.resolvedUnits.format(squares: Double(step)))"
        if scale.title != title { scale.title = title }
    }

    private func showScalePopover() {
        let popover = DocumentScalePopoverController(viewModel: viewModel)
        scalePopover = popover
        popover.show(relativeTo: scale)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The hover readout and cursor location alone, cheap enough for every mouse move.
    func updateStatusText() {
        let name = viewModel.currentFileURL?.lastPathComponent ?? "Unsaved Circuit"
        message.stringValue = viewModel.hoveredStatus ?? (viewModel.hasUnsavedChanges ? "\(name) — Edited" : name)
        message.textColor = viewModel.hoveredStatus == nil ? .studioSecondary : .labelColor
        cursor.stringValue = viewModel.cursorLocationText ?? ""
        position.stringValue = viewModel.cursorPositionText ?? ""
        position.isHidden = viewModel.cursorPositionText == nil
        // Over a tie point the hover status repeats the cursor location; show it once.
        let plain = { (text: String) in text.filter { $0.isLetter || $0.isNumber } }
        cursor.isHidden = viewModel.cursorLocationText.map { location in
            viewModel.hoveredStatus.map { plain($0) == plain(location) } ?? false
        } ?? true
    }

    func update() {
        updateStatusText()
        updateScale()
        routing.selectedSegment = WireRoutingMode.allCases.firstIndex(of: viewModel.settings.wireRoutingMode) ?? 0

        let color: NSColor
        if !viewModel.isSimulating {
            state.stringValue = "Editing"
            color = .studioSecondary
        } else if viewModel.isPaused {
            state.stringValue = viewModel.snapshot.time == 0 ? "Ready" : "Paused"
            color = .systemOrange
        } else {
            state.stringValue = "Simulating"
            color = StudioTheme.accent
        }
        state.textColor = color
        dot.fill = color

        let allowed = viewModel.settings.allowFreeFormPlacement
        freeForm.state = allowed ? .on : .off
        freeForm.contentTintColor = allowed ? StudioTheme.accent : .studioSecondary

        let snapshot = viewModel.snapshot
        power.stringValue = "P = \(EngineeringFormatter.format(snapshot.totalPowerWatts, unit: "W"))"
        needsLayout = true
    }
}
