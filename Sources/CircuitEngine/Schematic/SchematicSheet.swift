import CircuitCore
import Foundation

/// The schematic of a circuit: the same parts laid out by how they connect, with ordinary wires,
/// power symbols and net names. It is derived from the stored document and never saved itself.
///
/// Parts keep their IDs, and wires and names keep the ID of the stored item they stand for, so a
/// selection means the same thing in every view.
public struct SchematicSheet: Sendable {
    /// The stored document this sheet draws.
    public private(set) var source: CircuitDocument
    /// What the schematic view shows: no boards, parts at their schematic poses.
    public private(set) var document: CircuitDocument

    /// Pins of each net.
    public private(set) var nets: [[SchematicPin]] = []
    /// Net of every view wire.
    public private(set) var wireNets: [UUID: Int] = [:]
    /// The pins on each side of a view wire, and whether that side reaches a symbol.
    var wireSides: [UUID: WireSides] = [:]
    /// Names shown for a pin, by label ID.
    public private(set) var labelPins: [UUID: SchematicPin] = [:]
    /// Where each generated name sits when it has not been dragged.
    var labelHomes: [UUID: GridPoint] = [:]
    /// The net at each wire junction and name anchor.
    private(set) var pointNets: [GridPoint: Int] = [:]
    /// Stored wires of each net.
    public private(set) var storedWires: [Int: [UUID]] = [:]
    /// Stored pin-to-pin keys of each view wire, for keeping a dragged route.
    var routeKeys: [UUID: String] = [:]

    struct WireSides: Sendable {
        var startPins: [SchematicPin]
        var endPins: [SchematicPin]
        var startHasSymbol: Bool
    }

    public init(_ source: CircuitDocument, catalog: ComponentCatalog = .shared) {
        self.source = source
        document = source
        var builder = SchematicBuilder(source: source, catalog: catalog)
        builder.build(into: &self)
    }

    mutating func adopt(
        document: CircuitDocument, nets: [[SchematicPin]], wireNets: [UUID: Int], wireSides: [UUID: WireSides],
        labelPins: [UUID: SchematicPin], labelHomes: [UUID: GridPoint], pointNets: [GridPoint: Int],
        storedWires: [Int: [UUID]], routeKeys: [UUID: String]
    ) {
        self.document = document
        self.nets = nets
        self.wireNets = wireNets
        self.wireSides = wireSides
        self.labelPins = labelPins
        self.labelHomes = labelHomes
        self.pointNets = pointNets
        self.storedWires = storedWires
        self.routeKeys = routeKeys
    }

