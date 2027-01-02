import Foundation

/// A free-standing text annotation placed on the canvas.
public struct CanvasLabel: Identifiable, Hashable, Codable, Equatable, Sendable {
    public var id: UUID
    public var text: String
    /// Grid position of the center of the text.
    public var position: GridPoint
    public var fontSize: Double = 13
    /// `RRGGBB` text color; `nil` follows the canvas theme.
    public var colorHex: String? = nil

    public init(
        id: UUID = UUID(),
        text: String,
        position: GridPoint,
        fontSize: Double = 13,
        colorHex: String? = nil
    ) {
        self.id = id
        self.text = text
        self.position = position
        self.fontSize = fontSize
        self.colorHex = colorHex
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, position, fontSize, colorHex
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        text = try values.decode(String.self, forKey: .text)
        position = try values.decode(GridPoint.self, forKey: .position)
        fontSize = try values.decodeIfPresent(Double.self, forKey: .fontSize) ?? 13
        colorHex = try values.decodeIfPresent(String.self, forKey: .colorHex)
    }
}

public enum CircuitDocumentError: LocalizedError, Equatable {
    case newerVersion

    public var errorDescription: String? {
        "This circuit was made by a newer version of Breadboard Studio. Update the app to open it."
    }
}

/// The complete serializable circuit document (.breadboard JSON).
public struct CircuitDocument: Hashable, Codable, Sendable {
    public static let currentSchemaVersion = 1

    /// Stable identity shared by every copy of this document; used to pair devices for live sync.
    /// `nil` in files saved before it existed.
    public var id: UUID?
    public var schemaVersion: Int
    public var title: String
    public var notes: String
    public var breadboards: [BreadboardInstance]
    public var components: [ComponentInstance]
    public var wires: [Wire]
    public var subcircuits: [SubcircuitDefinition]
    /// Parts drawn in the part designer and stored with this document.
    public var customParts: [CustomPartDefinition] = []
    public var pcbBoards: [PCBBoardInstance] = []
    public var pcbTraces: [PCBTrace] = []
    public var pcbVias: [PCBVia] = []
    public var pcbFootprints: [PCBFootprintPlacement] = []
    public var labels: [CanvasLabel]
    public var netLabels: [NetLabel] = []
    public var wireBuses: [WireBus] = []
    /// Scale and units; `nil` means `DocumentUnits.standard`, so files that never set them are unchanged.
    public private(set) var units: DocumentUnits?

    public var resolvedUnits: DocumentUnits {
        get { units ?? .standard }
        set { units = newValue == .standard ? nil : newValue }
    }
    /// Where the schematic view shows notes and dragged symbols.
    public var schematicPositions: [String: GridPoint] = [:]
    /// Wire routes dragged by hand in the schematic view.
    public var schematicRoutes: [String: [GridPoint]] = [:]

    public init(
        schemaVersion: Int = CircuitDocument.currentSchemaVersion,
        title: String = "Untitled Circuit",
        notes: String = "",
        breadboards: [BreadboardInstance] = [],
        components: [ComponentInstance] = [],
        wires: [Wire] = [],
        subcircuits: [SubcircuitDefinition] = [],
        pcbBoards: [PCBBoardInstance] = [],
        pcbTraces: [PCBTrace] = [],
        pcbVias: [PCBVia] = [],
        labels: [CanvasLabel] = [],
        pcbFootprints: [PCBFootprintPlacement] = [],
        netLabels: [NetLabel] = [],
        id: UUID? = nil,
        wireBuses: [WireBus] = [],
        customParts: [CustomPartDefinition] = []
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.title = title
        self.notes = notes
        self.breadboards = breadboards
        self.components = components
        self.wires = wires
        self.subcircuits = subcircuits
        self.pcbBoards = pcbBoards
        self.pcbTraces = pcbTraces
        self.pcbVias = pcbVias
        self.labels = labels
        self.pcbFootprints = pcbFootprints
        self.netLabels = netLabels
        self.wireBuses = wireBuses
        self.customParts = customParts
    }

