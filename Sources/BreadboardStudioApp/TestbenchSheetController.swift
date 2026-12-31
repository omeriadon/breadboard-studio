import AppKit
import CircuitCore
import CircuitEngine
import UniformTypeIdentifiers

private enum CheckKind: String, CaseIterable {
    case dcVoltage = "DC Voltage"
    case dcCurrent = "DC Current"
    case transient = "Transient"
    case ac = "AC Response"
    case noDamage = "No Damage"
    case maximumTemperature = "Max Temperature"
}

private enum ACChoice: String, CaseIterable {
    case cutoff = "−3 dB Cutoff (Hz)"
    case passband = "Passband Gain (dB)"
    case gainAt = "Gain at Frequency (dB)"
    case phaseMargin = "Phase Margin (°)"
}

/// Builds a list of pass or fail checks for the circuit and runs them.
@MainActor
final class TestbenchSheetController: StudioSheetController, NSTableViewDataSource, NSTableViewDelegate {
    private static var current: TestbenchSheetController?

    private let viewModel: StudioViewModel
    private let table = NSTableView()
    private let summary = UI.label("", size: 11.5, color: .secondaryLabelColor)
    private let detail = UI.wrapping("Select a check to see what it measured.", size: 11)
    private var report: TestbenchReport?

    private var kind = CheckKind.dcVoltage
    private var measurement = TransientMeasurement.maximum
    private var acChoice = ACChoice.cutoff
    private let kindPopUp = NSPopUpButton()
    private let probePopUp = NSPopUpButton()
    private let partPopUp = NSPopUpButton()
    private let sourcePopUp = NSPopUpButton()
    private let measurementPopUp = NSPopUpButton()
    private let acPopUp = NSPopUpButton()
    private let nameField = NSTextField()
    private let minimumField = NSTextField()
    private let maximumField = NSTextField()
    private let durationField = NSTextField(string: "20m")
    private let timeStepField = NSTextField(string: "20u")
    private let settleField = NSTextField(string: "0")
    private let startField = NSTextField(string: "1")
    private let endField = NSTextField(string: "100k")
    private let atField = NSTextField(string: "1k")
    private var rows: [String: NSGridRow] = [:]
    private var probes: [AnalysisProbe] = []
    private var parts: [ComponentInstance] = []
    private var sources: [ComponentInstance] = []
    private var runButton: ActionButton!
    private var removeButton: ActionButton!

    /// Shows the sheet on the studio window, unless that window already has one.
    static func present(viewModel: StudioViewModel) {
        guard let parent = NSApp.mainWindow, parent.attachedSheet == nil else { return }
        let controller = TestbenchSheetController(viewModel: viewModel)
        controller.onClose = { current = nil }
        current = controller
        controller.present(on: parent)
    }

    private init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(size: NSSize(width: 720, height: 720))
        build()
        fillChoices()
        kindChanged()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Layout

