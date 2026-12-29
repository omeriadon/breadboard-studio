import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine

private enum MeterMode: String, CaseIterable {
    case dcVoltage = "DC V"
    case nodes = "Nodes"
    case resistance = "Ω"

    var accessibilityName: String {
        switch self {
        case .dcVoltage:  return "DC Voltage"
        case .nodes:      return "Differential and Node Info"
        case .resistance: return "Continuity and Resistance"
        }
    }
}

/// Floating benchtop meter. Readings are V(red) − V(black) from the live solver.
@MainActor
final class MultimeterHUDPanelView: FlippedView {
    private let viewModel: StudioViewModel
    private static let modeKey = "studio.meterMode"

    private var mode = UserDefaults.standard.string(forKey: modeKey).flatMap(MeterMode.init(rawValue:)) ?? .dcVoltage
    private var cancelMonitor: Any?

    private let modeControl = NSSegmentedControl()
    private let caption = UI.label("", size: 9.5, color: StudioTheme.lcdGreen.withAlphaComponent(0.65), mono: true)
    private let modeName = UI.label("", size: 8.5, weight: .semibold, color: StudioTheme.lcdGreen.withAlphaComponent(0.6))
    private let display = UI.label("– – –", size: 30, weight: .medium, color: StudioTheme.lcdGreen, mono: true)
    private let badge = UI.label("", size: 9, weight: .bold, mono: true)
    private let redNode = UI.label("", size: 11)
    private let redVolts = UI.label("", size: 11, digits: true)
    private let blackNode = UI.label("", size: 11)
    private let blackVolts = UI.label("", size: 11, digits: true)
    private var nodeRows: [NSView] = []
    private var redButton: ActionButton!
    private var blackButton: ActionButton!
    private var swapButton: ActionButton!
    private var clearButton: ActionButton!
    private var startButton: ActionButton!

    private var probes: MultimeterProbes { viewModel.multimeterProbes }

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        let close = ActionButton.icon("xmark", label: "Close Multimeter (⇧⌘M)", size: 10) { [weak viewModel] in
            viewModel?.setMultimeterVisible(false)
        }
        let header = UI.stack([
            UI.image("gauge.with.dots.needle.67percent", size: 12, color: .labelColor),
            UI.label("Multimeter", size: 12, weight: .semibold), UI.spacer(), close,
        ], spacing: 6)

        modeControl.segmentCount = MeterMode.allCases.count
        modeControl.trackingMode = .selectOne
        modeControl.controlSize = .small
        modeControl.segmentDistribution = .fillEqually
        for (index, item) in MeterMode.allCases.enumerated() {
            modeControl.setLabel(item.rawValue, forSegment: index)
            modeControl.setToolTip(item.accessibilityName, forSegment: index)
        }
        modeControl.target = self
        modeControl.action = #selector(modeChanged)

