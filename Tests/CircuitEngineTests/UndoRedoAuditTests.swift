import CircuitCanvas
import CircuitCore
import Foundation
import Testing
@testable import BreadboardStudioApp

/// Every document mutation must survive undo and redo, and abandoned edits must leave no trace.
@MainActor
@Suite struct UndoRedoAuditTests {
    private func makeViewModel(_ document: CircuitDocument = CircuitDocument()) -> StudioViewModel {
        // One fixed suite: every test writes the same values, and nothing piles up on disk.
        let name = "BreadboardStudio.UndoRedoAuditTests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = StudioSettings(defaults: defaults)
        settings.showToasts = false
        settings.confirmBreadboardDelete = false
        return StudioViewModel(settings: settings, document: document)
    }

    /// Runs one edit, then checks that undo and redo return to exactly the two documents.
    private func expectRoundTrip(
        _ viewModel: StudioViewModel,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ edit: () -> Void
    ) {
        let before = viewModel.document
        edit()
        let after = viewModel.document
        #expect(after != before, "the edit changed nothing", sourceLocation: sourceLocation)
        viewModel.undo()
        #expect(viewModel.document == before, "undo", sourceLocation: sourceLocation)
        viewModel.redo()
        #expect(viewModel.document == after, "redo", sourceLocation: sourceLocation)
    }

    /// The way the canvas reports a drag: a group, then unrecorded steps.
    private func drag(_ viewModel: StudioViewModel, component id: UUID, through positions: [GridPoint]) {
        viewModel.beginUndoGroup()
        for position in positions {
            var updated = viewModel.document
            let index = updated.components.firstIndex { $0.id == id }!
            updated.components[index].position = position
            viewModel.applyDocumentChange(updated, recordUndo: false)
        }
    }

