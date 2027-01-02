import CircuitCore
@testable import CircuitSync
import Foundation
import Testing

extension Peer {
    /// The things this device was told another device had replaced.
    var replaced: [SyncKey] {
        events.compactMap { if case .editReplaced(let key) = $0 { key } else { nil } }
    }
}

private let part1 = SyncKey(.components, fixedID(1))

/// A pair edits while out of touch, then meets again.
@MainActor
private func apart(_ edits: (Peer, Peer) -> Void) -> (MockSyncNetwork, Peer, Peer) {
    let (network, mac, pad) = connectedPair()
    network.partition(mac.transport, pad.transport)
    edits(mac, pad)
    network.advance(by: 0.3)
    network.heal()
    expectConvergence(network, [mac, pad])
    network.advance(by: 1)
    return (network, mac, pad)
}

@MainActor
@Suite struct NothingVanishesTests {
    @Test func theSchematicLayoutReachesTheOtherDeviceAndSurvivesItsEdits() {
        let (network, mac, pad) = connectedPair()
        mac.edit { $0.schematicPositions["a"] = GridPoint(x: 4, y: 5) }
        mac.edit { $0.schematicRoutes["w"] = [GridPoint(x: 1, y: 2)] }
        expectConvergence(network, [mac, pad])
        pad.move(2, to: 40)
        pad.edit { $0.schematicPositions["b"] = GridPoint(x: 6, y: 7) }
        expectConvergence(network, [mac, pad])
        #expect(mac.document.schematicPositions == ["a": GridPoint(x: 4, y: 5), "b": GridPoint(x: 6, y: 7)])
        #expect(mac.document.schematicRoutes == ["w": [GridPoint(x: 1, y: 2)]])
    }

    @Test func movingOnePartAtOnceTellsWhoeverLost() {
        // Two moves against one: comparing only the version before would miss the clash.
        let (_, mac, pad) = apart { mac, pad in
            mac.move(1, to: 10)
            mac.move(1, to: 11)
            pad.move(1, to: 20)
        }
        #expect(mac.x(1) == 11 && pad.x(1) == 11)
        #expect(pad.replaced == [part1])
        #expect(mac.replaced.isEmpty)
    }

    @Test func aMoveMadeAfterSeeingTheOtherIsNotAClash() {
        let (network, mac, pad) = connectedPair()
        mac.move(1, to: 10)
        expectConvergence(network, [mac, pad])
        pad.move(1, to: 20)
        expectConvergence(network, [mac, pad])
        mac.move(1, to: 30)
        expectConvergence(network, [mac, pad])
        #expect(mac.replaced.isEmpty && pad.replaced.isEmpty)
    }

    @Test(arguments: [true, false])
    func deletingAgainstMovingTellsWhoeverLost(deleterEditsMore: Bool) {
        let (_, mac, pad) = apart { mac, pad in
            for x in 0..<3 {
                if deleterEditsMore { mac.move(2, to: 50 + x) } else { pad.move(2, to: 50 + x) }
            }
            mac.edit { $0.removeComponents(ids: [fixedID(1)]) }
            pad.move(1, to: 20)
        }
        let loser = deleterEditsMore ? pad : mac
        #expect(loser.replaced.contains(part1))
    }

    @Test func rewiringOneWireAtOnceTellsWhoeverLost() {
        let (_, mac, pad) = apart { mac, pad in
            mac.edit { $0.wires[0].end = .componentPin(componentID: fixedID(3), pinID: "a") }
            pad.edit { $0.wires[0].end = .componentPin(componentID: fixedID(3), pinID: "b") }
        }
        #expect(mac.replaced == [SyncKey(.wires, fixedID(10))])
        #expect(pad.replaced.isEmpty)
    }

    @Test func wiringToAPartBeingDeletedTellsWhoeverDrewTheWire() {
        let (_, mac, pad) = apart { mac, pad in
            mac.edit { $0.removeComponents(ids: [fixedID(3)]) }
            pad.edit { $0.wires.append(Fixture.wire(12, from: 1, to: 3)) }
        }
        #expect(pad.replaced == [SyncKey(.wires, fixedID(12))])
        #expect(mac.replaced.isEmpty)
    }

