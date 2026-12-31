import Foundation

/// Connects directly to nearby devices and through iCloud to the rest of the user's own, using
/// the direct connection whenever there is one.
@MainActor
public final class CombinedSyncTransport: SyncTransport {
    public var onEvent: ((SyncTransportEvent) -> Void)?

    private let nearby: any SyncTransport
    private let remote: CloudRelayTransport
    /// Authenticated direct connections.
    private var direct: [SyncConnectionID: UUID] = [:]

    public init(nearby: any SyncTransport, remote: CloudRelayTransport) {
        self.nearby = nearby
        self.remote = remote
    }

    public func start(advertising advertisement: SyncAdvertisement) throws {
        direct = [:]
        nearby.onEvent = { [weak self] event in
            if case .disconnected(let id) = event {
                self?.onEvent?(event)
                self?.release(id)
            } else {
                self?.onEvent?(event)
            }
        }
        remote.onEvent = { [weak self] in self?.onEvent?($0) }
        try nearby.start(advertising: advertisement)
        try remote.start(advertising: advertisement)
    }

    public func update(advertising advertisement: SyncAdvertisement) {
        nearby.update(advertising: advertisement)
        remote.update(advertising: advertisement)
    }

    public func stop() {
        nearby.stop()
        remote.stop()
        nearby.onEvent = nil
        remote.onEvent = nil
        direct = [:]
    }

    public func send(_ frame: Data, to connection: SyncConnectionID) {
        if remote.owns(connection) {
            remote.send(frame, to: connection)
        } else {
            nearby.send(frame, to: connection)
        }
    }

    public func disconnect(_ connection: SyncConnectionID) {
        if remote.owns(connection) {
            remote.disconnect(connection)
        } else {
            nearby.disconnect(connection)
            release(connection)
        }
    }

    /// Asking to join someone else's circuit only works with a device nearby.
    public func connect(to peer: UUID) -> SyncConnectionID? { nearby.connect(to: peer) }

    public func abandon(_ peer: UUID) { nearby.abandon(peer) }

    public func ignore(_ peer: UUID) {
        nearby.ignore(peer)
        remote.ignore(peer)
    }

    public func timing(for connection: SyncConnectionID) -> SyncLinkTiming? {
        remote.timing(for: connection) ?? nearby.timing(for: connection)
    }

    public func isRemote(_ connection: SyncConnectionID) -> Bool { remote.owns(connection) }

    public func peerConnected(_ peerID: UUID, on connection: SyncConnectionID) {
        guard !remote.owns(connection) else { return }
        direct[connection] = peerID
        remote.suppress(peerID)
    }

    private func release(_ connection: SyncConnectionID) {
        guard let peer = direct.removeValue(forKey: connection), !direct.values.contains(peer) else { return }
        remote.resume(peer)
    }
}
