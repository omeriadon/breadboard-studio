import CircuitCore
import Foundation

/// One pin of a top-level part.
public struct SchematicPin: Hashable, Sendable {
    public let componentID: UUID
    public let pinID: String

    public init(componentID: UUID, pinID: String) {
        self.componentID = componentID
        self.pinID = pinID
    }

    var endpoint: PinEndpoint { .componentPin(componentID: componentID, pinID: pinID) }
    /// Stable name used to store where this pin's symbol was dragged.
    var key: String { "\(componentID.uuidString).\(pinID)" }
}

/// What the schematic needs to know about a circuit: its parts and which pins are joined.
/// Everything is held in document order, so the same circuit always lays out the same way.
struct SchematicCircuit {
    enum Kind: Equatable { case ground, supply, signal }

    struct Part {
        let component: ComponentInstance
        let descriptor: ComponentDescriptor
        /// Ground parts are drawn as the ground symbol of one of the pins they serve.
        var isGround: Bool { descriptor.symbolKind == .ground }
        var isSource: Bool {
            descriptor.category == .power && !isGround
                || descriptor.category == .boards
                || descriptor.pins.contains { $0.role == .output } && !descriptor.pins.contains { $0.role == .input }
                    && descriptor.pins.count <= 2
        }
        /// Probes and meters read the circuit, so they sit to the right of what they read.
        var isProbe: Bool { descriptor.pins.allSatisfy { $0.role == .probe } }
    }

    struct Net {
        var kind: Kind = .signal
        /// In part order, then pin order. Ground parts' pins are not included.
        var pins: [(part: Int, pin: Int)] = []
        /// Name from the user's net labels, or the supply rail's name.
        var name: String?
        /// Stored net labels on this net, in document order.
        var labelIDs: [UUID] = []
        /// Whether pins show a power symbol or name instead of being wired together.
        var usesSymbols = false
    }

    let parts: [Part]
    var nets: [Net]
    /// Net of each pin, by part and pin index; `nil` when the pin joins nothing.
    var netOfPin: [[Int?]]
    let netOfID: [SchematicPin: Int]

    func pin(_ part: Int, _ pin: Int) -> SchematicPin {
        SchematicPin(componentID: parts[part].component.id, pinID: parts[part].descriptor.pins[pin].id)
    }

