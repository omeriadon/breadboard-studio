import AppKit
import CircuitCore
import Testing
@testable import BreadboardStudioApp

@MainActor
@Suite struct SchematicThumbnailTests {
    private func pixels(_ typeID: String, _ kind: SymbolKind) throws -> Data {
        let image = SchematicThumbnailRenderer.image(for: .component(typeID: typeID, kind: kind), isDark: false)
        return try #require(image.tiffRepresentation)
    }

    @Test func proMakerChipsEachHaveTheirOwnSymbol() throws {
        let chips = ProMakerComponentPack().descriptors.filter { $0.symbolKind == .customIC }
        #expect(chips.count == 21)
        let drawings = try chips.map { try pixels($0.typeID, $0.symbolKind) }
        #expect(Set(drawings).count == chips.count)
        #expect(!drawings.contains(try pixels("some_custom_ic", .customIC)))
    }
}
