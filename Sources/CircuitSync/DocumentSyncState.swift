import CryptoKit
import Foundation

/// A Lamport timestamp. Ties go to an ordinary edit over an undo, then to the higher peer.
public struct SyncStamp: Hashable, Codable, Sendable, Comparable {
    public var lamport: UInt64
    public var peerID: UUID
    /// Set when undo or redo wrote this version.
    public var isRestore: Bool?

    public init(lamport: UInt64, peerID: UUID, isRestore: Bool = false) {
        self.lamport = lamport
        self.peerID = peerID
        self.isRestore = isRestore ? true : nil
    }

    /// The stamp of content that existed before syncing started. It is the same on every
    /// device, so identical copies produce identical state.
    public static let seed = SyncStamp(lamport: 0, peerID: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)))

    public static func < (lhs: SyncStamp, rhs: SyncStamp) -> Bool {
        if lhs.lamport != rhs.lamport { return lhs.lamport < rhs.lamport }
        if (lhs.isRestore == true) != (rhs.isRestore == true) { return lhs.isRestore == true }
        return lhs.peerID.uuidString < rhs.peerID.uuidString
    }
}

public enum SyncCollection: String, Codable, Sendable, CaseIterable {
    case scalar, breadboards, components, wires, subcircuits
    case pcbBoards, pcbTraces, pcbVias, pcbFootprints, labels, netLabels, wireBuses, customParts
    /// One record per entry, so two devices arranging different symbols keep both.
    case schematicPositions, schematicRoutes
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
    /// The newest earlier version by each peer that this one was edited from, used to tell
    /// a later edit from one made without seeing the other.
    public var history: [String: UInt64]?
    /// Sort position within the collection, so every peer orders arrays the same way.
    public var rank: Double
    /// Canonical JSON of the entity; `nil` marks a tombstone.
    public var value: Data?
    public var deletedAt: Date?

    public var isDeleted: Bool { value == nil }

    /// Older versions of one key are forgotten past this many peers.
    static let maximumHistory = 32

    public init(
        key: SyncKey, stamp: SyncStamp, history: [String: UInt64]? = nil, rank: Double,
        value: Data?, deletedAt: Date? = nil
    ) {
        self.key = key
        self.stamp = stamp
        self.history = history
        self.rank = rank
        self.value = value
        self.deletedAt = deletedAt
    }

    /// What a version edited from this one has seen.
    var historyForSuccessor: [String: UInt64]? {
        guard stamp != .seed else { return history }
        var result = history ?? [:]
        let peer = stamp.peerID.uuidString
        result[peer] = max(result[peer] ?? 0, stamp.lamport)
        while result.count > Self.maximumHistory,
              let oldest = result.min(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
            result[oldest.key] = nil
        }
        return result
    }

    /// Whether whoever wrote this version had seen `other`.
    func hasSeen(_ other: SyncStamp) -> Bool {
        other == .seed || stamp == other
            || (stamp.peerID == other.peerID && stamp.lamport >= other.lamport)
            || (history?[other.peerID.uuidString] ?? 0) >= other.lamport
    }

    // The value travels as text: it is JSON already, and base64 would add a third.
    private enum CodingKeys: String, CodingKey {
        case key, stamp, history, rank, json, value, deletedAt
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        key = try values.decode(SyncKey.self, forKey: .key)
        stamp = try values.decode(SyncStamp.self, forKey: .stamp)
        history = try values.decodeIfPresent([String: UInt64].self, forKey: .history)
        rank = try values.decode(Double.self, forKey: .rank)
        // `value` is what histories saved by earlier versions hold.
        value = try values.decodeIfPresent(String.self, forKey: .json).map { Data($0.utf8) }
            ?? values.decodeIfPresent(Data.self, forKey: .value)
        deletedAt = try values.decodeIfPresent(Date.self, forKey: .deletedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(key, forKey: .key)
        try values.encode(stamp, forKey: .stamp)
        try values.encodeIfPresent(history, forKey: .history)
        try values.encode(rank, forKey: .rank)
        try values.encodeIfPresent(value.map { String(decoding: $0, as: UTF8.self) }, forKey: .json)
        try values.encodeIfPresent(deletedAt, forKey: .deletedAt)
    }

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

    /// Two different versions, neither written knowing of the other.
    func isConcurrent(with other: SyncRecord) -> Bool {
        guard value != other.value else { return false }
        // Two copies that already differed when sharing began.
        if stamp == .seed, other.stamp == .seed { return true }
        return !hasSeen(other.stamp) && !other.hasSeen(stamp)
    }
}

/// Every record of a document, live and deleted. Persist it next to the document to keep
/// deletions and edit history across relaunches.
public struct DocumentSyncState: Codable, Sendable, Equatable {
    public static let defaultTombstoneTTL: TimeInterval = 30 * 24 * 60 * 60

    public private(set) var records: [SyncKey: SyncRecord] = [:]
    /// The highest Lamport value seen.
    public private(set) var clock: UInt64 = 0
    /// This device's latest change to each thing, until another change takes its place. Kept
    /// apart from the records, because two devices making the same change leave only one.
    var claims: [SyncKey: SyncStamp]?

    public init() {}

    mutating func claim(_ key: SyncKey, _ stamp: SyncStamp) {
        if claims == nil { claims = [:] }
        claims?[key] = stamp
    }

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
            header.append(record.stamp.isRestore == true ? 1 : 0)
            header.append(Data(record.stamp.peerID.uuidString.utf8))
            header.appendBigEndian(record.rank.bitPattern)
            header.appendBigEndian(UInt64(value.count))
            hasher.update(data: header)
            hasher.update(data: value)
        }
        return Data(hasher.finalize())
    }
}