    @Test func aCrashDoesNotForgetWhatWasDeleted() {
        let network = MockSyncNetwork()
        let states = MemorySyncStateStore()
        let mac = Peer(1, on: network, states: states)
        let pad = Peer(2, on: network)
        network.advance(upTo: 3) { mac.joined == 1 }
        mac.edit { $0.removeComponents(ids: [fixedID(1)]) }
        network.advance(by: 6)
        // No stop(): the app is gone.
        network.detach(mac.session)
        #expect(states.state(for: mac.document)?.record(for: part1)?.isDeleted == true)
        _ = pad
    }
}

@MainActor
@Suite struct UndoTests {
    @MainActor
    private final class Editor {
        let peer: Peer
        let history = CircuitHistory()

        init(_ peer: Peer) {
            self.peer = peer
            peer.session.onRemoteDocumentApplied = { [unowned self] merged in
                let before = peer.document
                history.rewrite(current: merged) { $0.rebasing(from: before, to: merged) }
                peer.document = merged
                peer.session.localDocumentDidChange(merged)
            }
        }

        func edit(_ change: (inout CircuitDocument) -> Void) {
            history.recordSnapshot(peer.document)
            peer.edit(change)
        }

        func undo() {
            guard let previous = history.undo(current: peer.document) else { return }
            peer.document = previous
            peer.session.localDocumentDidChange(previous, restoring: true)
        }
    }

    private func move(_ n: Int, to x: Int) -> (inout CircuitDocument) -> Void {
        { document in
            guard let i = document.components.firstIndex(where: { $0.id == fixedID(n) }) else { return }
            document.components[i].position.x = x
        }
    }

    @Test func aMoveMadeElsewhereBeatsAnUndoItCrossed() {
        let (network, mac, pad) = connectedPair()
        let editor = Editor(mac)
        editor.edit(move(1, to: 10))
        expectConvergence(network, [mac, pad])
        network.partition(mac.transport, pad.transport)
        pad.move(1, to: 20)
        // Unrelated work pushes this device's clock past the other's.
        for x in 0..<4 { editor.edit(move(2, to: 60 + x)) }
        for _ in 0..<5 { editor.undo() }
        network.heal()
        expectConvergence(network, [mac, pad])
        #expect(mac.x(1) == 20 && pad.x(1) == 20)
    }

    @Test func undoingAPartKeepsItOnceAnotherDeviceHasWiredToIt() {
        let (network, mac, pad) = connectedPair()
        let editor = Editor(mac)
        editor.edit { $0.components.append(Fixture.component(4)) }
        expectConvergence(network, [mac, pad])
        pad.edit { $0.wires.append(Fixture.wire(12, from: 1, to: 4)) }
        expectConvergence(network, [mac, pad])
        editor.undo()
        expectConvergence(network, [mac, pad])
        #expect(pad.x(4) != nil)
        #expect(pad.document.wires.contains { $0.id == fixedID(12) })
    }

    @Test func undoingADeletionCannotRemoveAWireDrawnWhileThePartWasGone() {
        let (network, mac, pad) = connectedPair()
        let editor = Editor(mac)
        editor.edit { $0.components.append(Fixture.component(4)) }
        expectConvergence(network, [mac, pad])
        network.partition(mac.transport, pad.transport)
        pad.edit { $0.wires.append(Fixture.wire(12, from: 1, to: 4)) }
        editor.edit { $0.removeComponents(ids: [fixedID(4)]) }
        network.heal()
        expectConvergence(network, [mac, pad])
        editor.undo()  // the part returns, and the wire with it
        expectConvergence(network, [mac, pad])
        editor.undo()  // taking the part back out again would take the wire
        expectConvergence(network, [mac, pad])
        #expect(pad.document.wires.contains { $0.id == fixedID(12) })
    }

