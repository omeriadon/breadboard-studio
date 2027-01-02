import Foundation
import Testing
import BreadboardStudioApp
import CircuitCore
import CircuitEngine

private func orthogonal(_ path: [GridPoint]) -> Bool {
    zip(path, path.dropFirst()).allSatisfy { $0.x == $1.x || $0.y == $1.y }
}

/// `true` if any segment of `path` passes through a cell of `obstacle`.
private func crosses(_ path: [GridPoint], _ obstacle: RoutingObstacle) -> Bool {
    zip(path, path.dropFirst()).contains { a, b in
        (min(a.x, b.x)...max(a.x, b.x)).contains { x in
            (min(a.y, b.y)...max(a.y, b.y)).contains { y in
                obstacle.contains(GridPoint(x: x, y: y))
            }
        }
    }
}

@Suite("QA: wire routing")
struct QARoutingTests {
    @Test(arguments: [GridPoint(x: 20, y: 0), GridPoint(x: 0, y: 20), GridPoint(x: 20, y: 6), GridPoint(x: 20, y: -6), GridPoint(x: -20, y: 6), GridPoint(x: -20, y: -6)])
    func routeGoesAroundOnePartInTheWay(end: GridPoint) {
        let obstacle = RoutingObstacle(
            minX: end.x / 2 - 2,
            minY: end.y / 2 - 2,
            maxX: end.x / 2 + 2,
            maxY: end.y / 2 + 2
        )
        let path = WireRouter.routeAvoidingObstacles(from: .zero, to: end, obstacles: [obstacle])
        #expect(path.first == .zero && path.last == end)
        #expect(orthogonal(path))
        #expect(!crosses(path, obstacle), "route \(path) runs through the part")
    }

    @Test(arguments: [2, 3, 4, 6])
    func routeWeavesBetweenARowOfICs(count: Int) {
        let obstacles = (0..<count).map { index in
            RoutingObstacle(minX: 3 + index * 7, minY: -3, maxX: 6 + index * 7, maxY: 3)
        }
        let end = GridPoint(x: 3 + count * 7, y: 0)
        let path = WireRouter.routeAvoidingObstacles(from: .zero, to: end, obstacles: obstacles, maxExpandedNodes: 50_000)
        #expect(orthogonal(path))
        for obstacle in obstacles {
            #expect(!crosses(path, obstacle), "route runs through an IC: \(path)")
        }
    }

    @Test func boxedInEndpointFallsBackWithoutHanging() {
        let walls = [
            RoutingObstacle(minX: -3, minY: -3, maxX: 3, maxY: -2),
            RoutingObstacle(minX: -3, minY: 2, maxX: 3, maxY: 3),
            RoutingObstacle(minX: -3, minY: -1, maxX: -2, maxY: 1),
            RoutingObstacle(minX: 2, minY: -1, maxX: 3, maxY: 1)
        ]
        let end = GridPoint(x: 30, y: 30)
        let path = WireRouter.routeAvoidingObstacles(from: .zero, to: end, obstacles: walls)
        #expect(path.first == .zero && path.last == end)
        #expect(orthogonal(path))
    }

    @Test func routingIsDeterministic() {
        let obstacles = (0..<12).map { RoutingObstacle(minX: $0 * 5, minY: ($0 % 3) * 4, maxX: $0 * 5 + 2, maxY: ($0 % 3) * 4 + 3) }
        let first = WireRouter.routeAvoidingObstacles(from: .zero, to: GridPoint(x: 60, y: 12), obstacles: obstacles)
        for _ in 0..<20 {
            #expect(WireRouter.routeAvoidingObstacles(from: .zero, to: GridPoint(x: 60, y: 12), obstacles: obstacles) == first)
        }
    }

