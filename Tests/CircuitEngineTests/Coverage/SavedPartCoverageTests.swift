import CircuitCore
import Foundation
import Testing

@Suite("Coverage: saved parts")
struct SavedPartCoverageTests {
    private func definition(_ typeID: String, containing: [ComponentInstance] = []) -> SubcircuitDefinition {
        SubcircuitDefinition(typeID: typeID, name: typeID, components: containing, wires: [], pinMappings: [])
    }

    private func part(_ typeID: String) -> ComponentInstance {
        ComponentInstance(typeID: typeID, label: "U1", position: GridPoint(x: 5, y: 6))
    }

    @Test("Saving keeps the settings and drops the label, position, schematic place and damage")
    func templateIsCleaned() {
        var component = part("fuse")
        component.rotation = .deg90
        component.flippedHorizontal = true
        component.labelOffset = GridPoint(x: 1, y: 1)
        component.schematicPosition = GridPoint(x: 2, y: 2)
        component.schematicRotation = .deg180
        component.properties = ["maxCurrent": .double(2), "blown": .bool(true)]
        let saved = SavedPart(name: "Fast fuse", component: component, in: CircuitDocument())
        #expect(saved.name == "Fast fuse")
        #expect(saved.typeID == "fuse")
        #expect(saved.template.label == "")
        #expect(saved.template.position == .zero)
        #expect(saved.template.labelOffset == nil)
        #expect(saved.template.schematicPosition == nil)
        #expect(saved.template.schematicRotation == nil)
        #expect(saved.template.properties == ["maxCurrent": .double(2)])
        #expect(saved.template.rotation == .deg90)
        #expect(saved.template.flippedHorizontal)
    }

    @Test("A custom IC inside a custom IC is saved with both definitions")
    func nestedDefinitionsAreFollowed() {
        let inner = definition("inner")
        let outer = definition("outer", containing: [part("inner"), part("inner")])
        let unused = definition("unused")
        let document = CircuitDocument(subcircuits: [inner, outer, unused])
        let saved = SavedPart(name: "Nest", component: part("outer"), in: document)
        #expect(Set(saved.subcircuits.map(\.typeID)) == ["inner", "outer"])
        #expect(saved.subcircuits.count == 2)
    }

    @Test("Definitions that contain each other do not loop for ever")
    func cyclicDefinitionsTerminate() {
        let a = definition("a", containing: [part("b")])
        let b = definition("b", containing: [part("a")])
        let saved = SavedPart(name: "Loop", component: part("a"), in: CircuitDocument(subcircuits: [a, b]))
        #expect(saved.subcircuits.count == 2)
    }

    @Test("Installing adds only the missing definitions, and is safe to repeat")
    func installingIsIdempotent() {
        let inner = definition("inner")
        let outer = definition("outer", containing: [part("inner")])
        let saved = SavedPart(
            name: "Nest",
            component: part("outer"),
            in: CircuitDocument(subcircuits: [inner, outer])
        )
        let once = saved.installingDefinitions(in: CircuitDocument(subcircuits: [inner]))
        #expect(once.subcircuits.map(\.typeID) == ["inner", "outer"])
        #expect(saved.installingDefinitions(in: once) == once)
    }

    @Test("Each placement is a new part that keeps the saved settings")
    func instances() {
        var component = part("resistor")
        component.rotation = .deg270
        component.properties = ["resistance": .double(470)]
        let saved = SavedPart(name: "470", component: component, in: CircuitDocument())
        let first = saved.instance(label: "R1", position: GridPoint(x: 3, y: 4))
        let second = saved.instance(label: "R2", position: .zero, rotation: .deg0)
        #expect(first.id != second.id)
        #expect(first.id != saved.template.id)
        #expect(first.label == "R1")
        #expect(first.position == GridPoint(x: 3, y: 4))
        #expect(first.rotation == .deg270)
        #expect(second.rotation == .deg0)
        #expect(second.properties == ["resistance": .double(470)])
    }

    @Test("A dragged part arrives whole")
    func dragPayloadRoundTrip() {
        let document = CircuitDocument(subcircuits: [definition("chip")])
        let saved = SavedPart(name: "Ω chip", component: part("chip"), in: document)
        #expect(SavedPart(dragPayload: saved.dragPayload) == saved)
    }

    @Test(
        "Other dragged text is not read as a part",
        arguments: ["", "resistor", "savedpart:", "savedpart:!!!", "savedpart:aGVsbG8="]
    )
    func foreignPayloadsAreRefused(payload: String) {
        #expect(SavedPart(dragPayload: payload) == nil)
    }
}
