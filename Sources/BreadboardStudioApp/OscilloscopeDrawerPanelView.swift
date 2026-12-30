import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine

/// Collapsible bottom drawer of instruments: the lab scope with channel cards, or the logic analyzer.
@MainActor
final class OscilloscopeDrawerPanelView: FlippedView {
    private let viewModel: StudioViewModel
    private let tabs = NSSegmentedControl()
    private let time = UI.label("", size: 11, weight: .medium, color: .secondaryLabelColor, mono: true)
    private var clearButton: ActionButton!

    private let plot = ScopePlotView()
    private let cards = UI.stack([], .vertical, spacing: 8, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
    private var scopeBody: NSView!
    private var emptyScope: NSView!
    private var logic: LogicAnalyzerPanelView!

    // Trigger, cursor and statistics state.
    private let triggerModes = NSSegmentedControl()
    private let triggerSource = NSPopUpButton()
    private var triggerSlider: ActionSlider!
    private let triggerReadout = UI.label("", size: 10.5, weight: .medium, color: .secondaryLabelColor, mono: true)
    private var cursorButton: ActionButton!
    private var statsButton: ActionButton!
    private var triggerEdge: TriggerEdge?
    private var triggerChannel: UUID?
    /// `nil` follows the midpoint of the trigger channel.
    private var triggerLevel: Double?
    private var triggerSourceKey = ""
    private var activeChannel: UUID?
    private var shownTraces: [ScopeTrace] = []
    private let statsPopover = NSPopover()
    private let statsContent = UI.stack([], .vertical, spacing: 3, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
    private var statsChannel: UUID?

    private var channelViews: [UUID: ChannelCardView] = [:]
    private var cardKey = ""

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
        tabs.setLabel("Logic Analyzer", forSegment: 1)
        tabs.setWidth(105, forSegment: 0)
        tabs.setWidth(115, forSegment: 1)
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
        let screen = UI.stack([plot, cardScroll], spacing: 0, alignment: .height)
        screen.setContentHuggingPriority(.init(1), for: .vertical)
        scopeBody = UI.column([buildTriggerBar(), screen], spacing: 0)

        // Scope without probes.
        let add = ActionButton("Add Oscilloscope Probe", symbol: "plus") { [weak viewModel] in
            viewModel?.addComponent(typeID: "oscilloscope_probe")
        }
        let empty = UI.stack([
            UI.image(StudioTheme.oscilloscopeSymbol, size: 26),
            fullWidthLabel("Nothing probed yet", size: 13, weight: .semibold),
            fullWidthLabel("While simulating, ⌥-click a wire or pin (or use the Probe tool, P), or add an Oscilloscope Probe.", size: 11.5, color: .secondaryLabelColor),
            add,
        ], .vertical, spacing: 8, alignment: .centerX)
        emptyScope = centred(empty)

        let content = NSView()
        logic = LogicAnalyzerPanelView(viewModel: viewModel)
        for view in [scopeBody!, emptyScope!, logic!] {
            UI.pin(view, to: content)
        }
        content.setContentHuggingPriority(.init(1), for: .vertical)

        UI.pin(UI.column([header, UI.divider(), content], spacing: 0), to: self)
    }

    private func buildTriggerBar() -> NSView {
        triggerModes.segmentCount = 3
        triggerModes.trackingMode = .selectOne
        triggerModes.controlSize = .small
        for (index, title) in ["Off", "↗", "↘"].enumerated() {
            triggerModes.setLabel(title, forSegment: index)
            triggerModes.setWidth(index == 0 ? 36 : 28, forSegment: index)
        }
        triggerModes.selectedSegment = 0
        triggerModes.toolTip = "Trigger: off, rising edge or falling edge"
        triggerModes.setAccessibilityLabel("Trigger edge")
        triggerModes.target = self
        triggerModes.action = #selector(triggerModeChanged)

        triggerSource.controlSize = .small
        triggerSource.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        triggerSource.setAccessibilityLabel("Trigger channel")
        triggerSource.target = self
        triggerSource.action = #selector(triggerSourceChanged)
        triggerSource.translatesAutoresizingMaskIntoConstraints = false
        triggerSource.widthAnchor.constraint(lessThanOrEqualToConstant: 130).isActive = true
        triggerSource.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        triggerSlider = ActionSlider(value: 0.5, range: 0...1) { [weak self] position in
            guard let self, let trace = triggerTrace(in: shownTraces),
                  let stats = OscilloscopeMath.stats(trace.samples) else { return }
            triggerLevel = stats.minimum + position * stats.peakToPeak
            update()
        }
        triggerSlider.translatesAutoresizingMaskIntoConstraints = false
        triggerSlider.widthAnchor.constraint(equalToConstant: 90).isActive = true
        triggerSlider.setAccessibilityLabel("Trigger level")

        cursorButton = ActionButton("Cursors", symbol: "ruler") { [weak self] in
            guard let self else { return }
            plot.showsCursors = cursorButton.state == .on
            update()
        }
        cursorButton.setButtonType(.pushOnPushOff)
        cursorButton.controlSize = .small
        cursorButton.toolTip = "Two draggable time cursors"
        statsButton = ActionButton("Stats", symbol: "info.circle") { [weak self] in
            guard let self, let id = activeChannel else { return }
            showStats(for: id, from: statsButton)
        }
        statsButton.controlSize = .small
        statsButton.toolTip = "Statistics of the selected channel (or ⌘-click a channel)"

        let controller = NSViewController()
        controller.view = statsContent
        statsPopover.contentViewController = controller
        statsPopover.behavior = .transient

        let bar = UI.stack([triggerModes, triggerSource, triggerSlider, triggerReadout, UI.spacer(), cursorButton, statsButton],
                           spacing: 8, insets: NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10))
        bar.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return bar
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

    private func traces() -> [ScopeTrace] {
        let snapshot = viewModel.snapshot
        var result = probes.map { probe in
            let samples = snapshot.oscilloscopeHistory.compactMap { sample in
                sample.values[probe.id].map { ProbeSample(time: sample.time, value: $0) }
            }
            return ScopeTrace(
                id: probe.id,
                title: probe.label,
                color: StudioTheme.channelColor(named: probe.stringProperty("channelColor", default: "Blue")),
                unit: "V",
                samples: samples,
                current: samples.last?.value ?? snapshot.componentTelemetry[probe.id]?.voltageDrop,
                isDirect: false
            )
        }
        result += viewModel.probeRecorder.channels.map { channel in
            ScopeTrace(
                id: channel.id,
                title: channel.quantity.title(in: viewModel.document),
                color: StudioTheme.channelColor(named: channel.colorName),
                unit: channel.quantity.unit,
                samples: channel.samples,
                current: channel.samples.last?.value,
                isDirect: true
            )
        }
        return result
    }

    func update() {
        let snapshot = viewModel.snapshot
        let onScope = viewModel.drawerTab == .oscilloscope

        tabs.selectedSegment = onScope ? 0 : 1
        time.stringValue = String(format: "t = %.2f s", snapshot.time)
        time.isHidden = !onScope
        clearButton.isHidden = !onScope
        logic.isHidden = onScope
        guard onScope else {
            scopeBody.isHidden = true
            emptyScope.isHidden = true
            statsPopover.performClose(nil)
            logic.update()
            return
        }

        let traces = traces()
        shownTraces = traces
        scopeBody.isHidden = traces.isEmpty
        emptyScope.isHidden = !traces.isEmpty
        if !traces.contains(where: { $0.id == activeChannel }) { activeChannel = traces.first?.id }

        let key = traces.map { "\($0.id)\($0.title)\($0.color)" }.joined()
        if key != cardKey {
            cardKey = key
            rebuildCards(traces)
        }
        for trace in traces {
            let values = trace.samples.map(\.value)
            channelViews[trace.id]?.show(current: trace.current, min: values.min(), max: values.max())
            channelViews[trace.id]?.isSelected = trace.id == activeChannel
        }
        plot.show(traces, trigger: updateTrigger(traces), active: activeChannel)
        if statsPopover.isShown { fillStats() }
    }

    private func triggerTrace(in traces: [ScopeTrace]) -> ScopeTrace? {
        traces.first { $0.id == triggerChannel } ?? traces.first
    }

    /// Refreshes the trigger bar and returns what the plot should lock on, if triggering.
    private func updateTrigger(_ traces: [ScopeTrace]) -> ScopeTrigger? {
        let key = traces.map { "\($0.id)\($0.title)" }.joined()
        if key != triggerSourceKey {
            triggerSourceKey = key
            triggerSource.removeAllItems()
            // Added to the menu directly so equal titles are not merged.
            for trace in traces {
                triggerSource.menu?.addItem(NSMenuItem(title: trace.title, action: nil, keyEquivalent: ""))
            }
        }
        let source = triggerTrace(in: traces)
        triggerSource.selectItem(at: traces.firstIndex { $0.id == source?.id } ?? -1)

        let enabled = triggerEdge != nil
        triggerSource.isEnabled = enabled
        triggerSlider.isEnabled = enabled
        guard let edge = triggerEdge, let source, let stats = OscilloscopeMath.stats(source.samples) else {
            triggerReadout.stringValue = ""
            return nil
        }
        let level = triggerLevel ?? (stats.minimum + stats.maximum) / 2
        if !triggerSlider.isTracking, stats.peakToPeak > 0 {
            triggerSlider.doubleValue = (level - stats.minimum) / stats.peakToPeak
        }
        // Half the buffer, so there is always room to line an edge up.
        let span = (source.samples.last?.time ?? 0) - (source.samples.first?.time ?? 0)
        let window = OscilloscopeMath.triggerWindow(in: source.samples, level: level, edge: edge, width: span / 2)
        triggerReadout.stringValue = EngineeringFormatter.format(level, unit: source.unit) + (window == nil ? "  Auto" : "  Trig'd")
        return ScopeTrigger(channel: source.id, level: level, window: window)
    }

    @objc private func triggerModeChanged() {
        triggerEdge = [nil, .rising, .falling][max(0, triggerModes.selectedSegment)]
        update()
    }

    @objc private func triggerSourceChanged() {
        guard shownTraces.indices.contains(triggerSource.indexOfSelectedItem) else { return }
        triggerChannel = shownTraces[triggerSource.indexOfSelectedItem].id
        triggerLevel = nil
        update()
    }

    // MARK: - Trace statistics

    private func showStats(for id: UUID, from view: NSView) {
        activeChannel = id
        statsChannel = id
        update()
        fillStats()
        statsPopover.show(relativeTo: view.bounds, of: view, preferredEdge: view is ActionButton ? .minY : .minX)
    }

    private func fillStats() {
        statsContent.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let trace = shownTraces.first(where: { $0.id == statsChannel }) else {
            statsPopover.performClose(nil)
            return
        }
        statsContent.addArrangedSubview(UI.label(trace.title, size: 12, weight: .bold, color: trace.color, mono: true))
        let stats = OscilloscopeMath.stats(trace.samples)
        func value(_ number: Double?, _ unit: String) -> String {
            number.map { EngineeringFormatter.format($0, unit: unit) } ?? "—"
        }
        let rows = [
            ("Avg", value(stats?.average, trace.unit)),
            ("RMS", value(stats?.rms, trace.unit)),
            ("Min", value(stats?.minimum, trace.unit)),
            ("Max", value(stats?.maximum, trace.unit)),
            ("Vpp", value(stats?.peakToPeak, trace.unit)),
            ("Frequency", value(stats?.frequencyHz, "Hz")),
            ("Duty Cycle", stats?.dutyCycle.map { String(format: "%.1f%%", $0 * 100) } ?? "—"),
        ]
        for (name, text) in rows {
            let title = UI.label(name, size: 11, color: .secondaryLabelColor)
            title.translatesAutoresizingMaskIntoConstraints = false
            title.widthAnchor.constraint(equalToConstant: 72).isActive = true
            let number = UI.label(text, size: 11.5, weight: .semibold, mono: true)
            number.translatesAutoresizingMaskIntoConstraints = false
            number.widthAnchor.constraint(equalToConstant: 92).isActive = true
            statsContent.addArrangedSubview(UI.stack([title, number], spacing: 8))
        }
        statsContent.layoutSubtreeIfNeeded()
        statsPopover.contentSize = statsContent.fittingSize
    }

    private func rebuildCards(_ traces: [ScopeTrace]) {
        cards.arrangedSubviews.forEach { $0.removeFromSuperview() }
        channelViews = [:]
        for trace in traces {
            let card = ChannelCardView(label: trace.title, color: trace.color, unit: trace.unit) { [weak viewModel] in
                if trace.isDirect {
                    viewModel?.removeProbeChannel(id: trace.id)
                } else {
                    // A placed probe is a part; removing its channel removes it (undoable).
                    viewModel?.selection = CanvasSelection(componentIDs: [trace.id])
                    viewModel?.deleteSelected()
                }
            }
            card.onClick = { [weak self, weak card] in
                guard let self, let card else { return }
                if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                    showStats(for: trace.id, from: card)
                    return
                }
                activeChannel = trace.id
                if !trace.isDirect {
                    viewModel.selection = CanvasSelection(componentIDs: [trace.id])
                }
                update()
            }
            channelViews[trace.id] = card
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
        viewModel.drawerTab = tabs.selectedSegment == 0 ? .oscilloscope : .logicAnalyzer
    }

}

private struct ScopeTrace {
    let id: UUID
    let title: String
    let color: NSColor
    let unit: String
    let samples: [ProbeSample]
    let current: Double?
    let isDirect: Bool
}

private struct ScopeTrigger {
    let channel: UUID
    let level: Double
    /// `nil` while no edge qualifies; the trace then free-runs.
    let window: TriggerWindow?
}

private final class ChannelCardView: HoverRowView {
    private let color: NSColor
    private let unit: String
    private let value = UI.label("", size: 12, weight: .bold, mono: true)
    private let low = UI.label("", size: 9.5, color: .secondaryLabelColor, mono: true)
    private let high = UI.label("", size: 9.5, color: .secondaryLabelColor, mono: true)