    private func resistorDocument() -> (CircuitDocument, UUID, UUID) {
        let first = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 2, y: 2))
        let second = ComponentInstance(typeID: "resistor", label: "R2", position: GridPoint(x: 12, y: 2))
        return (CircuitDocument(components: [first, second]), first.id, second.id)
    }

    @Test func addingPartsAndBoards() {
        let viewModel = makeViewModel()
        expectRoundTrip(viewModel) { viewModel.addComponent(typeID: "resistor") }
        expectRoundTrip(viewModel) { viewModel.addComponent(typeID: "resistor", at: GridPoint(x: 20, y: 20), rotation: .deg90) }
        expectRoundTrip(viewModel) { viewModel.addBreadboard(kind: .half400) }
    }

    @Test func dragIsOneStep() {
        let (document, first, _) = resistorDocument()
        let viewModel = makeViewModel(document)
        expectRoundTrip(viewModel) {
            drag(viewModel, component: first, through: [GridPoint(x: 3, y: 2), GridPoint(x: 4, y: 3), GridPoint(x: 5, y: 4)])
        }
        viewModel.undo()
        #expect(viewModel.document == document)
        #expect(!viewModel.canUndo)
        #expect(!viewModel.hasUnsavedChanges)
    }

    @Test func clickWithoutChangeLeavesHistoryAlone() {
        let viewModel = makeViewModel(resistorDocument().0)
        viewModel.beginUndoGroup()
        #expect(!viewModel.canUndo)
        viewModel.undo()
        #expect(!viewModel.canRedo)
    }

    @Test func cancelledMoveRecordsNothingAndKeepsRedo() {
        let (document, first, _) = resistorDocument()
        let viewModel = makeViewModel(document)
        viewModel.addComponent(typeID: "resistor")
        viewModel.undo()
        #expect(viewModel.canRedo)

        drag(viewModel, component: first, through: [GridPoint(x: 8, y: 8), GridPoint(x: 2, y: 2)])
        viewModel.cancelUndoGroup()

        #expect(viewModel.document == document)
        #expect(!viewModel.canUndo)
        #expect(viewModel.canRedo)
        #expect(!viewModel.hasUnsavedChanges)
    }

    @Test func rotateAlignAndDistribute() {
        let (document, first, second) = resistorDocument()
        let viewModel = makeViewModel(document)
        viewModel.selection = CanvasSelection(componentIDs: [first, second])
        expectRoundTrip(viewModel) { viewModel.rotateSelected(clockwise: true) }
        expectRoundTrip(viewModel) { viewModel.rotateSelected(clockwise: false) }
        expectRoundTrip(viewModel) { viewModel.alignSelected(.left) }
    }

    @Test func deleteCutPasteAndDuplicate() {
        let (document, first, _) = resistorDocument()
        let viewModel = makeViewModel(document)
        viewModel.selection = CanvasSelection(componentIDs: [first])
        expectRoundTrip(viewModel) { viewModel.deleteSelected() }
        viewModel.undo()
        viewModel.selection = CanvasSelection(componentIDs: [first])
        expectRoundTrip(viewModel) { viewModel.duplicateSelected() }
        viewModel.selection = CanvasSelection(componentIDs: [first])
        expectRoundTrip(viewModel) { viewModel.cutSelected() }
        expectRoundTrip(viewModel) { viewModel.pasteClipboard() }
    }

    @Test func wiresAndWaypoints() {
        let (document, first, second) = resistorDocument()
        let viewModel = makeViewModel(document)
        let wire = Wire(
            start: .componentPin(componentID: first, pinID: "p1"),
            end: .componentPin(componentID: second, pinID: "p2")
        )
        expectRoundTrip(viewModel) {
            var updated = viewModel.document
            updated.wires.append(wire)
            viewModel.applyDocumentChange(updated)
        }
        expectRoundTrip(viewModel) {
            viewModel.beginUndoGroup()
            var updated = viewModel.document
            updated.wires[0].waypoints = [GridPoint(x: 6, y: 9)]
            viewModel.applyDocumentChange(updated, recordUndo: false)
            updated.wires[0].waypoints = [GridPoint(x: 7, y: 9)]
            viewModel.applyDocumentChange(updated, recordUndo: false)
        }
        expectRoundTrip(viewModel) { viewModel.updateWire(id: wire.id, color: .red, label: "VCC") }
        viewModel.selection = CanvasSelection(wireIDs: [wire.id])
        expectRoundTrip(viewModel) { viewModel.deleteSelected() }
    }

    @Test func properties() {
        let (document, first, _) = resistorDocument()
        let viewModel = makeViewModel(document)
        expectRoundTrip(viewModel) {
            viewModel.updateComponentProperty(componentID: first, key: "resistance", value: .double(470))
        }
        expectRoundTrip(viewModel) { viewModel.updateComponentLabel(componentID: first, label: "R9") }
        // A slider drag.
        expectRoundTrip(viewModel) {
            viewModel.beginUndoGroup()
            for value in [100.0, 200, 300] {
                viewModel.updateComponentProperty(componentID: first, key: "resistance", value: .double(value), recordUndo: false)
            }
        }
    }

    @Test func unrecordedChangeWithoutAGroupIsStillUndoable() {
        let (document, first, _) = resistorDocument()
        let viewModel = makeViewModel(document)
        expectRoundTrip(viewModel) {
            viewModel.updateComponentProperty(componentID: first, key: "resistance", value: .double(5), recordUndo: false)
        }
    }

    @Test func typingATitleIsOneStepAndSeparateFromNotes() {
        let viewModel = makeViewModel()
        let original = viewModel.document
        for title in ["A", "Am", "Amp"] { viewModel.updateDocumentMetadata(title: title) }
        viewModel.updateDocumentMetadata(notes: "Gain of ten")
        viewModel.undo()
        #expect(viewModel.document.title == "Amp")
        #expect(viewModel.document.notes == original.notes)
        viewModel.undo()
        #expect(viewModel.document == original)
    }

    @Test func newChangeClearsRedo() {
        let viewModel = makeViewModel()
        viewModel.addComponent(typeID: "resistor")
        viewModel.undo()
        viewModel.addComponent(typeID: "led_red")
        #expect(!viewModel.canRedo)
    }

    @Test func historyDepthIsBounded() {
        let viewModel = makeViewModel()
        let depth = viewModel.history.maxDepth
        for index in 0..<(depth + 5) {
            var updated = viewModel.document
            updated.title = "Revision \(index)"
            viewModel.applyDocumentChange(updated)
        }
        var undone = 0
        while viewModel.canUndo {
            viewModel.undo()
            undone += 1
        }
        #expect(undone == depth)
        #expect(viewModel.document.title == "Revision 4")
    }
}
