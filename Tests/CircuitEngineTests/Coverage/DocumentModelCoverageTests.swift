import CircuitCore
import Foundation
import Testing

@Suite("Coverage: document loading, editing and history")
struct DocumentModelCoverageTests {
    private func resistor(_ label: String, at x: Int = 0) -> ComponentInstance {
        ComponentInstance(typeID: "resistor", label: label, position: GridPoint(x: x, y: 0))
    }

    private func wire(_ a: ComponentInstance, _ b: ComponentInstance) -> Wire {
        Wire(
            start: .componentPin(componentID: a.id, pinID: "1"),
            end: .componentPin(componentID: b.id, pinID: "2")
        )
    }

    private func object(_ document: CircuitDocument) throws -> [String: Any] {
        let json = try JSONSerialization.jsonObject(with: document.encodeJSON())
        return try #require(json as? [String: Any])
    }

    @Test("A file holding only the original keys opens with everything newer left empty")
    func oldestFileShapeOpens() throws {
        let json = """
        {"schemaVersion":1,"title":"Old","notes":"n","breadboards":[],"components":[],"wires":[],"subcircuits":[]}
        """
        let document = try CircuitDocument.decodeJSON(Data(json.utf8))
        #expect(document.title == "Old")
        #expect(document.id == nil)
        #expect(document.labels.isEmpty)
        #expect(document.netLabels.isEmpty)
        #expect(document.wireBuses.isEmpty)
        #expect(document.customParts.isEmpty)
        #expect(document.pcbBoards.isEmpty)
        #expect(document.pcbTraces.isEmpty)
        #expect(document.pcbVias.isEmpty)
        #expect(document.pcbFootprints.isEmpty)
        #expect(document.units == nil)
        #expect(document.resolvedUnits == .standard)
    }

