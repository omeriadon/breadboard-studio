import CoreGraphics
import Foundation
import Testing
import CircuitCore

private func p(_ x: Int, _ y: Int) -> GridPoint { GridPoint(x: x, y: y) }

/// Every grid point a path passes through.
private func cells(_ path: [GridPoint]) -> [GridPoint] {
    var result = Array(path.prefix(1))
    for (a, b) in zip(path, path.dropFirst()) {
        var point = a
        while point != b {
            point = p(point.x + (b.x - point.x).signum(), point.y + (b.y - point.y).signum())
            result.append(point)
        }
    }
    return result
}

private func isOrthogonal(_ path: [GridPoint]) -> Bool {
    zip(path, path.dropFirst()).allSatisfy { $0.x == $1.x || $0.y == $1.y }
}

private func wire(_ a: GridPoint, _ b: GridPoint, waypoints: [GridPoint] = []) -> Wire {
    Wire(start: .gridJunction(a), end: .gridJunction(b), waypoints: waypoints)
}

@Suite struct AutoRouterTests {
    @Test func goesAroundABlockingBody() {
        let body = RoutingObstacle(minX: 4, minY: -2, maxX: 6, maxY: 2)
        let path = WireRouter.routeAvoidingObstacles(from: p(0, 0), to: p(10, 0), obstacles: [body])
        #expect(path.first == p(0, 0))
        #expect(path.last == p(10, 0))
        #expect(isOrthogonal(path))
        #expect(cells(path).allSatisfy { !body.contains($0) })
        // Up, across and down again: no more bends than needed.
        #expect(path.count == 4)
    }

    @Test func keepsThePlainRouteWhenItIsClear() {
        let far = RoutingObstacle(minX: 30, minY: 30, maxX: 32, maxY: 32)
        let path = WireRouter.routeAvoidingObstacles(from: p(0, 0), to: p(8, 4), obstacles: [far])
        #expect(path == WireRouter.route(from: p(0, 0), to: p(8, 4), style: .orthogonal))
    }

    @Test func fallsBackWhenBoxedIn() {
        let walls = [
            RoutingObstacle(minX: -2, minY: -2, maxX: 2, maxY: -2),
            RoutingObstacle(minX: -2, minY: 2, maxX: 2, maxY: 2),
            RoutingObstacle(minX: -2, minY: -1, maxX: -2, maxY: 1),
            RoutingObstacle(minX: 2, minY: -1, maxX: 2, maxY: 1),
        ]
        let path = WireRouter.routeAvoidingObstacles(from: p(0, 0), to: p(10, 0), obstacles: walls)
        #expect(path == WireRouter.route(from: p(0, 0), to: p(10, 0), style: .orthogonal))
    }

    @Test func fallsBackAtTheNodeBudget() {
        let body = RoutingObstacle(minX: 4, minY: -2, maxX: 6, maxY: 2)
        let path = WireRouter.routeAvoidingObstacles(
            from: p(0, 0), to: p(10, 0), obstacles: [body], maxExpandedNodes: 3
        )
        #expect(path == [p(0, 0), p(10, 0)])
    }

    @Test func leavesItsOwnBodyByTheShortestWay() {
        let own = RoutingObstacle(minX: 0, minY: -1, maxX: 4, maxY: 1)
        // Starting on the left pin, heading right: the route goes round rather than through.
        let path = WireRouter.routeAvoidingObstacles(from: p(0, 0), to: p(10, 0), obstacles: [own])
        #expect(path.last == p(10, 0))
        #expect(cells(path).filter { own.contains($0) }.count <= 3)
    }

    @Test func doesNotRideOnTopOfAParallelWire() {
        let existing = [RoutingSegment(a: p(2, 0), b: p(8, 0))]
        let path = WireRouter.routeAvoidingObstacles(from: p(0, 0), to: p(10, 0), obstacles: [], existingSegments: existing)
        let onTop = cells(path).filter { $0.y == 0 && $0.x > 2 && $0.x < 8 }
        #expect(onTop.isEmpty)
        #expect(path.last == p(10, 0))
    }
}

