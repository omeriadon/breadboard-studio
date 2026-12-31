import AppKit
import CircuitCore

/// Draws custom parts: symbol, pins, typed properties and footprint. Parts are saved in the document.
@MainActor
final class PartDesignerSheetController: StudioSheetController {
    private static var current: PartDesignerSheetController?

    private let viewModel: StudioViewModel
    private let canvas: PartCanvasView
    private let pickerHolder = NSStackView()
    private let nameField = CommitField("", placeholder: "Part name")
    private let prefixField = CommitField("", placeholder: "Label prefix")
    private let summaryField = CommitField("", placeholder: "Description")
    private let footprintPopUp = NSPopUpButton()
    private let valuePopUp = NSPopUpButton()
    private let tools = NSSegmentedControl()
    private let tabs = NSSegmentedControl(labels: ["Pins", "Properties"], trackingMode: .selectOne, target: nil, action: nil)
    private let list = NSStackView()
    private let problems = UI.wrapping("", size: 11, color: .secondaryLabelColor)
    private var saveButton: ActionButton!
    private var placeButton: ActionButton!
    private var deleteButton: ActionButton!
    private var listedPins: [String] = []
    private var listedProperties = 0

    /// Shows the sheet on the studio window, unless that window already has one.
    static func present(viewModel: StudioViewModel) {
        guard let parent = NSApp.mainWindow, parent.attachedSheet == nil else { return }
        let controller = PartDesignerSheetController(viewModel: viewModel)
        controller.onClose = { current = nil }
        current = controller
        controller.present(on: parent)
    }

    private static func blankPart() -> CustomPartDefinition {
        CustomPartDefinition(
            name: "My Part",
            designatorPrefix: "X",
            shapes: [.rect(origin: SymbolPoint(x: 5, y: 3), width: 4, height: 3)],
            pins: [
                SymbolPin(id: "p1", name: "1", number: "1", position: SymbolPoint(x: 4, y: 4), direction: .left),
                SymbolPin(id: "p2", name: "2", number: "2", position: SymbolPoint(x: 10, y: 4), direction: .right),
            ]
        )
    }

    private init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        canvas = PartCanvasView(part: Self.blankPart())
        super.init(size: NSSize(width: 860, height: 580))
        build()
        load(canvas.part)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Layout

    private func build() {
        tools.segmentCount = PartTool.allCases.count
        tools.trackingMode = .selectOne
        for (index, tool) in PartTool.allCases.enumerated() {
            tools.setImage(StudioTheme.symbol(tool.symbol, size: 12, description: tool.rawValue), forSegment: index)
            tools.setToolTip(tool.rawValue, forSegment: index)
        }
        tools.selectedSegment = 0
        tools.target = self
        tools.action = #selector(toolChanged)
        tools.setAccessibilityLabel("Drawing tool")

        valuePopUp.target = self
        valuePopUp.action = #selector(valueChanged)
        valuePopUp.setAccessibilityLabel("Property shown by a new value label")
        footprintPopUp.target = self
        footprintPopUp.action = #selector(footprintChanged)
        footprintPopUp.setAccessibilityLabel("Footprint")
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(tabChanged)

        nameField.onEdit = { [weak self] in
            self?.canvas.part.name = $0
            self?.validate()
        }
        prefixField.onEdit = { [weak self] in
            self?.canvas.part.designatorPrefix = $0
            self?.validate()
        }
        summaryField.onEdit = { [weak self] in self?.canvas.part.description = $0 }
        canvas.onChange = { [weak self] in self?.partChanged() }

        let form = NSGridView(views: [
            [UI.label("Name", size: 12, weight: .medium), nameField],
            [UI.label("Prefix", size: 12, weight: .medium), prefixField],
            [UI.label("Description", size: 12, weight: .medium), summaryField],
            [UI.label("Footprint", size: 12, weight: .medium), footprintPopUp],
        ])
        form.column(at: 0).width = 76
        form.column(at: 1).width = 260
        form.rowSpacing = 8

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 6
        list.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UI.scroll(list)
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 200).isActive = true

        let erase = ActionButton("Delete Selection", symbol: "trash") { [weak self] in self?.canvas.deleteSelection() }
        let drawing = UI.stack([
            UI.stack([tools, valuePopUp, UI.spacer(), erase]),
            canvas,
            UI.wrapping("Drag to draw. Click with the pin tool to add a connection point. Designed parts wire up and lay out on the PCB, but do not simulate.", size: 11),
        ], .vertical, spacing: 8)
        drawing.widthAnchor.constraint(equalToConstant: 420).isActive = true

        let addRow = ActionButton("Add Property", symbol: "plus") { [weak self] in self?.addProperty() }
        let side = UI.column([form, UI.stack([tabs, UI.spacer(), addRow]), scroll, problems], spacing: 10)

