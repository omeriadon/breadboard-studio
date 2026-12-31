import AppKit
import Testing
@testable import BreadboardStudioApp
@testable import CircuitCanvas
@testable import CircuitEngine
import CircuitCore

@MainActor
struct ProbingAndWorkflowTests {
    // MARK: - Fixtures

    private func part(_ typeID: String, _ label: String, at x: Int, _ y: Int,
                      _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
        var values = ComponentCatalog.shared.descriptor(for: typeID)!.defaultPropertyMap
        values.merge(properties) { $1 }
        return ComponentInstance(typeID: typeID, label: label, position: GridPoint(x: x, y: y), properties: values)
    }

    private func pin(_ component: ComponentInstance, _ index: Int) -> PinEndpoint {
        let pins = ComponentCatalog.shared.descriptor(for: component.typeID)!.pins
        return .componentPin(componentID: component.id, pinID: pins[index].id)
    }

    private func point(_ endpoint: PinEndpoint, in document: CircuitDocument) -> CGPoint {
        document.worldPosition(for: endpoint)!.toCanvasPoint()
    }

    /// An offscreen canvas wired to a fresh view model. No window is opened.
    private func studio(_ document: CircuitDocument) -> (StudioViewModel, CircuitCanvasNSView) {
        let viewModel = StudioViewModel(document: document)
        let canvas = CircuitCanvasNSView(frame: NSRect(x: 0, y: 0, width: 1400, height: 900))
        var callbacks = viewModel.makeCanvasCallbacks()
        let change = callbacks.onDocumentChange
        callbacks.onDocumentChange = { [weak canvas] updated, recordUndo in
            change(updated, recordUndo)
            canvas?.document = viewModel.document
        }
        canvas.callbacks = callbacks
        canvas.document = viewModel.document
        return (viewModel, canvas)
    }