    private func build() {
        for (id, title, width) in [("state", "", 24.0), ("name", "Check", 250), ("expected", "Expected", 200), ("measured", "Measured", 140)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Testbench checks")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        scroll.setContentHuggingPriority(.init(1), for: .vertical)

        fill(kindPopUp, CheckKind.allCases.map(\.rawValue))
        fill(measurementPopUp, TransientMeasurement.allCases.map(Self.title))
        measurementPopUp.selectItem(at: TransientMeasurement.allCases.firstIndex(of: measurement) ?? 0)
        fill(acPopUp, ACChoice.allCases.map(\.rawValue))
        kindPopUp.target = self
        kindPopUp.action = #selector(kindChanged)
        acPopUp.target = self
        acPopUp.action = #selector(kindChanged)

        nameField.placeholderString = "Optional"
        minimumField.placeholderString = "No minimum"
        maximumField.placeholderString = "No maximum"

        let entries: [(String, String, NSView)] = [
            ("kind", "Check", kindPopUp),
            ("name", "Name", nameField),
            ("probe", "Probe", probePopUp),
            ("part", "Part", partPopUp),
            ("source", "Signal Source", sourcePopUp),
            ("measurement", "Measure", measurementPopUp),
            ("ac", "Measure", acPopUp),
            ("at", "Frequency (Hz)", atField),
            ("start", "Sweep From (Hz)", startField),
            ("end", "Sweep To (Hz)", endField),
            ("duration", "Duration (s)", durationField),
            ("step", "Time Step (s)", timeStepField),
            ("settle", "Ignore Before (s)", settleField),
            ("minimum", "Minimum", minimumField),
            ("maximum", "Maximum", maximumField),
        ]
        let grid = NSGridView(views: entries.map { entry in
            entry.2.setAccessibilityLabel(entry.1)
            return [UI.label(entry.1, size: 12, weight: .medium), entry.2]
        })
        grid.column(at: 0).width = 120
        grid.column(at: 1).width = 300
        grid.rowSpacing = 6
        for (index, entry) in entries.enumerated() {
            rows[entry.0] = grid.row(at: index)
        }

        let add = ActionButton("Add Check", symbol: "plus") { [weak self] in self?.addCheck() }
        removeButton = ActionButton("Remove", symbol: "trash") { [weak self] in self?.removeSelected() }
        let open = ActionButton("Open…", symbol: "folder") { [weak self] in self?.openTestbench() }
        let save = ActionButton("Save…", symbol: "square.and.arrow.down") { [weak self] in self?.saveTestbench() }
        runButton = ActionButton("Run Checks", symbol: "play.fill") { [weak self] in self?.run() }
        runButton.keyEquivalent = "\r"
        let done = ActionButton("Done", symbol: "checkmark") { [weak self] in self?.dismiss() }

        install(UI.column([
            UI.stack([UI.label("Testbench", size: 16, weight: .bold), UI.spacer(), summary]),
            scroll,
            detail,
            UI.stack([removeButton, UI.spacer(), open, save]),
            UI.divider(),
            grid,
            UI.stack([add, UI.spacer()]),
            UI.divider(),
            UI.stack([UI.spacer(), done, runButton]),
        ], spacing: StudioMetrics.spaceLG, insets: StudioMetrics.sheetInsets))
    }

    private func fill(_ popUp: NSPopUpButton, _ titles: [String]) {
        popUp.removeAllItems()
        for title in titles {
            popUp.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
    }

    private func fillChoices() {
        let document = viewModel.document
        var titles: [String] = []
        var seen: Set<String> = []
        for label in document.netLabels where !label.isGround && seen.insert(label.normalizedName).inserted {
            probes.append(.net(label.name))
            titles.append("Net \(label.name)")
        }
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID), descriptor.simulationModelID != "ground" else { continue }
            parts.append(component)
            if ["voltage_source", "function_generator"].contains(descriptor.simulationModelID) {
                sources.append(component)
            }
            probes.append(.component(component.id))
            titles.append("\(component.label): voltage across")
            for pin in descriptor.pins {
                probes.append(.pin(componentID: component.id, pinID: pin.id))
                titles.append("\(component.label).\(pin.label)")
            }
        }
        fill(probePopUp, titles)
        fill(partPopUp, parts.map(\.label))
        fill(sourcePopUp, sources.map(\.label))
    }

    private static func title(_ measurement: TransientMeasurement) -> String {
        switch measurement {
        case .riseTime: return "Rise Time (s)"
        case .fallTime: return "Fall Time (s)"
        case .overshootPercent: return "Overshoot (%)"
        case .ripple: return "Ripple (V)"
        case .frequency: return "Frequency (Hz)"
        case .dutyCycle: return "Duty Cycle (0 to 1)"
        case .minimum: return "Minimum (V)"
        case .maximum: return "Maximum (V)"
        case .average: return "Average (V)"
        }
    }

    @objc private func kindChanged() {
        kind = CheckKind.allCases[max(0, kindPopUp.indexOfSelectedItem)]
        acChoice = ACChoice.allCases[max(0, acPopUp.indexOfSelectedItem)]
        var shown: Set<String> = ["kind", "name"]
        switch kind {
        case .dcVoltage:
            shown.formUnion(["probe", "minimum", "maximum"])
        case .dcCurrent:
            shown.formUnion(["part", "minimum", "maximum"])
        case .transient:
            shown.formUnion(["probe", "measurement", "duration", "step", "settle", "minimum", "maximum"])
        case .ac:
            shown.formUnion(["source", "probe", "ac", "start", "end", "minimum", "maximum"])
            if acChoice == .gainAt { shown.insert("at") }
        case .noDamage:
            shown.formUnion(["duration", "step"])
        case .maximumTemperature:
            shown.formUnion(["duration", "step", "maximum"])
        }
        for (key, row) in rows {
            row.isHidden = !shown.contains(key)
        }
    }

    // MARK: - Checks

    /// The number in a field, accepting SI prefixes such as `10m` or `4.7k`.
    private func number(_ field: NSTextField) -> Double? {
        SIValue.parse(field.stringValue.trimmingCharacters(in: .whitespaces))
    }

