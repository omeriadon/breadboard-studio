import CircuitCore
import Testing
@testable import CircuitEngine

@Suite struct PCBSampleTemplateTests {
    private func template() throws -> CircuitDocument {
        try #require(TemplateLibrary.all.first { $0.id == "ne555_blinker_pcb" }).build()
    }

    @Test func blinks() throws {
        let document = try template()
        let led = try #require(document.components.first { $0.label == "LED1" })
        let simulator = CircuitSimulator()
        var lit: [Bool] = []
        for _ in 0..<180 {
            let snapshot = simulator.step(document: document)
            #expect(snapshot.isConverged)
            #expect(!snapshot.diagnostics.contains { $0.severity == .error })
            lit.append((snapshot.componentTelemetry[led.id]?.current ?? 0) > 0.002)
        }
        // At least two full flashes in three seconds.
        #expect(zip(lit, lit.dropFirst()).filter { !$0 && $1 }.count >= 2)
    }

    @Test func boardIsPopulatedRoutedAndClean() throws {
        let document = try template()
        #expect(document.pcbBoards.count == 1)
        #expect(document.pcbFootprints.count == document.components.count)
        #expect(!document.pcbTraces.isEmpty)
        #expect(PCBSyncEngine.computeECO(document: document).isEmpty)
        #expect(PCBSyncEngine.computeRatsnest(document: document).isEmpty)
        #expect(PCBDRCEngine.check(document: document).map(\.message) == [])
    }

    @Test func courtyardsDoNotOverlap() throws {
        let boxes = try template().pcbFootprints.map { placement in
            let corners = placement.courtyard()
            let x = corners.map(\.x), y = corners.map(\.y)
            return (name: placement.reference, minX: x.min()!, maxX: x.max()!, minY: y.min()!, maxY: y.max()!)
        }
        for (index, a) in boxes.enumerated() {
            for b in boxes.dropFirst(index + 1) {
                let overlaps = a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
                #expect(!overlaps, "\(a.name) overlaps \(b.name)")
            }
        }
    }
}