    init(label: String, color: NSColor, unit: String, onRemove: @escaping () -> Void) {
        self.color = color
        self.unit = unit
        super.init(frame: .zero)
        value.textColor = color
        let dot = BoxView(fill: color, radius: 4)
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let name = UI.label(label, size: 11.5, weight: .bold, mono: true)
        name.lineBreakMode = .byTruncatingMiddle
        name.toolTip = label
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let remove = ActionButton.icon("xmark", label: "Remove \(label)", size: 8, handler: onRemove)
        let top = UI.stack([dot, name, UI.spacer(), remove], spacing: 4)
        let bottom = UI.stack([low, UI.spacer(), high])
        UI.pin(UI.column([top, value, bottom], spacing: 2), to: self, insets: NSEdgeInsets(top: 5, left: 8, bottom: 6, right: 5))
        setAccessibilityLabel("Scope channel \(label)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func format(_ number: Double) -> String {
        EngineeringFormatter.format(number, unit: unit)
    }

    func show(current: Double?, min: Double?, max: Double?) {
        value.stringValue = current.map(format) ?? "—"
        low.stringValue = min.map { "Min \(format($0))" } ?? ""
        high.stringValue = max.map { "Max \(format($0))" } ?? ""
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: StudioTheme.controlRadius, yRadius: StudioTheme.controlRadius)
        color.withAlphaComponent(isHovered ? 0.18 : 0.10).setFill()
        path.fill()
        color.withAlphaComponent(isSelected ? 0.9 : 0.32).setStroke()
        path.stroke()
    }
}

/// Lab graticule with one glowing trace per channel. Each unit has its own vertical scale:
/// volts (or the first unit present) on the left, the next one on the right.
private final class ScopePlotView: FlippedView {
    private var traces: [ScopeTrace] = []
    private var trigger: ScopeTrigger?
    private var active: UUID?
    var showsCursors = false { didSet { needsDisplay = true } }
    /// Cursor positions as fractions of the plot width, so they hold still while the trace rolls.
    private var cursors: [CGFloat] = [0.35, 0.65]
    private var draggedCursor: Int?
    private var plotRect = NSRect.zero

