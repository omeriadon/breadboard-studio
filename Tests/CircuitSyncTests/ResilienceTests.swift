import CircuitCore
import CircuitSync
import Foundation
import Testing

/// Random adds, moves, deletes and renames, spread across peers.
@MainActor
func randomEdits(_ network: MockSyncNetwork, _ peers: [Peer], count: Int, seed: UInt64) {
    var random = SeededGenerator(seed: seed)
    for step in 0..<count {
        let peer = peers[Int.random(in: 0..<peers.count, using: &random)]
        let pick = Int.random(in: 0..<100, using: &random)
        peer.edit { document in
            let index = document.components.isEmpty ? nil : Int.random(in: 0..<document.components.count, using: &random)
            switch pick {
            case 0..<20:
                document.components.append(Fixture.component(200 + step))
            case 20..<30:
                if let index { document.removeComponents(ids: [document.components[index].id]) }
            case 30..<38:
                document.title = "Title \(step)"
            case 38..<48:
                if document.components.count > 1 {
                    document.wires.append(Wire(
                        id: fixedID(700 + step),
                        start: .componentPin(componentID: document.components[0].id, pinID: "a"),
                        end: .componentPin(componentID: document.components[1].id, pinID: "b")))
                }
            default:
                if let index { document.components[index].position = GridPoint(x: step, y: pick) }
            }
        }
        network.advance(by: 0.01)
    }
}

@MainActor
@Suite struct ResilienceTests {
    @Test(arguments: [50, 100])
    func rapidBurstsCoalesceWithoutEchoes(count: Int) {
        let (network, mac, pad) = connectedPair()
        for i in 1...count { mac.move(1, to: i) }
        network.advance(by: 0.3)
        #expect(pad.x(1) == count)
        #expect(mac.session.diagnostics.deltasSent == 1)
        #expect(pad.session.diagnostics.deltasSent == 0)
        #expect(mac.applied == 0)
        #expect(converged([mac, pad]))
    }

    @Test func sustainedEditingSendsFarFewerDeltasThanEdits() {
        let (network, mac, pad) = connectedPair()
        for i in 1...100 {
            mac.move(1, to: i)
            network.advance(by: 0.002, step: 0.002)
        }
        expectConvergence(network, [mac, pad])
        #expect(mac.session.diagnostics.deltasSent < 20)
        #expect(pad.session.diagnostics.deltasSent == 0)
    }

