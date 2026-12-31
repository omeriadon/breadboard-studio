import Foundation

public enum PCBPadShape: String, CaseIterable, Codable, Hashable, Sendable {
    case round
    case rectangle
}

/// One pad of a footprint, positioned relative to the footprint's anchor before rotation.
///
/// Through-hole footprints are anchored on pad 1; surface-mount footprints on their centre.
public struct PCBFootprintPad: Codable, Hashable, Sendable, Identifiable {
    public var id: String { number }
    public var number: String
    /// The component pin this pad carries, or `nil` for a spare pad.
    public var pinID: String?
    public var offsetMM: PCBPointMM
    public var widthMM: Double
    public var heightMM: Double
    /// Zero for a surface-mount pad.
    public var drillMM: Double
    public var shape: PCBPadShape
    /// The net assigned at the last sync; empty when unconnected.
    public var netName: String

    public init(
        number: String,
        pinID: String? = nil,
        offsetMM: PCBPointMM,
        widthMM: Double,
        heightMM: Double,
        drillMM: Double = 0,
        shape: PCBPadShape = .round,
        netName: String = ""
    ) {
        self.number = number
        self.pinID = pinID
        self.offsetMM = offsetMM
        self.widthMM = widthMM
        self.heightMM = heightMM
        self.drillMM = drillMM
        self.shape = shape
        self.netName = netName
    }

    public var isThroughHole: Bool {
        drillMM > 0
    }
}

/// A component's footprint placed on a board.
public struct PCBFootprintPlacement: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var componentID: UUID
    public var footprintID: String
    public var boardID: UUID?
    public var positionMM: PCBPointMM
    /// Clockwise on screen.
    public var rotationDegrees: Double
    public var side: PCBCopperLayer
    public var pads: [PCBFootprintPad]
    public var reference: String
    public var value: String

    public init(
        id: UUID = UUID(),
        componentID: UUID,
        footprintID: String,
        boardID: UUID? = nil,
        positionMM: PCBPointMM,
        rotationDegrees: Double = 0,
        side: PCBCopperLayer = .frontCopper,
        pads: [PCBFootprintPad],
        reference: String = "",
        value: String = ""
    ) {
        self.id = id
        self.componentID = componentID
        self.footprintID = footprintID
        self.boardID = boardID
        self.positionMM = positionMM
        self.rotationDegrees = rotationDegrees
        self.side = side
        self.pads = pads
        self.reference = reference
        self.value = value
    }

    /// World position of a point given relative to the anchor. Bottom-side parts are mirrored.
    public func worldPosition(of local: PCBPointMM) -> PCBPointMM {
        let x = side == .backCopper ? -local.x : local.x
        let angle = rotationDegrees * .pi / 180
        return PCBPointMM(
            x: positionMM.x + x * cos(angle) - local.y * sin(angle),
            y: positionMM.y + x * sin(angle) + local.y * cos(angle)
        )
    }

    /// Half extents of a pad after rotation, as an axis-aligned box.
    public func halfExtents(of pad: PCBFootprintPad) -> (width: Double, height: Double) {
        if pad.shape == .round {
            return (pad.widthMM / 2, pad.widthMM / 2)
        }
        let angle = rotationDegrees * .pi / 180
        let c = abs(cos(angle))
        let s = abs(sin(angle))
        return ((pad.widthMM * c + pad.heightMM * s) / 2, (pad.widthMM * s + pad.heightMM * c) / 2)
    }

    /// Local rectangle around all pads with a small margin, as four corners in world space.
    public func courtyard(marginMM: Double = 0.5) -> [PCBPointMM] {
        guard !pads.isEmpty else {
            return []
        }
        let minX = pads.map { $0.offsetMM.x - $0.widthMM / 2 }.min()! - marginMM
        let maxX = pads.map { $0.offsetMM.x + $0.widthMM / 2 }.max()! + marginMM
        let minY = pads.map { $0.offsetMM.y - $0.heightMM / 2 }.min()! - marginMM
        let maxY = pads.map { $0.offsetMM.y + $0.heightMM / 2 }.max()! + marginMM
        return [(minX, minY), (maxX, minY), (maxX, maxY), (minX, maxY)].map {
            worldPosition(of: PCBPointMM(x: $0.0, y: $0.1))
        }
    }
}

