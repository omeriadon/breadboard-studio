import CircuitCore
import CircuitSync
import Foundation

/// SplitMix64, so every chaos run is reproducible from its seed.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

struct Chaos {
    var latency: TimeInterval = 0.002
    var jitter: TimeInterval = 0
    var drop = 0.0
    var duplicate = 0.0
    /// Chance of holding a frame back long enough for later ones to pass it.
    var reorder = 0.0
    var corrupt = 0.0
    var truncate = 0.0
    /// Chance that a send breaks the connection with the frame in flight.
    var disconnect = 0.0

    static let calm = Chaos()
}

@MainActor
final class MockTransport: SyncTransport {
    var onEvent: ((SyncTransportEvent) -> Void)?
    private(set) var advertisement: SyncAdvertisement?
    unowned let network: MockSyncNetwork

    init(network: MockSyncNetwork) { self.network = network }

    func start(advertising advertisement: SyncAdvertisement) throws { self.advertisement = advertisement }

    func stop() {
        network.closeLinks(of: self, notifySelf: false)
        network.forget(self)
        advertisement = nil
        ignored = []
    }

    func update(advertising advertisement: SyncAdvertisement) {
        if self.advertisement != nil { self.advertisement = advertisement }
    }

    func connect(to peer: UUID) -> SyncConnectionID? { network.connect(self, to: peer) }

    func abandon(_ peer: UUID) { network.abandon(self, peer) }

    private(set) var ignored: Set<UUID> = []
    func ignore(_ peer: UUID) {
        ignored.insert(peer)
        network.unwant(self, peer)
    }

    func send(_ frame: Data, to connection: SyncConnectionID) { network.route(frame, from: self, on: connection) }

    func disconnect(_ connection: SyncConnectionID) { network.close(connection, by: self) }
}

/// A deterministic in-memory LAN under a virtual clock.
@MainActor
final class MockSyncNetwork {
    struct Frame {
        var data: Data
        var from: MockTransport
        var to: MockTransport
        var toConnection: SyncConnectionID
        var type: SyncMessageType? { data.count > 5 ? SyncMessageType(rawValue: [UInt8](data.prefix(6))[5]) : nil }
    }

    private struct Link {
        var a: MockTransport
        var aID = SyncConnectionID()
        var b: MockTransport
        var bID = SyncConnectionID()
        /// Opened by `connect(to:)`; `a` is the side that asked.
        var explicit = false
    }

    private struct Wanted {
        var from: MockTransport
        var peer: UUID
        /// The identifier promised to the caller for the next connection.
        var nextID: SyncConnectionID?
    }

    private struct Pair: Hashable {
        var low: ObjectIdentifier
        var high: ObjectIdentifier
        init(_ a: AnyObject, _ b: AnyObject) {
            let ids = [ObjectIdentifier(a), ObjectIdentifier(b)].sorted()
            low = ids[0]
            high = ids[1]
        }
    }

    var chaos: Chaos
    /// Rewrites frames in flight, to play an attacker.
    var tamper: ((Frame) -> Data)?
    private var wanted: [Wanted] = []
    private var announced: [ObjectIdentifier: [SyncAdvertisement]] = [:]
    var ignoresDocumentHash = false
    private(set) var time: TimeInterval = 0
    private(set) var log: [Frame] = []
    private(set) var connectionsOpened = 0
    private var random: SeededGenerator
    private(set) var transports: [MockTransport] = []
    private var sessions: [DocumentSyncSession] = []
    private var hosts: [AnyObject] = []
    /// Sessions call back into their hosts, which must last as long as the network.
    func keep(_ host: AnyObject) { hosts.append(host) }
    private var links: [Link] = []
    private var partitioned: Set<Pair> = []
    private var backoffs: [Pair: (backoff: ReconnectBackoff, notBefore: TimeInterval)] = [:]
    private var queue: [(at: TimeInterval, order: Int, frame: Frame)] = []
    private var order = 0

    init(chaos: Chaos = .calm, seed: UInt64 = 1) {
        self.chaos = chaos
        random = SeededGenerator(seed: seed)
    }

