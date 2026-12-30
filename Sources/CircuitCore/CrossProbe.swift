import Foundation

/// A pin of one part.
public struct CrossProbePin: Hashable, Sendable {
    public var componentID: UUID
    public var pinID: String

    public init(componentID: UUID, pinID: String) {
        self.componentID = componentID
        self.pinID = pinID
    }
}

/// What cross-probing needs to know about one electrical net.
public struct CrossProbeNet: Hashable, Sendable {
    public var id: Int
    public var pins: Set<CrossProbePin>
    public var wireIDs: Set<UUID>

    public init(id: Int, pins: Set<CrossProbePin>, wireIDs: Set<UUID>) {
        self.id = id
        self.pins = pins
        self.wireIDs = wireIDs
    }
}

/// What is picked, in any pane.
public struct CrossProbeQuery: Equatable, Sendable {
    public var componentIDs: Set<UUID>
    public var wireIDs: Set<UUID>
    public var netIDs: Set<Int>
    public var traceIDs: Set<UUID>

    public init(componentIDs: Set<UUID> = [], wireIDs: Set<UUID> = [], netIDs: Set<Int> = [], traceIDs: Set<UUID> = []) {
        self.componentIDs = componentIDs
        self.wireIDs = wireIDs
        self.netIDs = netIDs
        self.traceIDs = traceIDs
    }

    public var isEmpty: Bool {
        componentIDs.isEmpty && wireIDs.isEmpty && netIDs.isEmpty && traceIDs.isEmpty
    }
}

/// Everything related to the pick. Panes draw the rest dimmed.
public struct CrossProbeHighlight: Equatable, Sendable {
    public var componentIDs: Set<UUID> = []
    public var wireIDs: Set<UUID> = []
    public var pins: Set<CrossProbePin> = []
    /// Net names as footprint pads and copper traces spell them.
    public var pcbNetNames: Set<String> = []
    public var traceIDs: Set<UUID> = []
    public var viaIDs: Set<UUID> = []

    public static let dimmedAlpha = 0.25

    public func dimmedComponentIDs(in document: CircuitDocument) -> Set<UUID> {
        Set(document.components.map(\.id)).subtracting(componentIDs)
    }

    public func dimmedWireIDs(in document: CircuitDocument) -> Set<UUID> {
        Set(document.wires.map(\.id)).subtracting(wireIDs)
    }

    /// `nil` when nothing is picked, so nothing is dimmed.
    ///
    /// Picking a part lights it and the connections on its nets. Picking a wire, net or trace
    /// lights the net and every part on it.
    public static func compute(
        _ query: CrossProbeQuery,
        document: CircuitDocument,
        nets: [CrossProbeNet]
    ) -> CrossProbeHighlight? {
        var result = CrossProbeHighlight()
        result.componentIDs = query.componentIDs.intersection(document.components.map(\.id))

        var padNames: [CrossProbePin: String] = [:]
        for placement in document.pcbFootprints {
            for pad in placement.pads where !pad.netName.isEmpty {
                if let pinID = pad.pinID {
                    padNames[CrossProbePin(componentID: placement.componentID, pinID: pinID)] = pad.netName
                }
            }
        }
        let traceNames = Set(document.pcbTraces.filter { query.traceIDs.contains($0.id) }.map(\.netName))
            .subtracting([""])
        result.traceIDs = query.traceIDs.intersection(document.pcbTraces.map(\.id))

        for net in nets {
            let names = Set(net.pins.compactMap { padNames[$0] })
            let picked = query.netIDs.contains(net.id)
                || !net.wireIDs.isDisjoint(with: query.wireIDs)
                || !names.isDisjoint(with: traceNames)
            let attached = net.pins.contains { result.componentIDs.contains($0.componentID) }
            guard picked || attached else { continue }
            result.wireIDs.formUnion(net.wireIDs)
            result.pins.formUnion(net.pins)
            result.pcbNetNames.formUnion(names)
        }
        // Parts join the light only for a picked net, not for merely sharing one with a picked part.
        for net in nets where query.netIDs.contains(net.id) || !net.wireIDs.isDisjoint(with: query.wireIDs)
            || net.pins.contains(where: { padNames[$0].map(traceNames.contains) == true }) {
            result.componentIDs.formUnion(net.pins.map(\.componentID))
        }
        result.pcbNetNames.formUnion(traceNames)
        result.wireIDs.formUnion(query.wireIDs)

        result.traceIDs.formUnion(document.pcbTraces.filter { result.pcbNetNames.contains($0.netName) }.map(\.id))
        let litPoints = Set(document.pcbTraces.filter { result.traceIDs.contains($0.id) }.flatMap(\.points))
        result.viaIDs = Set(document.pcbVias.filter { litPoints.contains($0.position) }.map(\.id))

        let isEmpty = result.componentIDs.isEmpty && result.wireIDs.isEmpty && result.traceIDs.isEmpty
            && result.pins.isEmpty
        return isEmpty ? nil : result
    }
}
