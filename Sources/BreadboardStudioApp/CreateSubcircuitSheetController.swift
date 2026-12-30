import AppKit
import CircuitCore

private struct PinDraft {
    let componentID: UUID
    let componentLabel: String
    let pinID: String
    var externalLabel: String
    var exposed: Bool
    var side: SubcircuitPinSide
}

/// Packages the selected parts as a reusable Custom IC.
@MainActor
final class CreateSubcircuitSheetController: StudioSheetController, NSTextFieldDelegate {
    private let viewModel: StudioViewModel
    private let name = NSTextField(string: "My Custom IC")
    private let summary = NSTextField(string: "Reusable subcircuit packaged from selection.")
    private let exposedLabel = UI.label("", size: 11, color: .secondaryLabelColor, mono: true)
    private var replace: ActionCheckbox!
    private var create: ActionButton!
    private var drafts: [PinDraft] = []
    private var replaceSelection = true

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(size: NSSize(width: 560, height: 500))
        drafts = makeDrafts()
        build()
        validate()
        window?.initialFirstResponder = name
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func makeDrafts() -> [PinDraft] {
        var drafts: [PinDraft] = []
        for (index, component) in viewModel.selectedComponentsList.enumerated() {
            guard let descriptor = viewModel.document.descriptor(for: component.typeID) else { continue }
            for pin in descriptor.pins {
                drafts.append(PinDraft(
                    componentID: component.id,
                    componentLabel: component.label,
                    pinID: pin.id,
                    externalLabel: "\(component.label)_\(pin.label)",
                    exposed: drafts.count < 8,
                    side: index % 2 == 0 ? .left : .right
                ))
            }
        }
        return drafts
    }

    private func build() {
        let titles = UI.stack([
            UI.label("Package as Custom IC", size: 16, weight: .bold),
            UI.label("\(viewModel.selection.componentIDs.count) selected component(s) will be encapsulated into a reusable chip.",
                     size: 11.5, color: .secondaryLabelColor),
        ], .vertical, spacing: 2)
        let header = UI.stack([UI.image("shippingbox.fill", size: 20, color: StudioTheme.accent), titles, UI.spacer()], spacing: 10)

        name.placeholderString = "e.g. LED Driver, Half Adder"
        name.delegate = self
        summary.placeholderString = "Short description"
        let metadata = NSGridView(views: [
            [UI.label("IC Name", size: 12, weight: .medium), name],
            [UI.label("Summary", size: 12, weight: .medium), summary],
        ])
        metadata.column(at: 0).width = 72
        metadata.rowSpacing = 8

        let pinRows = drafts.indices.map(pinRow)
        let list = drafts.isEmpty
            ? [UI.label("Select one or more components on the canvas first.", size: 12, color: .secondaryLabelColor) as NSView]
            : pinRows
        let pinScroll = UI.scroll(UI.column(list, spacing: 6, insets: NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)))
        pinScroll.borderType = .bezelBorder
        pinScroll.heightAnchor.constraint(equalToConstant: 230).isActive = true

        replace = ActionCheckbox("Replace selection with the new Custom IC instance", isOn: true) { [weak self] in
            self?.replaceSelection = $0
        }

        let cancel = ActionButton("Cancel") { [weak self] in self?.dismiss() }
        cancel.keyEquivalent = "\u{1b}"
        create = ActionButton("Create Custom IC") { [weak self] in self?.commit() }
        create.keyEquivalent = "\r"

        install(UI.column([
            header, UI.divider(), metadata,
            UI.stack([UI.label("EXPOSED PACKAGE PINS", size: StudioMetrics.sectionHeaderSize, weight: .semibold, color: .secondaryLabelColor), UI.spacer(), exposedLabel]),
            pinScroll, replace, UI.divider(),
            UI.stack([UI.spacer(), cancel, create]),
        ], spacing: StudioMetrics.spaceLG, insets: StudioMetrics.sheetInsets))
    }

    private func pinRow(_ index: Int) -> NSView {
        let draft = drafts[index]
        let field = CommitField(draft.externalLabel, placeholder: "Pin Label")
        field.onEdit = { [weak self] in self?.drafts[index].externalLabel = $0 }
        field.isEnabled = draft.exposed
        let side = ChoicePopUp([SubcircuitPinSide.left, .right], selected: draft.side, title: { $0 == .left ? "Left" : "Right" }) {
            [weak self] in self?.drafts[index].side = $0
        }
        side.controlSize = .small
        side.isEnabled = draft.exposed
        let exposed = ActionCheckbox("", isOn: draft.exposed) { [weak self] isOn in
            self?.drafts[index].exposed = isOn
            field.isEnabled = isOn
            side.isEnabled = isOn
            self?.validate()
        }
        exposed.setAccessibilityLabel("Expose \(draft.componentLabel).\(draft.pinID)")
        let id = UI.label("\(draft.componentLabel).\(draft.pinID)", size: 11.5, color: .secondaryLabelColor, mono: true)
        id.translatesAutoresizingMaskIntoConstraints = false
        id.widthAnchor.constraint(equalToConstant: 110).isActive = true
        return UI.stack([exposed, id, field, side], spacing: 10)
    }

    func controlTextDidChange(_ notification: Notification) { validate() }

    private func validate() {
        let count = drafts.filter(\.exposed).count
        exposedLabel.stringValue = "\(count) selected"
        create.isEnabled = count > 0 && !name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func commit() {
        let mappings = drafts.enumerated().compactMap { index, draft -> SubcircuitPinMapping? in
            guard draft.exposed else { return nil }
            let label = draft.externalLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            return SubcircuitPinMapping(
                externalPinID: "p\(index + 1)_\(draft.pinID)",
                externalLabel: label.isEmpty ? draft.pinID.uppercased() : label,
                internalComponentID: draft.componentID,
                internalPinID: draft.pinID,
                side: draft.side
            )
        }
        viewModel.createSubcircuit(name: name.stringValue, summary: summary.stringValue,
                                   pinMappings: mappings, replaceSelection: replaceSelection)
        dismiss()
    }
}
