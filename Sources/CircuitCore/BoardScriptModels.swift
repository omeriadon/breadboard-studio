import Foundation

/// Ready-made pin scripts, tailored to each board's pin names.
public enum BoardScriptPreset: String, CaseIterable, Sendable {
    case none = "None"
    case blink = "Blink"
    case knightRider = "Knight Rider Chase"
    case trafficLight = "Traffic Light"
    case binaryCounter = "Binary Counter"
    case buttonLED = "Button Controlled LED"

    private struct BoardPins {
        var outputs: [String]
        var button: String
        var buttonOutput: String
    }

    private static func pins(for typeID: String) -> BoardPins {
        switch typeID {
        case "raspberry_pi_pico":
            return BoardPins(outputs: ["GP0", "GP1", "GP2", "GP3"], button: "GP4", buttonOutput: "GP0")
        case "arduino_uno_r3":
            return BoardPins(outputs: ["D2", "D3", "D4", "D5"], button: "D7", buttonOutput: "D13")
        case "esp32_devkit":
            return BoardPins(outputs: ["D2", "D4", "D5", "D18"], button: "D19", buttonOutput: "D2")
        default:
            return BoardPins(outputs: ["GP17", "GP27", "GP22", "GP23"], button: "GP4", buttonOutput: "GP17")
        }
    }

    public func source(forBoard typeID: String) -> String {
        let pins = Self.pins(for: typeID)
        let out = pins.outputs
        var lines: [String] = []
        switch self {
        case .none:
            return ""
        case .blink:
            lines = ["HIGH \(out[0])", "WAIT 500", "LOW \(out[0])", "WAIT 500"]
        case .knightRider:
            for pin in out + [out[2], out[1]] {
                lines += ["HIGH \(pin)", "WAIT 120", "LOW \(pin)"]
            }
        case .trafficLight:
            let (red, amber, green) = (out[0], out[1], out[2])
            lines = [
                "HIGH \(red)", "WAIT 2000",
                "LOW \(red)", "HIGH \(green)", "WAIT 2000",
                "LOW \(green)", "HIGH \(amber)", "WAIT 600",
                "LOW \(amber)"
            ]
        case .binaryCounter:
            // Bit n flips every 2ⁿ steps.
            for step in 1...16 {
                lines.append("WAIT 300")
                for bit in 0..<out.count where step % (1 << bit) == 0 {
                    lines.append("TOGGLE \(out[bit])")
                }
            }
        case .buttonLED:
            lines = [
                "IF \(pins.button) == HIGH THEN HIGH \(pins.buttonOutput)",
                "IF \(pins.button) == LOW THEN LOW \(pins.buttonOutput)",
                "WAIT 20"
            ]
        }
        lines.append("LOOP")
        return lines.joined(separator: "\n")
    }
}

public enum BoardScript {
    public static let presetKey = "scriptPreset"
    public static let sourceKey = "script"

    /// The script a board runs: its own text if any, otherwise the preset. Empty means no script.
    public static func activeSource(script: String, preset: String, board typeID: String) -> String {
        if !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return script
        }
        return (BoardScriptPreset(rawValue: preset) ?? .none).source(forBoard: typeID)
    }

    /// The preset picker and script editor every programmable board offers.
    public static var properties: [PropertySpec] {
        [
            PropertySpec(key: presetKey, label: "Script Preset", defaultValue: .string(BoardScriptPreset.none.rawValue), control: .picker(options: BoardScriptPreset.allCases.map(\.rawValue))),
            PropertySpec(key: sourceKey, label: "Script", defaultValue: .string(""), control: .code)
        ]
    }
}

public indirect enum BoardScriptCommand: Equatable, Sendable {
    case high(String)
    case low(String)
    case toggle(String)
    /// Duty cycle from 0 to 100.
    case pwm(String, Double)
    /// Milliseconds.
    case wait(Double)
    case condition(pin: String, isHigh: Bool, then: BoardScriptCommand)
    case loop
}

public struct BoardScriptError: Equatable, Sendable {
    public var line: Int
    public var message: String

    public init(line: Int, message: String) {
        self.line = line
        self.message = message
    }
}

/// One command per line or per `;`. `#` and `//` start comments. Keywords ignore case.
public struct BoardScriptProgram: Equatable, Sendable {
    public var commands: [BoardScriptCommand]
    public var errors: [BoardScriptError]

    public init(source: String) {
        commands = []
        errors = []
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, line) in lines.enumerated() {
            var text = String(line)
            for marker in ["#", "//"] {
                if let range = text.range(of: marker) {
                    text = String(text[..<range.lowerBound])
                }
            }
            for statement in text.split(separator: ";") {
                let words = statement.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !words.isEmpty else {
                    continue
                }
                if let command = Self.parse(words[...]) {
                    commands.append(command)
                } else {
                    errors.append(BoardScriptError(line: index + 1, message: "cannot read “\(words.joined(separator: " "))”"))
                }
            }
        }
    }

    private static func parse(_ words: ArraySlice<String>) -> BoardScriptCommand? {
        let parts = Array(words)
        guard let keyword = parts.first?.uppercased() else {
            return nil
        }
        switch (keyword, parts.count) {
        case ("HIGH", 2):
            return .high(parts[1])
        case ("LOW", 2):
            return .low(parts[1])
        case ("TOGGLE", 2):
            return .toggle(parts[1])
        case ("PWM", 3):
            guard let duty = Double(parts[2]), (0...100).contains(duty) else {
                return nil
            }
            return .pwm(parts[1], duty)
        case ("WAIT", 2):
            guard let milliseconds = Double(parts[1]), milliseconds.isFinite, milliseconds >= 0 else {
                return nil
            }
            return .wait(milliseconds)
        case ("LOOP", 1):
            return .loop
        case ("IF", 6...):
            let level = parts[3].uppercased()
            guard parts[2] == "==", level == "HIGH" || level == "LOW", parts[4].uppercased() == "THEN",
                  let command = parse(words.dropFirst(5)) else {
                return nil
            }
            return .condition(pin: parts[1], isHigh: level == "HIGH", then: command)
        default:
            return nil
        }
    }
}
