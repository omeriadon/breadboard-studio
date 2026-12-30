import XCTest
@testable import CircuitCanvas
@testable import CircuitCore

final class MirrorAndNetLabelCanvasTests: XCTestCase {
    func testSIValueAcceptsMegInAnyCase() {
        for text in ["1meg", "1Meg", "1MEG"] {
            XCTAssertEqual(SIValue.parse(text), 1e6, text)
        }
        XCTAssertEqual(SIValue.parse("1m"), 1e-3)
        XCTAssertEqual(SIValue.parse("1M"), 1e6)
    }

    func testScreenMirrorSwapsAxisForQuarterTurns() {
        var upright = ComponentInstance(typeID: "jfet_n", label: "J1", position: .zero)
        upright.toggleMirror(screenHorizontal: true)
        XCTAssertTrue(upright.flippedHorizontal)
        XCTAssertFalse(upright.flippedVertical)

        var turned = ComponentInstance(typeID: "jfet_n", label: "J2", position: .zero, rotation: .deg90)
        turned.toggleMirror(screenHorizontal: true)
        XCTAssertFalse(turned.flippedHorizontal)
        XCTAssertTrue(turned.flippedVertical)
    }

    /// The mirrored body must still cover every mirrored pin, at every rotation.
    func testMirroredBoundsContainPins() throws {
        let descriptor = try XCTUnwrap(ComponentCatalog.shared.descriptor(for: "jfet_n"))
        for rotation in [Rotation.deg0, .deg90, .deg180, .deg270] {
            let part = ComponentInstance(
                typeID: "jfet_n", label: "J1", position: .zero, rotation: rotation,
                flippedHorizontal: true, flippedVertical: true
            )
            let bounds = ComponentRenderer.componentWorldBounds(component: part, descriptor: descriptor)
                .insetBy(dx: -0.5, dy: -0.5)
            for pin in descriptor.pins {
                XCTAssertTrue(bounds.contains(part.worldPosition(for: pin).toCanvasPoint()), "\(rotation) \(pin.id)")
            }
        }
    }

    func testMirroredLocalPointIsItsOwnInverse() {
        let part = ComponentInstance(typeID: "jfet_n", label: "J1", position: .zero, flippedHorizontal: true)
        let point = CGPoint(x: 7, y: 11)
        let mirrored = ComponentRenderer.mirroredLocalPoint(point, for: part)
        XCTAssertNotEqual(mirrored, point)
        XCTAssertEqual(ComponentRenderer.mirroredLocalPoint(mirrored, for: part), point)
    }

    func testNetLabelBoundsIncludeConnectionPoint() {
        for style in NetLabelStyle.allCases {
            let label = NetLabel(name: "VCC", position: GridPoint(x: 4, y: 4), style: style)
            XCTAssertTrue(ComponentRenderer.netLabelWorldRect(label).contains(label.position.toCanvasPoint()))
        }
        let document = CircuitDocument(netLabels: [NetLabel(name: "A", position: GridPoint(x: 400, y: 400))])
        XCTAssertTrue(CircuitExporter.contentBounds(for: document).contains(GridPoint(x: 400, y: 400).toCanvasPoint()))
    }

    func testSelectionCountsNetLabels() {
        var selection = CanvasSelection(netLabelIDs: [UUID()])
        XCTAssertFalse(selection.isEmpty)
        XCTAssertEqual(selection.totalCount, 1)
        selection.clear()
        XCTAssertTrue(selection.isEmpty)
    }
}
