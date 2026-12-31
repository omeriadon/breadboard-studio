import CircuitCore
import Foundation

/// A pad of one part, named for reports.
public struct RatsnestPad: Hashable, Sendable {
    public var componentID: UUID
    public var reference: String
    public var pinLabel: String
    public var padNumber: String
    public var positionMM: PCBPointMM
}

/// A connection the netlist requires and the copper does not yet make.
public struct RatsnestAirwire: Hashable, Sendable {
    public var netName: String
    public var boardID: UUID?
    public var from: RatsnestPad
    public var to: RatsnestPad

    public var lengthMM: Double {
        from.positionMM.distance(to: to.positionMM)
    }
}

public struct RatsnestReport: Hashable, Sendable {
    public var airwires: [RatsnestAirwire]
    public var connectionCount: Int
    public var unroutedNetCount: Int
    /// 100 when there is nothing left to route.
    public var completionPercentage: Double
}

public enum ECOChangeKind: String, CaseIterable, Sendable {
    case removeFootprint
    case updateFootprint
    case addFootprint
    case updateValue
    case netChanged
}

/// One difference between the schematic and the board.
public struct ECOChange: Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: ECOChangeKind
    public var componentID: UUID
    public var reference: String
    public var oldValue: String
    public var newValue: String
    public var placementID: UUID?
    public var padNumber: String?
    /// The component pin whose net changes, for `netChanged`.
    public var pinID: String?
    /// The footprint to place, for `addFootprint`.
    public var placement: PCBFootprintPlacement?

    public var summary: String {
        switch kind {
        case .addFootprint: return "Add \(reference) as \(newValue)"
        case .removeFootprint: return "Remove \(reference) (\(oldValue))"
        case .updateValue: return "Change \(reference) from \(oldValue) to \(newValue)"
        case .updateFootprint: return "Change \(reference) footprint from \(oldValue) to \(newValue)"
        case .netChanged:
            return "Move \(reference) pad \(padNumber ?? "?") from \(oldValue.isEmpty ? "no net" : oldValue) to \(newValue.isEmpty ? "no net" : newValue)"
        }
    }
}

/// Keeps the board layout in step with the schematic, and finds what is left to route.
public enum PCBSyncEngine {
    // MARK: - Logical nets

    private struct PinKey: Hashable {
        var componentID: UUID
        var pinID: String
    }

    struct LogicalNets {
        /// Net number of each component pin.
        var netOfPin: [UUID: [String: Int]] = [:]
        /// Names of nets that join two or more parts' pins, plus ground.
        var names: [Int: String] = [:]

        func name(_ componentID: UUID, _ pinID: String?) -> String {
            guard let pinID, let net = netOfPin[componentID]?[pinID] else {
                return ""
            }
            return names[net] ?? ""
        }
    }

    static func logicalNets(document: CircuitDocument, catalog: ComponentCatalog) -> LogicalNets {
        var builder = NetlistBuilder(document: document, catalog: catalog)
        let netlist = builder.build()
        var result = LogicalNets()
        var members: [Int: [String]] = [:]
        for component in document.components where component.typeID != "ground" {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else {
                continue
            }
            for pin in descriptor.pins {
                guard let net = netlist.net(component.id, pin.id) else {
                    continue
                }
                result.netOfPin[component.id, default: [:]][pin.id] = net
                members[net, default: []].append("\(component.label)-\(pin.label)")
            }
        }
        var used: Set<String> = ["GND"]
        let ordered = members
            .map { (net: $0.key, first: $0.value.min() ?? "", count: $0.value.count) }
            .sorted { ($0.first, $0.net) < ($1.first, $1.net) }
        for entry in ordered {
            if entry.net == netlist.groundNet {
                result.names[entry.net] = "GND"
            } else if entry.count > 1 {
                var name = "Net-(\(entry.first))"
                var suffix = 2
                while !used.insert(name).inserted {
                    name = "Net-(\(entry.first))#\(suffix)"
                    suffix += 1
                }
                result.names[entry.net] = name
            }
        }
        return result
    }

    // MARK: - ECO

