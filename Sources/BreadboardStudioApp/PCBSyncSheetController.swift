import AppKit
import CircuitCore
import CircuitEngine

/// Schematic-to-board changes, routing progress, design rule results and fabrication export.
@MainActor
final class PCBSyncSheetController: StudioSheetController {
    private static var current: PCBSyncSheetController?

    private let viewModel: StudioViewModel
    private var observer: Coalescer?
    private var shownDocument: CircuitDocument?
    private var changes: [ECOChange] = []

    private let ecoHeader = UI.label("", size: 12, weight: .semibold)
    private let ecoList = UI.stack([], .vertical, spacing: 4)
    private let routingLabel = UI.label("", size: 12, digits: true)
    private let routingBar = NSProgressIndicator()
    private let drcHeader = UI.label("", size: 12, weight: .semibold)
    private let drcList = UI.stack([], .vertical, spacing: 4)
    private let exportStatus = UI.label("", size: 11, color: .secondaryLabelColor)
    private lazy var applyButton = ActionButton("Apply All (Smart Sync)", symbol: "arrow.triangle.2.circlepath") { [weak self] in
        self?.applyAll()
    }

    /// Shows the sheet on the studio window, unless that window already has one.
    static func present(viewModel: StudioViewModel) {
        guard let parent = NSApp.mainWindow, parent.attachedSheet == nil else { return }
        let controller = PCBSyncSheetController(viewModel: viewModel)
        controller.onClose = { current = nil }
        current = controller
        controller.present(on: parent)
    }

    private init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(size: NSSize(width: 640, height: 600))
        build()
        refresh()
        // The circuit can still change underneath the sheet, for instance through the MCP server.
        observer = Coalescer([viewModel.objectWillChange]) { [weak self] in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Layout

    private func build() {
        routingBar.style = .bar
        routingBar.isIndeterminate = false
        routingBar.minValue = 0
        routingBar.maxValue = 100

        let export = ActionButton("Export Fab-Ready Gerbers…", symbol: "square.and.arrow.up") { [weak self] in
            self?.chooseFolder()
        }
        export.bezelColor = StudioTheme.accent
        let preview = ActionButton("3D Preview", symbol: "cube") { [weak self] in
            guard let self else { return }
            PCB3DPreviewWindowController.present(viewModel: viewModel)
        }
        let done = ActionButton("Done") { [weak self] in self?.dismiss() }
        done.keyEquivalent = "\r"

        let ecoScroll = UI.scroll(ecoList)
        ecoScroll.heightAnchor.constraint(equalToConstant: 160).isActive = true
        let drcScroll = UI.scroll(drcList)
        drcScroll.heightAnchor.constraint(equalToConstant: 160).isActive = true

        install(UI.column([
            UI.label("PCB Sync, DRC & Gerber Export", size: 15, weight: .semibold),
            UI.stack([ecoHeader, UI.spacer(), applyButton]),
            ecoScroll,
            UI.divider(),
            routingLabel,
            routingBar,
            UI.divider(),
            drcHeader,
            drcScroll,
            UI.divider(),
            UI.stack([export, preview, exportStatus, UI.spacer(), done]),
        ], spacing: 10, insets: NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)))
    }

