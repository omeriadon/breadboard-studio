import Foundation
import CircuitCore

/// A vertex in the connectivity graph. `scope` separates the coordinate space of each subcircuit instance.
enum NodeKey: Hashable {
    case pin(UUID, String)
    case strip(scope: UUID, breadboard: UUID, stripID: String)
    case point(scope: UUID, GridPoint)
    case netName(String)
    case ground
}

/// A component after subcircuit flattening.
struct FlatComponent {
    var instance: ComponentInstance
    var descriptor: ComponentDescriptor
    /// The top-level component this one belongs to (itself unless it lives inside a custom IC).
    var ownerID: UUID
}

struct Netlist {
    var components: [FlatComponent] = []
    /// Top-level custom IC instances, for aggregated telemetry.
    var subcircuitInstances: [(instance: ComponentInstance, descriptor: ComponentDescriptor)] = []
    var netOfKey: [NodeKey: Int] = [:]
    var netCount = 0
    var groundNet: Int?
    /// Ideal connections (copper, overlaps, internal board links).
    var links: [(NodeKey, NodeKey)] = []
    /// Top-level user wires.
    var wires: [(id: UUID, start: NodeKey, end: NodeKey)] = []
    var diagnostics: [SimulationDiagnostic] = []

    func net(_ componentID: UUID, _ pinID: String) -> Int? {
        netOfKey[.pin(componentID, pinID)]
    }
}

struct UnionFind {
    private var parent: [Int] = []

    mutating func reset(count: Int) {
        if parent.count == count {
            for i in 0..<count {
                parent[i] = i
            }
        } else {
            parent.removeAll(keepingCapacity: true)
            parent.reserveCapacity(count)
            for i in 0..<count {
                parent.append(i)
            }
        }
    }

    mutating func makeSet() -> Int {
        parent.append(parent.count)
        return parent.count - 1
    }

    mutating func find(_ i: Int) -> Int {
        var i = i
        while parent[i] != i {
            parent[i] = parent[parent[i]]
            i = parent[i]
        }
        return i
    }

    /// Returns `true` if the two sets were previously separate.
    @discardableResult
    mutating func union(_ a: Int, _ b: Int) -> Bool {
        let ra = find(a), rb = find(b)
        if ra == rb { return false }
        parent[rb] = ra
        return true
    }
}

/// Extracts electrical nets from a document: wires, breadboard strips, pin insertion/overlap and custom ICs.
struct NetlistBuilder {
    static let rootScope = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    private let document: CircuitDocument
    private let catalog: ComponentCatalog
    private var netlist = Netlist()
    private var keys: [NodeKey] = []
    private var indexOfKey: [NodeKey: Int] = [:]
    private var sets = UnionFind()

    init(document: CircuitDocument, catalog: ComponentCatalog) {
        self.document = document
        self.catalog = catalog
    }

    mutating func build() -> Netlist {
        expand(
            components: document.components,
            wires: document.wires,
            breadboards: document.breadboards,
            scope: Self.rootScope,
            ownerID: nil,
            typeStack: []
        )

        joinNetLabels()

        var netOfRoot: [Int: Int] = [:]
        for (index, key) in keys.enumerated() {
            let root = sets.find(index)
            let net = netOfRoot[root] ?? netOfRoot.count
            netOfRoot[root] = net
            netlist.netOfKey[key] = net
        }
        netlist.netCount = netOfRoot.count
        netlist.groundNet = netlist.netOfKey[.ground]
        return netlist
    }

    /// Net labels join whatever sits at their position to every other label of the same name.
    private mutating func joinNetLabels() {
        for label in document.netLabels {
            guard let name = label.netName else {
                continue
            }
            let point = pointKey(label.position, scope: Self.rootScope, breadboards: document.breadboards)
            link(point, label.isGround ? .ground : .netName(name))
        }
    }

    private mutating func index(of key: NodeKey) -> Int {
        if let existing = indexOfKey[key] { return existing }
        let new = sets.makeSet()
        indexOfKey[key] = new
        keys.append(key)
        return new
    }

    private mutating func link(_ a: NodeKey, _ b: NodeKey) {
        let ia = index(of: a), ib = index(of: b)
        sets.union(ia, ib)
        netlist.links.append((a, b))
    }

    /// Registers a world point, connecting it to any breadboard strip underneath.
    private mutating func pointKey(_ point: GridPoint, scope: UUID, breadboards: [BreadboardInstance]) -> NodeKey {
        let key = NodeKey.point(scope: scope, point)
        guard indexOfKey[key] == nil else { return key }
        _ = index(of: key)
        for board in breadboards {
            if let hole = board.hole(atWorldPoint: point) {
                link(key, .strip(scope: scope, breadboard: board.id, stripID: hole.stripID))
            }
        }
        return key
    }

