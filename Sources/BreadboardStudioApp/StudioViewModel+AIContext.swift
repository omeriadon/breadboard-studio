import CircuitCore
import CircuitEngine
import Foundation

extension StudioViewModel {
    /// A short description of the open circuit, sent along with AI chat messages.
    func aiCircuitContext() -> String {
        let limit = 60
        func list(_ title: String, _ lines: [String]) -> [String] {
            guard !lines.isEmpty else { return [] }
            let more = lines.count > limit ? ["- …and \(lines.count - limit) more"] : []
            return ["", "\(title) (\(lines.count)):"] + lines.prefix(limit).map { "- \($0)" } + more
        }
        func name(_ endpoint: PinEndpoint) -> String {
            switch endpoint {
            case .componentPin(let id, let pinID):
                let component = document.component(id: id)
                let pin = component.flatMap { document.descriptor(for: $0.typeID) }?.pins.first { $0.id == pinID }
                return "\(component?.label ?? "?").\(pin?.label ?? pinID)"
            case .breadboardHole(let id, let holeID):
                let board = document.breadboard(id: id)
                let hole = board?.spec.holeByID[holeID]
                return "\(board?.label ?? "?").\(hole?.displayLabel ?? holeID)"
            case .gridJunction(let point):
                return "junction(\(point.x),\(point.y))"
            }
        }

        let boards = document.breadboards.map { "\($0.label): \($0.kind.displayName)" }
        let components = document.components.map { component in
            let descriptor = document.descriptor(for: component.typeID)
            let properties = component.properties
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value.stringValue ?? $0.value.doubleValue.map { String($0) } ?? "\($0.value)")" }
                .joined(separator: ", ")
            return "\(component.label): \(descriptor?.displayName ?? component.typeID) "
                + "typeID=\(component.typeID) at (\(component.position.x),\(component.position.y)) rotation \(component.rotation.rawValue)"
                + (properties.isEmpty ? "" : " [\(properties)]")
        }
        let wires = document.wires.map { "\(name($0.start)) → \(name($0.end))" }
        let diagnostics = snapshot.diagnostics.map { "\($0.severity.rawValue): \($0.message)" }
        var nets = CircuitSimulator.electricalNets(document: document)
        // Edit mode still has a DC solution worth reporting.
        nets = CircuitSimulator.applyingVoltages(to: nets, snapshot: snapshot)
        let netLines = nets.map { net in
            let voltage = net.voltage.map { String(format: " = %.2f V", $0) } ?? ""
            return "\(net.name) (\(net.pinCount) pins)\(voltage)"
        }

        var lines = [
            "Circuit: \(document.title)",
            "Mode: \(hasLiveReadings ? "Simulate (live readings)" : isSimulating ? "Simulate, waiting for Play (t = 0)" : "Edit (DC operating point)")",
        ]
        if let area = AICircuitActionExecutor.bounds(of: document) {
            lines.append("Occupied area: x \(area.minX) to \(area.maxX), y \(area.minY) to \(area.maxY). "
                + "Space below is free from y = \(area.maxY + 6); put additions “under” the design there.")
        } else {
            lines.append("The canvas is empty.")
        }
        lines += list("Breadboards", boards)
        lines += list("Components", components)
        lines += list("Wires", wires)
        lines += list("Nets", netLines)
        lines += list("Diagnostics", diagnostics)
        return lines.joined(separator: "\n")
    }
}