    /// The changes that would bring the board in line with the schematic.
    public static func computeECO(document: CircuitDocument, catalog: ComponentCatalog = .shared) -> [ECOChange] {
        let nets = logicalNets(document: document, catalog: catalog)
        var changes: [ECOChange] = []
        var placements: [UUID: PCBFootprintPlacement] = [:]
        var planned = document.pcbFootprints

        func remove(_ placement: PCBFootprintPlacement) {
            changes.append(ECOChange(
                id: "remove:\(placement.id)",
                kind: .removeFootprint,
                componentID: placement.componentID,
                reference: placement.reference,
                oldValue: placement.footprintID,
                newValue: "",
                placementID: placement.id
            ))
        }

        var parts: [(component: ComponentInstance, descriptor: ComponentDescriptor, footprintID: String)] = []
        for component in document.components where component.typeID != "ground" {
            if let descriptor = document.descriptor(for: component.typeID, catalog: catalog),
               let footprintID = PCBFootprintLibrary.footprintID(for: component, descriptor: descriptor) {
                parts.append((component, descriptor, footprintID))
            }
        }
        let partIDs = Set(parts.map(\.component.id))
        for placement in document.pcbFootprints {
            if partIDs.contains(placement.componentID), placements[placement.componentID] == nil {
                placements[placement.componentID] = placement
            } else {
                remove(placement)
            }
        }

        for (component, descriptor, footprintID) in parts {
            let value = valueText(component, descriptor)
            var pads = PCBFootprintLibrary.pads(footprintID: footprintID, descriptor: descriptor)
            for index in pads.indices {
                pads[index].netName = nets.name(component.id, pads[index].pinID)
            }
            guard let placement = placements[component.id] else {
                var added = PCBFootprintPlacement(
                    id: component.id,
                    componentID: component.id,
                    footprintID: footprintID,
                    positionMM: PCBPointMM(x: 0, y: 0),
                    pads: pads,
                    reference: component.label,
                    value: value
                )
                autoPlace(&added, boards: document.pcbBoards, others: planned)
                planned.append(added)
                changes.append(ECOChange(
                    id: "add:\(component.id)",
                    kind: .addFootprint,
                    componentID: component.id,
                    reference: component.label,
                    oldValue: "",
                    newValue: footprintID,
                    placementID: added.id,
                    placement: added
                ))
                continue
            }
            func change(_ kind: ECOChangeKind, _ key: String, _ old: String, _ new: String, pad: String? = nil, pin: String? = nil) {
                changes.append(ECOChange(
                    id: "\(key):\(placement.id)",
                    kind: kind,
                    componentID: component.id,
                    reference: component.label,
                    oldValue: old,
                    newValue: new,
                    placementID: placement.id,
                    padNumber: pad,
                    pinID: pin
                ))
            }
            if placement.value != value || placement.reference != component.label {
                let old = placement.reference == component.label ? placement.value : "\(placement.reference) \(placement.value)"
                change(.updateValue, "value", old, value)
            }
            if placement.footprintID != footprintID {
                change(.updateFootprint, "footprint", placement.footprintID, footprintID)
            }
            // Nets are compared by pin, so a pending footprint change does not hide them.
            var seen: Set<String> = []
            for pad in placement.pads {
                guard let pinID = pad.pinID, seen.insert(pinID).inserted else {
                    continue
                }
                let wanted = nets.name(component.id, pinID)
                if pad.netName != wanted {
                    change(.netChanged, "net:\(pad.number)", pad.netName, wanted, pad: pad.number, pin: pinID)
                }
            }
        }
        return changes
    }

