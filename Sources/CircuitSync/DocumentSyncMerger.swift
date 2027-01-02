import CircuitCore
import Foundation

public struct SyncMergeResult: Sendable {
    /// Keys whose record changed.
    public var changed: [SyncKey] = []
    /// Keys where two peers had edited the same entity without seeing each other.
    public var conflicts: [SyncKey] = []
    /// Records that could not be decoded and were ignored.
    public var rejected: Int = 0
    /// Edits made on this device that another device's work has displaced without having
    /// seen them. The user should be told.
    public var replaced: [SyncKey] = []
}

/// Turns local document edits into records, merges remote records, and rebuilds the document.
public struct DocumentSyncMerger: Sendable {
    public private(set) var state: DocumentSyncState
    public let peerID: UUID
    /// The document as last seen by the host. Local edits are differences from this.
    public private(set) var document: CircuitDocument
    /// Entities already decoded, so that a large circuit isn't decoded again on every edit.
    private var decoded: [SyncKey: (data: Data, item: any Sendable)] = [:]
    private var cachedDigest: Data?

    /// Beyond this a clock value is damaged or hostile, and would pin a record for good.
    private static let maximumLamport: UInt64 = 1 << 53

    /// - Parameter persisted: state saved by an earlier session. Differences between it and
    ///   `document` count as local edits.
    public init(document: CircuitDocument, peerID: UUID, persisted: DocumentSyncState? = nil) {
        self.peerID = peerID
        if let persisted {
            state = persisted
            self.document = document
            self.document = materialize()
            // The history predates the schematic layout: what the file has is the start.
            if !state.records.keys.contains(where: { $0.collection == .schematicPositions }) {
                self.document.schematicPositions = [:]
            }
            if !state.records.keys.contains(where: { $0.collection == .schematicRoutes }) {
                self.document.schematicRoutes = [:]
            }
            _ = applyLocal(document)
        } else {
            state = DocumentSyncState()
            self.document = CircuitDocument(schemaVersion: document.schemaVersion, title: "", id: document.id)
            _ = applyLocal(document, seeding: true)
        }
    }

    /// Holds nothing at all, for a guest about to receive someone else's document.
    init(emptyDocumentID: UUID, peerID: UUID) {
        self.peerID = peerID
        state = DocumentSyncState()
        document = CircuitDocument(title: "", id: emptyDocumentID)
    }

    /// SHA-256 over the live records.
    public mutating func digest() -> Data {
        if let cachedDigest { return cachedDigest }
        let digest = state.digest()
        cachedDigest = digest
        return digest
    }

    // MARK: Local edits