    private func mouse(_ type: NSEvent.EventType, at grid: GridPoint, in view: CircuitCanvasNSView) -> NSEvent {
        // Default viewport: zoom 1, pan (60, 60).
        let world = grid.toCanvasPoint()
        return NSEvent.mouseEvent(
            with: type,
            location: view.convert(CGPoint(x: world.x + 60, y: world.y + 60), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    private func escape() -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        )!
    }

    // MARK: - Probing

    private func divider() -> (CircuitDocument, ComponentInstance, ComponentInstance) {
        let supply = part("dc_voltage_source", "V1", at: 2, 2, ["voltage": .double(10)])
        let top = part("resistor", "R1", at: 10, 2, ["resistance": .double(1000)])
        let bottom = part("resistor", "R2", at: 20, 2, ["resistance": .double(1000)])
        let ground = part("ground", "GND1", at: 30, 10)
        var document = CircuitDocument()
        document.components = [supply, top, bottom, ground]
        document.wires = [
            Wire(start: pin(supply, 0), end: pin(top, 0)),
            Wire(start: pin(top, 1), end: pin(bottom, 0)),
            Wire(start: pin(bottom, 1), end: pin(ground, 0)),
            Wire(start: pin(supply, 1), end: pin(ground, 0)),
        ]
        return (document, top, bottom)
    }

    @Test func differentialCurrentAndPowerChannelsRecord() {
        let (document, top, bottom) = divider()
        let snapshot = CircuitSimulator().solveDC(document: document)
        var recorder = ProbeRecorder()
        let a = ProbeNode.endpoint(pin(top, 0))
        let b = ProbeNode.wire(document.wires[1].id)
        recorder.add(.differential(plus: a, minus: b), document: document)
        recorder.add(.current(componentID: top.id), document: document)
        recorder.add(.power(componentID: bottom.id), document: document)
        recorder.record(snapshot, document: document)
        recorder.record(snapshot, document: document)

        let values = recorder.channels.map { $0.samples.map(\.value) }
        #expect(values.map(\.count) == [1, 1, 1])
        #expect(abs(values[0][0] - 5) < 0.01)
        #expect(abs(abs(values[1][0]) - 0.005) < 1e-5)
        #expect(abs(values[2][0] - 0.025) < 1e-4)
        #expect(recorder.channels.map(\.quantity.unit) == ["V", "A", "W"])
        #expect(recorder.channels[1].quantity.title(in: document) == "I(R1)")
        #expect(Set(recorder.channels.map(\.colorName)).count == 3)
    }

    @Test func probingTheSameThingTwiceKeepsOneChannelThatCanBeRemoved() {
        let (document, top, _) = divider()
        var recorder = ProbeRecorder()
        let first = recorder.add(.current(componentID: top.id), document: document)
        #expect(recorder.add(.current(componentID: top.id), document: document) == first)
        #expect(recorder.channels.count == 1)
        recorder.remove(id: first)
        #expect(recorder.channels.isEmpty)
    }

    @Test func probeToolClickAndDragOpenTheScope() {
        let (document, top, bottom) = divider()
        let (viewModel, canvas) = studio(document)
        viewModel.showOscilloscopeDrawer = false
        canvas.tool = .probe
        let a = document.worldPosition(for: pin(top, 0))!
        let b = document.worldPosition(for: pin(bottom, 0))!
        canvas.mouseDown(with: mouse(.leftMouseDown, at: a, in: canvas))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: a, in: canvas))
        canvas.mouseDown(with: mouse(.leftMouseDown, at: a, in: canvas))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: b, in: canvas))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: b, in: canvas))

        #expect(viewModel.showOscilloscopeDrawer)
        #expect(viewModel.probeRecorder.channels.map(\.quantity) == [
            .voltage(.endpoint(pin(top, 0))),
            .differential(plus: .endpoint(pin(top, 0)), minus: .endpoint(pin(bottom, 0))),
        ])
    }

    // MARK: - Overload

    private func overload(_ typeID: String, power: Double = 0, current: Double = 0) -> ComponentOverload? {
        let component = part(typeID, "X1", at: 0, 0)
        return OverloadDetector.overload(
            for: component,
            symbolKind: ComponentCatalog.shared.descriptor(for: typeID)!.symbolKind,
            telemetry: ComponentTelemetry(current: current, power: power),
            power: power
        )
    }

    @Test func overloadThresholds() {
        #expect(overload("resistor", power: 0.1) == nil)
        #expect(overload("resistor", power: 0.5)?.message == "Overload: 0.50 W > 0.25 W")
        #expect(overload("led_red", current: 0.010) == nil)
        #expect(overload("led_red", current: 0.045) != nil)
        #expect(overload("npn_bjt", power: 0.4) == nil)
        #expect(overload("npn_bjt", power: 0.6) != nil)
    }

    // MARK: - M and G

    private func wired() -> (CircuitDocument, ComponentInstance) {
        let moving = part("resistor", "R1", at: 10, 10)
        let fixed = part("resistor", "R2", at: 25, 10)
        var document = CircuitDocument()
        document.components = [moving, fixed]
        document.wires = [
            Wire(start: pin(moving, 1), end: pin(fixed, 0)),
            Wire(start: .gridJunction(document.worldPosition(for: pin(moving, 0))!), end: .gridJunction(GridPoint(x: 2, y: 10))),
        ]
        return (document, moving)
    }

    /// Selects `component`, grabs it, and moves the pointer three units down.
    private func grab(_ mode: GrabMode, _ component: ComponentInstance, on canvas: CircuitCanvasNSView) {
        canvas.selection = CanvasSelection(componentIDs: [component.id])
        canvas.mouseMoved(with: mouse(.mouseMoved, at: GridPoint(x: 11, y: 10), in: canvas))
        canvas.beginGrab(mode)
        canvas.mouseMoved(with: mouse(.mouseMoved, at: GridPoint(x: 11, y: 13), in: canvas))
    }

    private func ends(_ document: CircuitDocument) -> [GridPoint] {
        document.wires.flatMap { [document.worldPosition(for: $0.start)!, document.worldPosition(for: $0.end)!] }
    }

    @Test func detachMoveLeavesWiresBehindAsOneUndoStep() {
        let (document, moving) = wired()
        let (viewModel, canvas) = studio(document)
        grab(.detach, moving, on: canvas)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: GridPoint(x: 11, y: 13), in: canvas))

        #expect(!canvas.isGrabbing)
        #expect(viewModel.document.component(id: moving.id)?.position == GridPoint(x: 10, y: 13))
        #expect(ends(viewModel.document) == ends(document))
        viewModel.undo()
        #expect(viewModel.document == document)
        #expect(!viewModel.canUndo)
    }

    @Test func rubberBandDragStretchesConnectedWireEnds() {
        let (document, moving) = wired()
        let (viewModel, canvas) = studio(document)
        grab(.rubberBand, moving, on: canvas)
        // Live before the drop.
        #expect(ends(viewModel.document)[0].y == ends(document)[0].y + 3)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: GridPoint(x: 11, y: 13), in: canvas))

        let before = ends(document), after = ends(viewModel.document)
        let down = GridPoint(x: 0, y: 3)
        #expect(after == [before[0] + down, before[1], before[2] + down, before[3]])
        viewModel.undo()
        #expect(viewModel.document == document)
        #expect(!viewModel.canUndo)
    }

    @Test func escapeCancelsAGrabWithoutHistory() {
        let (document, moving) = wired()
        for mode in [GrabMode.detach, .rubberBand] {
            let (viewModel, canvas) = studio(document)
            grab(mode, moving, on: canvas)
            canvas.keyDown(with: escape())
            #expect(!canvas.isGrabbing)
            #expect(viewModel.document == document)
            #expect(!viewModel.canUndo)
        }
    }

    // MARK: - ⇧D

    @Test func repeatPlacementStepsAndNumbers() throws {
        let (viewModel, _) = studio(CircuitDocument())
        viewModel.setSetting(\.allowFreeFormPlacement, true)
        viewModel.addComponent(typeID: "resistor", at: GridPoint(x: 5, y: 5))
        viewModel.repeatLastPlacement()
        viewModel.repeatLastPlacement()

        let parts = viewModel.document.components
        #expect(parts.map(\.label) == ["R1", "R2", "R3"])
        #expect(parts.map(\.position) == [GridPoint(x: 5, y: 5), GridPoint(x: 7, y: 7), GridPoint(x: 9, y: 9)])
        viewModel.undo()
        #expect(viewModel.document.components.count == 2)
    }

    @Test func circuitsOpenStoppedUntilSimulateIsPressed() {
        let viewModel = StudioViewModel()
        #expect(!viewModel.isSimulating)

        viewModel.toggleSimulation()
        #expect(viewModel.isSimulating)
        viewModel.replaceDocument(TemplateLibrary.all[0].build(), url: nil)
        #expect(!viewModel.isSimulating)
        #expect(!viewModel.displayOptions.isSimulating)
    }
}