    /// Applies the chosen changes. Leaving a change out discards it for now.
    public static func applyECO(
        _ changes: [ECOChange],
        to document: inout CircuitDocument,
        catalog: ComponentCatalog = .shared
    ) {
        var renames: [String: Set<String>] = [:]
        for change in changes.sorted(by: { order($0.kind) < order($1.kind) }) {
            if change.kind == .addFootprint {
                if let placement = change.placement,
                   !document.pcbFootprints.contains(where: { $0.componentID == change.componentID }) {
                    document.pcbFootprints.append(placement)
                }
                continue
            }
            guard let index = document.pcbFootprints.firstIndex(where: { $0.id == change.placementID }) else {
                continue
            }
            switch change.kind {
            case .addFootprint:
                break
            case .removeFootprint:
                document.pcbFootprints.remove(at: index)
            case .updateValue:
                document.pcbFootprints[index].value = change.newValue
                document.pcbFootprints[index].reference = change.reference
            case .updateFootprint:
                guard let component = document.component(id: change.componentID),
                      let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else {
                    continue
                }
                let old = document.pcbFootprints[index].pads
                var pads = PCBFootprintLibrary.pads(footprintID: change.newValue, descriptor: descriptor)
                for padIndex in pads.indices {
                    pads[padIndex].netName = old.first { $0.pinID == pads[padIndex].pinID }?.netName ?? ""
                }
                document.pcbFootprints[index].footprintID = change.newValue
                document.pcbFootprints[index].pads = pads
            case .netChanged:
                // Pad numbers may differ after a footprint change, so match by pin.
                for padIndex in document.pcbFootprints[index].pads.indices
                where document.pcbFootprints[index].pads[padIndex].pinID == change.pinID {
                    document.pcbFootprints[index].pads[padIndex].netName = change.newValue
                }
                if !change.oldValue.isEmpty {
                    renames[change.oldValue, default: []].insert(change.newValue)
                }
            }
        }

        // Carry traces over when a net was simply renamed.
        let remaining = Set(document.pcbFootprints.flatMap { $0.pads.map(\.netName) })
        for index in document.pcbTraces.indices {
            let name = document.pcbTraces[index].netName
            if let targets = renames[name], targets.count == 1, let target = targets.first,
               !target.isEmpty, !remaining.contains(name) {
                document.pcbTraces[index].netName = target
            }
        }
    }

    /// Computes and applies every change.
    @discardableResult
    public static func smartSync(document: inout CircuitDocument, catalog: ComponentCatalog = .shared) -> [ECOChange] {
        let changes = computeECO(document: document, catalog: catalog)
        applyECO(changes, to: &document, catalog: catalog)
        return changes
    }

    // MARK: - First board

    /// Adds a board sized to the parts, centred on the schematic, to a document that has none.
    /// Unrouted footprints are arranged on it; routed ones stay where they are and the board is
    /// drawn around them. Returns false when there was nothing to do.
    @discardableResult
    public static func createBoard(document: inout CircuitDocument, catalog: ComponentCatalog = .shared) -> Bool {
        guard document.pcbBoards.isEmpty else { return false }
        var synced = document
        smartSync(document: &synced, catalog: catalog)
        guard !synced.pcbFootprints.isEmpty else { return false }

        let routed = !synced.pcbTraces.isEmpty || !synced.pcbVias.isEmpty
        if !routed {
            synced.pcbFootprints = PCBAutoPlacer.arrange(synced.pcbFootprints)
        }
        guard var outline = PCBAutoPlacer.outline(
            around: synced.pcbFootprints, traces: synced.pcbTraces, vias: synced.pcbVias
        ) else { return false }

        if !routed {
            let positions = document.components.map(\.position)
            let centre = GridPoint(
                x: ((positions.map(\.x).min() ?? 0) + (positions.map(\.x).max() ?? 0)) / 2,
                y: ((positions.map(\.y).min() ?? 0) + (positions.map(\.y).max() ?? 0)) / 2
            )
            let origin = GridPoint(x: centre.x - outline.size.width / 2, y: centre.y - outline.size.height / 2)
            shift(&synced.pcbFootprints, by: GridPoint(x: origin.x - outline.position.x, y: origin.y - outline.position.y))
            outline.position = origin
        }
        let board = PCBBoardInstance(label: "PCB1", position: outline.position, size: outline.size)
        for index in synced.pcbFootprints.indices {
            synced.pcbFootprints[index].boardID = board.id
        }
        synced.pcbBoards = [board]
        document = synced
        return true
    }

    private static func shift(_ footprints: inout [PCBFootprintPlacement], by offset: GridPoint) {
        let delta = PCBPointMM(offset)
        for index in footprints.indices {
            footprints[index].positionMM.x += delta.x
            footprints[index].positionMM.y += delta.y
        }
    }

    // MARK: - Arranging

    /// Lays all the parts out again and fits the board to them. Tracks and vias are removed,
    /// since they would no longer meet their pads, so ask before calling this on a routed board.
    @discardableResult
    public static func arrangeParts(document: inout CircuitDocument) -> Bool {
        guard !document.pcbFootprints.isEmpty else { return false }
        var footprints = PCBAutoPlacer.arrange(document.pcbFootprints)
        guard let outline = PCBAutoPlacer.outline(around: footprints) else { return false }
        var board = document.pcbBoards.first ?? PCBBoardInstance(label: "PCB1", position: .zero, size: outline.size)
        board.size = outline.size
        shift(&footprints, by: GridPoint(
            x: board.position.x - outline.position.x, y: board.position.y - outline.position.y
        ))
        for index in footprints.indices {
            footprints[index].boardID = board.id
        }
        document.pcbBoards = [board]
        document.pcbFootprints = footprints
        document.pcbTraces = []
        document.pcbVias = []
        return true
    }

