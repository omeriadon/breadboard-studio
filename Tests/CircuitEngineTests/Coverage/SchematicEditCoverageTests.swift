import CircuitCore
@testable import CircuitEngine
import Foundation
import Testing

@Suite("Coverage: editing through the schematic")
struct SchematicEditCoverageTests {
    private func template(_ id: String) throws -> CircuitDocument {
        try #require(TemplateLibrary.all.first { $0.id == id }).build()
    }

    /// Wire ends that point at a part or board the document no longer has.
    private func danglingWires(_ document: CircuitDocument) -> [UUID] {
        document.wires.filter { wire in
            [wire.start, wire.end].contains { document.worldPosition(for: $0) == nil }
        }
        .map(\.id)
    }

    @Test("Turning and mirroring a symbol leaves the breadboard pose alone", arguments: ["R1", "VM1"])
    func poseStaysOnTheSchematic(label: String) throws {
        let document = try template("breadboard_led")
        let sheet = SchematicSheet(document)
        var view = sheet.document
        let index = try #require(view.components.firstIndex { $0.label == label })
        view.components[index].rotation = view.components[index].rotation == .deg90 ? .deg180 : .deg90
        view.components[index].flippedHorizontal.toggle()
        view.components[index].flippedVertical.toggle()
        let merged = sheet.merging(view).document
        let stored = try #require(merged.components.first { $0.label == label })
        let original = try #require(document.components.first { $0.label == label })

        #expect(stored.rotation == original.rotation)
        #expect(stored.flippedHorizontal == original.flippedHorizontal)
        #expect(stored.flippedVertical == original.flippedVertical)
        #expect(stored.schematicRotation == view.components[index].rotation)
        #expect(stored.schematicFlippedHorizontal == view.components[index].flippedHorizontal)
        #expect(stored.schematicFlippedVertical == view.components[index].flippedVertical)
    }

    @Test("A schematic pose survives saving and reopening the file")
    func poseSurvivesTheFile() throws {
        let document = try template("free_form_led")
        let sheet = SchematicSheet(document)
        var view = sheet.document
        view.components[0].position = view.components[0].position + GridPoint(x: 0, y: 30)
        view.components[0].flippedVertical.toggle()
        let merged = sheet.merging(view).document
        let reopened = try CircuitDocument.decodeJSON(merged.encodeJSON())
        let after = try #require(SchematicSheet(reopened).document.component(id: view.components[0].id))

        #expect(after.position == view.components[0].position)
        #expect(after.flippedVertical == view.components[0].flippedVertical)
    }

    @Test("A part added on the schematic is parked clear of everything on the board")
    func addedPartsArePlacedClear() throws {
        let document = try template("breadboard_led")
        let sheet = SchematicSheet(document)
        var view = sheet.document
        let added = ["R8", "R9"].enumerated().map { index, label in
            ComponentInstance(typeID: "resistor", label: label, position: GridPoint(x: 70 + index * 10, y: 5))
        }
        view.components += added
        let merged = sheet.merging(view).document

        let stored = try added.map { part in
            try #require(merged.component(id: part.id))
        }
        let floor = document.breadboards.map { $0.position.y + $0.spec.gridSize.height }.max() ?? 0
        for (part, dropped) in zip(stored, added) {
            #expect(part.position.y > floor)
            #expect(part.schematicPosition == dropped.position)
        }
        #expect(stored[0].position != stored[1].position)
    }

    /// Which pins are joined to which, ignoring one part.
    private func connections(_ document: CircuitDocument, without removed: UUID) -> Set<Set<String>> {
        var builder = NetlistBuilder(document: document, catalog: .shared)
        let netlist = builder.build()
        var groups: [Int: Set<String>] = [:]
        for component in document.components where component.id != removed {
            for pin in document.descriptor(for: component.typeID)?.pins ?? [] {
                if let net = netlist.net(component.id, pin.id) {
                    groups[net, default: []].insert("\(component.id) \(pin.id)")
                }
            }
        }
        return Set(groups.values.filter { $0.count > 1 })
    }

