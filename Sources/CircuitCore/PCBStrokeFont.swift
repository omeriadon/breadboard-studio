import Foundation

/// A minimal upper-case stroke font for silkscreen reference designators.
enum PCBStrokeFont {
    /// Polylines on a 2 by 4 grid, separated by `|`.
    private static let glyphs: [Character: String] = [
        "A": "0,0 0,3 1,4 2,3 2,0|0,2 2,2",
        "B": "0,0 0,4 1,4 2,3 1,2 0,2|1,2 2,1 1,0 0,0",
        "C": "2,4 0,4 0,0 2,0",
        "D": "0,0 0,4 1,4 2,3 2,1 1,0 0,0",
        "E": "2,4 0,4 0,0 2,0|0,2 1,2",
        "F": "2,4 0,4 0,0|0,2 1,2",
        "G": "2,4 0,4 0,0 2,0 2,2 1,2",
        "H": "0,0 0,4|2,0 2,4|0,2 2,2",
        "I": "0,4 2,4|1,4 1,0|0,0 2,0",
        "J": "2,4 2,1 1,0 0,1",
        "K": "0,0 0,4|2,4 0,2 2,0",
        "L": "0,4 0,0 2,0",
        "M": "0,0 0,4 1,2 2,4 2,0",
        "N": "0,0 0,4 2,0 2,4",
        "O": "0,0 0,4 2,4 2,0 0,0",
        "P": "0,0 0,4 2,4 2,2 0,2",
        "Q": "0,0 0,4 2,4 2,0 0,0|1,1 2,0",
        "R": "0,0 0,4 2,4 2,2 0,2 2,0",
        "S": "2,4 0,4 0,2 2,2 2,0 0,0",
        "T": "0,4 2,4|1,4 1,0",
        "U": "0,4 0,0 2,0 2,4",
        "V": "0,4 1,0 2,4",
        "W": "0,4 0,0 1,2 2,0 2,4",
        "X": "0,0 2,4|0,4 2,0",
        "Y": "0,4 1,2 2,4|1,2 1,0",
        "Z": "0,4 2,4 0,0 2,0",
        "0": "0,0 0,4 2,4 2,0 0,0 2,4",
        "1": "0,3 1,4 1,0|0,0 2,0",
        "2": "0,4 2,4 2,2 0,2 0,0 2,0",
        "3": "0,4 2,4 2,0 0,0|0,2 2,2",
        "4": "0,4 0,2 2,2|2,4 2,0",
        "5": "2,4 0,4 0,2 2,2 2,0 0,0",
        "6": "2,4 0,4 0,0 2,0 2,2 0,2",
        "7": "0,4 2,4 1,0",
        "8": "0,0 0,4 2,4 2,0 0,0|0,2 2,2",
        "9": "2,2 0,2 0,4 2,4 2,0 0,0",
        "-": "0,2 2,2",
        "_": "0,0 2,0",
        "?": "0,4 2,4 2,2 1,2 1,1|1,0 1,0"
    ]

    /// Strokes for `text` with the baseline at zero and Y upward, in millimetres.
    static func strokes(_ text: String, heightMM: Double, advanceMM: Double) -> [[(x: Double, y: Double)]] {
        let unit = heightMM / 4
        var result: [[(x: Double, y: Double)]] = []
        for (index, character) in text.uppercased().enumerated() where character != " " {
            let glyph = glyphs[character] ?? glyphs["?"] ?? ""
            for line in glyph.split(separator: "|") {
                result.append(line.split(separator: " ").compactMap { pair -> (x: Double, y: Double)? in
                    let parts = pair.split(separator: ",").compactMap { Double($0) }
                    guard parts.count == 2 else {
                        return nil
                    }
                    // Glyphs are two units wide, centred in their character cell.
                    return (Double(index) * advanceMM + (advanceMM - 2 * unit) / 2 + parts[0] * unit, parts[1] * unit)
                })
            }
        }
        return result
    }
}
