import AppKit
import CircuitCore
import CircuitEngine
import UniformTypeIdentifiers

/// The drawer's logic analyzer: captures live nets and MCU pins from power-on, decodes them and
/// exports the capture as VCD.
@MainActor
final class LogicAnalyzerPanelView: FlippedView {
    private enum Decoder: String, CaseIterable {
        case pwm = "PWM"
        case uart = "UART"
        case spi = "SPI"
        case i2c = "I²C"
    }

    private struct Signal {
        var name: String
        var probe: AnalysisProbe
        /// Picked by default: MCU pins, logic probes and clocks.
        var isDigital: Bool
    }

    private static let digitalTypes: Set<String> = [
        "raspberry_pi_4", "raspberry_pi_pico", "arduino_uno_r3", "esp32_devkit",
        "logic_probe", "clock_generator",
    ]
    private static let durations: [(title: String, seconds: Double)] = [
        ("1 ms", 0.001), ("10 ms", 0.01), ("100 ms", 0.1), ("1 s", 1), ("5 s", 5),
    ]
    private static let baudRates = [1200.0, 2400, 4800, 9600, 19200, 38400, 57600, 115200]

    private let viewModel: StudioViewModel
    private let channelsButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let durationPopUp = NSPopUpButton()
    private let decoderPopUp = NSPopUpButton()
    private let lineAPopUp = NSPopUpButton()
    private let lineBPopUp = NSPopUpButton()
    private let misoPopUp = NSPopUpButton()
    private let selectPopUp = NSPopUpButton()
    private let baudPopUp = NSPopUpButton()
    private let spiModePopUp = NSPopUpButton()
    private var captureButton: ActionButton!
    private var exportButton: ActionButton!
    private let status = UI.label("", size: 11, color: .secondaryLabelColor)
    private let waveforms = LogicWaveformView()

    private var signals: [Signal] = []
    private var checked: Set<AnalysisProbe> = []
    private var hasChosenChannels = false
    private var seenDocument: CircuitDocument?
    private var capture: LogicCapture?
    private var captureProbes: [AnalysisProbe] = []
    private var capturedDocument: CircuitDocument?
    private var capturedStep = 0.0
    private var captureTask: Task<Void, Never>?