    @Test(arguments: WireRoutingStyle.allCases)
    func everyStyleStartsAndEndsOnItsPins(style: WireRoutingStyle) {
        let end = GridPoint(x: 9, y: -4)
        let way = [GridPoint(x: 2, y: 5), GridPoint(x: 7, y: 5)]
        let path = WireRouter.route(from: .zero, to: end, style: style, waypoints: way)
        #expect(path.first == .zero && path.last == end)
        #expect(way.allSatisfy(path.contains))
    }
}

@Suite("QA: wire cleanup and buses")
struct QACleanupAndBusTests {
    private func junction(_ x: Int, _ y: Int) -> PinEndpoint {
        .gridJunction(GridPoint(x: x, y: y))
    }

    @Test func zeroLengthStubsAreRemoved() {
        let stub = Wire(start: junction(3, 3), end: junction(3, 3))
        let real = Wire(start: junction(0, 0), end: junction(5, 0))
        let result = WireCleanup.cleanWires([stub, real])
        #expect(result.wires.map(\.id) == [real.id])
        #expect(result.replacements[stub.id] == [])
    }

    @Test func reversedDuplicateIsRemoved() {
        let first = Wire(start: junction(0, 0), end: junction(5, 0))
        let second = Wire(start: junction(5, 0), end: junction(0, 0))
        #expect(WireCleanup.cleanWires([first, second]).wires.count == 1)
    }

    @Test func looseEndOnAWireBecomesATJunction() {
        let trunk = Wire(start: junction(0, 0), end: junction(10, 0))
        let stem = Wire(start: junction(5, 0), end: junction(5, 6))
        let result = WireCleanup.cleanWires([trunk, stem])
        #expect(result.tJunctions == [GridPoint(x: 5, y: 0)])
        #expect(result.wires.count == 3)
    }

    @Test func collinearSegmentsMergeIntoOneWire() {
        let first = Wire(start: junction(0, 0), end: junction(5, 0))
        let second = Wire(start: junction(5, 0), end: junction(10, 0))
        #expect(WireCleanup.cleanWires([first, second]).wires.count == 1)
    }

    @Test func cleanupIsIdempotent() {
        let wires = [
            Wire(start: junction(0, 0), end: junction(10, 0)),
            Wire(start: junction(5, 0), end: junction(5, 6)),
            Wire(start: junction(2, 2), end: junction(2, 2))
        ]
        let once = WireCleanup.cleanWires(wires)
        let twice = WireCleanup.cleanWires(once.wires)
        #expect(twice.wires == once.wires)
    }

    private func parallel(_ count: Int) -> CircuitDocument {
        CircuitDocument(wires: (0..<count).map { Wire(start: junction(0, $0), end: junction(10, $0), color: .red) })
    }

    @Test(arguments: [2, 4, 8, 16])
    func bundlingAndUnbundlingKeepsEveryWire(count: Int) throws {
        var document = parallel(count)
        let original = document.wires
        let bundled = document.bundleWires(Set(original.map(\.id)))
        let bus = try #require(bundled)
        #expect(bus.wireIDs.count == count)
        #expect(bus.name == "D[0..\(count - 1)]")
        #expect(bus.color == .red)
        #expect(document.wires == original)
        document.toggleBusCollapsed(busID: bus.id)
        #expect(document.wireBus(id: bus.id)?.collapsed == false)
        document.unbundle(busID: bus.id)
        #expect(document.wireBuses.isEmpty)
        #expect(document.wires == original)
    }

    @Test func oneWireCannotMakeABus() {
        var document = parallel(1)
        let bus = document.bundleWires(Set(document.wires.map(\.id)))
        #expect(bus == nil)
    }

    @Test func bundlingDoesNotChangeTheSimulation() throws {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.resistor("R1", 1_000)
        bench.resistor("R2", 2_000)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("V1.pos", "R2.a")
        bench.connect("R1.b", "V1.neg", "GND1.gnd")
        bench.connect("R2.b", "V1.neg")
        let before = bench.solve().totalPowerWatts
        var document = bench.document
        let bundled = document.bundleWires(Set(document.wires.map(\.id)))
        #expect(bundled != nil)
        #expect(CircuitSimulator().solveDC(document: document).totalPowerWatts == before)
    }
}

