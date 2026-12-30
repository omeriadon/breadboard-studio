import Foundation

/// Writes a logic capture as an IEEE 1364 Value Change Dump, readable by GTKWave and PulseView.
public enum VCDExporter {
    /// One VCD time unit in seconds.
    private static let timeUnit = 1e-9

    public static func export(_ capture: LogicCapture, date: Date? = nil) -> String {
        var lines: [String] = []
        if let date {
            let formatter = ISO8601DateFormatter()
            lines.append("$date \(formatter.string(from: date)) $end")
        }
        lines.append("$version Breadboard Studio $end")
        lines.append("$timescale 1 ns $end")
        lines.append("$scope module logic $end")

        var used: Set<String> = []
        let codes = capture.traces.indices.map(identifier)
        for (trace, code) in zip(capture.traces, codes) {
            lines.append("$var wire 1 \(code) \(reference(trace.name, used: &used)) $end")
        }
        lines.append("$upscope $end")
        lines.append("$enddefinitions $end")

        // Changes grouped by timestamp, channels in order within each.
        var changes: [Int: [String]] = [:]
        for (trace, code) in zip(capture.traces, codes) {
            for transition in trace.transitions {
                let value: String
                switch transition.state.isHigh {
                case true?: value = "1"
                case false?: value = "0"
                case nil: value = "z"
                }
                changes[timestamp(transition.time), default: []].append(value + code)
            }
        }

        // Unknown until the first sample.
        lines.append("#0")
        lines.append("$dumpvars")
        lines += codes.map { "x" + $0 }
        lines.append("$end")
        for time in changes.keys.sorted() {
            if time > 0 { lines.append("#\(time)") }
            lines += changes[time] ?? []
        }
        // A closing timestamp keeps the last level visible for its whole length.
        let end = timestamp(capture.duration)
        if end > (changes.keys.max() ?? 0) { lines.append("#\(end)") }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func timestamp(_ time: Double) -> Int {
        max(0, Int((time / timeUnit).rounded()))
    }

    /// Short identifier codes from the printable ASCII range `!` to `~`.
    static func identifier(_ index: Int) -> String {
        var value = index
        var code = ""
        repeat {
            code.append(Character(UnicodeScalar(UInt8(33 + value % 94))))
            value = value / 94 - 1
        } while value >= 0
        return code
    }

    /// A signal name with no whitespace, `$` or non-ASCII characters, unique within the file.
    private static func reference(_ name: String, used: inout Set<String>) -> String {
        var clean = String(name.unicodeScalars.map { scalar -> Character in
            scalar.value > 32 && scalar.value < 127 && scalar != "$" ? Character(scalar) : "_"
        })
        if clean.isEmpty { clean = "signal" }
        var candidate = clean
        var suffix = 2
        while !used.insert(candidate).inserted {
            candidate = "\(clean)_\(suffix)"
            suffix += 1
        }
        return candidate
    }
}
