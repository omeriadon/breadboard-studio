import CircuitCore
@testable import CircuitSync
import Foundation
import Testing

@MainActor
@Suite struct DeviceIdentityTests {
    private let phone = fixedID(8000)

    /// One phone with two sessions, as happens when a workspace is left running or a join
    /// sheet's connection outlives it.
    private func twoSessionsOnOnePhone() -> (MockSyncNetwork, mac: Peer, Peer, Peer) {
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network)
        let first = Peer(2, on: network, device: phone)
        let second = Peer(3, on: network, device: phone)
        network.advance(by: 2)
        return (network, mac, first, second)
    }

    @Test func onePhoneWithTwoSessionsIsOnePeer() {
        let (_, mac, first, second) = twoSessionsOnOnePhone()
        #expect(mac.joined == 1)
        #expect(mac.session.peers.first?.deviceID == phone)
        // Neither copy of the phone lists itself.
        #expect(first.session.peers.map(\.deviceID) == [mac.session.deviceID])
        #expect(second.session.peers.map(\.deviceID) == [mac.session.deviceID])
    }

    @Test func twoDevicesAreTwoPeers() {
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network)
        _ = Peer(2, on: network, device: phone)
        _ = Peer(3, on: network, device: fixedID(8001))
        network.advance(by: 2)
        #expect(mac.joined == 2)
    }

    @Test func aSilentLeftoverConnectionIsDroppedBeforeItTimesOut() {
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network)
        let old = Peer(2, on: network, device: phone)
        network.advance(by: 1)
        // The first process vanishes without closing, and the phone relaunches.
        network.partition(mac.transport, old.transport)
        _ = Peer(3, on: network, device: phone)
        network.advance(by: 1.6)
        #expect(mac.joined == 1)
        #expect(mac.session.peers.first?.id == fixedID(5003))
        #expect(network.connection(of: mac.transport, to: old.transport) == nil)
    }

    @Test func installIdentitySurvivesRelaunchButNotNewHardware() {
        let defaults = UserDefaults(suiteName: "CircuitSync.identityTests")!
        defaults.removePersistentDomain(forName: "CircuitSync.identityTests")
        let first = DeviceIdentity.installID(defaults: defaults, hardware: "a")
        #expect(DeviceIdentity.installID(defaults: defaults, hardware: "a") == first)
        #expect(DeviceIdentity.installID(defaults: defaults) == first)
        #expect(DeviceIdentity.installID(defaults: defaults, hardware: "b") != first)
        defaults.removePersistentDomain(forName: "CircuitSync.identityTests")
    }

    @Test func namesCombineAndTellTwinsApart() {
        #expect(DeviceIdentity.displayName(custom: "  ", model: "iPhone 17 Pro") == "iPhone 17 Pro")
        #expect(DeviceIdentity.displayName(custom: "Sam", model: "iPhone 17 Pro") == "Sam · iPhone 17 Pro")
        #expect(DeviceIdentity.modelName(hardwareIdentifier: "iPhone18,1") == "iPhone 17 Pro")
        let a = fixedID(1), b = UUID(uuidString: "ABCD0000-0000-4000-8000-000000000000")!, c = fixedID(3)
        let names = DeviceIdentity.disambiguated([(a, "iPhone"), (b, "iPhone"), (c, "Mac"), (c, "Mac")])
        #expect(names[a] == "iPhone (0000)" && names[b] == "iPhone (ABCD)" && names[c] == "Mac")
    }

    @Test func aRemovedDeviceStaysOutUntilApprovedAgain() throws {
        let network = MockSyncNetwork()
        let store = MemoryRemovedDeviceStore()
        let mac = Peer(1, on: network, removed: store)
        let door = Doorbell()
        door.install(on: mac)
        let pad = Peer(2, on: network, device: phone)
        network.advance(upTo: 3) { mac.joined == 1 && pad.joined == 1 }

        mac.session.removeDevice(phone)
        #expect(mac.joined == 0)
        network.advance(by: 10)
        #expect(mac.joined == 0 && pad.joined == 0)
        mac.move(1, to: 70)
        network.advance(by: 1)
        #expect(pad.x(1) == 1)

        // Neither a relaunch of the phone nor of this document lets it back.
        pad.session.stop()
        let relaunched = Peer(3, on: network, device: phone)
        network.advance(by: 5)
        #expect(mac.joined == 0 && relaunched.joined == 0)
        relaunched.session.stop()
        mac.session.stop()
        mac.session.start()

        // Asking again does.
        let asking = Peer(4, on: network, document: CircuitDocument(id: UUID()), device: phone)
        network.advance(by: 0.2)
        let host = try #require(asking.session.nearbyPeers.first { $0.peerID == mac.session.peerID })
        asking.session.requestToJoin(peer: host)
        #expect(network.advance(upTo: 3) { !door.requests.isEmpty })
        #expect(door.requests.first?.deviceID == phone)
        door.answer(true)
        #expect(network.advance(upTo: 5) { mac.joined == 1 && asking.joined == 1 })
        #expect(!store.contains(phone, in: Fixture.documentID))
        #expect(asking.x(1) == 70)
    }

    @Test func askingAgainReplacesTheEarlierRequest() throws {
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network)
        let door = Doorbell()
        door.install(on: mac)
        for n in [2, 3] {
            let guest = Peer(n, on: network, document: CircuitDocument(id: UUID()), token: otherAccountToken, device: phone)
            network.advance(by: 0.2)
            guest.session.requestToJoin(peer: try #require(guest.session.nearbyPeers.first { $0.peerID == mac.session.peerID }))
            network.advance(by: 0.5)
        }
        #expect(door.requests.count == 2)
        #expect(door.withdrawn == [door.requests[0]])
    }
}