    private var decoder: Decoder { Decoder.allCases[max(0, decoderPopUp.indexOfSelectedItem)] }

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        durationPopUp.addItems(withTitles: Self.durations.map(\.title))
        durationPopUp.selectItem(at: 2)
        decoderPopUp.addItems(withTitles: Decoder.allCases.map(\.rawValue))
        baudPopUp.addItems(withTitles: Self.baudRates.map { "\(Int($0)) baud" })
        baudPopUp.selectItem(at: 3)
        spiModePopUp.addItems(withTitles: (0...3).map { "Mode \($0)" })
        for popUp in [channelsButton, durationPopUp, decoderPopUp, lineAPopUp, lineBPopUp, misoPopUp,
                      selectPopUp, baudPopUp, spiModePopUp] {
            popUp.controlSize = .small
            popUp.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            popUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        channelsButton.setAccessibilityLabel("Channels")
        durationPopUp.toolTip = "Capture length from power-on"
        for popUp in [decoderPopUp, lineAPopUp, lineBPopUp, misoPopUp, selectPopUp, baudPopUp, spiModePopUp] {
            popUp.target = self
            popUp.action = #selector(decoderChanged)
        }

        captureButton = ActionButton("Capture", symbol: "record.circle") { [weak self] in self?.runCapture() }
        captureButton.controlSize = .small
        exportButton = ActionButton("Export .vcd…", symbol: "square.and.arrow.up") { [weak self] in self?.export() }
        exportButton.controlSize = .small
        exportButton.isEnabled = false

        let controls = UI.stack(
            [channelsButton, durationPopUp, captureButton, UI.spacer(), exportButton], spacing: 6)
        let decoding = UI.stack(
            [decoderPopUp, lineAPopUp, lineBPopUp, misoPopUp, selectPopUp, baudPopUp, spiModePopUp, status, UI.spacer()],
            spacing: 6)
        let scroll = UI.scroll(waveforms)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        UI.pin(UI.column([controls, decoding, scroll], spacing: 5), to: self,
               insets: NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10))
        layoutDecoderControls()
    }

    /// Re-reads the circuit's signals when the document has changed.
    func update() {
        let document = viewModel.document
        guard document != seenDocument else { return }
        seenDocument = document
        rebuildSignals(document)
        if capturedDocument != nil, capturedDocument != document {
            status.stringValue = "Circuit changed since this capture."
        }
    }

    private func rebuildSignals(_ document: CircuitDocument) {
        let parts = Dictionary(document.components.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func definition(_ pin: ElectricalNet.Pin) -> PinDefinition? {
            parts[pin.componentID].flatMap { document.descriptor(for: $0.typeID) }?.pins.first { $0.id == pin.pinID }
        }
        /// A signal pin of an MCU, logic probe or clock; a board's power pins do not count.
        func isDigital(_ pin: ElectricalNet.Pin) -> Bool {
            guard Self.digitalTypes.contains(parts[pin.componentID]?.typeID ?? ""),
                  let role = definition(pin)?.role else { return false }
            return role != .powerPositive && role != .ground
        }
        signals = CircuitSimulator.electricalNets(document: document).compactMap { net in
            guard net.name != "GND", let first = net.pins.first else { return nil }
            let digital = net.pins.first(where: isDigital)
            let pin = digital ?? first
            var name = net.name
            if digital != nil, let part = parts[pin.componentID] {
                name = "\(part.label).\(definition(pin)?.label ?? pin.pinID)"
            }
            return Signal(name: name, probe: .pin(componentID: pin.componentID, pinID: pin.pinID), isDigital: digital != nil)
        }
        checked.formIntersection(signals.map(\.probe))
        if !hasChosenChannels || checked.isEmpty {
            var initial = signals.filter(\.isDigital)
            if initial.isEmpty { initial = Array(signals.prefix(4)) }
            checked = Set(initial.prefix(8).map(\.probe))
        }
        rebuildChannelMenu()
        fillLine(lineAPopUp, fallback: 0)
        fillLine(lineBPopUp, fallback: 1)
        fillLine(misoPopUp, fallback: nil)
        fillLine(selectPopUp, fallback: nil)
        captureButton.isEnabled = !signals.isEmpty && captureTask == nil
        waveforms.placeholder = signals.isEmpty
            ? "Wire up an MCU pin, clock or logic probe to capture it."
            : "Press Capture to record the circuit from power-on."
    }

    private func rebuildChannelMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Channels (\(checked.count))", action: nil, keyEquivalent: ""))
        for (index, signal) in signals.enumerated() {
            let item = NSMenuItem(title: signal.name, action: #selector(toggleChannel), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = checked.contains(signal.probe) ? .on : .off
            menu.addItem(item)
        }
        channelsButton.menu = menu
    }

    @objc private func toggleChannel(_ item: NSMenuItem) {
        guard signals.indices.contains(item.tag) else { return }
        let probe = signals[item.tag].probe
        hasChosenChannels = true
        if checked.remove(probe) == nil {
            guard checked.count < LogicAnalyzerEngine.maximumChannels else {
                status.stringValue = "At most \(LogicAnalyzerEngine.maximumChannels) channels."
                return
            }
            checked.insert(probe)
        }
        rebuildChannelMenu()
    }

    /// A decoder line pop-up: "—" then every signal, keeping the current choice.
    private func fillLine(_ popUp: NSPopUpButton, fallback: Int?) {
        let previous = popUp.selectedItem?.representedObject as? AnalysisProbe
        let prefix = popUp === lineAPopUp ? "A" : popUp === lineBPopUp ? "B" : popUp === misoPopUp ? "MISO" : "CS"
        popUp.removeAllItems()
        popUp.menu?.addItem(NSMenuItem(title: "\(prefix): —", action: nil, keyEquivalent: ""))
        for signal in signals {
            let item = NSMenuItem(title: "\(prefix): \(signal.name)", action: nil, keyEquivalent: "")
            item.representedObject = signal.probe
            popUp.menu?.addItem(item)
        }
        if let previous, let index = signals.firstIndex(where: { $0.probe == previous }) {
            popUp.selectItem(at: index + 1)
        } else if let fallback, signals.indices.contains(fallback) {
            popUp.selectItem(at: fallback + 1)
        }
    }

    private func line(_ popUp: NSPopUpButton) -> AnalysisProbe? {
        popUp.selectedItem?.representedObject as? AnalysisProbe
    }

    private var decoderLines: [AnalysisProbe] {
        let popUps: [NSPopUpButton]
        switch decoder {
        case .pwm: popUps = []
        case .uart: popUps = [lineAPopUp]
        case .spi: popUps = [lineAPopUp, lineBPopUp, misoPopUp, selectPopUp]
        case .i2c: popUps = [lineAPopUp, lineBPopUp]
        }
        return popUps.compactMap(line)
    }

    private func layoutDecoderControls() {
        let decoder = decoder
        lineAPopUp.isHidden = decoder == .pwm
        lineBPopUp.isHidden = decoder == .pwm || decoder == .uart
        misoPopUp.isHidden = decoder != .spi
        selectPopUp.isHidden = decoder != .spi
        spiModePopUp.isHidden = decoder != .spi
        baudPopUp.isHidden = decoder != .uart
        lineAPopUp.toolTip = decoder == .uart ? "TX line" : decoder == .spi ? "SCK" : "SCL"
        lineBPopUp.toolTip = decoder == .spi ? "MOSI" : "SDA"
    }

    @objc private func decoderChanged() {
        layoutDecoderControls()
        if capture != nil, !decoderLines.allSatisfy(captureProbes.contains) {
            status.stringValue = "Capture again to include the decoder's lines."
        }
        showCapture()
    }

    /// Each sample is a solver step, so take only as many as the decoder needs.
    private func sampleCount(duration: Double) -> Double {
        switch decoder {
        case .pwm: return 2_000
        case .uart:
            let baud = Self.baudRates[max(0, baudPopUp.indexOfSelectedItem)]
            return min(max((duration * baud * 8).rounded(.up), 2_000), 20_000)
        case .spi, .i2c: return 10_000
        }
    }

    private func runCapture() {
        var probes = signals.map(\.probe).filter(checked.contains)
        for probe in decoderLines where !probes.contains(probe) { probes.append(probe) }
        guard !probes.isEmpty, probes.count <= LogicAnalyzerEngine.maximumChannels else {
            status.stringValue = "Choose 1 to \(LogicAnalyzerEngine.maximumChannels) channels."
            return
        }
        let names = Dictionary(signals.map { ($0.probe, $0.name) }, uniquingKeysWith: { a, _ in a })
        let channels = probes.map { LogicChannel(name: names[$0] ?? "?", probe: $0) }
        let document = viewModel.document
        let duration = Self.durations[max(0, durationPopUp.indexOfSelectedItem)].seconds
        let step = duration / sampleCount(duration: duration)
        captureButton.isEnabled = false
        status.stringValue = "Capturing…"
        captureTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                LogicAnalyzerEngine.capture(document: document, channels: channels, duration: duration, timeStep: step)
            }.value
            guard let self else { return }
            captureTask = nil
            captureButton.isEnabled = !signals.isEmpty
            guard let result else {
                status.stringValue = "Nothing captured: a channel reads no voltage."
                return
            }
            capture = result
            captureProbes = probes
            capturedDocument = document
            capturedStep = step
            exportButton.isEnabled = true
            status.stringValue = "\(result.traces.count) channels, \(EngineeringFormatter.format(result.duration, unit: "s"))"
            showCapture()
        }
    }

    private func showCapture() {
        guard let capture else { return }
        func trace(_ popUp: NSPopUpButton) -> LogicTrace? {
            line(popUp).flatMap(captureProbes.firstIndex(of:)).map { capture.traces[$0] }
        }
        func row(_ popUp: NSPopUpButton) -> Int? {
            line(popUp).flatMap(captureProbes.firstIndex(of:))
        }
        var badges: [LogicBadge] = []
        switch decoder {
        case .pwm:
            break
        case .uart:
            let baud = Self.baudRates[max(0, baudPopUp.indexOfSelectedItem)]
            if let data = trace(lineAPopUp), let index = row(lineAPopUp) {
                badges = LogicBadge.uart(LogicAnalyzerEngine.decodeUART(data, baudRate: baud), baud: baud, row: index)
                if capturedStep > 1 / (4 * baud) {
                    status.stringValue = "Capture again: fewer than 4 samples per bit."
                }
            }
        case .spi:
            if let clock = trace(lineAPopUp), let mosi = trace(lineBPopUp), let index = row(lineBPopUp) {
                let mode = spiModePopUp.indexOfSelectedItem
                let words = LogicAnalyzerEngine.decodeSPI(
                    clock: clock, mosi: mosi, miso: trace(misoPopUp), chipSelect: trace(selectPopUp),
                    cpol: mode >= 2, cpha: mode % 2 == 1
                )
                badges = LogicBadge.spi(words, row: index, end: capture.duration)
            }
        case .i2c:
            if let scl = trace(lineAPopUp), let sda = trace(lineBPopUp), let index = row(lineBPopUp) {
                badges = LogicBadge.i2c(LogicAnalyzerEngine.decodeI2C(scl: scl, sda: sda), row: index, end: capture.duration)
            }
        }
        let summaries = capture.traces.map { trace in
            LogicAnalyzerEngine.measurePWM(trace).map {
                "\(EngineeringFormatter.format($0.frequencyHz, unit: "Hz")) · " + String(format: "%.1f%%", $0.dutyCycle * 100)
            }
        }
        waveforms.show(capture, badges: badges, summaries: summaries)
    }

    private func export() {
        guard let capture, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "vcd") ?? .plainText]
        let title = viewModel.document.title.isEmpty ? "capture" : viewModel.document.title
        panel.nameFieldStringValue = "\(title).vcd"
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url, let self else { return }
                do {
                    try VCDExporter.export(capture, date: Date()).write(to: url, atomically: true, encoding: .utf8)
                    self.viewModel.showToast("Exported \(url.lastPathComponent)")
                } catch {
                    NSAlert(error: error).beginSheetModal(for: window)
                }
            }
        }
    }
}