    @Test func rebasingKeepsTheOtherDevicesOrder() {
        var old = Fixture.document()
        old.components = [Fixture.component(1), Fixture.component(3)]
        var new = old
        new.components.insert(Fixture.component(2), at: 1)
        var snapshot = old
        snapshot.components[0].position.x = 90
        #expect(snapshot.rebasing(from: old, to: new).components.map(\.label) == ["R1", "R2", "R3"])
    }

    @Test func rebasingKeepsEachSchematicEntryApart() {
        var old = Fixture.document()
        old.schematicPositions = ["a": GridPoint(x: 1, y: 1), "b": GridPoint(x: 1, y: 1)]
        var new = old
        new.schematicPositions["b"] = GridPoint(x: 2, y: 2)
        var snapshot = old
        snapshot.schematicPositions["a"] = GridPoint(x: 0, y: 0)
        #expect(snapshot.rebasing(from: old, to: new).schematicPositions
                == ["a": GridPoint(x: 0, y: 0), "b": GridPoint(x: 2, y: 2)])
    }
}

@MainActor
@Suite struct RequestAndRemovalTests {
    private func guest(_ n: Int, on network: MockSyncNetwork) -> Peer {
        Peer(n, on: network, document: CircuitDocument(id: UUID()), token: otherAccountToken)
    }

    @discardableResult
    private func ask(_ network: MockSyncNetwork, _ guest: Peer, _ host: Peer) throws -> Peer {
        let seen = try #require(guest.session.nearbyPeers.first { $0.peerID == host.session.peerID })
        guest.session.requestToJoin(peer: seen)
        network.advance(by: 0.3)
        return guest
    }

    @Test func twoRequestsAtOnceAreAnsweredApart() throws {
        let network = MockSyncNetwork()
        let host = Peer(1, on: network)
        let door = Doorbell()
        door.install(on: host)
        let first = guest(2, on: network), second = guest(3, on: network)
        network.advance(by: 0.1)
        try ask(network, first, host)
        try ask(network, second, host)
        #expect(door.requests.count == 2)
        let yes = try #require(door.requests.firstIndex { $0.peerID == second.session.peerID })
        door.answer(true, yes)
        door.answer(false, 1 - yes)
        #expect(network.advance(upTo: 5) { second.session.joinStatus == .joined(host.session.peerID) })
        network.advance(by: 1)
        #expect(first.session.joinStatus == .failed(host.session.peerID, .joinDenied("The request was declined.")))
        #expect(first.document.components.isEmpty)
        #expect(host.joined == 1)
    }

    /// The connection is lost between the host saying yes and the circuit arriving.
    @Test func aJoinCutOffPartWayLeavesTheGuestAsItWas() throws {
        let network = MockSyncNetwork()
        let host = Peer(1, on: network)
        let door = Doorbell()
        door.install(on: host)
        let blank = guest(2, on: network)
        let own = blank.session.documentID
        network.advance(by: 0.1)
        try ask(network, blank, host)
        network.tamper = { frame in frame.type == .fullState ? Data() : frame.data }
        door.answer(true, 0)
        #expect(network.advance(upTo: 5) { blank.session.documentID == Fixture.documentID })
        host.session.stop()
        network.advance(by: 1)
        #expect(blank.session.documentID == own)
        #expect(blank.session.document.components.isEmpty)
    }

    @Test func aHostThatQuitsLeavesTheGuestItsCopy() throws {
        let network = MockSyncNetwork()
        let host = Peer(1, on: network)
        let door = Doorbell()
        door.install(on: host)
        let friend = guest(2, on: network)
        network.advance(by: 0.1)
        try ask(network, friend, host)
        door.answer(true, 0)
        #expect(network.advance(upTo: 5) { friend.session.joinStatus == .joined(host.session.peerID) })
        host.session.stop()
        network.advance(by: 5)
        friend.move(1, to: 30)
        network.advance(by: 1)
        #expect(friend.joined == 0 && friend.x(1) == 30)
        #expect(friend.document.components.count == 3)
    }