@MainActor
@Suite struct ConvergenceTests {
    private func relaunch(
        _ peer: Peer, _ n: Int, on network: MockSyncNetwork, store: MemorySyncStateStore
    ) -> Peer {
        peer.session.stop()
        return Peer(n, on: network, document: peer.document, states: store)
    }

    @Test func offlineEditsAndDeletesSurviveARelaunch() {
        let network = MockSyncNetwork()
        let store = MemorySyncStateStore()
        let mac = Peer(1, on: network)
        let pad = Peer(2, on: network, states: store)
        network.advance(upTo: 3) { mac.joined == 1 && pad.joined == 1 }
        network.partition(mac.transport, pad.transport)
        pad.move(2, to: 40)
        pad.edit { $0.removeComponents(ids: [fixedID(3)]) }
        let back = relaunch(pad, 3, on: network, store: store)
        network.heal()
        expectConvergence(network, [mac, back])
        #expect(mac.x(2) == 40)
        #expect(mac.x(3) == nil)
    }

    @Test func historyForAChangedFileIsIgnored() {
        let store = MemorySyncStateStore()
        var document = Fixture.document()
        let merger = DocumentSyncMerger(document: document, peerID: fixedID(1))
        store.save(merger.state, for: document)
        #expect(store.state(for: document) != nil)
        document.title = "Edited elsewhere"
        #expect(store.state(for: document) == nil)
    }

    @Test func fileStoreRoundTrips() {
        let directory = URL.temporaryDirectory.appending(path: "sync-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileSyncStateStore(directory: directory)
        var merger = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        var document = merger.document
        document.removeComponents(ids: [fixedID(1)])
        merger.applyLocal(document)
        store.save(merger.state, for: merger.document)
        #expect(store.state(for: merger.document)?.digest() == merger.state.digest())
        #expect(store.state(for: merger.document)?.tombstoneCount == merger.state.tombstoneCount)
    }

    @Test func devicesThatForgotADeletionAtDifferentTimesShowTheSameWires() {
        var a = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        var b = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(2))
        var c = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(3))
        var removed = a.document
        removed.removeComponents(ids: [fixedID(3)])
        _ = b.merge(a.applyLocal(removed, now: .distantPast).compactMap { a.state.record(for: $0) })
        // A third device, which hasn't heard of the deletion, wires to that part.
        var added = c.document
        added.wires.append(Fixture.wire(12, from: 1, to: 3))
        let records = c.applyLocal(added).compactMap { c.state.record(for: $0) }
        a.pruneTombstones(ttl: 1)
        _ = a.merge(records)
        _ = b.merge(records)
        #expect(a.document.wires.map(\.id) == b.document.wires.map(\.id))
    }

    /// Random concurrent edits and deletions, with the link going down and up.
    @Test(arguments: [1, 2, 3, 4, 5])
    func randomEditingConverges(seed: UInt64) {
        var random = SeededGenerator(seed: seed)
        let network = MockSyncNetwork(seed: seed)
        let peers = [Peer(1, on: network), Peer(2, on: network), Peer(3, on: network)]
        network.advance(upTo: 3) { peers.allSatisfy { $0.joined == 2 } }
        for step in 0..<120 {
            let peer = peers.randomElement(using: &random)!
            switch Int.random(in: 0..<8, using: &random) {
            case 0: peer.edit { $0.removeComponents(ids: [fixedID(Int.random(in: 1...5, using: &random))]) }
            case 1:
                let n = Int.random(in: 1...5, using: &random)
                peer.edit { if $0.component(id: fixedID(n)) == nil { $0.components.append(Fixture.component(n)) } }
            case 2: network.isolate(peer.transport)
            case 3: network.heal()
            case 4: peer.edit { $0.title = "title \(step)" }
            default: peer.move(Int.random(in: 1...5, using: &random), to: step)
            }
            network.advance(by: Double.random(in: 0.01...0.4, using: &random))
        }
        network.heal()
        expectConvergence(network, peers)
        #expect(peers.allSatisfy { !$0.gaveUp })
    }

    @Test func constantEditingOnBothSidesIsNeverMistakenForAFault() {
        let (network, mac, pad) = connectedPair(chaos: Chaos(latency: 0.2))
        for step in 0..<200 {
            mac.move(1, to: step)
            pad.move(2, to: step)
            network.advance(by: 0.05)
        }
        #expect(!mac.gaveUp && !pad.gaveUp)
        expectConvergence(network, [mac, pad])
    }

    @Test func anUnrepairableDifferenceOffersTheLastAgreedVersion() throws {
        let (network, mac, pad) = connectedPair()
        mac.move(1, to: 12)
        expectConvergence(network, [mac, pad])
        network.advance(by: 1)
        let agreed = mac.document
        // Everything the pad sends about its edit is damaged beyond use, resends included.
        network.tamper = { frame in
            frame.from === pad.transport && (frame.type == .delta || frame.type == .fullState)
                ? Data([0]) : frame.data
        }
        pad.move(2, to: 99)
        // Either side may notice first; it stops, so the other just loses a device.
        #expect(network.advance(upTo: 30) { mac.gaveUp || pad.gaveUp })
        network.advance(by: 10)
        let noticed = [mac, pad].filter(\.gaveUp)
        #expect(noticed.count == 1)
        let peer = try #require(noticed.first)
        #expect(peer.lastGood == agreed)
        #expect(peer.session.state == .stopped)
        #expect(peer.events.count { $0 == .errorOccurred(.divergedState) } == 1)
    }
}
