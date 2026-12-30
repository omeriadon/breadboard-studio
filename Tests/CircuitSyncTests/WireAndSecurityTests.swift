import CircuitCore
import CircuitSync
import CryptoKit
import Foundation
import Testing

enum Damage: String, CaseIterable, CustomTestStringConvertible {
    case garbage, empty, truncated, oversized, checksum, version, unknownType, magic
    var testDescription: String { rawValue }

    func apply(to frame: Data) -> Data {
        var bytes = [UInt8](frame)
        switch self {
        case .garbage: return Data((0..<300).map { UInt8($0 % 251) })
        case .empty: return Data()
        case .truncated: return Data(bytes.prefix(bytes.count - 3))
        case .oversized: bytes.replaceSubrange(16..<20, with: [0x7F, 0xFF, 0xFF, 0xFF])
        case .checksum: bytes[bytes.count - 1] ^= 0xFF
        case .version: bytes[4] = 99
        case .unknownType: bytes[5] = 200
        case .magic: bytes[0] = 0
        }
        return Data(bytes)
    }

    var expected: SyncError {
        switch self {
        case .garbage, .magic: .badMagic
        case .empty, .truncated: .truncatedFrame
        case .oversized: .oversizedFrame(0x7FFF_FFFF)
        case .checksum: .checksumMismatch
        case .version: .unsupportedVersion(99)
        case .unknownType: .unknownMessageType(200)
        }
    }
}

private func sample() throws -> Data {
    try SyncFrame(type: .delta, sequence: 7, payload: Data("payload".utf8)).encoded()
}

@Suite struct WireProtocolTests {
    @Test func framesRoundTrip() throws {
        let frame = SyncFrame(type: .fullState, sequence: .max, payload: Data((0..<1000).map { UInt8($0 % 256) }))
        #expect(try SyncFrame.decode(frame.encoded()) == frame)
    }

    @Test(arguments: Damage.allCases)
    func damagedFramesThrowTypedErrors(damage: Damage) throws {
        let data = damage.apply(to: try sample())
        #expect(throws: damage.expected) { try SyncFrame.decode(data) }
    }

    @Test func payloadsOverSixteenMegabytesAreRefused() {
        let payload = Data(count: SyncFrame.maxPayloadLength + 1)
        #expect(throws: SyncError.oversizedFrame(payload.count)) {
            try SyncFrame(type: .delta, payload: payload).encoded()
        }
    }

    @Test(arguments: [1, 7, 52, 61, 1000])
    func assemblerRebuildsFramesFromAnyChunking(size: Int) throws {
        let frames = try [sample(), sample(), sample()]
        let stream = frames.reduce(Data(), +)
        var assembler = SyncFrameAssembler()
        var out: [Data] = []
        for start in stride(from: 0, to: stream.count, by: size) {
            out += try assembler.append(stream.subdata(in: start..<min(stream.count, start + size)))
        }
        #expect(out == frames)
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func assemblerFailsFastOnAnOversizedHeader() throws {
        var assembler = SyncFrameAssembler()
        let header = Data(Damage.oversized.apply(to: try sample()).prefix(SyncFrame.headerLength))
        #expect(throws: SyncError.oversizedFrame(0x7FFF_FFFF)) { try assembler.append(header) }
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func advertisementCarriesOnlyAHash() {
        let advertisement = SyncAdvertisement(
            instanceID: fixedID(1), documentHash: DocumentIdentity.advertisementHash(for: Fixture.documentID))
        #expect(advertisement.txtRecord["proto"] == "1")
        #expect(advertisement.txtRecord["docHash"]?.count == 16)
        #expect(!advertisement.txtRecord.values.contains { $0.contains(Fixture.documentID.uuidString) })
    }
}

private final class MemoryStore: AccountTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    func data(forKey key: String) -> Data? { lock.withLock { values[key] } }
    func set(_ data: Data, forKey key: String) { lock.withLock { values[key] = data } }
}

