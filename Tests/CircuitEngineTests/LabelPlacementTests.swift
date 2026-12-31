import CircuitCore
import CircuitCanvas
import Foundation
import Testing

@Suite struct LabelPlacementTests {
    private let size = CGSize(width: 40, height: 23)

    private func item(_ x: CGFloat, _ y: CGFloat) -> LabelPlacer.Item {
        LabelPlacer.Item(id: UUID(), bounds: CGRect(x: x, y: y, width: 80, height: 40), size: size)
    }

    @Test func freeLabelsStayAbove() {
        let items = [item(0, 0), item(400, 0)]
        let sides = LabelPlacer.sides(for: items, obstacles: [])
        #expect(items.allSatisfy { sides[$0.id] == .above })
    }

    @Test func stackedPartsMoveTheCoveredLabel() throws {
        let top = item(0, 0), bottom = item(0, 50)
        let sides = LabelPlacer.sides(for: [top, bottom], obstacles: [])
        let side = try #require(sides[bottom.id])
        #expect(side != .above)
        let label = LabelPlacer.rect(side: side, bounds: bottom.bounds, size: size)
        #expect(!label.intersects(top.bounds))
    }

    @Test func aFreePreviousChoiceIsKept() {
        let part = item(0, 0)
        let sides = LabelPlacer.sides(for: [part], obstacles: [], previous: [part.id: .right])
        #expect(sides[part.id] == .right)
    }

    @Test func largeCircuitsPlaceWithoutOverlap() {
        let items = (0..<2000).map { item(CGFloat($0 % 40) * 200, CGFloat($0 / 40) * 100) }
        let sides = LabelPlacer.sides(for: items, obstacles: [])
        #expect(sides.count == items.count)
        #expect(items.allSatisfy { sides[$0.id] == .above })
    }
}