    private mutating func expand(
        components: [ComponentInstance],
        wires: [Wire],
        breadboards: [BreadboardInstance],
        scope: UUID,
        ownerID: UUID?,
        typeStack: [String]
    ) {
        let isRoot = ownerID == nil
        // Internal component ID -> flattened (per IC instance) ID.
        var flatIDs: [UUID: UUID] = [:]

        for component in components {
            let flatID = isRoot ? component.id : Self.derivedID(scope, component.id)
            flatIDs[component.id] = flatID
            var flat = component
            flat.id = flatID
            let owner = ownerID ?? component.id

            let builtIn = catalog.descriptor(for: component.typeID) ?? SPICEPrimitives.descriptor(for: component.typeID)
            let subcircuit = builtIn == nil ? document.subcircuit(typeID: component.typeID) : nil
            let designed = builtIn == nil && subcircuit == nil ? document.descriptor(for: component.typeID, catalog: catalog) : nil
            guard let descriptor = builtIn ?? subcircuit?.makeDescriptor() ?? designed else {
                netlist.diagnostics.append(.make(.error, "\(component.label): unknown component type “\(component.typeID)”.", owner))
                continue
            }

            for pin in descriptor.pins {
                let point = pointKey(component.worldPosition(for: pin), scope: scope, breadboards: breadboards)
                link(.pin(flatID, pin.id), point)
            }

            if let subcircuit {
                if isRoot { netlist.subcircuitInstances.append((component, descriptor)) }
                if typeStack.contains(subcircuit.typeID) {
                    netlist.diagnostics.append(.make(.error, "\(component.label): custom IC “\(subcircuit.name)” contains itself.", owner))
                    continue
                }
                expand(
                    components: subcircuit.components,
                    wires: subcircuit.wires,
                    breadboards: subcircuit.breadboards,
                    scope: flatID,
                    ownerID: owner,
                    typeStack: typeStack + [subcircuit.typeID]
                )
                for mapping in subcircuit.pinMappings {
                    let internalID = Self.derivedID(flatID, mapping.internalComponentID)
                    link(.pin(flatID, mapping.externalPinID), .pin(internalID, mapping.internalPinID))
                }
            } else {
                netlist.components.append(FlatComponent(instance: flat, descriptor: descriptor, ownerID: owner))
                addInternalLinks(flatID: flatID, descriptor: descriptor)
            }
        }

        for wire in wires {
            guard let start = key(for: wire.start, scope: scope, breadboards: breadboards, flatIDs: flatIDs),
                  let end = key(for: wire.end, scope: scope, breadboards: breadboards, flatIDs: flatIDs) else {
                continue
            }
            if isRoot {
                sets.union(index(of: start), index(of: end))
                netlist.wires.append((wire.id, start, end))
            } else {
                link(start, end)
            }
        }
    }

    /// Ground symbols share one global net; boards share their own GND / 3V3 / 5V pins.
    private mutating func addInternalLinks(flatID: UUID, descriptor: ComponentDescriptor) {
        let model = descriptor.simulationModelID
        if model == "ground" {
            for pin in descriptor.pins {
                link(.pin(flatID, pin.id), .ground)
            }
        }
        for group in SimulationStampRegistry.shared.model(for: model)?.internalPinGroups(descriptor) ?? [] {
            guard let first = group.first else { continue }
            for other in group.dropFirst() {
                link(.pin(flatID, first), .pin(flatID, other))
            }
        }
    }

    private mutating func key(
        for endpoint: PinEndpoint,
        scope: UUID,
        breadboards: [BreadboardInstance],
        flatIDs: [UUID: UUID]
    ) -> NodeKey? {
        switch endpoint {
        case .componentPin(let componentID, let pinID):
            guard let flatID = flatIDs[componentID] else { return nil }
            let key = NodeKey.pin(flatID, pinID)
            return indexOfKey[key] == nil ? nil : key
        case .breadboardHole(let breadboardID, let holeID):
            guard let board = breadboards.first(where: { $0.id == breadboardID }),
                  let hole = board.spec.holeByID[holeID] else { return nil }
            let key = NodeKey.strip(scope: scope, breadboard: breadboardID, stripID: hole.stripID)
            _ = index(of: key)
            return key
        case .gridJunction(let point):
            return pointKey(point, scope: scope, breadboards: breadboards)
        }
    }

    /// Deterministic ID so each custom IC instance keeps its own simulation state across steps.
    static func derivedID(_ a: UUID, _ b: UUID) -> UUID {
        let bytes = withUnsafeBytes(of: a.uuid) { Array($0) } + withUnsafeBytes(of: b.uuid) { Array($0) }
        return stableID(bytes)
    }

    static func stableID(_ bytes: [UInt8]) -> UUID {
        var high: UInt64 = 0xcbf2_9ce4_8422_2325
        var low: UInt64 = 0x8422_2325_cbf2_9ce4
        for byte in bytes {
            high = (high ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            low = (low ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 &+ (high >> 29)
        }
        let out = withUnsafeBytes(of: (high, low)) { Array($0) }
        return UUID(uuid: (out[0], out[1], out[2], out[3], out[4], out[5], out[6], out[7],
                           out[8], out[9], out[10], out[11], out[12], out[13], out[14], out[15]))
    }
}

extension SimulationDiagnostic {
    /// Diagnostic with a stable ID, so UI lists do not churn between frames.
    static func make(_ severity: DiagnosticSeverity, _ message: String, _ componentID: UUID? = nil) -> SimulationDiagnostic {
        let seed = severity.rawValue + message + (componentID?.uuidString ?? "")
        return SimulationDiagnostic(
            id: NetlistBuilder.stableID(Array(seed.utf8)),
            severity: severity,
            message: message,
            componentID: componentID
        )
    }
}