struct QASICase: Sendable {
    let text: String
    let value: Double?

    static let all: [QASICase] = [
        QASICase(text: "4.7k", value: 4_700), QASICase(text: "4.7K", value: 4_700), QASICase(text: "100n", value: 100e-9),
        QASICase(text: "1Meg", value: 1e6), QASICase(text: "1MEG", value: 1e6), QASICase(text: "1meg", value: 1e6),
        QASICase(text: "1M", value: 1e6), QASICase(text: "1m", value: 1e-3), QASICase(text: "3.3v", value: 3.3),
        QASICase(text: "3.3V", value: 3.3), QASICase(text: "10uF", value: 10e-6), QASICase(text: "10µF", value: 10e-6),
        QASICase(text: "22pF", value: 22e-12), QASICase(text: "2.2 kΩ", value: 2_200), QASICase(text: "10kohm", value: 10_000),
        QASICase(text: "1G", value: 1e9), QASICase(text: "-5", value: -5), QASICase(text: "+5", value: 5),
        QASICase(text: "1e3", value: 1_000), QASICase(text: ".5", value: 0.5), QASICase(text: "4k7", value: 4_700),
        QASICase(text: "2R2", value: 2.2), QASICase(text: "1,000", value: 1_000), QASICase(text: "", value: nil),
        QASICase(text: "   ", value: nil), QASICase(text: "abc", value: nil), QASICase(text: "k", value: nil),
        QASICase(text: "1.2.3", value: nil), QASICase(text: "inf", value: nil), QASICase(text: "nan", value: nil),
        QASICase(text: "0x10", value: nil), QASICase(text: "1e999", value: nil), QASICase(text: "5 apples", value: nil)
    ]
}

@Suite("QA: typed values and net names")
struct QAValueAndNetTests {
    @Test(arguments: QASICase.all)
    func inlineValueParser(row: QASICase) {
        func check() {
            let parsed = SIValue.parse(row.text)
            if let value = row.value {
                #expect(parsed != nil && abs(parsed! - value) <= abs(value) * 1e-9, "\(row.text) parsed as \(String(describing: parsed))")
            } else {
                #expect(parsed == nil, "\(row.text) parsed as \(String(describing: parsed))")
            }
        }
        check()
    }

    @Test(arguments: QASICase.all)
    func popoverSIValueParserMatchesSIValue(row: QASICase) {
        let parsed = SIValueParser.parse(row.text)
        if let value = row.value {
            #expect(parsed != nil && abs(parsed! - value) <= abs(value) * 1e-9, "\(row.text) parsed as \(String(describing: parsed))")
        } else {
            #expect(parsed == nil, "\(row.text) parsed as \(String(describing: parsed))")
        }
    }

    @Test func siValueParserGroupingCommasAndShorthand() {
        let valid: [(String, String?, Double)] = [
            ("1,000", nil, 1_000),
            ("10,000 Ω", "Ω", 10_000),
            ("1,000,000 Hz", "Hz", 1_000_000),
            ("-1,250.5 V", "V", -1_250.5),
            ("+2,500", nil, 2_500),
            ("4k7", "Ω", 4_700),
            ("4k7Ω", "Ω", 4_700),
            ("-4k7", "Ω", -4_700),
            ("2R2", "Ω", 2.2),
            ("3.3v", "V", 3.3),
            ("100nF", "F", 100e-9),
            ("3,950 K", "K", 3_950),
            ("50%", "%", 0.5),
        ]
        for (text, unit, expected) in valid {
            let parsed = SIValueParser.parse(text, expectedUnit: unit)
            let tolerance = max(abs(expected) * 1e-9, 1e-15)
            #expect(parsed != nil && abs(parsed! - expected) <= tolerance, "\(text) parsed as \(String(describing: parsed))")
        }

        let invalid = ["1,00", "1,0000", "1,000,00", ",000", "4k7 apples", "0x10", "inf", "nan"]
        for text in invalid {
            #expect(SIValueParser.parse(text) == nil, "\(text) should be rejected")
        }
    }

