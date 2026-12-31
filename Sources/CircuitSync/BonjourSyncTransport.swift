import Foundation
import Network

/// Live LAN transport: advertises and browses `_breadboard-sync._tcp`.
///
/// iOS apps need `NSLocalNetworkUsageDescription` and the service type in `NSBonjourServices`.
/// All network callbacks run on the main queue.
@MainActor
public final class BonjourSyncTransport: SyncTransport {
    public static let serviceType = "_breadboard-sync._tcp"

    public var onEvent: ((SyncTransportEvent) -> Void)?

    private struct Link {
        var connection: NWConnection
        var assembler = SyncFrameAssembler()
        /// Set for connections this side dialled.
        var dialled: UUID?
        /// Dialled because of `connect(to:)`, whatever the identifiers' order.
        var explicit = false
        var isReady = false
    }

    private var advertisement: SyncAdvertisement?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var links: [SyncConnectionID: Link] = [:]
    /// Devices on the same document.
    private var endpoints: [UUID: NWEndpoint] = [:]
    /// Every compatible device.
    private var nearby: [UUID: (endpoint: NWEndpoint, advertisement: SyncAdvertisement)] = [:]
    private var wanted: Set<UUID> = []
    private var ignored: Set<UUID> = []
    private var results: Set<NWBrowser.Result> = []
    private var backoffs: [UUID: ReconnectBackoff] = [:]
    private var pendingRedials: [UUID: Task<Void, Never>] = [:]
    private var restartBackoff = ReconnectBackoff(initial: 0.5, maximum: 30)
    private var restart: Task<Void, Never>?

    public init() {}

