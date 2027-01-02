import Foundation
import CircuitCore
@testable import CircuitEngine

/// Describes one circuit once and produces both the app's document and the matching ngspice netlist.
struct SpiceBench {
    var components: [ComponentInstance] = []
    var lines: [String] = []
    private var pins: [String: [(UUID, String)]] = [:]
    private var nodeOrder: [String] = []
    /// ID of the source that an AC analysis drives.
    private(set) var acSourceID: UUID?
    private var count = 0

    private static let thermalVoltage = 0.025852

    @discardableResult
    mutating func part(_ type: String, _ nets: KeyValuePairs<String, String>, _ properties: [String: PropertyValue] = [:]) -> (id: UUID, name: String) {
        count += 1
        let component = ComponentInstance(
            typeID: type,
            label: "X\(count)",
            position: GridPoint(x: (count % 8) * 40, y: (count / 8) * 40),
            properties: properties
        )
        components.append(component)
        for (pin, net) in nets {
            if pins[net] == nil {
                nodeOrder.append(net)
            }
            pins[net, default: []].append((component.id, pin))
        }
        return (component.id, "x\(count)")
    }

    // MARK: Parts

    mutating func source(_ pos: String, _ neg: String, _ volts: Double, ohms: Double = 0.01, ac: Bool = false) {
        let p = part("dc_voltage_source", ["pos": pos, "neg": neg], ["voltage": .double(volts), "internalResistance": .double(ohms)])
        lines.append("V\(p.name) \(p.name)i \(neg) DC \(volts)\(ac ? " AC 1" : "")")
        lines.append("R\(p.name) \(p.name)i \(pos) \(ohms)")
        if ac {
            acSourceID = p.id
        }
    }

    mutating func generator(_ pos: String, _ neg: String, _ waveform: String, amplitude: Double, frequency: Double, offset: Double = 0) {
        let p = part("function_generator", ["pos": pos, "neg": neg], [
            "waveform": .string(waveform), "amplitude": .double(amplitude),
            "frequency": .double(frequency), "dcOffset": .double(offset)
        ])
        let period = 1 / frequency
        let edge = period / 100_000
        let wave: String
        switch waveform {
        case "Triangle":
            // ngspice has no triangle source; this is the same wave written out.
            wave = "0"
            lines.append("B\(p.name) \(p.name)i \(neg) V=\(offset)+\(amplitude)*(2/3.14159265358979)*asin(sin(2*3.14159265358979*\(frequency)*time))")
        case "Square":
            wave = "PULSE(\(offset + amplitude) \(offset - amplitude) \(period / 2) \(edge) \(edge) \(period / 2 - edge) \(period))"
        default:
            wave = "SIN(\(offset) \(amplitude) \(frequency))"
        }
        if waveform != "Triangle" {
            lines.append("V\(p.name) \(p.name)i \(neg) \(wave)")
        }
        lines.append("R\(p.name) \(p.name)i \(pos) 0.1")
    }

    mutating func resistor(_ a: String, _ b: String, _ ohms: Double) {
        let p = part("resistor", ["a": a, "b": b], ["resistance": .double(ohms), "powerRating": .double(1e9)])
        lines.append("R\(p.name) \(a) \(b) \(ohms)")
    }

    mutating func capacitor(_ a: String, _ b: String, _ farads: Double) {
        let p = part("capacitor_ceramic", ["a": a, "b": b], ["capacitance": .double(farads)])
        lines.append("C\(p.name) \(a) \(b) \(farads) IC=0")
    }

    mutating func inductor(_ a: String, _ b: String, _ henries: Double, ohms: Double = 1) {
        let p = part("inductor", ["a": a, "b": b], ["inductance": .double(henries), "seriesResistance": .double(ohms)])
        lines.append("L\(p.name) \(a) \(p.name)m \(henries) IC=0")
        lines.append("R\(p.name) \(p.name)m \(b) \(ohms)")
    }