    init(document: CircuitDocument, catalog: ComponentCatalog) {
        var builder = NetlistBuilder(document: document, catalog: catalog)
        let netlist = builder.build()

        // Chips are arranged, drawn and wired with their schematic pin order.
        let parts = document.components.compactMap { component -> Part? in
            guard let stored = document.descriptor(for: component.typeID, catalog: catalog) else { return nil }
            var drawn = component
            drawn.typeID = SchematicSymbols.typeID(for: stored)
            let descriptor = drawn.typeID == component.typeID ? stored : catalog.descriptor(for: drawn.typeID) ?? stored
            return Part(component: drawn, descriptor: descriptor)
        }

        var indexOfNet: [Int: Int] = [:]
        var nets: [Net] = []
        func net(_ raw: Int) -> Int {
            if let known = indexOfNet[raw] { return known }
            indexOfNet[raw] = nets.count
            nets.append(Net())
            return nets.count - 1
        }

        var netOfPin: [[Int?]] = []
        for (partIndex, part) in parts.enumerated() {
            var row: [Int?] = []
            for (pinIndex, definition) in part.descriptor.pins.enumerated() {
                guard let raw = netlist.net(part.component.id, definition.id) else {
                    row.append(nil)
                    continue
                }
                let index = net(raw)
                if !part.isGround { nets[index].pins.append((partIndex, pinIndex)) }
                row.append(index)
            }
            netOfPin.append(row)
        }

        for label in document.netLabels {
            guard let name = label.netName,
                  let raw = netlist.netOfKey[.point(scope: NetlistBuilder.rootScope, label.position)],
                  let index = indexOfNet[raw] else { continue }
            nets[index].labelIDs.append(label.id)
            if nets[index].name == nil || (label.isPowerPort && name < nets[index].name!) { nets[index].name = name }
            if label.isGround {
                nets[index].kind = .ground
            } else if label.isPowerPort {
                nets[index].kind = .supply
            }
        }

        if let ground = netlist.groundNet, let index = indexOfNet[ground] { nets[index].kind = .ground }

        // Pins a part joins inside itself, with nothing else on them, need no wire: the symbol
        // already says so. Ground keeps its symbol.
        var bare = document
        bare.wires = []
        bare.netLabels = []
        bare.breadboards = []
        var bareBuilder = NetlistBuilder(document: bare, catalog: catalog)
        let inside = bareBuilder.build()
        for index in nets.indices where nets[index].kind != .ground && nets[index].labelIDs.isEmpty {
            guard let first = nets[index].pins.first, nets[index].pins.count > 1 else { continue }
            let id = parts[first.part].component.id
            let tie = inside.net(id, parts[first.part].descriptor.pins[first.pin].id)
            guard tie != nil, nets[index].pins.allSatisfy({
                $0.part == first.part && inside.net(id, parts[$0.part].descriptor.pins[$0.pin].id) == tie
            }) else { continue }
            for (part, pin) in nets[index].pins { netOfPin[part][pin] = nil }
            nets[index].pins = []
        }

        for index in nets.indices where nets[index].kind != .ground {
            for (partIndex, pinIndex) in nets[index].pins {
                let part = parts[partIndex]
                let definition = part.descriptor.pins[pinIndex]
                // Supplies: a battery or supply's positive terminal, or a board's power pin.
                let isRail = (part.descriptor.category == .power || part.descriptor.category == .boards)
                    && definition.role == .powerPositive
                guard isRail else { continue }
                nets[index].kind = .supply
                if nets[index].name == nil {
                    nets[index].name = Self.railName(part: part, pin: definition)
                }
                break
            }
        }

        for index in nets.indices {
            let count = nets[index].pins.count
            switch nets[index].kind {
            case .ground:
                nets[index].usesSymbols = true
                nets[index].name = NetLabel.groundName
            case .supply:
                if nets[index].name == nil { nets[index].name = "VCC" }
                nets[index].usesSymbols = count > 2 || !nets[index].labelIDs.isEmpty
            case .signal:
                nets[index].usesSymbols = count > 6 || !nets[index].labelIDs.isEmpty
            }
        }

        // Signal names have to tell nets apart, or two would read as one.
        var used = Set(nets.compactMap { $0.kind == .supply && $0.labelIDs.isEmpty ? nil : $0.name })
        for index in nets.indices where nets[index].kind == .signal && nets[index].name == nil {
            guard !nets[index].pins.isEmpty else { continue }
            let driver = nets[index].pins.first { parts[$0.part].descriptor.pins[$0.pin].role == .output }
                ?? nets[index].pins[0]
            let base = "\(parts[driver.part].component.label).\(parts[driver.part].descriptor.pins[driver.pin].label)"
            var name = base
            var suffix = 2
            while used.contains(name) {
                name = "\(base) \(suffix)"
                suffix += 1
            }
            used.insert(name)
            nets[index].name = name
        }
        // Two supplies of the same voltage that are not joined need different names.
        var rails: [String: Int] = [:]
        for index in nets.indices where nets[index].kind == .supply && nets[index].labelIDs.isEmpty {
            let base = nets[index].name ?? "VCC"
            rails[base, default: 0] += 1
            if rails[base]! > 1 { nets[index].name = "\(base) (\(rails[base]!))" }
        }

        var netOfID: [SchematicPin: Int] = [:]
        for (partIndex, part) in parts.enumerated() {
            for (pinIndex, definition) in part.descriptor.pins.enumerated() {
                if let index = netOfPin[partIndex][pinIndex] {
                    netOfID[SchematicPin(componentID: part.component.id, pinID: definition.id)] = index
                }
            }
        }

        self.parts = parts
        self.nets = nets
        self.netOfPin = netOfPin
        self.netOfID = netOfID
    }

    private static func railName(part: Part, pin: PinDefinition) -> String {
        let label = pin.label.uppercased()
        if part.descriptor.category == .boards {
            if label.contains("3V3") || label.contains("3.3") { return "+3.3V" }
            if label.contains("5V") { return "+5V" }
            return "VCC"
        }
        let property = part.descriptor.properties.first { $0.key == "voltage" }?.defaultValue.doubleValue
        guard let volts = part.component.properties["voltage"]?.doubleValue ?? property else {
            return part.component.typeID == "usb_power" ? "+5V" : "VCC"
        }
        let text = volts.rounded() == volts ? String(Int(volts)) : String(format: "%.1f", volts)
        return "+\(text)V"
    }
}