    func makeTransport() -> MockTransport {
        let transport = MockTransport(network: self)
        transports.append(transport)
        return transport
    }

    func attach(_ session: DocumentSyncSession) { sessions.append(session) }
    func detach(_ session: DocumentSyncSession) { sessions.removeAll { $0 === session } }

    func advance(by duration: TimeInterval, step: TimeInterval = 0.01) {
        let end = time + duration
        while time < end - 1e-9 {
            time += step
            announce()
            connectPeers()
            deliver()
            sessions.forEach { $0.tick() }
        }
    }

    /// Advances until `condition` holds; returns whether it did.
    @discardableResult
    func advance(upTo limit: TimeInterval, until condition: () -> Bool) -> Bool {
        let end = time + limit
        while time < end {
            if condition() { return true }
            advance(by: 0.05)
        }
        return condition()
    }

    func partition(_ a: MockTransport, _ b: MockTransport) { partitioned.insert(Pair(a, b)) }

    func isolate(_ transport: MockTransport) {
        for other in transports where other !== transport { partition(transport, other) }
    }

    func heal() { partitioned = [] }

    /// Breaks every connection, notifying both ends.
    func disconnectAll() {
        for link in links { close(link.aID, by: nil) }
    }

    /// The identifier `transport` currently uses for its connection to `peer`.
    func connection(of transport: MockTransport, to peer: MockTransport) -> SyncConnectionID? {
        for link in links {
            if link.a === transport, link.b === peer { return link.aID }
            if link.b === transport, link.a === peer { return link.bID }
        }
        return nil
    }

    /// Delivers bytes straight to a transport, bypassing chaos.
    func inject(_ data: Data, into transport: MockTransport, from peer: MockTransport) {
        guard let id = connection(of: transport, to: peer) else { return }
        transport.onEvent?(.received(id, data))
    }

    func connect(_ from: MockTransport, to peer: UUID) -> SyncConnectionID? {
        guard transports.contains(where: { $0.advertisement?.instanceID == peer }) else { return nil }
        let id = SyncConnectionID()
        wanted.removeAll { $0.from === from && $0.peer == peer }
        wanted.append(Wanted(from: from, peer: peer, nextID: id))
        return id
    }

    /// Stops redialling without touching the open connection.
    func unwant(_ from: MockTransport, _ peer: UUID) {
        wanted.removeAll { $0.from === from && $0.peer == peer }
    }

    func abandon(_ from: MockTransport, _ peer: UUID) {
        unwant(from, peer)
        for link in links where link.explicit && link.a === from && link.b.advertisement?.instanceID == peer {
            close(link.aID, by: from)
        }
    }

    func forget(_ transport: MockTransport) {
        wanted.removeAll { $0.from === transport }
        announced[ObjectIdentifier(transport)] = nil
    }

    private func announce() {
        for transport in transports where transport.advertisement != nil {
            let seen = transports.compactMap { other -> SyncAdvertisement? in
                guard other !== transport, !partitioned.contains(Pair(transport, other)) else { return nil }
                return other.advertisement
            }
            guard announced[ObjectIdentifier(transport)] != seen else { continue }
            announced[ObjectIdentifier(transport)] = seen
            transport.onEvent?(.nearbyChanged(seen))
        }
    }

    private func connectExplicit() {
        for index in wanted.indices {
            guard index < wanted.count else { return }
            let entry = wanted[index]
            guard let target = transports.first(where: { $0.advertisement?.instanceID == entry.peer }),
                  !partitioned.contains(Pair(entry.from, target)),
                  !links.contains(where: { $0.explicit && $0.a === entry.from && $0.b === target }) else { continue }
            if let wait = backoffs[Pair(entry.from, target)], time < wait.notBefore { continue }
            let link = Link(a: entry.from, aID: entry.nextID ?? SyncConnectionID(), b: target, explicit: true)
            wanted[index].nextID = nil
            links.append(link)
            connectionsOpened += 1
            link.b.onEvent?(.connected(link.bID))
            link.a.onEvent?(.connected(link.aID))
        }
    }

