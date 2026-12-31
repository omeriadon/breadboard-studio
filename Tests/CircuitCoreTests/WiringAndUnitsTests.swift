import CoreGraphics
import Foundation
import Testing
@testable import CircuitCore

private func id(_ number: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
}

private func input(_ number: Int, _ points: [(CGFloat, CGFloat)], _ style: WireRoutingStyle = .orthogonal) -> WireGeometry.Input {
    WireGeometry.Input(id: id(number), points: points.map { CGPoint(x: $0.0, y: $0.1) }, style: style)
}

private func paths(
    _ inputs: [WireGeometry.Input], _ crossing: WireCrossingStyle, corner: WireCornerStyle = .rounded
) -> [UUID: WirePath] {
    WireGeometry.paths(for: inputs, crossing: crossing, corner: corner, hopRadius: 6)
}

private func top(_ path: WirePath) -> CGFloat {
    path.runs.flatMap(\.points).map(\.y).min() ?? 0
}

struct CrossingTests {
    let horizontal = input(1, [(0, 48), (192, 48)], .straight)
    let vertical = input(2, [(96, 0), (96, 96)], .straight)

    @Test func theHorizontalWireHopsAndTheVerticalRunsThrough() {
        let drawn = paths([horizontal, vertical], .hop)
        #expect(abs(top(drawn[id(1)]!) - 42) < 0.01)
        #expect(drawn[id(2)]!.runs.map(\.points) == [vertical.points])
    }

    @Test func aGapBreaksTheWireAroundTheCrossing() {
        let runs = paths([horizontal, vertical], .gap)[id(1)]!.runs
        #expect(runs.count == 2)
        #expect(runs[0].points.last == CGPoint(x: 90, y: 48))
        #expect(runs[1].points.first == CGPoint(x: 102, y: 48))
        #expect(runs[1].start == 102)
    }

    @Test func plainLeavesBothAlone() {
        let drawn = paths([horizontal, vertical], .plain)
        #expect(drawn[id(1)]!.runs.map(\.points) == [horizontal.points])
    }

    @Test func theHopDoesNotDependOnOrderDirectionOrUnrelatedWires() {
        let before = paths([horizontal, vertical], .hop)
        let reversed = WireGeometry.Input(id: vertical.id, points: vertical.points.reversed(), style: .straight)
        let unrelated = input(9, [(400, 400), (500, 400)])
        let after = paths([unrelated, reversed, horizontal], .hop)
        #expect(after[id(1)] == before[id(1)])
    }

    @Test func equallySteepWiresAreSettledByID() {
        let rising = input(1, [(0, 96), (96, 0)], .straight)
        let falling = input(2, [(0, 0), (96, 96)], .straight)
        for order in [[rising, falling], [falling, rising]] {
            let drawn = paths(order, .gap)
            #expect(drawn[id(1)]!.runs.count == 1)
            #expect(drawn[id(2)]!.runs.count == 2)
        }
    }

    @Test func wiresThatShareAnEndOrOnlyTouchDoNotHop() {
        let fromSameNode = input(2, [(0, 48), (0, 96)])
        let endingOnIt = input(3, [(96, 48), (96, 0)])
        let drawn = paths([horizontal, fromSameNode, endingOnIt], .hop)
        #expect(drawn[id(1)]!.runs.map(\.points) == [horizontal.points])

        // Two corners touching at one point.
        let a = input(4, [(0, 0), (48, 0), (48, 48)])
        let b = input(5, [(96, 0), (48, 0), (48, -48)])
        let touching = paths([a, b], .gap, corner: .square)
        #expect(touching[id(4)]!.runs.count == 1)
        #expect(touching[id(5)]!.runs.count == 1)
    }

    @Test func aWireThatCannotHopAtItsCornerLeavesItToTheOther() {
        let cornered = input(1, [(0, 48), (99, 48), (99, 96)])
        let drawn = paths([cornered, vertical], .gap, corner: .square)
        #expect(drawn[id(1)]!.runs.count == 1)
        #expect(drawn[id(2)]!.runs.count == 2)
    }

