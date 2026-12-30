import Foundation
import CircuitCore

/// Runs a board's pin script and drives its GPIO pins.
///
/// The script advances at most once per simulation step. Its progress lives in the component state.
public enum BoardScriptEngine {
    private static let commandsPerStep = 256
    private static let outputResistance = 33.0
    private static let inputResistance = 1e6
    /// The frequency `analogWrite` uses on an Arduino Uno.
    static let pwmFrequency = 490.0

    /// The pin a script name refers to: a pin ID, its label, or a bare GPIO number.
    public static func pinID(for token: String, in descriptor: ComponentDescriptor) -> String? {
        let name = token.lowercased()
        let pins = descriptor.pins.filter { $0.role == .gpio || $0.role == .input }
        let candidates = Int(name) == nil ? [name] : ["gpio\(name)", "gp\(name)", "d\(name)"]
        for candidate in candidates {
            if let pin = pins.first(where: { $0.id.lowercased() == candidate }) {
                return pin.id
            }
        }
        return pins.first { $0.label.lowercased() == name }?.id
    }

    /// Script mistakes, including pins the board does not have.
    public static func problems(in source: String, descriptor: ComponentDescriptor) -> [String] {
        let program = BoardScriptProgram(source: source)
        var problems = program.errors.map { "script line \($0.line): \($0.message)" }
        var unknown: [String] = []

        func check(_ command: BoardScriptCommand) {
            let token: String
            switch command {
            case .high(let pin), .low(let pin), .toggle(let pin), .pwm(let pin, _):
                token = pin
                if let id = pinID(for: pin, in: descriptor), descriptor.pins.contains(where: { $0.id == id && $0.role == .input }) {
                    problems.append("script writes to input-only pin \(pin)")
                }
            case .condition(let pin, _, let then):
                token = pin
                check(then)
            case .wait, .loop:
                return
            }
            if pinID(for: token, in: descriptor) == nil && !unknown.contains(token) {
                unknown.append(token)
            }
        }

        program.commands.forEach(check)
        problems += unknown.map { "script uses unknown pin \($0)" }
        return problems
    }

    static func source(_ c: StampContext) -> String {
        BoardScript.activeSource(
            script: c.string(BoardScript.sourceKey, ""),
            preset: c.string(BoardScript.presetKey, BoardScriptPreset.none.rawValue),
            board: c.descriptor.typeID
        )
    }

    /// Returns `false` when the board has no script, leaving the pins to their manual modes.
    static func drive(_ c: inout StampContext, ground: String, logicVoltage: Double) -> Bool {
        let source = source(c)
        guard !source.isEmpty else {
            return false
        }
        let program = BoardScriptProgram(source: source)
        var outputs: Set<String> = []
        for command in program.commands {
            collectOutputs(command, c.descriptor, into: &outputs)
        }

        // Editing the script starts it again.
        let fingerprint = fingerprint(source)
        if c.state["script"] != fingerprint {
            c.state = c.state.filter { !$0.key.hasPrefix("duty:") && $0.key != "pc" && $0.key != "wake" && $0.key != "ran" }
            c.state["script"] = fingerprint
        }

        // Once per step, plus whenever a WAIT falls due inside one.
        let isDue = c.state["wake"].map { $0 <= c.time + 1e-9 } ?? false
        if c.state["ran"] != c.time && (c.isFrameStart || isDue) {
            c.state["ran"] = c.time
            run(program, &c, ground: ground, logicVoltage: logicVoltage)
        }

        for pin in c.descriptor.pins where pin.role == .gpio {
            if outputs.contains(pin.id) {
                let duty = c.state["duty:\(pin.id)"] ?? 0
                c.source(pin.id, ground, volts: logicVoltage * level(duty: duty, c), ohms: outputResistance)
            } else {
                c.resistor(pin.id, ground, inputResistance)
            }
        }
        return true
    }