    private func connectPeers() {
        connectExplicit()
        for (i, a) in transports.enumerated() {
            for b in transports[(i + 1)...] {
                guard let adA = a.advertisement, let adB = b.advertisement,
                      ignoresDocumentHash || adA.documentHash == adB.documentHash else { continue }
                let pair = Pair(a, b)
                // As over Bonjour, only the side with the smaller identifier dials.
                let aDials = adA.instanceID.uuidString < adB.instanceID.uuidString
                if (aDials ? a : b).ignored.contains((aDials ? adB : adA).instanceID) { continue }
                if partitioned.contains(pair) || connection(of: a, to: b) != nil { continue }
                if let wait = backoffs[pair], time < wait.notBefore { continue }
                let link = Link(a: a, b: b)
                links.append(link)
                connectionsOpened += 1
                a.onEvent?(.connected(link.aID))
                b.onEvent?(.connected(link.bID))
            }
        }
    }

    func close(_ id: SyncConnectionID, by closer: MockTransport?) {
        guard let index = links.firstIndex(where: { $0.aID == id || $0.bID == id }) else { return }
        let link = links.remove(at: index)
        let pair = Pair(link.a, link.b)
        var entry = backoffs[pair] ?? (ReconnectBackoff(initial: 0.05, maximum: 0.5), 0)
        entry.notBefore = time + entry.backoff.nextDelay()
        backoffs[pair] = entry
        if link.a !== closer { link.a.onEvent?(.disconnected(link.aID)) }
        if link.b !== closer { link.b.onEvent?(.disconnected(link.bID)) }
    }

    func closeLinks(of transport: MockTransport, notifySelf: Bool) {
        for link in links where link.a === transport || link.b === transport {
            close(link.a === transport ? link.aID : link.bID, by: notifySelf ? nil : transport)
        }
    }

    private func chance(_ probability: Double) -> Bool {
        probability > 0 && Double.random(in: 0..<1, using: &random) < probability
    }

    func route(_ data: Data, from sender: MockTransport, on id: SyncConnectionID) {
        guard let link = links.first(where: { $0.aID == id || $0.bID == id }) else { return }
        let target = link.a === sender ? link.b : link.a
        let targetID = link.a === sender ? link.bID : link.aID
        var frame = Frame(data: data, from: sender, to: target, toConnection: targetID)
        if let tamper { frame.data = tamper(frame) }
        log.append(frame)
        if partitioned.contains(Pair(sender, target)) || chance(chaos.drop) { return }
        if chance(chaos.disconnect) { return close(id, by: nil) }
        if chance(chaos.corrupt), !data.isEmpty {
            var bytes = [UInt8](data)
            let index = Int.random(in: 0..<bytes.count, using: &random)
            bytes[index] ^= UInt8.random(in: 1...255, using: &random)
            frame.data = Data(bytes)
        }
        if chance(chaos.truncate) { frame.data = Data(frame.data.prefix(Int.random(in: 0..<frame.data.count, using: &random))) }
        for _ in 0..<(chance(chaos.duplicate) ? 2 : 1) {
            var delay = chaos.latency
            if chaos.jitter > 0 { delay += Double.random(in: 0...chaos.jitter, using: &random) }
            if chance(chaos.reorder) { delay += 0.03 }
            order += 1
            queue.append((time + delay, order, frame))
        }
    }

    private func deliver() {
        let due = queue.filter { $0.at <= time }.sorted { ($0.at, $0.order) < ($1.at, $1.order) }
        queue.removeAll { $0.at <= time }
        for item in due where !partitioned.contains(Pair(item.frame.from, item.frame.to)) {
            // A frame for a connection that has since closed is lost with it.
            guard links.contains(where: { $0.aID == item.frame.toConnection || $0.bID == item.frame.toConnection }) else { continue }
            item.frame.to.onEvent?(.received(item.frame.toConnection, item.frame.data))
        }
    }
}
