import Foundation

/// Superscripts and subscripts in labels and titles.
///
/// Braced forms always apply: `V_{CC}`, `x^{2}`. The short forms are deliberately narrow so that
/// names like `R_Q0`, `my_file` and `net_1_a` stay as typed:
/// - `_` followed by digits, only after a single letter: `V_1`, `I_12`.
/// - `^` followed by digits with an optional sign, after a letter, digit or `)`: `x^2`, `10^-3`.
///
/// Either short form must end the word (no letter, digit or `_` follows). `\_` and `\^` are literal.
public enum LabelMarkup {
    public enum Script: Hashable, Sendable {
        case normal, superscript, subscripted
    }

    public struct Run: Hashable, Sendable {
        public var text: String
        public var script: Script

        public init(_ text: String, _ script: Script = .normal) {
            self.text = text
            self.script = script
        }
    }

    private static let rails: Set<String> = ["VCC", "VDD", "VSS", "VEE", "VBB", "VIN", "VOUT", "VREF", "VBAT", "VBUS"]

    /// Chip pins are named plainly (`VCC`); on screen they are written as annotations are, with
    /// the rail's letters as a subscript. Anything else comes back unchanged.
    public static func withRailSubscripts(_ label: String) -> String {
        rails.contains(label) ? "V_{\(label.dropFirst())}" : label
    }

    public static func runs(_ source: String) -> [Run] {
        guard source.contains(where: { $0 == "_" || $0 == "^" }) else { return [Run(source)] }
        let characters = Array(source)
        var runs: [Run] = []
        var plain = ""
        var index = 0

        func emit(_ text: String, _ script: Script) {
            if !plain.isEmpty { runs.append(Run(plain)) }
            plain = ""
            runs.append(Run(text, script))
        }
        func isWord(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || character == "_"
        }

        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count, "_^".contains(characters[index + 1]) {
                plain.append(characters[index + 1])
                index += 2
                continue
            }
            guard character == "_" || character == "^" else {
                plain.append(character)
                index += 1
                continue
            }
            let script: Script = character == "_" ? .subscripted : .superscript
            let next = index + 1

            if next < characters.count, characters[next] == "{",
               let close = characters[(next + 1)...].firstIndex(of: "}"), close > next + 1 {
                emit(String(characters[(next + 1)..<close]), script)
                index = close + 1
                continue
            }

            let previous = index > 0 ? characters[index - 1] : nil
            let baseFits: Bool
            if script == .subscripted {
                baseFits = previous?.isLetter == true && (index < 2 || !isWord(characters[index - 2]))
            } else {
                baseFits = previous.map { $0.isLetter || $0.isNumber || $0 == ")" || $0 == "}" } ?? false
            }
            var end = next
            if script == .superscript, end < characters.count, "+-−".contains(characters[end]) { end += 1 }
            let digitStart = end
            while end < characters.count, characters[end].isASCII, characters[end].isNumber { end += 1 }
            if baseFits, end > digitStart, end == characters.count || !isWord(characters[end]) {
                emit(String(characters[next..<end]), script)
                index = end
                continue
            }
            plain.append(character)
            index += 1
        }
        if !plain.isEmpty || runs.isEmpty { runs.append(Run(plain)) }
        return runs
    }

    /// The text with the markup removed, for places that cannot style it.
    public static func plainText(_ source: String) -> String {
        runs(source).map(\.text).joined()
    }
}