/// One decoded item drawn over the trace it came from.
private struct LogicBadge {
    var row: Int
    var start: Double
    var end: Double
    var text: String
    var isError: Bool

    static func uart(_ frames: [UARTFrame], baud: Double, row: Int) -> [LogicBadge] {
        frames.map { frame in
            let bad = frame.hasFramingError || frame.hasParityError
            var text = String(format: "%02X", frame.byte)
            if (32..<127).contains(frame.byte) { text += " '\(Character(UnicodeScalar(frame.byte)))'" }
            return LogicBadge(row: row, start: frame.startTime, end: frame.startTime + 10 / baud,
                              text: bad ? text + " !" : text, isError: bad)
        }
    }

    static func spi(_ words: [SPIWord], row: Int, end: Double) -> [LogicBadge] {
        words.indices.map { index in
            let word = words[index]
            let next = index + 1 < words.count ? words[index + 1].startTime : end
            let text = String(format: "%02X", word.mosi) + (word.miso.map { String(format: "/%02X", $0) } ?? "")
            return LogicBadge(row: row, start: word.startTime, end: next, text: text, isError: false)
        }
    }

    static func i2c(_ transactions: [I2CTransaction], row: Int, end: Double) -> [LogicBadge] {
        transactions.indices.map { index in
            let item = transactions[index]
            let next = index + 1 < transactions.count ? transactions[index + 1].startTime : end
            let bytes = item.bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            let nak = item.acknowledgements.contains(false)
            let text = String(format: "0x%02X %@ %@", item.address, item.isRead ? "R" : "W", bytes) + (nak ? " NAK" : "")
            return LogicBadge(row: row, start: item.startTime, end: next, text: text, isError: nak)
        }
    }
}