    private enum CodingKeys: String, CodingKey {
        case id, schemaVersion, title, notes, breadboards, components, wires, subcircuits, labels
        case pcbBoards, pcbTraces, pcbVias, pcbFootprints, netLabels, wireBuses, customParts, units
        case schematicPositions, schematicRoutes
    }

    /// Files saved before labels, net labels or PCB layout existed lack those keys; they decode as empty.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        // Opening it would drop whatever this version does not know about, and saving would
        // then lose it for good.
        guard schemaVersion <= Self.currentSchemaVersion else { throw CircuitDocumentError.newerVersion }
        title = try values.decode(String.self, forKey: .title)
        notes = try values.decode(String.self, forKey: .notes)
        breadboards = try values.decode([BreadboardInstance].self, forKey: .breadboards)
        components = try values.decode([ComponentInstance].self, forKey: .components)
        wires = try values.decode([Wire].self, forKey: .wires)
        subcircuits = try values.decode([SubcircuitDefinition].self, forKey: .subcircuits)
        labels = try values.decodeIfPresent([CanvasLabel].self, forKey: .labels) ?? []
        pcbBoards = try values.decodeIfPresent([PCBBoardInstance].self, forKey: .pcbBoards) ?? []
        pcbTraces = try values.decodeIfPresent([PCBTrace].self, forKey: .pcbTraces) ?? []
        pcbVias = try values.decodeIfPresent([PCBVia].self, forKey: .pcbVias) ?? []
        pcbFootprints = try values.decodeIfPresent([PCBFootprintPlacement].self, forKey: .pcbFootprints) ?? []
        netLabels = try values.decodeIfPresent([NetLabel].self, forKey: .netLabels) ?? []
        wireBuses = try values.decodeIfPresent([WireBus].self, forKey: .wireBuses) ?? []
        customParts = try values.decodeIfPresent([CustomPartDefinition].self, forKey: .customParts) ?? []
        units = try values.decodeIfPresent(DocumentUnits.self, forKey: .units)
        schematicPositions = try values.decodeIfPresent([String: GridPoint].self, forKey: .schematicPositions) ?? [:]
        schematicRoutes = try values.decodeIfPresent([String: [GridPoint]].self, forKey: .schematicRoutes) ?? [:]
    }

    public func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decodeJSON(_ data: Data) throws -> CircuitDocument {
        let decoder = JSONDecoder()
        return try decoder.decode(CircuitDocument.self, from: data)
    }

    public func component(id: UUID) -> ComponentInstance? {
        components.first { $0.id == id }
    }

    public func breadboard(id: UUID) -> BreadboardInstance? {
        breadboards.first { $0.id == id }
    }

    /// Descriptors for the parts that live in this document: custom ICs, then designed parts.
    public var localDescriptors: [ComponentDescriptor] {
        subcircuits.map { $0.makeDescriptor() } + customParts.map { $0.makeDescriptor() }
    }

    public func subcircuit(typeID: String) -> SubcircuitDefinition? {
        subcircuits.first { $0.typeID == typeID }
    }

    /// Resolves any `PinEndpoint` to its current world grid coordinate.
    public func worldPosition(for endpoint: PinEndpoint, catalog: ComponentCatalog = .shared) -> GridPoint? {
        switch endpoint {
        case .componentPin(let componentID, let pinID):
            guard let comp = component(id: componentID),
                  let desc = descriptor(for: comp.typeID, catalog: catalog),
                  let pin = desc.pins.first(where: { $0.id == pinID }) else {
                return nil
            }
            return comp.worldPosition(for: pin)
        case .breadboardHole(let breadboardID, let holeID):
            guard let bb = breadboard(id: breadboardID) else { return nil }
            return bb.worldPosition(forHoleID: holeID)
        case .gridJunction(let point):
            return point
        }
    }

    /// Looks up a component descriptor from either the built-in/plugin catalog or document-local custom ICs.
    public func descriptor(for typeID: String, catalog: ComponentCatalog = .shared) -> ComponentDescriptor? {
        if let builtIn = catalog.descriptor(for: typeID) {
            return builtIn
        }
        if let sub = subcircuits.first(where: { $0.typeID == typeID }) {
            return sub.makeDescriptor()
        }
        if let part = customParts.first(where: { $0.typeID == typeID }) {
            return part.makeDescriptor()
        }
        return SPICEPrimitives.descriptor(for: typeID)
    }

    /// Generates the next sequential label for a component prefix (e.g., "R1", "R2", "D3").
    public func nextLabel(forPrefix prefix: String) -> String {
        let existing = Set(components.map(\.label))
        var idx = 1
        while existing.contains("\(prefix)\(idx)") {
            idx += 1
        }
        return "\(prefix)\(idx)"
    }

    /// Generates the next sequential label for a breadboard.
    public func nextBreadboardLabel(prefix: String = "BB") -> String {
        let existing = Set(breadboards.map(\.label))
        var idx = 1
        while existing.contains("\(prefix)\(idx)") {
            idx += 1
        }
        return "\(prefix)\(idx)"
    }

    /// Removes components and any dangling wires connected to them.
    public mutating func removeComponents(ids: Set<UUID>) {
        components.removeAll { ids.contains($0.id) }
        wires.removeAll { wire in
            switch wire.start {
            case .componentPin(let cid, _) where ids.contains(cid): return true
            default: break
            }
            switch wire.end {
            case .componentPin(let cid, _) where ids.contains(cid): return true
            default: break
            }
            return false
        }
        pruneWireBuses()
    }

    /// Removes breadboards and any wires explicitly attached to their holes.
    public mutating func removeBreadboards(ids: Set<UUID>) {
        breadboards.removeAll { ids.contains($0.id) }
        wires.removeAll { wire in
            switch wire.start {
            case .breadboardHole(let bid, _) where ids.contains(bid): return true
            default: break
            }
            switch wire.end {
            case .breadboardHole(let bid, _) where ids.contains(bid): return true
            default: break
            }
            return false
        }
        pruneWireBuses()
    }

    public func label(id: UUID) -> CanvasLabel? {
        labels.first { $0.id == id }
    }

    /// Removes standalone canvas labels by ID.
    public mutating func removeLabels(ids: Set<UUID>) {
        labels.removeAll { ids.contains($0.id) }
    }

    /// Removes wires by ID.
    public mutating func removeWires(ids: Set<UUID>) {
        wires.removeAll { ids.contains($0.id) }
        pruneWireBuses()
    }
}