    /// This sheet for `updated`, reusing the layout when only values or wire colors changed.
    public func updated(to updated: CircuitDocument) -> SchematicSheet {
        if updated == source { return self }
        guard Self.hasSameDrawing(source, updated) else { return SchematicSheet(updated) }
        var sheet = self
        sheet.source = updated
        sheet.document.title = updated.title
        sheet.document.notes = updated.notes
        let parts = Dictionary(updated.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in sheet.document.components.indices {
            if let part = parts[sheet.document.components[index].id] {
                sheet.document.components[index].properties = part.properties
            }
        }
        return sheet
    }

    /// Whether two documents differ only in things that move no pin and join no net.
    private static func hasSameDrawing(_ a: CircuitDocument, _ b: CircuitDocument) -> Bool {
        func bare(_ document: CircuitDocument) -> CircuitDocument {
            var copy = document
            copy.title = ""
            copy.notes = ""
            copy.pcbBoards = []
            copy.pcbTraces = []
            copy.pcbVias = []
            copy.pcbFootprints = []
            for index in copy.components.indices {
                let properties = copy.components[index].properties
                // A supply's voltage names its rail.
                copy.components[index].properties = properties["voltage"].map { ["voltage": $0] } ?? [:]
            }
            return copy
        }
        return bare(a) == bare(b)
    }

    // MARK: - Mapping

    public func netIndex(of pin: SchematicPin) -> Int? {
        nets.firstIndex { $0.contains(pin) }
    }

    /// The net an endpoint of the stored document or of the sheet belongs to.
    private func net(of endpoint: PinEndpoint, in document: CircuitDocument) -> Int? {
        switch endpoint {
        case .componentPin(let component, let pin):
            return netIndex(of: SchematicPin(componentID: component, pinID: pin))
        case .gridJunction(let point) where document.breadboards.isEmpty && document.wires == self.document.wires:
            return pointNets[point]
        default:
            guard let point = document.worldPosition(for: endpoint) else { return nil }
            let builder = NetlistBuilder(document: document, catalog: .shared)
            var copy = builder
            let netlist = copy.build()
            guard let raw = netlist.netOfKey[.point(scope: NetlistBuilder.rootScope, point)]
                ?? Self.stripNet(at: point, document: document, netlist: netlist) else { return nil }
            return nets.firstIndex { pins in
                pins.contains { netlist.net($0.componentID, $0.pinID) == raw }
            }
        }
    }

    private static func stripNet(at point: GridPoint, document: CircuitDocument, netlist: Netlist) -> Int? {
        for board in document.breadboards {
            if let hole = board.hole(atWorldPoint: point) {
                return netlist.netOfKey[.strip(scope: NetlistBuilder.rootScope, breadboard: board.id, stripID: hole.stripID)]
            }
        }
        return nil
    }

    /// Where a stored probe or meter lead shows on the sheet.
    public func viewEndpoint(_ endpoint: PinEndpoint) -> PinEndpoint? {
        if case .componentPin = endpoint { return endpoint }
        return net(of: endpoint, in: source).flatMap { nets[$0].first }?.endpoint
    }

    /// The stored-document equivalent of a spot picked on the sheet.
    public func storedEndpoint(_ endpoint: PinEndpoint) -> PinEndpoint? {
        switch endpoint {
        case .componentPin: return endpoint
        case .gridJunction(let point): return pointNets[point].flatMap { nets[$0].first }?.endpoint
        case .breadboardHole: return nil
        }
    }

    public func storedQuantity(_ quantity: ProbeQuantity) -> ProbeQuantity {
        func node(_ node: ProbeNode) -> ProbeNode {
            switch node {
            case .endpoint(let endpoint):
                return .endpoint(storedEndpoint(endpoint) ?? endpoint)
            case .wire(let id):
                if source.wires.contains(where: { $0.id == id }) { return node }
                return wireNets[id].flatMap { nets[$0].first }.map { .endpoint($0.endpoint) } ?? node
            }
        }
        switch quantity {
        case .voltage(let a): return .voltage(node(a))
        case .differential(let a, let b): return .differential(plus: node(a), minus: node(b))
        case .current, .power: return quantity
        }
    }

    /// Where a stored scope quantity is measured on the sheet.
    public func drawnQuantity(_ quantity: ProbeQuantity) -> ProbeQuantity {
        func node(_ node: ProbeNode) -> ProbeNode {
            switch node {
            case .endpoint(let endpoint): .endpoint(viewEndpoint(endpoint) ?? endpoint)
            case .wire(let id): viewWireIDs([id]).first.map(ProbeNode.wire) ?? node
            }
        }
        switch quantity {
        case .voltage(let a): return .voltage(node(a))
        case .differential(let a, let b): return .differential(plus: node(a), minus: node(b))
        case .current, .power: return quantity
        }
    }

    /// The view wires standing for any of `ids`, stored or shown.
    public func viewWireIDs(_ ids: Set<UUID>) -> Set<UUID> {
        var result: Set<UUID> = []
        var wanted: Set<Int> = []
        for id in ids {
            if wireNets[id] != nil {
                result.insert(id)
            } else if let net = storedWires.first(where: { $0.value.contains(id) })?.key {
                wanted.insert(net)
            }
        }
        for (id, net) in wireNets where wanted.contains(net) { result.insert(id) }
        return result
    }

    /// The view wires of every net that has one of `pins`.
    public func viewWireIDs(touching pins: Set<SchematicPin>) -> Set<UUID> {
        let touched = Set(nets.indices.filter { nets[$0].contains(where: pins.contains) })
        return Set(wireNets.filter { touched.contains($0.value) }.keys)
    }

    public func pins(ofWire id: UUID) -> [SchematicPin] {
        wireNets[id].map { nets[$0] } ?? []
    }

    // MARK: - Readings

    /// The solver's readings laid over the sheet's wires and points.
    public func snapshot(_ stored: SimulationSnapshot) -> SimulationSnapshot {
        var result = stored
        var voltages: [Int: Double] = [:]
        for (index, pins) in nets.enumerated() {
            voltages[index] = pins.lazy.compactMap {
                stored.componentTelemetry[$0.componentID]?.pinVoltages[$0.pinID]
            }.first
        }

        result.nodeVoltages = [:]
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else { continue }
            for pin in descriptor.pins {
                if let volts = stored.componentTelemetry[component.id]?.pinVoltages[pin.id] {
                    result.nodeVoltages[component.worldPosition(for: pin)] = volts
                }
            }
        }
        for (point, net) in pointNets {
            if let volts = voltages[net] { result.nodeVoltages[point] = volts }
        }

        result.wireTelemetry = [:]
        result.wireCurrents = [:]
        for wire in document.wires {
            guard let net = wireNets[wire.id], let sides = wireSides[wire.id], let volts = voltages[net] else { continue }
            func injected(_ pins: [SchematicPin]) -> Double {
                pins.reduce(0) { $0 + (stored.pinCurrents[$1.componentID]?[$1.pinID] ?? 0) }
            }
            // A side that ends at a supply or ground symbol closes the loop through it.
            let current = sides.startHasSymbol ? -injected(sides.endPins) : injected(sides.startPins)
            result.wireTelemetry[wire.id] = WireTelemetry(voltage: volts, current: current)
            result.wireCurrents[wire.id] = current
        }
        return result
    }
}

extension SchematicSheet {
    /// A net of the stored document, naming the sheet's wires in place of the board's.
    public func drawn(_ net: ElectricalNet) -> ElectricalNet {
        let pins = Set(net.pins.map { SchematicPin(componentID: $0.componentID, pinID: $0.pinID) })
        return ElectricalNet(
            id: net.id, name: net.name, pinCount: net.pinCount, voltage: net.voltage,
            wireIDs: viewWireIDs(touching: pins), strips: [:], pins: net.pins
        )
    }

    public func drawn(_ highlight: CrossProbeHighlight) -> CrossProbeHighlight {
        var result = highlight
        let pins = Set(highlight.pins.map { SchematicPin(componentID: $0.componentID, pinID: $0.pinID) })
        result.wireIDs = viewWireIDs(highlight.wireIDs).union(viewWireIDs(touching: pins))
        return result
    }
}