    private mutating func junctionLines(_ name: String, _ anode: String, _ cathode: String, forward: Double, ohms: Double, zener: Double? = nil) {
        let saturation = forward < 1.0 ? 1e-14 : 1e-18
        let emission = max(forward - 0.02 * ohms, 0.1) / (Self.thermalVoltage * log(0.02 / saturation + 1))
        var model = "IS=\(saturation) N=\(emission) RS=\(ohms)"
        if let zener {
            model += " BV=\(zener) IBV=0.005 NBV=2"
        }
        lines.append("D\(name) \(anode) \(cathode) M\(name)")
        lines.append(".model M\(name) D(\(model))")
        lines.append("Rl\(name) \(anode) \(cathode) 1G")
    }

    /// `led_red`, `diode_1n4148` and friends, with the catalog's own defaults.
    mutating func diode(_ type: String, _ anode: String, _ cathode: String, _ properties: [String: PropertyValue] = [:]) {
        let p = part(type, ["anode": anode, "cathode": cathode], properties)
        let descriptor = ComponentCatalog.shared.descriptor(for: type)!
        func value(_ key: String) -> Double? {
            properties[key]?.doubleValue ?? descriptor.properties.first { $0.key == key }?.defaultValue.doubleValue
        }
        junctionLines(
            p.name, anode, cathode,
            forward: value("forwardVoltage") ?? (descriptor.simulationModelID == "led" ? 2.0 : 0.7),
            ohms: value("seriesResistance") ?? 1,
            zener: descriptor.simulationModelID == "zener_diode" ? value("zenerVoltage") ?? 5.1 : nil
        )
    }

    mutating func bjt(pnp: Bool = false, c: String, b: String, e: String, beta: Double = 100) {
        let p = part(pnp ? "pnp_bjt" : "npn_bjt", ["collector": c, "base": b, "emitter": e], ["beta": .double(beta)])
        lines.append("Q\(p.name) \(c) \(b) \(e) M\(p.name)")
        lines.append(".model M\(p.name) \(pnp ? "PNP" : "NPN")(IS=1e-14 BF=\(beta) BR=2)")
        // Datasheet breakdown voltages: collector to emitter, emitter to base, collector to base.
        let (ceo, ebo, cbo) = pnp ? (40, 5, 40) : (40, 6, 75)
        let pairs = pnp ? [(e, c, ceo), (b, e, ebo), (b, c, cbo)] : [(c, e, ceo), (e, b, ebo), (c, b, cbo)]
        for (index, (high, low, rating)) in pairs.enumerated() {
            lines.append("Bz\(p.name)\(index) \(high) \(low) I=0.005*exp(min((V(\(high))-V(\(low))-\(rating))/0.051704,60))")
        }
    }

    mutating func mosfet(pChannel: Bool = false, d: String, g: String, s: String, threshold: Double = 2, kp: Double, lambda: Double = 0.01) {
        let p = part(pChannel ? "p_mosfet" : "n_mosfet", ["drain": d, "gate": g, "source": s], [
            "vThreshold": .double(threshold), "kp": .double(kp), "lambda": .double(lambda)
        ])
        lines.append("M\(p.name) \(d) \(g) \(s) \(s) M\(p.name) W=100u L=100u")
        lines.append(".model M\(p.name) \(pChannel ? "PMOS" : "NMOS")(LEVEL=1 VTO=\(pChannel ? -threshold : threshold) KP=\(kp) LAMBDA=\(lambda) IS=1e-30)")
        // The part's body diode.
        let anode = pChannel ? d : s
        let cathode = pChannel ? s : d
        let emission = (0.8 - 0.02 * 0.05) / (Self.thermalVoltage * log(0.02 / 1e-12 + 1))
        lines.append("Db\(p.name) \(anode) \(cathode) Mb\(p.name)")
        lines.append(".model Mb\(p.name) D(IS=1e-12 N=\(emission) RS=0.05 BV=\(pChannel ? 45 : 60) IBV=0.005 NBV=2)")
        lines.append("Rl\(p.name) \(d) \(s) 1G")
    }

