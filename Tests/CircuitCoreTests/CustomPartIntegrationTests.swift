import CircuitCore
import CircuitEngine
import Foundation
import Testing

private func samplePart() -> CustomPartDefinition {
    CustomPartDefinition(
        name: "Sensor",
        designatorPrefix: "X",
        defaultFootprintID: "HEADER-1x2",
        shapes: [.rect(origin: SymbolPoint(x: 5, y: 3), width: 4, height: 3)],
        pins: [
            SymbolPin(id: "p1", name: "A", number: "1", position: SymbolPoint(x: 4, y: 4), direction: .left),
            SymbolPin(id: "p2", name: "B", number: "2", position: SymbolPoint(x: 10, y: 5), direction: .right),
        ]
    )
}

@Test func designedPartBecomesAPlaceableComponent() throws {
    let part = samplePart()
    let document = CircuitDocument(customParts: [part])
    let descriptor = try #require(document.descriptor(for: part.typeID))

    #expect(descriptor.bodySize == GridSize(width: 6, height: 3))
    #expect(descriptor.pins.map(\.offset) == [GridPoint(x: 0, y: 1), GridPoint(x: 6, y: 2)])
    #expect(PCBFootprintLibrary.defaultFootprintID(for: descriptor) == "HEADER-1x2")
}

@Test func designedPartsSurviveSavingAndSimulateAsOpen() throws {
    let part = samplePart()
    let component = ComponentInstance(typeID: part.typeID, label: "X1", position: GridPoint(x: 0, y: 0))
    let document = CircuitDocument(components: [component], customParts: [part])

    let reloaded = try CircuitDocument.decodeJSON(document.encodeJSON())
    #expect(reloaded.customParts == [part])

    let snapshot = CircuitSimulator().solveDC(document: reloaded)
    #expect(!snapshot.diagnostics.contains { $0.message.contains("unknown component type") })
}