    /// Shrinks or grows a single board's outline around what is on it. Nothing on it moves.
    @discardableResult
    public static func fitBoard(document: inout CircuitDocument) -> Bool {
        guard document.pcbBoards.count == 1,
              let outline = PCBAutoPlacer.outline(
                around: document.pcbFootprints, traces: document.pcbTraces, vias: document.pcbVias
              ),
              outline.position != document.pcbBoards[0].position || outline.size != document.pcbBoards[0].size else {
            return false
        }
        document.pcbBoards[0].position = outline.position
        document.pcbBoards[0].size = outline.size
        return true
    }

    private static func order(_ kind: ECOChangeKind) -> Int {
        ECOChangeKind.allCases.firstIndex(of: kind) ?? 0
    }

    private static func valueText(_ component: ComponentInstance, _ descriptor: ComponentDescriptor) -> String {
        let units = [("resistance", "Ω"), ("capacitance", "F"), ("inductance", "H"), ("voltage", "V")]
        for (key, unit) in units {
            let fallback = descriptor.properties.first { $0.key == key }?.defaultValue.doubleValue
            if let value = component.properties[key]?.doubleValue ?? fallback {
                return EngineeringFormatter.format(value, unit: unit)
            }
        }
        return descriptor.displayName
    }

    /// Puts a new footprint in a free spot on a board, near what it connects to.
    private static func autoPlace(
        _ placement: inout PCBFootprintPlacement,
        boards: [PCBBoardInstance],
        others: [PCBFootprintPlacement]
    ) {
        if let spot = PCBAutoPlacer.position(for: placement, among: others, boards: boards) {
            placement.positionMM = spot.position
            placement.boardID = spot.boardID
            return
        }
        // No room on any board: park it to the right, where the design rule check will flag it.
        let rightmost = (others.flatMap { $0.courtyard() }.map(\.x) + boards.map {
            PCBPointMM($0.position + GridPoint(x: $0.size.width, y: 0)).x
        }).max() ?? 0
        let pitch = PCBGeometry.millimetresPerGridUnit
        let left = placement.courtyard().map(\.x).min() ?? 0
        let x = ((rightmost - left) / pitch).rounded(.up) + 1
        placement.positionMM = PCBPointMM(x: x * pitch, y: placement.positionMM.y)
        placement.boardID = boards.first?.id
    }

    // MARK: - Ratsnest

    public static func computeRatsnest(document: CircuitDocument, catalog: ComponentCatalog = .shared) -> [RatsnestAirwire] {
        ratsnestReport(document: document, catalog: catalog).airwires
    }