    private func makeCheck() -> CircuitCheck? {
        let probe = probes.indices.contains(probePopUp.indexOfSelectedItem) ? probes[probePopUp.indexOfSelectedItem] : nil
        let range = TestbenchRange(minimum: number(minimumField), maximum: number(maximumField))
        let hasRange = range.minimum != nil || range.maximum != nil
        let duration = number(durationField)
        let step = number(timeStepField)
        switch kind {
        case .dcVoltage:
            guard let probe, hasRange else { return nil }
            return .dcVoltage(probe: probe, range: range)
        case .dcCurrent:
            guard parts.indices.contains(partPopUp.indexOfSelectedItem), hasRange else { return nil }
            return .dcCurrent(componentID: parts[partPopUp.indexOfSelectedItem].id, range: range)
        case .transient:
            guard let probe, let duration, let step, hasRange else { return nil }
            measurement = TransientMeasurement.allCases[max(0, measurementPopUp.indexOfSelectedItem)]
            return .transient(probe: probe, measurement: measurement, duration: duration, timeStep: step,
                              settle: number(settleField) ?? 0, range: range)
        case .ac:
            guard let probe, sources.indices.contains(sourcePopUp.indexOfSelectedItem),
                  let start = number(startField), let end = number(endField), hasRange else { return nil }
            let reading: ACMeasurement
            switch acChoice {
            case .cutoff: reading = .cutoffHz
            case .passband: reading = .passbandGainDB
            case .gainAt:
                guard let frequency = number(atField) else { return nil }
                reading = .gainDB(atHz: frequency)
            case .phaseMargin: reading = .phaseMarginDegrees
            }
            return .ac(sourceComponentID: sources[sourcePopUp.indexOfSelectedItem].id, probe: probe,
                       startHz: start, endHz: end, measurement: reading, range: range)
        case .noDamage:
            guard let step else { return nil }
            return .noDamage(duration: duration, timeStep: step)
        case .maximumTemperature:
            guard let step, let limit = range.maximum else { return nil }
            return .maximumTemperature(limitC: limit, duration: duration, timeStep: step)
        }
    }

    private func addCheck() {
        guard let check = makeCheck() else {
            detail.stringValue = "Fill in the fields shown, including at least one limit, then add the check again."
            return
        }
        let typed = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        let name = typed.isEmpty ? "\(kind.rawValue) \(viewModel.testbench.assertions.count + 1)" : typed
        viewModel.testbench.assertions.append(CircuitAssertion(name: name, check: check))
        nameField.stringValue = ""
        report = nil
        refresh()
    }

    private func removeSelected() {
        guard viewModel.testbench.assertions.indices.contains(table.selectedRow) else { return }
        viewModel.testbench.assertions.remove(at: table.selectedRow)
        report = nil
        refresh()
    }

    private func run() {
        let testbench = viewModel.testbench
        let document = viewModel.document
        runButton.isEnabled = false
        summary.stringValue = "Running…"
        Task { [weak self] in
            let report = await Task.detached { testbench.run(document: document) }.value
            self?.report = report
            self?.refresh()
        }
    }

    private func refresh() {
        let count = viewModel.testbench.assertions.count
        if let report {
            summary.stringValue = "\(report.results.count - report.failures.count) of \(report.results.count) passed"
        } else {
            summary.stringValue = count == 1 ? "1 check" : "\(count) checks"
        }
        runButton.isEnabled = count > 0
        removeButton.isEnabled = table.selectedRow >= 0 && table.selectedRow < count
        table.reloadData()
    }

    // MARK: - Files

    private func saveTestbench() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(viewModel.document.title) Testbench.json"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                try JSONEncoder().encode(viewModel.testbench).write(to: url, options: .atomic)
            } catch {
                detail.stringValue = "Could not save: \(error.localizedDescription)"
            }
        }
    }

    private func openTestbench() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                viewModel.testbench = try JSONDecoder().decode(CircuitTestbench.self, from: Data(contentsOf: url))
                report = nil
                refresh()
            } catch {
                detail.stringValue = "That file is not a testbench."
            }
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { viewModel.testbench.assertions.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let assertion = viewModel.testbench.assertions[row]
        let result = report?.results.first { $0.id == assertion.id }
        switch column?.identifier.rawValue {
        case "state":
            guard let result else { return UI.image("circle.dashed", size: 12) }
            let image = UI.image(result.passed ? "checkmark.circle.fill" : "xmark.circle.fill", size: 12,
                                 color: result.passed ? .systemGreen : .systemRed)
            image.setAccessibilityLabel(result.passed ? "Passed" : "Failed")
            return image
        case "name":
            return UI.label(assertion.name, size: 12)
        case "expected":
            return UI.label(result?.expected ?? "", size: 12, digits: true)
        default:
            return UI.label(result?.measured.map { String(format: "%.6g", $0) } ?? "", size: 12, digits: true)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        let assertions = viewModel.testbench.assertions
        removeButton.isEnabled = assertions.indices.contains(row)
        guard assertions.indices.contains(row) else { return }
        detail.stringValue = report?.results.first { $0.id == assertions[row].id }?.summary ?? "Not run yet."
    }
}
