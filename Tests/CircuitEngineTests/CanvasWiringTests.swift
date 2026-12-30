import AppKit
import Testing
@testable import CircuitCanvas
import CircuitCore

/// Drives an offscreen canvas with synthetic mouse events. No window is opened.
@MainActor
struct CanvasWiringTests {
    private let a = GridPoint(x: 5, y: 5)
    private let b = GridPoint(x: 20, y: 5)
    private let c = GridPoint(x: 20, y: 15)

    private func canvas(wires: [Wire], tool: CanvasTool = .select) -> CircuitCanvasNSView {
        let view = CircuitCanvasNSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        var document = CircuitDocument()
        document.wires = wires
        view.document = document
        view.tool = tool
        return view
    }

    private func event(
        _ type: NSEvent.EventType,
        at grid: GridPoint,
        in view: CircuitCanvasNSView,
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        // Default viewport: zoom 1, pan (60, 60).
        let point = grid.toCanvasPoint()
        return NSEvent.mouseEvent(
            with: type,
            location: view.convert(CGPoint(x: point.x + 60, y: point.y + 60), to: nil),
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }

    private func drag(_ view: CircuitCanvasNSView, from: GridPoint, to: GridPoint, modifiers: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: event(.leftMouseDown, at: from, in: view, modifiers: modifiers))
        view.mouseDragged(with: event(.leftMouseDragged, at: to, in: view, modifiers: modifiers))
        view.mouseUp(with: event(.leftMouseUp, at: to, in: view, modifiers: modifiers))
    }

    private func sharedNodeWires() -> [Wire] {
        [
            Wire(start: .gridJunction(a), end: .gridJunction(b)),
            Wire(start: .gridJunction(b), end: .gridJunction(c)),
        ]
    }

    @Test func dragMovesOnlyTheSelectedEndpointAsOneUndoStep() {
        let wires = sharedNodeWires()
        let view = canvas(wires: wires)
        var commits: [Bool] = []
        view.callbacks.onDocumentChange = { _, recordUndo in commits.append(recordUndo) }
        view.selection = CanvasSelection(wireIDs: [wires[0].id])

        let target = GridPoint(x: 28, y: 9)
        drag(view, from: b, to: target)

        #expect(view.document.wires[0].end == .gridJunction(target))
        #expect(view.document.wires[1].start == .gridJunction(b))
        #expect(commits == [true])
    }

    @Test func optionDragMovesEveryEndpointOnTheNode() {
        let wires = sharedNodeWires()
        let view = canvas(wires: wires)
        view.selection = CanvasSelection(wireIDs: [wires[0].id])

        let target = GridPoint(x: 28, y: 9)
        drag(view, from: b, to: target, modifiers: .option)

        #expect(view.document.wires[0].end == .gridJunction(target))
        #expect(view.document.wires[1].start == .gridJunction(target))
    }

    @Test func droppingAnEndOntoTheOtherEndChangesNothing() {
        let wires = sharedNodeWires()
        let view = canvas(wires: wires)
        view.selection = CanvasSelection(wireIDs: [wires[0].id])

        drag(view, from: b, to: a)

        #expect(view.document.wires == wires)
    }

    @Test func selectModeNeverStartsAWire() {
        let view = canvas(wires: [])
        drag(view, from: a, to: b)
        view.mouseDown(with: event(.leftMouseDown, at: c, in: view))
        #expect(view.document.wires.isEmpty)
    }

    @Test func wireModeStartsAWireOnASelectedEndpoint() {
        let wires = sharedNodeWires()
        let view = canvas(wires: wires, tool: .wire)
        view.selection = CanvasSelection(wireIDs: [wires[0].id])

        drag(view, from: a, to: c)
        view.mouseDown(with: event(.leftMouseDown, at: GridPoint(x: 30, y: 25), in: view))

        #expect(view.document.wires[0] == wires[0])
    }
}