@Suite struct IdentityTests {
    @Test func devicesOnOneAccountShareOneToken() throws {
        let cloud = MemoryStore()
        let first = try UbiquitousKVSAccountTokenProvider(cloud: cloud, local: MemoryStore(), accountTag: { nil }).accountToken()
        let second = try UbiquitousKVSAccountTokenProvider(cloud: cloud, local: MemoryStore(), accountTag: { nil }).accountToken()
        #expect(first == second)
        #expect(first.count == 32)
    }

    @Test func theCloudTokenReplacesALocalOne() throws {
        let cloud = MemoryStore(), local = MemoryStore()
        local.set(otherAccountToken, forKey: UbiquitousKVSAccountTokenProvider.key)
        cloud.set(accountToken, forKey: UbiquitousKVSAccountTokenProvider.key)
        let provider = UbiquitousKVSAccountTokenProvider(cloud: cloud, local: local, accountTag: { nil })
        #expect(try provider.accountToken() == accountToken)
        #expect(local.data(forKey: UbiquitousKVSAccountTokenProvider.key) == accountToken)
    }

    @Test func switchingAccountsDoesNotCarryTheOldSecretOver() throws {
        let local = MemoryStore()
        let first = try UbiquitousKVSAccountTokenProvider(cloud: MemoryStore(), local: local, accountTag: { "a" }).accountToken()
        let second = try UbiquitousKVSAccountTokenProvider(cloud: MemoryStore(), local: local, accountTag: { "b" }).accountToken()
        #expect(first != second)
    }

    @Test func aShortInjectedTokenIsRefused() {
        #expect(throws: SyncError.invalidAccountToken) { try StaticAccountTokenProvider(token: Data([1])).accountToken() }
    }

    @Test func legacyCopiesDeriveTheSameIdentity() throws {
        var a = Fixture.document(), b = Fixture.document()
        a.id = nil
        b.id = nil
        try DocumentIdentity.ensureIdentity(of: &a)
        try DocumentIdentity.ensureIdentity(of: &b)
        #expect(a.id != nil)
        #expect(a.id == b.id)
    }

    @Test func documentIdentitySurvivesEncodingAndOldFilesStillDecode() throws {
        let document = Fixture.document()
        #expect(try CircuitDocument.decodeJSON(document.encodeJSON()).id == Fixture.documentID)
        var legacy = document
        legacy.id = nil
        let data = try legacy.encodeJSON()
        #expect(!String(decoding: data, as: UTF8.self).contains("\"id\" : \"\(Fixture.documentID)"))
        #expect(try CircuitDocument.decodeJSON(data).id == nil)
    }
}

@MainActor
@Suite struct SessionDamageTests {
    @Test(arguments: Damage.allCases)
    func damagedFramesAreCountedAndTheSessionRecovers(damage: Damage) throws {
        let (network, mac, pad) = connectedPair()
        network.inject(damage.apply(to: try sample()), into: pad.transport, from: mac.transport)
        #expect(pad.session.diagnostics.corruptFramesDropped == 1)
        #expect(pad.events.contains(.errorOccurred(damage.expected)))
        #expect(pad.events.contains(.resyncTriggered(.corruptFrame)))
        mac.move(1, to: 12)
        expectConvergence(network, [mac, pad])
        network.advance(by: 0.5)
        #expect(pad.session.diagnostics.resyncsTriggered == 1)
        #expect(pad.joined == 1)
        #expect(pad.events.contains { if case .errorRecovered = $0 { true } else { false } })
    }

    @Test func validFramingWithInvalidJSONIsDropped() throws {
        let (network, mac, pad) = connectedPair()
        let frame = try SyncFrame(type: .hello, payload: Data("{not json".utf8)).encoded()
        network.inject(frame, into: pad.transport, from: mac.transport)
        #expect(pad.session.diagnostics.corruptFramesDropped == 1)
        #expect(pad.events.contains(.errorOccurred(.invalidPayload)))
    }

    @Test func aForgedDeltaFailsAuthentication() throws {
        let (network, mac, pad) = connectedPair()
        let frame = try SyncFrame(type: .delta, sequence: 50, payload: Data(repeating: 1, count: 80)).encoded()
        network.inject(frame, into: pad.transport, from: mac.transport)
        #expect(pad.session.diagnostics.corruptFramesDropped == 1)
        #expect(pad.events.contains(.errorOccurred(.decryptionFailed)))
        #expect(pad.document == Fixture.document())
    }

