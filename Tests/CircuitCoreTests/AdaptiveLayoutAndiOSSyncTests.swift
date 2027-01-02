import CircuitCanvas
import CircuitCore
import CoreGraphics
import Foundation
import Testing

@Suite("Adaptive layout and shared iOS canvas")
struct AdaptiveLayoutAndiOSSyncTests {
    @Test("The window decides between editing and viewing", arguments: [
        ("iPhone portrait", WorkspaceSizeClass.compact, 393.0, 759.0, WorkspaceMode.viewOnly),
        ("iPhone landscape", .compact, 852.0, 372.0, .viewOnly),
        ("Large iPhone landscape", .regular, 832.0, 409.0, .viewOnly),
        ("iPad Slide Over", .compact, 320.0, 1150.0, .viewOnly),
        ("iPad half Split View", .compact, 678.0, 1000.0, .viewOnly),
        ("iPad two-thirds Split View", .regular, 782.0, 1000.0, .fullEditor),
        ("iPad full screen", .regular, 820.0, 1136.0, .fullEditor),
        ("Small Stage Manager window", .regular, 640.0, 700.0, .viewOnly),
        ("Wide Stage Manager window", .regular, 1100.0, 760.0, .fullEditor),
        ("Exactly the minimum", .regular, 680.0, 480.0, .fullEditor),
    ])
    func windowModes(
        name: String, sizeClass: WorkspaceSizeClass, width: Double, height: Double, expected: WorkspaceMode
    ) {
        #expect(WorkspaceEditingPolicy.mode(horizontalSizeClass: sizeClass, width: width, height: height) == expected)
    }

    @Test("An unknown size class or a narrow regular window is view only")
    func conservativeDefaults() {
        #expect(WorkspaceEditingPolicy.mode(horizontalSizeClass: nil, width: 1200) == .viewOnly)
        #expect(WorkspaceEditingPolicy.mode(horizontalSizeClass: .regular, width: 679) == .viewOnly)
        #expect(WorkspaceEditingPolicy.mode(horizontalSizeClass: .compact, width: 1200) == .viewOnly)
    }

    private let resistor = ComponentInstance(
        typeID: "resistor", label: "R1", position: GridPoint(x: 4, y: 4)
    )

    @Test("Taps find pins before bodies, then wires, then nothing")
    func hitTesting() throws {
        var document = CircuitDocument()
        document.components = [resistor]
        let wire = Wire(
            start: .gridJunction(GridPoint(x: 0, y: 20)), end: .gridJunction(GridPoint(x: 10, y: 20)),
            color: .red, routingStyle: .straight, waypoints: [], label: ""
        )
        document.wires = [wire]
        let descriptor = try #require(document.descriptor(for: "resistor"))
        let pin = try #require(descriptor.pins.first)

        let pinPoint = resistor.worldPosition(for: pin).toCanvasPoint()
        #expect(CircuitScene.hitTest(pinPoint, in: document, tolerance: 8)
            == .pin(componentID: resistor.id, pinID: pin.id))
        #expect(CircuitScene.hitTest(GridPoint(x: 5, y: 20).toCanvasPoint(), in: document, tolerance: 8)
            == .wire(wire.id))
        #expect(CircuitScene.hitTest(CGPoint(x: -500, y: -500), in: document, tolerance: 8) == nil)
    }

    @Test("A selection box and the content bounds cover the parts")
    func selectionAndBounds() throws {
        var document = CircuitDocument()
        #expect(CircuitScene.contentBounds(of: document) == nil)
        document.components = [resistor]
        let bounds = try #require(CircuitScene.contentBounds(of: document))
        #expect(CircuitScene.selection(in: SelectionRegion(shape: .rectangle(bounds), enclosing: false), of: document).componentIDs == [resistor.id])
        #expect(CircuitScene.selection(
            in: SelectionRegion(shape: .rectangle(bounds.offsetBy(dx: 2000, dy: 0)), enclosing: false),
            of: document
        ).isEmpty)
    }

    @Test("Tapping switches and pushbuttons flips them; a resistor has nothing to toggle")
    func interactiveToggles() {
        var part = ComponentInstance(typeID: "switch_spst", label: "SW1", position: .zero)
        #expect(part.interactiveToggle(pinID: nil, descriptor: nil)?.value == .bool(false))
        part.typeID = "pushbutton"
        #expect(part.interactiveToggle(pinID: nil, descriptor: nil)?.value == .bool(true))
        part.typeID = "dip_switch_4"
        #expect(part.interactiveToggle(pinID: "sw3", descriptor: nil)?.key == "sw3")
        #expect(resistor.interactiveToggle(pinID: nil, descriptor: nil) == nil)
    }
}
