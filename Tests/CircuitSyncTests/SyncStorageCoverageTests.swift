import CircuitCore
import Foundation
import Testing
@testable import CircuitSync

/// A key-value store held in memory, standing in for iCloud or the local defaults.
private final class MemoryTokenStore: AccountTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func data(forKey key: String) -> Data? {
        lock.withLock { values[key] }
    }

    func set(_ data: Data, forKey key: String) {
        lock.withLock { values[key] = data }
    }
}

@Suite("Coverage: account secret, removed devices, saved history and merge order")
struct SyncStorageCoverageTests {
    private func provider(
        cloud: MemoryTokenStore,
        local: MemoryTokenStore,
        account: String?
    ) -> UbiquitousKVSAccountTokenProvider {
        UbiquitousKVSAccountTokenProvider(cloud: cloud, local: local, accountTag: { account })
    }

    @Test func theFirstDeviceMakesASecretAndKeepsIt() throws {
        let cloud = MemoryTokenStore()
        let local = MemoryTokenStore()
        let first = try provider(cloud: cloud, local: local, account: "a").accountToken()
        let again = try provider(cloud: cloud, local: local, account: "a").accountToken()

        #expect(first.count == SyncAuth.tokenLength)
        #expect(first == again)
        #expect(cloud.data(forKey: UbiquitousKVSAccountTokenProvider.key) == first)
    }

    @Test func theCloudSecretWinsOverALocalOne() throws {
        let cloud = MemoryTokenStore()
        let local = MemoryTokenStore()
        _ = try provider(cloud: MemoryTokenStore(), local: local, account: "a").accountToken()
        cloud.set(accountToken, forKey: UbiquitousKVSAccountTokenProvider.key)

        #expect(try provider(cloud: cloud, local: local, account: "a").accountToken() == accountToken)
        // And it is remembered for when iCloud has not answered yet.
        #expect(try provider(cloud: MemoryTokenStore(), local: local, account: "a").accountToken() == accountToken)
    }

    @Test func switchingAccountsDoesNotCarryTheOldSecretOver() throws {
        let local = MemoryTokenStore()
        let mine = try provider(cloud: MemoryTokenStore(), local: local, account: "a").accountToken()
        let theirs = try provider(cloud: MemoryTokenStore(), local: local, account: "b").accountToken()

        #expect(mine != theirs)
    }

    @Test(arguments: [0, 16, 31, 33])
    func aSecretOfTheWrongLengthIsReplaced(length: Int) throws {
        let cloud = MemoryTokenStore()
        cloud.set(Data(repeating: 1, count: length), forKey: UbiquitousKVSAccountTokenProvider.key)
        let token = try provider(cloud: cloud, local: MemoryTokenStore(), account: nil).accountToken()

        #expect(token.count == SyncAuth.tokenLength)
        #expect(cloud.data(forKey: UbiquitousKVSAccountTokenProvider.key) == token)
    }

    @Test(arguments: [0, 31, 33])
    func aFixedTokenOfTheWrongLengthThrows(length: Int) {
        let provider = StaticAccountTokenProvider(token: Data(repeating: 1, count: length))
        #expect(throws: SyncError.invalidAccountToken) {
            try provider.accountToken()
        }
    }

    @Test @MainActor func removedDevicesStayRemovedPerDocumentAcrossLaunches() throws {
        let suite = "coverage.removed.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = DefaultsRemovedDeviceStore(defaults: defaults)
        store.insert(fixedID(1), in: fixedID(100))
        store.insert(fixedID(1), in: fixedID(100))
        store.insert(fixedID(2), in: fixedID(100))

        let relaunched = DefaultsRemovedDeviceStore(defaults: defaults)
        #expect(relaunched.contains(fixedID(1), in: fixedID(100)))
        #expect(!relaunched.contains(fixedID(1), in: fixedID(101)))

        relaunched.remove(fixedID(1), from: fixedID(100))
        #expect(!relaunched.contains(fixedID(1), in: fixedID(100)))
        #expect(relaunched.contains(fixedID(2), in: fixedID(100)))
    }

    @Test @MainActor func savedHistoryIsOnlyReturnedForTheExactFileItWasSavedWith() {
        let directory = FileManager.default.temporaryDirectory.appending(path: "coverage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileSyncStateStore(directory: directory)
        let document = Fixture.document()
        let state = DocumentSyncMerger(document: document, peerID: fixedID(1)).state

        #expect(store.state(for: document) == nil)
        store.save(state, for: document)
        #expect(FileSyncStateStore(directory: directory).state(for: document) == state)

        var changed = document
        changed.title = "Edited elsewhere"
        #expect(store.state(for: changed) == nil)

        var unnamed = document
        unnamed.id = nil
        store.save(state, for: unnamed)
        #expect(store.state(for: unnamed) == nil)
    }

    @Test func onlyMessagesAfterTheHandshakeAreSealed() {
        let clear: [SyncMessageType] = [
            .hello, .challenge, .authOK, .authReject, .joinRequest, .joinAccepted, .joinDenied
        ]
        for type in SyncMessageType.allCases {
            #expect(type.isSealed == !clear.contains(type), "\(type)")
        }
    }

    @Test func ranksStayStrictlyOrderedThroughInsertsAndMoves() {
        let cases: [[Double?]] = [
            [nil, nil, nil],
            [1, nil, 2],
            [nil, 1, 2],
            [3, 1, 2],
            [1, 3, 2],
            [2, nil, nil, 1]
        ]
        for previous in cases {
            let ids = previous.indices.map { "id\($0)" }
            let ranks = DocumentSyncMerger.ranks(previous: previous, ids: ids)
            #expect(ranks.count == previous.count)
            #expect(zip(ranks, ranks.dropFirst()).allSatisfy { $0 < $1 }, "\(previous) gave \(ranks)")
        }
    }

    @Test func anUnchangedListKeepsItsRanks() {
        let ranks = DocumentSyncMerger.ranks(previous: [1, 2, 5], ids: ["a", "b", "c"])
        #expect(ranks == [1, 2, 5])
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func aRecordWithAnImpossiblePositionIsRejected(rank: Double) {
        var merger = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        let before = merger.document
        let result = merger.merge([
            SyncRecord(
                key: SyncKey(.components, fixedID(1)),
                stamp: SyncStamp(lamport: 50, peerID: fixedID(2)),
                rank: rank,
                value: nil
            )
        ])

        #expect(result.rejected == 1)
        #expect(result.changed.isEmpty)
        #expect(merger.document == before)
    }

    @Test func anUnknownScalarOrAMismatchedIdentityIsRejected() throws {
        var merger = DocumentSyncMerger(document: Fixture.document(), peerID: fixedID(1))
        let before = merger.document
        let stamp = SyncStamp(lamport: 50, peerID: fixedID(2))
        let component = try JSONEncoder().encode(Fixture.component(7))
        let result = merger.merge([
            SyncRecord(key: SyncKey(.scalar, "owner"), stamp: stamp, rank: 0, value: Data("\"x\"".utf8)),
            // The bytes describe part 7, but the record claims to be part 8.
            SyncRecord(key: SyncKey(.components, fixedID(8)), stamp: stamp, rank: 4, value: component)
        ])

        #expect(result.rejected == 2)
        #expect(merger.document == before)
    }
}