    @Test func aReplayedDeltaCannotRevertNewerEdits() {
        let (network, mac, pad) = connectedPair()
        mac.move(1, to: 5)
        network.advance(by: 0.1)
        let old = network.log.last { $0.type == .delta }!
        mac.move(1, to: 6)
        network.advance(by: 0.1)
        network.inject(old.data, into: pad.transport, from: mac.transport)
        #expect(pad.x(1) == 6)
        #expect(pad.session.diagnostics.deltasReceived == 2)
    }

    @Test func documentContentNeverAppearsInClearOnTheWire() {
        let (network, mac, pad) = connectedPair()
        mac.edit { $0.title = "Extremely Private Title" }
        expectConvergence(network, [mac, pad])
        for frame in network.log {
            let text = String(decoding: frame.data, as: UTF8.self)
            #expect(!text.contains("Private"))
            #expect(!text.contains("Secret Blinker"))
            #expect(!text.contains(Fixture.documentID.uuidString))
            #expect(frame.data.range(of: accountToken) == nil)
        }
    }

    @Test func anotherAccountIsRejectedAndLearnsNothing() {
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network)
        var other = Fixture.document()
        other.title = "Stranger"
        let stranger = Peer(2, on: network, document: other, token: otherAccountToken)
        network.advance(by: 3)
        #expect(mac.joined == 0)
        #expect(stranger.joined == 0)
        #expect(mac.session.diagnostics.authFailures > 0)
        #expect(stranger.session.diagnostics.authFailures > 0)
        #expect(stranger.document.title == "Stranger")
        #expect(mac.document.title == "Secret Blinker")
        #expect(!network.log.contains { $0.type?.isSealed == true })
        #expect(network.connectionsOpened < 20, "reconnects must back off")
    }

    @Test func aStrangerDoesNotDisturbTrustedPeers() {
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network)
        let pad = Peer(2, on: network)
        let stranger = Peer(3, on: network, token: otherAccountToken)
        network.advance(upTo: 3) { mac.joined == 1 && pad.joined == 1 }
        mac.move(1, to: 15)
        expectConvergence(network, [mac, pad])
        #expect(stranger.x(1) == 1)
    }

    @Test func otherDocumentsAreNotEvenConnected() {
        var other = Fixture.document()
        other.id = fixedID(998)
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network)
        _ = Peer(2, on: network, document: other)
        network.advance(by: 1)
        #expect(network.connectionsOpened == 0)
        #expect(mac.session.state == .searching)
    }

    @Test func aWrongDocumentIsIgnoredEvenIfItConnects() {
        var other = Fixture.document()
        other.id = fixedID(998)
        other.title = "Other"
        let network = MockSyncNetwork()
        network.ignoresDocumentHash = true
        let mac = Peer(1, on: network)
        let pad = Peer(2, on: network, document: other)
        network.advance(by: 2)
        #expect(mac.joined == 0)
        #expect(pad.document.title == "Other")
        #expect(mac.document.title == "Secret Blinker")
        #expect(mac.events.contains(.errorOccurred(.documentMismatch)))
        #expect(mac.session.diagnostics.authFailures == 0)
    }

    @Test(arguments: [SyncMessageType.hello, .challenge])
    func aReplayedHandshakeIsRejected(type: SyncMessageType) {
        let (network, mac, pad) = connectedPair()
        let captured = network.log.first { $0.type == type && $0.to === pad.transport }!
        network.disconnectAll()
        network.advance(upTo: 3) { pad.joined == 1 }
        #expect(pad.session.diagnostics.authFailures == 0)
        network.inject(captured.data, into: pad.transport, from: mac.transport)
        #expect(pad.session.diagnostics.authFailures == 1)
        // The genuine peer reconnects afterwards.
        #expect(network.advance(upTo: 5) { pad.joined == 1 && mac.joined == 1 })
    }
}