    @Test func neighbouringCrossingsShareOneHop() {
        let second = input(3, [(104, 0), (104, 96)], .straight)
        let hop = paths([horizontal, vertical, second], .hop)[id(1)]!
        #expect(hop.distance(to: CGPoint(x: 100, y: 42)) < 0.1)
        #expect(paths([horizontal, vertical, second], .gap)[id(1)]!.runs.count == 2)
    }

    @Test(arguments: WireCornerStyle.allCases)
    func everyShapeCanBeCrossed(corner: WireCornerStyle) {
        let jumper = input(1, [(0, 96), (192, 96)], .jumperCurved)
        let bent = input(2, [(48, 0), (48, 144), (240, 144)])
        let diagonal = input(3, [(96, 0), (144, 192)], .straight)
        let drawn = paths([jumper, bent, diagonal], .gap, corner: corner)
        #expect(drawn.values.map(\.runs.count).reduce(0, +) > 3)
    }

    @Test func dotsFollowTheDrawnPathAndSkipGaps() {
        let gap = paths([horizontal, vertical], .gap)[id(1)]!
        let dots = gap.samples(spacing: 4, offset: 0)
        #expect(!dots.isEmpty)
        #expect(!dots.contains { $0.x > 90.5 && $0.x < 101.5 })
        let hop = paths([horizontal, vertical], .hop)[id(1)]!
        #expect(hop.samples(spacing: 4, offset: 0).contains { $0.y < 44 })
    }

    @Test func cornersAreShaped() {
        let bent = [CGPoint(x: 0, y: 0), CGPoint(x: 48, y: 0), CGPoint(x: 48, y: 48)]
        #expect(WireGeometry.flatten(bent, style: .orthogonal, corner: .square) == bent)
        #expect(WireGeometry.flatten(bent, style: .orthogonal, corner: .chamfered)
                == [bent[0], CGPoint(x: 36, y: 0), CGPoint(x: 48, y: 12), bent[2]])
        let rounded = WirePath(points: WireGeometry.flatten(bent, style: .orthogonal, corner: .rounded))
        let cornerDistance = rounded.distance(to: bent[1])
        #expect(cornerDistance > 1.5 && cornerDistance < 2.5)
    }
}

struct AutoRouteTests {
    private func p(_ x: Int, _ y: Int) -> GridPoint { GridPoint(x: x, y: y) }

    private func cells(_ path: [GridPoint]) -> Set<GridPoint> {
        var result: Set<GridPoint> = []
        for (a, b) in zip(path, path.dropFirst()) {
            for step in 0...a.manhattanDistance(to: b) {
                result.insert(p(a.x + (b.x - a.x).signum() * step, a.y + (b.y - a.y).signum() * step))
            }
        }
        return result
    }

    @Test func keepsOffABodyByASquare() {
        let body = RoutingObstacle(minX: 8, minY: 3, maxX: 12, maxY: 7)
        let path = WireRouter.autoRoute(from: p(0, 5), to: p(20, 5), in: RoutingField(obstacles: [body]))
        #expect(path.first == p(0, 5) && path.last == p(20, 5))
        let beside = RoutingObstacle(minX: 7, minY: 2, maxX: 13, maxY: 8)
        #expect(!cells(path).contains(where: beside.contains))
    }

    @Test func runsBesideAnotherWireRatherThanOnIt() {
        let existing = [p(0, 0), p(20, 0)]
        let path = WireRouter.autoRoute(from: p(2, 1), to: p(18, -1), in: RoutingField(wires: [existing]))
        let shared = cells(path).intersection(cells(existing))
        // It crosses once, and never runs along it.
        #expect(shared.count == 1)
    }