    @Test(arguments: [("VCC", "vcc"), ("GND", "gnd"), ("+5V", "+5v"), ("+3.3V", "+3.3v"), ("VBAT", "vbat")])
    func powerRailsIgnoreCase(row: (String, String)) throws {
        let rail = try #require(PowerRail.standard.first { $0.name == row.0 })
        #expect(rail.makePort(at: .zero).answers(to: row.1))
    }

    @Test func signalNetsKeepTheirCase() {
        let label = NetLabel(name: "Data", position: .zero)
        #expect(label.answers(to: "Data"))
        #expect(!label.answers(to: "data"))
    }

    @Test(arguments: [true, false])
    func matchingNetLabelsConnectWithoutAWire(isSameName: Bool) {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.resistor("R1", 1_000)
        bench.ground()
        bench.connect("V1.neg", "GND1.gnd", "R1.b")
        var document = bench.document
        let pins = [(bench.id("V1"), "pos"), (bench.id("R1"), "a")]
        for (index, (part, pin)) in pins.enumerated() {
            guard let point = document.worldPosition(for: .componentPin(componentID: part, pinID: pin)) else {
                Issue.record("missing pin")
                return
            }
            document.netLabels.append(NetLabel(name: isSameName || index == 0 ? "SIG" : "OTHER", position: point))
        }
        let snapshot = CircuitSimulator().solveDC(document: document)
        let current = abs(snapshot.componentTelemetry[bench.id("R1")]?.current ?? 0)
        #expect((current > 0.004) == isSameName)
    }
}

@Suite("QA: mirroring, grab and repeat")
struct QAEditingTests {
    @Test(arguments: Rotation.allCases)
    func screenMirrorTwiceIsIdentity(rotation: Rotation) throws {
        for typeID in ["npn_bjt", "op_amp", "ic_74hc00", "potentiometer"] {
            let descriptor = try #require(ComponentCatalog.shared.descriptor(for: typeID))
            var part = ComponentInstance(typeID: typeID, label: "X", position: .zero, rotation: rotation)
            let before = descriptor.pins.map { part.worldPosition(for: $0) }
            for horizontal in [true, false] {
                part.toggleMirror(screenHorizontal: horizontal)
                let once = descriptor.pins.map { part.worldPosition(for: $0) }
                #expect(Set(horizontal ? once.map(\.y) : once.map(\.x)) == Set(horizontal ? before.map(\.y) : before.map(\.x)))
                part.toggleMirror(screenHorizontal: horizontal)
                #expect(descriptor.pins.map { part.worldPosition(for: $0) } == before)
            }
        }
    }

    @Test func repeatPlacementNumbersPartsInOrderWithoutOverlap() throws {
        var document = CircuitDocument(components: [ComponentInstance(typeID: "resistor", label: "R1", position: .zero)])
        var last = document.components[0]
        for expected in ["R2", "R3", "R4", "R5"] {
            let next = document.repeatPlacement(of: last)
            last = try #require(next)
            #expect(last.label == expected)
            document.components.append(last)
        }
        #expect(Set(document.components.map(\.position)).count == 5)
    }

    @Test func detachGrabLeavesWiresBehind() {
        var bench = QABench()
        bench.resistor("R1", 100)
        bench.resistor("R2", 100)
        bench.connect("R1.b", "R2.a")
        let prepared = bench.document.preparedForGrab(.detach, componentIDs: [bench.id("R1")])
        #expect(prepared.wires.count == 1)
        if case .componentPin(let id, _) = prepared.wires[0].start {
            #expect(id != bench.id("R1"), "the wire is still tied to the moving part")
        }
    }

    @Test func rubberBandGrabKeepsWiresAttached() {
        var bench = QABench()
        bench.resistor("R1", 100)
        bench.resistor("R2", 100)
        bench.connect("R1.b", "R2.a")
        let prepared = bench.document.preparedForGrab(.rubberBand, componentIDs: [bench.id("R1")])
        #expect(prepared.wires == bench.document.wires)
    }