/// A footprint's geometry, without any component assigned.
public struct PCBFootprint: Hashable, Sendable, Identifiable {
    public var id: String
    public var pads: [PCBFootprintPad]
}

/// Standard through-hole and surface-mount footprints.
public enum PCBFootprintLibrary {
    /// Component property that overrides the default footprint.
    public static let footprintPropertyKey = "footprint"

    public static let standardIDs = [
        "DIP-8", "DIP-14", "DIP-16", "AXIAL-0.4", "RADIAL-5MM", "LED-5MM", "TO-92", "TO-220",
        "SOT-23", "SOIC-8", "0805", "0603", "HEADER-1x2", "BUTTON-6MM", "POT-9MM"
    ]

    /// Looks up a footprint. `DIP-N` (even, 4...64) and `HEADER-1xN` (1...64) are generated.
    public static func footprint(id: String) -> PCBFootprint? {
        guard let pads = pads(for: id) else {
            return nil
        }
        return PCBFootprint(id: id, pads: pads)
    }

    private static func pads(for id: String) -> [PCBFootprintPad]? {
        func through(_ points: [(Double, Double)], size: Double, drill: Double) -> [PCBFootprintPad] {
            points.enumerated().map { index, point in
                PCBFootprintPad(
                    number: "\(index + 1)",
                    offsetMM: PCBPointMM(x: point.0, y: point.1),
                    widthMM: size,
                    heightMM: size,
                    drillMM: drill
                )
            }
        }
        func surface(_ points: [(Double, Double)], width: Double, height: Double) -> [PCBFootprintPad] {
            points.enumerated().map { index, point in
                PCBFootprintPad(
                    number: "\(index + 1)",
                    offsetMM: PCBPointMM(x: point.0, y: point.1),
                    widthMM: width,
                    heightMM: height,
                    shape: .rectangle
                )
            }
        }
        let pitch = PCBGeometry.millimetresPerGridUnit
        switch id {
        case "AXIAL-0.4":
            return through([(0, 0), (4 * pitch, 0)], size: 1.8, drill: 0.9)
        case "RADIAL-5MM":
            return through([(0, 0), (5, 0)], size: 1.6, drill: 0.8)
        case "LED-5MM":
            return through([(0, 0), (pitch, 0)], size: 1.8, drill: 0.9)
        case "TO-92":
            return through([(0, 0), (pitch, 0), (2 * pitch, 0)], size: 1.6, drill: 0.8)
        case "TO-220":
            return through([(0, 0), (pitch, 0), (2 * pitch, 0)], size: 1.9, drill: 1.1)
        case "SOT-23":
            return surface([(-0.95, 1), (0.95, 1), (0, -1)], width: 0.6, height: 0.9)
        case "SOIC-8":
            let left = (0..<4).map { (-2.7, -1.905 + 1.27 * Double($0)) }
            let right = (0..<4).map { (2.7, 1.905 - 1.27 * Double($0)) }
            return surface(left + right, width: 1.55, height: 0.6)
        case "0805":
            return surface([(-0.95, 0), (0.95, 0)], width: 1, height: 1.3)
        case "0603":
            return surface([(-0.8, 0), (0.8, 0)], width: 0.8, height: 0.95)
        case "BUTTON-6MM":
            // Pads 1 and 2 are one terminal, 3 and 4 the other.
            return through([(0, 0), (6.5, 0), (0, 4.5), (6.5, 4.5)], size: 1.8, drill: 1)
        case "POT-9MM":
            return through([(0, 0), (pitch, 0), (2 * pitch, 0)], size: 1.8, drill: 1)
        default:
            break
        }
        if id.hasPrefix("DIP-"), let count = Int(id.dropFirst(4)), count >= 4, count <= 64, count.isMultiple(of: 2) {
            let half = count / 2
            let left = (0..<half).map { (0.0, pitch * Double($0)) }
            let right = (0..<half).map { (3 * pitch, pitch * Double(half - 1 - $0)) }
            return through(left + right, size: 1.6, drill: 0.8)
        }
        if id.hasPrefix("HEADER-1x"), let count = Int(id.dropFirst(9)), count >= 1, count <= 64 {
            return through((0..<count).map { (pitch * Double($0), 0) }, size: 1.7, drill: 1)
        }
        return nil
    }

    // MARK: - Component mapping

