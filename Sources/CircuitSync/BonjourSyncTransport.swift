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
        var isReady = false
    }

    private var advertisement: SyncAdvertisement?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var links: [SyncConnectionID: Link] = [:]
    private var endpoints: [UUID: NWEndpoint] = [:]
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
        listener.service = NWListener.Service(
            name: advertisement.instanceID.uuidString,
            type: Self.serviceType,
            txtRecord: NWTXTRecord(advertisement.txtRecord).data
        )
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.adopt(connection, dialled: nil) }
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
        backoffs = [:]
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        guard let advertisement else { return }
        var found: [UUID: NWEndpoint] = [:]
        for result in results {
            guard case .bonjour(let txt) = result.metadata,
                  txt["docHash"] == advertisement.documentHash,
                  txt["proto"] == String(advertisement.protocolVersion),
                  let peer = txt["peer"].flatMap(UUID.init(uuidString:)),
                  peer != advertisement.instanceID else { continue }
            found[peer] = result.endpoint
        }
        let new = found.keys.filter { endpoints[$0] == nil }
        endpoints = found
        for peer in new {
            onEvent?(.peerDiscovered(instanceID: peer))
            dial(peer)
        }
    }

    /// Only the side with the smaller identifier dials, so a pair shares one connection.
    private func dial(_ peer: UUID) {
        guard let advertisement, let endpoint = endpoints[peer],
              advertisement.instanceID.uuidString < peer.uuidString,
              !links.values.contains(where: { $0.dialled == peer }) else { return }
        adopt(NWConnection(to: endpoint, using: parameters), dialled: peer)
    }

    private func scheduleRedial(_ peer: UUID) {
        guard endpoints[peer] != nil, pendingRedials[peer] == nil else { return }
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

    private func adopt(_ connection: NWConnection, dialled: UUID?) {
        let id = SyncConnectionID()
        links[id] = Link(connection: connection, dialled: dialled)
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.connectionChanged(id, to: state) }
        }
        connection.start(queue: .main)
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
            drop(id, notify: link.isReady)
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
