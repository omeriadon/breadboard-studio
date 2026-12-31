import CircuitCore
import CircuitEngine
import Foundation
import Testing

@Suite("Coverage: assistant circuit edits")
struct AssistantEditCoverageTests {
    private let executor = AICircuitActionExecutor()

    private func reply(_ json: String) -> String {
        "Done.\n```breadboard-actions\n\(json)\n```"
    }

    private func run(
        _ json: String,
        on document: CircuitDocument = CircuitDocument()
    ) throws -> (document: CircuitDocument, report: AICircuitActionReport) {
        try #require(executor.apply(reply: reply(json), to: document))
    }

    private let pair = CircuitDocument(components: [
        ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 0, y: 0)),
        ComponentInstance(typeID: "resistor", label: "R2", position: GridPoint(x: 10, y: 0))
    ])

    @Test("A reply with no action block changes nothing")
    func plainReply() {
        #expect(executor.apply(reply: "Just an answer.\n```swift\nlet a = 1\n```", to: pair) == nil)
    }

    @Test("A reply that was cut off is reported and leaves the circuit alone")
    func truncatedReply() throws {
        let cut = "Sure\n```breadboard-actions\n[{\"op\":\"delete_component\",\"ref\":\"R1\"}"
        #expect(AICircuitActionExecutor.split(cut).isTruncated)
        let result = try #require(executor.apply(reply: cut, to: pair))
        #expect(result.report.errors.count == 1)
        #expect(result.document.components.count == 2)
    }

    @Test("The action block is removed from the text shown")
    func splitText() {
        let parsed = AICircuitActionExecutor.split("Before\n```breadboard-actions\n[]\n```\nAfter")
        #expect(parsed.text == "Before\nAfter")
        #expect(parsed.blocks == ["[]"])
        #expect(!parsed.isTruncated)
    }

    @Test(
        "A block that is not a list of actions is reported",
        arguments: ["nonsense", "{\"op\":\"add_component\"}", "42"]
    )
    func invalidBlock(json: String) throws {
        let result = try run(json, on: pair)
        #expect(result.report.errors.count == 1)
        #expect(result.document == pair)
    }

    @Test("A wrapped, loosely written list is accepted")
    func wrappedList() throws {
        let result = try run("{actions:[{op:'delete_component',ref:'R1',},],}", on: pair)
        #expect(result.report.errors.isEmpty)
        #expect(result.document.components.map(\.label) == ["R2"])
    }

    @Test("Only the first five hundred actions run")
    func actionLimit() throws {
        let actions = Array(repeating: "{\"op\":\"add_component\",\"typeID\":\"resistor\"}", count: 501)
        let result = try run("[\(actions.joined(separator: ","))]")
        #expect(result.report.componentsAdded == 500)
        #expect(result.report.errors.count == 1)
    }

    @Test(
        "A bad action is reported and the ones around it still apply",
        arguments: [
            "{\"op\":\"explode\"}",
            "{\"op\":\"add_component\",\"typeID\":\"flux_capacitor\"}",
            "{\"op\":\"add_component\",\"typeID\":\"resistor\",\"x\":1}",
            "{\"op\":\"add_component\",\"typeID\":\"resistor\",\"x\":1e12,\"y\":0}",
            "{\"op\":\"add_component\",\"typeID\":\"resistor\",\"rotation\":45}",
            "{\"op\":\"add_wire\",\"fromRef\":\"R1\",\"fromPin\":\"1\",\"toRef\":\"R1\",\"toPin\":\"1\"}",
            "{\"op\":\"add_wire\",\"fromRef\":\"R1\",\"fromPin\":\"99\",\"toRef\":\"R2\",\"toPin\":\"1\"}",
            "{\"op\":\"delete_component\",\"ref\":\"R9\"}",
            "{\"op\":\"delete_wire\",\"fromRef\":\"R1\",\"fromPin\":\"1\",\"toRef\":\"R2\",\"toPin\":\"1\"}",
            "{\"op\":\"add_net_label\",\"name\":\"A\"}",
            "{\"op\":\"add_breadboard\",\"kind\":\"huge\"}"
        ]
    )
    func badActionIsIsolated(action: String) throws {
        let good = "{\"op\":\"add_component\",\"typeID\":\"resistor\"}"
        let result = try run("[\(good),\(action),\(good)]", on: pair)
        #expect(result.report.errors.count == 1)
        #expect(result.report.errors.first?.hasPrefix("#2 ") == true)
        #expect(result.report.componentsAdded == 2)
        #expect(result.document.components.count == 4)
    }

    @Test("A taken label is replaced with the next free one")
    func takenLabel() throws {
        let result = try run("[{\"op\":\"add_component\",\"typeID\":\"resistor\",\"label\":\"R1\"}]", on: pair)
        #expect(result.document.components.map(\.label) == ["R1", "R2", "R3"])
    }

    @Test("Rotation wraps round")
    func negativeRotation() throws {
        let result = try run("[{\"op\":\"add_component\",\"typeID\":\"resistor\",\"rotation\":-90}]")
        #expect(result.document.components.first?.rotation == .deg270)
    }

    @Test("Values with SI prefixes are read, and a bad value keeps the default")
    func propertyValues() throws {
        let result = try run("""
        [
          {"op":"add_component","ref":"A","typeID":"resistor","properties":{"value":"4.7k"}},
          {"op":"add_component","ref":"B","typeID":"resistor","properties":{"resistance":"lots","colour":1}}
        ]
        """)
        let fallback = ComponentCatalog.shared.descriptor(for: "resistor")?.defaultPropertyMap["resistance"]
        #expect(result.document.components[0].properties["resistance"] == .double(4700))
        #expect(result.document.components[1].properties["resistance"] == fallback)
        #expect(result.report.errors.count == 2)
    }

    @Test("Wiring the same pins twice, in either order, makes one wire")
    func duplicateWire() throws {
        let result = try run("""
        [
          {"op":"add_wire","fromRef":"R1","fromPin":"1","toRef":"R2","toPin":"1","color":"red"},
          {"op":"add_wire","fromRef":"R2","fromPin":"1","toRef":"R1","toPin":"1"}
        ]
        """, on: pair)
        #expect(result.document.wires.count == 1)
        #expect(result.document.wires.first?.color == .red)
        #expect(result.report.errors.isEmpty)
    }

    @Test("Deleting a part also counts the wires that went with it")
    func deleteCountsWires() throws {
        let result = try run("""
        [
          {"op":"add_wire","fromRef":"R1","fromPin":"1","toRef":"R2","toPin":"1"},
          {"op":"delete_component","ref":"r1"}
        ]
        """, on: pair)
        #expect(result.report.componentsRemoved == 1)
        #expect(result.report.wiresRemoved == 1)
        #expect(result.document.wires.isEmpty)
    }

    @Test("An update that changes nothing is not counted")
    func noOpUpdate() throws {
        let result = try run("[{\"op\":\"update_component\",\"ref\":\"R1\",\"x\":0}]", on: pair)
        #expect(result.report.componentsUpdated == 0)
        #expect(result.report.summary.isEmpty)
    }

    @Test("Ground by any spelling is one ground label, added once")
    func groundLabel() throws {
        let result = try run("""
        [
          {"op":"add_net_label","name":"gnd","x":1,"y":1},
          {"op":"add_net_label","name":"0","style":"ground","x":1,"y":1},
          {"op":"add_net_label","name":"5V","style":"power","x":2,"y":2}
        ]
        """)
        #expect(result.report.netLabelsAdded == 2)
        #expect(result.document.netLabels.map(\.style) == [.ground, .globalPower])
    }

    @Test("A new breadboard takes the chosen finish")
    func breadboardFinish() throws {
        let executor = AICircuitActionExecutor(breadboardFinish: "dark")
        let result = try #require(executor.apply(
            reply: reply("[{\"op\":\"add_breadboard\"}]"),
            to: CircuitDocument()
        ))
        #expect(result.document.breadboards.first?.colorTheme == "dark")
        #expect(result.document.breadboards.first?.kind == .half400)
        #expect(result.report.summary == "+1 breadboard")
    }

    @Test("Pins are found by ID, number and sign")
    func pinNames() throws {
        let led = try #require(ComponentCatalog.shared.descriptor(for: "led_red"))
        let anode = try #require(led.pins.first { $0.role == .anode })
        let cathode = try #require(led.pins.first { $0.role == .cathode })
        for name in [anode.id, "anode", "+", "positive"] {
            #expect(AICircuitActionExecutor.resolvePin(name, of: led) == anode, "\(name)")
        }
        for name in [cathode.id, "cathode", "k", "-", "−"] {
            #expect(AICircuitActionExecutor.resolvePin(name, of: led) == cathode, "\(name)")
        }
        #expect(AICircuitActionExecutor.resolvePin("1", of: led) != nil)
        #expect(AICircuitActionExecutor.resolvePin("0", of: led) == nil)
        #expect(AICircuitActionExecutor.resolvePin("banana", of: led) == nil)
    }

    @Test(
        "Common names resolve to catalog parts",
        arguments: ["1N4148", "LED", "NE555", "op-amp", "2N2222", "GND", "7805", "pot"]
    )
    func aliases(name: String) {
        #expect(AICircuitActionExecutor.resolveType(name, in: CircuitDocument()) != nil)
    }

    @Test("Tool edits are counted from the two documents, with plurals")
    func toolEditSummary() {
        var after = pair
        after.components.append(ComponentInstance(typeID: "resistor", label: "R3", position: .zero))
        after.components.append(ComponentInstance(typeID: "resistor", label: "R4", position: .zero))
        var report = AICircuitActionReport()
        report.countToolEdits(from: pair, to: after)
        #expect(report.summary == "+2 parts")
        report.countToolEdits(from: after, to: pair)
        #expect(report.componentsRemoved == 2)
        #expect(report.summary == "+2 parts, −2 parts")
    }

    @Test("The instructions list parts defined inside the document")
    func instructionsListLocalParts() {
        let chip = SubcircuitDefinition(
            typeID: "my_chip",
            name: "Mine",
            components: [],
            wires: [],
            pinMappings: []
        )
        let text = AICircuitActionExecutor.instructions(for: CircuitDocument(subcircuits: [chip]))
        #expect(text.contains("my_chip()"))
        #expect(text.contains(AICircuitActionExecutor.blockLanguage))
    }
}
