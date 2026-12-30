import CircuitCore
import Foundation

/// One electrical net of a document, with everything on it that the canvas can highlight.
public struct ElectricalNet: Equatable, Sendable {
    public let id: Int
    public let name: String
    public let pinCount: Int
    /// Filled by ``CircuitSimulator/applyingVoltages(to:snapshot:)``.
    public var voltage: Double?
    public let wireIDs: Set<UUID>
    /// Breadboard ID to the copper strips on this net.
    public let strips: [UUID: Set<String>]
    public let pins: [Pin]

    public struct Pin: Hashable, Sendable {
        public let componentID: UUID
        public let pinID: String
    }
}

extension CircuitSimulator {
    /// The nets that electrically matter: ground, anything wired, and anything joining two or more pins.
    public static func electricalNets(document: CircuitDocument, catalog: ComponentCatalog = .shared) -> [ElectricalNet] {
        var builder = NetlistBuilder(document: document, catalog: catalog)
        let netlist = builder.build()

        var pins = [[ElectricalNet.Pin]](repeating: [], count: netlist.netCount)
        var labels = [[String]](repeating: [], count: netlist.netCount)
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else { continue }
            for pin in descriptor.pins {
                guard let net = netlist.net(component.id, pin.id) else { continue }
                pins[net].append(.init(componentID: component.id, pinID: pin.id))
                labels[net].append("\(component.label).\(pin.label)")
            }
        }
        var netNames = [String?](repeating: nil, count: netlist.netCount)
        for label in document.netLabels {
            guard let name = label.netName,
                  let net = netlist.netOfKey[.point(scope: NetlistBuilder.rootScope, label.position)] else {
                continue
            }
            // Two different names on one net show the first in alphabetical order.
            netNames[net] = min(netNames[net] ?? name, name)
        }
        var wires = [Set<UUID>](repeating: [], count: netlist.netCount)
        for wire in netlist.wires {
            if let net = netlist.netOfKey[wire.start] { wires[net].insert(wire.id) }
        }
        var strips = [[UUID: Set<String>]](repeating: [:], count: netlist.netCount)
        for (key, net) in netlist.netOfKey {
            if case let .strip(scope, board, stripID) = key, scope == NetlistBuilder.rootScope {
                strips[net][board, default: []].insert(stripID)
            }
        }

        var result: [ElectricalNet] = []
        var number = 0
        for net in 0..<netlist.netCount {
            let isGround = net == netlist.groundNet
            guard isGround || !wires[net].isEmpty || pins[net].count > 1 || netNames[net] != nil else { continue }
            let name: String
            if isGround {
                name = "GND"
            } else if let netName = netNames[net] {
                name = netName
            } else {
                number += 1
                name = labels[net].first.map { "N\(number) · \($0)" } ?? "N\(number)"
            }
            result.append(ElectricalNet(
                id: net, name: name, pinCount: pins[net].count, voltage: nil,
                wireIDs: wires[net], strips: strips[net], pins: pins[net]
            ))
        }
        return result
    }

    /// Adds live voltages from a solver snapshot, without rebuilding the netlist.
    public static func applyingVoltages(to nets: [ElectricalNet], snapshot: SimulationSnapshot) -> [ElectricalNet] {
        nets.map { net in
            var net = net
            net.voltage = net.pins.lazy
                .compactMap { snapshot.componentTelemetry[$0.componentID]?.pinVoltages[$0.pinID] }
                .first
            return net
        }
    }
}
