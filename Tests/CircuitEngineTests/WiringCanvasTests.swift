import AppKit
import CircuitCore
import CircuitEngine
import CircuitSync
import Testing
@testable import BreadboardStudioApp
@testable import CircuitCanvas

@MainActor
struct WiringCanvasTests {
    private func p(_ x: Int, _ y: Int) -> GridPoint { GridPoint(x: x, y: y) }

    private func wire(_ a: GridPoint, _ b: GridPoint, _ style: WireRoutingStyle = .orthogonal) -> Wire {
        Wire(start: .gridJunction(a), end: .gridJunction(b), routingStyle: style)
    }

    private func settings() -> StudioSettings {
        let name = "tests.wiring.\(UUID().uuidString)"
        return StudioSettings(defaults: UserDefaults(suiteName: name)!)
    }

    @Test func tidyOnlyMovesTheSelectedWiresInOneUndoStep() {
        let part = ComponentInstance(typeID: "resistor", label: "R1", position: p(10, 5))
        let first = wire(p(2, 5), p(24, 5))
        let second = wire(p(2, 9), p(24, 9))
        let document = CircuitDocument(components: [part], wires: [first, second])
        let model = StudioViewModel(settings: settings(), document: document)
        let view = CircuitCanvasNSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        view.document = document
        var commits: [Bool] = []
        view.callbacks.onDocumentChange = { updated, recordUndo in
            commits.append(recordUndo)
            model.applyDocumentChange(updated, recordUndo: recordUndo)
        }
        view.selection = CanvasSelection(wireIDs: [first.id])
        view.tidyWires()
        #expect(commits == [true])
        #expect(!model.document.wires[0].waypoints.isEmpty)
        #expect(model.document.wires[1] == second)
        model.undo()
        #expect(model.document.wires == [first, second])
    }

    @Test func tidyNeverRunsAWireThroughAnotherWiresEnd() {
        var document = CircuitDocument(wires: [
            wire(p(1, 2), p(18, 10)), wire(p(1, 3), p(18, 11)), wire(p(1, 4), p(18, 12)),
        ])
        document.tidyWires()
        let paths = document.wires.map {
            WireRouter.route(from: document.worldPosition(for: $0.start)!, to: document.worldPosition(for: $0.end)!,
                             style: $0.routingStyle, waypoints: $0.waypoints)
        }
        let ends = paths.flatMap { [$0.first!, $0.last!] }
        for path in paths {
            for (a, b) in zip(path, path.dropFirst()) {
                for end in ends where end != path.first && end != path.last {
                    let inside = (a.x == b.x && end.x == a.x && (min(a.y, b.y)...max(a.y, b.y)).contains(end.y))
                        || (a.y == b.y && end.y == a.y && (min(a.x, b.x)...max(a.x, b.x)).contains(end.x))
                    #expect(!inside, "\(path) runs through \(end)")
                }
            }
        }
    }

    @Test func autoRouteModeDrawsRightAnglesWhateverTheShapeSetting() {
        var options = CanvasDisplayOptions(wireRoutingStyle: .jumperCurved)
        #expect(options.effectiveWireStyle == .jumperCurved)
        options.routingMode = .autoRoute
        #expect(options.effectiveWireStyle == .orthogonal)
    }