    @Test(arguments: [(320.0, 600.0, false), (390, 844, false), (844, 390, false), (679, 800, false), (680, 480, true), (1_024, 768, true), (1_366, 1_024, true), (1_024, 400, false)])
    func editingNeedsARegularWideWindow(row: (Double, Double, Bool)) {
        let mode = WorkspaceEditingPolicy.mode(horizontalSizeClass: .regular, width: row.0, height: row.1)
        #expect((mode == .fullEditor) == row.2)
        #expect(WorkspaceEditingPolicy.mode(horizontalSizeClass: .compact, width: row.0, height: row.1) == .viewOnly)
    }
}

@Suite("QA: .breadboard file format")
struct QAFileFormatTests {
    @Test(arguments: TemplateLibrary.all.map(\.id))
    func templateRoundTripsAndSimulates(id: String) throws {
        let template = try #require(TemplateLibrary.all.first { $0.id == id })
        let document = template.build()
        let decoded = try CircuitDocument.decodeJSON(document.encodeJSON())
        #expect(decoded == document)
        let snapshot = CircuitSimulator().solveDC(document: document)
        #expect(snapshot.isConverged)
        #expect(snapshot.qaIsFinite)
        #expect(!CircuitLinter.lint(document: document, snapshot: snapshot).contains { $0.severity == .error })
    }

    @Test(arguments: ["id", "wireBuses", "netLabels", "pcbFootprints", "pcbBoards", "pcbTraces", "pcbVias", "labels", "subcircuits", "breadboards", "notes"])
    func legacyFileMissingAKeyStillOpens(key: String) throws {
        let document = TemplateLibrary.makeBreadboardLED()
        var object = try #require(try JSONSerialization.jsonObject(with: document.encodeJSON()) as? [String: Any])
        object.removeValue(forKey: key)
        let data = try JSONSerialization.data(withJSONObject: object)
        let older = ["id", "wireBuses", "netLabels", "pcbFootprints", "pcbBoards", "pcbTraces", "pcbVias", "labels"]
        if older.contains(key) {
            let decoded = try CircuitDocument.decodeJSON(data)
            #expect(decoded.components == document.components)
        } else {
            // Present since the first release: rejecting is fine, crashing is not.
            _ = try? CircuitDocument.decodeJSON(data)
        }
    }

    @Test(arguments: ["", "{", "[]", "null", "42", "\"breadboard\"", "{\"schemaVersion\":\"one\"}", "{\"components\":{}}", "\u{0}\u{1}\u{2}"])
    func corruptFileThrowsInsteadOfOpeningEmpty(text: String) {
        #expect(throws: (any Error).self) {
            try CircuitDocument.decodeJSON(Data(text.utf8))
        }
    }

    @Test(arguments: [1, 10, 100, 1_000])
    func truncatedFileIsRejected(bytes: Int) throws {
        let data = try TemplateLibrary.makeBreadboardLED().encodeJSON()
        #expect(throws: (any Error).self) {
            try CircuitDocument.decodeJSON(Data(data.prefix(bytes)))
        }
    }

    @Test func fileFromANewerVersionIsNotSilentlyOpened() throws {
        var document = TemplateLibrary.makeBreadboardLED()
        document.schemaVersion = CircuitDocument.currentSchemaVersion + 1
        let data = try document.encodeJSON()
        #expect(throws: CircuitDocumentError.newerVersion) {
            try CircuitDocument.decodeJSON(data)
        }
    }

    @Test func unknownPartTypeIsReportedNotCrashed() {
        let document = CircuitDocument(components: [ComponentInstance(typeID: "flux_capacitor", label: "X1", position: .zero)])
        let snapshot = CircuitSimulator().solveDC(document: document)
        #expect(snapshot.diagnostics.contains { $0.severity != .info }, "the part is silently ignored")
    }
}