    /// Minimum spanning tree airwires between pads of one net that copper does not join.
    public static func ratsnestReport(document: CircuitDocument, catalog: ComponentCatalog = .shared) -> RatsnestReport {
        let model = PCBCopperModel(document: document, catalog: catalog)
        let nets = logicalNets(document: document, catalog: catalog)
        let pads = model.pads
        let traces = document.pcbTraces.filter { !$0.points.isEmpty }

        var sets = UnionFind()
        let padSets = pads.map { _ in sets.makeSet() }
        var items: [(shape: PCBShape, layers: [PCBCopperLayer], set: Int)] = pads.indices.map {
            (pads[$0].copper, pads[$0].layers, padSets[$0])
        }
        // A part joins its own pads that carry the same pin.
        var firstOfPin: [PinKey: Int] = [:]
        for (index, pad) in pads.enumerated() {
            guard let pinID = pad.pinID else {
                continue
            }
            let key = PinKey(componentID: pad.componentID, pinID: pinID)
            if let first = firstOfPin[key] {
                sets.union(padSets[first], padSets[index])
            } else {
                firstOfPin[key] = index
            }
        }
        for trace in traces {
            let set = sets.makeSet()
            let points = trace.pointsMM
            let segments = points.count == 1 ? [(points[0], points[0])] : Array(zip(points, points.dropFirst()))
            items += segments.map { (.capsule($0.0, $0.1, radius: trace.widthMM / 2), [trace.layer], set) }
        }
        for via in document.pcbVias {
            items.append((.circle(PCBPointMM(via.position), diameter: via.outerDiameterMM), PCBCopperLayer.allCases, sets.makeSet()))
        }
        for i in items.indices {
            for j in items.indices where j > i {
                if items[i].layers.contains(where: items[j].layers.contains), items[i].shape.gap(to: items[j].shape) < 1e-6 {
                    sets.union(items[i].set, items[j].set)
                }
            }
        }

        struct Group: Hashable {
            var net: Int
            var boardID: UUID?
        }
        var members: [Group: [Int]] = [:]
        for (index, pad) in pads.enumerated() {
            guard let pinID = pad.pinID, let net = nets.netOfPin[pad.componentID]?[pinID], nets.names[net] != nil else {
                continue
            }
            members[Group(net: net, boardID: pad.boardID), default: []].append(index)
        }

        var airwires: [RatsnestAirwire] = []
        var connections = 0
        var unroutedNets: Set<Int> = []
        let groups = members.keys.sorted {
            (nets.names[$0.net] ?? "", $0.boardID?.uuidString ?? "") < (nets.names[$1.net] ?? "", $1.boardID?.uuidString ?? "")
        }
        for group in groups {
            let indices = members[group] ?? []
            let pins = Set(indices.map { PinKey(componentID: pads[$0].componentID, pinID: pads[$0].pinID ?? "") })
            connections += max(pins.count - 1, 0)

            var candidates: [(length: Double, a: Int, b: Int)] = []
            for (position, a) in indices.enumerated() {
                for b in indices.dropFirst(position + 1) where sets.find(padSets[a]) != sets.find(padSets[b]) {
                    candidates.append((pads[a].center.distance(to: pads[b].center), a, b))
                }
            }
            candidates.sort { ($0.length, $0.a, $0.b) < ($1.length, $1.a, $1.b) }
            var tree = sets
            for candidate in candidates where tree.union(padSets[candidate.a], padSets[candidate.b]) {
                func end(_ index: Int) -> RatsnestPad {
                    let pad = pads[index]
                    return RatsnestPad(
                        componentID: pad.componentID,
                        reference: pad.reference,
                        pinLabel: pad.pinLabel,
                        padNumber: pad.number,
                        positionMM: pad.center
                    )
                }
                airwires.append(RatsnestAirwire(
                    netName: nets.names[group.net] ?? "",
                    boardID: group.boardID,
                    from: end(candidate.a),
                    to: end(candidate.b)
                ))
                unroutedNets.insert(group.net)
            }
        }
        let routed = max(connections - airwires.count, 0)
        return RatsnestReport(
            airwires: airwires,
            connectionCount: connections,
            unroutedNetCount: unroutedNets.count,
            completionPercentage: connections == 0 ? 100 : 100 * Double(routed) / Double(connections)
        )
    }
}

extension PCBSyncEngine {
    /// Gets a board ready to look at: when nothing is placed yet, arranges every footprint and,
    /// unless an outline exists, draws one to fit them. Returns whether it changed anything.
    @discardableResult
    public static func prepareBoard(document: inout CircuitDocument, catalog: ComponentCatalog = .shared) -> Bool {
        // Hand-routed copper belongs to parts drawn straight on a board; placing footprints would strand it.
        guard document.pcbFootprints.isEmpty, document.pcbTraces.isEmpty else { return false }
        guard computeECO(document: document, catalog: catalog).contains(where: { $0.kind == .addFootprint }) else {
            return false
        }
        if !document.pcbBoards.isEmpty {
            smartSync(document: &document, catalog: catalog)
            return true
        }

        var synced = document
        smartSync(document: &synced, catalog: catalog)
        synced.pcbFootprints = PCBAutoPlacer.arrange(synced.pcbFootprints)
        guard let outline = PCBAutoPlacer.outline(around: synced.pcbFootprints) else { return false }
        let board = PCBBoardInstance(label: "PCB1", position: .zero, size: outline.size)
        shift(&synced.pcbFootprints, by: GridPoint(x: -outline.position.x, y: -outline.position.y))
        for index in synced.pcbFootprints.indices {
            synced.pcbFootprints[index].boardID = board.id
        }
        synced.pcbBoards = [board]
        document = synced
        return true
    }
}
