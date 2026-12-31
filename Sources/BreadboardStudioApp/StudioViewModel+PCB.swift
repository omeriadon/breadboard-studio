import AppKit
import CircuitCore
import CircuitEngine

/// What the board's results panel lists.
enum PCBPanelContent: Equatable {
    /// The board check, kept up to date with the board.
    case check
    /// What the last update from the circuit changed.
    case changes([String])
}

/// The board actions, each named for what it does.
extension StudioViewModel {
    /// Shows the board, unless one of the panes already does.
    private func showBoard() {
        if viewMode != .pcb, !(isSplitView && secondaryViewMode == .pcb) {
            setViewMode(.pcb)
        }
    }

    func updateBoardFromCircuit() {
        showBoard()
        var updated = document
        var changes = PCBSyncEngine.computeECO(document: updated).map(\.summary)
        if PCBSyncEngine.createBoard(document: &updated) {
            changes.insert("Created a board", at: 0)
        } else {
            PCBSyncEngine.smartSync(document: &updated)
        }
        guard updated != document else {
            showToast("The board already matches the circuit")
            return
        }
        applyDocumentChange(updated)
        pcbPanel = .changes(changes)
        showToast("Updated the board: \(changes.count) change\(changes.count == 1 ? "" : "s")")
    }

    func checkBoard() {
        showBoard()
        pcbPanel = .check
    }

    /// Routes what is still open, off the main thread. Calling it again cancels.
    func toggleAutoRoute() {
        if let task = autoRouteTask {
            task.cancel()
            autoRouteTask = nil
            isAutoRouting = false
            showToast("Auto-route cancelled")
            return
        }
        showBoard()
        let start = document
        guard !PCBSyncEngine.computeRatsnest(document: start).isEmpty else {
            showToast("Nothing left to route")
            return
        }
        isAutoRouting = true
        let rules = settings.pcbRules
        autoRouteTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { PCBAutoRouter.route(document: start, rules: rules) }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            autoRouteTask = nil
            isAutoRouting = false
            guard let result else { return }
            finishAutoRoute(result, startingFrom: start)
        }
    }

    private func finishAutoRoute(_ result: PCBAutoRouter.Result, startingFrom start: CircuitDocument) {
        // Routes laid against an older board could now cross something.
        guard document.pcbBoards == start.pcbBoards, document.pcbFootprints == start.pcbFootprints,
              document.pcbTraces == start.pcbTraces, document.pcbVias == start.pcbVias else {
            showToast("The board changed while routing. Run Auto-Route again.")
            return
        }
        if !result.traces.isEmpty {
            var updated = document
            updated.pcbTraces += result.traces
            updated.pcbVias += result.vias
            applyDocumentChange(updated)
        }
        let left = result.unrouted.count
        if left == 0 {
            showToast("Routed \(result.routedCount) connection\(result.routedCount == 1 ? "" : "s")")
        } else {
            showToast("\(left) connection\(left == 1 ? "" : "s") could not be routed")
            pcbPanel = .check
        }
    }

    func arrangeBoardParts() {
        showBoard()
        var updated = document
        if !updated.pcbTraces.isEmpty || !updated.pcbVias.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Arrange parts and remove all tracks?"
            alert.informativeText = "Existing tracks and vias would no longer meet their pads."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Arrange")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        guard PCBSyncEngine.arrangeParts(document: &updated) else {
            showToast("There are no parts to arrange")
            return
        }
        applyDocumentChange(updated)
    }

    func fitBoardOutline() {
        showBoard()
        var updated = document
        guard PCBSyncEngine.fitBoard(document: &updated) else {
            showToast(document.pcbBoards.count == 1 ? "The board already fits" : "Fitting needs a single board")
            return
        }
        applyDocumentChange(updated)
    }

    // MARK: - Manufacturing

    func exportForManufacturing() {
        showBoard()
        guard !document.pcbBoards.isEmpty, let window = NSApp.mainWindow, window.attachedSheet == nil else {
            showToast("There is no board to export")
            return
        }
        let problems = PCBDRCEngine.problems(document: document, minClearanceMM: settings.pcbRules.clearanceMM)
        if !problems.isEmpty {
            let alert = NSAlert()
            alert.messageText = "The board has \(problems.count) problem\(problems.count == 1 ? "" : "s")"
            alert.informativeText = problems.prefix(4).map(\.message).joined(separator: "\n")
            alert.addButton(withTitle: "Show Problems")
            alert.addButton(withTitle: "Export Anyway")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                pcbPanel = .check
                return
            case .alertSecondButtonReturn:
                break
            default:
                return
            }
        }
        let panel = NSOpenPanel()
        panel.title = "Export for Manufacturing"
        panel.prompt = "Export"
        panel.message = "Choose a folder for the Gerber and drill files."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let folder = panel.url else { return }
            panel.orderOut(nil)
            self?.writeManufacturingFiles(to: folder)
        }
    }

    private func writeManufacturingFiles(to folder: URL) {
        let package = GerberExporter.export(document: document)
        let cleaned = document.title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? "Circuit" : cleaned
        let files = [
            ("GTL", package.frontCopperGTL),
            ("GBL", package.backCopperGBL),
            ("GTS", package.topSolderMaskGTS),
            ("GBS", package.bottomSolderMaskGBS),
            ("GTO", package.frontSilkscreenGTO),
            ("GKO", package.boardOutlineGM1),
            ("DRL", package.excellonDrillDRL),
            ("svg", GerberExporter.exportLayeredSVG(document: document)),
        ].map { (name: "\(base).\($0.0)", contents: $0.1) }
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
            showToast("Wrote \(files.count) files to \(folder.lastPathComponent)")
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
