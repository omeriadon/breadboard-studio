import AppKit
import CircuitCore
import CircuitEngine
import Foundation
import Testing
@testable import BreadboardStudioApp

/// The best of `runs`, so one slow run on a shared CI machine does not fail the budget.
private func best(of runs: Int = 5, _ work: () throws -> Void) rethrows -> Duration {
    var fastest = Duration.seconds(3_600)
    for _ in 0..<runs {
        let start = ContinuousClock.now
        try work()
        fastest = min(fastest, ContinuousClock.now - start)
    }
    return fastest
}

/// Budgets are for release builds; debug builds get this much longer.
private let slack: Int = {
    #if DEBUG
    return 4
    #else
    return 1
    #endif
}()

private func ladder(_ count: Int) -> QABench {
    var bench = QABench()
    bench.supply("V1", 12)
    bench.ground()
    bench.connect("V1.neg", "GND1.gnd")
    var previous = "V1.pos"
    for index in 0..<count {
        bench.resistor("R\(index)", 1_000)
        bench.add("capacitor_ceramic", "C\(index)")
        bench.connect(previous, "R\(index).a")
        bench.connect("R\(index).b", "C\(index).a")
        bench.connect("C\(index).b", "GND1.gnd")
        previous = "R\(index).b"
    }
    return bench
}

@Suite("QA: performance budgets", .serialized)
struct QAPerformanceTests {
    @Test func catalogColdStart() {
        let elapsed = best { _ = ComponentCatalog() }
        #expect(elapsed < .milliseconds(25 * slack), "\(elapsed)")
    }

    @Test(arguments: ["", "7", "74hc", "sensor", "zzzz"])
    func catalogSearchPerKeystroke(query: String) {
        let elapsed = best { _ = ComponentCatalog.shared.search(query) }
        #expect(elapsed < .milliseconds(5 * slack), "\(elapsed)")
    }

    @Test(arguments: [(10, 4), (50, 16), (100, 50)])
    func transientStep(row: (Int, Int)) {
        let bench = ladder(row.0)
        let simulator = CircuitSimulator()
        _ = simulator.step(document: bench.document, dt: 0.001)
        let elapsed = best { _ = simulator.step(document: bench.document, dt: 0.001) }
        #expect(elapsed < .milliseconds(row.1 * slack), "\(row.0) stages took \(elapsed)")
    }

    @Test(arguments: [10, 50, 200])
    func saveAndOpen(parts: Int) throws {
        let document = ladder(parts / 2).document
        let elapsed = try best {
            _ = try CircuitDocument.decodeJSON(document.encodeJSON())
        }
        #expect(elapsed < .milliseconds(20 * slack + parts / 2), "\(elapsed)")
    }

    @Test func routingWhileBoxedInNeverHangs() {
        let walls = (0..<40).map { RoutingObstacle(minX: $0 * 3 - 60, minY: -6, maxX: $0 * 3 - 59, maxY: 60) }
        let elapsed = best {
            _ = WireRouter.routeAvoidingObstacles(from: .zero, to: GridPoint(x: 100, y: 100), obstacles: walls)
        }
        #expect(elapsed < .milliseconds(30 * slack), "\(elapsed)")
    }

    @Test @MainActor func libraryPanelFirstLayout() {
        let model = StudioViewModel(settings: qaSettings())
        let elapsed = best(of: 3) {
            let panel = ComponentLibraryPanelView(viewModel: model)
            panel.frame = NSRect(x: 0, y: 0, width: 260, height: 800)
            panel.layoutSubtreeIfNeeded()
        }
        #expect(elapsed < .milliseconds(100 * slack), "\(elapsed)")
    }

    @Test @MainActor func cachedThumbnailsAreMuchFaster() {
        let descriptors = ComponentCatalog.shared.allDescriptors
        func draw() {
            for descriptor in descriptors {
                _ = SchematicThumbnailRenderer.image(for: .component(typeID: descriptor.typeID, kind: descriptor.symbolKind), isDark: true)
            }
        }
        draw()
        let cached = best { draw() }
        #expect(cached < .milliseconds(10 * slack), "\(cached)")
    }

    @Test func electricalNetsForALargeCircuit() {
        let document = ladder(100).document
        let elapsed = best { _ = CircuitSimulator.electricalNets(document: document) }
        #expect(elapsed < .milliseconds(30 * slack), "\(elapsed)")
    }

    @Test func gerberExportOfADenseBoard() {
        var document = ladder(40).document
        _ = PCBSyncEngine.createBoard(document: &document)
        let elapsed = best(of: 3) { _ = GerberExporter.export(document: document) }
        #expect(elapsed < .milliseconds(200 * slack), "\(elapsed)")
    }
}