    /// Stamps everything that differs from the last known document and returns the keys.
    /// `document` can then differ from `new` in which wires are visible.
    @discardableResult
    public mutating func applyLocal(
        _ new: CircuitDocument, seeding: Bool = false, restoring: Bool = false, now: Date = Date()
    ) -> [SyncKey] {
        let old = document
        var changes: [(SyncKey, Data?, Double)] = []

        scalar("title", seeding ? nil : old.title, new.title, into: &changes)
        scalar("notes", seeding ? nil : old.notes, new.notes, into: &changes)
        scalar("schemaVersion", seeding ? nil : old.schemaVersion, new.schemaVersion, into: &changes)
        // Absent until someone changes them, so documents that never do keep the same records.
        if old.units != new.units || (seeding && new.units != nil) {
            scalar("units", nil, new.resolvedUnits, into: &changes)
        }
        diff(.breadboards, old.breadboards, new.breadboards, into: &changes)
        diff(.components, old.components, new.components, into: &changes)
        diff(.wires, old.wires, new.wires, into: &changes)
        diff(.subcircuits, old.subcircuits, new.subcircuits, into: &changes)
        diff(.pcbBoards, old.pcbBoards, new.pcbBoards, into: &changes)
        diff(.pcbTraces, old.pcbTraces, new.pcbTraces, into: &changes)
        diff(.pcbVias, old.pcbVias, new.pcbVias, into: &changes)
        diff(.pcbFootprints, old.pcbFootprints, new.pcbFootprints, into: &changes)
        diff(.labels, old.labels, new.labels, into: &changes)
        diff(.netLabels, old.netLabels, new.netLabels, into: &changes)
        diff(.wireBuses, old.wireBuses, new.wireBuses, into: &changes)
        diff(.customParts, old.customParts, new.customParts, into: &changes)
        diff(.schematicPositions, old.schematicPositions, new.schematicPositions, into: &changes)
        diff(.schematicRoutes, old.schematicRoutes, new.schematicRoutes, into: &changes)

        document = new
        document.id = old.id ?? new.id
        guard !changes.isEmpty else { return [] }

        // Deleting or restoring a wire's target changes which wires are visible.
        let targetsChanged = changes.contains { key, value, _ in
            (key.collection == .components || key.collection == .breadboards)
                && (value == nil) != (state.record(for: key)?.value == nil)
        }
        cachedDigest = nil
        let stamp = seeding ? SyncStamp.seed : SyncStamp(lamport: state.tick(), peerID: peerID)
        var writtenKeys: [SyncKey] = []
        var declined = false
        for (key, value, rank) in changes {
            let previous = state.record(for: key)
            // Undo never touches what this device hasn't changed, or what another device has
            // changed since: the document is put back to match the records below.
            // Nor does it take away a part another device has since wired to.
            if restoring, let previous, previous.stamp != .seed, state.claims?[key] == nil
                || (value == nil && othersWired(to: key)) {
                declined = true
                continue
            }
            writtenKeys.append(key)
            var written = stamp
            // An undo counts as the next version of what it undoes and no later, so that an
            // edit made meanwhile elsewhere wins over it.
            if restoring, !seeding, let previous {
                written = SyncStamp(lamport: previous.stamp.lamport + 1, peerID: peerID, isRestore: true)
            }
            if !seeding { state.claim(key, written) }
            state.store(SyncRecord(
                key: key, stamp: written, history: previous?.historyForSuccessor, rank: rank,
                value: value, deletedAt: value == nil ? now : nil
            ))
        }
        if !seeding, targetsChanged || declined || changes.contains(where: { $0.0.collection == .wires }) {
            document = materialize()
        }
        return writtenKeys
    }

    /// Whether a wire some other device drew is attached to this part or board.
    private func othersWired(to key: SyncKey) -> Bool {
        guard key.collection == .components || key.collection == .breadboards else { return false }
        return state.records.values.contains { record in
            guard record.key.collection == .wires, record.stamp != .seed, state.claims?[record.key] == nil,
                  let data = record.value, let wire = try? SyncCoding.decode(Wire.self, from: data) else { return false }
            return [wire.start, wire.end].contains { endpoint in
                switch endpoint {
                case .componentPin(let id, _), .breadboardHole(let id, _): id.uuidString == key.id
                case .gridJunction: false
                }
            }
        }
    }

    private func scalar<T: Codable & Equatable>(
        _ name: String, _ old: T?, _ new: T, into changes: inout [(SyncKey, Data?, Double)]
    ) {
        guard old != new, let data = try? SyncCoding.encode(new) else { return }
        changes.append((SyncKey(.scalar, name), data, 0))
    }

    private func diff<T: Codable & Equatable & Identifiable>(
        _ collection: SyncCollection, _ old: [T], _ new: [T], into changes: inout [(SyncKey, Data?, Double)]
    ) where T.ID == UUID {
        if old == new { return }
        var oldByID: [UUID: T] = [:]
        for item in old where oldByID[item.id] == nil { oldByID[item.id] = item }

        var seen: Set<UUID> = []
        let items = new.filter { seen.insert($0.id).inserted }
        let previousRanks = items.map { oldByID[$0.id] == nil ? nil : state.record(for: SyncKey(collection, $0.id))?.rank }
        let ranks = Self.ranks(previous: previousRanks, ids: items.map(\.id.uuidString))

        for (index, item) in items.enumerated() {
            let key = SyncKey(collection, item.id)
            let rank = ranks[index]
            if let before = oldByID[item.id], before == item, state.record(for: key)?.rank == rank { continue }
            // An entity that cannot be encoded (a non-finite number) keeps its previous version.
            guard let data = try? SyncCoding.encode(item) else { continue }
            changes.append((key, data, rank))
        }
        for id in oldByID.keys.filter({ !seen.contains($0) }).sorted(by: { $0.uuidString < $1.uuidString }) {
            let key = SyncKey(collection, id)
            changes.append((key, nil, state.record(for: key)?.rank ?? 0))
        }
    }

