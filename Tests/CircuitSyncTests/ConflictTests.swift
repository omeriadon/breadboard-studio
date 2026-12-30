import CircuitCore
@testable import CircuitSync
import Foundation
import Testing

@MainActor
@Suite struct ConflictTests {
    private func separated(_ edits: (Peer, Peer) -> Void) -> (Peer, Peer) {
        let (network, mac, pad) = connectedPair()
        network.partition(mac.transport, pad.transport)
        edits(mac, pad)
        network.advance(by: 0.3)
        network.heal()
        expectConvergence(network, [mac, pad])
        return (mac, pad)
    }

    @Test func nonConflictingEditsBothSurvive() {
        let (network, mac, pad) = connectedPair()
        mac.move(1, to: 50)
        pad.edit {
            $0.components.append(Fixture.component(4))
            $0.wires[1].waypoints = [GridPoint(x: 8, y: 8)]
        }
        expectConvergence(network, [mac, pad])
        #expect(pad.x(1) == 50)
        #expect(mac.x(4) == 4)
        #expect(mac.document.wires.first { $0.id == fixedID(11) }?.waypoints == [GridPoint(x: 8, y: 8)])
    }

    @Test func concurrentAppendsBothSurviveInOneOrder() {
        let (mac, pad) = separated { mac, pad in
            mac.edit { $0.components.append(Fixture.component(40)) }
            pad.edit { $0.components.append(Fixture.component(30)) }
        }
        #expect(mac.document.components.map(\.label) == ["R1", "R2", "R3", "R30", "R40"])
        #expect(pad.document.components == mac.document.components)
    }

    @Test func sameComponentConflictPicksTheHigherPeerOnEqualClocks() {
        let (mac, pad) = separated { mac, pad in
            mac.move(1, to: 111)
            pad.move(1, to: 222)
        }
        // Peer 5002 sorts after 5001.
        #expect(mac.x(1) == 222)
        #expect(pad.x(1) == 222)
        #expect(mac.session.diagnostics.conflictsResolved + pad.session.diagnostics.conflictsResolved >= 1)
    }

    @Test func sameComponentConflictPicksTheHigherClock() {
        let (mac, pad) = separated { mac, pad in
            mac.move(1, to: 10)
            mac.move(1, to: 11)
            mac.move(1, to: 111)
            pad.move(1, to: 222)
        }
        #expect(mac.x(1) == 111)
        #expect(pad.x(1) == 111)
    }

    @Test func sameWireConflictConverges() {
        let (mac, pad) = separated { mac, pad in
            mac.edit { $0.wires[0].color = .red }
            pad.edit { $0.wires[0].color = .blue }
        }
        #expect(mac.document.wires[0].color == .blue)
        #expect(pad.document.wires[0].color == .blue)
    }

    @Test func titleConflictConverges() {
        let (mac, pad) = separated { mac, pad in
            mac.edit { $0.title = "Mac" }
            pad.edit { $0.title = "iPad" }
        }
        #expect(mac.document.title == "iPad")
        #expect(pad.document.title == "iPad")
    }

