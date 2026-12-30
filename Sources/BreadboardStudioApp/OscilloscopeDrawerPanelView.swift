import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine

/// Collapsible bottom drawer: the lab scope with channel cards, or the diagnostics table.
@MainActor
final class OscilloscopeDrawerPanelView: FlippedView, NSTableViewDataSource, NSTableViewDelegate {
    private let viewModel: StudioViewModel
    private let tabs = NSSegmentedControl()
    private let time = UI.label("", size: 11, weight: .medium, color: .secondaryLabelColor, mono: true)
    private var clearButton: ActionButton!

    private let plot = ScopePlotView()
    private let cards = UI.stack([], .vertical, spacing: 8, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
    private var scopeBody: NSView!
    private var emptyScope: NSView!
    private let table = NSTableView()
    private var tableScroll: NSScrollView!
    private let allClear = UI.stack([
        UI.image("checkmark.circle.fill", size: 15, color: .systemGreen),
        UI.label("No circuit warnings or errors", size: 12.5, weight: .semibold, color: .secondaryLabelColor),
    ], spacing: StudioMetrics.spaceSM)

    private var channelViews: [UUID: ChannelCardView] = [:]
    private var cardKey = ""
    private var diagnostics: [SimulationDiagnostic] = []

    private var probes: [ComponentInstance] {
        viewModel.document.components.filter { $0.typeID == "oscilloscope_probe" }
    }

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)
        buildHeader()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func buildHeader() {
        tabs.segmentCount = 2
        tabs.trackingMode = .selectOne
        tabs.controlSize = .small
        tabs.setLabel("Oscilloscope", forSegment: 0)
        tabs.setWidth(120, forSegment: 0)
        tabs.setWidth(130, forSegment: 1)
        tabs.target = self
        tabs.action = #selector(tabChanged)

        clearButton = ActionButton("Clear", symbol: "arrow.counterclockwise") { [weak viewModel] in
            viewModel?.clearOscilloscope()
        }
        clearButton.controlSize = .small
        let close = ActionButton.icon("xmark", label: "Close Drawer", size: 10) { [weak viewModel] in
            viewModel?.showOscilloscopeDrawer = false
        }
        let header = UI.stack([tabs, time, UI.spacer(), clearButton, close], spacing: 10,
                              insets: NSEdgeInsets(top: 0, left: StudioMetrics.panelHorizontal, bottom: 0, right: StudioMetrics.spaceMD))
        header.heightAnchor.constraint(equalToConstant: StudioMetrics.drawerHeaderHeight).isActive = true

        // Scope with probes.
        let cardScroll = UI.scroll(cards)
        cardScroll.widthAnchor.constraint(equalToConstant: 190).isActive = true
        plot.translatesAutoresizingMaskIntoConstraints = false
        let scope = UI.stack([plot, cardScroll], spacing: 0, alignment: .height)
        scopeBody = scope

        // Scope without probes.
        let add = ActionButton("Add Oscilloscope Probe", symbol: "plus") { [weak viewModel] in
            viewModel?.addComponent(typeID: "oscilloscope_probe")
        }
        let empty = UI.stack([
            UI.image(StudioTheme.oscilloscopeSymbol, size: 26),
            fullWidthLabel("No oscilloscope probes placed yet", size: 13, weight: .semibold),
            fullWidthLabel("Add an Oscilloscope Probe and wire it to any node to plot live waveforms.", size: 11.5, color: .secondaryLabelColor),
            add,
        ], .vertical, spacing: 8, alignment: .centerX)
        emptyScope = centred(empty)

        // Diagnostics table.
        let severity = NSTableColumn(identifier: .init("severity"))
        severity.width = 24
        let message = NSTableColumn(identifier: .init("message"))
        message.resizingMask = .autoresizingMask
        table.addTableColumn(severity)
        table.addTableColumn(message)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .inset
        table.rowHeight = 24
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        tableScroll = NSScrollView()
        tableScroll.documentView = table
        tableScroll.drawsBackground = false
        tableScroll.hasVerticalScroller = true
        tableScroll.autohidesScrollers = true

        let content = NSView()
        for view in [scopeBody!, emptyScope!, tableScroll!] {
            UI.pin(view, to: content)
        }
        UI.pin(centred(allClear), to: content)
        content.setContentHuggingPriority(.init(1), for: .vertical)

        UI.pin(UI.column([header, UI.divider(), content], spacing: 0), to: self)
    }