    private var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }

    public func start(advertising advertisement: SyncAdvertisement) throws {
        stop()
        self.advertisement = advertisement
        do {
            try startServices(advertisement)
        } catch {
            stop()
            throw SyncError.transport(String(describing: error))
        }
    }

    private func startServices(_ advertisement: SyncAdvertisement) throws {
        let listener = try NWListener(using: parameters)
        listener.service = Self.service(for: advertisement)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { _ = self?.adopt(connection, dialled: nil) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                if case .failed(let error) = state { self?.servicesFailed(error) }
                if case .ready = state { self?.restartBackoff.reset() }
            }
        }

        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.update(results) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                if case .failed(let error) = state { self?.servicesFailed(error) }
            }
        }

        self.listener = listener
        self.browser = browser
        listener.start(queue: .main)
        browser.start(queue: .main)
    }

    private static func service(for advertisement: SyncAdvertisement) -> NWListener.Service {
        NWListener.Service(
            name: advertisement.instanceID.uuidString,
            type: serviceType,
            txtRecord: NWTXTRecord(advertisement.txtRecord).data
        )
    }

    public func update(advertising advertisement: SyncAdvertisement) {
        guard self.advertisement != nil else { return }
        self.advertisement = advertisement
        listener?.service = Self.service(for: advertisement)
        update(results)
    }

    public func connect(to peer: UUID) -> SyncConnectionID? {
        wanted.insert(peer)
        ignored.remove(peer)
        backoffs[peer] = nil
        guard let endpoint = nearby[peer]?.endpoint else { return nil }
        return adopt(NWConnection(to: endpoint, using: parameters), dialled: peer, explicit: true)
    }

    public func abandon(_ peer: UUID) {
        wanted.remove(peer)
        pendingRedials.removeValue(forKey: peer)?.cancel()
        for (id, link) in links where link.explicit && link.dialled == peer {
            links[id] = nil
            link.connection.cancel()
        }
    }

    public func ignore(_ peer: UUID) {
        ignored.insert(peer)
        wanted.remove(peer)
        pendingRedials.removeValue(forKey: peer)?.cancel()
    }

    private func servicesFailed(_ error: NWError) {
        guard let advertisement, restart == nil else { return }
        onEvent?(.failed(.transport(String(describing: error))))
        listener?.cancel()
        browser?.cancel()
        let delay = restartBackoff.nextDelay()
        restart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.restart = nil
            do { try self.startServices(advertisement) }
            catch { self.onEvent?(.failed(.transport(String(describing: error)))) }
        }
    }

    public func stop() {
        advertisement = nil
        restart?.cancel()
        restart = nil
        pendingRedials.values.forEach { $0.cancel() }
        pendingRedials = [:]
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        let open = links.values.map(\.connection)
        links = [:]
        open.forEach { $0.cancel() }
        endpoints = [:]
        nearby = [:]
        wanted = []
        ignored = []
        results = []
        backoffs = [:]
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        guard let advertisement else { return }
        self.results = results
        var found: [UUID: NWEndpoint] = [:]
        var visible: [UUID: (endpoint: NWEndpoint, advertisement: SyncAdvertisement)] = [:]
        for result in results {
            guard case .bonjour(let txt) = result.metadata,
                  let other = SyncAdvertisement(txtRecord: txt.dictionary),
                  other.protocolVersion == advertisement.protocolVersion,
                  other.instanceID != advertisement.instanceID else { continue }
            visible[other.instanceID] = (result.endpoint, other)
            if other.documentHash == advertisement.documentHash { found[other.instanceID] = result.endpoint }
        }
        let new = found.keys.filter { endpoints[$0] == nil }
        let returned = wanted.filter { visible[$0] != nil && nearby[$0] == nil }
        let changed = visible.mapValues(\.advertisement) != nearby.mapValues(\.advertisement)
        endpoints = found
        nearby = visible
        if changed { onEvent?(.nearbyChanged(visible.values.map(\.advertisement))) }
        for peer in new {
            onEvent?(.peerDiscovered(instanceID: peer))
            dial(peer)
        }
        returned.forEach(dial)
    }

    /// Only the side with the smaller identifier dials, so a pair shares one connection.
    private func dial(_ peer: UUID) {
        guard let advertisement, !ignored.contains(peer),
              !links.values.contains(where: { $0.dialled == peer }) else { return }
        let explicit = wanted.contains(peer)
        guard let endpoint = explicit ? nearby[peer]?.endpoint : endpoints[peer],
              explicit || advertisement.instanceID.uuidString < peer.uuidString else { return }
        adopt(NWConnection(to: endpoint, using: parameters), dialled: peer, explicit: explicit)
    }

    private func scheduleRedial(_ peer: UUID) {
        guard endpoints[peer] != nil || wanted.contains(peer), pendingRedials[peer] == nil else { return }
        var backoff = backoffs[peer] ?? ReconnectBackoff()
        let delay = backoff.nextDelay()
        backoffs[peer] = backoff
        pendingRedials[peer] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.pendingRedials[peer] = nil
            self.dial(peer)
        }
    }

    @discardableResult
    private func adopt(_ connection: NWConnection, dialled: UUID?, explicit: Bool = false) -> SyncConnectionID {
        let id = SyncConnectionID()
        links[id] = Link(connection: connection, dialled: dialled, explicit: explicit)
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.connectionChanged(id, to: state) }
        }
        connection.start(queue: .main)
        return id
    }

    private func connectionChanged(_ id: SyncConnectionID, to state: NWConnection.State) {
        guard let link = links[id] else { return }
        switch state {
        case .ready:
            links[id]?.isReady = true
            if let peer = link.dialled { backoffs[peer]?.reset() }
            onEvent?(.connected(id))
            receive(id)
        case .failed, .cancelled, .waiting:
            drop(id, notify: link.isReady || link.explicit)
        default:
            break
        }
    }

    private func receive(_ id: SyncConnectionID) {
        links[id]?.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, self.links[id] != nil else { return }
                if let data, !data.isEmpty {
                    do {
                        for frame in try self.links[id]?.assembler.append(data) ?? [] {
                            self.onEvent?(.received(id, frame))
                        }
                    } catch {
                        // Hand the bad bytes up so they are counted, then abandon the stream.
                        self.onEvent?(.received(id, data))
                        self.drop(id, notify: true)
                        return
                    }
                }
                if isComplete || error != nil {
                    self.drop(id, notify: true)
                } else {
                    self.receive(id)
                }
            }
        }
    }

    private func drop(_ id: SyncConnectionID, notify: Bool) {
        guard let link = links.removeValue(forKey: id) else { return }
        link.connection.cancel()
        if notify { onEvent?(.disconnected(id)) }
        if let peer = link.dialled { scheduleRedial(peer) }
    }

    public func send(_ frame: Data, to connection: SyncConnectionID) {
        links[connection]?.connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            MainActor.assumeIsolated { self?.drop(connection, notify: true) }
        })
    }

    public func disconnect(_ connection: SyncConnectionID) {
        drop(connection, notify: false)
    }
}
