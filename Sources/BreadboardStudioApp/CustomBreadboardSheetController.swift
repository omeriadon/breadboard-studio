import AppKit
import CircuitCore

/// Builds a breadboard to a chosen size.
@MainActor
final class CustomBreadboardSheetController: StudioSheetController, NSTextFieldDelegate {
    private let viewModel: StudioViewModel
    private let name: NSTextField
    private let columns = NSTextField(string: "40")
    private var stepper: ActionStepper!
    private var topRails = true
    private var bottomRails = true
    private var strips = true
    private var finish: String
    private let count = UI.label("", size: 12, weight: .semibold, digits: true)
    private var create: ActionButton!

    private static let columnRange = 5...100

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        name = NSTextField(string: viewModel.document.nextBreadboardLabel())
        finish = viewModel.settings.breadboardFinish
        super.init(size: NSSize(width: 420, height: 390))
        build()
        validate()
        window?.initialFirstResponder = columns
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        columns.delegate = self
        columns.alignment = .right
        columns.setAccessibilityLabel("Columns")
        columns.translatesAutoresizingMaskIntoConstraints = false
        columns.widthAnchor.constraint(equalToConstant: 56).isActive = true
        stepper = ActionStepper(value: 40, range: 5...100, step: 1) { [weak self] value in
            self?.columns.stringValue = "\(Int(value))"
            self?.validate()
        }

        func check(_ title: String, _ path: ReferenceWritableKeyPath<CustomBreadboardSheetController, Bool>) -> NSView {
            ActionCheckbox(title, isOn: self[keyPath: path]) { [weak self] isOn in
                self?[keyPath: path] = isOn
                self?.validate()
            }
        }
        let finishes = ChoicePopUp(StudioSettings.finishes, selected: finish, title: { $0 }) { [weak self] in
            self?.finish = $0
        }

        let form = NSGridView(views: [
            [UI.label("Label", size: 12, weight: .medium), name],
            [UI.label("Columns (5–100)", size: 12, weight: .medium), UI.stack([columns, stepper], spacing: 6)],
            [UI.label("Power rails", size: 12, weight: .medium), check("Top power rails", \.topRails)],
            [NSGridCell.emptyContentView, check("Bottom power rails", \.bottomRails)],
            [UI.label("Centre", size: 12, weight: .medium), check("Terminal strips", \.strips)],
            [UI.label("Finish", size: 12, weight: .medium), finishes],
        ])
        form.column(at: 0).width = 120
        form.rowSpacing = 10

        let cancel = ActionButton("Cancel") { [weak self] in self?.dismiss() }
        cancel.keyEquivalent = "\u{1b}"
        create = ActionButton("Add Breadboard") { [weak self] in self?.commit() }
        create.keyEquivalent = "\r"

        install(UI.column([
            UI.label("Custom Size Breadboard", size: 16, weight: .bold),
            UI.divider(), form, count, UI.divider(),
            UI.stack([UI.spacer(), cancel, create]),
        ], spacing: 14, insets: NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)))
    }

    func controlTextDidChange(_ notification: Notification) {
        if let value = Int(columns.stringValue), Self.columnRange.contains(value) {
            stepper.doubleValue = Double(value)
        }
        validate()
    }

    private var chosenColumns: Int? {
        Int(columns.stringValue).flatMap { Self.columnRange.contains($0) ? $0 : nil }
    }

    private func board(columns: Int) -> BreadboardInstance {
        let label = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return BreadboardInstance(
            kind: .custom,
            label: label.isEmpty ? viewModel.document.nextBreadboardLabel() : label,
            position: .zero,
            colorTheme: finish,
            customColumns: columns,
            customHasTopPowerRails: topRails,
            customHasBottomPowerRails: bottomRails,
            customHasTerminalStrips: strips
        )
    }

    private func validate() {
        guard let chosenColumns else {
            count.stringValue = "Enter between 5 and 100 columns."
            create.isEnabled = false
            return
        }
        let points = topRails || bottomRails || strips ? board(columns: chosenColumns).spec.holes.count : 0
        count.stringValue = points > 0 ? "\(points) tie-points" : "Choose at least one rail or strip."
        create.isEnabled = points > 0
    }

    private func commit() {
        guard let chosenColumns else { return }
        viewModel.addBreadboard(board(columns: chosenColumns))
        dismiss()
    }
}
