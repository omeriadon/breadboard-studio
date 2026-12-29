import AppKit
import CircuitCore

private struct BOMLine {
    let designators: String
    let part: String
    let value: String
    let quantity: Int

    /// Reads `BOMExporter`'s CSV, so the table always matches what gets saved.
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

/// Live Bill of Materials and SPICE netlist with copy and save actions.
@MainActor
final class EngineeringExportSheetController: StudioSheetController, NSTableViewDataSource, NSTableViewDelegate {
    private let viewModel: StudioViewModel
    private let tabs = NSSegmentedControl()
    private let table = NSTableView()
    private let tableScroll = NSScrollView()
    private let netlist = NSTextView.scrollableTextView()
    private var lines: [BOMLine] = []
    private var bomFooter: NSView!
    private var spiceFooter: NSView!

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(size: NSSize(width: 640, height: 480))
        lines = BOMLine.parse(csv: BOMExporter.exportCSV(document: viewModel.document))
        build()
        show(viewModel.engineeringTab)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        tabs.segmentCount = EngineeringTab.allCases.count
        tabs.trackingMode = .selectOne
        for (index, tab) in EngineeringTab.allCases.enumerated() {
            tabs.setLabel(tab.rawValue, forSegment: index)
        }
        tabs.target = self
        tabs.action = #selector(tabChanged)

        for (id, title, width) in [("designators", "Designators", 140.0), ("part", "Component", 250), ("value", "Value / Spec", 130), ("quantity", "Qty", 40)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder

        if let text = netlist.documentView as? NSTextView {
            text.string = SPICEExporter.export(document: viewModel.document)
            text.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            text.isEditable = false
            // Netlist lines never wrap.
            text.isHorizontallyResizable = true
            text.textContainer?.widthTracksTextView = false
            text.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            text.textContainerInset = NSSize(width: 6, height: 8)
        }
        netlist.hasHorizontalScroller = true
        netlist.borderType = .bezelBorder

        let content = NSView()
        UI.pin(tableScroll, to: content)
        UI.pin(netlist, to: content)
        content.setContentHuggingPriority(.init(1), for: .vertical)

        let document = viewModel.document
        bomFooter = UI.stack([
            copyButton("Copy Markdown") { BOMExporter.exportMarkdown(document: document) },
            copyButton("Copy CSV") { BOMExporter.exportCSV(document: document) },
            ActionButton("Save Markdown…") { [weak viewModel] in viewModel?.exportBOM(.markdown) },
            ActionButton("Save CSV…") { [weak viewModel] in viewModel?.exportBOM(.csv) },
        ])
        spiceFooter = UI.stack([
            copyButton("Copy Netlist") { SPICEExporter.export(document: document) },
            ActionButton("Save .cir…") { [weak viewModel] in viewModel?.exportSPICE() },
        ])
        bomFooter.setContentHuggingPriority(.required, for: .horizontal)
        spiceFooter.setContentHuggingPriority(.required, for: .horizontal)
        let done = ActionButton("Done") { [weak self] in self?.dismiss() }
        done.keyEquivalent = "\r"

        let top = UI.stack([UI.spacer(), tabs, UI.spacer()])
        top.distribution = .equalCentering
        install(UI.column([top, content, UI.stack([bomFooter, spiceFooter, UI.spacer(), done])],
                          spacing: 10, insets: NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)))
    }

    private func copyButton(_ title: String, text: @escaping () -> String) -> ActionButton {
        let button = ActionButton(title, symbol: "doc.on.doc") {}
        button.handler = { [weak button] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            button?.image = StudioTheme.symbol("checkmark", size: 11, description: "Copied")
        }
        return button
    }

    private func show(_ tab: EngineeringTab) {
        tabs.selectedSegment = EngineeringTab.allCases.firstIndex(of: tab) ?? 0
        tableScroll.isHidden = tab != .bom
        netlist.isHidden = tab != .spice
        bomFooter.isHidden = tab != .bom
        spiceFooter.isHidden = tab != .spice
    }

    @objc private func tabChanged() {
        let tab = EngineeringTab.allCases[max(0, tabs.selectedSegment)]
        viewModel.engineeringTab = tab
        show(tab)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let line = lines[row]
        let text: String
        switch column?.identifier.rawValue {
        case "designators": text = line.designators
        case "part":        text = line.part
        case "value":       text = line.value
        default:            text = "\(line.quantity)"
        }
        let label = UI.label(text, size: 12, digits: true)
        label.toolTip = text
        return label
    }
}