@Suite struct WireCleanupTests {
    @Test func removesZeroLengthAndDuplicateWires() {
        let keep = wire(p(0, 0), p(5, 0))
        let result = WireCleanup.cleanWires([keep, wire(p(2, 2), p(2, 2)), wire(p(5, 0), p(0, 0))])
        #expect(result.wires == [keep])
    }

    @Test func mergesCollinearRunsAtABareJunction() throws {
        let first = wire(p(0, 0), p(4, 0)), second = wire(p(9, 0), p(4, 0))
        let result = WireCleanup.cleanWires([first, second])
        let merged = try #require(result.wires.first)
        #expect(result.wires.count == 1)
        #expect(merged.id == first.id)
        #expect([merged.start, merged.end] == [.gridJunction(p(0, 0)), .gridJunction(p(9, 0))])
        #expect(merged.waypoints.isEmpty)
        #expect(result.replacements[second.id] == [first.id])
    }

    @Test func keepsAJunctionThatCarriesALabel() {
        let wires = [wire(p(0, 0), p(4, 0)), wire(p(4, 0), p(9, 0))]
        #expect(WireCleanup.cleanWires(wires, anchored: [p(4, 0)]).wires == wires)
    }

    @Test func joinsALooseEndRestingOnAnotherWire() {
        let bar = wire(p(0, 0), p(10, 0))
        let stem = wire(p(5, 5), p(5, 0))
        let result = WireCleanup.cleanWires([bar, stem])
        #expect(result.tJunctions == [p(5, 0)])
        #expect(result.wires.count == 3)
        #expect(result.wires.flatMap { [$0.start, $0.end] }.filter { $0 == .gridJunction(p(5, 0)) }.count == 3)
        #expect(result.replacements[bar.id]?.count == 2)
    }

    @Test func crossingWiresStayApart() {
        let wires = [wire(p(0, 0), p(10, 0)), wire(p(5, -5), p(5, 5))]
        let result = WireCleanup.cleanWires(wires)
        #expect(result.wires == wires)
        #expect(result.tJunctions.isEmpty)
    }

    @Test func scopeLeavesOtherWiresAlone() {
        let stub = wire(p(20, 20), p(20, 20))
        let new = wire(p(0, 0), p(4, 0))
        #expect(WireCleanup.cleanWires([stub, new], scope: [new.id]).wires == [stub, new])

        // An old loose end under a new wire is not silently connected.
        let loose = wire(p(2, 6), p(2, 0))
        #expect(WireCleanup.cleanWires([loose, new], scope: [new.id]).wires == [loose, new])
    }
}

@Suite struct PowerPortNetTests {
    @Test func namesIgnoreCaseOnlyForPowerPorts() {
        var port = PowerRail.standard[2].makePort(at: .zero)
        port.name = "+3.3v"
        #expect(port.netName == "+3.3V")
        #expect(NetLabel(name: "gnd", position: .zero, style: .globalPower).isGround)
        #expect(NetLabel(name: "vcc", position: .zero).netName == "vcc")
    }

    @Test func standardRailsAreInPickerOrder() {
        #expect(PowerRail.standard.map(\.name) == ["GND", "VCC", "+3.3V", "+5V", "+12V", "-12V", "VBAT"])
        #expect(PowerRail.standard[0].makePort(at: .zero).style == .ground)
    }