    /// The default footprint of a component, or `nil` for the ground symbol, which is not a part.
    public static func defaultFootprintID(for descriptor: ComponentDescriptor) -> String? {
        if let chosen = descriptor.artwork?.footprintID, footprint(id: chosen) != nil {
            return chosen
        }
        switch descriptor.symbolKind {
        case .ground:
            return nil
        case .resistor, .inductor, .fuse, .diode, .zenerDiode, .schottkyDiode:
            return "AXIAL-0.4"
        case .capacitorCeramic, .capacitorElectrolytic, .photoresistor, .thermistor, .crystal:
            return "RADIAL-5MM"
        case .led, .irLED, .irPhotodiode:
            return "LED-5MM"
        case .npnTransistor, .pnpTransistor, .tmp36, .tl431:
            return "TO-92"
        case .nMosfet, .pMosfet, .lm7805, .ams1117, .lm317:
            return "TO-220"
        case .pushbutton:
            return "BUTTON-6MM"
        case .potentiometer:
            return "POT-9MM"
        case .opAmp, .dipSwitch4, .sevenSegment:
            return "DIP-8"
        case .timer555, .pc817, .bridgeRectifier, .l293d, .eeprom24LC256, .lm358, .lm339, .lm386,
             .ic74HC00, .ic74HC04, .ic74HC08, .ic74HC32, .ic74HC86, .ic74HC02, .ic74HC74, .ic74HC595,
             .ic74HC161, .ic74HC138, .ic74HC14, .ic74HC4051, .ic74HC165, .cd4511, .cd4017, .customIC:
            let count = descriptor.pins.count
            return "DIP-\(max(4, count + count % 2))"
        default:
            // Modules, sources, instruments and boards connect through a pin header.
            return "HEADER-1x\(max(1, descriptor.pins.count))"
        }
    }

    /// The footprint a component asks for: its override when usable, otherwise the default.
    public static func footprintID(for component: ComponentInstance, descriptor: ComponentDescriptor) -> String? {
        if let override = component.properties[footprintPropertyKey]?.stringValue,
           let footprint = footprint(id: override),
           footprint.pads.count >= descriptor.pins.count {
            return override
        }
        return defaultFootprintID(for: descriptor)
    }

    /// The footprint's pads with the component's pins assigned in package order.
    public static func pads(footprintID: String, descriptor: ComponentDescriptor) -> [PCBFootprintPad] {
        guard var pads = footprint(id: footprintID)?.pads else {
            return []
        }
        if footprintID == "BUTTON-6MM", descriptor.pins.count == 2 {
            for index in pads.indices {
                pads[index].pinID = descriptor.pins[index / 2].id
            }
            return pads
        }
        let order = packageOrder(descriptor)
        // An op amp symbol follows the single op amp (741) pinout, not pin order.
        let numbers: [Int]
        if descriptor.symbolKind == .opAmp, footprintID == "DIP-8" || footprintID == "SOIC-8" {
            let pinout = ["inNeg": 2, "inPos": 3, "vee": 4, "out": 6, "vcc": 7]
            numbers = order.enumerated().map { pinout[$0.element] ?? $0.offset + 1 }
        } else {
            numbers = order.indices.map { $0 + 1 }
        }
        for (pinID, number) in zip(order, numbers) where number <= pads.count {
            pads[number - 1].pinID = pinID
        }
        return pads
    }

    /// Two-column chips count down the left side and back up the right, like the real package.
    private static func packageOrder(_ descriptor: ComponentDescriptor) -> [String] {
        let pins = descriptor.pins
        let width = descriptor.bodySize.width
        if pins.count > 2, pins.allSatisfy({ $0.offset.x == 0 || $0.offset.x == width }) {
            let left = pins.filter { $0.offset.x == 0 }.sorted { $0.offset.y < $1.offset.y }
            let right = pins.filter { $0.offset.x != 0 }.sorted { $0.offset.y > $1.offset.y }
            return (left + right).map(\.id)
        }
        if descriptor.symbolKind == .dipSwitch4 || descriptor.symbolKind == .sevenSegment {
            let top = pins.filter { $0.offset.y == 0 }.sorted { $0.offset.x < $1.offset.x }
            let bottom = pins.filter { $0.offset.y != 0 }.sorted { $0.offset.x > $1.offset.x }
            return (top + bottom).map(\.id)
        }
        return pins.map(\.id)
    }
}