    mutating func opAmp(plus: String, minus: String, out: String, vcc: String, vee: String, gain: Double = 10_000, currentLimit: Bool = false, clipped: Bool = false) {
        let p = part("op_amp", ["inPos": plus, "inNeg": minus, "out": out, "vcc": vcc, "vee": vee], ["openLoopGain": .double(gain)])
        // LM741: 0.73 V of headroom, 75 ohm out (196 once clipped) and 25 mA at most.
        // The headroom shrinks with the supply, so the limits never cross while ngspice ramps the rails up.
        let headroom = "max(0, min(0.73, (V(\(vcc))-V(\(vee)))/2))"
        let high = "(V(\(vcc))-\(headroom))"
        let low = "(V(\(vee))+\(headroom))"
        // A case whose output stays clipped asks for 196 ohm. Switching between the two inside one
        // netlist stops ngspice converging in feedback loops.
        var source = "max(\(low), min(\(high), \(gain)*(V(\(plus))-V(\(minus)))))"
        let outputOhms = clipped ? 196 : 75
        // The 25 mA limit across the active output resistance (1.875 V across 75 ohm, 4.9 V across 196 ohm).
        if currentLimit {
            let limitDrop = 0.025 * Double(outputOhms)
            source = "max(V(\(out))-\(limitDrop), min(V(\(out))+\(limitDrop), \(source)))"
        }
        lines.append("B\(p.name) \(p.name)i 0 V=\(source)")
        lines.append("R\(p.name) \(p.name)i \(out) \(outputOhms)")
    }

    mutating func potentiometer(_ a: String, _ wiper: String, _ b: String, _ ohms: Double, at position: Double) {
        let p = part("potentiometer", ["a": a, "wiper": wiper, "b": b], ["resistance": .double(ohms), "wiper": .double(position)])
        lines.append("R\(p.name)a \(a) \(wiper) \(max(ohms * position, 0.01))")
        lines.append("R\(p.name)b \(wiper) \(b) \(max(ohms * (1 - position), 0.01))")
    }

    mutating func transformer(_ p1: String, _ p2: String, _ s1: String, _ s2: String, inductance: Double, turns: (Double, Double), coupling: Double = 0.999, ohms: Double = 0.5) {
        let p = part("transformer_ac", ["p1": p1, "p2": p2, "s1": s1, "s2": s2], [
            "primaryInductance": .double(inductance), "primaryTurns": .double(turns.0),
            "secondaryTurns": .double(turns.1), "coupling": .double(coupling), "windingResistance": .double(ohms)
        ])
        let ratio = turns.1 / turns.0
        lines.append("R\(p.name)p \(p1) \(p.name)p \(ohms)")
        lines.append("L\(p.name)p \(p.name)p \(p2) \(inductance) IC=0")
        lines.append("R\(p.name)s \(s1) \(p.name)s \(ohms)")
        lines.append("L\(p.name)s \(p.name)s \(s2) \(inductance * ratio * ratio) IC=0")
        lines.append("K\(p.name) L\(p.name)p L\(p.name)s \(coupling)")
    }

    // MARK: Output

    func document() -> CircuitDocument {
        var all = components
        var wires: [Wire] = []
        var nets = pins
        if nets["0"] != nil {
            let ground = ComponentInstance(typeID: "ground", label: "GND", position: GridPoint(x: -40, y: -40))
            all.append(ground)
            nets["0"]!.append((ground.id, "gnd"))
        }
        for net in nodeOrder {
            let ends = nets[net]!
            for (first, second) in zip(ends, ends.dropFirst()) {
                wires.append(Wire(
                    start: .componentPin(componentID: first.0, pinID: first.1),
                    end: .componentPin(componentID: second.0, pinID: second.1)
                ))
            }
        }
        return CircuitDocument(components: all, wires: wires)
    }

    /// The voltage of a named net in a solved snapshot.
    func voltage(_ net: String, in snapshot: SimulationSnapshot) -> Double {
        if net == "0" {
            return 0
        }
        guard let (id, pin) = pins[net]?.first, let value = snapshot.componentTelemetry[id]?.pinVoltages[pin] else {
            return .nan
        }
        return value
    }

    /// A component and pin on the net, for probing an AC sweep.
    func probe(_ net: String) -> (UUID, String) {
        pins[net]![0]
    }
}