    /// A label that keeps its full text, truncating only when the drawer itself is too narrow.
    private func fullWidthLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let label = UI.label(text, size: size, weight: weight, color: color)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return label
    }

    private func centred(_ view: NSView) -> NSView {
        let container = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            view.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -24),
        ])
        return container
    }

    func update() {
        let snapshot = viewModel.snapshot
        let onScope = viewModel.drawerTab == .oscilloscope
        let probes = probes

        tabs.selectedSegment = onScope ? 0 : 1
        tabs.setLabel("Diagnostics (\(snapshot.diagnostics.count))", forSegment: 1)
        time.stringValue = String(format: "t = %.2f s", snapshot.time)
        time.isHidden = !onScope
        clearButton.isHidden = !onScope
        scopeBody.isHidden = !onScope || probes.isEmpty
        emptyScope.isHidden = !onScope || !probes.isEmpty
        tableScroll.isHidden = onScope || snapshot.diagnostics.isEmpty
        allClear.superview?.isHidden = onScope || !snapshot.diagnostics.isEmpty

        if diagnostics != snapshot.diagnostics {
            diagnostics = snapshot.diagnostics
            table.reloadData()
        }
        guard onScope else { return }

        let key = probes.map { "\($0.id)\($0.label)\($0.stringProperty("channelColor", default: "Blue"))" }.joined()
        if key != cardKey {
            cardKey = key
            rebuildCards(probes)
        }
        for probe in probes {
            let values = snapshot.oscilloscopeHistory.compactMap { $0.values[probe.id] }
            let current = values.last ?? snapshot.componentTelemetry[probe.id]?.voltageDrop ?? 0
            channelViews[probe.id]?.show(current: current, min: values.min() ?? current, max: values.max() ?? current)
        }
        plot.show(probes: probes, samples: snapshot.oscilloscopeHistory)
    }

    private func rebuildCards(_ probes: [ComponentInstance]) {
        cards.arrangedSubviews.forEach { $0.removeFromSuperview() }
        channelViews = [:]
        for probe in probes {
            let color = StudioTheme.channelColor(named: probe.stringProperty("channelColor", default: "Blue"))
            let card = ChannelCardView(label: probe.label, color: color)
            card.onClick = { [weak viewModel] in
                viewModel?.selection = CanvasSelection(componentIDs: [probe.id])
            }
            channelViews[probe.id] = card
            cards.addArrangedSubview(card)
            UI.fill(card, in: cards)
        }
        let add = ActionButton("Add Probe", symbol: "plus") { [weak viewModel] in
            viewModel?.addComponent(typeID: "oscilloscope_probe")
        }
        add.controlSize = .small
        cards.addArrangedSubview(add)
        UI.fill(add, in: cards)
    }

    @objc private func tabChanged() {
        viewModel.drawerTab = tabs.selectedSegment == 0 ? .oscilloscope : .diagnostics
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { diagnostics.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard diagnostics.indices.contains(row) else { return nil }
        let item = diagnostics[row]
        if column?.identifier.rawValue == "severity" {
            return UI.image(StudioTheme.diagnosticSymbol(item.severity), size: 13, color: StudioTheme.diagnosticColor(item.severity))
        }
        let text = UI.label(item.message, size: 12)
        text.toolTip = item.componentID == nil ? item.message : "\(item.message)\nClick to select the part."
        return text
    }

    @objc private func rowClicked() {
        guard diagnostics.indices.contains(table.clickedRow), let id = diagnostics[table.clickedRow].componentID else { return }
        viewModel.selection = CanvasSelection(componentIDs: [id])
    }
}

private final class ChannelCardView: HoverRowView {
    private let color: NSColor
    private let value = UI.label("", size: 12, weight: .bold, mono: true)
    private let low = UI.label("", size: 9.5, color: .secondaryLabelColor, mono: true)
    private let high = UI.label("", size: 9.5, color: .secondaryLabelColor, mono: true)