    @Test func parallelWiresSpaceEvenly() {
        var field = RoutingField()
        var lanes: [Set<GridPoint>] = []
        for offset in 0..<4 {
            let path = WireRouter.autoRoute(from: p(offset, 10 + offset), to: p(30 - offset, offset), in: field)
            field.wires.append(path)
            lanes.append(cells(path))
        }
        for (index, lane) in lanes.enumerated() {
            for other in lanes[(index + 1)...] {
                // Crossing is allowed; sharing a stretch is not.
                #expect(lane.intersection(other).count <= 2)
            }
        }
    }

    /// Work is measured in search steps, so the result does not depend on how fast the machine is.
    @Test func wiresFarFromARouteAddNoSearchWork() {
        var field = RoutingField()
        for row in 0..<300 {
            field.wires.append([p(0, row * 2), p(60, row * 2)])
            field.obstacles.append(RoutingObstacle(minX: 70, minY: row * 4, maxX: 74, maxY: row * 4 + 1))
        }
        var crowded = field
        for row in 0..<3_000 {
            crowded.wires.append([p(500, row), p(560, row)])
        }
        for x in 0..<20 {
            var steps = 0
            var crowdedSteps = 0
            let path = WireRouter.autoRoute(from: p(5, 101), to: p(40 + x, 141), in: field) { steps = $0 }
            let crowdedPath = WireRouter.autoRoute(from: p(5, 101), to: p(40 + x, 141), in: crowded) { crowdedSteps = $0 }
            #expect(path == crowdedPath)
            #expect(steps == crowdedSteps)
            #expect(steps > 0)
            #expect(steps < WireRouter.autoRouteNodeBudget)
        }
    }
}

struct DocumentUnitsTests {
    @Test func oldFilesOpenAtBreadboardPitchAndAreWrittenBackUnchanged() throws {
        let document = CircuitDocument(title: "Old")
        let data = try document.encodeJSON()
        #expect(!String(decoding: data, as: UTF8.self).contains("units"))
        let loaded = try CircuitDocument.decodeJSON(data)
        #expect(loaded.resolvedUnits == DocumentUnits(unit: .millimetres, millimetresPerSquare: 2.54))
    }

    @Test func unitsAreSavedInTheFileWithoutTouchingTheCircuit() throws {
        var document = CircuitDocument(wires: [Wire(start: .gridJunction(.zero), end: .gridJunction(GridPoint(x: 4, y: 0)))])
        let wires = document.wires
        document.resolvedUnits = DocumentUnits(unit: .mils, millimetresPerSquare: 5.08)
        let loaded = try CircuitDocument.decodeJSON(document.encodeJSON())
        #expect(loaded.resolvedUnits == document.resolvedUnits)
        #expect(loaded.wires == wires)
        document.resolvedUnits = .standard
        #expect(document.units == nil)
    }

    @Test func damagedUnitsFallBack() throws {
        let json = #"{"unit": "furlong", "millimetresPerSquare": -3}"#
        let units = try JSONDecoder().decode(DocumentUnits.self, from: Data(json.utf8))
        #expect(units == .standard)
    }

    @Test func formatting() {
        #expect(DocumentUnits.standard.format(squares: 1) == "2.54 mm")
        #expect(DocumentUnits.standard.format(squares: 5) == "12.70 mm")
        #expect(DocumentUnits(unit: .inches).format(squares: 1) == "0.100 in")
        #expect(DocumentUnits(unit: .mils).format(squares: 1) == "100 mil")
        #expect(DocumentUnits(millimetresPerSquare: 0.125).format(squares: 1) == "0.125 mm")
        let near = DocumentUnits.standard.format(point: GridPoint(x: 1, y: 1))
        let far = DocumentUnits.standard.format(point: GridPoint(x: 30, y: -30))
        #expect(near.count == far.count)
    }

    @Test func junctionDotSizes() {
        #expect(JunctionDotSize.off.radius(wireWidth: 2.6) == nil)
        #expect(JunctionDotSize.medium.radius(wireWidth: 2.6) == 4.2)
        #expect(JunctionDotSize.small.radius(wireWidth: 2.6)! < JunctionDotSize.large.radius(wireWidth: 2.6)!)
    }
}
