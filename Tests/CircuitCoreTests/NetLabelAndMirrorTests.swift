import Foundation
import Testing
import CircuitCore

private func part(_ type: String, _ label: String, x: Int, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x, y: 0), properties: properties)
}

private func pinPosition(_ component: ComponentInstance, _ pinID: String) throws -> GridPoint {
    let descriptor = try #require(ComponentCatalog.shared.descriptor(for: component.typeID))
    let pin = try #require(descriptor.pins.first { $0.id == pinID })
    return component.worldPosition(for: pin)
}

@Suite struct NetLabelDocumentTests {
    @Test func labelsRoundTrip() throws {
        let label = NetLabel(name: "+3V3", position: GridPoint(x: 2, y: 3), isGlobalPower: true, style: .globalPower)
        let document = CircuitDocument(netLabels: [label])
        let decoded = try CircuitDocument.decodeJSON(document.encodeJSON())
        #expect(decoded.netLabels == [label])
    }

    @Test func olderFilesDecodeWithoutLabelsOrFlips() throws {
        let original = CircuitDocument(components: [part("diode", "D1", x: 0)])
        var object = try #require(try JSONSerialization.jsonObject(with: original.encodeJSON()) as? [String: Any])
        object["netLabels"] = nil
        var components = try #require(object["components"] as? [[String: Any]])
        components[0]["flippedHorizontal"] = nil
        components[0]["flippedVertical"] = nil
        object["components"] = components
        let decoded = try CircuitDocument.decodeJSON(JSONSerialization.data(withJSONObject: object))
        #expect(decoded.netLabels.isEmpty)
        #expect(decoded == original)
    }

    @Test func groundNamesShareOneNet() {
        #expect(NetLabel(name: "GND", position: .zero).netName == "GND")
        #expect(NetLabel(name: "0V", position: .zero, style: .ground).netName == "GND")
        #expect(NetLabel(name: "  SDA ", position: .zero).netName == "SDA")
        #expect(NetLabel(name: "   ", position: .zero).netName == nil)
    }

    @Test func spiceKeepsNamesThroughARoundTrip() throws {
        let first = part("resistor", "R1", x: 0)
        let second = part("resistor", "R2", x: 20)
        let labels = [
            NetLabel(name: "CLK", position: try pinPosition(first, "a")),
            NetLabel(name: "CLK", position: try pinPosition(second, "a")),
            NetLabel(name: "clk", position: try pinPosition(first, "b")),
            NetLabel(name: "GND", position: try pinPosition(second, "b"), style: .ground)
        ]
        let text = SPICEExporter.export(document: CircuitDocument(components: [first, second], netLabels: labels))
        #expect(text.contains("R1 CLK clk_2"))
        #expect(text.contains("R2 CLK 0"))

        let imported = SPICEImporter.importNetlist(text).document
        #expect(imported.netLabels.map(\.name).filter { $0 == "CLK" }.count == 2)
        #expect(SPICEExporter.export(document: imported).contains("R1 CLK clk_2"))
    }
}

@Suite struct MirrorTests {
    @Test(arguments: Rotation.allCases)
    func horizontalFlipSwapsDiodeEnds(rotation: Rotation) throws {
        var plain = part("diode", "D1", x: 10)
        plain.rotation = rotation
        var flipped = plain
        flipped.flippedHorizontal = true
        #expect(try pinPosition(flipped, "anode") == pinPosition(plain, "cathode"))
        #expect(try pinPosition(flipped, "cathode") == pinPosition(plain, "anode"))
    }

    @Test(arguments: Rotation.allCases)
    func verticalFlipSwapsTransistorEnds(rotation: Rotation) throws {
        var plain = part("npn_bjt", "Q1", x: 10)
        plain.rotation = rotation
        var flipped = plain
        flipped.flippedVertical = true
        // The pins cover y = 0...3, so the collector and emitter trade places.
        #expect(try pinPosition(flipped, "collector") == pinPosition(plain, "emitter"))
        #expect(try pinPosition(flipped, "emitter") == pinPosition(plain, "collector"))
        #expect(try pinPosition(flipped, "base") == plain.position + GridPoint(x: 0, y: 2).rotated(by: rotation))
    }

    @Test(arguments: Rotation.allCases, ["op_amp", "capacitor_electrolytic", "npn_bjt"])
    func flippedPinsKeepTheirFootprint(rotation: Rotation, typeID: String) throws {
        var plain = part(typeID, "X1", x: 4)
        plain.rotation = rotation
        let descriptor = try #require(ComponentCatalog.shared.descriptor(for: typeID))
        for (horizontal, vertical) in [(true, false), (false, true), (true, true)] {
            var flipped = plain
            flipped.flippedHorizontal = horizontal
            flipped.flippedVertical = vertical
            let before = descriptor.pins.map { plain.worldPosition(for: $0) }
            let after = descriptor.pins.map { flipped.worldPosition(for: $0) }
            #expect(before.map(\.x).min() == after.map(\.x).min())
            #expect(before.map(\.x).max() == after.map(\.x).max())
            #expect(before.map(\.y).min() == after.map(\.y).min())
            #expect(before.map(\.y).max() == after.map(\.y).max())
            #expect(Set(after).count == descriptor.pins.count)
        }
    }
}