    func show(_ traces: [ScopeTrace], trigger: ScopeTrigger?, active: UUID?) {
        self.traces = traces
        self.trigger = trigger
        self.active = active
        needsDisplay = true
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func fraction(of event: NSEvent) -> CGFloat {
        let x = convert(event.locationInWindow, from: nil).x
        return min(max((x - plotRect.minX) / max(plotRect.width, 1), 0), 1)
    }

    override func mouseDown(with event: NSEvent) {
        guard showsCursors else { return super.mouseDown(with: event) }
        let position = fraction(of: event)
        draggedCursor = abs(position - cursors[0]) <= abs(position - cursors[1]) ? 0 : 1
        drag(to: position)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: fraction(of: event))
    }

    override func mouseUp(with event: NSEvent) {
        draggedCursor = nil
    }

    private func drag(to position: CGFloat) {
        guard let draggedCursor else { return }
        cursors[draggedCursor] = position
        needsDisplay = true
    }

    private func range(for unit: String) -> (low: Double, high: Double) {
        let values = traces.filter { $0.unit == unit }.flatMap { $0.samples.map(\.value) }
        guard unit == "V" else {
            let low = min(0, values.min() ?? 0)
            let high = max(0, values.max() ?? 0)
            let span = high - low > 0 ? high - low : 0.001
            return (low < 0 ? low - span * 0.15 : 0, high + span * 0.15)
        }
        var minV = 0.0
        var maxV = 5.0
        if let low = values.min(), let high = values.max() {
            let span = max(1.0, high - low)
            minV = min(0.0, low - span * 0.15)
            maxV = max(5.0, high + span * 0.15)
            if high - low > 0.5 && low > 0.5 { minV = low - span * 0.2 }
        }
        return (minV, maxV)
    }