    @Test func sameNamedPortsJoinSeparateSubCircuits() throws {
        let catalog = ComponentCatalog.shared
        let resistors = (0..<2).map {
            ComponentInstance(typeID: "resistor", label: "R\($0 + 1)", position: p($0 * 20, 0))
        }
        let descriptor = try #require(catalog.descriptor(for: "resistor"))
        func pin(_ index: Int, _ id: String) throws -> GridPoint {
            resistors[index].worldPosition(for: try #require(descriptor.pins.first { $0.id == id }))
        }
        let rail = PowerRail.standard[2], ground = PowerRail.standard[0]
        var lowerCase = rail.makePort(at: try pin(1, "a"))
        lowerCase.name = "+3.3v"
        let document = CircuitDocument(components: resistors, netLabels: [
            rail.makePort(at: try pin(0, "a")), lowerCase,
            ground.makePort(at: try pin(0, "b")), ground.makePort(at: try pin(1, "b")),
        ])
        let text = SPICEExporter.export(document: document)
        let elements = text.split(separator: "\n").filter { $0.hasPrefix("R") }.map { $0.split(separator: " ") }
        #expect(elements.count == 2)
        #expect(elements[0][1] == elements[1][1])
        #expect(elements[0][2] == "0")
        #expect(elements[1][2] == "0")
    }
}

@Suite struct WireBusTests {
    private func document(count: Int = 8) -> CircuitDocument {
        var result = CircuitDocument()
        for row in 0..<count {
            result.wires.append(wire(p(0, row), p(20, row)))
        }
        return result
    }

    @Test func bundlingLeavesTheWiringUntouched() throws {
        var subject = document()
        let wires = subject.wires
        let bundled = subject.bundleWires(Set(wires.map(\.id)))
        let bus = try #require(bundled)
        #expect(bus.name == "D[0..7]")
        #expect(bus.wireIDs == wires.map(\.id))
        #expect(bus.collapsed)
        #expect(subject.wires == wires)
        #expect(subject.collapsedWireIDs == Set(wires.map(\.id)))

        subject.toggleBusCollapsed(busID: bus.id)
        #expect(subject.collapsedWireIDs.isEmpty)
        subject.unbundle(busID: bus.id)
        #expect(subject.wireBuses.isEmpty)
        #expect(subject.wires == wires)
    }

    @Test func oneWireIsNotABusAndASecondBusGetsItsOwnName() throws {
        var subject = document(count: 4)
        #expect(subject.bundleWires([subject.wires[0].id]) == nil)
        #expect(subject.bundleWires(Set(subject.wires[0...1].map(\.id)))?.name == "D[0..1]")
        #expect(subject.bundleWires(Set(subject.wires[2...3].map(\.id)))?.name == "A[0..1]")
    }

    @Test func deletingWiresShrinksThenDropsTheBus() {
        var subject = document(count: 3)
        subject.bundleWires(Set(subject.wires.map(\.id)))
        subject.removeWires(ids: [subject.wires[0].id])
        #expect(subject.wireBuses.first?.wireIDs.count == 2)
        subject.removeWires(ids: [subject.wires[0].id])
        #expect(subject.wireBuses.isEmpty)
    }

    @Test func roundTripsAndOlderFilesStillOpen() throws {
        var subject = document(count: 2)
        subject.bundleWires(Set(subject.wires.map(\.id)))
        let reopened = try CircuitDocument.decodeJSON(subject.encodeJSON())
        #expect(reopened == subject)

        var object = try #require(try JSONSerialization.jsonObject(with: subject.encodeJSON()) as? [String: Any])
        object["wireBuses"] = nil
        let older = try CircuitDocument.decodeJSON(JSONSerialization.data(withJSONObject: object))
        #expect(older.wireBuses.isEmpty)
        #expect(older.wires == subject.wires)
    }

    @Test func busGeometryReachesEveryWireEnd() {
        var ends: [(CGPoint, CGPoint)] = []
        for row in 0..<4 {
            let y = CGFloat(row * 24)
            ends.append((CGPoint(x: 0, y: y), CGPoint(x: 480, y: y)))
        }
        let geometry = WireBusGeometry(ends: ends)
        #expect(geometry.taps.count == 8)
        for (start, finish) in ends {
            #expect(geometry.taps.contains { $0.first == start })
            #expect(geometry.taps.contains { $0.first == finish })
        }
        for tap in geometry.taps {
            let from = tap[1], to = tap[2]
            #expect(abs(to.x - from.x) == abs(to.y - from.y))
        }
        #expect(geometry.badge.x == 240)
    }
}
