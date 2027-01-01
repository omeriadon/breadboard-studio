import CircuitCore
import Foundation

// The schematic is edited as a changed copy of the sheet's document. Moving things changes only
// the schematic; adding, removing and joining change the circuit, so the breadboard follows.

extension SchematicSheet {
    public struct Edit: Sendable {
        public var document: CircuitDocument
        /// Why part of the edit could not be applied.
        public var message: String?
    }

    /// `document` with the positions this sheet shows written into it, so that later changes to
    /// the circuit place only what is new.
    public func pinning(_ document: CircuitDocument) -> CircuitDocument {
        let shown = Dictionary(self.document.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = document
        for index in result.components.indices where result.components[index].schematicPosition == nil {
            guard let part = shown[result.components[index].id] else { continue }
            result.components[index].schematicPosition = part.position
            result.components[index].schematicRotation = part.rotation
            result.components[index].schematicFlippedHorizontal = part.flippedHorizontal
            result.components[index].schematicFlippedVertical = part.flippedVertical
        }
        return result
    }

    /// `document` with every schematic position forgotten, ready to be laid out afresh.
    public static func arranged(_ document: CircuitDocument) -> CircuitDocument {
        var result = document
        for index in result.components.indices {
            result.components[index].schematicPosition = nil
            result.components[index].schematicRotation = nil
            result.components[index].schematicFlippedHorizontal = nil
            result.components[index].schematicFlippedVertical = nil
            result.components[index].schematicLabelOffset = nil
        }
        result.schematicPositions = [:]
        result.schematicRoutes = [:]
        return result
    }

    /// The stored document after `edited`, a changed copy of `document`.
    public func merging(_ edited: CircuitDocument, catalog: ComponentCatalog = .shared) -> Edit {
        let stored = pinning(source)
        var result = edited
        result.breadboards = stored.breadboards
            + edited.breadboards.filter { board in !stored.breadboards.contains { $0.id == board.id } }
        result.pcbBoards = stored.pcbBoards
        result.pcbTraces = stored.pcbTraces
        result.pcbVias = stored.pcbVias
        result.pcbFootprints = stored.pcbFootprints
        result.wireBuses = stored.wireBuses
        result.wires = stored.wires
        result.netLabels = stored.netLabels
        result.schematicPositions = stored.schematicPositions
        result.schematicRoutes = stored.schematicRoutes

        let partsMoved = mergeComponents(edited, stored: stored, into: &result)
        removeWires(toPartsMissingFrom: &result)
        mergeNotes(edited, into: &result)
        let restored = mergeNames(edited, into: &result)
        mergeWireDetails(edited, partsMoved: partsMoved, into: &result)

        var message: String?
        if changesConnections(restored) {
            message = reconnect(to: restored, in: &result, catalog: catalog)
        }
        return Edit(document: result, message: message)
    }

    // MARK: - Parts

    private func mergeComponents(
        _ edited: CircuitDocument, stored: CircuitDocument, into result: inout CircuitDocument
    ) -> Bool {
        let shown = Dictionary(document.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = Dictionary(stored.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var moved = false
        var parking = Self.parkingSpot(stored)

        result.components = edited.components.map { view in
            var component = view
            component.typeID = SchematicSymbols.baseTypeID(view.typeID)
            component.isSchematicSymbol = false
            guard let old = kept[view.id], let before = shown[view.id] else {
                // A new part: the schematic keeps the spot it was dropped on, the board gets a free one.
                component.schematicPosition = view.position
                component.schematicRotation = view.rotation
                component.schematicFlippedHorizontal = view.flippedHorizontal
                component.schematicFlippedVertical = view.flippedVertical
                component.position = parking
                component.labelOffset = nil
                parking.x += 10
                return component
            }
            component.typeID = old.typeID
            component.schematicPosition = old.schematicPosition
            component.schematicRotation = old.schematicRotation
            component.schematicFlippedHorizontal = old.schematicFlippedHorizontal
            component.schematicFlippedVertical = old.schematicFlippedVertical
            component.schematicLabelOffset = old.schematicLabelOffset
            component.position = old.position
            component.rotation = old.rotation
            component.flippedHorizontal = old.flippedHorizontal
            component.flippedVertical = old.flippedVertical
            component.labelOffset = old.labelOffset
            if view.position != before.position {
                component.schematicPosition = view.position
                moved = true
            }
            if view.rotation != before.rotation {
                component.schematicRotation = view.rotation
                moved = true
            }
            if view.flippedHorizontal != before.flippedHorizontal {
                component.schematicFlippedHorizontal = view.flippedHorizontal
                moved = true
            }
            if view.flippedVertical != before.flippedVertical {
                component.schematicFlippedVertical = view.flippedVertical
                moved = true
            }
            if view.labelOffset != before.labelOffset { component.schematicLabelOffset = view.labelOffset }
            return component
        }
        return moved || result.components.count != stored.components.count
    }

    /// A deleted part takes the stored wires on its pins with it. Connections that ran through
    /// it are made again between the remaining pins.
    private func removeWires(toPartsMissingFrom document: inout CircuitDocument) {
        let parts = Set(document.components.map(\.id))
        document.wires.removeAll { wire in
            [wire.start, wire.end].contains { endpoint in
                endpoint.componentID.map { !parts.contains($0) } ?? false
            }
        }
        document.pruneWireBuses()
    }

    /// Empty room under everything on the board.
    private static func parkingSpot(_ document: CircuitDocument) -> GridPoint {
        var left = 0, bottom = 0
        for board in document.breadboards {
            left = min(left, board.position.x)
            bottom = max(bottom, board.position.y + board.spec.gridSize.height)
        }
        for component in document.components {
            bottom = max(bottom, component.position.y + 4)
        }
        return GridPoint(x: left, y: bottom + 3)
    }

    // MARK: - Notes and names

    private func mergeNotes(_ edited: CircuitDocument, into result: inout CircuitDocument) {
        let shown = Dictionary(document.labels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = Dictionary(source.labels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        result.labels = edited.labels.map { view in
            var note = view
            if let old = kept[view.id], let before = shown[view.id] {
                note.position = old.position
                if view.position != before.position { result.schematicPositions[view.id.uuidString] = view.position }
            } else {
                result.schematicPositions[view.id.uuidString] = view.position
            }
            return note
        }
    }

    /// Carries moved, renamed, added and deleted names across. Returns `edited` with moved
    /// symbols back where their wires end, so that moving one does not read as disconnecting it.
    private func mergeNames(_ edited: CircuitDocument, into result: inout CircuitDocument) -> CircuitDocument {
        var restored = edited
        let shown = Dictionary(document.netLabels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let storedIDs = Set(source.netLabels.map(\.id))

        for index in restored.netLabels.indices {
            let label = restored.netLabels[index]
            guard let before = shown[label.id] else {
                // A name put down on the sheet is stored on the pin it sits on.
                if let pin = pin(at: label.position, in: edited) ?? pointNets[label.position].flatMap({ nets[$0].first }),
                   let spot = Self.position(of: pin, in: result) {
                    var added = label
                    added.position = spot
                    result.netLabels.append(added)
                }
                continue
            }
            if label.position != before.position, let pin = labelPins[label.id], let home = labelHomes[label.id] {
                result.schematicPositions["name.\(pin.key)"] = GridPoint(x: label.position.x - home.x, y: label.position.y - home.y)
                restored.netLabels[index].position = before.position
            }
            guard label.name != before.name || label.style != before.style else { continue }
            if let stored = result.netLabels.firstIndex(where: { $0.id == label.id }) {
                result.netLabels[stored].name = label.name
                result.netLabels[stored].style = label.style
                result.netLabels[stored].isGlobalPower = label.isGlobalPower
            } else if let pin = labelPins[label.id], let spot = Self.position(of: pin, in: result) {
                var added = label
                added.position = spot
                added.drawsAsFlag = false
                added.drawsAsSymbol = false
                added.pointsLeft = false
                result.netLabels.append(added)
            }
        }

        let remaining = Set(edited.netLabels.map(\.id))
        result.netLabels.removeAll { storedIDs.contains($0.id) && !remaining.contains($0.id) }
        return restored
    }

    private func pin(at point: GridPoint, in view: CircuitDocument) -> SchematicPin? {
        for component in view.components {
            for pin in view.descriptor(for: component.typeID)?.pins ?? [] where component.worldPosition(for: pin) == point {
                return SchematicPin(componentID: component.id, pinID: pin.id)
            }
        }
        return nil
    }

    private static func position(of pin: SchematicPin, in document: CircuitDocument) -> GridPoint? {
        document.worldPosition(for: pin.endpoint)
    }

    // MARK: - Wires

    private func mergeWireDetails(_ edited: CircuitDocument, partsMoved: Bool, into result: inout CircuitDocument) {
        let shown = Dictionary(document.wires.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for wire in edited.wires {
            guard let before = shown[wire.id] else { continue }
            if !partsMoved, wire.start == before.start, wire.end == before.end, wire.waypoints != before.waypoints,
               let key = routeKeys[wire.id] {
                result.schematicRoutes[key] = wire.waypoints
            }
            guard wire.color != before.color || wire.label != before.label, let net = wireNets[wire.id] else { continue }
            // The wire itself where it is also a stored one, otherwise the whole net.
            let targets = result.wires.contains { $0.id == wire.id } ? [wire.id] : storedWires[net] ?? []
            for index in result.wires.indices where targets.contains(result.wires[index].id) {
                if wire.color != before.color { result.wires[index].color = wire.color }
                if wire.label != before.label { result.wires[index].label = wire.label }
            }
        }
    }

    // MARK: - Connections

    private func changesConnections(_ edited: CircuitDocument) -> Bool {
        func wires(_ document: CircuitDocument) -> [UUID: [PinEndpoint]] {
            Dictionary(document.wires.map { ($0.id, [$0.start, $0.end]) }, uniquingKeysWith: { first, _ in first })
        }
        func names(_ document: CircuitDocument) -> [UUID: String] {
            Dictionary(document.netLabels.map {
                ($0.id, "\($0.netName ?? "") \($0.position.x) \($0.position.y)")
            }, uniquingKeysWith: { first, _ in first })
        }
        return wires(edited) != wires(document) || names(edited) != names(document)
            || edited.components.map(\.id) != document.components.map(\.id)
    }

    /// Makes `result` join the same pins as the edited sheet does.
    private func reconnect(
        to edited: CircuitDocument, in result: inout CircuitDocument, catalog: ComponentCatalog
    ) -> String? {
        let surviving = Set(result.components.map(\.id))

        // Deleting a part does not cut the other parts that were joined through it.
        var basis = edited
        let removed = document.components.filter { !surviving.contains($0.id) }
        if !removed.isEmpty {
            let gone = Set(removed.map(\.id))
            basis.components += removed
            let present = Set(basis.wires.map(\.id))
            basis.wires += document.wires.filter { wire in
                !present.contains(wire.id) && [wire.start, wire.end].contains { $0.componentID.map(gone.contains) ?? false }
            }
        }

        let target = Self.pinNets(basis, catalog: catalog)
        let pins = target.order.filter { surviving.contains($0.componentID) }
        var goal: [SchematicPin: Int] = [:]
        for pin in pins { goal[pin] = target.net[pin] }

        /// How many wanted nets have been run together.
        func mixing(_ document: CircuitDocument) -> Int {
            let actual = Self.pinNets(document, catalog: catalog).net
            var groups: [Int: Set<Int>] = [:]
            for pin in pins {
                if let net = actual[pin], let wanted = goal[pin] { groups[net, default: []].insert(wanted) }
            }
            return groups.values.reduce(0) { $0 + $1.count - 1 }
        }

        var message: String?
        if mixing(result) > 0 {
            let actual = Self.netlist(result, catalog: catalog)
            var mixed: [Int: Set<Int>] = [:]
            for pin in pins {
                if let net = actual.net(pin.componentID, pin.pinID), let wanted = goal[pin] { mixed[net, default: []].insert(wanted) }
            }
            let bad = Set(mixed.filter { $0.value.count > 1 }.keys)
            func isBad(_ point: GridPoint?) -> Bool {
                point.flatMap { actual.netOfKey[.point(scope: NetlistBuilder.rootScope, $0)] }.map(bad.contains) ?? false
            }
            // Take the joined nets apart, then put back everything that joins nothing it should not.
            let wires = result.wires.filter { isBad(result.worldPosition(for: $0.start)) }
            let names = result.netLabels.filter { isBad($0.position) }
            result.wires.removeAll { wire in wires.contains { $0.id == wire.id } }
            result.netLabels.removeAll { label in names.contains { $0.id == label.id } }
            var level = mixing(result)
            for label in names {
                result.netLabels.append(label)
                let now = mixing(result)
                if now > level { result.netLabels.removeLast() } else { level = now }
            }
            for wire in wires {
                result.wires.append(wire)
                let now = mixing(result)
                if now > level { result.wires.removeLast() } else { level = now }
            }
            if level > 0 {
                message = "Some pins share a breadboard strip. Move a part on the breadboard to separate them."
            }
        }

        var fresh = edited.wires.filter { wire in !document.wires.contains { $0.id == wire.id } }
        var groups: [Int: [SchematicPin]] = [:]
        var order: [Int] = []
        for pin in pins {
            guard let wanted = goal[pin] else { continue }
            if groups[wanted] == nil { order.append(wanted) }
            groups[wanted, default: []].append(pin)
        }
        var actual = Self.pinNets(result, catalog: catalog).net
        for wanted in order {
            let group = groups[wanted]!
            for pin in group.dropFirst() where actual[pin] != actual[group[0]] {
                guard let spot = Self.position(of: pin, in: result) else { continue }
                let joined = group.filter { actual[$0] == actual[group[0]] }
                guard let anchor = joined.min(by: {
                    (Self.position(of: $0, in: result)?.manhattanDistance(to: spot) ?? .max)
                        < (Self.position(of: $1, in: result)?.manhattanDistance(to: spot) ?? .max)
                }) else { continue }
                let template = fresh.isEmpty ? nil : fresh.removeFirst()
                result.wires.append(Wire(
                    id: template?.id ?? UUID(),
                    start: Self.freeEndpoint(beside: anchor, in: result),
                    end: Self.freeEndpoint(beside: pin, in: result),
                    color: template?.color ?? .green,
                    label: template?.label ?? ""
                ))
                actual = Self.pinNets(result, catalog: catalog).net
            }
        }
        return message
    }

    /// An empty hole in the strip a pin is plugged into, or the pin itself.
    private static func freeEndpoint(beside pin: SchematicPin, in document: CircuitDocument) -> PinEndpoint {
        guard let spot = position(of: pin, in: document) else { return pin.endpoint }
        var taken: Set<GridPoint> = []
        for component in document.components {
            for definition in document.descriptor(for: component.typeID)?.pins ?? [] {
                taken.insert(component.worldPosition(for: definition))
            }
        }
        for wire in document.wires {
            for end in [wire.start, wire.end] {
                if let point = document.worldPosition(for: end) { taken.insert(point) }
            }
        }
        for board in document.breadboards {
            guard let hole = board.hole(atWorldPoint: spot) else { continue }
            let free = board.spec.holes
                .filter { $0.stripID == hole.stripID && !taken.contains(board.worldPosition(for: $0)) }
                .min { board.worldPosition(for: $0).manhattanDistance(to: spot) < board.worldPosition(for: $1).manhattanDistance(to: spot) }
            if let free { return .breadboardHole(breadboardID: board.id, holeID: free.id) }
        }
        return pin.endpoint
    }

    private static func netlist(_ document: CircuitDocument, catalog: ComponentCatalog) -> Netlist {
        var builder = NetlistBuilder(document: document, catalog: catalog)
        return builder.build()
    }

    /// The net of every top-level pin, and the pins in document order.
    private static func pinNets(
        _ document: CircuitDocument, catalog: ComponentCatalog
    ) -> (net: [SchematicPin: Int], order: [SchematicPin]) {
        let netlist = netlist(document, catalog: catalog)
        var net: [SchematicPin: Int] = [:]
        var order: [SchematicPin] = []
        for component in document.components {
            for definition in document.descriptor(for: component.typeID, catalog: catalog)?.pins ?? [] {
                let pin = SchematicPin(componentID: component.id, pinID: definition.id)
                if let index = netlist.net(component.id, definition.id) {
                    net[pin] = index
                    order.append(pin)
                }
            }
        }
        return (net, order)
    }
}

private extension PinEndpoint {
    var componentID: UUID? {
        if case .componentPin(let id, _) = self { return id }
        return nil
    }
}
