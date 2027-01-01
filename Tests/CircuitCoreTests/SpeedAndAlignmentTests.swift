import CircuitCore
import Testing

@Suite("Scrolling the simulation speed")
struct SimulationSpeedTests {
    @Test func scrollingUpIsFasterAndDownIsSlower() {
        var speed = SimulationSpeed(1)
        let up = speed.scroll(points: 100)
        #expect(up.changed)
        #expect(speed.value == 2)
        _ = speed.scroll(points: -200)
        #expect(speed.value == 0.5)
    }

    @Test func slowScrollingAddsUpRatherThanRoundingAway() {
        var speed = SimulationSpeed(1)
        for _ in 0..<100 {
            _ = speed.scroll(points: 1)
        }
        #expect(speed.value == 2)
    }

    @Test func itStopsAtTheEndsAndReportsThemOnce() {
        var speed = SimulationSpeed(1)
        let first = speed.scroll(points: 10_000)
        #expect(first.reachedLimit)
        #expect(speed.value == SimulationSpeed.range.upperBound)
        let again = speed.scroll(points: 10)
        #expect(!again.reachedLimit)
        #expect(!again.changed)
        _ = speed.scroll(points: -10_000)
        #expect(speed.value == SimulationSpeed.range.lowerBound)
    }

    @Test func valuesOutsideTheRangeAreClamped() {
        #expect(SimulationSpeed(0).value == SimulationSpeed.range.lowerBound)
        #expect(SimulationSpeed(1_000).value == SimulationSpeed.range.upperBound)
    }

    @Test func labelsShowNoMoreThanTwoPlaces() {
        #expect(SimulationSpeed.label(1) == "1×")
        #expect(SimulationSpeed.label(0.25) == "0.25×")
    }
}

@Suite("Lining parts up")
struct PartAlignmentTests {
    private func resistor(_ label: String, x: Int, y: Int) -> ComponentInstance {
        ComponentInstance(typeID: "resistor", label: label, position: GridPoint(x: x, y: y), properties: [:])
    }

    @Test func aPinLevelWithAnotherPartsPinIsReported() {
        let still = resistor("R1", x: 0, y: 0)
        let level = resistor("R2", x: 20, y: 0)
        let document = CircuitDocument(components: [still, level])
        let lines = PartAlignment.lines(moving: [level.id], in: document)
        #expect(lines.contains { !$0.isVertical })
    }

    @Test func partsWithNothingInLineReportNothing() {
        let still = resistor("R1", x: 0, y: 0)
        let away = resistor("R2", x: 37, y: 23)
        let document = CircuitDocument(components: [still, away])
        #expect(PartAlignment.lines(moving: [away.id], in: document).isEmpty)
    }

    @Test func aMovingPartIsNotComparedWithItself() {
        let only = resistor("R1", x: 0, y: 0)
        let document = CircuitDocument(components: [only])
        #expect(PartAlignment.lines(moving: [only.id], in: document).isEmpty)
    }
}

@Suite("Searching the parts list")
struct ComponentSearchRankingTests {
    @Test func searchingResistorPutsTheResistorFirst() {
        #expect(ComponentCatalog.shared.search("resistor").first?.typeID == "resistor")
    }

    @Test func partsThatOnlyMentionTheWordComeAfterPartsNamedForIt() throws {
        let results = ComponentCatalog.shared.search("resistor")
        let regulator = try #require(results.firstIndex { $0.typeID == "regulator_lm317" })
        let resistor = try #require(results.firstIndex { $0.typeID == "resistor" })
        #expect(resistor < regulator)
    }
}