    @Test(arguments: [true, false])
    func aRemovedDeviceCannotReturnThroughAnotherOfYours(thirdWasAway: Bool) {
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network), pad = Peer(2, on: network), phone = Peer(3, on: network)
        network.advance(upTo: 5) { [mac, pad, phone].allSatisfy { $0.joined == 2 } }
        if thirdWasAway { network.isolate(pad.transport); network.advance(by: 4) }
        mac.session.removeDevice(phone.session.deviceID)
        network.heal()
        network.advance(by: 5)
        phone.move(1, to: 70)
        network.advance(by: 3)
        #expect(mac.x(1) == 1 && pad.x(1) == 1)
        #expect(mac.joined == 1 && pad.joined == 1 && phone.joined == 0)
    }
}

@MainActor
@Suite struct BadInputTests {
    @Test func aNewerCircuitFormatEndsSharingBeforeAnyOfItArrives() {
        let (network, mac, pad) = connectedPair()
        mac.edit {
            $0.schemaVersion = CircuitDocument.currentSchemaVersion + 1
            $0.title = "From the future"
        }
        network.advance(by: 3)
        #expect(pad.document.title == "Secret Blinker")
        #expect(pad.events.contains(.errorOccurred(.newerDocument)))
        #expect(pad.joined == 0)
    }

    @Test func anOlderAppIsToldApart() throws {
        var frame = try SyncFrame(type: .hello, payload: Data("{}".utf8)).encoded()
        frame[4] = 1
        #expect(throws: SyncError.unsupportedVersion(1)) { try SyncFrame.decode(frame) }
        let (network, mac, pad) = connectedPair()
        network.inject(frame, into: pad.transport, from: mac.transport)
        #expect(pad.events.contains(.errorOccurred(.unsupportedVersion(1))))
        expectConvergence(network, [mac, pad])
    }

    @Test func aClockFarBeyondAnyRealOneIsRefused() {
        var merger = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        var record = merger.state.record(for: part1)!
        record.stamp = SyncStamp(lamport: .max, peerID: fixedID(2))
        #expect(merger.merge([record]).rejected == 1)
        #expect(merger.state.clock == 0)
    }

    @Test(arguments: [UInt64(1), 2, 3, 4, 5, 6])
    func randomBytesIntoALiveSessionDoNoHarm(seed: UInt64) throws {
        let (network, mac, pad) = connectedPair()
        var random = SeededGenerator(seed: seed)
        for step in 0..<200 {
            let payload = Data((0..<Int.random(in: 0...300, using: &random)).map { _ in .random(in: 0...255, using: &random) })
            let type = SyncMessageType.allCases.randomElement(using: &random)!
            var data = try SyncFrame(type: type, sequence: .random(in: 0...500, using: &random), payload: payload).encoded()
            if step % 3 == 0 { data = payload }
            if step % 5 == 0 { data = Data(data.prefix(Int.random(in: 0...data.count, using: &random))) }
            network.inject(data, into: pad.transport, from: mac.transport)
            if step % 20 == 0 { network.advance(by: 0.05) }
        }
        mac.move(1, to: 44)
        expectConvergence(network, [mac, pad])
        #expect(pad.x(1) == 44 && !pad.gaveUp)
    }

    @Test func aHeaderClaimingAHugePayloadIsRefused() throws {
        var header = try SyncFrame(type: .delta, payload: Data()).encoded()
        header.replaceSubrange(16..<20, with: [0xFF, 0xFF, 0xFF, 0xFF])
        var assembler = SyncFrameAssembler()
        #expect(throws: SyncError.oversizedFrame(Int(UInt32.max))) { _ = try assembler.append(header) }
        #expect(assembler.bufferedByteCount == 0)
    }

    #if canImport(Compression)
    @Test func aCompressedBodyComesBackAndALyingOneIsRefused() throws {
        let body = Data(String(repeating: "{\"a\":1}", count: 500).utf8)
        var packed = SyncCoding.packed(body)
        #expect(packed.count < body.count / 4)
        #expect(try SyncCoding.unpacked(packed) == body)
        packed.replaceSubrange(1..<5, with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(throws: SyncError.self) { try SyncCoding.unpacked(packed) }
    }
    #endif
}