    @Test func hitTestingFollowsTheHop() {
        let across = wire(p(0, 2), p(8, 2), .straight)
        let down = wire(p(4, 0), p(4, 4), .straight)
        let document = CircuitDocument(wires: [across, down])
        let arc = CGPoint(x: 4 * 24 - 4, y: 2 * 24 - 4.5)
        #expect(CircuitScene.hitTest(arc, in: document, tolerance: 2, appearance: WireAppearance(crossing: .hop))
                == .wire(across.id))
        #expect(CircuitScene.hitTest(arc, in: document, tolerance: 2) == nil)
    }

    @Test func svgFollowsTheDrawnPath() {
        let document = CircuitDocument(wires: [wire(p(0, 2), p(8, 2), .straight), wire(p(4, 0), p(4, 4), .straight)])
        func commands(_ appearance: WireAppearance) -> [Int] {
            CircuitExporter.exportSVG(document: document, showGrid: false, wiring: appearance)
                .split(separator: "\n").filter { $0.contains("<path d=\"M") }
                .map { $0.components(separatedBy: "M ").count - 1 }
        }
        #expect(commands(WireAppearance()) == [1, 1])
        #expect(commands(WireAppearance(crossing: .gap)) == [2, 1])
    }

    @Test func positiveWireCurrentIsConventionalCurrentFromStartToEnd() throws {
        let source = ComponentInstance(typeID: "dc_voltage_source", label: "V1", position: p(0, 0))
        let resistor = ComponentInstance(typeID: "resistor", label: "R1", position: p(12, 0))
        let catalog = ComponentCatalog.shared
        let sourcePins = try #require(catalog.descriptor(for: "dc_voltage_source")).pins
        let resistorPins = try #require(catalog.descriptor(for: "resistor")).pins
        let positive = try #require(sourcePins.first { $0.role == .powerPositive })
        let negative = try #require(sourcePins.first { $0.id != positive.id })
        let out = Wire(start: .componentPin(componentID: source.id, pinID: positive.id),
                       end: .componentPin(componentID: resistor.id, pinID: resistorPins[0].id))
        let back = Wire(start: .componentPin(componentID: resistor.id, pinID: resistorPins[1].id),
                        end: .componentPin(componentID: source.id, pinID: negative.id))
        let simulator = CircuitSimulator()
        let snapshot = simulator.step(document: CircuitDocument(components: [source, resistor], wires: [out, back]), dt: 0.001)
        #expect(try #require(snapshot.wireTelemetry[out.id]).current > 0)
        #expect(try #require(snapshot.wireTelemetry[back.id]).current > 0)
        #expect(CurrentDirection.electron.sign == -CurrentDirection.conventional.sign)
    }

    @Test func newDocumentsTakeTheDefaultUnitsAndSettingsPersist() {
        let name = "tests.wiring.units.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let first = StudioSettings(defaults: defaults)
        first.defaultLengthUnit = .inches
        first.wireCrossingStyle = .hop
        first.currentDirection = .electron
        first.wireRoutingMode = .autoRoute
        let again = StudioSettings(defaults: defaults)
        #expect(again.wireAppearance.crossing == .hop)
        #expect(again.currentDirection == .electron)
        let model = StudioViewModel(settings: again)
        #expect(model.document.resolvedUnits.unit == .inches)
        #expect(model.displayOptions.routingMode == .autoRoute)
        #expect(model.displayOptions.currentDirection == .electron)
    }

    @Test func unitsReachOtherDevices() {
        var document = CircuitDocument(title: "Shared", id: UUID())
        var host = DocumentSyncMerger(document: document, peerID: UUID())
        var guest = DocumentSyncMerger(document: document, peerID: UUID())
        document.resolvedUnits = DocumentUnits(unit: .mils)
        host.applyLocal(document)
        _ = guest.merge(host.state.sortedRecords())
        #expect(guest.document.resolvedUnits.unit == .mils)
        document.resolvedUnits = .standard
        host.applyLocal(document)
        _ = guest.merge(host.state.sortedRecords())
        #expect(guest.document.units == nil)
    }

    @Test func theStatusBarGridFollowsTheLinesOnScreen() {
        #expect(CanvasGrid.visibleStep(style: .blueprintLines, zoom: 1, majorInterval: 5) == 1)
        #expect(CanvasGrid.visibleStep(style: .blueprintLines, zoom: 0.3, majorInterval: 5) == 10)
        #expect(CanvasGrid.visibleStep(style: .crosshairs, zoom: 0.4, majorInterval: 5) == 10)
        #expect(CanvasGrid.visibleStep(style: .hidden, zoom: 0.25, majorInterval: 5) == 1)
    }

    @Test func previewsAnimateOnlyWhileVisible() {
        let look = WiringPreviewLook(theme: CanvasTheme(isDark: true))
        let view = WiringPreviewPlatformView(model: .current(direction: .conventional, speed: 1, look: look))
        #expect(!view.isAnimating)
        let still = WiringPreviewPlatformView(model: .crossing(look: look))
        #expect(!still.isAnimating)
    }
}
