import CircuitCore
import CircuitSync
import CryptoKit
import Foundation
import Testing

/// Collects what a host is asked, and answers when the test says so.
@MainActor
final class Doorbell {
    private(set) var requests: [JoinRequestInfo] = []
    private(set) var withdrawn: [JoinRequestInfo] = []
    private var answers: [@Sendable (Bool) -> Void] = []

    func install(on peer: Peer) {
        peer.session.onIncomingJoinRequest = { [unowned self] info, respond in
            requests.append(info)
            answers.append(respond)
        }
        peer.session.onJoinRequestWithdrawn = { [unowned self] in withdrawn.append($0) }
    }

    func answer(_ allow: Bool, _ index: Int = 0) { answers[index](allow) }
}

@MainActor
@Suite struct GuestJoinSyncTests {
    private static func guestDocument() -> CircuitDocument {
        CircuitDocument(title: "Guest scratch", components: [Fixture.component(77)], id: fixedID(1234))
    }

    private func guest(_ n: Int, on network: MockSyncNetwork) -> Peer {
        Peer(n, on: network, document: Self.guestDocument(), token: otherAccountToken)
    }

    /// A host with a doorbell and a guest on another iCloud account that can see it.
    private func pair(seed: UInt64 = 1) -> (MockSyncNetwork, host: Peer, guest: Peer, Doorbell) {
        let network = MockSyncNetwork(seed: seed)
        let host = Peer(1, on: network)
        let door = Doorbell()
        door.install(on: host)
        let guest = guest(2, on: network)
        network.advance(by: 0.1)
        return (network, host, guest, door)
    }

    private func nearbyHost(_ guest: Peer, _ host: Peer) throws -> NearbyPeer {
        try #require(guest.session.nearbyPeers.first { $0.peerID == host.session.peerID })
    }

    private func ask(_ network: MockSyncNetwork, _ guest: Peer, _ host: Peer, _ door: Doorbell) throws {
        let count = door.requests.count
        guest.session.requestToJoin(peer: try nearbyHost(guest, host))
        #expect(network.advance(upTo: 3) { door.requests.count > count })
    }

    private func join(_ network: MockSyncNetwork, _ guest: Peer, _ host: Peer, _ door: Doorbell) throws {
        try ask(network, guest, host, door)
        door.answer(true, door.requests.count - 1)
        #expect(network.advance(upTo: 5) { guest.session.joinStatus == .joined(host.session.peerID) })
    }

    private func frames(_ network: MockSyncNetwork, from peer: Peer, _ type: SyncMessageType) -> [MockSyncNetwork.Frame] {
        network.log.filter { $0.from === peer.transport && $0.type == type }
    }

    @Test func guestOnAnotherAccountSeesTheHost() throws {
        let (_, host, guest, _) = pair()
        let seen = try nearbyHost(guest, host)
        #expect(seen.deviceName == "Device 1")
        #expect(seen.documentTitle == "Secret Blinker")
        #expect(seen.acceptsRequests)
        #expect(!seen.isSameDocument)
        #expect(seen.documentIDHash == DocumentIdentity.advertisementHash(for: Fixture.documentID))
        #expect(guest.joined == 0)
    }

    @Test func nothingReadableIsAdvertisedWhileRequestsAreOff() throws {
        let (network, host, guest, _) = pair()
        host.session.allowNearbyRequests = false
        network.advance(by: 0.1)
        let seen = try nearbyHost(guest, host)
        #expect(!seen.acceptsRequests)
        #expect(seen.deviceName.isEmpty)
        #expect(seen.documentTitle == nil)
        #expect(host.transport.advertisement?.txtRecord["docTitle"] == nil)
        host.session.allowNearbyRequests = true
        network.advance(by: 0.1)
        #expect(try nearbyHost(guest, host).documentTitle == "Secret Blinker")
    }

    @Test func aHostNobodyCanAnswerIsNotOpenToRequests() {
        let network = MockSyncNetwork()
        let host = Peer(1, on: network)
        #expect(host.transport.advertisement?.acceptsJoin == false)
    }

