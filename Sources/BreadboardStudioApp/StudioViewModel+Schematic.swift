import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine

/// The schematic view: its sheet, and edits made on it.
extension StudioViewModel {
    /// Laid out when first needed and kept until the circuit changes. It is held still while
    /// something is being dragged on it.
    var schematicSheet: SchematicSheet {
        if let schematicGesture { return schematicGesture }
        if let schematicCache, schematicCache.source == document { return schematicCache }
        let sheet = schematicCache?.updated(to: document) ?? SchematicSheet(document)
        schematicCache = sheet
        return sheet
    }

    /// The document as `mode` draws it.
    func drawnDocument(_ mode: CanvasViewMode) -> CircuitDocument {
        mode == .schematic ? schematicSheet.document : document
    }

    func drawnSnapshot(_ mode: CanvasViewMode) -> SimulationSnapshot {
        mode == .schematic ? schematicSheet.snapshot(snapshot) : snapshot
    }

    /// Stores `edited`, a changed copy of `drawnDocument(mode)`.
    func commitViewEdit(_ edited: CircuitDocument, from mode: CanvasViewMode, recordUndo: Bool = true) {
        guard mode == .schematic else {
            applyDocumentChange(edited, recordUndo: recordUndo)
            return
        }
        let sheet = schematicSheet
        guard edited != sheet.document else {
            // Dragged back to where it started.
            if schematicGesture != nil { applyDocumentChange(sheet.source, recordUndo: recordUndo) }
            return
        }
        var edited = edited
        var message: String?
        if edited.breadboards != sheet.document.breadboards {
            edited.breadboards = sheet.document.breadboards
            message = "Add breadboards in Breadboard view"
        }
        let edit = sheet.merging(edited)
        applyDocumentChange(edit.document, recordUndo: recordUndo)
        if let message = message ?? edit.message { showToast(message) }
    }

    /// Builds the circuit on a breadboard, organised, as one undo step.
    public func layOutOnBreadboard() {
        do {
            let result = try BreadboardAutoLayout.layOut(document)
            guard result.document != document else {
                showToast("The circuit is already laid out")
                return
            }
            applyDocumentChange(result.document)
            selection.clear()
            if viewMode != .breadboard { setViewMode(.breadboard) }
            scheduleZoomToFit()
            if result.partsBesideBoard.isEmpty {
                showToast("Laid out on a breadboard")
            } else {
                showToast("Laid out. Beside the board: \(result.partsBesideBoard.joined(separator: ", "))")
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    /// Lays the whole schematic out afresh, forgetting moved parts.
    public func arrangeSchematic() {
        schematicGesture = nil
        schematicCache = nil
        let arranged = SchematicSheet.arranged(document)
        guard arranged != document else {
            showToast("Schematic is already arranged")
            return
        }
        applyDocumentChange(arranged, recordUndo: true, pinningSchematic: false)
        scheduleZoomToFit()
    }

    /// Puts a new part on the schematic where it was dropped.
    func placeOnSchematic(_ part: ComponentInstance, from document: CircuitDocument? = nil) {
        var view = schematicSheet.document
        if let document {
            view.subcircuits = document.subcircuits
            view.customParts = document.customParts
        }
        view.components.append(part)
        commitViewEdit(view, from: .schematic)
        selection = CanvasSelection(componentIDs: [part.id])
    }

    func beginSchematicGesture() {
        schematicGesture = nil
        schematicGesture = schematicSheet
    }

    func endSchematicGesture() {
        schematicGesture = nil
        isDraggingOnCanvas = false
        objectWillChange.send()
    }

    /// Whether the schematic pane should wait. It waits for its own drags, and on a large circuit
    /// for drags elsewhere too, rather than lay out again at every step.
    var holdsSchematicStill: Bool {
        schematicGesture != nil || isDraggingOnCanvas && document.components.count > 60
    }
}
