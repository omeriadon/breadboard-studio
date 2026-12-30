import Foundation
import Testing
import CircuitCore

@Suite struct CanvasLabelTests {
    @Test func labelsAndLabelOffsetsRoundTrip() throws {
        let document = CircuitDocument(
            components: [
                ComponentInstance(typeID: "resistor", label: "R1", position: .zero, labelOffset: GridPoint(x: 3, y: -2))
            ],
            labels: [
                CanvasLabel(text: "Input stage\nfilter", position: GridPoint(x: -4, y: 7), fontSize: 18, colorHex: "FF8800"),
                CanvasLabel(text: "Plain", position: .zero)
            ]
        )
        let decoded = try CircuitDocument.decodeJSON(document.encodeJSON())
        #expect(decoded == document)
    }

    @Test func olderDocumentsDecodeWithoutLabels() throws {
        let current = CircuitDocument(components: [ComponentInstance(typeID: "resistor", label: "R1", position: .zero)])
        var object = try #require(JSONSerialization.jsonObject(with: current.encodeJSON()) as? [String: Any])
        object.removeValue(forKey: "labels")
        let decoded = try CircuitDocument.decodeJSON(JSONSerialization.data(withJSONObject: object))
        #expect(decoded.labels.isEmpty)
        #expect(decoded.components.first?.labelOffset == nil)
        #expect(decoded == current)
    }

    @Test func optionalLabelFieldsTakeDefaults() throws {
        let json = #"{"id":"6F1A2B3C-0000-4000-8000-000000000001","text":"Hi","position":{"x":1,"y":2}}"#
        let label = try JSONDecoder().decode(CanvasLabel.self, from: Data(json.utf8))
        #expect(label.fontSize == 13)
        #expect(label.colorHex == nil)
    }
}
