import Foundation

public enum BreadboardKind: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case full830 = "full_830"
    case half400 = "half_400"
    case mini170 = "mini_170"
    case powerRail = "power_rail"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .full830: return "Full-Size Breadboard (830)"
        case .half400: return "Half-Size Breadboard (400)"
        case .mini170: return "Mini Breadboard (170)"
        case .powerRail: return "Power Rail Strip"
        case .custom: return "Custom Breadboard"
        }
    }

    public var shortName: String {
        switch self {
        case .full830: return "Full 830"
        case .half400: return "Half 400"
        case .mini170: return "Mini 170"
        case .powerRail: return "Power Rail"
        case .custom: return "Custom"
        }
    }

    public var spec: BreadboardSpec {
        BreadboardSpec.spec(for: self)
    }
}

public enum BreadboardHoleKind: String, Codable, Hashable, Sendable {
    case positiveRail
    case negativeRail
    case terminalStrip
}

public struct BreadboardHole: Hashable, Codable, Sendable, Identifiable {
    /// Unique hole identifier within the breadboard, e.g. "A1", "E12", "TP+5", "BN-10"
    public var id: String
    /// Local grid offset from the breadboard's top-left origin.
    public var localOffset: GridPoint
    /// Electrical strip group ID: all holes with the same stripID on a breadboard are internally shorted!
    public var stripID: String
    public var kind: BreadboardHoleKind
    public var displayLabel: String

    public init(id: String, localOffset: GridPoint, stripID: String, kind: BreadboardHoleKind, displayLabel: String) {
        self.id = id
        self.localOffset = localOffset
        self.stripID = stripID
        self.kind = kind
        self.displayLabel = displayLabel
    }
}

public struct BreadboardSpec: Hashable, Sendable {
    public var kind: BreadboardKind
    public var columns: Int
    public var hasTopPowerRails: Bool
    public var hasBottomPowerRails: Bool
    public var hasTerminalStrips: Bool
    public var gridSize: GridSize
    public var holes: [BreadboardHole]
    public var holeByID: [String: BreadboardHole]
    public var holeByOffset: [GridPoint: BreadboardHole]

    public init(
        kind: BreadboardKind,
        columns: Int,
        hasTopPowerRails: Bool,
        hasBottomPowerRails: Bool,
        hasTerminalStrips: Bool
    ) {
        self.kind = kind
        self.columns = columns
        self.hasTopPowerRails = hasTopPowerRails
        self.hasBottomPowerRails = hasBottomPowerRails
        self.hasTerminalStrips = hasTerminalStrips

        var generatedHoles: [BreadboardHole] = []
        var yCursor = 1

        if hasTopPowerRails {
            // Negative (-) and Positive (+) top rails
            // On a full-size 830 breadboard, power rails are split at the midpoint (typical real breadboard) or continuous;
            // we make them continuous per rail for beginner-friendly intuitiveness, with clear red/blue stripes.
            for col in 0..<columns {
                if kind == .full830 && (col == 0 || col == columns - 1) { continue }
                let colNum = col + 1
                generatedHoles.append(BreadboardHole(
                    id: "T-\(colNum)",
                    localOffset: GridPoint(x: col + 1, y: yCursor),
                    stripID: "rail_top_neg",
                    kind: .negativeRail,
                    displayLabel: "Top - \(colNum)"
                ))
                generatedHoles.append(BreadboardHole(
                    id: "T+\(colNum)",
                    localOffset: GridPoint(x: col + 1, y: yCursor + 1),
                    stripID: "rail_top_pos",
                    kind: .positiveRail,
                    displayLabel: "Top + \(colNum)"
                ))
            }
            yCursor += 3 // 2 rail rows + 1 gap row
        }

        if hasTerminalStrips {
            let upperRows = ["A", "B", "C", "D", "E"]
            for (rIdx, rowName) in upperRows.enumerated() {
                for col in 0..<columns {
                    let colNum = col + 1
                    generatedHoles.append(BreadboardHole(
                        id: "\(rowName)\(colNum)",
                        localOffset: GridPoint(x: col + 1, y: yCursor + rIdx),
                        stripID: "upper_col_\(colNum)",
                        kind: .terminalStrip,
                        displayLabel: "\(rowName)\(colNum)"
                    ))
                }
            }
            yCursor += 6 // 5 rows + 1 center DIP trench

            let lowerRows = ["F", "G", "H", "I", "J"]
            for (rIdx, rowName) in lowerRows.enumerated() {
                for col in 0..<columns {
                    let colNum = col + 1
                    generatedHoles.append(BreadboardHole(
                        id: "\(rowName)\(colNum)",
                        localOffset: GridPoint(x: col + 1, y: yCursor + rIdx),
                        stripID: "lower_col_\(colNum)",
                        kind: .terminalStrip,
                        displayLabel: "\(rowName)\(colNum)"
                    ))
                }
            }
            yCursor += 6 // 5 rows + 1 gap
        }

        if hasBottomPowerRails {
            for col in 0..<columns {
                if kind == .full830 && (col == 0 || col == columns - 1) { continue }
                let colNum = col + 1
                generatedHoles.append(BreadboardHole(
                    id: "B+\(colNum)",
                    localOffset: GridPoint(x: col + 1, y: yCursor),
                    stripID: "rail_bot_pos",
                    kind: .positiveRail,
                    displayLabel: "Bot + \(colNum)"
                ))
                generatedHoles.append(BreadboardHole(
                    id: "B-\(colNum)",
                    localOffset: GridPoint(x: col + 1, y: yCursor + 1),
                    stripID: "rail_bot_neg",
                    kind: .negativeRail,
                    displayLabel: "Bot - \(colNum)"
                ))
            }
            yCursor += 2
        }

        self.gridSize = GridSize(width: columns + 2, height: yCursor + 1)
        self.holes = generatedHoles
        self.holeByID = Dictionary(uniqueKeysWithValues: generatedHoles.map { ($0.id, $0) })
        self.holeByOffset = Dictionary(uniqueKeysWithValues: generatedHoles.map { ($0.localOffset, $0) })
    }