    init(label: String, color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        value.textColor = color
        let dot = BoxView(fill: color, radius: 4)
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let top = UI.stack([dot, UI.label(label, size: 11.5, weight: .bold, mono: true), UI.spacer(), value], spacing: 6)
        let bottom = UI.stack([low, UI.spacer(), high])
        UI.pin(UI.column([top, bottom], spacing: 4), to: self, insets: NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8))
        setAccessibilityLabel("Select probe \(label)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(current: Double, min: Double, max: Double) {
        value.stringValue = EngineeringFormatter.format(current, unit: "V")
        low.stringValue = String(format: "Min %.2fV", min)
        high.stringValue = String(format: "Max %.2fV", max)
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: StudioTheme.controlRadius, yRadius: StudioTheme.controlRadius)
        color.withAlphaComponent(isHovered ? 0.18 : 0.10).setFill()
        path.fill()
        color.withAlphaComponent(0.32).setStroke()
        path.stroke()
    }
}

/// Lab graticule with one glowing trace per probe.
private final class ScopePlotView: FlippedView {
    private var probes: [ComponentInstance] = []
    private var samples: [OscilloscopeSample] = []

    func show(probes: [ComponentInstance], samples: [OscilloscopeSample]) {
        self.probes = probes
        self.samples = samples
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        StudioTheme.scopeBackground.setFill()
        bounds.fill()

        let padLeft: CGFloat = 46
        let plot = NSRect(
            x: padLeft, y: 12,
            width: max(10, bounds.width - padLeft - 12),
            height: max(10, bounds.height - 30)
        )

        // Vertical voltage range.
        var minV = 0.0
        var maxV = 5.0
        let values = samples.flatMap { sample in probes.compactMap { sample.values[$0.id] } }
        if let low = values.min(), let high = values.max() {
            let span = max(1.0, high - low)
            minV = min(0.0, low - span * 0.15)
            maxV = max(5.0, high + span * 0.15)
            if high - low > 0.5 && low > 0.5 { minV = low - span * 0.2 }
        }
        let range = max(0.5, maxV - minV)

        // Graticule: 10 × 4 divisions.
        let columns = 10, rows = 4
        let grid = NSBezierPath()
        for column in 0...columns {
            let x = plot.minX + plot.width * CGFloat(column) / CGFloat(columns)
            grid.move(to: NSPoint(x: x, y: plot.minY))
            grid.line(to: NSPoint(x: x, y: plot.maxY))
        }
        for row in 0...rows {
            let y = plot.minY + plot.height * CGFloat(row) / CGFloat(rows)
            grid.move(to: NSPoint(x: plot.minX, y: y))
            grid.line(to: NSPoint(x: plot.maxX, y: y))
        }
        grid.lineWidth = 0.75
        StudioTheme.scopeGridMinor.setStroke()
        grid.stroke()
        StudioTheme.scopeGridMajor.setStroke()
        NSBezierPath(rect: plot).stroke()

        if minV <= 0 && maxV >= 0 {
            let y = plot.maxY - CGFloat((0 - minV) / range) * plot.height
            let zero = NSBezierPath()
            zero.move(to: NSPoint(x: plot.minX, y: y))
            zero.line(to: NSPoint(x: plot.maxX, y: y))
            zero.setLineDash([4, 4], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.22).setStroke()
            zero.stroke()
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.55),
        ]
        for row in 0...rows {
            let fraction = CGFloat(row) / CGFloat(rows)
            let text = String(format: "%.1fV", maxV - Double(fraction) * range) as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: padLeft - 6 - size.width, y: plot.minY + plot.height * fraction - size.height / 2),
                      withAttributes: attributes)
        }

        guard samples.count >= 2 else { return }
        for probe in probes {
            let color = StudioTheme.channelColor(named: probe.stringProperty("channelColor", default: "Blue"))
            let trace = NSBezierPath()
            for (index, sample) in samples.enumerated() {
                guard let volts = sample.values[probe.id] else { continue }
                let x = plot.minX + plot.width * CGFloat(index) / CGFloat(samples.count - 1)
                let normal = max(0, min(1, (volts - minV) / range))
                let point = NSPoint(x: x, y: plot.maxY - CGFloat(normal) * plot.height)
                if trace.isEmpty { trace.move(to: point) } else { trace.line(to: point) }
            }
            trace.lineCapStyle = .round
            trace.lineJoinStyle = .round
            trace.lineWidth = 4.5
            color.withAlphaComponent(0.28).setStroke()
            trace.stroke()
            trace.lineWidth = 2
            color.setStroke()
            trace.stroke()
        }
    }
}
