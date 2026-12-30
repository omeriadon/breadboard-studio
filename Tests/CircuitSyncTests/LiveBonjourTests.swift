import CircuitCore
import CircuitSync
import Foundation
import Testing

/// Uses the real network stack, so it only runs when asked: `CIRCUITSYNC_LIVE=1`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CIRCUITSYNC_LIVE"] != nil))
struct LiveBonjourTests {
    @Test func twoSessionsFindEachOtherAndSync() async throws {
        var document = Fixture.document()
        document.id = UUID()
        let sessions = (0..<2).map { _ in
            DocumentSyncSession(
                document: document, transport: BonjourSyncTransport(),
                identity: StaticAccountTokenProvider(token: accountToken))
        }
        sessions.forEach { $0.start() }
        defer { sessions.forEach { $0.stop() } }

        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
            #expect(condition())
        }
        try await wait { sessions.allSatisfy { $0.peers.count == 1 } }

        document.title = "Over the air"
        let start = ContinuousClock.now
        sessions[0].localDocumentDidChange(document)
        try await wait { sessions[1].document.title == "Over the air" }
        print("live propagation: \(ContinuousClock.now - start)")
    }
}