    private func diff<T: Codable & Equatable>(
        _ collection: SyncCollection, _ old: [String: T], _ new: [String: T],
        into changes: inout [(SyncKey, Data?, Double)]
    ) {
        if old == new { return }
        for name in Set(old.keys).union(new.keys).sorted() where old[name] != new[name] {
            guard let value = new[name] else {
                changes.append((SyncKey(collection, name), nil, 0))
                continue
            }
            guard let data = try? SyncCoding.encode(value) else { continue }
            changes.append((SyncKey(collection, name), data, 0))
        }
    }

    /// Keeps existing ranks while they stay increasing and fills in the rest between them.
    static func ranks(previous: [Double?], ids: [String]) -> [Double] {
        var result: [Double] = []
        result.reserveCapacity(previous.count)
        var last = 0.0
        var lastID = ""
        for (index, rank) in previous.enumerated() {
            // Equal ranks come from concurrent appends, which are ordered by identifier.
            defer { lastID = ids[index] }
            if let rank, rank > last || (rank == last && ids[index] > lastID) {
                result.append(rank)
                last = rank
                continue
            }
            var upper: Double?
            for later in previous[(index + 1)...] {
                if let later, later > last { upper = later; break }
            }
            let next = upper.map { (last + $0) / 2 } ?? last + 1
            result.append(next)
            last = next
        }
        return result
    }

    // MARK: Remote records

    /// Joins remote records into the state and rebuilds the document if anything changed.
    public mutating func merge(_ records: [SyncRecord]) -> SyncMergeResult {
        var result = SyncMergeResult()
        let shownWires = document.wires.map(\.id)
        for record in records {
            let existing = state.record(for: record.key)
            // A full state is mostly what is already here.
            if existing == record { continue }
            guard record.stamp.lamport <= Self.maximumLamport, Self.isValid(record) else {
                result.rejected += 1
                continue
            }
            state.observe(record.stamp.lamport)
            if let existing {
                if existing.isConcurrent(with: record) { result.conflicts.append(record.key) }
                guard record.supersedes(existing) else { continue }
                if record.value != existing.value {
                    // Two copies that already differed when sharing began, or a change made
                    // here that whoever wrote the new one hadn't seen.
                    if let mine = state.claims?[record.key] {
                        if !record.hasSeen(mine) { result.replaced.append(record.key) }
                        state.claims?[record.key] = nil
                    } else if existing.stamp == .seed, record.stamp == .seed {
                        result.replaced.append(record.key)
                    }
                }
            }
            state.store(record)
            result.changed.append(record.key)
        }
        guard !result.changed.isEmpty else { return result }
        cachedDigest = nil
        document = materialize()
        // A wire drawn here to something deleted elsewhere is hidden, which the user can't
        // otherwise tell from losing it.
        let shownNow = Set(document.wires.map(\.id))
        for id in shownWires where !shownNow.contains(id) {
            let key = SyncKey(.wires, id)
            if let record = state.record(for: key), !record.isDeleted, state.claims?[key] != nil {
                result.replaced.append(key)
            }
        }
        return result
    }

    public mutating func pruneTombstones(ttl: TimeInterval, now: Date = Date()) {
        state.pruneTombstones(ttl: ttl, now: now)
        cachedDigest = nil
    }

