import CircuitCore
import Testing

@Suite("Coverage: bill of materials list, outline and preference rules")
struct BillOfMaterialsCoverageTests {
    private func resistor(_ label: String, _ ohms: Double, at x: Int) -> ComponentInstance {
        ComponentInstance(
            typeID: "resistor",
            label: label,
            position: GridPoint(x: x * 10, y: 0),
            properties: ["resistance": .double(ohms)]
        )
    }

    @Test("The list shows exactly what the exported file holds")
    func exportThenParse() {
        let document = CircuitDocument(components: [
            resistor("R1", 1000, at: 0),
            resistor("R2", 1000, at: 1),
            resistor("R3", 4700, at: 2)
        ])
        let lines = BOMLine.parse(csv: BOMExporter.exportCSV(document: document))
        #expect(lines.map(\.quantity).reduce(0, +) == 3)
        #expect(lines.contains { $0.quantity == 2 && $0.designators == "R1, R2" })
        #expect(lines.contains { $0.quantity == 1 && $0.designators == "R3" })
    }

    @Test("Commas, quotes and line breaks inside a field survive", arguments: [
        "R1, R2",
        "the \"good\" one",
        "two\nlines",
        "Ω and µF",
        ""
    ])
    func quoting(text: String) {
        let quoted = "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        let csv = "Quantity,Designators,Part,Value\r\n1,\(quoted),Part,Value\r\n"
        let lines = BOMLine.parse(csv: csv)
        #expect(lines.map(\.designators) == [text])
        #expect(lines.map(\.part) == ["Part"])
        #expect(lines.map(\.value) == ["Value"])
        #expect(lines.map(\.quantity) == [1])
    }

    @Test("Rows that are not four fields with a count are left out", arguments: [
        "x,R1,Resistor,1k",
        "1,R1,Resistor",
        "1,R1,Resistor,1k,extra",
        ""
    ])
    func malformedRows(row: String) {
        let csv = "Quantity,Designators,Part,Value\n\(row)\n2,C1,Capacitor,1u\n"
        #expect(BOMLine.parse(csv: csv).map(\.designators) == ["C1"])
    }

    @Test("A header alone, or nothing at all, lists nothing", arguments: ["", "Quantity,Designators,Part,Value\r\n"])
    func empty(csv: String) {
        #expect(BOMLine.parse(csv: csv).isEmpty)
    }

    @Test("The outline orders R2 before R10 and filters on label, name or value")
    func outline() throws {
        let document = CircuitDocument(components: [
            resistor("R10", 4700, at: 0),
            resistor("R2", 1000, at: 1)
        ])
        let all = try #require(CircuitOutline.groups(of: document).first)
        #expect(all.entries.map(\.title) == ["R2", "R10"])
        #expect(CircuitOutline.groups(of: document, matching: "r10").first?.entries.count == 1)
        #expect(CircuitOutline.groups(of: document, matching: "resist").first?.entries.count == 2)
        #expect(CircuitOutline.groups(of: document, matching: "4.7").first?.entries.map(\.title) == ["R10"])
        #expect(CircuitOutline.groups(of: document, matching: "zzz").isEmpty)
    }

    @Test("A net label with no name still shows, and multi-line notes show on one line")
    func outlineLabels() {
        let document = CircuitDocument(
            labels: [CanvasLabel(text: "first\nsecond", position: .zero)],
            netLabels: [NetLabel(name: "   ", position: .zero)]
        )
        let groups = CircuitOutline.groups(of: document)
        #expect(groups.map(\.name) == ["Labels", "Net Labels"])
        #expect(groups.first?.entries.map(\.title) == ["first second"])
        #expect(groups.last?.entries.map(\.title) == ["?"])
    }

    @Test("A via always keeps a ring of copper around its hole", arguments: PCBRules.viaDiameters, PCBRules.viaDrills)
    func viaRing(diameter: Double, drill: Double) {
        let rules = PCBRules(viaDiameterMM: diameter, viaDrillMM: drill)
        #expect(rules.viaDiameterMM - rules.viaDrillMM >= 0.3 - 1e-9)
        #expect(rules.viaDrillMM <= drill)
    }

    @Test("A box dragged leftward by direction takes anything it touches")
    func boxSelection() {
        for leftward in [true, false] {
            #expect(!BoxSelectionRule.touching.needsEnclosure(leftward: leftward))
            #expect(BoxSelectionRule.enclosed.needsEnclosure(leftward: leftward))
        }
        #expect(!BoxSelectionRule.byDirection.needsEnclosure(leftward: true))
        #expect(BoxSelectionRule.byDirection.needsEnclosure(leftward: false))
    }

    @Test("Finer accuracy never allows fewer steps")
    func accuracyOrder() {
        let steps = SimulationAccuracy.allCases.map(\.maximumSubsteps)
        #expect(steps == steps.sorted())
        #expect(Set(steps).count == steps.count)
    }

    @Test("Junction dots grow with the setting and stay in range", arguments: [0.5, 2.0, 4.0, 50.0])
    func junctionDots(width: Double) throws {
        #expect(JunctionDotSize.off.radius(wireWidth: width) == nil)
        let small = try #require(JunctionDotSize.small.radius(wireWidth: width))
        let medium = try #require(JunctionDotSize.medium.radius(wireWidth: width))
        let large = try #require(JunctionDotSize.large.radius(wireWidth: width))
        #expect(small < medium)
        #expect(medium < large)
        #expect((4.2...9.0).contains(medium))
    }

    @Test("Electron flow is drawn the opposite way to conventional current")
    func currentDirection() {
        #expect(CurrentDirection.conventional.sign == -CurrentDirection.electron.sign)
    }
}
