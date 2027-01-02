import CircuitCore
@testable import CircuitEngine
import Foundation
import Testing

@Suite("Breadboard auto layout")
struct BreadboardAutoLayoutTests {
    @Test(arguments: TemplateLibrary.all.map(\.id))
    func templatesKeepTheirConnections(id: String) throws {
        let template = try #require(TemplateLibrary.all.first { $0.id == id })
        let original = template.build()
        guard !original.components.isEmpty else { return }
        let result = try BreadboardAutoLayout.layOut(original)
        #expect(result.document.breadboards.count == 1)
        #expect(result.document.components.map(\.id) == original.components.map(\.id))
        #expect(
            BreadboardAutoLayout.connections(of: result.document)
                == BreadboardAutoLayout.connections(of: original)
        )
        print(id, "beside board:", result.partsBesideBoard, "board:", result.document.breadboards[0].kind, "wires:", result.document.wires.count)
    }

    @Test
    func freeFormLEDGoesIntoTheHoles() throws {
        let result = try BreadboardAutoLayout.layOut(TemplateLibrary.makeFreeFormLED())
        let document = result.document
        let board = try #require(document.breadboards.first)
        #expect(result.partsBesideBoard.isEmpty)
        for component in document.components {
            let descriptor = try #require(document.descriptor(for: component.typeID))
            guard descriptor.category != .power else { continue }
            for pin in descriptor.pins {
                #expect(board.hole(atWorldPoint: component.worldPosition(for: pin)) != nil, "\(component.label).\(pin.id)")
            }
        }
    }

    @Test
    func everyCatalogPartCanBeLaidOut() throws {
        var beside: [String] = []
        for descriptor in ComponentCatalog.shared.allDescriptors {
            var document = CircuitDocument()
            document.components = [
                ComponentInstance(typeID: descriptor.typeID, label: "X1", position: .zero)
            ]
            let result = try BreadboardAutoLayout.layOut(document)
            if !result.partsBesideBoard.isEmpty { beside.append(descriptor.typeID) }
        }
        print("do not fit:", beside)
    }

    @Test
    func emptyCircuitIsRefused() {
        #expect(throws: BreadboardAutoLayout.Failure.noParts) {
            try BreadboardAutoLayout.layOut(CircuitDocument())
        }
    }

    @Test
    func preservesExistingBreadboardID() throws {
        let original = TemplateLibrary.makeBreadboardLED()
        let originalBoardID = try #require(original.breadboards.first?.id)
        let result = try BreadboardAutoLayout.layOut(original)
        #expect(result.document.breadboards.count == 1)
        #expect(result.document.breadboards[0].id == originalBoardID)
        for wire in result.document.wires {
            if case .breadboardHole(let boardID, _) = wire.start {
                #expect(boardID == originalBoardID)
            }
            if case .breadboardHole(let boardID, _) = wire.end {
                #expect(boardID == originalBoardID)
            }
        }
    }

    @Test
    func secondLayoutIsIdempotent() throws {
        let first = try BreadboardAutoLayout.layOut(TemplateLibrary.makeFreeFormLED()).document
        let second = try BreadboardAutoLayout.layOut(first).document
        #expect(second == first)

        let firstBB = try BreadboardAutoLayout.layOut(TemplateLibrary.makeBreadboardLED()).document
        let secondBB = try BreadboardAutoLayout.layOut(firstBB).document
        #expect(secondBB == firstBB)
    }

    @Test
    func fullStripFallsBackToComponentPin() throws {
        let resistor = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 4, y: 4))
        let meters = (0..<6).map { i in
            ComponentInstance(typeID: "voltmeter", label: "VM\(i + 1)", position: GridPoint(x: 20, y: i * 5))
        }
        var wires: [Wire] = []
        for meter in meters {
            wires.append(Wire(
                start: .componentPin(componentID: resistor.id, pinID: "a"),
                end: .componentPin(componentID: meter.id, pinID: "pos")
            ))
            wires.append(Wire(
                start: .componentPin(componentID: resistor.id, pinID: "b"),
                end: .componentPin(componentID: meter.id, pinID: "neg")
            ))
        }
        let original = CircuitDocument(components: [resistor] + meters, wires: wires)
        let result = try BreadboardAutoLayout.layOut(original)
        #expect(result.partsBesideBoard.isEmpty)
        #expect(BreadboardAutoLayout.connections(of: result.document) == BreadboardAutoLayout.connections(of: original))

        let touchesResistorPin = result.document.wires.contains { wire in
            let endpoints = [wire.start, wire.end]
            return endpoints.contains(.componentPin(componentID: resistor.id, pinID: "a"))
                || endpoints.contains(.componentPin(componentID: resistor.id, pinID: "b"))
        }
        #expect(touchesResistorPin)

        let again = try BreadboardAutoLayout.layOut(result.document).document
        #expect(again == result.document)
    }

    @Test
    func wideDIPFitsOnFull830Board() throws {
        var internalComponents: [ComponentInstance] = []
        var mappings: [SubcircuitPinMapping] = []
        for i in 0..<32 {
            let resistor = ComponentInstance(typeID: "resistor", label: "R\(i + 1)", position: GridPoint(x: i * 6, y: 0))
            internalComponents.append(resistor)
            mappings.append(SubcircuitPinMapping(
                externalPinID: "L\(i + 1)", externalLabel: "L\(i + 1)",
                internalComponentID: resistor.id, internalPinID: "a", side: .left
            ))
            mappings.append(SubcircuitPinMapping(
                externalPinID: "R\(i + 1)", externalLabel: "R\(i + 1)",
                internalComponentID: resistor.id, internalPinID: "b", side: .right
            ))
        }
        let wideDIP = SubcircuitDefinition(
            typeID: "wide_dip_64",
            name: "Wide 64-Pin DIP",
            components: internalComponents,
            wires: [],
            pinMappings: mappings
        )
        let chip = ComponentInstance(typeID: wideDIP.typeID, label: "U1", position: .zero)
        let original = CircuitDocument(components: [chip], subcircuits: [wideDIP])

        let result = try BreadboardAutoLayout.layOut(original)
        let board = try #require(result.document.breadboards.first)
        #expect(result.partsBesideBoard.isEmpty)
        #expect(board.kind == .full830)
        let placedChip = try #require(result.document.component(id: chip.id))
        let descriptor = try #require(result.document.descriptor(for: placedChip.typeID))
        for pin in descriptor.pins {
            #expect(board.hole(atWorldPoint: placedChip.worldPosition(for: pin)) != nil, Comment(rawValue: pin.id))
        }
        #expect(BreadboardAutoLayout.connections(of: result.document) == BreadboardAutoLayout.connections(of: original))

        let again = try BreadboardAutoLayout.layOut(result.document).document
        #expect(again == result.document)
    }

    @Test
    func extraWideDIPFitsOnCustomBoard() throws {
        var internalComponents: [ComponentInstance] = []
        var mappings: [SubcircuitPinMapping] = []
        for i in 0..<62 {
            let resistor = ComponentInstance(typeID: "resistor", label: "R\(i + 1)", position: GridPoint(x: i * 6, y: 0))
            internalComponents.append(resistor)
            mappings.append(SubcircuitPinMapping(
                externalPinID: "L\(i + 1)", externalLabel: "L\(i + 1)",
                internalComponentID: resistor.id, internalPinID: "a", side: .left
            ))
            mappings.append(SubcircuitPinMapping(
                externalPinID: "R\(i + 1)", externalLabel: "R\(i + 1)",
                internalComponentID: resistor.id, internalPinID: "b", side: .right
            ))
        }
        let extraWideDIP = SubcircuitDefinition(
            typeID: "wide_dip_124",
            name: "Wide 124-Pin DIP",
            components: internalComponents,
            wires: [],
            pinMappings: mappings
        )
        let chip = ComponentInstance(typeID: extraWideDIP.typeID, label: "U1", position: .zero)
        let original = CircuitDocument(components: [chip], subcircuits: [extraWideDIP])

        let result = try BreadboardAutoLayout.layOut(original)
        let board = try #require(result.document.breadboards.first)
        #expect(result.partsBesideBoard.isEmpty)
        #expect(board.kind == .custom)
        #expect(board.customColumns == 100)
        let placedChip = try #require(result.document.component(id: chip.id))
        let descriptor = try #require(result.document.descriptor(for: placedChip.typeID))
        let spec = board.spec
        for pin in descriptor.pins {
            let local = placedChip.worldPosition(for: pin) - board.position
            #expect(spec.holeByOffset[local] != nil, Comment(rawValue: pin.id))
        }
        #expect(BreadboardAutoLayout.connections(of: result.document) == BreadboardAutoLayout.connections(of: original))
    }

    @Test
    func floatingGroundNetLabelIsPreservedWithoutChangingConnections() throws {
        let resistor = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 4, y: 4))
        let floatingGround = NetLabel(name: "GND", position: GridPoint(x: 10, y: 10), style: .ground)
        let floatingSignal = NetLabel(name: "TP1", position: GridPoint(x: 14, y: 10), style: .local)
        let original = CircuitDocument(
            components: [resistor],
            netLabels: [floatingGround, floatingSignal]
        )

        let result = try BreadboardAutoLayout.layOut(original)
        let board = try #require(result.document.breadboards.first)
        #expect(BreadboardAutoLayout.connections(of: result.document) == BreadboardAutoLayout.connections(of: original))
        #expect(result.document.netLabels.count == 2)
        for label in result.document.netLabels {
            #expect(board.hole(atWorldPoint: label.position) == nil)
        }

        let again = try BreadboardAutoLayout.layOut(result.document).document
        #expect(again == result.document)
    }
}
