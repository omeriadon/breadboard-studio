import CryptoKit
import Foundation

/// A Lamport timestamp; ties break on the peer identifier.
public struct SyncStamp: Hashable, Codable, Sendable, Comparable {
    public var lamport: UInt64
    public var peerID: UUID

    public init(lamport: UInt64, peerID: UUID) {
        self.lamport = lamport
        self.peerID = peerID
    }

    /// The stamp of content that existed before syncing started. It is the same on every
    /// device, so identical copies produce identical state.
    public static let seed = SyncStamp(lamport: 0, peerID: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)))

    public static func < (lhs: SyncStamp, rhs: SyncStamp) -> Bool {
        lhs.lamport != rhs.lamport ? lhs.lamport < rhs.lamport : lhs.peerID.uuidString < rhs.peerID.uuidString
    }
}

public enum SyncCollection: String, Codable, Sendable, CaseIterable {
    case scalar, breadboards, components, wires, subcircuits
    case pcbBoards, pcbTraces, pcbVias, pcbFootprints, labels, netLabels, wireBuses, customParts
}

public struct SyncKey: Hashable, Codable, Sendable, Comparable {
    public var collection: SyncCollection
    public var id: String

    public init(_ collection: SyncCollection, _ id: String) {
        self.collection = collection
        self.id = id
    }

    public init(_ collection: SyncCollection, _ id: UUID) {
        self.init(collection, id.uuidString)
    }

    public static func < (lhs: SyncKey, rhs: SyncKey) -> Bool {
        lhs.collection != rhs.collection
            ? lhs.collection.rawValue < rhs.collection.rawValue
            : lhs.id < rhs.id
    }
}

/// The replicated version of one entity or scalar property.
public struct SyncRecord: Hashable, Codable, Sendable {
    public var key: SyncKey
    public var stamp: SyncStamp
    /// The version this one was edited from; used only to recognise concurrent edits.
    public var base: SyncStamp?
    /// Sort position within the collection, so every peer orders arrays the same way.
    public var rank: Double
    /// Canonical JSON of the entity; `nil` marks a tombstone.
    public var value: Data?
    public var deletedAt: Date?

    public var isDeleted: Bool { value == nil }

    /// A total order over versions of one key, which makes merging commutative, associative
    /// and idempotent: every delivery order ends in the same state.
    func supersedes(_ other: SyncRecord) -> Bool {
        if stamp != other.stamp { return stamp > other.stamp }
        switch (value, other.value) {
        case (nil, nil): return false
        case (nil, _): return true
        case (_, nil): return false
        case let (mine?, theirs?):
            if mine != theirs { return theirs.lexicographicallyPrecedes(mine) }
            return rank > other.rank
        }
    }

    func isConcurrent(with other: SyncRecord) -> Bool {
        stamp != other.stamp
            && (value != other.value)
            && stamp > (other.base ?? .seed)
            && other.stamp > (base ?? .seed)
    }
}

/// Every record of a document, live and deleted. Persist it next to the document to keep
/// deletions and edit history across relaunches.
public struct DocumentSyncState: Codable, Sendable, Equatable {
    public static let defaultTombstoneTTL: TimeInterval = 30 * 24 * 60 * 60

    public private(set) var records: [SyncKey: SyncRecord] = [:]
    /// The highest Lamport value seen.
    public private(set) var clock: UInt64 = 0

    public init() {}

    public func record(for key: SyncKey) -> SyncRecord? { records[key] }

    public var tombstoneCount: Int { records.values.count(where: \.isDeleted) }

    public mutating func tick() -> UInt64 {
        if clock < .max { clock += 1 }
        return clock
    }

    /// Stores a record unconditionally.
    public mutating func store(_ record: SyncRecord) {
        records[record.key] = record
        clock = max(clock, record.stamp.lamport)
    }

    public mutating func observe(_ lamport: UInt64) {
        clock = max(clock, lamport)
    }

    /// Records in a stable order.
    public func sortedRecords() -> [SyncRecord] {
        records.values.sorted { $0.key < $1.key }
    }

    /// Drops tombstones older than `ttl`. A peer that stayed offline longer than that can
    /// bring the deleted entity back.
    public mutating func pruneTombstones(ttl: TimeInterval = defaultTombstoneTTL, now: Date = Date()) {
        records = records.filter { _, record in
            guard record.isDeleted, let deletedAt = record.deletedAt else { return true }
            return now.timeIntervalSince(deletedAt) < ttl
        }
    }

    /// SHA-256 over the live records. Tombstones are left out so that peers which pruned at
    /// different times still agree.
    public func digest() -> Data {
        var hasher = SHA256()
        for record in sortedRecords() {
            guard let value = record.value else { continue }
            var header = Data("\(record.key.collection.rawValue)\u{0}\(record.key.id)\u{0}".utf8)
            header.appendBigEndian(record.stamp.lamport)
            header.append(Data(record.stamp.peerID.uuidString.utf8))
            header.appendBigEndian(record.rank.bitPattern)
            header.appendBigEndian(UInt64(value.count))
            hasher.update(data: header)
            hasher.update(data: value)
        }
        return Data(hasher.finalize())
    }
}
