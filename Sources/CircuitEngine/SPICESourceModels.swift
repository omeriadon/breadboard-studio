import Foundation
import CircuitCore

/// Simulation models of the primitives in `SPICEPrimitives`.
enum SPICESourceModels {
    static let all: [ComponentSimulationModel] = [
        SPICENodeModel(),
        SPICEControlledModel(),
        SPICEBehavioralModel(),
        SPICESourceModel()
    ]
}

/// Controlled voltage sources are Norton equivalents with this series resistance.
private let outputResistance = 0.001

private func sourceReading(_ c: StampContext, _ positive: String, _ negative: String) -> ComponentTelemetry {
    let v = c.voltage(positive, negative)
    let i = -c.pinCurrent(positive)
    return ComponentTelemetry(voltageDrop: v, current: i, power: v * i, isActive: abs(i) > 1e-9)
}

struct SPICENodeModel: ComponentSimulationModel {
    let modelID = SPICEPrimitives.nodeTypeID
    func stamp(_ context: inout StampContext) {}
    func telemetry(_ context: inout StampContext) -> ComponentTelemetry { ComponentTelemetry() }
}

/// `E`, `F`, `G` and `H`: an output of `gain × (v(cp) − v(cn)) + offset`.
/// Current controlled sources sense the voltage across their source's series resistance.
struct SPICEControlledModel: ComponentSimulationModel {
    let modelID = SPICEPrimitives.controlledTypeID

    func stamp(_ c: inout StampContext) {
        let gain = c.double("gain", 0)
        let offset = c.double("offset", 0) * c.sourceScale
        if c.string("mode", "voltage") == "voltage" {
            let g = 1 / outputResistance
            c.conductance("p", "n", g)
            c.current(from: "n", to: "p", g * offset)
            c.transconductance(from: "n", to: "p", control: "cp", "cn", g * gain)
        } else {
            // A current source leaves its nodes unconnected, so keep a little leakage across it.
            c.conductance("p", "n", 1e-12)
            c.current(from: "p", to: "n", offset)
            c.transconductance(from: "p", to: "n", control: "cp", "cn", gain)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry { sourceReading(c, "p", "n") }
}

/// Parsed expressions, so a behavioral source does not re-read its text on every Newton iteration.
private final class ExpressionCache: @unchecked Sendable {
    static let shared = ExpressionCache()
    private let lock = NSLock()
    private var parsed: [String: SPICEExpression] = [:]

    func expression(_ text: String) -> SPICEExpression? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = parsed[text] {
            return cached
        }
        let expression = try? SPICEExpression(text)
        if parsed.count > 4_096 {
            parsed.removeAll()
        }
        parsed[text] = expression
        return expression
    }
}

/// `B` sources and `VALUE=` expressions. Node voltages appear in the expression as `c1`…`c16`,
/// linearised numerically on every iteration.
struct SPICEBehavioralModel: ComponentSimulationModel {
    let modelID = SPICEPrimitives.behavioralTypeID

    private func evaluate(_ expression: SPICEExpression, _ values: [String: Double], time: Double) -> Double {
        let result = try? expression.value { name in
            if name == "time" {
                return time
            }
            return values[name] ?? 0
        }
        guard let result, result.isFinite else {
            return 0
        }
        return min(max(result, -1e9), 1e9)
    }

    func stamp(_ c: inout StampContext) {
        let isVoltage = c.string("mode", "voltage") == "voltage"
        let g = isVoltage ? 1 / outputResistance : 1e-12
        c.conductance("p", "n", g)
        guard let expression = ExpressionCache.shared.expression(c.string("expression", "0")),
              let p = c.nodes["p"], let n = c.nodes["n"] else {
            return
        }
        var values: [String: Double] = [:]
        var controls: [(name: String, node: Int)] = []
        for index in 1...SPICEPrimitives.maximumControls {
            let name = "c\(index)"
            guard c.isConnected(name), let node = c.nodes[name] ?? nil else {
                continue
            }
            values[name] = c.voltage(name)
            controls.append((name, node))
        }
        let time = c.isDC ? 0 : c.time
        let value = evaluate(expression, values, time: time)
        var offset = value
        let from = isVoltage ? "n" : "p"
        let to = isVoltage ? "p" : "n"
        let (a, b) = isVoltage ? (n, p) : (p, n)
        for control in controls {
            let base = values[control.name] ?? 0
            let step = 1e-6 * max(abs(base), 1)
            var moved = values
            moved[control.name] = base + step
            let slope = (evaluate(expression, moved, time: time) - value) / step
            guard slope != 0 else {
                continue
            }
            offset -= slope * base
            c.add(.transconductance(a: a, b: b, cp: control.node, cn: nil, gm: isVoltage ? g * slope : slope), from, to)
        }
        let scaled = offset * c.sourceScale
        c.current(from: from, to: to, isVoltage ? g * scaled : scaled)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry { sourceReading(c, "p", "n") }
}

/// Independent voltage and current sources with DC, SIN, PULSE and PWL waveforms.
struct SPICESourceModel: ComponentSimulationModel {
    let modelID = SPICEPrimitives.sourceTypeID
    var isPowerSource: Bool { true }