    private func fill(_ list: NSStackView, _ rows: [(symbol: String, color: NSColor, text: String)]) {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            let message = UI.wrapping(row.text, size: 11.5, color: .labelColor)
            message.isSelectable = true
            let view = UI.stack([UI.image(row.symbol, size: 11, color: row.color), message], spacing: 6, alignment: .top)
            list.addArrangedSubview(view)
            UI.fill(view, in: list)
        }
    }

    // MARK: - Content

    private func refresh() {
        let document = viewModel.document
        guard document != shownDocument else { return }
        shownDocument = document

        changes = PCBSyncEngine.computeECO(document: document)
        ecoHeader.stringValue = changes.isEmpty ? "ECO — board matches the schematic" : "ECO — \(changes.count) pending"
        let needsBoard = document.pcbBoards.isEmpty
            && (!document.pcbFootprints.isEmpty || changes.contains { $0.kind == .addFootprint })
        applyButton.title = needsBoard ? "Create PCB Board & Sync" : "Apply All (Smart Sync)"
        applyButton.isEnabled = needsBoard || !changes.isEmpty
        if needsBoard, changes.isEmpty { ecoHeader.stringValue = "ECO — no PCB board yet" }
        var ecoRows = changes.map { (symbol: Self.symbol(for: $0.kind), color: NSColor.secondaryLabelColor, text: $0.summary) }
        if needsBoard {
            ecoRows.insert((
                "info.circle", NSColor.secondaryLabelColor,
                "There is no PCB board yet. One sized for your parts will be created and the footprints placed on it."
            ), at: 0)
        }
        fill(ecoList, ecoRows)

        let report = PCBSyncEngine.ratsnestReport(document: document)
        if report.connectionCount == 0 {
            routingLabel.stringValue = "Ratsnest — no connections to route yet"
            routingBar.doubleValue = 0
        } else {
            routingLabel.stringValue = String(format: "Ratsnest — %.0f%% routed", report.completionPercentage)
                + "    \(report.unroutedNetCount) unrouted net\(report.unroutedNetCount == 1 ? "" : "s")"
                + "    \(report.airwires.count) of \(report.connectionCount) connections open"
            routingBar.doubleValue = report.completionPercentage
        }

        let results = PCBDRCEngine.check(document: document)
            .filter { $0.severity != .info }
            .sorted { ($0.severity == .error ? 0 : 1) < ($1.severity == .error ? 0 : 1) }
        let errors = results.filter { $0.severity == .error }.count
        drcHeader.stringValue = "DRC — \(errors) error\(errors == 1 ? "" : "s"), "
            + "\(results.count - errors) warning\(results.count - errors == 1 ? "" : "s")"
        fill(drcList, results.map {
            (StudioTheme.diagnosticSymbol($0.severity), StudioTheme.diagnosticColor($0.severity), $0.message)
        })
    }

    private static func symbol(for kind: ECOChangeKind) -> String {
        switch kind {
        case .addFootprint: return "plus.circle"
        case .removeFootprint: return "minus.circle"
        case .updateValue: return "pencil"
        case .updateFootprint: return "square.on.square"
        case .netChanged: return "point.topleft.down.to.point.bottomright.curvepath"
        }
    }

    private func applyAll() {
        var updated = viewModel.document
        let pending = changes.count
        let created = PCBSyncEngine.createBoard(document: &updated)
        let applied = created ? pending : PCBSyncEngine.smartSync(document: &updated).count
        viewModel.applyDocumentChange(updated)
        viewModel.showToast(created
            ? "Created a PCB board and placed \(updated.pcbFootprints.count) footprints"
            : "Applied \(applied) PCB change\(applied == 1 ? "" : "s")")
        refresh()
    }

    // MARK: - Export

    private func chooseFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = "Export Gerbers"
        panel.prompt = "Export"
        panel.message = "Choose a folder for the fabrication files."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let folder = panel.url else { return }
            panel.orderOut(nil)
            self?.write(to: folder)
        }
    }

    private func files() -> [(name: String, contents: String)] {
        let document = viewModel.document
        let package = GerberExporter.export(document: document)
        let cleaned = document.title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? "Circuit" : cleaned
        return [
            ("GTL", package.frontCopperGTL),
            ("GBL", package.backCopperGBL),
            ("GTS", package.topSolderMaskGTS),
            ("GBS", package.bottomSolderMaskGBS),
            ("GTO", package.frontSilkscreenGTO),
            ("GKO", package.boardOutlineGM1),
            ("DRL", package.excellonDrillDRL),
            ("svg", GerberExporter.exportLayeredSVG(document: document)),
        ].map { ("\(base).\($0.0)", $0.1) }
    }

    private func write(to folder: URL) {
        let files = files()
        let existing = files.filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.name).path) }
        if !existing.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Replace \(existing.count) existing file\(existing.count == 1 ? "" : "s")?"
            alert.informativeText = existing.map(\.name).joined(separator: "\n")
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            for file in files {
                try Data(file.contents.utf8).write(to: folder.appendingPathComponent(file.name), options: .atomic)
            }
            exportStatus.stringValue = "Wrote \(files.count) files to \(folder.lastPathComponent)"
        } catch {
            exportStatus.stringValue = "Export failed"
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }
}