/// Stacked digital waveforms: high at the top of each row, low at the bottom, Z dashed between.
private final class LogicWaveformView: FlippedView {
    private static let rowHeight: CGFloat = 36
    private static let axisHeight: CGFloat = 18
    private static let nameWidth: CGFloat = 120

    var placeholder = "" { didSet { needsDisplay = true } }
    private var capture: LogicCapture?
    private var badges: [LogicBadge] = []
    private var summaries: [String?] = []
    private var height: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        height = heightAnchor.constraint(equalToConstant: 110)
        height.isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Logic timing diagram")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ capture: LogicCapture, badges: [LogicBadge], summaries: [String?]) {
        self.capture = capture
        self.badges = badges
        self.summaries = summaries
        height.constant = max(110, Self.axisHeight + Self.rowHeight * CGFloat(capture.traces.count) + 6)
        let decoded = badges.map(\.text).joined(separator: ", ")
        setAccessibilityLabel("Timing of \(capture.traces.map(\.name).joined(separator: ", ")). \(decoded)")
        needsDisplay = true
    }

    private func text(_ string: String, size: CGFloat = 10, color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .medium),
            .foregroundColor: color,
            .paragraphStyle: style,
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        StudioTheme.scopeBackground.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: StudioTheme.controlRadius, yRadius: StudioTheme.controlRadius).fill()
        let dim = NSColor.white.withAlphaComponent(0.55)
        guard let capture, capture.duration > 0 else {
            text(placeholder, size: 11.5, color: dim).draw(in: NSRect(x: 12, y: 12, width: bounds.width - 24, height: 16))
            return
        }
        let left = Self.nameWidth
        let width = bounds.width - left - 10
        guard width > 20 else { return }
        func position(_ time: Double) -> CGFloat {
            left + width * CGFloat(min(max(time / capture.duration, 0), 1))
        }
        for tick in 0...4 {
            let time = capture.duration * Double(tick) / 4
            let x = position(time).rounded() + 0.5
            StudioTheme.scopeGridMinor.setFill()
            NSRect(x: x, y: Self.axisHeight, width: 0.5, height: bounds.height - Self.axisHeight - 4).fill()
            let label = text(EngineeringFormatter.format(time, unit: "s"), size: 9, color: dim)
            label.draw(at: NSPoint(x: min(x - label.size().width / 2, bounds.width - label.size().width - 4), y: 4))
        }
        for (row, trace) in capture.traces.enumerated() {
            let rowTop = Self.axisHeight + Self.rowHeight * CGFloat(row)
            // Badges sit in the top of the row, above the waveform.
            let top = rowTop + 17.5
            let bottom = rowTop + Self.rowHeight - 4.5
            text(trace.name, color: .white).draw(in: NSRect(x: 8, y: rowTop + 8, width: left - 14, height: 14))
            if summaries.indices.contains(row), let summary = summaries[row] {
                text(summary, size: 8.5, color: dim).draw(in: NSRect(x: 8, y: rowTop + 21, width: left - 12, height: 12))
            }

            let path = NSBezierPath()
            let floating = NSBezierPath()
            floating.setLineDash([3, 3], count: 2, phase: 0)
            var previous: CGFloat?
            for (index, transition) in trace.transitions.enumerated() {
                let start = position(transition.time)
                let next = index + 1 < trace.transitions.count ? trace.transitions[index + 1].time : capture.duration
                let end = position(next)
                guard let isHigh = transition.state.isHigh else {
                    floating.move(to: NSPoint(x: start, y: (top + bottom) / 2))
                    floating.line(to: NSPoint(x: end, y: (top + bottom) / 2))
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
            path.lineWidth = 1.5
            NSColor.systemGreen.setStroke()
            path.stroke()
            dim.setStroke()
            floating.stroke()
        }

        var drawnUpTo: [Int: CGFloat] = [:]
        for badge in badges where badge.row < capture.traces.count {
            let label = text(badge.text, size: 9, color: .white)
            let start = position(badge.start)
            guard start >= drawnUpTo[badge.row, default: 0] else { continue }
            let fit = max(position(badge.end) - start - 1, 0)
            let boxWidth = min(label.size().width + 8, max(fit, 14))
            let box = NSRect(x: start, y: Self.axisHeight + Self.rowHeight * CGFloat(badge.row) + 1, width: boxWidth, height: 13)
            (badge.isError ? NSColor.systemRed : NSColor.systemIndigo).withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
            label.draw(in: box.insetBy(dx: 4, dy: 1))
            drawnUpTo[badge.row] = box.maxX + 1
        }
    }
}
