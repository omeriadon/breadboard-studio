import Foundation
import Testing
@testable import CircuitCore

@Suite struct CircuitCoreTests {
    @Test func catalogHasRichBuiltInComponents() {
        let catalog = ComponentCatalog.shared
        #expect(catalog.allDescriptors.count >= 30)
        for typeID in ["raspberry_pi_4", "raspberry_pi_pico", "resistor", "led_red", "npn_bjt", "timer_555"] {
            #expect(catalog.descriptor(for: typeID) != nil)
        }
    }

    @Test func breadboardHoleConnectivity() {
        let bb = BreadboardInstance(kind: .half400, label: "BB1", position: GridPoint(x: 10, y: 10))
        let connectedA5 = bb.connectedHoles(forHoleID: "A5")
        #expect(connectedA5.count == 5)
        #expect(connectedA5.contains { $0.id == "E5" })
        #expect(!connectedA5.contains { $0.id == "F5" })
        #expect(bb.connectedHoles(forHoleID: "T+1").count == 30)
    }

    @Test func documentJSONRoundTrip() throws {
        let doc = TemplateLibrary.makeBreadboardLED()
        let decoded = try CircuitDocument.decodeJSON(try doc.encodeJSON())
        #expect(doc == decoded)
    }

    @Test func subcircuitDescriptorGeneration() {
        let r1 = ComponentInstance(typeID: "resistor", label: "R1", position: .zero)
        let sub = SubcircuitDefinition(
            name: "My Attenuator",
            components: [r1],
            wires: [],
            pinMappings: [
                SubcircuitPinMapping(externalPinID: "in", externalLabel: "IN", internalComponentID: r1.id, internalPinID: "a", side: .left),
                SubcircuitPinMapping(externalPinID: "out", externalLabel: "OUT", internalComponentID: r1.id, internalPinID: "b", side: .right)
            ]
        )
        let desc = sub.makeDescriptor()
        #expect(desc.category == .customICs)
        #expect(desc.pins.count == 2)
    }

    @Test func customBreadboardHoleCountsConnectivityAndJSONRoundTrip() throws {
        // Default .custom spec (20 columns, top/bottom rails, terminal strips)
        let defaultSpec = BreadboardKind.custom.spec
        #expect(defaultSpec.columns == 20)
        #expect(defaultSpec.holes.count == 20 * (2 + 10 + 2))
        #expect(BreadboardKind.custom.displayName == "Custom Breadboard")
        #expect(BreadboardKind.custom.shortName == "Custom")

        // Custom configuration without bottom rails
        let bb = BreadboardInstance(
            kind: .custom,
            label: "CB1",
            position: GridPoint(x: 4, y: 6),
            customColumns: 12,
            customHasTopPowerRails: true,
            customHasBottomPowerRails: false,
            customHasTerminalStrips: true
        )
        #expect(bb.spec.columns == 12)
        #expect(bb.spec.holes.count == 12 * (2 + 10))
        #expect(bb.connectedHoles(forHoleID: "A3").count == 5)
        #expect(bb.connectedHoles(forHoleID: "A3").contains { $0.id == "E3" })
        #expect(!bb.connectedHoles(forHoleID: "A3").contains { $0.id == "F3" })
        #expect(bb.connectedHoles(forHoleID: "T+1").count == 12)
        #expect(bb.connectedHoles(forHoleID: "B+1").isEmpty)

        // Clamping bounds (4...100)
        let tooSmall = BreadboardInstance(kind: .custom, label: "S", position: .zero, customColumns: 1)
        #expect(tooSmall.spec.columns == 4)
        let tooLarge = BreadboardInstance(kind: .custom, label: "L", position: .zero, customColumns: 250)
        #expect(tooLarge.spec.columns == 100)

        // JSON round-trip preserves custom properties
        let encoded = try JSONEncoder().encode(bb)
        let decoded = try JSONDecoder().decode(BreadboardInstance.self, from: encoded)
        #expect(decoded == bb)
        #expect(decoded.spec.holes.count == bb.spec.holes.count)

        // Backward compatibility: legacy JSON without custom* keys decodes cleanly
        let legacyJSON = """
        {
          "id": "00000000-0000-0000-0000-000000000001",
          "kind": "half_400",
          "label": "Legacy",
          "position": { "x": 5, "y": 5 },
          "colorTheme": "Classic Ivory"
        }
        """.data(using: .utf8)!
        let legacy = try JSONDecoder().decode(BreadboardInstance.self, from: legacyJSON)
        #expect(legacy.kind == .half400)
        #expect(legacy.customColumns == nil)
        #expect(legacy.customHasTopPowerRails == nil)
        #expect(legacy.customHasBottomPowerRails == nil)
        #expect(legacy.customHasTerminalStrips == nil)
        #expect(legacy.spec.columns == 30)
    }
}
