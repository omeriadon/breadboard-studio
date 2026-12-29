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
}
