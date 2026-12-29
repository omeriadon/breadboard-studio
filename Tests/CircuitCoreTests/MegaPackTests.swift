import Foundation
import Testing
@testable import CircuitCore

@Suite struct MegaPackTests {
    private let megaIDs = [
        "regulator_lm7805", "regulator_ams1117_33", "battery_lipo", "solar_cell", "barrel_jack",
        "potentiometer_slide", "rotary_encoder", "joystick_2axis", "sensor_pir", "sensor_hcsr04",
        "sensor_tmp36", "sensor_hall", "led_bar_graph", "neopixel_strip_8", "oled_128x64",
        "stepper_28byj48", "speaker_8ohm", "ic_l293d", "optocoupler_pc817", "level_shifter_4ch",
        "crystal_16mhz"
    ]

    @Test func catalogRegistersMegaPack() {
        let catalog = ComponentCatalog()
        for typeID in megaIDs {
            #expect(catalog.descriptor(for: typeID) != nil, "\(typeID)")
        }
        #expect(MegaComponentPack().descriptors.map(\.typeID) == megaIDs)
    }

    @Test func megaPinsAreUniqueAndInsideTheBody() {
        for descriptor in MegaComponentPack().descriptors {
            #expect(Set(descriptor.pins.map(\.id)).count == descriptor.pins.count, "\(descriptor.typeID)")
            #expect(Set(descriptor.pins.map(\.offset)).count == descriptor.pins.count, "\(descriptor.typeID)")
            for pin in descriptor.pins {
                #expect((0...descriptor.bodySize.width).contains(pin.offset.x), "\(descriptor.typeID) \(pin.id)")
                #expect((0...descriptor.bodySize.height).contains(pin.offset.y), "\(descriptor.typeID) \(pin.id)")
            }
        }
    }

    @Test func driverFollowsTheL293DPackageOrder() throws {
        let driver = try #require(ComponentCatalog().descriptor(for: "ic_l293d"))
        #expect(driver.pins.count == 16)
        #expect(driver.pins[0].offset == GridPoint(x: 0, y: 1))
        #expect(driver.pins[7].label == "VCC2")
        #expect(driver.pins[7].offset == GridPoint(x: 0, y: 8))
        #expect(driver.pins[15].label == "VCC1")
        #expect(driver.pins[15].offset == GridPoint(x: 4, y: 1))
    }

    @Test func megaFormulas() {
        #expect(abs(MegaPartMath.tmp36Voltage(celsius: 25) - 0.75) < 1e-9)
        #expect(abs(MegaPartMath.lipoVoltage(cells: "3S") - 11.1) < 1e-9)
        #expect(abs(MegaPartMath.solarVoltage(sunlight: 0.5) - 3) < 1e-9)
    }

    @Test func billOfMaterialsNamesMegaValues() {
        let document = CircuitDocument(components: [
            ComponentInstance(typeID: "crystal_16mhz", label: "Y1", position: GridPoint(x: 0, y: 0)),
            ComponentInstance(typeID: "battery_lipo", label: "BAT1", position: GridPoint(x: 10, y: 0))
        ])
        let csv = BOMExporter.exportCSV(document: document)
        #expect(csv.contains("16 MHz"))
        #expect(csv.contains("1S"))
    }
}
