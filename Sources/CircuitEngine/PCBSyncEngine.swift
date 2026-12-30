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

    /// Adds a board big enough for every part, centred on the schematic, to a document that
    /// has none. Unrouted footprints are laid out on it; routed ones stay where they are and
    /// the board is drawn around them. Returns false when there was nothing to do.
    @discardableResult
    public static func createBoard(document: inout CircuitDocument, catalog: ComponentCatalog = .shared) -> Bool {
        guard document.pcbBoards.isEmpty else { return false }
        var synced = document
        smartSync(document: &synced, catalog: catalog)
        let footprints = synced.pcbFootprints
        guard !footprints.isEmpty else { return false }

        let pitch = PCBGeometry.millimetresPerGridUnit
        // Room for the mounting holes and an edge to route along.
        let margin = 3
        func extent(_ points: [PCBPointMM]) -> (min: PCBPointMM, max: PCBPointMM) {
            (
                PCBPointMM(x: points.map(\.x).min() ?? 0, y: points.map(\.y).min() ?? 0),
                PCBPointMM(x: points.map(\.x).max() ?? 0, y: points.map(\.y).max() ?? 0)
            )
        }

        if !synced.pcbTraces.isEmpty || !synced.pcbVias.isEmpty {
            let all = extent(
                footprints.flatMap { $0.courtyard() }
                    + synced.pcbTraces.flatMap(\.pointsMM)
                    + synced.pcbVias.map { PCBPointMM($0.position) }
            )
            let origin = GridPoint(
                x: Int((all.min.x / pitch).rounded(.down)) - margin,
                y: Int((all.min.y / pitch).rounded(.down)) - margin
            )
            let board = PCBBoardInstance(label: "PCB1", position: origin, size: GridSize(
                width: Int((all.max.x / pitch).rounded(.up)) + margin - origin.x,
                height: Int((all.max.y / pitch).rounded(.up)) + margin - origin.y
            ))
            for index in synced.pcbFootprints.indices {
                synced.pcbFootprints[index].boardID = board.id
            }
            synced.pcbBoards = [board]
            document = synced
            return true
        }

        // Each footprint's size in grid units, largest first so they pack well.
        let sizes = footprints.map { footprint in
            let box = extent(footprint.courtyard())
            return (width: (box.max.x - box.min.x) / pitch, height: (box.max.y - box.min.y) / pitch)
        }
        let order = footprints.indices.sorted {
            (sizes[$0].width * sizes[$0].height, $1) > (sizes[$1].width * sizes[$1].height, $0)
        }
        let area = sizes.reduce(0) { $0 + ($1.width + 1) * ($1.height + 1) }
        let widest = sizes.map(\.width).max() ?? 0
        let tallest = sizes.map(\.height).max() ?? 0
        var width = Int(max((area * 2).squareRoot() * 1.3, widest).rounded(.up)) + margin * 2
        var height = Int(max((area * 2).squareRoot(), tallest).rounded(.up)) + margin * 2

        let positions = document.components.map(\.position)
        let centre = GridPoint(
            x: ((positions.map(\.x).min() ?? 0) + (positions.map(\.x).max() ?? 0)) / 2,
            y: ((positions.map(\.y).min() ?? 0) + (positions.map(\.y).max() ?? 0)) / 2
        )
        while true {
            let board = PCBBoardInstance(
                label: "PCB1",
                position: GridPoint(x: centre.x - width / 2, y: centre.y - height / 2),
                size: GridSize(width: width, height: height)
            )
            var placed: [PCBFootprintPlacement] = []
            var result = footprints
            var fits = true
            for index in order {
                var footprint = footprints[index]
                footprint.positionMM = PCBPointMM(x: 0, y: 0)
                autoPlace(&footprint, boards: [board], others: placed)
                let box = extent(footprint.courtyard())
                let start = PCBPointMM(board.position)
                let end = PCBPointMM(board.position + GridPoint(x: width, y: height))
                guard box.min.x >= start.x, box.min.y >= start.y, box.max.x <= end.x, box.max.y <= end.y else {
                    fits = false
                    break
                }
                placed.append(footprint)
                result[index] = footprint
            }
            if fits {
                synced.pcbBoards = [board]
                synced.pcbFootprints = result
                document = synced
                return true
            }
            width += width / 4 + 1
            height += height / 4 + 1
        }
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

    /// Puts a new footprint in the first free grid position on a board.
    private static func autoPlace(
        _ placement: inout PCBFootprintPlacement,
        boards: [PCBBoardInstance],
        others: [PCBFootprintPlacement]
    ) {
        func bounds(_ item: PCBFootprintPlacement) -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
            let points = item.courtyard()
            return (
                points.map(\.x).min() ?? 0, points.map(\.y).min() ?? 0,
                points.map(\.x).max() ?? 0, points.map(\.y).max() ?? 0
            )
        }
        let taken = others.map(bounds)
        let base = bounds(placement)
        func isFree(dx: Double, dy: Double) -> Bool {
            !taken.contains {
                base.minX + dx < $0.maxX && base.maxX + dx > $0.minX
                    && base.minY + dy < $0.maxY && base.maxY + dy > $0.minY
            }
        }
        let pitch = PCBGeometry.millimetresPerGridUnit
        for board in boards {
            let holes = board.mountingHolePositions.map { PCBPointMM($0) }
            for y in board.position.y...(board.position.y + max(board.size.height, 0)) {
                for x in board.position.x...(board.position.x + max(board.size.width, 0)) {
                    let dx = Double(x) * pitch
                    let dy = Double(y) * pitch
                    let origin = PCBPointMM(board.position)
                    let end = PCBPointMM(board.position + GridPoint(x: board.size.width, y: board.size.height))
                    guard base.minX + dx >= origin.x, base.minY + dy >= origin.y,
                          base.maxX + dx <= end.x, base.maxY + dy <= end.y,
                          isFree(dx: dx, dy: dy) else {
                        continue
                    }
                    let clearsHoles = holes.allSatisfy { hole in
                        hypot(
                            max(base.minX + dx - hole.x, 0, hole.x - base.maxX - dx),
                            max(base.minY + dy - hole.y, 0, hole.y - base.maxY - dy)
                        ) > PCBGeometry.mountingHoleDrillMM / 2
                    }
                    if clearsHoles {
                        placement.positionMM = PCBPointMM(x: dx, y: dy)
                        placement.boardID = board.id
                        return
                    }
                }
            }
        }
        // No room on any board: park it to the right, where the design rule check will flag it.
        let rightmost = (taken.map(\.maxX) + boards.map {
            PCBPointMM($0.position + GridPoint(x: $0.size.width, y: 0)).x
        }).max() ?? 0
        let x = ((rightmost - base.minX) / pitch).rounded(.up) + 1
        placement.positionMM = PCBPointMM(x: x * pitch, y: 0)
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
    /// Gets a board ready to look at: when nothing is placed yet, makes an outline big enough for
    /// the circuit (unless one exists) and places every footprint. Returns whether it changed anything.
    @discardableResult
    public static func prepareBoard(document: inout CircuitDocument, catalog: ComponentCatalog = .shared) -> Bool {
        // Hand-routed copper belongs to parts drawn straight on a board; placing footprints would strand it.
        guard document.pcbFootprints.isEmpty, document.pcbTraces.isEmpty else { return false }
        let planned = computeECO(document: document, catalog: catalog).compactMap(\.placement)
        guard !planned.isEmpty else { return false }
        if !document.pcbBoards.isEmpty {
            smartSync(document: &document, catalog: catalog)
            return true
        }

        let pitch = PCBGeometry.millimetresPerGridUnit
        let area = planned.reduce(0.0) { total, placement in
            let corners = placement.courtyard()
            let width = (corners.map(\.x).max() ?? 0) - (corners.map(\.x).min() ?? 0)
            let height = (corners.map(\.y).max() ?? 0) - (corners.map(\.y).min() ?? 0)
            return total + (width + pitch) * (height + pitch)
        }
        // Room to route between parts, then grown until everything lands on the board.
        var width = max(20, Int((area * 3.5).squareRoot() / pitch))
        var attempt = document
        for _ in 0..<8 {
            attempt = document
            let board = PCBBoardInstance(
                label: "PCB1",
                position: .zero,
                size: GridSize(width: width, height: max(14, width * 2 / 3))
            )
            attempt.pcbBoards = [board]
            smartSync(document: &attempt, catalog: catalog)
            let allFit = attempt.pcbFootprints.allSatisfy { placement in
                placement.courtyard().allSatisfy {
                    $0.x >= 0 && $0.y >= 0
                        && $0.x <= Double(board.size.width) * pitch && $0.y <= Double(board.size.height) * pitch
                }
            }
            if allFit { break }
            width += width / 3
        }
        document = attempt
        return true
    }
}