        deleteButton = ActionButton("Delete Part", symbol: "trash") { [weak self] in self?.deletePart() }
        let done = ActionButton("Done", symbol: "checkmark") { [weak self] in self?.dismiss() }
        saveButton = ActionButton("Save Part", symbol: "square.and.arrow.down") { [weak self] in self?.save() }
        placeButton = ActionButton("Save and Place", symbol: "plus.square.on.square") { [weak self] in self?.saveAndPlace() }
        placeButton.keyEquivalent = "\r"

        pickerHolder.translatesAutoresizingMaskIntoConstraints = false
        let body = UI.stack([drawing, side], spacing: 16, alignment: .top)
        install(UI.column([
            UI.stack([UI.label("Part Designer", size: 16, weight: .bold), UI.spacer(), pickerHolder]),
            body,
            UI.divider(),
            UI.stack([deleteButton, UI.spacer(), done, saveButton, placeButton]),
        ], spacing: StudioMetrics.spaceLG, insets: StudioMetrics.sheetInsets))
    }

    // MARK: - Loading

    private func load(_ part: CustomPartDefinition) {
        canvas.clearSelection()
        canvas.part = part
        nameField.stringValue = part.name
        nameField.refresh(part.name)
        prefixField.stringValue = part.designatorPrefix
        prefixField.refresh(part.designatorPrefix)
        summaryField.stringValue = part.description
        summaryField.refresh(part.description)
        rebuildPicker()
        rebuildList()
        partChanged()
    }

    private func rebuildPicker() {
        for view in pickerHolder.arrangedSubviews {
            view.removeFromSuperview()
        }
        let saved = viewModel.document.customParts
        let isSaved = saved.contains { $0.id == canvas.part.id }
        var choices: [UUID?] = saved.map { $0.id }
        choices.append(nil)
        let picker = ChoicePopUp(choices, selected: isSaved ? canvas.part.id : nil, title: { id in
            saved.first { $0.id == id }?.name ?? "New Part"
        }) { [weak self] id in
            guard let self else { return }
            load(saved.first { $0.id == id } ?? Self.blankPart())
        }
        picker.setAccessibilityLabel("Part to edit")
        pickerHolder.addArrangedSubview(picker)
    }

    /// Refreshes everything that follows from the drawing.
    private func partChanged() {
        let part = canvas.part

        footprintPopUp.removeAllItems()
        let count = max(1, part.pins.count)
        var candidates = PCBFootprintLibrary.standardIDs
        for id in ["DIP-\(max(4, count + count % 2))", "HEADER-1x\(count)"] where !candidates.contains(id) {
            candidates.append(id)
        }
        let fitting = candidates.filter { (PCBFootprintLibrary.footprint(id: $0)?.pads.count ?? 0) >= count }
        for id in fitting {
            footprintPopUp.menu?.addItem(NSMenuItem(title: id, action: nil, keyEquivalent: ""))
        }
        if !fitting.contains(part.defaultFootprintID), let first = fitting.first {
            canvas.part.defaultFootprintID = first
        }
        footprintPopUp.selectItem(withTitle: canvas.part.defaultFootprintID)

        valuePopUp.removeAllItems()
        for property in part.properties {
            valuePopUp.menu?.addItem(NSMenuItem(title: property.label, action: nil, keyEquivalent: ""))
        }
        valuePopUp.isEnabled = !part.properties.isEmpty
        tools.setEnabled(!part.properties.isEmpty, forSegment: PartTool.allCases.firstIndex(of: .value) ?? 0)
        let index = part.properties.firstIndex { $0.key == canvas.boundKey } ?? 0
        if part.properties.indices.contains(index) {
            valuePopUp.selectItem(at: index)
            canvas.boundKey = part.properties[index].key
        } else {
            canvas.boundKey = nil
        }

        if part.pins.map(\.id) != listedPins || part.properties.count != listedProperties {
            rebuildList()
        }
        validate()
    }

    private func validate() {
        let issues = CustomPartValidator.validate(canvas.part)
        var messages = issues.map(\.message)
        let points = canvas.part.pins.map { "\($0.position.x),\($0.position.y)" }
        if Set(points).count != points.count {
            messages.append("Two pins share a point.")
        }
        problems.stringValue = messages.isEmpty ? "Ready to save." : messages.joined(separator: "\n")
        problems.textColor = messages.isEmpty ? .secondaryLabelColor : .systemRed
        saveButton.isEnabled = messages.isEmpty
        placeButton.isEnabled = messages.isEmpty
        deleteButton.isEnabled = viewModel.document.customParts.contains { $0.id == canvas.part.id }
    }

    // MARK: - Pins and properties

    private func rebuildList() {
        listedPins = canvas.part.pins.map(\.id)
        listedProperties = canvas.part.properties.count
        for view in list.arrangedSubviews {
            view.removeFromSuperview()
        }
        let rows = tabs.selectedSegment == 0
            ? canvas.part.pins.indices.map(pinRow)
            : canvas.part.properties.indices.map(propertyRow)
        for row in rows {
            list.addArrangedSubview(row)
            UI.fill(row, in: list)
        }
    }

    private func pinRow(_ index: Int) -> NSView {
        let pin = canvas.part.pins[index]
        let number = CommitField(pin.number, placeholder: "Pin number")
        number.onEdit = { [weak self] in
            self?.canvas.part.pins[index].number = $0
            self?.validate()
        }
        number.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let name = CommitField(pin.name, placeholder: "Pin name")
        name.onEdit = { [weak self] in self?.canvas.part.pins[index].name = $0 }
        let direction = ChoicePopUp(SymbolPinDirection.allCases, selected: pin.direction, title: { $0.rawValue.capitalized }) {
            [weak self] in self?.canvas.part.pins[index].direction = $0
        }
        direction.controlSize = .small
        direction.setAccessibilityLabel("Side of pin \(pin.number)")
        return UI.stack([number, name, direction], insets: NSEdgeInsets(top: 4, left: 8, bottom: 0, right: 8))
    }

    private func propertyRow(_ index: Int) -> NSView {
        let property = canvas.part.properties[index]
        let label = CommitField(property.label, placeholder: "Property name")
        label.onEdit = { [weak self] in
            self?.canvas.part.properties[index].label = $0
            self?.validate()
        }
        let unit = ChoicePopUp(PartUnitKind.allCases, selected: property.unitKind,
                               title: { $0 == .text ? "Text" : $0 == .dimensionless ? "Number" : $0.symbol }) { [weak self] kind in
            self?.canvas.part.properties[index].unitKind = kind
            self?.rebuildList()
            self?.validate()
        }
        unit.controlSize = .small
        unit.setAccessibilityLabel("Unit of \(property.label)")
        let value = CommitField(property.formattedValue, placeholder: "Default value")
        value.onEdit = { [weak self] text in
            guard let self else { return }
            let kind = canvas.part.properties[index].unitKind
            if kind == .text {
                canvas.part.properties[index].text = text
            } else if let number = SIValue.parse(text, unit: kind) {
                canvas.part.properties[index].value = number
            }
            canvas.needsDisplay = true
            validate()
        }
        value.widthAnchor.constraint(equalToConstant: 76).isActive = true
        let shown = ActionCheckbox("Show", isOn: property.showOnCanvas) { [weak self] in
            self?.canvas.part.properties[index].showOnCanvas = $0
        }
        let remove = ActionButton.icon("minus.circle", label: "Remove \(property.label)") { [weak self] in
            self?.removeProperty(at: index)
        }
        return UI.stack([label, unit, value, shown, remove], spacing: 6, insets: NSEdgeInsets(top: 4, left: 8, bottom: 0, right: 8))
    }

    private func addProperty() {
        var number = canvas.part.properties.count + 1
        while canvas.part.properties.contains(where: { $0.key == "property\(number)" }) {
            number += 1
        }
        canvas.part.properties.append(TypedPartProperty(key: "property\(number)", label: "Property \(number)", unitKind: .dimensionless))
        tabs.selectedSegment = 1
        rebuildList()
        partChanged()
    }

    private func removeProperty(at index: Int) {
        let key = canvas.part.properties[index].key
        canvas.part.properties.remove(at: index)
        canvas.part.shapes.removeAll { shape in
            if case let .dynamicText(_, bound) = shape { return bound == key }
            return false
        }
        rebuildList()
        partChanged()
    }

    // MARK: - Actions

    @objc private func toolChanged() {
        canvas.tool = PartTool.allCases[max(0, tools.selectedSegment)]
    }

    @objc private func valueChanged() {
        let index = valuePopUp.indexOfSelectedItem
        guard canvas.part.properties.indices.contains(index) else { return }
        canvas.boundKey = canvas.part.properties[index].key
    }

    @objc private func footprintChanged() {
        if let title = footprintPopUp.titleOfSelectedItem {
            canvas.part.defaultFootprintID = title
            validate()
        }
    }

    @objc private func tabChanged() {
        rebuildList()
    }

    private func save() {
        var document = viewModel.document
        if let index = document.customParts.firstIndex(where: { $0.id == canvas.part.id }) {
            document.customParts[index] = canvas.part
        } else {
            document.customParts.append(canvas.part)
        }
        viewModel.applyDocumentChange(document)
        rebuildPicker()
        validate()
    }

    private func saveAndPlace() {
        save()
        let typeID = canvas.part.typeID
        dismiss()
        viewModel.canvasController.beginInteractivePlacement(typeID: typeID)
    }

    private func deletePart() {
        var document = viewModel.document
        let typeID = canvas.part.typeID
        let used = document.components.contains { $0.typeID == typeID }
            || document.subcircuits.contains { $0.components.contains { $0.typeID == typeID } }
        guard !used else {
            problems.stringValue = "Remove the copies of this part from the circuit before deleting it."
            problems.textColor = .systemRed
            return
        }
        document.customParts.removeAll { $0.id == canvas.part.id }
        viewModel.applyDocumentChange(document)
        load(Self.blankPart())
    }
}
