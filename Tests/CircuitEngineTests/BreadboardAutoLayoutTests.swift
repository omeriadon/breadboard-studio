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
}
