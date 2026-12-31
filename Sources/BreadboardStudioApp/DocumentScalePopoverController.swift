import AppKit
import CircuitCore

/// The status bar's popover for what a grid square stands for, and the unit it is shown in.
@MainActor
final class DocumentScalePopoverController: NSObject, NSTextFieldDelegate {
    private let viewModel: StudioViewModel
    private let popover = NSPopover()
    private let units = GlassSegmentedControl(LengthUnit.allCases.map { .init($0.symbol, toolTip: $0.displayName) })
    private let spacing = NSTextField()
    private let unitLabel = UI.label("", size: 11, color: .secondaryLabelColor)
    private var reset: ActionButton!

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init()

        units.setAccessibilityLabel("Units")
        units.onSelect = { [weak self] index in
            guard let self else { return }
            var value = self.viewModel.document.resolvedUnits
            value.unit = LengthUnit.allCases[index]
            self.apply(value)
        }
        spacing.alignment = .right
        spacing.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        spacing.delegate = self
        spacing.target = self
        spacing.action = #selector(commitSpacing)
        spacing.setAccessibilityLabel("One grid square")
        spacing.translatesAutoresizingMaskIntoConstraints = false
        spacing.widthAnchor.constraint(equalToConstant: 80).isActive = true
        reset = ActionButton("2.54 mm Pitch") { [weak self] in
            guard let self else { return }
            var value = self.viewModel.document.resolvedUnits
            value.millimetresPerSquare = DocumentUnits.pitchMillimetres
            self.apply(value)
        }
        reset.controlSize = .small

        let row = UI.stack([UI.label("Grid square", size: 12), UI.spacer(), spacing, unitLabel], spacing: 6)
        let column = NSStackView(views: [units, row, reset])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 10
        column.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        column.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24).isActive = true
        units.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24).isActive = true

        let controller = NSViewController()
        controller.view = FlippedView()
        UI.pin(column, to: controller.view)
        column.widthAnchor.constraint(equalToConstant: 230).isActive = true
        popover.contentViewController = controller
        popover.behavior = .transient
        sync()
        popover.contentSize = column.fittingSize
    }

    func show(relativeTo view: NSView) {
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    private func sync() {
        let value = viewModel.document.resolvedUnits
        units.selectedSegment = LengthUnit.allCases.firstIndex(of: value.unit) ?? 0
        spacing.stringValue = value.number(ofSquares: 1)
        unitLabel.stringValue = value.unit.symbol
        reset.isEnabled = value.millimetresPerSquare != DocumentUnits.pitchMillimetres
    }

    private func apply(_ value: DocumentUnits) {
        var updated = viewModel.document
        updated.resolvedUnits = value
        viewModel.applyDocumentChange(updated)
        sync()
    }

    @objc private func commitSpacing() {
        var value = viewModel.document.resolvedUnits
        let text = spacing.stringValue.replacingOccurrences(of: ",", with: ".")
        // Unreadable or unchanged text puts the current value back.
        guard let number = Double(text.trimmingCharacters(in: .whitespaces)), number.isFinite, number > 0,
              spacing.stringValue != value.number(ofSquares: 1) else { return sync() }
        value.millimetresPerSquare = DocumentUnits.sanitised(number * value.unit.millimetresPerUnit)
        apply(value)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commitSpacing()
    }
}
