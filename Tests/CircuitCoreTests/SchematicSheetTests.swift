import Foundation
import Testing
@testable import CircuitCore
@testable import CircuitEngine

/// Every top-level pin, and which others it is joined to.
private func connections(_ document: CircuitDocument) -> [Set<SchematicPin>] {
    var builder = NetlistBuilder(document: document, catalog: .shared)
    let netlist = builder.build()
    var groups: [Int: Set<SchematicPin>] = [:]
    for component in document.components {
        guard let descriptor = document.descriptor(for: component.typeID) else { continue }
        for pin in descriptor.pins {
            if let net = netlist.net(component.id, pin.id) {
                groups[net, default: []].insert(SchematicPin(componentID: component.id, pinID: pin.id))
            }
        }
    }
    return groups.values.filter { $0.count > 1 }.sorted { $0.map(\.key).min()! < $1.map(\.key).min()! }
}

private func bodies(_ document: CircuitDocument) -> [(label: String, rect: (Int, Int, Int, Int))] {
    document.components.compactMap { component in
        guard let descriptor = document.descriptor(for: component.typeID), descriptor.symbolKind != .ground else { return nil }
        let size = GridPoint(x: descriptor.bodySize.width, y: descriptor.bodySize.height).rotated(by: component.rotation)
        var points = descriptor.pins.map { component.worldPosition(for: $0) }
        points += [component.position, component.position + size]
        return (component.label, (points.map(\.x).min()!, points.map(\.y).min()!, points.map(\.x).max()!, points.map(\.y).max()!))
    }
}

private func overlaps(_ document: CircuitDocument) -> [String] {
    let all = bodies(document)
    var result: [String] = []
    for i in all.indices {
        for j in all.indices where j > i {
            let a = all[i].rect, b = all[j].rect
            if a.0 < b.2 && b.0 < a.2 && a.1 < b.3 && b.1 < a.3 { result.append("\(all[i].label) over \(all[j].label)") }
        }
    }
    return result
}

/// What is on screen, leaving aside which positions happen to be stored.
private func drawing(_ document: CircuitDocument) -> CircuitDocument {
    SchematicSheet.arranged(document)
}

private func template(_ id: String) -> CircuitDocument {
    TemplateLibrary.all.first { $0.id == id }!.build()
}

/// Rows of a resistor feeding an LED, all switched from one supply.
private func large(_ pairs: Int) -> CircuitDocument {
    let resistorPins = ComponentCatalog.shared.descriptor(for: "resistor")!.pins.map(\.id)
    let ledPins = ComponentCatalog.shared.descriptor(for: "led_red")!.pins.map(\.id)
    let supply = ComponentInstance(typeID: "battery_9v", label: "BAT1", position: .zero)
    var components = [supply]
    var wires: [Wire] = []
    func pin(_ part: ComponentInstance, _ id: String) -> PinEndpoint { .componentPin(componentID: part.id, pinID: id) }
    var previous: ComponentInstance?
    for index in 0..<pairs {
        let at = GridPoint(x: (index % 10) * 16, y: 8 + (index / 10) * 6)
        let resistor = ComponentInstance(typeID: "resistor", label: "R\(index + 1)", position: at)
        let led = ComponentInstance(typeID: "led_red", label: "D\(index + 1)", position: at + GridPoint(x: 6, y: 0))
        components += [resistor, led]
        // Chains of five, each starting at the supply.
        wires.append(Wire(
            start: index % 5 == 0 ? pin(supply, "pos") : pin(previous!, ledPins[1]),
            end: pin(resistor, resistorPins[0])
        ))
        wires.append(Wire(start: pin(resistor, resistorPins[1]), end: pin(led, ledPins[0])))
        if index % 5 == 4 { wires.append(Wire(start: pin(led, ledPins[1]), end: pin(supply, "neg"))) }
        previous = led
    }
    return CircuitDocument(components: components, wires: wires)
}

@Suite("Schematic sheet")
struct SchematicSheetTests {
    @Test(arguments: TemplateLibrary.all.map(\.id))
    func templatesKeepEveryConnectionWithoutOverlap(id: String) {
        let document = template(id)
        let sheet = SchematicSheet(document)
        #expect(connections(sheet.document) == connections(document))
        #expect(sheet.document.breadboards.isEmpty)
        #expect(overlaps(sheet.document) == [])
    }

    @Test(arguments: TemplateLibrary.all.map(\.id))
    func theSameCircuitAlwaysLaysOutTheSame(id: String) {
        let document = template(id)
        #expect(SchematicSheet(document).document == SchematicSheet(document).document)
    }

    @Test(arguments: TemplateLibrary.all.map(\.id))
    func anUnchangedSheetChangesNoConnection(id: String) {
        let document = template(id)
        let sheet = SchematicSheet(document)
        let edit = sheet.merging(sheet.document)
        #expect(edit.message == nil)
        #expect(edit.document.wires == document.wires)
        #expect(edit.document.netLabels == document.netLabels)
        #expect(edit.document.breadboards == document.breadboards)
        #expect(edit.document.components.map(\.position) == document.components.map(\.position))
        #expect(drawing(SchematicSheet(edit.document).document) == drawing(sheet.document))
    }

