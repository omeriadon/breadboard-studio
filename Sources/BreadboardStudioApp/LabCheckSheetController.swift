import AppKit
import CircuitCore
import CircuitEngine

/// Grades the circuit on the canvas against a guided lab's objectives.
@MainActor
final class LabCheckSheetController: StudioSheetController {
    private static var current: LabCheckSheetController?

    private let viewModel: StudioViewModel
    private let results = NSStackView()
    private let progress = UI.label("", size: 12, color: .secondaryLabelColor, digits: true)
    private var lab: CircuitLab
    private var generation = 0

    /// Shows the sheet on the studio window, unless that window already has one.
    static func present(viewModel: StudioViewModel) {
        guard let parent = NSApp.mainWindow, parent.attachedSheet == nil,
              let lab = viewModel.activeLabID.flatMap(CircuitLabs.lab(id:)) ?? CircuitLabs.all.first else { return }
        let controller = LabCheckSheetController(viewModel: viewModel, lab: lab)
        controller.onClose = { current = nil }
        current = controller
        controller.present(on: parent)
    }

    private init(viewModel: StudioViewModel, lab: CircuitLab) {
        self.viewModel = viewModel
        self.lab = lab
        super.init(size: NSSize(width: 560, height: 480))
        build()
        check()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        let picker = ChoicePopUp(CircuitLabs.all.map(\.id), selected: lab.id,
                                 title: { CircuitLabs.lab(id: $0)?.title ?? $0 }) { [weak self] id in
            guard let self, let chosen = CircuitLabs.lab(id: id) else { return }
            lab = chosen
            check()
        }
        picker.setAccessibilityLabel("Lab")

        results.orientation = .vertical
        results.alignment = .leading
        results.spacing = 10
        results.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UI.scroll(results)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.borderType = .bezelBorder

        let again = ActionButton("Check Again", symbol: "arrow.clockwise") { [weak self] in self?.check() }
        again.keyEquivalent = "\r"
        let done = ActionButton("Done", symbol: "checkmark") { [weak self] in self?.dismiss() }

        install(UI.column([
            UI.stack([UI.label("Check Lab Work", size: 16, weight: .bold), UI.spacer(), picker]),
            progress,
            scroll,
            UI.stack([UI.spacer(), done, again]),
        ], spacing: StudioMetrics.spaceLG, insets: StudioMetrics.sheetInsets))
    }

    private func check() {
        generation += 1
        let run = generation
        let lab = lab
        let document = viewModel.document
        let live = viewModel.hasLiveReadings ? viewModel.snapshot : nil
        progress.stringValue = "Checking…"
        show([])
        Task { [weak self] in
            let report = await Task.detached {
                let snapshot = live ?? CircuitSimulator().solveDC(document: document)
                return LabVerifier.evaluate(lab: lab, document: document, snapshot: snapshot)
            }.value
            // A newer check replaces this one.
            guard let self, run == generation else { return }
            progress.stringValue = report.isComplete
                ? "Lab complete"
                : "\(report.results.filter(\.passed).count) of \(report.results.count) objectives met"
            show(report.results)
        }
    }

    private func show(_ objectives: [LabObjectiveResult]) {
        for view in results.arrangedSubviews {
            view.removeFromSuperview()
        }
        for result in objectives {
            let image = UI.image(result.passed ? "checkmark.circle.fill" : "circle", size: 14,
                                 color: result.passed ? .systemGreen : .secondaryLabelColor)
            image.setAccessibilityLabel(result.passed ? "Met" : "Not met")
            let text = UI.column([
                UI.wrapping(result.objective.title, size: 12.5, color: .labelColor),
                UI.wrapping("Measured \(result.measuredText). Target \(result.targetText).", size: 11),
            ], spacing: 2)
            text.setContentHuggingPriority(.init(1), for: .horizontal)
            let row = UI.stack([image, text], spacing: 10, alignment: .top,
                               insets: NSEdgeInsets(top: 6, left: 10, bottom: 0, right: 10))
            results.addArrangedSubview(row)
            UI.fill(row, in: results)
        }
    }
}