    @Test func theAdvertisedTitleIsTruncatedAndFollowsRenames() throws {
        let (network, host, guest, _) = pair()
        host.edit { $0.title = String(repeating: "é", count: 300) }
        network.advance(by: 0.1)
        let title = try #require(try nearbyHost(guest, host).documentTitle)
        #expect(title.utf8.count <= 96 && title.hasPrefix("é"))
        let advertisement = try #require(host.transport.advertisement)
        #expect(SyncAdvertisement(txtRecord: advertisement.txtRecord) == advertisement)
    }

    @Test func acceptedGuestGetsTheDocumentAndBothSidesEdit() throws {
        let (network, host, guest, door) = pair()
        try ask(network, guest, host, door)
        #expect(door.requests.first?.peerName == "Device 2")
        #expect(door.requests.first?.documentTitle == "Secret Blinker")
        #expect(guest.session.joinStatus == .waiting(host.session.peerID))
        #expect(frames(network, from: host, .fullState).isEmpty)
        door.answer(true)
        #expect(network.advance(upTo: 5) { guest.session.joinStatus == .joined(host.session.peerID) })
        #expect(guest.session.documentID == Fixture.documentID)
        #expect(guest.session.isGuest)
        #expect(guest.document.title == "Secret Blinker")
        // The guest's own content never reaches the host.
        #expect(host.document.component(id: fixedID(77)) == nil)
        #expect(guest.document.component(id: fixedID(77)) == nil)

        host.move(1, to: 11)
        guest.move(2, to: 22)
        guest.edit { $0.components.append(Fixture.component(8)) }
        expectConvergence(network, [host, guest])
        #expect(host.x(2) == 22 && guest.x(1) == 11)
        #expect(host.session.stateDigest == guest.session.stateDigest)
    }

    @Test func documentTrafficIsEncrypted() throws {
        let (network, host, guest, door) = pair()
        try join(network, guest, host, door)
        host.edit { $0.notes = "extremely private" }
        network.advance(by: 0.3)
        #expect(!frames(network, from: host, .fullState).isEmpty)
        for frame in network.log {
            #expect(frame.data.range(of: Data("extremely private".utf8)) == nil)
            #expect(frame.data.range(of: Data("Secret Blinker".utf8)) == nil)
        }
    }