    @Test func zeroDebounceSendsImmediately() {
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network, debounce: 0)
        let pad = Peer(2, on: network, debounce: 0)
        network.advance(upTo: 3) { mac.joined == 1 && pad.joined == 1 }
        mac.move(1, to: 2)
        mac.move(1, to: 3)
        #expect(mac.session.diagnostics.deltasSent == 2)
    }

    @Test func manualFlushSendsPendingEdits() {
        let (_, mac, _) = connectedPair()
        mac.move(1, to: 2)
        #expect(mac.session.diagnostics.deltasSent == 0)
        mac.session.flush()
        #expect(mac.session.diagnostics.deltasSent == 1)
    }

    @Test func offlineEditsOnBothSidesMergeAfterHealing() {
        let (network, mac, pad) = connectedPair()
        network.partition(mac.transport, pad.transport)
        network.advance(by: 4)
        #expect(mac.session.state == .searching)
        mac.move(1, to: 60)
        mac.edit { $0.components.append(Fixture.component(4)) }
        pad.move(2, to: 70)
        pad.edit { $0.labels = [CanvasLabel(id: fixedID(20), text: "offline", position: .zero)] }
        network.heal()
        expectConvergence(network, [mac, pad])
        for peer in [mac, pad] {
            #expect(peer.x(1) == 60)
            #expect(peer.x(2) == 70)
            #expect(peer.x(4) == 4)
            #expect(peer.document.labels.count == 1)
        }
    }

    @Test func aShortPartitionRecoversWithoutReconnecting() {
        let (network, mac, pad) = connectedPair()
        network.partition(mac.transport, pad.transport)
        mac.move(1, to: 60)
        network.advance(by: 0.5)
        network.heal()
        expectConvergence(network, [mac, pad])
        #expect(network.connectionsOpened == 1)
        #expect(pad.session.diagnostics.resyncsTriggered >= 1)
    }

    @Test func aLostLastDeltaIsFoundByHeartbeat() {
        let (network, mac, pad) = connectedPair()
        network.chaos.drop = 1
        mac.move(1, to: 60)
        network.advance(by: 0.05)
        network.chaos.drop = 0
        #expect(pad.x(1) == 1)
        expectConvergence(network, [mac, pad])
        #expect(pad.x(1) == 60)
        #expect(pad.events.contains(.errorRecovered(.missingFrames)))
    }

    @Test func aMissingSequenceTriggersResync() {
        let (network, mac, pad) = connectedPair()
        network.chaos.drop = 1
        mac.move(1, to: 60)
        network.advance(by: 0.03)
        network.chaos.drop = 0
        mac.move(2, to: 70)
        expectConvergence(network, [mac, pad])
        #expect(pad.events.contains(.resyncTriggered(.sequenceGap)))
        #expect(pad.x(1) == 60)
    }

    @Test(arguments: [(0.2, UInt64(1)), (0.3, 2), (0.4, 3), (0.4, 4)])
    func packetLossReorderingAndDuplicatesConverge(drop: Double, seed: UInt64) {
        let chaos = Chaos(jitter: 0.02, drop: drop, duplicate: 0.2, reorder: 0.2)
        let (network, mac, pad) = connectedPair(chaos: chaos, seed: seed)
        randomEdits(network, [mac, pad], count: 60, seed: seed)
        expectConvergence(network, [mac, pad], within: 60)
    }

    @Test func connectingThroughALossyNetworkSucceeds() {
        let network = MockSyncNetwork(chaos: Chaos(jitter: 0.02, drop: 0.4, duplicate: 0.2), seed: 11)
        let mac = Peer(1, on: network)
        let pad = Peer(2, on: network)
        #expect(network.advance(upTo: 60) { mac.joined == 1 && pad.joined == 1 })
        mac.move(1, to: 9)
        expectConvergence(network, [mac, pad], within: 60)
    }

    @Test func duplicateFramesAreAppliedOnce() {
        let (network, mac, pad) = connectedPair(chaos: Chaos(duplicate: 1))
        mac.move(1, to: 9)
        network.advance(by: 0.3)
        #expect(pad.session.diagnostics.deltasReceived == 1)
        #expect(converged([mac, pad]))
    }

    @Test(arguments: [UInt64(5), 6, 7])
    func byteCorruptionAndTruncationNeverDiverge(seed: UInt64) {
        let chaos = Chaos(jitter: 0.01, corrupt: 0.15, truncate: 0.1)
        let (network, mac, pad) = connectedPair(chaos: chaos, seed: seed)
        randomEdits(network, [mac, pad], count: 50, seed: seed)
        network.chaos = .calm
        expectConvergence(network, [mac, pad], within: 60)
        #expect(mac.session.diagnostics.corruptFramesDropped + pad.session.diagnostics.corruptFramesDropped > 0)
    }

    @Test(arguments: [UInt64(8), 9])
    func midTransferDisconnectsRecover(seed: UInt64) {
        let (network, mac, pad) = connectedPair(chaos: Chaos(jitter: 0.01, disconnect: 0.08), seed: seed)
        randomEdits(network, [mac, pad], count: 60, seed: seed)
        network.chaos = .calm
        expectConvergence(network, [mac, pad], within: 60)
        #expect(network.connectionsOpened > 1)
    }

    @Test func everythingAtOnce() {
        let chaos = Chaos(jitter: 0.04, drop: 0.2, duplicate: 0.2, reorder: 0.3, corrupt: 0.05, truncate: 0.05, disconnect: 0.02)
        let (network, mac, pad) = connectedPair(chaos: chaos, seed: 42)
        randomEdits(network, [mac, pad], count: 150, seed: 42)
        expectConvergence(network, [mac, pad], within: 90)
    }

    @Test(arguments: [UInt64(21), 22, 23])
    func threePeerMeshConverges(seed: UInt64) {
        let network = MockSyncNetwork(seed: seed)
        let peers = (1...3).map { Peer($0, on: network) }
        network.advance(upTo: 3) { peers.allSatisfy { $0.joined == 2 } }
        network.chaos = Chaos(jitter: 0.05, duplicate: 0.1, reorder: 0.3)
        randomEdits(network, peers, count: 80, seed: seed)
        expectConvergence(network, peers, within: 60)
    }

    @Test func aPeerThatCannotReachOneOtherStillConverges() {
        let network = MockSyncNetwork()
        let peers = (1...3).map { Peer($0, on: network) }
        network.partition(peers[0].transport, peers[2].transport)
        network.advance(upTo: 3) { peers[1].joined == 2 }
        peers[0].move(1, to: 33)
        expectConvergence(network, peers, within: 30)
        #expect(peers[2].x(1) == 33)
    }

    @Test func aPeerRestartingWithAStaleCopyCatchesUp() {
        let (network, mac, pad) = connectedPair()
        pad.session.stop()
        network.detach(pad.session)
        mac.move(1, to: 80)
        mac.edit { $0.removeComponents(ids: [fixedID(3)]) }
        let restarted = Peer(2, on: network, transport: pad.transport)
        expectConvergence(network, [mac, restarted])
        #expect(restarted.x(1) == 80)
        #expect(restarted.x(3) == nil)
    }

    @Test func aRestartWithPersistedStateKeepsOfflineEdits() {
        let (network, mac, pad) = connectedPair()
        mac.move(2, to: 20)
        expectConvergence(network, [mac, pad])
        let saved = pad.session.syncState
        var offline = pad.document
        pad.session.stop()
        network.detach(pad.session)
        mac.move(1, to: 80)
        offline.components[1].position.x = 90
        let restarted = Peer(2, on: network, document: offline, persisted: saved, transport: pad.transport)
        expectConvergence(network, [mac, restarted])
        #expect(mac.x(1) == 80)
        #expect(mac.x(2) == 90)
    }

    @Test func aDroppedConnectionReconnectsAndCatchesUp() {
        let (network, mac, pad) = connectedPair()
        network.disconnectAll()
        #expect(mac.session.state == .searching)
        mac.move(1, to: 44)
        expectConvergence(network, [mac, pad])
        #expect(network.connectionsOpened == 2)
    }

    @Test func aSilentPeerIsDetectedAsStale() {
        let (network, mac, pad) = connectedPair()
        network.isolate(pad.transport)
        network.advance(by: 3)
        #expect(mac.joined == 0)
        #expect(mac.events.contains(.errorOccurred(.stalePeer)))
    }

    @Test func backoffGrowsAndResets() {
        var backoff = ReconnectBackoff(initial: 1, maximum: 5)
        #expect((0..<5).map { _ in backoff.nextDelay() } == [1, 2, 4, 5, 5])
        backoff.reset()
        #expect(backoff.nextDelay() == 1)
    }
}