    private static let cache: [BreadboardKind: BreadboardSpec] = [
        .full830: BreadboardSpec(kind: .full830, columns: 63, hasTopPowerRails: true, hasBottomPowerRails: true, hasTerminalStrips: true),
        .half400: BreadboardSpec(kind: .half400, columns: 30, hasTopPowerRails: true, hasBottomPowerRails: true, hasTerminalStrips: true),
        .mini170: BreadboardSpec(kind: .mini170, columns: 17, hasTopPowerRails: false, hasBottomPowerRails: false, hasTerminalStrips: true),
        .powerRail: BreadboardSpec(kind: .powerRail, columns: 30, hasTopPowerRails: true, hasBottomPowerRails: false, hasTerminalStrips: false),
        .custom: BreadboardSpec(kind: .custom, columns: 20, hasTopPowerRails: true, hasBottomPowerRails: true, hasTerminalStrips: true)
    ]

    private struct CustomSize: Hashable {
        var columns: Int
        var hasTopPowerRails: Bool
        var hasBottomPowerRails: Bool
        var hasTerminalStrips: Bool
    }

    private final class CustomCache: @unchecked Sendable {
        private let lock = NSLock()
        private var specs: [CustomSize: BreadboardSpec] = [:]

        func spec(for size: CustomSize, make: () -> BreadboardSpec) -> BreadboardSpec {
            lock.withLock {
                if let spec = specs[size] { return spec }
                let spec = make()
                specs[size] = spec
                return spec
            }
        }
    }

    private static let customCache = CustomCache()

    /// A custom board's holes, built once per size: every hole lookup asks for them.
    static func custom(
        columns: Int,
        hasTopPowerRails: Bool,
        hasBottomPowerRails: Bool,
        hasTerminalStrips: Bool
    ) -> BreadboardSpec {
        let size = CustomSize(
            columns: columns, hasTopPowerRails: hasTopPowerRails,
            hasBottomPowerRails: hasBottomPowerRails, hasTerminalStrips: hasTerminalStrips
        )
        return customCache.spec(for: size) {
            BreadboardSpec(
                kind: .custom, columns: columns, hasTopPowerRails: hasTopPowerRails,
                hasBottomPowerRails: hasBottomPowerRails, hasTerminalStrips: hasTerminalStrips
            )
        }
    }

    public static func spec(for kind: BreadboardKind) -> BreadboardSpec {
        cache[kind] ?? cache[.custom]!
    }
}

public struct BreadboardInstance: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var kind: BreadboardKind
    public var label: String
    public var position: GridPoint
    public var colorTheme: String
    public var customColumns: Int?
    public var customHasTopPowerRails: Bool?
    public var customHasBottomPowerRails: Bool?
    public var customHasTerminalStrips: Bool?

    public init(
        id: UUID = UUID(),
        kind: BreadboardKind,
        label: String,
        position: GridPoint,
        colorTheme: String = "Classic Ivory",
        customColumns: Int? = nil,
        customHasTopPowerRails: Bool? = nil,
        customHasBottomPowerRails: Bool? = nil,
        customHasTerminalStrips: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.position = position
        self.colorTheme = colorTheme
        self.customColumns = customColumns
        self.customHasTopPowerRails = customHasTopPowerRails
        self.customHasBottomPowerRails = customHasBottomPowerRails
        self.customHasTerminalStrips = customHasTerminalStrips
    }

    public var spec: BreadboardSpec {
        if kind == .custom {
            return BreadboardSpec.custom(
                columns: max(4, min(100, customColumns ?? 20)),
                hasTopPowerRails: customHasTopPowerRails ?? true,
                hasBottomPowerRails: customHasBottomPowerRails ?? true,
                hasTerminalStrips: customHasTerminalStrips ?? true
            )
        }
        return kind.spec
    }

    public func worldPosition(for hole: BreadboardHole) -> GridPoint {
        position + hole.localOffset
    }

    public func hole(atWorldPoint point: GridPoint) -> BreadboardHole? {
        let local = point - position
        return spec.holeByOffset[local]
    }

    public func worldPosition(forHoleID holeID: String) -> GridPoint? {
        guard let hole = spec.holeByID[holeID] else { return nil }
        return position + hole.localOffset
    }

    /// Returns all holes that share the same internal copper strip as `holeID`.
    public func connectedHoles(forHoleID holeID: String) -> [BreadboardHole] {
        guard let target = spec.holeByID[holeID] else { return [] }
        return spec.holes.filter { $0.stripID == target.stripID }
    }
}
