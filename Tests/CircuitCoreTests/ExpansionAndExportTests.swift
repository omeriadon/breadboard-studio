import Foundation
import Testing
@testable import CircuitCore

@Suite struct ExpansionAndExportTests {
    private let expansionIDs = [
        "arduino_uno_r3", "esp32_devkit", "photoresistor", "thermistor_ntc",
        "relay_spdt", "servo_motor", "ic_74hc00", "ic_74hc04"
    ]

    @Test func catalogRegistersExpansionPack() {
        let catalog = ComponentCatalog()
        for typeID in expansionIDs {
            #expect(catalog.descriptor(for: typeID) != nil)
        }
    }

    @Test func expansionPinsAreUniqueAndInsideTheBody() {
        for descriptor in ExpansionBoardsSensorsPack().descriptors {
            #expect(Set(descriptor.pins.map(\.id)).count == descriptor.pins.count, "\(descriptor.typeID)")
            #expect(Set(descriptor.pins.map(\.offset)).count == descriptor.pins.count, "\(descriptor.typeID)")
            for pin in descriptor.pins {
                #expect((0...descriptor.bodySize.width).contains(pin.offset.x), "\(descriptor.typeID) \(pin.id)")
                #expect((0...descriptor.bodySize.height).contains(pin.offset.y), "\(descriptor.typeID) \(pin.id)")
            }
        }
    }

    @Test func boardsExposeTheRequestedPins() throws {
        let catalog = ComponentCatalog()
        let arduino = try #require(catalog.descriptor(for: "arduino_uno_r3"))
        let arduinoPins = Set(arduino.pins.map(\.id))
        for id in (0...13).map({ "d\($0)" }) + (0...5).map({ "a\($0)" }) {
            #expect(arduinoPins.contains(id))
            #expect(arduino.defaultPropertyMap["mode_\(id)"] != nil)
        }
        let esp = try #require(catalog.descriptor(for: "esp32_devkit"))
        #expect(esp.pins.contains { $0.label == "3V3" })
        #expect(esp.pins.contains { $0.label == "5V" })
        #expect(esp.defaultPropertyMap["mode_gpio34"] == nil)
    }

    @Test func dipPinsRunDownTheLeftAndUpTheRight() throws {
        let nand = try #require(ComponentCatalog().descriptor(for: "ic_74hc00"))
        #expect(nand.pins.count == 14)
        #expect(nand.pins[6].label == "GND")
        #expect(nand.pins[6].offset == GridPoint(x: 0, y: 7))
        #expect(nand.pins[13].label == "VCC")
        #expect(nand.pins[13].offset == GridPoint(x: 4, y: 1))
    }

    @Test func sensorCurves() {
        #expect(abs(SensorMath.photoresistance(lightLevel: 0) - 100_000) < 0.01)
        #expect(abs(SensorMath.photoresistance(lightLevel: 100) - 500) < 0.01)
        #expect(abs(SensorMath.thermistorResistance(celsius: 25) - 10_000) < 0.01)
        #expect(SensorMath.thermistorResistance(celsius: 60) < SensorMath.thermistorResistance(celsius: 0))
    }

    @Test func spiceExportConnectsBreadboardStrips() {
        let netlist = SPICEExporter.export(document: TemplateLibrary.makeBreadboardLED())
        let lines = netlist.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        func nodes(_ name: String) -> [String] {
            guard let line = lines.first(where: { $0.first == name }) else {
                return []
            }
            return [line[1], line[2]]
        }

        // SW1, R1 and LED1 share nets only through breadboard columns.
        #expect(!nodes("RSW1").isEmpty)
        #expect(nodes("RSW1").last == nodes("R1").first)
        #expect(nodes("R1").last == nodes("DLED1").first)
        #expect(nodes("DLED1").last == "0")
        #expect(netlist.hasSuffix(".end\n"))
    }

    @Test func spiceExportWritesEveryElementFamily() {
        let parts = [
            "resistor", "capacitor_ceramic", "inductor", "dc_voltage_source",
            "diode", "npn_bjt", "n_mosfet", "relay_spdt", "ic_74hc00"
        ]
        let components = parts.enumerated().map { index, typeID in
            ComponentInstance(typeID: typeID, label: "X\(index)", position: GridPoint(x: index * 20, y: 0))
        }
        let netlist = SPICEExporter.export(document: CircuitDocument(components: components))
        for prefix in ["RX0 ", "CX1 ", "LX2 ", "VX3 ", "DX4 ", "QX5 ", "MX6 ", "SX7_no ", ".model "] {
            #expect(netlist.contains("\n\(prefix)"), "\(prefix)")
        }
        #expect(netlist.contains("* Not exported: X8"))
        #expect(netlist.contains("\n.options rshunt=1e12\n"))
    }

    @Test func spiceElementNamesStayUniqueIgnoringCase() {
        let components = ["r1", "R1"].enumerated().map { index, label in
            ComponentInstance(typeID: "resistor", label: label, position: GridPoint(x: index * 10, y: 0))
        }
        let netlist = SPICEExporter.export(document: CircuitDocument(components: components))
        #expect(netlist.contains("\nr1 "))
        #expect(netlist.contains("\nR1_2 "))
    }

    @Test func spiceExportDrivesOnlyWiredBoardPins() {
        let netlist = SPICEExporter.export(document: TemplateLibrary.makeRaspberryPiBreadboard())
        #expect(netlist.contains("VRPI1_gpio17 "))
        #expect(netlist.contains("VRPI1_gpio18 "))
        #expect(!netlist.contains("VRPI1_gpio27 "))
    }

    private var bomDocument: CircuitDocument {
        let resistors = ["R10", "R2", "R1"].map {
            ComponentInstance(typeID: "resistor", label: $0, position: .zero)
        }
        let odd = ComponentInstance(typeID: "resistor", label: "R3", position: .zero, properties: ["resistance": .double(4_700)])
        let ground = ComponentInstance(typeID: "ground", label: "GND1", position: .zero)
        let board = BreadboardInstance(kind: .half400, label: "BB1", position: .zero)
        return CircuitDocument(title: "BOM", breadboards: [board], components: resistors + [odd, ground])
    }

    @Test func bomMarkdownGroupsAndSortsDesignators() {
        let markdown = BOMExporter.exportMarkdown(document: bomDocument)
        #expect(markdown.contains("| 3 | R1, R2, R10 | Resistor | 330 Ω |"))
        #expect(markdown.contains("| 1 | R3 | Resistor | 4.7 kΩ |"))
        #expect(markdown.contains("| 1 | BB1 | Breadboard | Half-Size Breadboard (400) |"))
        #expect(!markdown.contains("GND1"))
    }

    @Test func bomCSVQuotesDesignatorLists() {
        let csv = BOMExporter.exportCSV(document: bomDocument)
        #expect(csv.hasPrefix("Quantity,Designators,Part,Value\r\n"))
        #expect(csv.contains("3,\"R1, R2, R10\",Resistor,330 Ω\r\n"))
    }
}
