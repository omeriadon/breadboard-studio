import CircuitCore
import Foundation
import Testing

@Suite("Selection modes")
struct SelectionRegionTests {
    let item = CGRect(x: 10, y: 10, width: 20, height: 10)

    private func region(_ rule: BoxSelectionRule, _ points: [(Double, Double)]) -> SelectionRegion {
        SelectionRegion(rule: rule, points: points.map { CGPoint(x: $0.0, y: $0.1) })
    }

    @Test
    func windowNeedsTheWholeItem() {
        #expect(!region(.enclosed, [(0, 0), (20, 30)]).picks(item))
        #expect(region(.enclosed, [(0, 0), (40, 30)]).picks(item))
    }

    @Test
    func crossingNeedsOnlyATouch() {
        #expect(region(.touching, [(0, 0), (20, 30)]).picks(item))
        #expect(region(.touching, [(15, 12), (16, 13)]).picks(item))
        #expect(region(.touching, [(15, 0), (16, 40)]).picks(item))
        #expect(!region(.touching, [(0, 0), (5, 5)]).picks(item))
    }

    @Test
    func directionChoosesWindowOrCrossing() {
        #expect(!region(.byDirection, [(0, 0), (20, 30)]).picks(item))
        #expect(region(.byDirection, [(20, 30), (0, 0)]).picks(item))
    }

    @Test
    func lassoPicksWhatItSurrounds() {
        let around = region(.lasso, [(0, 0), (40, 0), (40, 30), (0, 30)])
        #expect(around.picks(item))
        // A loop with a notch cut into the item does not hold all of it.
        let notched = region(.lasso, [(0, 0), (18, 0), (20, 15), (22, 0), (40, 0), (40, 30), (0, 30)])
        #expect(!notched.picks(item))
        #expect(!region(.lasso, [(0, 0), (20, 0), (20, 30)]).picks(item))
    }

    @Test
    func wiresFollowTheSameRules() {
        let wire = [[CGPoint(x: 0, y: 5), CGPoint(x: 50, y: 5)]]
        #expect(region(.touching, [(20, 0), (30, 10)]).picks(runs: wire))
        #expect(!region(.enclosed, [(20, 0), (30, 10)]).picks(runs: wire))
        #expect(region(.enclosed, [(-1, 0), (51, 10)]).picks(runs: wire))
    }
}
