import Foundation
import Testing
@testable import CircuitCore
@testable import CircuitEngine

/// The fixtures are boards written by the layout code of the version before this one.
struct PCBLegacyLayoutTests {
    private func fixture(_ name: String) throws -> CircuitDocument {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).json")
        return try CircuitDocument.decodeJSON(Data(contentsOf: url))
    }

    @Test(arguments: ["legacy-board-new", "legacy-board-prepared"])
    func untouchedOldBoardIsLaidOutAgain(name: String) throws {
        let original = try fixture(name)
        var document = original
        #expect(PCBSyncEngine.isUntouchedLegacyBoard(document))
        #expect(PCBSyncEngine.rearrangeUntouchedLegacyBoard(document: &document))
        #expect(document.pcbFootprints.map(\.componentID) == original.pcbFootprints.map(\.componentID))
        #expect(document.pcbFootprints.map(\.positionMM) != original.pcbFootprints.map(\.positionMM))
        #expect(document.pcbBoards.map(\.id) == original.pcbBoards.map(\.id))
        #expect(document.components == original.components)
        #expect(document.wires == original.wires)
        // Once laid out it is no longer the old layout, so it is left alone.
        #expect(!PCBSyncEngine.rearrangeUntouchedLegacyBoard(document: &document))
    }

    @Test(arguments: ["legacy-board-new", "legacy-board-prepared"])
    func aHandEditedBoardIsLeftAlone(name: String) throws {
        let original = try fixture(name)

        var moved = original
        moved.pcbFootprints[0].positionMM.x += PCBGeometry.millimetresPerGridUnit
        var turned = original
        turned.pcbFootprints[0].rotationDegrees = 90
        var routed = original
        routed.pcbVias = [PCBVia(position: .zero)]

        for var document in [moved, turned, routed] {
            let before = document
            #expect(!PCBSyncEngine.rearrangeUntouchedLegacyBoard(document: &document))
            #expect(document == before)
        }
    }

    @Test(arguments: ["legacy-board-new", "legacy-board-prepared"])
    func legacyBoardIsOnlyRearrangedOncePerBoard(name: String) throws {
        let suiteName = "PCBLegacyLayoutTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let original = try fixture(name)
        var first = original
        #expect(PCBSyncEngine.rearrangeLegacyBoardOnce(document: &first, defaults: defaults))
        #expect(first.pcbFootprints.map(\.positionMM) != original.pcbFootprints.map(\.positionMM))

        // Simulating undo back to the untouched legacy layout: the same board must not be laid out again.
        var undone = original
        #expect(!PCBSyncEngine.rearrangeLegacyBoardOnce(document: &undone, defaults: defaults))
        #expect(undone == original)
    }
}
