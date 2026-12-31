import CircuitCore
import CircuitSync
import CryptoKit
import Foundation
import Testing

/// One kind of network trouble.
struct QAWeather: Sendable, CustomTestStringConvertible {
    let name: String
    let drop: Double
    let duplicate: Double
    let reorder: Double
    let corrupt: Double
    let truncate: Double
    let disconnect: Double

    var testDescription: String { name }

    var chaos: Chaos {
        Chaos(latency: 0.005, jitter: 0.01, drop: drop, duplicate: duplicate, reorder: reorder, corrupt: corrupt, truncate: truncate, disconnect: disconnect)
    }

    static let all = [
        QAWeather(name: "loss", drop: 0.3, duplicate: 0, reorder: 0, corrupt: 0, truncate: 0, disconnect: 0),
        QAWeather(name: "duplication", drop: 0, duplicate: 0.5, reorder: 0, corrupt: 0, truncate: 0, disconnect: 0),
        QAWeather(name: "reordering", drop: 0, duplicate: 0, reorder: 0.5, corrupt: 0, truncate: 0, disconnect: 0),
        QAWeather(name: "corruption", drop: 0, duplicate: 0, reorder: 0, corrupt: 0.2, truncate: 0, disconnect: 0),
        QAWeather(name: "truncation", drop: 0, duplicate: 0, reorder: 0, corrupt: 0, truncate: 0.2, disconnect: 0),
        QAWeather(name: "flapping", drop: 0, duplicate: 0, reorder: 0, corrupt: 0, truncate: 0, disconnect: 0.15),
        QAWeather(name: "everything", drop: 0.15, duplicate: 0.15, reorder: 0.2, corrupt: 0.05, truncate: 0.05, disconnect: 0.05)
    ]
}

@MainActor
@Suite("QA: sync convergence under chaos")
struct QASyncChaosTests {
    @Test(arguments: QAWeather.all, [UInt64(11), 23, 47])
    func twoPeersEditingAtOnceConverge(weather: QAWeather, seed: UInt64) {
        let (network, mac, pad) = connectedPair(chaos: weather.chaos, seed: seed)
        for step in 0..<12 {
            mac.move(1, to: 100 + step)
            pad.move(2, to: 200 + step)
            if step % 4 == 0 {
                pad.edit { $0.components.append(Fixture.component(40 + step)) }
            }
            network.advance(by: 0.03)
        }
        network.chaos = .calm
        expectConvergence(network, [mac, pad])
        #expect(mac.x(1) == 111 && mac.x(2) == 211)
        #expect([40, 44, 48].allSatisfy { mac.x($0) != nil })
    }

    @Test(arguments: [UInt64(1), 2, 3, 4, 5])
    func threePeerMeshConverges(seed: UInt64) {
        let network = MockSyncNetwork(seed: seed)
        let peers = [Peer(1, on: network), Peer(2, on: network), Peer(3, on: network)]
        network.advance(upTo: 5) { peers.allSatisfy { $0.joined == 2 } }
        network.chaos = QAWeather.all[6].chaos
        for step in 0..<9 {
            peers[step % 3].move(step % 3 + 1, to: 300 + step)
            network.advance(by: 0.04)
        }
        network.chaos = .calm
        expectConvergence(network, peers)
        #expect(peers[0].x(1) == 306 && peers[0].x(2) == 307 && peers[0].x(3) == 308)
    }

    @Test(arguments: [true, false])
    func deleteAgainstEditAcrossAPartitionConverges(deleterGoesFirst: Bool) {
        let (network, mac, pad) = connectedPair()
        network.partition(mac.transport, pad.transport)
        network.disconnectAll()
        let delete = { mac.edit { $0.components.removeAll { $0.id == fixedID(3) } } }
        let edit = { pad.move(3, to: 77) }
        if deleterGoesFirst {
            delete()
            edit()
        } else {
            edit()
            delete()
        }
        network.advance(by: 0.5)
        #expect(mac.x(3) != pad.x(3), "partitioned peers must not hear each other")
        network.heal()
        expectConvergence(network, [mac, pad])
    }

