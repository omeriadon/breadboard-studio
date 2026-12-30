import AppKit
import Testing
@testable import BreadboardStudioApp
@testable import CircuitCanvas
import CircuitCore

/// Offscreen canvas and app-bridge checks. No window is opened.
@MainActor
struct WireRoutingAndBusCanvasTests {
    private func canvas(_ document: CircuitDocument) -> CircuitCanvasNSView {
        let view = CircuitCanvasNSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.document = document
        return view
    }

    private func wire(_ a: GridPoint, _ b: GridPoint) -> Wire {
        Wire(start: .gridJunction(a), end: .gridJunction(b))
    }

    @Test func bundleButtonAppearsForTwoWiresAndTogglesTheBus() throws {
        let wires = [wire(GridPoint(x: 2, y: 5), GridPoint(x: 20, y: 5)), wire(GridPoint(x: 2, y: 7), GridPoint(x: 20, y: 7))]
        let view = canvas(CircuitDocument(wires: wires))
        view.selection = CanvasSelection(wireIDs: [wires[0].id])
        #expect(view.wiringPills().isEmpty)

        view.selection = CanvasSelection(wireIDs: Set(wires.map(\.id)))
        let bundle = try #require(view.wiringPills().first { $0.title == "Bundle Bus" })
        view.perform(bundle.action)
        let bus = try #require(view.document.wireBuses.first)
        #expect(view.looseWires.isEmpty)
        #expect(view.wiringPills().map(\.title) == [bus.name, "Expand Bus", "Unbundle"])

        view.toggleBus(id: bus.id)
        #expect(view.looseWires.count == 2)
        view.unbundle(busID: bus.id)
        #expect(view.document.wireBuses.isEmpty)
        #expect(view.document.wires == wires)
    }

    @Test func autoRouteBendsAroundAPartInTheWay() {
        let part = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 10, y: 5))
        let straight = wire(GridPoint(x: 2, y: 5), GridPoint(x: 24, y: 5))
        let view = canvas(CircuitDocument(components: [part], wires: [straight]))
        view.autoRouteSelectedWires()
        #expect(!view.document.wires[0].waypoints.isEmpty)
    }

    @Test(arguments: [
        "bolt.fill", "scissors", "rectangle.compress.vertical",
        "arrow.up.left.and.arrow.down.right", "arrow.down.right.and.arrow.up.left",
        "point.topleft.down.curvedto.point.bottomright.up", "wand.and.stars",
    ])
    func symbolsResolve(name: String) {
        #expect(SFGiantIconBridge.resolveSFName(name) != nil)
    }
}