    func referencePinID(_ descriptor: ComponentDescriptor) -> String? { "neg" }

    private func values(_ c: StampContext) -> [Double] {
        c.string("values", "0").split(separator: " ").compactMap { Double($0) }
    }

    /// The waveform at `time`. A DC operating point reads it at time zero.
    static func level(_ waveform: String, _ v: [Double], at time: Double) -> Double {
        func arg(_ i: Int, _ fallback: Double = 0) -> Double {
            i < v.count ? v[i] : fallback
        }
        switch waveform {
        case "sin":
            let delay = arg(3)
            guard time > delay else {
                return arg(0)
            }
            let t = time - delay
            return arg(0) + arg(1) * exp(-t * arg(4)) * sin(2 * .pi * arg(2) * t)
        case "pulse":
            let low = arg(0)
            let high = arg(1)
            let rise = max(arg(3), 1e-9)
            let fall = max(arg(4), 1e-9)
            let width = arg(5, .infinity)
            let period = arg(6, .infinity)
            var t = time - arg(2)
            guard t > 0 else {
                return low
            }
            if period.isFinite && period > 0 {
                t = t.truncatingRemainder(dividingBy: period)
            }
            if t < rise {
                return low + (high - low) * t / rise
            }
            if t < rise + width {
                return high
            }
            if t < rise + width + fall {
                return high - (high - low) * (t - rise - width) / fall
            }
            return low
        case "pwl":
            let points = stride(from: 0, to: v.count - 1, by: 2).map { (time: v[$0], value: v[$0 + 1]) }
            guard let first = points.first, let last = points.last else {
                return 0
            }
            if time <= first.time {
                return first.value
            }
            for (a, b) in zip(points, points.dropFirst()) where time <= b.time {
                return a.value + (b.value - a.value) * (time - a.time) / max(b.time - a.time, 1e-18)
            }
            return last.value
        default:
            return arg(0)
        }
    }

    func nextEvent(_ c: StampContext, after time: Double) -> Double? {
        let v = values(c)
        switch c.string("waveform", "dc") {
        case "pulse":
            guard v.count >= 3 else {
                return nil
            }
            let delay = v[2]
            let rise = max(v.count > 3 ? v[3] : 0, 1e-9)
            let fall = max(v.count > 4 ? v[4] : 0, 1e-9)
            let width = v.count > 5 ? v[5] : .infinity
            let period = v.count > 6 ? v[6] : .infinity
            let corners = [0, rise, rise + width, rise + width + fall].filter(\.isFinite)
            let cycle = period.isFinite && period > 0 ? max(floor((time - delay) / period), 0) : 0
            for offset in 0...1 {
                let start = delay + (period.isFinite ? (cycle + Double(offset)) * period : 0)
                if let next = corners.map({ start + $0 }).first(where: { $0 > time + 1e-12 }) {
                    return next
                }
            }
            return nil
        case "pwl":
            return stride(from: 0, to: v.count - 1, by: 2).map { v[$0] }.first { $0 > time + 1e-12 }
        default:
            return nil
        }
    }

    func maximumStep(_ c: StampContext) -> Double? {
        let v = values(c)
        switch c.string("waveform", "dc") {
        case "sin":
            return v.count > 2 && v[2] > 0 ? 1 / (v[2] * 64) : nil
        case "pulse":
            return v.count > 6 && v[6] > 0 ? v[6] / 64 : nil
        default:
            return nil
        }
    }

    func stamp(_ c: inout StampContext) {
        let value = Self.level(c.string("waveform", "dc"), values(c), at: c.isDC ? 0 : c.time)
        if c.string("mode", "voltage") == "voltage" {
            c.source("pos", "neg", volts: value, ohms: outputResistance)
        } else {
            // SPICE current flows from the positive node through the source to the negative node.
            c.conductance("pos", "neg", 1e-12)
            c.current(from: "pos", to: "neg", value * c.sourceScale)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry { sourceReading(c, "pos", "neg") }
}