/// Snapshot-based undo/redo history stack for `CircuitDocument`.
public final class CircuitHistory {
    private var undoStack: [CircuitDocument] = []
    private var redoStack: [CircuitDocument] = []
    /// Lowering it drops the oldest steps at once.
    public var maxDepth: Int {
        didSet {
            if undoStack.count > maxDepth { undoStack.removeFirst(undoStack.count - max(maxDepth, 0)) }
        }
    }

    public init(maxDepth: Int = 100) {
        self.maxDepth = maxDepth
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public func recordSnapshot(_ document: CircuitDocument) {
        if undoStack.last == document { return }
        undoStack.append(document)
        if undoStack.count > maxDepth {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    public func undo(current: CircuitDocument) -> CircuitDocument? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    public func redo(current: CircuitDocument) -> CircuitDocument? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }

    /// Keeps undo and redo from bringing back a previous name.
    public func retitle(_ title: String) {
        for index in undoStack.indices { undoStack[index].title = title }
        for index in redoStack.indices { redoStack[index].title = title }
    }

    /// Folds every step recorded since `document` was current into one.
    public func collapse(to document: CircuitDocument) {
        guard let index = undoStack.lastIndex(of: document) else { return }
        undoStack.removeSubrange((index + 1)...)
    }

    public func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    /// Applies `transform` to every snapshot, then drops the steps that no longer change anything.
    public func rewrite(current: CircuitDocument, _ transform: (CircuitDocument) -> CircuitDocument) {
        func rewritten(_ stack: [CircuitDocument]) -> [CircuitDocument] {
            // Walked from the newest, the step nearest `current`.
            var result: [CircuitDocument] = []
            for snapshot in stack.reversed().map(transform) where snapshot != (result.last ?? current) {
                result.append(snapshot)
            }
            return result.reversed()
        }
        undoStack = rewritten(undoStack)
        redoStack = rewritten(redoStack)
    }
}

extension CircuitDocument {
    private mutating func dropWires(attachedTo gone: Set<UUID>) {
        guard !gone.isEmpty else { return }
        wires.removeAll { wire in
            [wire.start, wire.end].contains { endpoint in
                switch endpoint {
                case .componentPin(let id, _), .breadboardHole(let id, _): gone.contains(id)
                case .gridJunction: false
                }
            }
        }
    }

    /// Brings back any part or board that `wires`, drawn on another device, is attached to,
    /// so that undoing here can't take their wire with it.
    private mutating func keepTargets(of wires: [Wire], from source: CircuitDocument) {
        for endpoint in wires.flatMap({ [$0.start, $0.end] }) {
            switch endpoint {
            case .componentPin(let id, _):
                if component(id: id) == nil, let part = source.component(id: id) { components.append(part) }
            case .breadboardHole(let id, _):
                if !breadboards.contains(where: { $0.id == id }),
                   let board = source.breadboards.first(where: { $0.id == id }) { breadboards.append(board) }
            case .gridJunction:
                break
            }
        }
    }

    /// This document with everything that changed between `old` and `new` applied to it. Used to
    /// carry another device's edits into undo snapshots, so undo never takes them back.
    ///
    /// Anything that did not change between `old` and `new` is left exactly as it is here.
    public func rebasing(from old: CircuitDocument, to new: CircuitDocument) -> CircuitDocument {
        var result = self
        if old.title != new.title { result.title = new.title }
        if old.notes != new.notes { result.notes = new.notes }
        if old.schemaVersion != new.schemaVersion { result.schemaVersion = new.schemaVersion }
        if old.units != new.units { result.units = new.units }

        func apply<T: Identifiable & Equatable>(_ path: WritableKeyPath<CircuitDocument, [T]>) where T.ID == UUID {
            let before = old[keyPath: path], after = new[keyPath: path]
            guard before != after else { return }
            let beforeByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let afterIDs = Set(after.map(\.id))
            var items = result[keyPath: path]
            items.removeAll { beforeByID[$0.id] != nil && !afterIDs.contains($0.id) }
            var present = Set(items.map(\.id))
            // Newest last, so that what follows an added item is already in place.
            var following: UUID?
            for item in after.reversed() {
                defer { if present.contains(item.id) { following = item.id } }
                guard beforeByID[item.id] != item else { continue }
                if present.contains(item.id) {
                    if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item }
                } else {
                    // Where the other device has it: appending something it inserted earlier on
                    // would leave this copy in another order, and undo would then count as
                    // rearranging their work.
                    let index = following.flatMap { id in items.firstIndex { $0.id == id } }
                    items.insert(item, at: index ?? items.count)
                    present.insert(item.id)
                }
            }
            result[keyPath: path] = items
        }

        apply(\.breadboards)
        apply(\.components)
        apply(\.wires)
        apply(\.subcircuits)
        apply(\.customParts)
        apply(\.pcbBoards)
        apply(\.pcbTraces)
        apply(\.pcbVias)
        apply(\.pcbFootprints)
        apply(\.labels)
        apply(\.netLabels)
        apply(\.wireBuses)
        func applyEntries<T: Equatable>(_ path: WritableKeyPath<CircuitDocument, [String: T]>) {
            let before = old[keyPath: path], after = new[keyPath: path]
            for key in Set(before.keys).union(after.keys) where before[key] != after[key] {
                result[keyPath: path][key] = after[key]
            }
        }
        applyEntries(\.schematicPositions)
        applyEntries(\.schematicRoutes)
        // A wire kept from before would be drawn to nothing once the other device has deleted
        // what it joins, and undo would seem to do nothing.
        result.dropWires(
            attachedTo: Set(old.components.map(\.id)).subtracting(new.components.map(\.id))
                .union(Set(old.breadboards.map(\.id)).subtracting(new.breadboards.map(\.id))))
        result.keepTargets(of: new.wires.filter { !old.wires.contains($0) }, from: new)
        return result
    }
}