    override func draw(_ dirtyRect: NSRect) {
        StudioTheme.scopeBackground.setFill()
        bounds.fill()

        let present = Set(traces.map(\.unit))
        let units = ["V", "A", "W"].filter(present.contains)
        let leftUnit = units.first ?? "V"
        let rightUnit = units.count > 1 ? units[1] : nil
        let padLeft: CGFloat = 52
        let padRight: CGFloat = rightUnit == nil ? 12 : 52
        let plot = NSRect(
            x: padLeft, y: 12,
            width: max(10, bounds.width - padLeft - padRight),
            height: max(10, bounds.height - 30)
        )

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

        let left = range(for: leftUnit)
        if left.low <= 0 && left.high >= 0 {
            let y = plot.maxY - CGFloat((0 - left.low) / (left.high - left.low)) * plot.height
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
        func drawScale(unit: String, onRight: Bool) {
            let scale = range(for: unit)
            for row in 0...rows {
                let fraction = CGFloat(row) / CGFloat(rows)
                let number = scale.high - Double(fraction) * (scale.high - scale.low)
                let text = (unit == "V" ? String(format: "%.1fV", number)
                    : EngineeringFormatter.format(number, unit: unit, precision: 1)) as NSString
                let size = text.size(withAttributes: attributes)
                let x = onRight ? plot.maxX + 6 : padLeft - 6 - size.width
                text.draw(at: NSPoint(x: x, y: plot.minY + plot.height * fraction - size.height / 2), withAttributes: attributes)
            }
        }
        drawScale(unit: leftUnit, onRight: false)
        if let rightUnit { drawScale(unit: rightUnit, onRight: true) }

        // All channels share one time axis: the whole buffer, or the triggered window.
        plotRect = plot
        let times = traces.flatMap { [$0.samples.first?.time, $0.samples.last?.time].compactMap { $0 } }
        guard var start = times.min(), var end = times.max(), end > start else { return }
        if let window = trigger?.window {
            start = window.start
            end = window.end
        }
        func xPosition(_ time: Double) -> CGFloat {
            plot.minX + plot.width * CGFloat((time - start) / (end - start))
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: plot.insetBy(dx: 0, dy: -3)).addClip()
        for channel in traces {
            let scale = range(for: channel.unit)
            let span = max(scale.high - scale.low, 1e-12)
            let trace = NSBezierPath()
            for sample in channel.samples {
                let x = xPosition(sample.time)
                let normal = max(0, min(1, (sample.value - scale.low) / span))
                let point = NSPoint(x: x, y: plot.maxY - CGFloat(normal) * plot.height)
                if trace.isEmpty { trace.move(to: point) } else { trace.line(to: point) }
            }
            trace.lineCapStyle = .round
            trace.lineJoinStyle = .round
            trace.lineWidth = 4.5
            channel.color.withAlphaComponent(0.28).setStroke()
            trace.stroke()
            trace.lineWidth = 2
            channel.color.setStroke()
            trace.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        if let trigger, let source = traces.first(where: { $0.id == trigger.channel }) {
            let scale = range(for: source.unit)
            let normal = max(0, min(1, (trigger.level - scale.low) / max(scale.high - scale.low, 1e-12)))
            let y = plot.maxY - CGFloat(normal) * plot.height
            let line = NSBezierPath()
            line.move(to: NSPoint(x: plot.minX, y: y))
            line.line(to: NSPoint(x: plot.maxX, y: y))
            line.setLineDash([2, 3], count: 2, phase: 0)
            source.color.withAlphaComponent(0.7).setStroke()
            line.stroke()
            if let window = trigger.window {
                let x = xPosition(window.triggerTime)
                let marker = NSBezierPath()
                marker.move(to: NSPoint(x: x - 5, y: plot.minY - 8))
                marker.line(to: NSPoint(x: x + 5, y: plot.minY - 8))
                marker.line(to: NSPoint(x: x, y: plot.minY))
                marker.close()
                source.color.setFill()
                marker.fill()
            }
        }

        if showsCursors { drawCursors(in: plot, start: start, end: end) }
    }

    private func drawCursors(in plot: NSRect, start: Double, end: Double) {
        let colors = [NSColor.systemYellow, NSColor.systemPink]
        let font = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
        for (index, position) in cursors.enumerated() {
            let x = plot.minX + plot.width * position
            let line = NSBezierPath()
            line.move(to: NSPoint(x: x, y: plot.minY))
            line.line(to: NSPoint(x: x, y: plot.maxY))
            line.setLineDash([5, 3], count: 2, phase: 0)
            line.lineWidth = 1.2
            colors[index].setStroke()
            line.stroke()
            let name = (index == 0 ? "A" : "B") as NSString
            name.draw(at: NSPoint(x: x + 3, y: plot.maxY - 13), withAttributes: [.font: font, .foregroundColor: colors[index]])
        }

        guard let channel = traces.first(where: { $0.id == active }) ?? traces.first else { return }
        // Times are relative to the trigger when there is one, so they hold still.
        let origin = trigger?.window?.triggerTime ?? 0
        let times = cursors.map { start + (end - start) * Double($0) }
        let measured = OscilloscopeMath.cursors(timeA: times[0], timeB: times[1], in: channel.samples)
        func format(_ value: Double?, _ unit: String) -> String {
            value.map { EngineeringFormatter.format($0, unit: unit) } ?? "—"
        }
        let text = [
            "tA \(format(measured.timeA - origin, "s"))   tB \(format(measured.timeB - origin, "s"))",
            "Δt \(format(measured.deltaTime, "s"))   1/Δt \(format(measured.inverseDeltaHz, "Hz"))",
            "ΔV \(format(measured.deltaValue, channel.unit))  \(channel.title)",
        ]
        // ΔV is only a voltage on voltage channels.
        let lines = channel.unit == "V" ? text : [text[0], text[1], text[2].replacingOccurrences(of: "ΔV", with: "Δ")]
        let string = lines.joined(separator: "\n") as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = string.size(withAttributes: attributes)
        let box = NSRect(x: plot.minX + 6, y: plot.minY + 4, width: size.width + 12, height: size.height + 6)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        string.draw(at: NSPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: attributes)
    }
}
