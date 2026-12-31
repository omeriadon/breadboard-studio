import CircuitCore
import CircuitSync
import Foundation
import Testing

let accountToken = Data(repeating: 7, count: 32)
let otherAccountToken = Data(repeating: 9, count: 32)

func fixedID(_ n: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!
}

enum Fixture {
    static let documentID = fixedID(999)

    static func component(_ n: Int, x: Int? = nil) -> ComponentInstance {
        ComponentInstance(id: fixedID(n), typeID: "resistor", label: "R\(n)", position: GridPoint(x: x ?? n, y: 0))
    }

    static func wire(_ n: Int, from: Int = 1, to: Int = 2) -> Wire {
        Wire(id: fixedID(n), start: .componentPin(componentID: fixedID(from), pinID: "a"),
             end: .componentPin(componentID: fixedID(to), pinID: "b"))
    }

    static func board(_ n: Int) -> BreadboardInstance {
        BreadboardInstance(id: fixedID(n), kind: .half400, label: "BB\(n)", position: .zero)
    }

    static func document() -> CircuitDocument {
        CircuitDocument(
            title: "Secret Blinker",
            breadboards: [board(100)],
            components: [component(1), component(2), component(3)],
            wires: [wire(10), wire(11, from: 2, to: 3)],
            id: documentID)
    }
}

/// A device: its session and the host's copy of the document.
@MainActor
final class Peer {
    let network: MockSyncNetwork
    let transport: MockTransport
    let session: DocumentSyncSession
    var document: CircuitDocument
    var events: [SyncSessionEvent] = []
    var applied = 0
    var lastGood: CircuitDocument?
    var gaveUp: Bool { lastGood != nil }

    init(
        _ n: Int, on network: MockSyncNetwork, document: CircuitDocument = Fixture.document(),
        token: Data = accountToken, persisted: DocumentSyncState? = nil, transport: MockTransport? = nil,
        debounce: TimeInterval = 0.02, device: UUID? = nil, removed: (any RemovedDeviceStore)? = nil,
        states: (any SyncStateStore)? = nil
    ) {
        var configuration = SyncSessionConfiguration()
        configuration.usesTimers = false
        configuration.debounceInterval = debounce
        configuration.heartbeatInterval = 0.3
        configuration.staleTimeout = 2.5
        configuration.handshakeRetryInterval = 0.15
        configuration.gapGracePeriod = 0.06
        configuration.resyncRetryInterval = 0.3
        self.network = network
        self.transport = transport ?? network.makeTransport()
        self.document = document
        session = DocumentSyncSession(
            document: document, transport: self.transport,
            identity: StaticAccountTokenProvider(token: token),
            peerID: fixedID(5000 + n), deviceName: "Device \(n)", persistedState: persisted,
            deviceID: device ?? fixedID(7000 + n), removedDevices: removed, stateStore: states,
            configuration: configuration, now: { [unowned network] in network.time })
        session.onRemoteDocumentApplied = { [unowned self] document in
            self.document = document
            self.applied += 1
            // A real host reports the change straight back; it must not echo.
            self.session.localDocumentDidChange(document)
        }
        session.onSyncEvent = { [unowned self] in self.events.append($0) }
        session.onUnrecoverableError = { [unowned self] in self.lastGood = $0 }
        network.attach(session)
        network.keep(self)
        session.start()
    }

    func edit(_ change: (inout CircuitDocument) -> Void) {
        change(&document)
        session.localDocumentDidChange(document)
    }

    func move(_ n: Int, to x: Int) {
        edit { document in
            guard let i = document.components.firstIndex(where: { $0.id == fixedID(n) }) else { return }
            document.components[i].position.x = x
        }
    }

    func x(_ n: Int) -> Int? { document.component(id: fixedID(n))?.position.x }

    var joined: Int { session.peers.count }
}

@MainActor
final class MemorySyncStateStore: SyncStateStore {
    private var saved: [UUID: (document: CircuitDocument, state: DocumentSyncState)] = [:]

    func state(for document: CircuitDocument) -> DocumentSyncState? {
        document.id.flatMap { saved[$0] }.flatMap { $0.document == document ? $0.state : nil }
    }

    func save(_ state: DocumentSyncState, for document: CircuitDocument) {
        if let id = document.id { saved[id] = (document, state) }
    }
}

@MainActor
func converged(_ peers: [Peer]) -> Bool {
    guard let first = peers.first else { return true }
    return peers.allSatisfy {
        $0.session.stateDigest == first.session.stateDigest
            && $0.document == first.document
            && $0.document == $0.session.document
    }
}

/// Brings peers up on a calm network and waits for them to authenticate.
@MainActor
func connectedPair(chaos: Chaos = .calm, seed: UInt64 = 1) -> (MockSyncNetwork, Peer, Peer) {
    let network = MockSyncNetwork(seed: seed)
    let mac = Peer(1, on: network)
    let pad = Peer(2, on: network)
    network.advance(upTo: 3) { mac.joined == 1 && pad.joined == 1 }
    network.chaos = chaos
    return (network, mac, pad)
}

@MainActor
func expectConvergence(_ network: MockSyncNetwork, _ peers: [Peer], within limit: TimeInterval = 30,
                       sourceLocation: SourceLocation = #_sourceLocation) {
    // Let queued edits leave before looking, so peers cannot match by not having sent yet.
    network.advance(by: 0.1)
    let done = network.advance(upTo: limit) { converged(peers) }
    #expect(done, "peers did not converge", sourceLocation: sourceLocation)
}