    @Test(arguments: [true, false])
    func mergeIsIndependentOfDeliveryOrder(aFirst: Bool) {
        var a = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        var b = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(2))
        var observer = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(3))
        var docA = a.document
        docA.components[0].position.x = 100
        docA.wires.removeLast()
        var docB = b.document
        docB.components[0].position.x = 200
        docB.wires[1].color = .red
        let fromA = a.applyLocal(docA).compactMap { a.state.record(for: $0) }
        let fromB = b.applyLocal(docB).compactMap { b.state.record(for: $0) }
        for batch in aFirst ? [fromA, fromB] : [fromB, fromA] { _ = observer.merge(batch) }
        _ = a.merge(fromB)
        _ = b.merge(fromA)
        #expect(observer.state.digest() == a.state.digest())
        #expect(a.state.digest() == b.state.digest())
        #expect(observer.document == a.document)
        #expect(a.document == b.document)
        #expect(a.document.components[0].position.x == 200)
    }

    @Test func mergeIsIdempotent() {
        var a = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        let before = a.state
        let result = a.merge(a.state.sortedRecords())
        #expect(result.changed.isEmpty)
        #expect(a.state == before)
    }

    @Test func newerDeleteBeatsOlderEdit() {
        let (mac, pad) = separated { mac, pad in
            pad.move(1, to: 77)
            mac.move(2, to: 5)
            mac.move(2, to: 6)
            mac.edit { $0.removeComponents(ids: [fixedID(1)]) }
        }
        #expect(mac.x(1) == nil)
        #expect(pad.x(1) == nil)
    }

    @Test func newerEditResurrectsADeletedComponent() {
        let (mac, pad) = separated { mac, pad in
            mac.edit { $0.removeComponents(ids: [fixedID(1)]) }
            pad.move(2, to: 5)
            pad.move(2, to: 6)
            pad.move(1, to: 77)
        }
        #expect(mac.x(1) == 77)
        #expect(pad.x(1) == 77)
    }

    @Test func wireToAComponentDeletedElsewhereIsHiddenNotLost() {
        let (network, mac, pad) = connectedPair()
        network.partition(mac.transport, pad.transport)
        mac.edit { $0.removeComponents(ids: [fixedID(3)]) }
        pad.edit { $0.wires.append(Fixture.wire(12, from: 1, to: 3)) }
        network.heal()
        expectConvergence(network, [mac, pad])
        #expect(mac.document.wires.map(\.id) == [fixedID(10)])
        #expect(pad.document.wires.map(\.id) == [fixedID(10)])
        // Restoring the component brings the new wire back.
        mac.edit { $0.components.append(Fixture.component(3)) }
        expectConvergence(network, [mac, pad])
        #expect(pad.document.wires.contains { $0.id == fixedID(12) })
    }

    @Test func tombstonesArePrunedAfterTheirTTL() {
        var merger = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        var document = merger.document
        document.removeComponents(ids: [fixedID(1)])
        merger.applyLocal(document, now: Date(timeIntervalSince1970: 0))
        let digest = merger.state.digest()
        #expect(merger.state.tombstoneCount == 2)
        merger.pruneTombstones(ttl: 100, now: Date(timeIntervalSince1970: 50))
        #expect(merger.state.tombstoneCount == 2)
        merger.pruneTombstones(ttl: 100, now: Date(timeIntervalSince1970: 200))
        #expect(merger.state.tombstoneCount == 0)
        #expect(merger.state.digest() == digest)
    }

    @Test func identicalCopiesStartWithIdenticalDigests() {
        let a = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        let b = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(2))
        #expect(a.state.digest() == b.state.digest())
        #expect(a.document == Fixture.document())
    }

    @Test func differingIndependentCopiesConvergeOnConnect() {
        var other = Fixture.document()
        other.components[0].position.x = 90
        other.components.append(Fixture.component(4))
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network)
        let pad = Peer(2, on: network, document: other)
        network.advance(upTo: 3) { mac.joined == 1 }
        expectConvergence(network, [mac, pad])
        #expect(mac.x(4) == 4)
    }

    @Test func persistedStateKeepsDeletionsAcrossRelaunch() {
        let (network, mac, pad) = connectedPair()
        mac.edit { $0.removeComponents(ids: [fixedID(1)]) }
        expectConvergence(network, [mac, pad])
        let saved = try! JSONDecoder().decode(DocumentSyncState.self, from: JSONEncoder().encode(mac.session.syncState))
        let relaunched = DocumentSyncMerger(document: mac.document, peerID: fixedID(5001), persisted: saved)
        #expect(relaunched.state.record(for: SyncKey(.components, fixedID(1)))?.isDeleted == true)
        #expect(relaunched.state.digest() == mac.session.stateDigest)
    }

    @Test func undecodableRemoteRecordsAreRejected() {
        var merger = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        let bad = SyncRecord(
            key: SyncKey(.components, fixedID(1)), stamp: SyncStamp(lamport: 99, peerID: fixedID(2)),
            rank: 1, value: Data("{}".utf8))
        let result = merger.merge([bad])
        #expect(result.rejected == 1)
        #expect(merger.document == Fixture.document())
    }
}