    /// Fraction of the logic voltage driven now: the switching waveform, or its average at DC.
    private static func level(duty: Double, _ c: StampContext) -> Double {
        let fraction = min(max(duty / 100, 0), 1)
        guard fraction > 0, fraction < 1, !c.isDC else {
            return fraction
        }
        let cycles = c.time * pwmFrequency
        return cycles - floor(cycles) < fraction ? 1 : 0
    }

    /// The next PWM edge, BLINK edge or end of a WAIT.
    static func nextEvent(_ c: StampContext, pins: [String], after time: Double) -> Double? {
        guard c.bool("powered", true) else {
            return nil
        }
        if source(c).isEmpty {
            let blinks = pins.contains { c.string("mode_\($0)", "LOW") == "BLINK" }
            return blinks ? PeriodicEdges.next(after: time, frequency: 1, duty: 0.5) : nil
        }
        var events: [Double] = []
        if let wake = c.state["wake"], wake > time {
            events.append(wake)
        }
        for pin in pins {
            let duty = (c.state["duty:\(pin)"] ?? 0) / 100
            if duty > 0 && duty < 1 {
                events.append(PeriodicEdges.next(after: time, frequency: pwmFrequency, duty: duty))
            }
        }
        return events.min()
    }

    private static func collectOutputs(_ command: BoardScriptCommand, _ descriptor: ComponentDescriptor, into outputs: inout Set<String>) {
        switch command {
        case .high(let pin), .low(let pin), .toggle(let pin), .pwm(let pin, _):
            if let id = pinID(for: pin, in: descriptor) {
                outputs.insert(id)
            }
        case .condition(_, _, let then):
            collectOutputs(then, descriptor, into: &outputs)
        case .wait, .loop:
            break
        }
    }

    private static func run(_ program: BoardScriptProgram, _ c: inout StampContext, ground: String, logicVoltage: Double) {
        let scheduled = c.state["wake"]
        if let scheduled, scheduled > c.time + 1e-9 {
            return
        }
        // Waits are counted from when the last one was due, so step size does not add drift.
        var now = c.time
        if let scheduled, c.time - scheduled < c.dt {
            now = scheduled
        }
        var index = Int(c.state["pc"] ?? 0)
        var hasLooped = false

        for _ in 0..<commandsPerStep {
            guard index < program.commands.count else {
                break
            }
            var command = program.commands[index]
            index += 1
            while case .condition(let pin, let isHigh, let then) = command {
                guard level(of: pin, c, ground: ground, logicVoltage: logicVoltage) == isHigh else {
                    break
                }
                command = then
            }
            switch command {
            case .high(let pin):
                setDuty(100, pin, &c)
            case .low(let pin):
                setDuty(0, pin, &c)
            case .toggle(let pin):
                if let id = pinID(for: pin, in: c.descriptor) {
                    setDuty((c.state["duty:\(id)"] ?? 0) > 0 ? 0 : 100, pin, &c)
                }
            case .pwm(let pin, let duty):
                setDuty(duty, pin, &c)
            case .wait(let milliseconds):
                c.state["wake"] = now + milliseconds / 1_000
                c.state["pc"] = Double(index)
                return
            case .loop:
                index = 0
                // A loop without a WAIT runs once per step.
                if hasLooped {
                    c.state["pc"] = 0
                    return
                }
                hasLooped = true
            case .condition:
                break
            }
        }
        c.state["pc"] = Double(index)
    }

    private static func setDuty(_ duty: Double, _ pin: String, _ c: inout StampContext) {
        guard let id = pinID(for: pin, in: c.descriptor) else {
            return
        }
        c.state["duty:\(id)"] = duty
    }

    /// An output reads back what it drives; anything else reads the circuit.
    private static func level(of pin: String, _ c: StampContext, ground: String, logicVoltage: Double) -> Bool {
        guard let id = pinID(for: pin, in: c.descriptor) else {
            return false
        }
        if let duty = c.state["duty:\(id)"] {
            return duty > 0
        }
        return c.voltage(id, ground) > logicVoltage / 2
    }

    private static func fingerprint(_ source: String) -> Double {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in source.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return Double(hash >> 12)
    }
}
