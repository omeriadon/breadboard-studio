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

    @Test func aGuestFindsJoinsAndRedialsTheHost() async throws {
        var shared = Fixture.document()
        shared.id = UUID()
        let host = DocumentSyncSession(
            document: shared, transport: BonjourSyncTransport(),
            identity: StaticAccountTokenProvider(token: accountToken), deviceName: "Live host")
        let guest = DocumentSyncSession(
            document: CircuitDocument(id: UUID()), transport: BonjourSyncTransport(),
            identity: StaticAccountTokenProvider(token: otherAccountToken), deviceName: "Live guest")
        host.onIncomingJoinRequest = { _, respond in respond(true) }
        host.start()
        guest.discoverNearbyPeers()
        defer { [host, guest].forEach { $0.stop() } }

        func wait(_ what: String, _ condition: () -> Bool) async throws {
            for _ in 0..<2000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(condition(), "\(what)")
        }
        try await wait("discovery") { guest.nearbyPeers.contains { $0.peerID == host.peerID && $0.acceptsRequests } }
        let seen = try #require(guest.nearbyPeers.first { $0.peerID == host.peerID })
        #expect(seen.deviceName == "Live host" && seen.documentTitle == "Secret Blinker")

        guest.requestToJoin(peer: seen)
        try await wait("join") { guest.joinStatus == .joined(host.peerID) }
        #expect(guest.document.title == "Secret Blinker")

        var edited = guest.document
        edited.title = "From the guest"
        guest.localDocumentDidChange(edited)
        try await wait("guest edit") { host.document.title == "From the guest" }

        // The guest dials the host again, whichever identifier is smaller.
        host.stop()
        try await wait("disconnect") { guest.peers.isEmpty }
        host.start()
        try await wait("redial") { guest.peers.count == 1 && host.peers.count == 1 }
    }
}
