import AppKit
import CircuitCore
import CircuitEngine
import Testing
@testable import CircuitCanvas

/// Selection modes and part drags, driven through an offscreen canvas.
@MainActor
struct CanvasSelectionModeTests {
    private func canvas(_ document: CircuitDocument, rule: BoxSelectionRule = .touching) -> CircuitCanvasNSView {
        let view = CircuitCanvasNSView(frame: NSRect(x: 0, y: 0, width: 1600, height: 900))
        view.document = document
        view.displayOptions.boxSelection = rule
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

    private func drag(_ view: CircuitCanvasNSView, through points: [GridPoint], modifiers: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: event(.leftMouseDown, at: points[0], in: view, modifiers: modifiers))
        for point in points.dropFirst() {
            view.mouseDragged(with: event(.leftMouseDragged, at: point, in: view, modifiers: modifiers))
        }
        view.mouseUp(with: event(.leftMouseUp, at: points[points.count - 1], in: view, modifiers: modifiers))
    }

    private var resistor: ComponentInstance {
        ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 10, y: 10))
    }

    @Test func windowAndCrossingBoxesDiffer() {
        let part = resistor
        let document = CircuitDocument(components: [part])
        let half = [GridPoint(x: 6, y: 6), GridPoint(x: 12, y: 16)]

        let window = canvas(document, rule: .enclosed)
        drag(window, through: half)
        #expect(window.selection.componentIDs.isEmpty)

        let crossing = canvas(document, rule: .touching)
        drag(crossing, through: half)
        #expect(crossing.selection.componentIDs == [part.id])
    }

    @Test func optionDragDrawsALasso() {
        let part = resistor
        let view = canvas(CircuitDocument(components: [part]))
        drag(view, through: [
            GridPoint(x: 6, y: 6), GridPoint(x: 20, y: 6), GridPoint(x: 20, y: 18), GridPoint(x: 6, y: 18)
        ], modifiers: .option)
        #expect(view.selection.componentIDs == [part.id])
    }

    @Test func draggingAResistorTakesItsJumpers() throws {
        let document = try BreadboardAutoLayout.layOut(TemplateLibrary.makeFreeFormLED()).document
        let part = try #require(document.components.first { $0.label == "R1" })
        let view = canvas(document)
        let grip = part.position + GridPoint(x: 2, y: 1).rotated(by: part.rotation)
        drag(view, through: [grip, grip + GridPoint(x: 10, y: 0)])

        let moved = try #require(view.document.component(id: part.id))
        #expect(moved.position == part.position + GridPoint(x: 10, y: 0))
        #expect(view.document.wires != document.wires)
        let before = CircuitSimulator.electricalNets(document: document).map { Set($0.pins) }
        let after = CircuitSimulator.electricalNets(document: view.document).map { Set($0.pins) }
        #expect(Set(before) == Set(after))
    }
}