    @Test(
        "A file missing a required key is refused rather than half opened",
        arguments: ["schemaVersion", "title", "notes", "breadboards", "components", "wires", "subcircuits"]
    )
    func missingRequiredKeyThrows(key: String) throws {
        var json = try object(CircuitDocument())
        json.removeValue(forKey: key)
        let data = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: DecodingError.self) {
            try CircuitDocument.decodeJSON(data)
        }
    }

    @Test("Damaged input throws", arguments: ["", "{", "[]", "null", "not json"])
    func damagedInputThrows(input: String) {
        #expect(throws: (any Error).self) {
            try CircuitDocument.decodeJSON(Data(input.utf8))
        }
    }

    @Test("Standard units are not written, so untouched files stay unchanged")
    func standardUnitsStayOutOfTheFile() throws {
        var document = CircuitDocument()
        document.resolvedUnits = DocumentUnits(unit: .inches, millimetresPerSquare: 5)
        #expect(try object(document)["units"] != nil)
        #expect(try CircuitDocument.decodeJSON(document.encodeJSON()) == document)
        document.resolvedUnits = .standard
        #expect(document.units == nil)
        #expect(try object(document)["units"] == nil)
    }

    @Test("Removing a part takes its wires at either end and leaves the rest")
    func removingPartsRemovesTheirWires() {
        let a = resistor("R1")
        let b = resistor("R2", at: 10)
        let c = resistor("R3", at: 20)
        var document = CircuitDocument(components: [a, b, c], wires: [wire(a, b), wire(c, a), wire(b, c)])
        let survivor = document.wires[2].id
        document.removeComponents(ids: [a.id])
        #expect(document.components.map(\.label) == ["R2", "R3"])
        #expect(document.wires.map(\.id) == [survivor])
    }

    @Test("Removing a breadboard takes wires plugged into it at either end")
    func removingBreadboardsRemovesTheirWires() {
        let board = BreadboardInstance(kind: .half400, label: "BB1", position: .zero)
        let part = resistor("R1")
        let pin = PinEndpoint.componentPin(componentID: part.id, pinID: "1")
        let hole = PinEndpoint.breadboardHole(breadboardID: board.id, holeID: "A1")
        let free = Wire(start: pin, end: .gridJunction(GridPoint(x: 1, y: 1)))
        var document = CircuitDocument(
            breadboards: [board],
            components: [part],
            wires: [Wire(start: hole, end: pin), Wire(start: pin, end: hole), free]
        )
        document.removeBreadboards(ids: [board.id])
        #expect(document.breadboards.isEmpty)
        #expect(document.wires.map(\.id) == [free.id])
    }

    @Test("New labels fill the first gap")
    func nextLabelFillsGaps() {
        let document = CircuitDocument(components: [resistor("R1"), resistor("R3"), resistor("D1")])
        #expect(document.nextLabel(forPrefix: "R") == "R2")
        #expect(document.nextLabel(forPrefix: "D") == "D2")
        #expect(document.nextLabel(forPrefix: "C") == "C1")
        #expect(document.nextBreadboardLabel() == "BB1")
    }

    @Test("A junction and a missing part resolve as expected")
    func worldPositions() {
        let part = resistor("R1", at: 7)
        let document = CircuitDocument(components: [part])
        let point = GridPoint(x: 3, y: 4)
        #expect(document.worldPosition(for: .gridJunction(point)) == point)
        #expect(document.worldPosition(for: .componentPin(componentID: UUID(), pinID: "1")) == nil)
        #expect(document.worldPosition(for: .componentPin(componentID: part.id, pinID: "nope")) == nil)
        #expect(document.worldPosition(for: .breadboardHole(breadboardID: UUID(), holeID: "A1")) == nil)
    }

    @Test("Undo and redo walk the recorded steps, and a new edit drops the redo steps")
    func historyUndoRedo() {
        let history = CircuitHistory()
        let first = CircuitDocument(title: "1")
        let second = CircuitDocument(title: "2")
        let third = CircuitDocument(title: "3")
        #expect(history.undo(current: first) == nil)
        history.recordSnapshot(first)
        history.recordSnapshot(first)
        history.recordSnapshot(second)
        #expect(history.undo(current: third) == second)
        #expect(history.undo(current: second) == first)
        #expect(!history.canUndo)
        #expect(history.redo(current: first) == second)
        history.recordSnapshot(third)
        #expect(!history.canRedo)
    }

    @Test("History keeps only the newest steps")
    func historyDepth() {
        let history = CircuitHistory(maxDepth: 3)
        for index in 1...10 {
            history.recordSnapshot(CircuitDocument(title: "\(index)"))
        }
        var current = CircuitDocument(title: "now")
        var seen: [String] = []
        while let previous = history.undo(current: current) {
            seen.append(previous.title)
            current = previous
        }
        #expect(seen == ["10", "9", "8"])
    }

    @Test("Renaming reaches every step, so undo does not bring the old name back")
    func historyRetitle() {
        let history = CircuitHistory()
        history.recordSnapshot(CircuitDocument(title: "a"))
        history.recordSnapshot(CircuitDocument(title: "b"))
        _ = history.undo(current: CircuitDocument(title: "c"))
        history.retitle("Named")
        #expect(history.undo(current: CircuitDocument())?.title == "Named")
    }

    @Test("Collapsing folds the steps after a point into one")
    func historyCollapse() {
        let history = CircuitHistory()
        let steps = (1...4).map { CircuitDocument(title: "\($0)") }
        steps.forEach { history.recordSnapshot($0) }
        history.collapse(to: steps[1])
        #expect(history.undo(current: CircuitDocument(title: "5")) == steps[1])
        #expect(history.undo(current: steps[1]) == steps[0])
        #expect(!history.canUndo)
    }

    @Test("Another device's edits survive being carried into an older snapshot")
    func rebasingCarriesAddEditAndDelete() {
        let kept = resistor("R1")
        let deleted = resistor("R2", at: 10)
        let localOnly = resistor("R3", at: 20)
        let old = CircuitDocument(components: [kept, deleted])
        var edited = kept
        edited.position = GridPoint(x: 99, y: 0)
        let added = resistor("R4", at: 30)
        var new = CircuitDocument(title: "Remote", components: [edited, added])
        new.resolvedUnits = DocumentUnits(unit: .mils)

        let snapshot = CircuitDocument(notes: "mine", components: [kept, deleted, localOnly])
        let result = snapshot.rebasing(from: old, to: new)

        // The added part goes where the other device has it, not at the end.
        #expect(result.components.map(\.label) == ["R1", "R4", "R3"])
        #expect(result.component(id: kept.id)?.position.x == 99)
        #expect(result.title == "Remote")
        #expect(result.notes == "mine")
        #expect(result.resolvedUnits.unit == .mils)
        #expect(snapshot.rebasing(from: old, to: old) == snapshot)
    }

    @Test("Removing labels and net labels by ID leaves the others")
    func removingAnnotations() {
        let note = CanvasLabel(text: "a", position: .zero)
        let other = CanvasLabel(text: "b", position: .zero)
        let net = NetLabel(name: "OUT", position: .zero)
        var document = CircuitDocument(labels: [note, other], netLabels: [net])
        #expect(document.label(id: other.id) == other)
        #expect(document.netLabel(id: net.id) == net)
        document.removeLabels(ids: [note.id])
        document.removeNetLabels(ids: [net.id])
        #expect(document.labels == [other])
        #expect(document.netLabels.isEmpty)
    }

    @Test("A note saved without a size or colour takes the defaults")
    func canvasLabelDefaults() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","text":"hi","position":{"x":1,"y":2}}"#
        let label = try JSONDecoder().decode(CanvasLabel.self, from: Data(json.utf8))
        #expect(label.fontSize == 13)
        #expect(label.colorHex == nil)
    }
}