    @Test func aDeletedPartStaysDeletedAfterReconnecting() {
        let (network, mac, pad) = connectedPair()
        mac.edit { $0.components.removeAll { $0.id == fixedID(3) } }
        expectConvergence(network, [mac, pad])
        network.disconnectAll()
        network.advance(by: 3)
        expectConvergence(network, [mac, pad])
        #expect(pad.x(3) == nil)
    }

    @Test func aLargeDocumentSynchronisesCompletely() {
        let (network, mac, pad) = connectedPair()
        mac.edit { document in
            document.components.append(contentsOf: (0..<500).map { Fixture.component(1_000 + $0) })
        }
        expectConvergence(network, [mac, pad])
        #expect(pad.document.components.count == 503)
    }
}

struct QASyncEdit: Sendable, CustomTestStringConvertible {
    let name: String
    let apply: @Sendable (inout CircuitDocument) -> Void
    let arrived: @Sendable (CircuitDocument) -> Bool

    var testDescription: String { name }

    static let all: [QASyncEdit] = [
        QASyncEdit(name: "title", apply: { $0.title = "New" }, arrived: { $0.title == "New" }),
        QASyncEdit(name: "notes", apply: { $0.notes = "N" }, arrived: { $0.notes == "N" }),
        QASyncEdit(name: "breadboard", apply: { $0.breadboards.append(Fixture.board(101)) }, arrived: { $0.breadboards.count == 2 }),
        QASyncEdit(name: "component value", apply: { $0.components[0].properties["resistance"] = .double(9) }, arrived: { $0.components.first?.properties["resistance"] == .double(9) }),
        QASyncEdit(name: "mirror", apply: { $0.components[0].flippedHorizontal = true }, arrived: { $0.components.first?.flippedHorizontal == true }),
        QASyncEdit(name: "rotation", apply: { $0.components[0].rotation = .deg90 }, arrived: { $0.components.first?.rotation == .deg90 }),
        QASyncEdit(name: "schematic position", apply: { $0.components[0].schematicPosition = GridPoint(x: 8, y: 8) }, arrived: { $0.components.first?.schematicPosition == GridPoint(x: 8, y: 8) }),
        QASyncEdit(name: "wire delete", apply: { $0.wires.removeLast() }, arrived: { $0.wires.count == 1 }),
        QASyncEdit(name: "wire colour", apply: { $0.wires[0].color = .purple }, arrived: { $0.wires.first?.color == .purple }),
        QASyncEdit(name: "PCB board", apply: { $0.pcbBoards.append(PCBBoardInstance(label: "P", position: .zero, size: GridSize(width: 9, height: 9))) }, arrived: { $0.pcbBoards.count == 1 }),
        QASyncEdit(name: "PCB trace", apply: { $0.pcbTraces.append(PCBTrace(layer: .backCopper, widthMM: 0.4, points: [.zero, GridPoint(x: 2, y: 0)], netName: "A")) }, arrived: { $0.pcbTraces.count == 1 }),
        QASyncEdit(name: "PCB via", apply: { $0.pcbVias.append(PCBVia(position: .zero)) }, arrived: { $0.pcbVias.count == 1 }),
        QASyncEdit(name: "canvas label", apply: { $0.labels.append(CanvasLabel(text: "hi", position: .zero)) }, arrived: { $0.labels.first?.text == "hi" }),
        QASyncEdit(name: "net label", apply: { $0.netLabels.append(NetLabel(name: "VCC", position: .zero)) }, arrived: { $0.netLabels.first?.name == "VCC" }),
        QASyncEdit(name: "wire bus", apply: { $0.wireBuses.append(WireBus(name: "D[0..1]", wireIDs: [fixedID(10), fixedID(11)])) }, arrived: { $0.wireBuses.count == 1 }),
        QASyncEdit(name: "component order", apply: { $0.components.reverse() }, arrived: { $0.components.map(\.label) == ["R3", "R2", "R1"] })
    ]
}

@MainActor
@Suite("QA: every document field replicates")
struct QASyncFieldTests {
    @Test(arguments: QASyncEdit.all)
    func editReachesTheOtherDevice(edit: QASyncEdit) {
        let (network, mac, pad) = connectedPair()
        mac.edit { edit.apply(&$0) }
        expectConvergence(network, [mac, pad])
        #expect(edit.arrived(pad.document), "\(edit.name) did not arrive")
    }
}