    @Test("Deleting any one part keeps every other connection", arguments: TemplateLibrary.all.map(\.id))
    func deletingKeepsTheOtherConnections(id: String) throws {
        let document = try template(id)
        let sheet = SchematicSheet(document)
        for part in sheet.document.components where document.component(id: part.id) != nil {
            var view = sheet.document
            view.removeComponents(ids: [part.id])
            let merged = sheet.merging(view).document

            #expect(merged.component(id: part.id) == nil, "\(part.label)")
            #expect(danglingWires(merged) == [], "deleting \(part.label)")
            #expect(
                connections(merged, without: part.id) == connections(document, without: part.id),
                "deleting \(part.label)"
            )
        }
    }

    @Test("Deleting a part on the schematic takes its stored wires with it")
    func deletingTakesItsWires() throws {
        let document = try template("free_form_led")
        try #require(danglingWires(document).isEmpty)
        let sheet = SchematicSheet(document)
        let part = try #require(sheet.document.components.first { $0.label == "R1" })
        var view = sheet.document
        view.removeComponents(ids: [part.id])
        let merged = sheet.merging(view).document

        #expect(danglingWires(merged) == [])
    }

    @Test("Swapping one part for another in a single edit removes the old one and adds the new")
    func replacingAPart() throws {
        let document = try template("free_form_led")
        let sheet = SchematicSheet(document)
        var view = sheet.document
        let old = try #require(view.components.first { $0.label == "R1" })
        view.removeComponents(ids: [old.id])
        let new = ComponentInstance(typeID: "resistor", label: "R7", position: old.position)
        view.components.append(new)
        let merged = sheet.merging(view).document

        #expect(merged.component(id: old.id) == nil)
        #expect(merged.component(id: new.id) != nil)
        #expect(danglingWires(merged) == [])
    }

    @Test("Recoloring a wire on the schematic reaches the stored wire")
    func wireColorAndLabel() throws {
        let document = try template("free_form_led")
        let sheet = SchematicSheet(document)
        var view = sheet.document
        let index = try #require(view.wires.firstIndex { wire in
            document.wires.contains { $0.id == wire.id }
        })
        let color = try #require(WireColor.allCases.first { $0 != view.wires[index].color })
        view.wires[index].color = color
        view.wires[index].label = "sense"
        let merged = sheet.merging(view).document
        let stored = try #require(merged.wires.first { $0.id == view.wires[index].id })

        #expect(stored.color == color)
        #expect(stored.label == "sense")
        #expect(merged.wires.map(\.start) == document.wires.map(\.start))
        #expect(merged.wires.map(\.end) == document.wires.map(\.end))
    }

    @Test("A note moved on the schematic stays put on the board")
    func movingANote() throws {
        var document = try template("free_form_led")
        let note = CanvasLabel(text: "note", position: GridPoint(x: 3, y: 4))
        document.labels = [note]
        let sheet = SchematicSheet(document)
        var view = sheet.document
        view.labels[0].position = GridPoint(x: 40, y: 41)
        let merged = sheet.merging(view).document

        #expect(merged.labels[0].position == note.position)
        #expect(SchematicSheet(merged).document.labels[0].position == GridPoint(x: 40, y: 41))
    }

    @Test("A note written on the schematic and one deleted there both carry across")
    func addingAndDeletingNotes() throws {
        var document = try template("free_form_led")
        document.labels = [CanvasLabel(text: "old", position: .zero)]
        let sheet = SchematicSheet(document)
        var view = sheet.document
        view.labels = [CanvasLabel(text: "new", position: GridPoint(x: 9, y: 9))]
        let merged = sheet.merging(view).document

        #expect(merged.labels.map(\.text) == ["new"])
    }

    @Test("Arranging again forgets poses, routes and dragged names")
    func arrangedForgetsEverything() throws {
        var document = try template("free_form_led")
        document.components[0].schematicPosition = GridPoint(x: 1, y: 2)
        document.components[0].schematicRotation = .deg270
        document.components[0].schematicFlippedHorizontal = true
        document.components[0].schematicFlippedVertical = true
        document.components[0].schematicLabelOffset = GridPoint(x: 3, y: 3)
        document.schematicPositions = ["x": .zero]
        document.schematicRoutes = ["y": [.zero]]
        let arranged = SchematicSheet.arranged(document)

        #expect(arranged.components[0].schematicPosition == nil)
        #expect(arranged.components[0].schematicRotation == nil)
        #expect(arranged.components[0].schematicFlippedHorizontal == nil)
        #expect(arranged.components[0].schematicFlippedVertical == nil)
        #expect(arranged.components[0].schematicLabelOffset == nil)
        #expect(arranged.schematicPositions.isEmpty)
        #expect(arranged.schematicRoutes.isEmpty)
    }
}