        display.alignment = .right
        caption.alignment = .right
        let screen = BoxView(fill: StudioTheme.scopeBackground, radius: StudioTheme.cardRadius)
        UI.pin(UI.column([UI.stack([modeName, UI.spacer(), badge]), display, caption], spacing: 2), to: screen,
               insets: NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8))

        func nodeRow(_ color: NSColor, _ node: NSTextField, _ volts: NSTextField) -> NSView {
            let dot = BoxView(fill: color, radius: 3)
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 6).isActive = true
            return UI.stack([dot, node, UI.spacer(), volts], spacing: 6)
        }
        nodeRows = [nodeRow(.systemRed, redNode, redVolts), nodeRow(.labelColor, blackNode, blackVolts)]

        redButton = ActionButton("Place Red (+)") { [weak viewModel] in viewModel?.toggleProbePlacement(.placingRed) }
        blackButton = ActionButton("Place Black (−)") { [weak viewModel] in viewModel?.toggleProbePlacement(.placingBlack) }
        redButton.image = dotImage(.systemRed)
        blackButton.image = dotImage(.black)
        for button in [redButton!, blackButton!] {
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.setButtonType(.pushOnPushOff)
        }
        swapButton = ActionButton("Swap", symbol: "arrow.left.arrow.right") { [weak viewModel] in viewModel?.swapProbes() }
        clearButton = ActionButton("Clear", symbol: "xmark") { [weak viewModel] in viewModel?.clearProbes() }
        startButton = ActionButton("Start Simulate", symbol: "play.fill") { [weak viewModel] in viewModel?.setSimulating(true) }
        for button in [redButton!, blackButton!, swapButton!, clearButton!, startButton!] {
            button.controlSize = .small
        }

        let probeRow = UI.stack([redButton, blackButton], spacing: 6)
        probeRow.distribution = .fillEqually
        let actionRow = UI.stack([swapButton, clearButton], spacing: 6)
        actionRow.distribution = .fillEqually

        let column = UI.column(
            [header, modeControl, screen] + nodeRows + [probeRow, actionRow, startButton],
            spacing: 8,
            insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        )
        column.detachesHiddenViews = true
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.widthAnchor.constraint(equalToConstant: 290),
        ])
        content = column
    }

    private var content: NSView?

    override var fittingSize: NSSize {
        NSSize(width: 290, height: content?.fittingSize.height ?? 0)
    }

    private func dotImage(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        stopWatching()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        watchForCancel()
    }

    /// The canvas drops an armed probe on Esc or right-click without reporting it; follow along.
    private func watchForCancel() {
        guard cancelMonitor == nil else { return }
        let viewModel = viewModel
        cancelMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .rightMouseDown]) { event in
            if event.type == .rightMouseDown || event.keyCode == 53 {
                // Deferred so the canvas sees the event while the probe is still armed.
                DispatchQueue.main.async {
                    if viewModel.multimeterProbes.placementMode != .none {
                        viewModel.multimeterProbes.placementMode = .none
                    }
                }
            }
            return event
        }
    }

    private func stopWatching() {
        cancelMonitor.map(NSEvent.removeMonitor)
        cancelMonitor = nil
    }

    @objc private func modeChanged() {
        mode = MeterMode.allCases[max(0, modeControl.selectedSegment)]
        UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
        update()
    }

    private func formatVolts(_ volts: Double) -> String {
        abs(volts) < 0.005 ? "0.00 V" : String(format: "%+.2f V", volts)
    }

    func update() {
        var circuit = MeterCircuit(document: viewModel.document)
        let red = probes.redEndpoint
        let black = probes.blackEndpoint
        let redV = red.flatMap { circuit.voltage(at: $0, in: viewModel.snapshot) }
        let blackV = black.flatMap { circuit.voltage(at: $0, in: viewModel.snapshot) }

        var reading = "– – –"
        var note = ""
        var tag: (String, NSColor)?

        if let red, let black {
            if viewModel.document.worldPosition(for: red) == nil || viewModel.document.worldPosition(for: black) == nil {
                note = "A probed part was removed"
            } else {
                switch mode {
                case .dcVoltage, .nodes:
                    if let a = redV, let b = blackV {
                        reading = formatVolts(a - b)
                        note = viewModel.isSimulating ? "V(red) − V(black)" : "DC operating point"
                    } else {
                        note = "Floating node: nothing connected"
                    }
                    if mode == .nodes, circuit.resistance(from: red, to: black) == 0 {
                        tag = ("SAME NET", .systemYellow)
                    }
                case .resistance:
                    if let ohms = circuit.resistance(from: red, to: black) {
                        if ohms < 1 {
                            reading = "SHORT"
                            tag = ("CONTINUITY", .systemGreen)
                        } else {
                            reading = EngineeringFormatter.format(ohms, unit: "Ω")
                        }
                    } else {
                        reading = "OPEN"
                        tag = ("OL", .systemOrange)
                    }
                    note = "Passive parts only"
                }
            }
        } else {
            note = "Place both probes"
        }

        modeControl.selectedSegment = MeterMode.allCases.firstIndex(of: mode) ?? 0
        modeName.stringValue = mode.accessibilityName.uppercased()
        display.stringValue = reading
        caption.stringValue = note
        badge.stringValue = tag?.0 ?? ""
        badge.textColor = tag?.1 ?? .clear

        for (label, volts, endpoint, value, name) in [
            (redNode, redVolts, red, redV, "Red"), (blackNode, blackVolts, black, blackV, "Black"),
        ] {
            label.stringValue = endpoint.map(viewModel.document.probeDescription) ?? "\(name) not placed"
            label.textColor = endpoint == nil ? .secondaryLabelColor : .labelColor
            volts.stringValue = value.map(formatVolts) ?? "–"
        }
        nodeRows.forEach { $0.isHidden = mode != .nodes }

        for (button, placement, endpoint) in [
            (redButton!, MultimeterProbePlacementMode.placingRed, red), (blackButton!, .placingBlack, black),
        ] {
            let armed = probes.placementMode == placement
            button.state = armed ? .on : .off
            button.bezelColor = armed ? StudioTheme.accent : nil
            button.toolTip = armed ? "Click a pin or hole…" : endpoint.map(viewModel.document.probeDescription) ?? "Not placed"
        }
        swapButton.isEnabled = red != nil || black != nil
        clearButton.isEnabled = swapButton.isEnabled
        startButton.isHidden = viewModel.isSimulating
        startButton.bezelColor = StudioTheme.accent
    }
}