@MainActor
@Suite("QA: sync security and framing")
struct QASyncSecurityTests {
    private func frame(_ payload: Int = 64) throws -> Data {
        try SyncFrame(type: .delta, sequence: 7, payload: Data(repeating: 0xAB, count: payload)).encoded()
    }

    @Test(arguments: [0, 1, 3, 4, 5, 8, 16, 19, 20, 51, 52, 53, 100, 115])
    func truncatedFrameIsRejected(length: Int) throws {
        let data = try frame()
        #expect(throws: SyncError.self) {
            try SyncFrame.decode(Data(data.prefix(length)))
        }
    }

    @Test(arguments: [0, 1, 2, 3, 4, 5, 16, 17, 18, 19, 20, 35, 51, 52, 80, 115])
    func singleFlippedByteIsRejected(offset: Int) throws {
        var data = try frame()
        data[data.startIndex + offset] ^= 0xFF
        #expect(throws: SyncError.self) {
            try SyncFrame.decode(data)
        }
    }

    @Test(arguments: [1, 2, 3, 7, 51, 52, 53, 1_000])
    func assemblerRebuildsFramesFromAnyChunkSize(chunk: Int) throws {
        let frames = [try frame(0), try frame(1), try frame(300)]
        let stream = frames.reduce(Data(), +)
        var assembler = SyncFrameAssembler()
        var out: [Data] = []
        for start in stride(from: 0, to: stream.count, by: chunk) {
            out += try assembler.append(Data(stream.dropFirst(start).prefix(chunk)))
        }
        #expect(out == frames)
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func oversizedPayloadCannotBeSent() {
        let huge = SyncFrame(type: .delta, payload: Data(count: SyncFrame.maxPayloadLength + 1))
        #expect(throws: SyncError.self) {
            try huge.encoded()
        }
    }

    @Test func randomGarbageNeverDecodes() {
        var generator = SeededGenerator(seed: 99)
        for _ in 0..<500 {
            let data = Data((0..<Int.random(in: 0...200, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
            #expect((try? SyncFrame.decode(data)) == nil)
            var assembler = SyncFrameAssembler()
            _ = try? assembler.append(data)
        }
    }

    @Test func aDeviceOnAnotherAccountNeverReceivesTheDocument() {
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network)
        let stranger = Peer(2, on: network, document: CircuitDocument(title: "S", id: Fixture.documentID), token: otherAccountToken)
        network.advance(by: 3)
        #expect(mac.joined == 0 && stranger.joined == 0)
        #expect(stranger.document.components.isEmpty)
        #expect(mac.document == Fixture.document())
    }

    @Test(arguments: [0, 1, 31, 33, 64])
    func wrongSizedAccountTokenIsRefused(length: Int) {
        #expect(throws: SyncError.invalidAccountToken) {
            try StaticAccountTokenProvider(token: Data(count: length)).accountToken()
        }
    }

    @Test func proofIsBoundToDocumentNoncesAndDirection() {
        let a = SyncAuth.randomBytes(32)
        let b = SyncAuth.randomBytes(32)
        let proof = SyncAuth.proof(token: accountToken, documentID: fixedID(1), verifierNonce: a, proverNonce: b, proverID: fixedID(2), verifierID: fixedID(3))
        func verify(token: Data = accountToken, document: Int = 1, first: Data? = nil, prover: Int = 2, verifier: Int = 3) -> Bool {
            SyncAuth.verify(proof, token: token, documentID: fixedID(document), verifierNonce: first ?? a, proverNonce: b, proverID: fixedID(prover), verifierID: fixedID(verifier))
        }
        #expect(verify())
        #expect(!verify(token: otherAccountToken))
        #expect(!verify(document: 4))
        #expect(!verify(first: SyncAuth.randomBytes(32)))
        #expect(!verify(prover: 3, verifier: 2), "a proof must not be reflectable")
    }

    @Test func legacyCopiesGetTheSameIdentity() throws {
        var first = CircuitDocument(title: "Legacy")
        var second = first
        try DocumentIdentity.ensureIdentity(of: &first)
        try DocumentIdentity.ensureIdentity(of: &second)
        #expect(first.id != nil && first.id == second.id)
    }
}
