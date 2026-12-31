import AppKit
import CircuitCore

struct BOMLine: Equatable {
    let designators: String
    let part: String
    let value: String
    let quantity: Int

    /// Reads `BOMExporter`'s CSV, so the list always matches what gets saved.
    static func parse(csv: String) -> [BOMLine] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var quoted = false
        var iterator = csv.unicodeScalars.makeIterator()
        var pending = iterator.next()

        while let scalar = pending {
            pending = iterator.next()
            if quoted {
                if scalar != "\"" {
                    field.unicodeScalars.append(scalar)
                } else if pending == "\"" {
                    field.append("\"")
                    pending = iterator.next()
                } else {
                    quoted = false
                }
            } else if scalar == "\"" {
                quoted = true
            } else if scalar == "," {
                record.append(field)
                field = ""
            } else if scalar == "\n" {
                record.append(field)
                records.append(record)
                record = []
                field = ""
            } else if scalar != "\r" {
                field.unicodeScalars.append(scalar)
            }
        }

        // The first record is the header: Quantity, Designators, Part, Value.
        return records.dropFirst().compactMap { fields in
            guard fields.count == 4, let quantity = Int(fields[0]) else { return nil }
            return BOMLine(designators: fields[1], part: fields[2], value: fields[3], quantity: quantity)
        }
    }
}

/// The right sidebar's bill of materials, with its export actions.
@MainActor
final class BillOfMaterialsPanelView: FlippedView, ScrollEdgeExtending {
    private let viewModel: () -> StudioViewModel
    private let countLabel = UI.label("", size: 11, color: .secondaryLabelColor, digits: true)
    private let list = UI.stack([], .vertical, spacing: 10,
                                insets: NSEdgeInsets(top: 6, left: 12, bottom: 10, right: 12))
    private let empty = UI.wrapping("No parts on the board yet.", size: 11.5)
    private var shownCSV: String?
    private var shownDocument: CircuitDocument?
    private var exportButtons: [NSButton] = []

    init(viewModel: @escaping () -> StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)

        let title = UI.label("Bill of Materials", size: StudioMetrics.panelTitleSize, weight: .semibold)
        let header = UI.stack([title, UI.spacer(), countLabel], insets: NSEdgeInsets(
            top: StudioMetrics.panelVertical, left: StudioMetrics.panelHorizontal,
            bottom: StudioMetrics.panelVertical, right: StudioMetrics.panelHorizontal
        ))

        func button(_ title: String, _ help: String, _ action: @escaping (StudioViewModel) -> Void) -> ActionButton {
            let button = ActionButton(title) { [viewModel] in action(viewModel()) }
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.toolTip = help
            button.setAccessibilityLabel(help)
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            exportButtons.append(button)
            return button
        }
        func copy(_ text: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        let rows = [
            [button("Copy Markdown", "Copy as Markdown") {
                copy(BOMExporter.exportMarkdown(document: $0.document))
                $0.showToast("Copied bill of materials")
            }, button("Copy CSV", "Copy as CSV") {
                copy(BOMExporter.exportCSV(document: $0.document))
                $0.showToast("Copied bill of materials")
            }],
            [button("Save Markdown…", "Save as a Markdown file") { $0.exportBOM(.markdown) },
             button("Save CSV…", "Save as a CSV file") { $0.exportBOM(.csv) }],
        ].map { pair -> NSStackView in
            let row = UI.stack(pair, spacing: 8)
            row.distribution = .fillEqually
            return row
        }
        let footer = UI.column(rows, spacing: 6, insets: NSEdgeInsets(
            top: StudioMetrics.spaceMD, left: StudioMetrics.panelHorizontal,
            bottom: StudioMetrics.panelVertical, right: StudioMetrics.panelHorizontal
        ))

        UI.pin(ScrollEdgeBarsView(scroll: UI.scroll(list), top: header, bottom: footer), to: self)
        empty.alignment = .center
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)
        NSLayoutConstraint.activate([
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: StudioMetrics.spaceXL),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -StudioMetrics.spaceXL),
        ])
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update() {
        let document = viewModel().document
        guard document != shownDocument else { return }
        shownDocument = document
        let csv = BOMExporter.exportCSV(document: document)
        guard csv != shownCSV else { return }
        shownCSV = csv

        let lines = BOMLine.parse(csv: csv)
        empty.isHidden = !lines.isEmpty
        exportButtons.forEach { $0.isEnabled = !lines.isEmpty }
        let total = lines.reduce(0) { $0 + $1.quantity }
        countLabel.stringValue = total == 1 ? "1 part" : "\(total) parts"

        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for line in lines {
            let row = Self.row(line)
            list.addArrangedSubview(row)
            UI.fill(row, in: list)
        }
    }

    private static func row(_ line: BOMLine) -> NSView {
        let name = UI.label(line.value.isEmpty ? line.part : "\(line.part) · \(line.value)", size: 12, weight: .medium)
        let designators = UI.wrapping(line.designators, size: 10.5)
        let text = UI.column([name, designators], spacing: 1)
        text.setHuggingPriority(.init(1), for: .horizontal)
        let quantity = UI.label("×\(line.quantity)", size: 11, color: .secondaryLabelColor, digits: true)
        quantity.setContentCompressionResistancePriority(.required, for: .horizontal)
        quantity.setContentHuggingPriority(.required, for: .horizontal)
        let row = UI.stack([text, quantity], spacing: 8, alignment: .top)
        row.distribution = .fill
        row.toolTip = [name.stringValue, line.designators].joined(separator: "\n")
        return row
    }
}