    @Test func aMovedPartStaysPutAndTheBoardIsUntouched() {
        let document = template("breadboard_led")
        let sheet = SchematicSheet(document)
        var view = sheet.document
        let index = view.components.firstIndex { $0.label == "R1" }!
        view.components[index].position = view.components[index].position + GridPoint(x: 0, y: 12)
        let merged = sheet.merging(view).document

        #expect(merged.components[index].position == document.components[index].position)
        #expect(merged.components[index].schematicPosition == view.components[index].position)
        #expect(merged.wires == document.wires)
        let again = SchematicSheet(merged)
        for (a, b) in zip(again.document.components, view.components) { #expect(a.position == b.position, "\(a.label)") }
        #expect(connections(again.document) == connections(document))
    }

    @Test func aNewPartIsTheOnlyThingPlaced() {
        let document = template("ne555_blinker_pcb")
        let sheet = SchematicSheet(document)
        var changed = sheet.pinning(document)
        changed.components.append(ComponentInstance(typeID: "resistor", label: "R9", position: GridPoint(x: 90, y: 40)))
        let after = SchematicSheet(changed).document
        for part in sheet.document.components {
            #expect(after.component(id: part.id)?.position == part.position)
            #expect(after.component(id: part.id)?.rotation == part.rotation)
        }
        #expect(overlaps(after) == [])
    }

    @Test func arrangingForgetsMovedPositions() {
        let document = template("breadboard_led")
        var moved = SchematicSheet(document).pinning(document)
        moved.components[0].schematicPosition = GridPoint(x: 50, y: 50)
        #expect(SchematicSheet(SchematicSheet.arranged(moved)).document == SchematicSheet(SchematicSheet.arranged(document)).document)
    }

    @Test func deletingAWireDisconnectsOnTheBoardToo() {
        let document = template("free_form_led")
        let sheet = SchematicSheet(document)
        var view = sheet.document
        let removed = view.wires.removeLast()
        let merged = sheet.merging(view).document
        var builder = NetlistBuilder(document: view, catalog: .shared)
        _ = builder.build()
        #expect(connections(merged) == connections(view), "removed \(removed.id)")
    }

    @Test func drawingAWireJoinsOnTheBoardToo() throws {
        var document = template("breadboard_led")
        let spare = ComponentInstance(typeID: "resistor", label: "R9", position: GridPoint(x: 60, y: 60))
        document.components.append(spare)
        let sheet = SchematicSheet(document)
        var view = sheet.document
        let resistor = try #require(view.components.first { $0.label == "R1" })
        let pins = ComponentCatalog.shared.descriptor(for: "resistor")!.pins.map(\.id)
        let wire = Wire(
            start: .componentPin(componentID: spare.id, pinID: pins[0]),
            end: .componentPin(componentID: resistor.id, pinID: pins[0])
        )
        view.wires.append(wire)
        let edit = sheet.merging(view)
        #expect(edit.message == nil)
        #expect(connections(edit.document) == connections(view))
        #expect(edit.document.wires.contains { $0.id == wire.id })
    }

    @Test func deletingAPartKeepsTheOthersJoined() throws {
        let document = template("breadboard_led")
        let sheet = SchematicSheet(document)
        var view = sheet.document
        let meter = try #require(view.components.first { $0.label == "VM1" })
        view.components.removeAll { $0.id == meter.id }
        view.wires.removeAll { "\($0.start) \($0.end)".contains(meter.id.uuidString) }
        let merged = sheet.merging(view).document
        let expected = connections(document)
            .map { $0.filter { $0.componentID != meter.id } }
            .filter { $0.count > 1 }
        #expect(Set(connections(merged)) == Set(expected))
    }

    @Test func oldFilesKeepPositionsTheUserChose() throws {
        var document = template("free_form_led")
        document.components[1].schematicPosition = GridPoint(x: 40, y: 20)
        document.components[1].schematicRotation = .deg90
        let data = try document.encodeJSON()
        #expect(!String(decoding: data, as: UTF8.self).contains("schematicRoutes\":{\"") )
        let sheet = SchematicSheet(try CircuitDocument.decodeJSON(data))
        #expect(sheet.document.components[1].position == GridPoint(x: 40, y: 20))
        #expect(sheet.document.components[1].rotation == .deg90)
        #expect(connections(sheet.document) == connections(document))
    }

    @Test func aLargeCircuitLaysOutQuickly() {
        let document = large(75)
        let start = Date()
        let sheet = SchematicSheet(document)
        let seconds = Date().timeIntervalSince(start)
        print("Schematic of \(document.components.count) parts: \(Int(seconds * 1000)) ms")
        #expect(connections(sheet.document) == connections(document))
        #expect(overlaps(sheet.document) == [])
        #expect(seconds < 20)
    }
}
