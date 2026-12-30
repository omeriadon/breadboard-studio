import AppKit
import CircuitCore
import CircuitEngine

/// DC sweeps, Bode plots, FFT spectra and truth tables for the current circuit. The document is never changed.
@MainActor
final class CircuitAnalyzerWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let viewModel: StudioViewModel
    private var observer: Coalescer?
    private var analyzedDocument: CircuitDocument?

    private let tabs = NSSegmentedControl(labels: ["DC Sweep", "AC Bode Plot", "Truth Table", "FFT Spectrum"], trackingMode: .selectOne, target: nil, action: nil)
    private var pages: [NSView] = []

    // DC sweep
    private let sweptPopUp = NSPopUpButton()
    private let propertyPopUp = NSPopUpButton()
    private let startField = NSTextField(string: "0")
    private let endField = NSTextField(string: "10")
    private let stepsField = NSTextField(string: "51")
    private let dcProbePopUp = NSPopUpButton()
    private let dcPlot = AnalyzerPlotView(placeholder: "Choose a part and a probe, then run the sweep.")
    private let dcSummary = UI.label("", size: 11.5, weight: .medium, digits: true)

    // Bode
    private let sourcePopUp = NSPopUpButton()
    private let acProbePopUp = NSPopUpButton()
    private let startHzField = NSTextField(string: "1")
    private let endHzField = NSTextField(string: "100000")
    private let densityField = NSTextField(string: "20")
    private let bodePlot = AnalyzerPlotView(placeholder: "Choose a source and a probe, then run the analysis.")
    private let bodeSummary = UI.label("", size: 11.5, weight: .medium, digits: true)

    // Spectrum
    private let fftProbePopUp = NSPopUpButton()
    private let sampleRateField = NSTextField(string: "8192")
    private let sampleCountPopUp = NSPopUpButton()
    private let fftPlot = AnalyzerPlotView(placeholder: "Choose a probe, then run the FFT.")
    private let fftSummary = UI.label("", size: 11.5, weight: .medium, digits: true)

    // Truth table
    private let inputList = CheckList()
    private let outputList = CheckList()
    private let truthTableView = NSTableView()
    private let truthSummary = UI.label("", size: 11.5, color: .secondaryLabelColor)
    private var truthTable: TruthTable?

    private static let sourceModels: Set<String> = ["voltage_source", "function_generator"]
    private static let inputModels: Set<String> = ["switch_spst", "switch_spdt", "voltage_source"]
    private static let outputModels: Set<String> = ["logic_probe", "led"]

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Circuit Analyzer"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 720, height: 500)
        super.init(window: window)
        build()
        reloadParts()
        window.center()
        window.setFrameAutosaveName("CircuitAnalyzer")
        observer = Coalescer([viewModel.objectWillChange]) { [weak self] in
            guard let self, self.window?.isVisible == true else { return }
            reloadParts()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func showWindow(_ sender: Any?) {
        reloadParts()
        super.showWindow(sender)
    }

    // MARK: - Layout

    private func build() {
        guard let content = window?.contentView else { return }
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.selectedSegment = 0

        sweptPopUp.target = self
        sweptPopUp.action = #selector(sweptChanged)
        propertyPopUp.target = self
        propertyPopUp.action = #selector(propertyChanged)

        pages = [buildSweepPage(), buildBodePage(), buildTruthPage(), buildSpectrumPage()]
        let holder = NSView()
        for page in pages { UI.pin(page, to: holder) }
        holder.setContentHuggingPriority(.init(1), for: .vertical)

        let header = UI.stack([UI.spacer(), tabs, UI.spacer()])
        header.distribution = .equalCentering
        UI.pin(UI.column([header, holder], spacing: 12, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)), to: content)
        tabChanged()
    }

    private func controlsCard(_ rows: [[(String, NSView)]], run: String, action: Selector) -> NSView {
        let lines = rows.map { row in
            UI.stack(row.flatMap { title, control -> [NSView] in
                control.translatesAutoresizingMaskIntoConstraints = false
                if let field = control as? NSTextField {
                    field.alignment = .right
                    field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                    field.widthAnchor.constraint(equalToConstant: 76).isActive = true
                } else {
                    control.widthAnchor.constraint(equalToConstant: 150).isActive = true
                }
                control.setAccessibilityLabel(title)
                let label = UI.label(title, size: 12, color: .secondaryLabelColor)
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
                return [label, control]
            }, spacing: 8)
        }
        let button = ActionButton(run, symbol: "play.fill") { [weak self] in
            guard let self else { return }
            // Commit a half-typed field first.
            window?.makeFirstResponder(nil)
            _ = perform(action)
        }
        button.bezelColor = StudioTheme.accent
        button.keyEquivalent = "\r"
        let fields = UI.stack(lines, .vertical, spacing: 8)
        let row = UI.stack([fields, UI.spacer(), button], spacing: 12, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        return StudioTheme.glass(row, radius: StudioTheme.cardRadius)
    }

    private func page(_ card: NSView, _ main: NSView, _ summary: NSTextField) -> NSView {
        main.setContentHuggingPriority(.init(1), for: .vertical)
        main.setContentCompressionResistancePriority(.init(1), for: .vertical)
        summary.isSelectable = true
        return UI.column([card, main, summary], spacing: 10)
    }

    private func buildSweepPage() -> NSView {
        let card = controlsCard([
            [("Sweep", sweptPopUp), ("Property", propertyPopUp), ("Probe", dcProbePopUp)],
            [("Start", startField), ("End", endField), ("Steps", stepsField)],
        ], run: "Run Sweep", action: #selector(runSweep))
        return page(card, dcPlot, dcSummary)
    }

    private func buildBodePage() -> NSView {
        let card = controlsCard([
            [("AC Source", sourcePopUp), ("Probe", acProbePopUp)],
            [("Start Hz", startHzField), ("End Hz", endHzField), ("Pts/Decade", densityField)],
        ], run: "Run Bode", action: #selector(runBode))
        return page(card, bodePlot, bodeSummary)
    }

    private func buildTruthPage() -> NSView {
        let generate = ActionButton("Generate Truth Table", symbol: "tablecells") { [weak self] in self?.runTruthTable() }
        generate.bezelColor = StudioTheme.accent

        let lists = UI.stack([
            UI.column([UI.label("Inputs (up to 10)", size: 11, weight: .semibold, color: .secondaryLabelColor), inputList], spacing: 4),
            UI.column([UI.label("Outputs", size: 11, weight: .semibold, color: .secondaryLabelColor), outputList], spacing: 4),
        ], spacing: 12, alignment: .top)
        lists.distribution = .fillEqually
        let body = UI.column([lists, UI.stack([UI.spacer(), generate])], spacing: 8, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        let card = StudioTheme.glass(body, radius: StudioTheme.cardRadius)

        truthTableView.dataSource = self
        truthTableView.delegate = self
        truthTableView.style = .plain
        truthTableView.usesAlternatingRowBackgroundColors = true
        truthTableView.rowHeight = 22
        truthTableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        truthTableView.allowsColumnReordering = false
        let scroll = NSScrollView()
        scroll.documentView = truthTableView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = StudioTheme.cardRadius
        return page(card, scroll, truthSummary)
    }

    private func buildSpectrumPage() -> NSView {
        sampleCountPopUp.addItems(withTitles: ["512", "1024", "2048", "4096"])
        sampleCountPopUp.selectItem(withTitle: "4096")
        let card = controlsCard([
            [("Probe", fftProbePopUp), ("Samples", sampleCountPopUp)],
            [("Sample Hz", sampleRateField)],
        ], run: "Run FFT", action: #selector(runSpectrum))
        return page(card, fftPlot, fftSummary)
    }

    @objc private func tabChanged() {
        for (index, page) in pages.enumerated() {
            page.isHidden = index != tabs.selectedSegment
        }
        // Return runs the visible page only.
        window?.makeFirstResponder(nil)
    }

    // MARK: - Parts

    private func modelID(_ component: ComponentInstance) -> String {
        viewModel.document.descriptor(for: component.typeID)?.simulationModelID ?? ""
    }

    private func numericProperties(_ component: ComponentInstance) -> [PropertySpec] {
        viewModel.document.descriptor(for: component.typeID)?.properties.filter {
            switch $0.control {
            case .numeric, .slider: return true
            default: return false
            }
        } ?? []
    }

    /// Refills a pop-up, keeping the chosen part, else the first preferred one.
    private func fill(_ popUp: NSPopUpButton, _ parts: [ComponentInstance], preferred: (ComponentInstance) -> Bool) {
        let previous = selectedID(popUp)
        popUp.removeAllItems()
        for part in parts {
            let name = viewModel.document.descriptor(for: part.typeID)?.displayName ?? part.typeID
            let item = NSMenuItem(title: "\(part.label) — \(name)", action: nil, keyEquivalent: "")
            item.representedObject = part.id
            popUp.menu?.addItem(item)
        }
        let index = parts.firstIndex { $0.id == previous } ?? parts.firstIndex(where: preferred) ?? 0
        if !parts.isEmpty { popUp.selectItem(at: index) }
        popUp.isEnabled = !parts.isEmpty
    }

    private func selectedID(_ popUp: NSPopUpButton) -> UUID? {
        popUp.selectedItem?.representedObject as? UUID
    }

    private func reloadParts() {
        let document = viewModel.document
        guard document != analyzedDocument else { return }
        if analyzedDocument != nil {
            // Old results no longer describe the circuit.
            dcPlot.clear()
            bodePlot.clear()
            fftPlot.clear()
            fftSummary.stringValue = ""
            dcSummary.stringValue = ""
            bodeSummary.stringValue = ""
            showTruthTable(nil)
        }
        analyzedDocument = document

        let parts = document.components
        let previousSwept = selectedID(sweptPopUp)
        fill(sweptPopUp, parts.filter { !numericProperties($0).isEmpty }) { self.modelID($0) == "voltage_source" }
        if previousSwept != selectedID(sweptPopUp) || propertyPopUp.numberOfItems == 0 {
            sweptChanged()
        }
        let isReading = { (part: ComponentInstance) in ["led", "voltmeter", "oscilloscope_probe", "resistor"].contains(self.modelID(part)) }
        fill(dcProbePopUp, parts, preferred: isReading)
        fill(sourcePopUp, parts.filter { Self.sourceModels.contains(modelID($0)) }) { self.modelID($0) == "function_generator" }
        fill(acProbePopUp, parts) { ["oscilloscope_probe", "voltmeter", "capacitor"].contains(self.modelID($0)) }

        fill(fftProbePopUp, parts) { ["oscilloscope_probe", "voltmeter", "capacitor"].contains(self.modelID($0)) }

        let describe = { (part: ComponentInstance) in
            (part.id, "\(part.label) — \(document.descriptor(for: part.typeID)?.displayName ?? part.typeID)")
        }
        // Switches are the natural inputs; supplies only when there are none.
        let inputs = parts.filter { Self.inputModels.contains(modelID($0)) }
        let switches = inputs.filter { modelID($0) != "voltage_source" }
        inputList.setItems(inputs.map(describe), preselected: Set((switches.isEmpty ? inputs : switches).prefix(6).map(\.id)))

        let outputs = parts.filter { !Self.inputModels.contains(modelID($0)) }
        let probes = outputs.filter { modelID($0) == "logic_probe" }
        let lamps = probes.isEmpty ? outputs.filter { Self.outputModels.contains(modelID($0)) } : probes
        outputList.setItems(outputs.map(describe), preselected: Set(lamps.map(\.id)))
    }

    @objc private func sweptChanged() {
        propertyPopUp.removeAllItems()
        if let id = selectedID(sweptPopUp), let component = viewModel.document.component(id: id) {
            for spec in numericProperties(component) {
                let item = NSMenuItem(title: spec.label, action: nil, keyEquivalent: "")
                item.representedObject = spec.key
                propertyPopUp.menu?.addItem(item)
            }
        }
        propertyPopUp.isEnabled = propertyPopUp.numberOfItems > 0
        propertyChanged()
    }

    /// Suggests a range around the part's present value.
    @objc private func propertyChanged() {
        guard let id = selectedID(sweptPopUp), let component = viewModel.document.component(id: id),
              let key = propertyPopUp.selectedItem?.representedObject as? String,
              let spec = numericProperties(component).first(where: { $0.key == key }) else { return }
        let value = component.properties[key]?.doubleValue ?? spec.defaultValue.doubleValue ?? 1
        let low: Double, high: Double
        var start: Double, end: Double
        switch spec.control {
        case .numeric(let minimum, let maximum, _, let unit):
            (low, high) = (minimum, max(minimum, maximum))
            start = unit == "V" ? max(low, 0) : max(low, value * 0.1)
            end = min(high, max(value * 2, unit == "V" ? 5 : start + 1))
        case .slider(let minimum, let maximum, _):
            (start, end) = (minimum, maximum)
        default:
            return
        }
        startField.stringValue = String(format: "%g", start)
        endField.stringValue = String(format: "%g", end)
    }

    // MARK: - Analyses

    private func number(_ field: NSTextField) -> Double? {
        guard let value = Double(field.stringValue.trimmingCharacters(in: .whitespaces)), value.isFinite else { return nil }
        return value
    }

    @objc private func runSweep() {
        dcPlot.clear()
        guard let swept = selectedID(sweptPopUp), let probe = selectedID(dcProbePopUp),
              let key = propertyPopUp.selectedItem?.representedObject as? String else {
            dcSummary.stringValue = "Add a part with a numeric property to the circuit first."
            return
        }
        guard let start = number(startField), let end = number(endField), start != end,
              let steps = number(stepsField), (2...1000).contains(steps) else {
            dcSummary.stringValue = "Enter a different Start and End, and 2 to 1000 steps."
            return
        }
        let points = CircuitAnalyzer.runDCSweep(
            document: viewModel.document, componentID: swept, propertyKey: key,
            start: start, end: end, steps: Int(steps), probeComponentID: probe
        )
        guard !points.isEmpty else {
            dcSummary.stringValue = "The sweep produced no readings."
            return
        }
        let volts = points.map(\.outputVoltage)
        let amps = points.map { abs($0.outputCurrent) }
        dcPlot.show(
            x: points.map(\.inputValue),
            traces: [.init(name: "Vout (V)", values: volts, color: StudioTheme.accent)],
            xTitle: propertyPopUp.titleOfSelectedItem ?? key
        )
        dcSummary.stringValue = "Vmin \(EngineeringFormatter.format(volts.min() ?? 0, unit: "V"))    "
            + "Vmax \(EngineeringFormatter.format(volts.max() ?? 0, unit: "V"))    "
            + "Imax \(EngineeringFormatter.format(amps.max() ?? 0, unit: "A"))"
    }

    @objc private func runBode() {
        bodePlot.clear()
        guard let source = selectedID(sourcePopUp), let probe = selectedID(acProbePopUp) else {
            bodeSummary.stringValue = "The circuit needs a voltage source or function generator, and a part to probe."
            return
        }
        guard let start = number(startHzField), let end = number(endHzField), start > 0, end > start,
              let density = number(densityField), (1...200).contains(density), log10(end / start) <= 12 else {
            bodeSummary.stringValue = "Start Hz must be above 0 and below End Hz, with 1 to 200 points per decade."
            return
        }
        let result = CircuitAnalyzer.runFrequencySweep(
            document: viewModel.document, sourceComponentID: source,
            startHz: start, endHz: end, pointsPerDecade: Int(density), probeComponentID: probe
        )
        guard !result.points.isEmpty else {
            bodeSummary.stringValue = "No response: check that the source and probe are wired into the circuit."
            return
        }
        bodePlot.show(
            x: result.points.map(\.frequencyHz),
            traces: [
                .init(name: "Magnitude (dB)", values: result.points.map(\.gainDB), color: StudioTheme.accent),
                .init(name: "Phase (°)", values: result.points.map(\.phaseDegrees), color: .systemOrange),
            ],
            xTitle: "Frequency (Hz)",
            isLogarithmic: true,
            marker: result.cutoffHz.map { ($0, "−3 dB  f_c = \(EngineeringFormatter.format($0, unit: "Hz"))") }
        )
        let peak = result.points.map(\.gainDB).max() ?? 0
        let cutoff = result.cutoffHz.map { EngineeringFormatter.format($0, unit: "Hz") } ?? "none in this range"
        bodeSummary.stringValue = "Peak \(String(format: "%.2f", peak)) dB    Cutoff f_c \(cutoff)"
    }

    /// Runs a fresh transient simulation, so the live one is left undisturbed.
    @objc private func runSpectrum() {
        fftPlot.clear()
        guard let probe = selectedID(fftProbePopUp) else {
            fftSummary.stringValue = "Add a part to probe first."
            return
        }
        guard let rate = number(sampleRateField), (10...1_000_000).contains(rate),
              let count = sampleCountPopUp.titleOfSelectedItem.flatMap(Int.init) else {
            fftSummary.stringValue = "Enter a sample rate from 10 Hz to 1 MHz."
            return
        }
        let simulator = CircuitSimulator()
        let document = viewModel.document
        var history: [OscilloscopeSample] = []
        history.reserveCapacity(count)
        for _ in 0..<count {
            let snapshot = simulator.step(document: document, dt: 1 / rate)
            let volts = snapshot.componentTelemetry[probe]?.voltageDrop ?? 0
            history.append(OscilloscopeSample(time: snapshot.time, values: [probe: volts]))
        }
        guard let result = SpectrumAnalyzer.analyze(history: history, probeID: probe, maximumSize: count) else {
            fftSummary.stringValue = "Not enough samples for a spectrum."
            return
        }
        fftPlot.show(
            x: result.bins.map(\.frequencyHz),
            traces: [.init(name: "Magnitude (dBV)", values: result.bins.map { max($0.magnitudeDB, -120) }, color: StudioTheme.accent)],
            xTitle: "Frequency (Hz)",
            marker: result.fundamentalHz > 0
                ? (result.fundamentalHz, "f₀ = \(EngineeringFormatter.format(result.fundamentalHz, unit: "Hz"))")
                : nil
        )
        fftSummary.stringValue = result.fundamentalHz > 0
            ? "Fundamental \(EngineeringFormatter.format(result.fundamentalHz, unit: "Hz"))    "
                + "Peak \(String(format: "%.1f", result.peakMagnitudeDB)) dBV    "
                + "THD \(String(format: "%.2f", result.thdPercent))%"
            : "The signal is flat: no fundamental to measure."
    }

    private func runTruthTable() {
        let inputs = inputList.checked
        let outputs = outputList.checked
        guard !inputs.isEmpty, inputs.count <= 10, !outputs.isEmpty else {
            showTruthTable(nil)
            truthSummary.stringValue = "Tick 1 to 10 inputs (switches or supplies) and at least one output."
            return
        }
        let table = CircuitAnalyzer.generateTruthTable(document: viewModel.document, inputComponentIDs: inputs, outputProbeIDs: outputs)
        showTruthTable(table)
        truthSummary.stringValue = table.map { "\($0.rows.count) combinations. Each is a DC solution, so clocked parts are not stepped." }
            ?? "Could not build a table from that selection."
    }

    // MARK: - Truth Table

    private func showTruthTable(_ table: TruthTable?) {
        truthTable = table
        truthTableView.tableColumns.reversed().forEach(truthTableView.removeTableColumn)
        if let table {
            let titles = table.inputLabels + table.outputLabels.map { "→ \($0)" }
            for (index, title) in titles.enumerated() {
                let column = NSTableColumn(identifier: .init("\(index)"))
                column.title = title
                column.headerCell.alignment = .center
                column.width = 72
                column.minWidth = 52
                truthTableView.addTableColumn(column)
            }
        } else {
            truthSummary.stringValue = ""
        }
        truthTableView.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { truthTable?.rows.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let table = truthTable, table.rows.indices.contains(row),
              let column, let index = Int(column.identifier.rawValue) else { return nil }
        let values = table.rows[row].inputs + table.rows[row].outputs
        guard values.indices.contains(index) else { return nil }
        let isHigh = values[index]
        let label = UI.label(isHigh ? "HIGH" : "LOW", size: 11.5, weight: isHigh ? .bold : .regular,
                             color: isHigh ? .systemGreen : .secondaryLabelColor, mono: true)
        label.alignment = .center
        return label
    }
}

/// A scrolling column of checkboxes, one per part.
@MainActor
private final class CheckList: NSView {
    private let stack = UI.stack([], .vertical, spacing: 3, insets: NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))
    private var ids: [UUID] = []
    private var selected: Set<UUID> = []

    /// In the order listed, which makes the first input the most significant bit.
    var checked: [UUID] { ids.filter(selected.contains) }

    init() {
        super.init(frame: .zero)
        UI.pin(UI.scroll(stack), to: self)
        heightAnchor.constraint(equalToConstant: 92).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setItems(_ items: [(id: UUID, title: String)], preselected: Set<UUID>) {
        let listed = Set(items.map(\.id))
        let kept = selected.intersection(listed)
        selected = kept.isEmpty ? preselected : kept
        ids = items.map(\.id)
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            let box = ActionCheckbox(item.title, isOn: selected.contains(item.id)) { [weak self] isOn in
                if isOn { self?.selected.insert(item.id) } else { self?.selected.remove(item.id) }
            }
            box.controlSize = .small
            stack.addArrangedSubview(box)
        }
        if items.isEmpty {
            stack.addArrangedSubview(UI.label("No suitable parts", color: .tertiaryLabelColor))
        }
    }
}

/// A line plot with one or two traces. The first uses the left axis, the second the right.
@MainActor
private final class AnalyzerPlotView: NSView {
    struct Trace {
        var name: String
        var values: [Double]
        var color: NSColor
    }

    private let placeholder: String
    private var x: [Double] = []
    private var traces: [Trace] = []
    private var xTitle = ""
    private var isLogarithmic = false
    private var marker: (x: Double, text: String)?

    init(placeholder: String) {
        self.placeholder = placeholder
        super.init(frame: .zero)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(placeholder)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(x: [Double], traces: [Trace], xTitle: String, isLogarithmic: Bool = false, marker: (x: Double, text: String)? = nil) {
        self.x = x
        self.traces = traces
        self.xTitle = xTitle
        self.isLogarithmic = isLogarithmic
        self.marker = marker
        setAccessibilityLabel("Plot of \(traces.map(\.name).joined(separator: " and ")) against \(xTitle)")
        needsDisplay = true
    }

    func clear() {
        x = []
        traces = []
        marker = nil
        setAccessibilityLabel(placeholder)
        needsDisplay = true
    }

    private func text(_ string: String, color: NSColor = .secondaryLabelColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: color,
        ])
    }

    /// The data range, padded so a flat trace still has height.
    private static func range(_ values: [Double]) -> (low: Double, high: Double) {
        let finite = values.filter(\.isFinite)
        let low = finite.min() ?? 0
        let high = finite.max() ?? 1
        if high - low < 1e-9 { return (low - 1, high + 1) }
        let pad = (high - low) * 0.06
        return (low - pad, high + pad)
    }

    private static func tick(_ value: Double) -> String {
        String(format: "%.4g", abs(value) < 1e-9 ? 0 : value)
    }

    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds, xRadius: StudioTheme.cardRadius, yRadius: StudioTheme.cardRadius)
        NSColor.textBackgroundColor.setFill()
        background.fill()

        guard x.count > 1, let first = x.first, let last = x.last, first != last else {
            let message = text(placeholder)
            let size = message.size()
            message.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
            return
        }
        let plot = NSRect(x: 60, y: 36, width: bounds.width - 60 - (traces.count > 1 ? 60 : 20), height: bounds.height - 36 - 28)
        guard plot.width > 20, plot.height > 20 else { return }

        let start = isLogarithmic ? log10(first) : first
        let end = isLogarithmic ? log10(last) : last
        func xPosition(_ value: Double) -> CGFloat {
            plot.minX + plot.width * CGFloat(((isLogarithmic ? log10(value) : value) - start) / (end - start))
        }
        let ranges = traces.map { Self.range($0.values) }

        // Gridlines and axis labels.
        let grid = NSBezierPath()
        grid.lineWidth = 0.5
        for step in 0...4 {
            let fraction = CGFloat(step) / 4
            let y = plot.minY + plot.height * fraction
            grid.move(to: NSPoint(x: plot.minX, y: y))
            grid.line(to: NSPoint(x: plot.maxX, y: y))
            for (index, range) in ranges.enumerated() {
                let label = text(Self.tick(range.low + (range.high - range.low) * Double(fraction)), color: traces[index].color)
                let size = label.size()
                label.draw(at: NSPoint(x: index == 0 ? plot.minX - size.width - 6 : plot.maxX + 6, y: y - size.height / 2))
            }
        }
        let xTicks: [Double]
        if isLogarithmic {
            let decades = Array(Int(start.rounded(.up))..<Int(end.rounded(.down)) + 1).map { pow(10, Double($0)) }
            xTicks = decades.count > 1 ? decades : [first, last]
        } else {
            xTicks = (0...4).map { first + (last - first) * Double($0) / 4 }
        }
        for value in xTicks {
            let position = xPosition(value)
            grid.move(to: NSPoint(x: position, y: plot.minY))
            grid.line(to: NSPoint(x: position, y: plot.maxY))
            let label = text(Self.tick(value))
            label.draw(at: NSPoint(x: position - label.size().width / 2, y: plot.minY - 15))
        }
        NSColor.separatorColor.setStroke()
        grid.stroke()

        let title = text(xTitle)
        title.draw(at: NSPoint(x: plot.midX - title.size().width / 2, y: 5))
        var legendX = plot.minX
        for trace in traces {
            let name = text("● \(trace.name)", color: trace.color)
            name.draw(at: NSPoint(x: legendX, y: plot.maxY + 8))
            legendX += name.size().width + 16
        }

        for (index, (trace, range)) in zip(traces, ranges).enumerated() {
            let path = NSBezierPath()
            path.lineWidth = 2
            path.lineJoinStyle = .round
            var isDrawing = false
            for (input, value) in zip(x, trace.values) {
                guard value.isFinite else {
                    isDrawing = false
                    continue
                }
                let point = NSPoint(
                    x: xPosition(input),
                    y: plot.minY + plot.height * CGFloat((value - range.low) / (range.high - range.low))
                )
                if isDrawing { path.line(to: point) } else { path.move(to: point) }
                isDrawing = true
            }
            // The second trace is dashed, so the first still shows where they coincide.
            if index > 0 { path.setLineDash([7, 4], count: 2, phase: 0) }
            trace.color.setStroke()
            path.stroke()
        }

        if let marker, marker.x > 0 {
            let position = xPosition(marker.x)
            let line = NSBezierPath()
            line.move(to: NSPoint(x: position, y: plot.minY))
            line.line(to: NSPoint(x: position, y: plot.maxY))
            line.setLineDash([5, 4], count: 2, phase: 0)
            line.lineWidth = 1.2
            NSColor.labelColor.setStroke()
            line.stroke()
            let label = text(marker.text, color: .labelColor)
            let width = label.size().width
            let labelX = position + 6 + width > plot.maxX ? position - 6 - width : position + 6
            label.draw(at: NSPoint(x: labelX, y: plot.maxY - 16))
        }
    }
}