    private static func isValid(_ record: SyncRecord) -> Bool {
        guard record.rank.isFinite else { return false }
        guard let value = record.value else { return true }
        func decodes<T: Decodable & Identifiable>(_ type: T.Type) -> Bool where T.ID == UUID {
            (try? SyncCoding.decode(type, from: value))?.id.uuidString == record.key.id
        }
        switch record.key.collection {
        case .scalar:
            switch record.key.id {
            case "title", "notes": return (try? SyncCoding.decode(String.self, from: value)) != nil
            case "units": return (try? SyncCoding.decode(DocumentUnits.self, from: value)) != nil
            case "schemaVersion": return (try? SyncCoding.decode(Int.self, from: value)) != nil
            default: return false
            }
        case .breadboards: return decodes(BreadboardInstance.self)
        case .components: return decodes(ComponentInstance.self)
        case .wires: return decodes(Wire.self)
        case .subcircuits: return decodes(SubcircuitDefinition.self)
        case .pcbBoards: return decodes(PCBBoardInstance.self)
        case .pcbTraces: return decodes(PCBTrace.self)
        case .pcbVias: return decodes(PCBVia.self)
        case .pcbFootprints: return decodes(PCBFootprintPlacement.self)
        case .labels: return decodes(CanvasLabel.self)
        case .netLabels: return decodes(NetLabel.self)
        case .wireBuses: return decodes(WireBus.self)
        case .customParts: return decodes(CustomPartDefinition.self)
        case .schematicPositions: return (try? SyncCoding.decode(GridPoint.self, from: value)) != nil
        case .schematicRoutes: return (try? SyncCoding.decode([GridPoint].self, from: value)) != nil
        }
    }

    // MARK: Materialization

    /// Builds the document from the live records. Unchanged entities are reused from the
    /// current document instead of being decoded again.
    private mutating func materialize() -> CircuitDocument {
        var live: [SyncCollection: [SyncRecord]] = [:]
        for record in state.records.values where !record.isDeleted {
            live[record.key.collection, default: []].append(record)
        }

        var cache = decoded
        func item<T: Codable & Sendable>(_ record: SyncRecord) -> T? {
            guard let data = record.value else { return nil }
            if let known = cache[record.key], known.data == data { return known.item as? T }
            guard let value = try? SyncCoding.decode(T.self, from: data) else { return nil }
            cache[record.key] = (data, value)
            return value
        }
        func items<T: Codable & Identifiable & Sendable>(_ collection: SyncCollection) -> [T] where T.ID == UUID {
            (live[collection] ?? [])
                .sorted { ($0.rank, $0.key.id) < ($1.rank, $1.key.id) }
                .compactMap { item($0) }
        }
        func entries<T: Codable & Sendable>(_ collection: SyncCollection) -> [String: T] {
            var result: [String: T] = [:]
            for record in live[collection] ?? [] { result[record.key.id] = item(record) }
            return result
        }
        func scalarValue<T: Decodable>(_ name: String, _ fallback: T) -> T {
            state.record(for: SyncKey(.scalar, name))?.value
                .flatMap { try? SyncCoding.decode(T.self, from: $0) } ?? fallback
        }

        var result = CircuitDocument(
            schemaVersion: scalarValue("schemaVersion", document.schemaVersion),
            title: scalarValue("title", document.title),
            notes: scalarValue("notes", document.notes),
            breadboards: items(.breadboards),
            components: items(.components),
            wires: items(.wires),
            subcircuits: items(.subcircuits),
            pcbBoards: items(.pcbBoards),
            pcbTraces: items(.pcbTraces),
            pcbVias: items(.pcbVias),
            labels: items(.labels),
            pcbFootprints: items(.pcbFootprints),
            netLabels: items(.netLabels),
            id: document.id,
            wireBuses: items(.wireBuses),
            customParts: items(.customParts)
        )

        result.resolvedUnits = scalarValue("units", DocumentUnits.standard)
        result.schematicPositions = entries(.schematicPositions)
        result.schematicRoutes = entries(.schematicRoutes)
        decoded = cache

        // A wire drawn on one device to something another device deleted would dangle. Hide
        // it rather than delete it, so it returns if the target is restored. This asks only
        // whether the target exists, so devices that forgot the deletion at different times
        // still show the same wires.
        func isMissing(_ endpoint: PinEndpoint) -> Bool {
            switch endpoint {
            case .componentPin(let id, _): state.record(for: SyncKey(.components, id))?.value == nil
            case .breadboardHole(let id, _): state.record(for: SyncKey(.breadboards, id))?.value == nil
            case .gridJunction: false
            }
        }
        result.wires.removeAll { isMissing($0.start) || isMissing($0.end) }
        result.pruneWireBuses()
        return result
    }
}
