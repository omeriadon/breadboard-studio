import Foundation

/// A standard supply or ground rail offered by the power port picker.
public struct PowerRail: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case ground, positive, negative
    }

    public let name: String
    public let kind: Kind

    public var id: String { name }
    public var style: NetLabelStyle { kind == .ground ? .ground : .globalPower }

    /// In picker order; the picker's keys 1–7 follow it.
    public static let standard: [PowerRail] = [
        PowerRail(name: NetLabel.groundName, kind: .ground),
        PowerRail(name: "VCC", kind: .positive),
        PowerRail(name: "+3.3V", kind: .positive),
        PowerRail(name: "+5V", kind: .positive),
        PowerRail(name: "+12V", kind: .positive),
        PowerRail(name: "-12V", kind: .negative),
        PowerRail(name: "VBAT", kind: .positive),
    ]

    public func makePort(at position: GridPoint) -> NetLabel {
        NetLabel(name: name, position: position, isGlobalPower: kind != .ground, style: style)
    }
}

extension NetLabel {
    /// A supply or ground symbol, as opposed to a signal flag. Its name ignores case.
    public var isPowerPort: Bool {
        style != .local || isGlobalPower
    }

    /// Whether asking for the net called `query` should find this label.
    public func answers(to query: String) -> Bool {
        let wanted = NetLabel(name: query, position: .zero).netName
        guard let netName, let wanted else { return false }
        return netName == wanted || (isPowerPort && netName == wanted.uppercased())
    }
}