    @Test func bothEndsDeriveTheSameSecretAndEachRequestANewOne() throws {
        let host = Curve25519.KeyAgreement.PrivateKey()
        func secrets() throws -> (Data, Data) {
            let guest = Curve25519.KeyAgreement.PrivateKey()
            return (
                try SyncAuth.joinSecret(privateKey: guest, remotePublicKey: host.publicKey.rawRepresentation,
                                        documentID: Fixture.documentID, guestID: fixedID(1), hostID: fixedID(2)),
                try SyncAuth.joinSecret(privateKey: host, remotePublicKey: guest.publicKey.rawRepresentation,
                                        documentID: Fixture.documentID, guestID: fixedID(1), hostID: fixedID(2)))
        }
        let first = try secrets(), second = try secrets()
        #expect(first.0 == first.1 && first.0.count == 32)
        #expect(first.0 != second.0)
        for bad in [Data(), Data(repeating: 1, count: 31), Data(repeating: 0, count: 32)] {
            #expect(throws: SyncError.invalidPublicKey) {
                try SyncAuth.joinSecret(privateKey: host, remotePublicKey: bad,
                                        documentID: Fixture.documentID, guestID: fixedID(1), hostID: fixedID(2))
            }
        }
    }

    @Test func deniedGuestGetsNothing() throws {
        let (network, host, guest, door) = pair()
        let before = (host.session.stateDigest, host.document)
        try ask(network, guest, host, door)
        door.answer(false)
        network.advance(by: 1)
        guard case .failed(_, .joinDenied) = guest.session.joinStatus else {
            Issue.record("expected a refusal, got \(guest.session.joinStatus)")
            return
        }
        #expect(guest.document == Self.guestDocument())
        #expect(guest.session.documentID == fixedID(1234))
        #expect(!guest.session.isGuest)
        #expect(host.session.stateDigest == before.0 && host.document == before.1)
        #expect(host.joined == 0 && guest.joined == 0)
        for type in SyncMessageType.allCases where type.isSealed || type == .challenge {
            #expect(frames(network, from: host, type).isEmpty)
        }
    }

    @Test func requestsOffDeniesWithoutAsking() throws {
        let (network, host, guest, door) = pair()
        host.session.allowNearbyRequests = false
        network.advance(by: 0.1)
        guest.session.requestToJoin(peer: try nearbyHost(guest, host))
        network.advance(by: 1)
        #expect(door.requests.isEmpty)
        guard case .failed(_, .joinDenied) = guest.session.joinStatus else {
            Issue.record("expected a refusal, got \(guest.session.joinStatus)")
            return
        }
        #expect(frames(network, from: host, .fullState).isEmpty)
    }

    @Test func turningRequestsOffDeniesThePendingOne() throws {
        let (network, host, guest, door) = pair()
        try ask(network, guest, host, door)
        host.session.allowNearbyRequests = false
        network.advance(by: 0.5)
        #expect(door.withdrawn == door.requests)
        door.answer(true)
        network.advance(by: 1)
        #expect(guest.document == Self.guestDocument())
        #expect(host.joined == 0)
    }

    @Test func anUnansweredRequestTimesOut() throws {
        let (network, host, guest, door) = pair()
        try ask(network, guest, host, door)
        network.advance(by: 29)
        #expect(guest.session.joinStatus == .waiting(host.session.peerID))
        network.advance(by: 2)
        #expect(guest.session.joinStatus == .failed(host.session.peerID, .joinTimedOut))
        #expect(guest.events.contains(.errorOccurred(.joinTimedOut)))
        #expect(door.withdrawn == door.requests)
        // A late answer changes nothing.
        door.answer(true)
        network.advance(by: 1)
        #expect(host.joined == 0 && guest.document == Self.guestDocument())
    }

    @Test func aHostThatCannotBeReachedTimesOut() throws {
        let (network, host, guest, door) = pair()
        let seen = try nearbyHost(guest, host)
        network.partition(host.transport, guest.transport)
        guest.session.requestToJoin(peer: seen)
        network.advance(by: 31)
        #expect(guest.session.joinStatus == .failed(host.session.peerID, .joinTimedOut))
        #expect(door.requests.isEmpty)
    }

    @Test func cancellingWithdrawsTheRequest() throws {
        let (network, host, guest, door) = pair()
        try ask(network, guest, host, door)
        guest.session.cancelJoinRequest()
        network.advance(by: 0.5)
        #expect(guest.session.joinStatus == .idle)
        #expect(door.withdrawn == door.requests)
    }

    @Test func aGuestReconnectsWithoutAskingAgain() throws {
        let (network, host, guest, door) = pair()
        try join(network, guest, host, door)
        network.disconnectAll()
        host.move(1, to: 31)
        guest.move(2, to: 32)
        #expect(network.advance(upTo: 10) { host.joined == 1 && guest.joined == 1 })
        expectConvergence(network, [host, guest])
        #expect(door.requests.count == 1)
    }

    @Test func aGuestCanPauseAndResume() throws {
        let (network, host, guest, door) = pair()
        try join(network, guest, host, door)
        guest.session.stop()
        host.move(1, to: 51)
        network.advance(by: 0.5)
        guest.session.start()
        #expect(network.advance(upTo: 10) { guest.x(1) == 51 })
        expectConvergence(network, [host, guest])
        #expect(door.requests.count == 1)
    }

    @Test(arguments: [SyncMessageType.joinRequest, .joinAccepted])
    func aTamperedKeyIsRejected(type: SyncMessageType) throws {
        let (network, host, guest, door) = pair()
        // Swaps in an attacker's own valid key, or a key of the wrong length.
        let attacker = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        for replacement in [attacker, Data([1, 2, 3])] {
            network.tamper = { frame in
                guard frame.type == type, let decoded = try? SyncFrame.decode(frame.data),
                      var object = try? JSONSerialization.jsonObject(with: decoded.payload) as? [String: Any]
                else { return frame.data }
                object["publicKey"] = replacement.base64EncodedString()
                let payload = (try? JSONSerialization.data(withJSONObject: object)) ?? decoded.payload
                return (try? SyncFrame(type: type, payload: payload).encoded()) ?? frame.data
            }
            guest.session.requestToJoin(peer: try nearbyHost(guest, host))
            let asked = door.requests.count
            network.advance(by: 0.5)
            if door.requests.count > asked { door.answer(true, asked) }
            #expect(network.advance(upTo: 8) {
                if case .failed = guest.session.joinStatus { true } else { false }
            })
            #expect(guest.document == Self.guestDocument())
            #expect(guest.session.documentID == fixedID(1234))
            #expect(host.joined == 0)
            #expect(frames(network, from: host, .fullState).isEmpty)
            network.advance(by: 1)
        }
    }

    @Test func garbageJoinPayloadsDoNotCrash() throws {
        let (network, host, guest, door) = pair()
        network.tamper = { frame in
            guard frame.type == .joinRequest else { return frame.data }
            return (try? SyncFrame(type: .joinRequest, payload: Data("{".utf8)).encoded()) ?? frame.data
        }
        guest.session.requestToJoin(peer: try nearbyHost(guest, host))
        network.advance(by: 31)
        #expect(door.requests.isEmpty)
        #expect(host.events.contains(.errorOccurred(.invalidPayload)))
        // The host gives up on the connection, which ends the request before it times out.
        guard case .failed = guest.session.joinStatus else {
            Issue.record("expected a failure, got \(guest.session.joinStatus)")
            return
        }
        #expect(guest.document == Self.guestDocument())
    }

    /// Host and iPad share an account; the guest does not.
    private func mesh() throws -> (MockSyncNetwork, [Peer]) {
        let network = MockSyncNetwork()
        let host = Peer(1, on: network)
        let pad = Peer(3, on: network)
        let door = Doorbell()
        door.install(on: host)
        let guest = guest(2, on: network)
        #expect(network.advance(upTo: 3) { host.joined == 1 && pad.joined == 1 })
        try join(network, guest, host, door)
        return (network, [host, pad, guest])
    }

    @Test func aMixedMeshConverges() throws {
        let (network, peers) = try mesh()
        let (host, pad, guest) = (peers[0], peers[1], peers[2])
        expectConvergence(network, peers)
        host.move(1, to: 61)
        pad.move(2, to: 62)
        guest.move(3, to: 63)
        expectConvergence(network, peers)
        #expect(pad.x(3) == 63 && guest.x(2) == 62)
        pad.edit { $0.removeWires(ids: [fixedID(10)]) }
        expectConvergence(network, peers)
        #expect(guest.document.wires.map(\.id) == [fixedID(11)])
        #expect(Set(peers.map(\.session.stateDigest)).count == 1)
    }

    @Test func theHostsOtherDevicesNeverDialTheGuest() throws {
        let (network, peers) = try mesh()
        network.advance(by: 3)
        #expect(network.connection(of: peers[1].transport, to: peers[2].transport) == nil)
        #expect(peers[1].session.diagnostics.authFailures == 0)
        #expect(peers[2].session.diagnostics.authFailures == 0)
        #expect(peers[2].transport.advertisement?.acceptsJoin == false)
    }

    @Test func aJoinSurvivesAnUnreliableNetwork() throws {
        let (network, host, guest, door) = pair(seed: 7)
        try join(network, guest, host, door)
        network.chaos = Chaos(jitter: 0.02, drop: 0.05, duplicate: 0.1, reorder: 0.1, corrupt: 0.02, disconnect: 0.005)
        for step in 0..<30 {
            host.move(1, to: step)
            guest.move(2, to: step + 100)
            network.advance(by: 0.05)
        }
        network.chaos = .calm
        expectConvergence(network, [host, guest])
    }
}
