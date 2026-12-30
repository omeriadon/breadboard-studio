import Foundation
import Testing
@testable import CircuitCore

@Suite struct DigitalLogicPackTests {
    private let ids = [
        "ic_74hc08", "ic_74hc32", "ic_74hc86", "ic_74hc02", "ic_74hc74", "ic_74hc595",
        "ic_74hc161", "ic_74hc138", "ic_cd4511", "lcd_1602", "logic_probe", "clock_generator"
    ]

    @Test func catalogRegistersThePack() {
        let catalog = ComponentCatalog()
        #expect(DigitalLogicPack().descriptors.map(\.typeID) == ids)
        for typeID in ids {
            #expect(catalog.descriptor(for: typeID) != nil, "\(typeID)")
        }
    }

    @Test func pinsAreUniqueAndInsideTheBody() {
        for descriptor in DigitalLogicPack().descriptors {
            #expect(Set(descriptor.pins.map(\.id)).count == descriptor.pins.count, "\(descriptor.typeID)")
            #expect(Set(descriptor.pins.map(\.offset)).count == descriptor.pins.count, "\(descriptor.typeID)")
            for pin in descriptor.pins {
                #expect((0...descriptor.bodySize.width).contains(pin.offset.x), "\(descriptor.typeID) \(pin.id)")
                #expect((0...descriptor.bodySize.height).contains(pin.offset.y), "\(descriptor.typeID) \(pin.id)")
            }
        }
    }

    @Test(arguments: [
        ("ic_74hc08", 14, "7", "14"),
        ("ic_74hc595", 16, "8", "16"),
        ("ic_cd4511", 16, "8", "16")
    ])
    func chipsPutPowerOnTheUsualPins(typeID: String, count: Int, ground: String, supply: String) throws {
        let descriptor = try #require(ComponentCatalog().descriptor(for: typeID))
        #expect(descriptor.pins.count == count)
        #expect(descriptor.pins[Int(ground)! - 1].label == "GND")
        #expect(descriptor.pins[Int(supply)! - 1].label == "VCC")
    }

    @Test func programmableBoardsOfferScripts() throws {
        let catalog = ComponentCatalog()
        for typeID in ["raspberry_pi_4", "raspberry_pi_pico", "arduino_uno_r3", "esp32_devkit"] {
            let descriptor = try #require(catalog.descriptor(for: typeID))
            let preset = try #require(descriptor.properties.first { $0.key == BoardScript.presetKey })
            #expect(preset.control == .picker(options: ["None", "Blink", "Knight Rider Chase", "Traffic Light", "Binary Counter", "Button Controlled LED"]))
            #expect(descriptor.properties.contains { $0.key == BoardScript.sourceKey })
        }
    }

    @Test func parserReadsEveryCommand() {
        let program = BoardScriptProgram(source: """
        # comment
        high 1; LOW 2
        TOGGLE 3 // trailing
        PWM 4 50
        WAIT 250
        IF 5 == HIGH THEN IF 6 == LOW THEN HIGH 7
        LOOP
        """)
        #expect(program.errors.isEmpty)
        #expect(program.commands == [
            .high("1"), .low("2"), .toggle("3"), .pwm("4", 50), .wait(250),
            .condition(pin: "5", isHigh: true, then: .condition(pin: "6", isHigh: false, then: .high("7"))),
            .loop
        ])
    }

    @Test func parserReportsTheLineOfAMistake() {
        let program = BoardScriptProgram(source: "HIGH 1\nPWM 2 400\nBLINK 3")
        #expect(program.commands == [.high("1")])
        #expect(program.errors.map(\.line) == [2, 3])
    }

    @Test func templatesKeepTheirPartsApart() {
        let catalog = ComponentCatalog()
        for template in ExpansionTemplates.all {
            let document = template.build()
            var owners: [GridPoint: String] = [:]
            for component in document.components {
                guard let descriptor = catalog.descriptor(for: component.typeID) else {
                    Issue.record("\(template.id): unknown part \(component.typeID)")
                    continue
                }
                for pin in descriptor.pins {
                    let point = component.worldPosition(for: pin)
                    #expect(owners[point] == nil, "\(template.id): \(component.label) touches \(owners[point] ?? "")")
                    owners[point] = component.label
                }
            }
            for wire in document.wires {
                #expect(document.worldPosition(for: wire.start, catalog: catalog) != nil, "\(template.id)")
                #expect(document.worldPosition(for: wire.end, catalog: catalog) != nil, "\(template.id)")
            }
        }
        #expect(TemplateLibrary.all.suffix(5).map(\.id) == ExpansionTemplates.all.map(\.id))
    }
}
