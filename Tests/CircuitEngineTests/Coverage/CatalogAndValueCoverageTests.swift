import CircuitCore
import Foundation
import Testing

@Suite("Coverage: catalog listing, JSON values, part values and click toggles")
struct CatalogAndValueCoverageTests {
    private let catalog = ComponentCatalog.shared

    @Test("The full listing counts every part and names every category")
    func fullListing() {
        let listing = catalog.listing()
        let components = listing["components"]?.arrayValue ?? []
        #expect(components.count == catalog.search("").count)
        #expect(listing["count"]?.doubleValue == Double(components.count))
        #expect(listing["categories"]?.arrayValue?.count == ComponentCategory.allCases.count)
    }

    @Test("Every listed part carries its pins and each property's default and limits")
    func listingDescribesParts() throws {
        let components = try #require(catalog.listing()["components"]?.arrayValue)
        for entry in components {
            let typeID = try #require(entry["typeID"]?.stringValue)
            let descriptor = try #require(catalog.descriptor(for: typeID))
            #expect(entry["pins"]?.arrayValue?.count == descriptor.pins.count, "\(typeID)")
            let properties = try #require(entry["properties"]?.arrayValue)
            for (listed, spec) in zip(properties, descriptor.properties) {
                #expect(listed["key"]?.stringValue == spec.key, "\(typeID)")
                #expect(listed["default"] == spec.defaultValue.json, "\(typeID).\(spec.key)")
                switch spec.control {
                case .numeric(let min, let max, _, _), .slider(let min, let max, _):
                    #expect(listed["min"]?.doubleValue == min, "\(typeID).\(spec.key)")
                    #expect(listed["max"]?.doubleValue == max, "\(typeID).\(spec.key)")
                case .picker(let options):
                    #expect(listed["options"]?.arrayValue?.count == options.count, "\(typeID).\(spec.key)")
                case .toggle, .text, .code:
                    #expect(listed["min"] == nil, "\(typeID).\(spec.key)")
                }
            }
        }
    }

    @Test("Query and category narrow the listing, ignoring case")
    func listingFilters() throws {
        let passives = try #require(catalog.listing(category: "passive")["components"]?.arrayValue)
        #expect(!passives.isEmpty)
        #expect(passives.allSatisfy { $0["category"]?.stringValue == ComponentCategory.passives.rawValue })
        #expect(catalog.listing(query: "zzzz-no-such-part")["count"]?.doubleValue == 0)
        #expect(catalog.listing(category: "")["count"] == catalog.listing()["count"])
    }

    @Test("A JSON tree survives encoding and parsing")
    func jsonRoundTrip() throws {
        let value: JSONValue = [
            "null": .null,
            "yes": true,
            "whole": 3,
            "part": 2.5,
            "text": "a/b µ",
            "list": [1, "two", false],
            "nested": ["k": []]
        ]
        #expect(try JSONValue.parse(value.encoded()) == value)
        #expect(!value.text.contains("\n"))
        #expect(value.text.contains("\"whole\":3,"))
        #expect(value.text.contains("a/b"))
    }

    @Test("Numbers JSON cannot hold are written as words instead of failing")
    func jsonNonFiniteNumbers() {
        #expect(JSONValue.number(.infinity).text == "\"Infinity\"")
        #expect(JSONValue.number(-.infinity).text == "\"-Infinity\"")
        #expect(JSONValue.number(.nan).text == "\"NaN\"")
    }

    @Test("Each accessor answers only for its own kind")
    func jsonAccessors() {
        #expect(JSONValue.string("s").stringValue == "s")
        #expect(JSONValue.string("s").doubleValue == nil)
        #expect(JSONValue.number(1).boolValue == nil)
        #expect(JSONValue.bool(true).arrayValue == nil)
        #expect(JSONValue.array([]).objectValue == nil)
        #expect(JSONValue.null["key"] == nil)
        #expect(throws: (any Error).self) {
            try JSONValue.parse(Data("{".utf8))
        }
    }

    @Test(
        "Parts that have a headline setting show it",
        arguments: [
            "resistor", "potentiometer", "capacitor", "inductor", "voltage_source",
            "zener_diode", "fuse", "thermistor", "led"
        ]
    )
    func valueTextForModel(model: String) throws {
        let parts = catalog.allDescriptors.filter { $0.simulationModelID == model }
        for descriptor in parts {
            let component = ComponentInstance(typeID: descriptor.typeID, label: "X1", position: .zero)
            #expect(!descriptor.valueText(for: component).isEmpty, "\(descriptor.typeID)")
        }
    }

    @Test("A part's own setting wins over the default")
    func valueTextUsesTheInstance() throws {
        let descriptor = try #require(catalog.descriptor(for: "resistor"))
        let component = ComponentInstance(
            typeID: "resistor",
            label: "R1",
            position: .zero,
            properties: ["resistance": .double(4700)]
        )
        #expect(descriptor.valueText(for: component) == "4.7 kΩ")
    }

    private func toggled(
        _ typeID: String,
        pin: String? = nil,
        _ properties: [String: PropertyValue] = [:]
    ) -> (key: String, value: PropertyValue)? {
        ComponentInstance(typeID: typeID, label: "X1", position: .zero, properties: properties)
            .interactiveToggle(pinID: pin, descriptor: catalog.descriptor(for: typeID))
    }

    @Test(
        "A click flips a two-state part from its resting state",
        arguments: [
            ("switch_spst", "closed", false),
            ("pushbutton", "closed", true),
            ("sensor_pir", "motionDetected", true),
            ("sensor_hall", "magnetPresent", true),
            ("joystick_2axis", "pressed", true),
            ("fuse", "blown", false)
        ]
    )
    func twoStateToggles(typeID: String, key: String, expected: Bool) {
        let change = toggled(typeID)
        #expect(change?.key == key)
        #expect(change?.value == .bool(expected))
    }

    @Test("Selectors and counters move on")
    func selectors() {
        #expect(toggled("switch_spdt")?.value == .string("B"))
        #expect(toggled("switch_spdt", ["position": .string("B")])?.value == .string("A"))
        #expect(toggled("rotary_encoder", ["position": .int(4)])?.value == .int(5))
    }

    @Test("The clicked rocker of a DIP switch is the one that moves")
    func dipSwitch() {
        #expect(toggled("dip_switch_4", pin: "sw3")?.key == "sw3")
        #expect(toggled("dip_switch_4", pin: "sw3")?.value == .bool(true))
        #expect(toggled("dip_switch_4")?.key == "sw1")
        #expect(toggled("dip_switch_4", pin: "other")?.key == "sw1")
    }

    @Test("A board pin cycles through its four modes and back")
    func boardPinModes() {
        var mode = "LOW"
        var seen: [String] = []
        for _ in 0..<4 {
            mode = toggled("arduino_uno_r3", pin: "d2", ["mode_d2": .string(mode)])?.value.stringValue ?? ""
            seen.append(mode)
        }
        #expect(seen == ["HIGH", "BLINK", "INPUT", "LOW"])
        #expect(toggled("arduino_uno_r3", pin: "mode_d2")?.key == "mode_d2")
        #expect(toggled("arduino_uno_r3") == nil)
    }

    @Test("A part with nothing to toggle does nothing")
    func inertPart() {
        #expect(toggled("resistor") == nil)
    }
}
