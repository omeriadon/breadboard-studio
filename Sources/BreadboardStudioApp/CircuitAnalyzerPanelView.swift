import AppKit
import CircuitCore
import CircuitEngine

/// DC sweeps, Bode plots, FFT spectra, truth tables, parametric sweeps, Monte Carlo runs and
/// logic captures for the current circuit. The document is never changed.
@MainActor
final class CircuitAnalyzerPanelView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let viewModel: StudioViewModel
    private var observer: Coalescer?
    private var analyzedDocument: CircuitDocument?

    private let tabs = GlassSegmentedControl(
        ["DC Sweep", "AC Bode", "Truth Table", "FFT", "Parametric", "Monte Carlo", "Logic Analyzer"].map { .init($0) },
        fillsEqually: false
    )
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
    private let inputList = CheckList<UUID>()
    private let outputList = CheckList<UUID>()
    private let truthTableView = NSTableView()
    private let truthSummary = UI.label("", size: 11.5, color: .studioSecondary)
    private var truthTable: TruthTable?

    // Parametric sweep
    private let paramPartPopUp = NSPopUpButton()
    private let paramPropertyPopUp = NSPopUpButton()
    private let paramProbePopUp = NSPopUpButton()
    private let paramValuesField = NSTextField(string: "")
    private let paramAnalysisPopUp = NSPopUpButton()
    private let paramSourcePopUp = NSPopUpButton()
    private let paramDurationField = NSTextField(string: "10m")
    private let paramStepField = NSTextField(string: "20u")
    private let paramStartHzField = NSTextField(string: "1")
    private let paramEndHzField = NSTextField(string: "100k")
    private let paramPlot = AnalyzerPlotView(placeholder: "Choose a part, list some values and run the sweep.")
    private let paramSummary = UI.label("", size: 11.5, weight: .medium, digits: true)

    // Monte Carlo
    private let toleranceField = NSTextField(string: "5")
    private let trialsField = NSTextField(string: "50")
    private let monteProbePopUp = NSPopUpButton()
    private let histogram = HistogramView(placeholder: "Choose a tolerance, trial count and probe, then run.")
    private let monteSummary = UI.label("", size: 11.5, weight: .medium, digits: true)

    // Logic analyzer
    private let durationField = NSTextField(string: "20m")
    private let timeStepField = NSTextField(string: "20u")
    private let decoderPopUp = NSPopUpButton()
    private let lineAPopUp = NSPopUpButton()
    private let lineBPopUp = NSPopUpButton()
    private let misoPopUp = NSPopUpButton()
    private let selectPopUp = NSPopUpButton()
    private let baudField = NSTextField(string: "9600")
    private let spiModePopUp = NSPopUpButton()
    private let channelList = CheckList<AnalysisProbe>()
    private let timingView = TimingDiagramView()
    private let logicSummary = UI.label("", size: 11.5, weight: .medium, digits: true)
    private var channelNames: [AnalysisProbe: String] = [:]

    private static let sourceModels: Set<String> = ["voltage_source", "function_generator"]
    private static let inputModels: Set<String> = ["switch_spst", "switch_spdt", "voltage_source"]
    private static let outputModels: Set<String> = ["logic_probe", "led"]

    /// The smallest layout the pages fit in. A smaller pane scrolls.
    private static let contentMinimum = NSSize(width: 700, height: 560)

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)
        build()
        reloadParts()
        observer = Coalescer([viewModel.objectWillChange]) { [weak self] in
            guard let self, window != nil, !isHiddenOrHasHiddenAncestor else { return }
            reloadParts()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        reloadParts()
    }

    // MARK: - Layout

    private func build() {
        let content = FlippedView()
        tabs.onSelect = { [weak self] _ in self?.tabChanged() }

        sweptPopUp.target = self
        sweptPopUp.action = #selector(sweptChanged)
        propertyPopUp.target = self
        propertyPopUp.action = #selector(propertyChanged)

        pages = [
            buildSweepPage(), buildBodePage(), buildTruthPage(), buildSpectrumPage(),
            buildParametricPage(), buildMonteCarloPage(), buildLogicPage(),
        ]
        let holder = NSView()
        for page in pages { UI.pin(page, to: holder) }
        holder.setContentHuggingPriority(.init(1), for: .vertical)

        let header = UI.stack([UI.spacer(), tabs, UI.spacer()])
        header.distribution = .equalCentering
        UI.pin(UI.column([header, holder], spacing: 12, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)), to: content)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = content
        content.translatesAutoresizingMaskIntoConstraints = false
        let clip = scroll.contentView
        let fitsWidth = content.widthAnchor.constraint(equalTo: clip.widthAnchor)
        let fitsHeight = content.heightAnchor.constraint(equalTo: clip.heightAnchor)
        fitsWidth.priority = .defaultHigh
        fitsHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            content.topAnchor.constraint(equalTo: clip.topAnchor),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.contentMinimum.width),
            content.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.contentMinimum.height),
            fitsWidth,
            fitsHeight,
        ])
        UI.pin(scroll, to: self)
        tabChanged()
    }

    private func controlsCard(_ rows: [[(String, NSView)]], run: String, action: Selector) -> NSView {
        var wide: [NSView] = []
        let lines = rows.map { row in
            UI.stack(row.flatMap { title, control -> [NSView] in
                control.translatesAutoresizingMaskIntoConstraints = false
                if let field = control as? NSTextField {
                    field.alignment = .right
                    field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                }
                if control is NSTextField, control !== paramValuesField {
                    control.widthAnchor.constraint(equalToConstant: 76).isActive = true
                } else {
                    control.setContentCompressionResistancePriority(.init(1), for: .horizontal)
                    wide.append(control)
                }
                control.setAccessibilityLabel(title)
                let label = UI.label(title, size: 12, color: .studioSecondary)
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
        // All one width, which gives way in a narrow pane so the run button stays in view.
        if let first = wide.first {
            let preferred = first.widthAnchor.constraint(equalToConstant: 150)
            preferred.priority = .init(500)
            NSLayoutConstraint.activate(
                [preferred, first.widthAnchor.constraint(greaterThanOrEqualToConstant: 106)]
                    + wide.dropFirst().map { $0.widthAnchor.constraint(equalTo: first.widthAnchor) }
            )
        }
        let row = UI.stack([fields, UI.spacer(), button], spacing: StudioMetrics.spaceLG)
        // Pinned rather than set as stack insets, which a horizontal stack drops above and below
        // when glass sizes itself to the content.
        let padded = NSView()
        UI.pin(row, to: padded, insets: NSEdgeInsets(
            top: StudioMetrics.spaceLG,
            left: StudioMetrics.spaceXL,
            bottom: StudioMetrics.spaceLG,
            right: StudioMetrics.spaceXL
        ))
        return StudioTheme.glass(padded, radius: StudioMetrics.paneRadius)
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
            UI.column([UI.sectionHeader("Inputs (up to 10)"), inputList], spacing: StudioMetrics.spaceXS),
            UI.column([UI.sectionHeader("Outputs"), outputList], spacing: StudioMetrics.spaceXS),
        ], spacing: StudioMetrics.spaceLG, alignment: .top)
        lists.distribution = .fillEqually
        let body = UI.column([lists, UI.stack([UI.spacer(), generate])], spacing: StudioMetrics.spaceMD, insets: StudioMetrics.cardInsets)
        let card = StudioTheme.glass(body, radius: StudioMetrics.paneRadius)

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

    private func tabChanged() {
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
            paramPlot.clear()
            histogram.clear()
            timingView.clear()
            paramSummary.stringValue = ""
            monteSummary.stringValue = ""
            logicSummary.stringValue = ""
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

        let previousParamPart = selectedID(paramPartPopUp)
        fill(paramPartPopUp, parts.filter { !numericProperties($0).isEmpty }) { self.modelID($0) == "resistor" }
        if previousParamPart != selectedID(paramPartPopUp) || paramPropertyPopUp.numberOfItems == 0 {
            paramPartChanged()
        }
        fill(paramSourcePopUp, parts.filter { Self.sourceModels.contains(modelID($0)) }) { self.modelID($0) == "function_generator" }

        let nodes = nodeProbes()
        let across = parts.filter { $0.typeID != "ground" }.map {
            (title: "\($0.label) — voltage across", probe: AnalysisProbe.component($0.id))
        }
        let preferred = parts.first(where: isReading).map { AnalysisProbe.component($0.id) }
        fillProbes(paramProbePopUp, across + nodes, preferred: preferred)
        fillProbes(monteProbePopUp, across + nodes, preferred: preferred)

        channelNames = Dictionary(nodes.map { ($0.probe, $0.title) }, uniquingKeysWith: { first, _ in first })
        var initial = nodes.filter { if case .net = $0.probe { return true } else { return false } }.map(\.probe)
        if initial.isEmpty {
            initial = nodes.filter { if case .pin(_, "out") = $0.probe { return true } else { return false } }.map(\.probe)
        }
        if initial.isEmpty { initial = nodes.prefix(2).map(\.probe) }
        channelList.setItems(nodes.map { ($0.probe, $0.title) }, preselected: Set(initial.prefix(8)))
        fillProbes(lineAPopUp, nodes, preferred: initial.first)
        fillProbes(lineBPopUp, nodes, preferred: initial.dropFirst().first)
        fillProbes(misoPopUp, nodes, preferred: nil, allowsNone: true)
        fillProbes(selectPopUp, nodes, preferred: nil, allowsNone: true)
    }

    /// Net labels, then every pin: the points that have a voltage against ground.
    private func nodeProbes() -> [(title: String, probe: AnalysisProbe)] {
        let document = viewModel.document
        var seen: Set<String> = []
        var result: [(title: String, probe: AnalysisProbe)] = []
        for label in document.netLabels where !label.isGround {
            if let name = label.netName, seen.insert(name).inserted {
                result.append(("Net \(name)", .net(name)))
            }
        }
        for part in document.components where part.typeID != "ground" {
            for pin in document.descriptor(for: part.typeID)?.pins ?? [] {
                result.append(("\(part.label).\(pin.label)", .pin(componentID: part.id, pinID: pin.id)))
            }
        }
        return result
    }

    private func fillProbes(
        _ popUp: NSPopUpButton,
        _ options: [(title: String, probe: AnalysisProbe)],
        preferred: AnalysisProbe?,
        allowsNone: Bool = false
    ) {
        let previous = selectedProbe(popUp)
        popUp.removeAllItems()
        if allowsNone { popUp.menu?.addItem(NSMenuItem(title: "None", action: nil, keyEquivalent: "")) }
        for option in options {
            let item = NSMenuItem(title: option.title, action: nil, keyEquivalent: "")
            item.representedObject = option.probe
            popUp.menu?.addItem(item)
        }
        let wanted = [previous, preferred].compactMap { $0 }
            .compactMap { probe in options.firstIndex { $0.probe == probe } }
            .first
        if popUp.numberOfItems > 0 {
            popUp.selectItem(at: wanted.map { $0 + (allowsNone ? 1 : 0) } ?? 0)
        }
        popUp.isEnabled = !options.isEmpty
    }

    private func selectedProbe(_ popUp: NSPopUpButton) -> AnalysisProbe? {
        popUp.selectedItem?.representedObject as? AnalysisProbe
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

    // MARK: - Parametric Sweep

    private func buildParametricPage() -> NSView {
        paramAnalysisPopUp.addItems(withTitles: ["DC", "Transient", "AC"])
        paramAnalysisPopUp.target = self
        paramAnalysisPopUp.action = #selector(paramAnalysisChanged)
        paramPartPopUp.target = self
        paramPartPopUp.action = #selector(paramPartChanged)
        paramPropertyPopUp.target = self
        paramPropertyPopUp.action = #selector(paramPropertyChanged)
        paramValuesField.placeholderString = "1k, 4.7k, 10k"
        let card = controlsCard([
            [("Part", paramPartPopUp), ("Property", paramPropertyPopUp), ("Probe", paramProbePopUp)],
            [("Values", paramValuesField), ("Analysis", paramAnalysisPopUp), ("AC Source", paramSourcePopUp)],
            [("Duration s", paramDurationField), ("Step s", paramStepField),
             ("Start Hz", paramStartHzField), ("End Hz", paramEndHzField)],
        ], run: "Run Sweep", action: #selector(runParametric))
        paramAnalysisChanged()
        return page(card, paramPlot, paramSummary)
    }

    @objc private func paramAnalysisChanged() {
        let index = paramAnalysisPopUp.indexOfSelectedItem
        paramDurationField.isEnabled = index == 1
        paramStepField.isEnabled = index == 1
        paramStartHzField.isEnabled = index == 2
        paramEndHzField.isEnabled = index == 2
        paramSourcePopUp.isEnabled = index == 2 && paramSourcePopUp.numberOfItems > 0
    }

    @objc private func paramPartChanged() {
        paramPropertyPopUp.removeAllItems()
        if let id = selectedID(paramPartPopUp), let component = viewModel.document.component(id: id) {
            for spec in numericProperties(component) {
                let item = NSMenuItem(title: spec.label, action: nil, keyEquivalent: "")
                item.representedObject = spec.key
                paramPropertyPopUp.menu?.addItem(item)
            }
        }
        paramPropertyPopUp.isEnabled = paramPropertyPopUp.numberOfItems > 0
        paramPropertyChanged()
    }

    /// Suggests half, present and double the part's value.
    @objc private func paramPropertyChanged() {
        guard let id = selectedID(paramPartPopUp), let component = viewModel.document.component(id: id),
              let key = paramPropertyPopUp.selectedItem?.representedObject as? String,
              let spec = numericProperties(component).first(where: { $0.key == key }) else {
            paramValuesField.stringValue = ""
            return
        }
        let value = component.properties[key]?.doubleValue ?? spec.defaultValue.doubleValue ?? 1
        paramValuesField.stringValue = [0.5, 1, 2].map { String(format: "%g", value * $0) }.joined(separator: ", ")
    }

    private func value(_ field: NSTextField) -> Double? {
        SIValue.parse(field.stringValue)
    }

    private static let curveColors: [NSColor] = [
        .systemBlue, .systemOrange, .systemGreen, .systemPurple, .systemRed, .systemTeal, .systemBrown, .systemPink,
    ]

    @objc private func runParametric() {
        paramPlot.clear()
        guard let part = selectedID(paramPartPopUp), let probe = selectedProbe(paramProbePopUp),
              let key = paramPropertyPopUp.selectedItem?.representedObject as? String else {
            paramSummary.stringValue = "Add a part with a numeric property to the circuit first."
            return
        }
        let words = paramValuesField.stringValue.split(separator: ",").map(String.init)
        let values = words.compactMap { SIValue.parse($0) }
        guard !values.isEmpty, values.count == words.count, values.count <= Self.curveColors.count else {
            paramSummary.stringValue = "Enter 1 to \(Self.curveColors.count) comma-separated values, such as 1k, 4.7k, 10k."
            return
        }
        let analysis: SweepAnalysis
        let xTitle: String
        switch paramAnalysisPopUp.indexOfSelectedItem {
        case 1:
            guard let duration = value(paramDurationField), let step = value(paramStepField),
                  duration > 0, step > 0, duration / step >= 2, duration / step <= 20_000 else {
                paramSummary.stringValue = "Duration must be 2 to 20 000 steps long."
                return
            }
            analysis = .transient(duration: duration, timeStep: step)
            xTitle = "Time (s)"
        case 2:
            guard let source = selectedID(paramSourcePopUp), let start = value(paramStartHzField),
                  let end = value(paramEndHzField), start > 0, end > start, log10(end / start) <= 12 else {
                paramSummary.stringValue = "AC needs a source, and a Start Hz above 0 and below End Hz."
                return
            }
            analysis = .ac(sourceComponentID: source, startHz: start, endHz: end, pointsPerDecade: 20)
            xTitle = "Frequency (Hz)"
        default:
            analysis = .dc
            xTitle = paramPropertyPopUp.titleOfSelectedItem ?? key
        }
        let result = CircuitAnalyzer.runParametricSweep(
            document: viewModel.document, componentID: part, propertyKey: key,
            values: values, analysis: analysis, probe: probe
        )
        let curves = result.curves.filter { !$0.points.isEmpty }
        guard !curves.isEmpty else {
            paramSummary.stringValue = "No readings: check that the probe is wired into the circuit."
            return
        }
        let unit: String
        if case .ac = analysis { unit = "dB" } else { unit = "V" }
        let name = { (curve: SweepCurve) in String(format: "%g", curve.value) }
        let reading = { (number: Double) in
            unit == "dB" ? String(format: "%.2f dB", number) : EngineeringFormatter.format(number, unit: "V")
        }

        if case .dc = analysis {
            // One reading per value: a single curve against the value itself.
            var byValue: [Double: Double] = [:]
            for curve in curves { byValue[curve.value] = curve.points[0].y }
            let sorted = byValue.sorted { $0.key < $1.key }
            paramPlot.show(
                x: sorted.map(\.key),
                traces: [.init(name: "Vout (V)", values: sorted.map(\.value), color: StudioTheme.accent)],
                xTitle: xTitle
            )
            paramSummary.stringValue = curves.map { "\(name($0)) → \(reading($0.points[0].y))" }.joined(separator: "    ")
            return
        }
        let isAC = unit == "dB"
        paramPlot.show(
            x: curves[0].points.map(\.x),
            traces: zip(curves, Self.curveColors).map {
                .init(name: name($0.0), values: $0.0.points.map(\.y), color: $0.1)
            },
            xTitle: "\(xTitle), \(unit)",
            isLogarithmic: isAC,
            sharedAxis: true
        )
        paramSummary.stringValue = curves
            .map { "\(name($0)): peak \(reading($0.points.map(\.y).max() ?? 0))" }
            .joined(separator: "    ")
    }

    // MARK: - Monte Carlo

    private func buildMonteCarloPage() -> NSView {
        let card = controlsCard([
            [("Probe", monteProbePopUp)],
            [("Tolerance %", toleranceField), ("Trials", trialsField)],
        ], run: "Run Monte Carlo", action: #selector(runMonteCarlo))
        monteSummary.lineBreakMode = .byWordWrapping
        monteSummary.maximumNumberOfLines = 2
        return page(card, histogram, monteSummary)
    }

    @objc private func runMonteCarlo() {
        histogram.clear()
        guard let probe = selectedProbe(monteProbePopUp) else {
            monteSummary.stringValue = "Add a part to probe first."
            return
        }
        guard let percent = number(toleranceField), (0..<100).contains(percent),
              let trials = number(trialsField), (1...5000).contains(trials) else {
            monteSummary.stringValue = "Enter a tolerance from 0 to under 100%, and 1 to 5000 trials."
            return
        }
        let document = viewModel.document
        // Only resistors, potentiometers, capacitors and inductors vary; other entries are ignored.
        let tolerances = Dictionary(uniqueKeysWithValues: document.components.map { ($0.id, percent / 100) })
        guard let result = CircuitAnalyzer.runMonteCarlo(
            document: document, trials: Int(trials), probe: probe, tolerances: tolerances
        ) else {
            monteSummary.stringValue = "No readings: check that the probe is wired into the circuit."
            return
        }
        histogram.show(result.samples)
        let volts = { (number: Double) in EngineeringFormatter.format(number, unit: "V", precision: 4) }
        monteSummary.stringValue = "\(result.samples.count) trials    Min \(volts(result.min))    Mean \(volts(result.mean))    "
            + "Max \(volts(result.max))    StdDev \(volts(result.stdDev))\n"
            + "5th \(volts(result.percentile(5)))    Median \(volts(result.percentile(50)))    95th \(volts(result.percentile(95)))"
    }

    // MARK: - Logic Analyzer

    private func buildLogicPage() -> NSView {
        decoderPopUp.addItems(withTitles: ["PWM only", "UART", "SPI", "I²C"])
        decoderPopUp.target = self
        decoderPopUp.action = #selector(decoderChanged)
        spiModePopUp.addItems(withTitles: ["0", "1", "2", "3"])
        let card = controlsCard([
            [("Duration s", durationField), ("Step s", timeStepField), ("Decode", decoderPopUp)],
            [("TX/SCK/SCL", lineAPopUp), ("MOSI/SDA", lineBPopUp), ("Baud", baudField)],
            [("MISO", misoPopUp), ("Chip Select", selectPopUp), ("SPI Mode", spiModePopUp)],
        ], run: "Capture", action: #selector(runLogic))
        decoderChanged()

        let channels = UI.column(
            [UI.sectionHeader("Channels (up to \(LogicAnalyzerEngine.maximumChannels))"), channelList],
            spacing: StudioMetrics.spaceXS
        )
        let top = UI.column([card, channels], spacing: 8)
        let scroll = UI.scroll(timingView)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        logicSummary.lineBreakMode = .byWordWrapping
        logicSummary.maximumNumberOfLines = 4
        return page(top, scroll, logicSummary)
    }

    @objc private func decoderChanged() {
        let index = decoderPopUp.indexOfSelectedItem
        lineAPopUp.isEnabled = index > 0 && lineAPopUp.numberOfItems > 0
        lineBPopUp.isEnabled = index > 1 && lineBPopUp.numberOfItems > 0
        baudField.isEnabled = index == 1
        misoPopUp.isEnabled = index == 2
        selectPopUp.isEnabled = index == 2
        spiModePopUp.isEnabled = index == 2
    }

    @objc private func runLogic() {
        timingView.clear()
        guard let duration = value(durationField), let step = value(timeStepField),
              duration > 0, step > 0, duration / step >= 2, duration / step <= 50_000 else {
            logicSummary.stringValue = "Duration must be 2 to 50 000 steps long, for example 20m at 20u."
            return
        }
        let decoder = decoderPopUp.indexOfSelectedItem
        let lineA = decoder > 0 ? selectedProbe(lineAPopUp) : nil
        let lineB = decoder > 1 ? selectedProbe(lineBPopUp) : nil
        let miso = decoder == 2 ? selectedProbe(misoPopUp) : nil
        let select = decoder == 2 ? selectedProbe(selectPopUp) : nil
        var probes = channelList.checked
        for probe in [lineA, lineB, miso, select].compactMap({ $0 }) where !probes.contains(probe) {
            probes.append(probe)
        }
        guard !probes.isEmpty, probes.count <= LogicAnalyzerEngine.maximumChannels else {
            logicSummary.stringValue = "Choose 1 to \(LogicAnalyzerEngine.maximumChannels) channels, counting the decoder's lines."
            return
        }
        let channels = probes.map { LogicChannel(name: channelNames[$0] ?? "?", probe: $0) }
        guard let capture = LogicAnalyzerEngine.capture(
            document: viewModel.document, channels: channels, duration: duration, timeStep: step
        ) else {
            logicSummary.stringValue = "Nothing captured: a channel reads no voltage. Check that net labels are wired."
            return
        }
        timingView.show(capture)

        func trace(_ probe: AnalysisProbe?) -> LogicTrace? {
            probe.flatMap(probes.firstIndex(of:)).map { capture.traces[$0] }
        }
        var lines: [String] = []
        switch decoder {
        case 1:
            guard let data = trace(lineA), let baud = value(baudField), baud > 0 else {
                lines.append("UART needs a TX line and a baud rate.")
                break
            }
            let frames = LogicAnalyzerEngine.decodeUART(data, baudRate: baud)
            let bytes = frames.prefix(48).map {
                String(format: "%02X", $0.byte) + ($0.hasFramingError || $0.hasParityError ? "!" : "")
            }
            lines.append("UART \(frames.count) bytes: \(bytes.joined(separator: " "))")
            if step > 1 / (4 * baud) { lines.append("Use a smaller Step: fewer than 4 samples per bit.") }
        case 2:
            guard let clock = trace(lineA), let mosi = trace(lineB) else {
                lines.append("SPI needs SCK and MOSI lines.")
                break
            }
            let mode = spiModePopUp.indexOfSelectedItem
            let words = LogicAnalyzerEngine.decodeSPI(
                clock: clock, mosi: mosi, miso: trace(miso), chipSelect: trace(select),
                cpol: mode >= 2, cpha: mode % 2 == 1
            )
            let bytes = words.prefix(32).map { word in
                String(format: "%02X", word.mosi) + (word.miso.map { String(format: "/%02X", $0) } ?? "")
            }
            lines.append("SPI \(words.count) words: \(bytes.joined(separator: " "))")
        case 3:
            guard let scl = trace(lineA), let sda = trace(lineB) else {
                lines.append("I²C needs SCL and SDA lines.")
                break
            }
            let transactions = LogicAnalyzerEngine.decodeI2C(scl: scl, sda: sda)
            let text = transactions.prefix(8).map { item in
                String(format: "0x%02X %@ [", item.address, item.isRead ? "R" : "W")
                    + item.bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
                    + (item.acknowledgements.contains(false) ? "] NAK" : "]")
            }
            lines.append("I²C \(transactions.count) transactions: \(text.joined(separator: ", "))")
        default:
            break
        }
        let pwm = capture.traces.compactMap { trace in
            LogicAnalyzerEngine.measurePWM(trace).map {
                "\(trace.name) \(EngineeringFormatter.format($0.frequencyHz, unit: "Hz")) "
                    + String(format: "%.1f%%", $0.dutyCycle * 100)
            }
        }
        lines.append(pwm.isEmpty ? "No periodic signal measured." : "PWM  " + pwm.joined(separator: "    "))
        logicSummary.stringValue = lines.joined(separator: "\n")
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
                             color: isHigh ? .systemGreen : .studioSecondary, mono: true)
        label.alignment = .center
        return label
    }
}

/// A scrolling column of checkboxes, one per part.
@MainActor
private final class CheckList<ID: Hashable>: NSView {
    private let stack = UI.stack([], .vertical, spacing: 3, insets: NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))
    private var ids: [ID] = []
    private var selected: Set<ID> = []

    /// In the order listed, which makes the first input the most significant bit.
    var checked: [ID] { ids.filter(selected.contains) }

    init() {
        super.init(frame: .zero)
        UI.pin(UI.scroll(stack), to: self)
        heightAnchor.constraint(equalToConstant: 92).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setItems(_ items: [(ID, String)], preselected: Set<ID>) {
        let listed = Set(items.map(\.0))
        let kept = selected.intersection(listed)
        selected = kept.isEmpty ? preselected : kept
        ids = items.map(\.0)
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (id, title) in items {
            let box = ActionCheckbox(title, isOn: selected.contains(id)) { [weak self] isOn in
                if isOn { self?.selected.insert(id) } else { self?.selected.remove(id) }
            }
            box.controlSize = .small
            stack.addArrangedSubview(box)
        }
        if items.isEmpty {
            stack.addArrangedSubview(UI.label("No suitable parts", color: .studioTertiary))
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
    /// Every trace reads against the left axis, for families of curves.
    private var sharedAxis = false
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

    func show(x: [Double], traces: [Trace], xTitle: String, isLogarithmic: Bool = false, marker: (x: Double, text: String)? = nil,
              sharedAxis: Bool = false) {
        self.sharedAxis = sharedAxis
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

    private func text(_ string: String, color: NSColor = .studioSecondary) -> NSAttributedString {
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
        let plot = NSRect(x: 60, y: 36, width: bounds.width - 60 - (traces.count > 1 && !sharedAxis ? 60 : 20), height: bounds.height - 36 - 28)
        guard plot.width > 20, plot.height > 20 else { return }

        let start = isLogarithmic ? log10(first) : first
        let end = isLogarithmic ? log10(last) : last
        func xPosition(_ value: Double) -> CGFloat {
            plot.minX + plot.width * CGFloat(((isLogarithmic ? log10(value) : value) - start) / (end - start))
        }
        let common = Self.range(traces.flatMap(\.values))
        let ranges = traces.map { sharedAxis ? common : Self.range($0.values) }

        // Gridlines and axis labels.
        let grid = NSBezierPath()
        grid.lineWidth = 0.5
        for step in 0...4 {
            let fraction = CGFloat(step) / 4
            let y = plot.minY + plot.height * fraction
            grid.move(to: NSPoint(x: plot.minX, y: y))
            grid.line(to: NSPoint(x: plot.maxX, y: y))
            for (index, range) in ranges.prefix(sharedAxis ? 1 : ranges.count).enumerated() {
                let label = text(Self.tick(range.low + (range.high - range.low) * Double(fraction)),
                                 color: sharedAxis ? .studioSecondary : traces[index].color)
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
            if index > 0, !sharedAxis { path.setLineDash([7, 4], count: 2, phase: 0) }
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

/// How a set of readings is distributed, with the mean marked.
@MainActor
private final class HistogramView: NSView {
    private let placeholder: String
    private var samples: [Double] = []

    init(placeholder: String) {
        self.placeholder = placeholder
        super.init(frame: .zero)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(placeholder)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ samples: [Double]) {
        self.samples = samples.filter(\.isFinite)
        setAccessibilityLabel("Histogram of \(samples.count) trials")
        needsDisplay = true
    }

    func clear() {
        samples = []
        setAccessibilityLabel(placeholder)
        needsDisplay = true
    }

    private func text(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.studioSecondary,
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: StudioTheme.cardRadius, yRadius: StudioTheme.cardRadius).fill()
        let plot = bounds.insetBy(dx: 44, dy: 28)
        guard let low = samples.min(), let high = samples.max(), plot.width > 20, plot.height > 20 else {
            let message = text(placeholder)
            message.draw(at: NSPoint(x: bounds.midX - message.size().width / 2, y: bounds.midY))
            return
        }
        let isFlat = high - low < 1e-9
        let count = isFlat ? 1 : min(max(Int(Double(samples.count).squareRoot()), 5), 30)
        var bins = [Int](repeating: 0, count: count)
        for sample in samples {
            let index = isFlat ? 0 : Int((sample - low) / (high - low) * Double(count))
            bins[min(max(index, 0), count - 1)] += 1
        }
        let tallest = max(bins.max() ?? 1, 1)
        let width = plot.width / CGFloat(count)
        StudioTheme.accent.setFill()
        for (index, amount) in bins.enumerated() where amount > 0 {
            let height = plot.height * CGFloat(amount) / CGFloat(tallest)
            let bar = NSRect(x: plot.minX + width * CGFloat(index), y: plot.minY, width: width, height: height)
            NSBezierPath(rect: bar.insetBy(dx: 1, dy: 0)).fill()
            let label = text("\(amount)")
            label.draw(at: NSPoint(x: bar.midX - label.size().width / 2, y: bar.maxY + 2))
        }
        if !isFlat {
            let mean = samples.reduce(0, +) / Double(samples.count)
            let x = plot.minX + plot.width * CGFloat((mean - low) / (high - low))
            let line = NSBezierPath()
            line.move(to: NSPoint(x: x, y: plot.minY))
            line.line(to: NSPoint(x: x, y: plot.maxY))
            line.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.labelColor.setStroke()
            line.stroke()
        }
        let ticks = isFlat ? [(low, plot.midX)] : (0...4).map {
            (low + (high - low) * Double($0) / 4, plot.minX + plot.width * CGFloat($0) / 4)
        }
        for (value, x) in ticks {
            let label = text(EngineeringFormatter.format(value, unit: "V", precision: 3))
            label.draw(at: NSPoint(x: x - label.size().width / 2, y: plot.minY - 16))
        }
    }
}

/// One digital waveform per row: high at the top, low at the bottom and high impedance dashed between.
@MainActor
private final class TimingDiagramView: NSView {
    private static let rowHeight: CGFloat = 30
    private static let axisHeight: CGFloat = 22
    private static let nameWidth: CGFloat = 130
    private var capture: LogicCapture?
    private var height: NSLayoutConstraint!

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        height = heightAnchor.constraint(equalToConstant: 120)
        height.isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Logic timing diagram")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ capture: LogicCapture) {
        self.capture = capture
        height.constant = Self.axisHeight + Self.rowHeight * CGFloat(capture.traces.count) + 8
        setAccessibilityLabel("Timing of \(capture.traces.map(\.name).joined(separator: ", "))")
        needsDisplay = true
    }

    func clear() {
        capture = nil
        height.constant = 120
        setAccessibilityLabel("Logic timing diagram")
        needsDisplay = true
    }

    private func draw(_ string: String, at point: NSPoint, color: NSColor = .studioSecondary, width: CGFloat = 200) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: color,
            .paragraphStyle: style,
        ]).draw(in: NSRect(x: point.x, y: point.y, width: width, height: 14))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: StudioTheme.cardRadius, yRadius: StudioTheme.cardRadius).fill()
        guard let capture, capture.duration > 0 else {
            draw("Choose channels, then capture.", at: NSPoint(x: 12, y: 12), width: bounds.width - 24)
            return
        }
        let left = Self.nameWidth
        let width = bounds.width - left - 36
        guard width > 20 else { return }
        func position(_ time: Double) -> CGFloat {
            (left + width * CGFloat(time / capture.duration)).rounded() + 0.5
        }
        for tick in 0...4 {
            let time = capture.duration * Double(tick) / 4
            let x = position(time)
            NSColor.separatorColor.setFill()
            NSRect(x: x, y: Self.axisHeight, width: 0.5, height: bounds.height - Self.axisHeight - 4).fill()
            draw(EngineeringFormatter.format(time, unit: "s"), at: NSPoint(x: x - 18, y: 5), width: 56)
        }
        for (row, trace) in capture.traces.enumerated() {
            let top = Self.axisHeight + Self.rowHeight * CGFloat(row) + 6.5
            let bottom = top + Self.rowHeight - 12
            draw(trace.name, at: NSPoint(x: 10, y: top + 2), color: .labelColor, width: left - 46)
            draw("H", at: NSPoint(x: left - 14, y: top - 5))
            draw("L", at: NSPoint(x: left - 14, y: bottom - 9))

            let path = NSBezierPath()
            path.lineWidth = 1.5
            let floating = NSBezierPath()
            floating.setLineDash([3, 3], count: 2, phase: 0)
            var previous: CGFloat?
            for (index, transition) in trace.transitions.enumerated() {
                let start = position(transition.time)
                let next = index + 1 < trace.transitions.count ? trace.transitions[index + 1].time : capture.duration
                let end = position(next)
                guard let isHigh = transition.state.isHigh else {
                    let middle = (top + bottom) / 2
                    floating.move(to: NSPoint(x: start, y: middle))
                    floating.line(to: NSPoint(x: end, y: middle))
                    previous = nil
                    continue
                }
                let level = isHigh ? top : bottom
                if let previous {
                    path.move(to: NSPoint(x: start, y: previous))
                    path.line(to: NSPoint(x: start, y: level))
                }
                path.move(to: NSPoint(x: start, y: level))
                path.line(to: NSPoint(x: end, y: level))
                previous = level
            }
            NSColor.systemGreen.setStroke()
            path.stroke()
            NSColor.studioSecondary.setStroke()
            floating.stroke()
        }
    }
}
