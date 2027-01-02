import CircuitCore
import CryptoKit
import Foundation

public struct SyncPeerInfo: Hashable, Sendable, Identifiable {
    /// Identifies one session; a new one after every relaunch.
    public var id: UUID
    public var deviceName: String
    /// Identifies the installation, and stays the same across sessions, relaunches and routes.
    public var deviceID: UUID
    /// Reached through iCloud rather than directly.
    public var isRemote: Bool

    public init(id: UUID, deviceName: String, deviceID: UUID? = nil, isRemote: Bool = false) {
        self.id = id
        self.deviceName = deviceName
        self.deviceID = deviceID ?? id
        self.isRemote = isRemote
    }
}

/// Someone on the network asking to edit this document.
public struct JoinRequestInfo: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var peerID: UUID
    /// Chosen by the requesting device; it is not verified.
    public var peerName: String
    public var documentTitle: String
    public var deviceID: UUID
}

/// Where this session's own request to join another device stands.
public enum SyncJoinStatus: Equatable, Sendable {
    case idle
    case waiting(UUID)
    case joined(UUID)
    /// A refusal is `.joinDenied`; silence is `.joinTimedOut`.
    case failed(UUID, SyncError)
}

public enum SyncSessionState: Equatable, Sendable {
    case stopped
    case searching
    case connected(peers: [SyncPeerInfo])
    case syncing
    case error(SyncError)
}

public enum SyncResyncReason: String, Sendable {
    case sequenceGap, digestMismatch, corruptFrame

    var error: SyncError {
        switch self {
        case .sequenceGap: .missingFrames
        case .digestMismatch: .divergedState
        case .corruptFrame: .invalidPayload
        }
    }
}

public enum SyncSessionEvent: Equatable, Sendable {
    case peerDiscovered(UUID)
    case peerJoined(SyncPeerInfo)
    case peerLeft(SyncPeerInfo)
    case conflictResolved(SyncKey)
    /// Something edited here was displaced by another device that hadn't seen the edit.
    case editReplaced(SyncKey)
    case resyncTriggered(SyncResyncReason)
    case errorRecovered(SyncError)
    case errorOccurred(SyncError)
}

public struct SyncDiagnostics: Equatable, Sendable {
    public var deltasSent = 0
    public var deltasReceived = 0
    public var conflictsResolved = 0
    public var resyncsTriggered = 0
    public var corruptFramesDropped = 0
    public var authFailures = 0

    public init() {}
}

public struct SyncSessionConfiguration: Sendable {
    /// How long local edits are gathered before sending. Zero sends immediately.
    public var debounceInterval: TimeInterval = 0.02
    public var heartbeatInterval: TimeInterval = 1
    public var staleTimeout: TimeInterval = 5
    public var handshakeRetryInterval: TimeInterval = 0.5
    public var handshakeAttempts = 10
    /// How long a join request waits for the host to answer.
    public var joinTimeout: TimeInterval = 30
    /// Unanswered requests a host will hold at once.
    public var maximumPendingJoinRequests = 4
    /// How long a missing sequence number may still arrive out of order.
    public var gapGracePeriod: TimeInterval = 0.1
    public var resyncRetryInterval: TimeInterval = 0.5
    public var tombstoneTTL: TimeInterval = DocumentSyncState.defaultTombstoneTTL
    /// Turn off to drive the session with `tick()` under a virtual clock.
    public var usesTimers = true

    public init() {}
}

/// Keeps one open document in step with the same document on nearby devices.
@MainActor
public final class DocumentSyncSession {
    public let peerID: UUID
    /// Changes only when this session joins another device's document.
    public private(set) var documentID: UUID?
    /// Sent to devices that connect from now on.
    public var deviceName: String {
        didSet { if deviceName != oldValue { refreshAdvertisement() } }
    }
    public let deviceID: UUID
    public var configuration: SyncSessionConfiguration

    public private(set) var state: SyncSessionState = .stopped {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    public private(set) var diagnostics = SyncDiagnostics()
    /// Seconds between sending the latest acknowledged delta and hearing it was applied.
    public private(set) var lastRoundTrip: TimeInterval?

    public var onRemoteDocumentApplied: ((CircuitDocument) -> Void)?
    public var onSyncEvent: ((SyncSessionEvent) -> Void)?
    /// The devices could not be brought to the same circuit, and sharing has stopped. Carries
    /// the last version they all agreed on.
    public var onUnrecoverableError: ((_ lastGood: CircuitDocument) -> Void)?
    public var onStateChange: ((SyncSessionState) -> Void)?

    /// Whether other people on the network may ask to edit this document. Requests also need
    /// `onIncomingJoinRequest`, since someone has to answer them.
    public var allowNearbyRequests = true {
        didSet { if allowNearbyRequests != oldValue { allowNearbyRequestsChanged() } }
    }
    /// Asks the user. Call the closure once with the answer.
    public var onIncomingJoinRequest: ((JoinRequestInfo, @escaping @Sendable (Bool) -> Void) -> Void)? {
        didSet { refreshAdvertisement() }
    }
    /// The requester gave up or the request expired, so any prompt for it can be dismissed.
    public var onJoinRequestWithdrawn: ((JoinRequestInfo) -> Void)?
    public private(set) var nearbyPeers: [NearbyPeer] = [] {
        didSet { if nearbyPeers != oldValue { onNearbyPeersChange?(nearbyPeers) } }
    }
    public var onNearbyPeersChange: (([NearbyPeer]) -> Void)?
    public private(set) var joinStatus = SyncJoinStatus.idle {
        didSet { if joinStatus != oldValue { onJoinStatusChange?(joinStatus) } }
    }
    public var onJoinStatusChange: ((SyncJoinStatus) -> Void)?
    /// This session is editing a document that a host shared with it.
    public var isGuest: Bool { grants.values.contains { !$0.peerIsGuest } }

    public var document: CircuitDocument { merger.document }
    public var syncState: DocumentSyncState { merger.state }
    public var stateDigest: Data {
        var copy = merger
        return copy.digest()
    }
    /// The same, kept until the next change.
    private func digest() -> Data { merger.digest() }
    /// One entry per connected device, however many connections and routes it has. A device
    /// with a direct connection counts as direct.
    public var peers: [SyncPeerInfo] {
        var byDevice: [UUID: SyncPeerInfo] = [:]
        let ready = links.values.filter(\.isReady).sorted {
            $0.isRemote == $1.isRemote ? $0.lastReceived > $1.lastReceived : !$0.isRemote
        }
        for link in ready {
            guard let info = link.info, info.deviceID != deviceID, byDevice[info.deviceID] == nil else { continue }
            byDevice[info.deviceID] = info
        }
        return byDevice.values.sorted { $0.deviceID.uuidString < $1.deviceID.uuidString }
    }

    private struct Link {
        let id: SyncConnectionID
        /// The order connections opened in, so that a run can be replayed exactly.
        var order = 0
        /// Set by the transport for connections slower than the usual ones.
        var timing: SyncLinkTiming?
        var isRemote = false
        let myNonce = SyncAuth.randomBytes(SyncAuth.nonceLength)
        var peerNonce: Data?
        /// A join request is unanswered on this connection; no handshake runs meanwhile.
        var awaitingApproval = false
        /// Host side: the request waiting for the user.
        var request: (info: JoinRequestInfo, publicKey: Data, at: TimeInterval)?
        /// Guest side: the document being joined, until the handshake confirms the key.
        var joiningDocumentID: UUID?
        var peerID: UUID?
        var deviceID: UUID?
        var deviceName = ""
        /// The digests at the last mismatching heartbeat, and how long both have stood still.
        var stuck: (mine: Data, theirs: Data, count: Int)?
        var key: SymmetricKey?
        /// The peer has proven it holds the account token.
        var verified: Bool { key != nil }
        /// The peer has accepted our proof.
        var accepted = false
        var isReady = false
        /// Set once refused; the link lingers briefly so the refusal and our proof arrive.
        var closingSince: TimeInterval?

        var sendSequence: UInt64 = 0
        /// When each unacknowledged delta left.
        var sentAt: [UInt64: TimeInterval] = [:]
        var highestReceived: UInt64 = 0
        var missing: [UInt64: TimeInterval] = [:]

        var lastReceived: TimeInterval
        var lastHeartbeat: TimeInterval
        var lastHandshake: TimeInterval
        var handshakeAttempts = 1
        var digestMismatches = 0
        /// Set from the moment a resync is requested until the full state arrives.
        var resync: (reason: SyncResyncReason, sentAt: TimeInterval)?

        var device: UUID? { deviceID ?? peerID }
        var info: SyncPeerInfo? {
            peerID.map { SyncPeerInfo(id: $0, deviceName: deviceName, deviceID: deviceID, isRemote: isRemote) }
        }
    }

    /// A secret agreed with one device through an approved join. Kept in memory only.
    private struct Grant {
        var secret: Data
        /// True on the host's side; false for the host, seen from the guest.
        var peerIsGuest: Bool
        var deviceID: UUID
    }

    private struct PendingJoin {
        var peerID: UUID
        var key: Curve25519.KeyAgreement.PrivateKey
        var connection: SyncConnectionID
        var startedAt: TimeInterval
    }

    private let identity: any AccountIdentityProvider
    private let transport: any SyncTransport
    private let now: () -> TimeInterval
    private var merger: DocumentSyncMerger
    private var links: [SyncConnectionID: Link] = [:]
    private var linksOpened = 0
    private var linkIDs: [SyncConnectionID] { links.values.sorted { $0.order < $1.order }.map(\.id) }
    /// Devices removed during this session, to tell this account's other devices about.
    private var revoked: Set<UUID> = []
    private var restored: Set<UUID> = []
    private var unsaved = false
    private var lastSave: TimeInterval = 0
    /// What this session held before adopting a host's document, until the join completes.
    private var beforeJoin: (documentID: UUID?, merger: DocumentSyncMerger)?
    /// Peer nonces already used, by connection, to refuse replayed handshakes.
    private var usedNonces: [Data: SyncConnectionID] = [:]
    private var dirty: Set<SyncKey> = []
    private var dirtySince: TimeInterval?
    private let removedDevices: any RemovedDeviceStore
    private let stateStore: (any SyncStateStore)?
    private var lastGoodDocument: CircuitDocument
    private var isRunning = false
    private var fatalError: SyncError?
    private var lastPrune: TimeInterval = 0
    private var timer: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var grants: [UUID: Grant] = [:]
    private var pendingJoin: PendingJoin?
    private var advertisement: SyncAdvertisement?
    private var visible: [SyncAdvertisement] = []
    /// Advertised by a guest in place of the document's hash, so that the host's other
    /// devices, which don't share a secret with it, never try to connect.
    private let privateHash = SyncAuth.randomBytes(8).map { String(format: "%02x", $0) }.joined()

    public init(
        document: CircuitDocument,
        documentID: UUID? = nil,
        transport: any SyncTransport,
        identity: any AccountIdentityProvider = UbiquitousKVSAccountTokenProvider(),
        peerID: UUID = UUID(),
        deviceName: String = ProcessInfo.processInfo.hostName,
        persistedState: DocumentSyncState? = nil,
        deviceID: UUID = UUID(),
        removedDevices: (any RemovedDeviceStore)? = nil,
        stateStore: (any SyncStateStore)? = nil,
        configuration: SyncSessionConfiguration = SyncSessionConfiguration(),
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        var document = document
        if let documentID { document.id = documentID }
        self.documentID = document.id
        self.transport = transport
        self.identity = identity
        self.peerID = peerID
        self.deviceName = deviceName
        self.deviceID = deviceID
        self.removedDevices = removedDevices ?? MemoryRemovedDeviceStore()
        self.stateStore = stateStore
        self.configuration = configuration
        self.now = now
        merger = DocumentSyncMerger(
            document: document, peerID: peerID, persisted: persistedState ?? stateStore?.state(for: document))
        lastGoodDocument = merger.document
    }

    // MARK: Lifecycle

    public func start() {
        guard !isRunning else { return }
        fatalError = nil
        lastGoodDocument = merger.document
        guard documentID != nil else { return fail(.missingDocumentID) }
        do {
            _ = try identity.accountToken()
            transport.onEvent = { [weak self] in self?.handle($0) }
            isRunning = true
            refreshState()
            let advertisement = makeAdvertisement()
            self.advertisement = advertisement
            try transport.start(advertising: advertisement)
            for (host, grant) in grants where !grant.peerIsGuest && !isRemoved(grant.deviceID) {
                _ = transport.connect(to: host)
            }
        } catch {
            isRunning = false
            return fail(error as? SyncError ?? .transport(String(describing: error)))
        }
        if configuration.usesTimers {
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled, let self else { return }
                    self.tick()
                }
            }
        }
    }

    public func stop() {
        flush()
        persist()
        cancelJoinRequest()
        let unanswered = links.values.compactMap { $0.request?.info }
        isRunning = false
        timer?.cancel()
        timer = nil
        debounce?.cancel()
        debounce = nil
        transport.stop()
        transport.onEvent = nil
        links = [:]
        visible = []
        nearbyPeers = []
        state = .stopped
        unanswered.forEach { onJoinRequestWithdrawn?($0) }
    }

    /// Saves the edit history beside the document it describes.
    public func persist() {
        // A blank session only looking for devices has nothing worth keeping.
        guard !merger.state.records.isEmpty, pendingJoin == nil, onRemoteDocumentApplied != nil else { return }
        unsaved = false
        stateStore?.save(merger.state, for: merger.document)
    }

    // MARK: Removing

    /// Disconnects a device at once and keeps it out until it asks to join and is approved.
    public func removeDevice(_ device: UUID) {
        let passOn = !isGuest && !isRemoved(device)
        if let documentID { removedDevices.insert(device, in: documentID) }
        // A guest keeps its grant for a removed host, so it never starts sharing that circuit on.
        grants = grants.filter { !($0.value.deviceID == device && $0.value.peerIsGuest) }
        if passOn {
            revoked.insert(device)
            restored.remove(device)
            tellOwnDevices(NoticeMessage(removed: false, revoked: [device]), except: device)
        }
        for id in linkIDs {
            guard let link = links[id], link.device == device else { continue }
            if let request = link.request {
                deny(id, "The request was declined.")
                onJoinRequestWithdrawn?(request.info)
                continue
            }
            if link.isReady {
                send(.error, NoticeMessage(removed: true), on: id)
                if let info = link.info { onSyncEvent?(.peerLeft(info)) }
            }
            if let peer = link.peerID { transport.ignore(peer) }
            // Lingers just long enough for the notice to leave.
            links[id]?.isReady = false
            links[id]?.closingSince = now()
        }
        refreshState()
    }

    /// Another of this account's devices on this circuit, as opposed to a guest or a host.
    private func isOwnDevice(_ link: Link) -> Bool {
        link.isReady && link.peerID.map { grants[$0] == nil } == true && !isGuest
    }

    private func tellOwnDevices(_ notice: NoticeMessage, except device: UUID) {
        for id in linkIDs {
            guard let link = links[id], isOwnDevice(link), link.device != device else { continue }
            send(.error, notice, on: id)
        }
    }

    private func isRemoved(_ device: UUID) -> Bool {
        documentID.map { removedDevices.contains(device, in: $0) } ?? false
    }

    private func fail(_ error: SyncError) {
        fatalError = error
        state = .error(error)
        onSyncEvent?(.errorOccurred(error))
    }

    // MARK: Joining

    /// Looks for every Breadboard Studio device on the network. Results arrive in
    /// `nearbyPeers`.
    public func discoverNearbyPeers() {
        start()
        refreshNearby()
    }

    /// Asks `peer` to let this session edit its document. If the host agrees, this session's
    /// content is replaced by the host's; none of it is ever sent. On refusal or silence the
    /// session is left as it was.
    public func requestToJoin(peer: NearbyPeer) {
        guard isRunning, peer.peerID != peerID else { return }
        cancelJoinRequest()
        guard let connection = transport.connect(to: peer.peerID) else {
            transport.abandon(peer.peerID)
            joinStatus = .failed(peer.peerID, .transport("that device is no longer reachable"))
            return
        }
        pendingJoin = PendingJoin(
            peerID: peer.peerID, key: Curve25519.KeyAgreement.PrivateKey(),
            connection: connection, startedAt: now())
        joinStatus = .waiting(peer.peerID)
    }

    public func cancelJoinRequest() {
        guard let join = pendingJoin else { return }
        endJoin(join)
        joinStatus = .idle
    }

    private func endJoin(_ join: PendingJoin) {
        pendingJoin = nil
        if let beforeJoin {
            documentID = beforeJoin.documentID
            merger = beforeJoin.merger
            self.beforeJoin = nil
        }
        grants[join.peerID] = nil
        transport.abandon(join.peerID)
        if links[join.connection] != nil {
            transport.disconnect(join.connection)
            remove(join.connection)
        }
    }

    private func failJoin(_ error: SyncError) {
        guard let join = pendingJoin else { return }
        endJoin(join)
        joinStatus = .failed(join.peerID, error)
        onSyncEvent?(.errorOccurred(error))
    }

    private var acceptsJoinRequests: Bool {
        allowNearbyRequests && onIncomingJoinRequest != nil && !isGuest
    }

    private func allowNearbyRequestsChanged() {
        if !allowNearbyRequests {
            for id in linkIDs {
                guard let info = links[id]?.request?.info else { continue }
                deny(id, "This device isn't accepting join requests.")
                onJoinRequestWithdrawn?(info)
            }
        }
        refreshAdvertisement()
    }

    private func makeAdvertisement() -> SyncAdvertisement {
        SyncAdvertisement(
            instanceID: peerID,
            documentHash: isGuest ? privateHash : documentID.map(DocumentIdentity.advertisementHash) ?? privateHash,
            deviceName: deviceName,
            documentTitle: merger.document.title,
            acceptsJoin: acceptsJoinRequests,
            deviceID: deviceID)
    }

    private func refreshAdvertisement() {
        guard isRunning else { return }
        let next = makeAdvertisement()
        guard next != advertisement else { return }
        advertisement = next
        transport.update(advertising: next)
    }

    private func refreshNearby() {
        let own = documentID.map(DocumentIdentity.advertisementHash)
        nearbyPeers = visible
            .filter { $0.instanceID != peerID }
            .map {
                NearbyPeer(
                    peerID: $0.instanceID, deviceName: $0.deviceName ?? "", documentTitle: $0.documentTitle,
                    documentIDHash: $0.documentHash, isSameDocument: $0.documentHash == own,
                    acceptsRequests: $0.acceptsJoin, deviceID: $0.deviceID ?? $0.instanceID)
            }
            .sorted { ($0.deviceName, $0.peerID.uuidString) < ($1.deviceName, $1.peerID.uuidString) }
    }

    /// Host side. Nothing about the document leaves until the user agrees.
    private func receiveJoinRequest(_ message: JoinRequestMessage, on id: SyncConnectionID) {
        guard let link = links[id], !link.isReady, !link.awaitingApproval else { return }
        // Joining is for people nearby; iCloud only ever carries the user's own devices.
        guard !link.isRemote else { return drop(id) }
        guard message.peerID != peerID else { return drop(id) }
        links[id]?.lastReceived = now()
        guard acceptsJoinRequests, let handler = onIncomingJoinRequest else {
            return deny(id, "This device isn't accepting join requests.")
        }
        guard message.publicKey.count == 32 else {
            diagnostics.authFailures += 1
            onSyncEvent?(.errorOccurred(.invalidPublicKey))
            return deny(id, "The request's key was not valid.")
        }
        let device = message.deviceID ?? message.peerID
        // A device asking again replaces its earlier question.
        for other in linkIDs where other != id && links[other]?.request?.info.deviceID == device {
            drop(other)
        }
        let requests = links.values.compactMap { $0.request?.info }
        // Nobody may borrow the identifier of a device that is already connected.
        let impersonates = links.values.contains {
            $0.isReady && $0.peerID == message.peerID && grants[message.peerID] == nil
        }
        guard !impersonates, !requests.contains(where: { $0.peerID == message.peerID }),
              requests.count < configuration.maximumPendingJoinRequests else {
            return deny(id, "This device is busy. Try again.")
        }
        let name = String(message.peerName.prefix(64))
        let info = JoinRequestInfo(
            id: id.rawValue, peerID: message.peerID, peerName: name.isEmpty ? "Unnamed device" : name,
            documentTitle: merger.document.title, deviceID: device)
        links[id]?.deviceID = device
        links[id]?.awaitingApproval = true
        links[id]?.request = (info, message.publicKey, now())
        links[id]?.peerID = message.peerID
        links[id]?.deviceName = name
        handler(info) { [weak self] allow in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.answer(id, allow: allow) }
            } else {
                Task { @MainActor in self?.answer(id, allow: allow) }
            }
        }
    }

    private func answer(_ id: SyncConnectionID, allow: Bool) {
        guard isRunning, let link = links[id], let request = link.request, let documentID else { return }
        guard allow, acceptsJoinRequests else { return deny(id, "The request was declined.") }
        let key = Curve25519.KeyAgreement.PrivateKey()
        let guest = request.info.peerID
        do {
            grants[guest] = Grant(
                secret: try SyncAuth.joinSecret(
                    privateKey: key, remotePublicKey: request.publicKey,
                    documentID: documentID, guestID: guest, hostID: peerID),
                peerIsGuest: true, deviceID: request.info.deviceID)
        } catch {
            diagnostics.authFailures += 1
            onSyncEvent?(.errorOccurred(.invalidPublicKey))
            return deny(id, "The request's key was not valid.")
        }
        removedDevices.remove(request.info.deviceID, from: documentID)
        if revoked.remove(request.info.deviceID) != nil {
            restored.insert(request.info.deviceID)
            tellOwnDevices(
                NoticeMessage(removed: false, restored: [request.info.deviceID]), except: request.info.deviceID)
        }
        send(.joinAccepted, JoinAcceptedMessage(
            peerID: peerID, peerName: deviceName,
            publicKey: key.publicKey.rawRepresentation, documentID: documentID, deviceID: deviceID
        ), on: id)
        restartHandshake(on: id)
    }

    private func deny(_ id: SyncConnectionID, _ reason: String) {
        send(.joinDenied, JoinDeniedMessage(reason: reason), on: id)
        links[id]?.request = nil
        links[id]?.closingSince = now()
    }

    /// Guest side. The document is only replaced once the handshake proves both ends derived
    /// the same secret.
    private func receiveJoinAccepted(_ message: JoinAcceptedMessage, on id: SyncConnectionID) {
        guard let join = pendingJoin, join.connection == id, links[id]?.awaitingApproval == true else { return }
        guard message.peerID == join.peerID else { return failJoin(.authenticationFailed("a different device answered")) }
        do {
            grants[join.peerID] = Grant(
                secret: try SyncAuth.joinSecret(
                    privateKey: join.key, remotePublicKey: message.publicKey,
                    documentID: message.documentID, guestID: peerID, hostID: join.peerID),
                peerIsGuest: false, deviceID: message.deviceID ?? join.peerID)
            removedDevices.remove(message.deviceID ?? join.peerID, from: message.documentID)
        } catch {
            diagnostics.authFailures += 1
            return failJoin(.invalidPublicKey)
        }
        links[id]?.joiningDocumentID = message.documentID
        restartHandshake(on: id)
    }

    private func restartHandshake(on id: SyncConnectionID) {
        let time = now()
        links[id]?.request = nil
        links[id]?.awaitingApproval = false
        links[id]?.peerNonce = nil
        links[id]?.handshakeAttempts = 1
        links[id]?.lastHandshake = time
        links[id]?.lastReceived = time
        sendHello(on: id)
    }

    private func adoptHostDocument(_ hostDocumentID: UUID, on id: SyncConnectionID) {
        beforeJoin = (documentID, merger)
        for other in linkIDs where other != id {
            transport.disconnect(other)
            remove(other)
        }
        debounce?.cancel()
        debounce = nil
        dirty = []
        dirtySince = nil
        documentID = hostDocumentID
        merger = DocumentSyncMerger(emptyDocumentID: hostDocumentID, peerID: peerID)
    }

    private func token(for peer: UUID) throws -> Data {
        try grants[peer]?.secret ?? identity.accountToken()
    }

    // MARK: Local edits

    /// Call after every local edit. Passing a document that was just delivered by
    /// `onRemoteDocumentApplied` sends nothing.
    public func localDocumentDidChange(_ document: CircuitDocument) {
        localDocumentDidChange(document, restoring: false)
    }

    /// - Parameter restoring: the change came from undo or redo, so another device's edit
    ///   of the same thing that hasn't arrived yet should win over it.
    public func localDocumentDidChange(_ document: CircuitDocument, restoring: Bool) {
        let keys = merger.applyLocal(document, restoring: restoring)
        // An undo can be turned down altogether, which leaves nothing to send and a document
        // still to be put right.
        defer {
            var expected = document
            expected.id = merger.document.id
            if merger.document != expected { onRemoteDocumentApplied?(merger.document) }
        }
        guard !keys.isEmpty else { return }
        dirty.formUnion(keys)
        unsaved = true
        refreshAdvertisement()
        if dirtySince == nil { dirtySince = now() }
        if configuration.debounceInterval <= 0 {
            flush()
        } else if configuration.usesTimers, debounce == nil {
            debounce = Task { [weak self, interval = configuration.debounceInterval] in
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        }
    }

    /// Sends pending local edits now.
    public func flush() {
        debounce?.cancel()
        debounce = nil
        dirtySince = nil
        guard !dirty.isEmpty else { return }
        let records = dirty.sorted().compactMap { merger.state.record(for: $0) }
        dirty = []
        let message = StateMessage(records: records, digest: digest())
        for id in linkIDs where links[id]?.isReady == true {
            guard send(.delta, message, on: id) else { continue }
            diagnostics.deltasSent += 1
            guard let sequence = links[id]?.sendSequence else { continue }
            if (links[id]?.sentAt.count ?? 0) >= 64 { links[id]?.sentAt = [:] }
            links[id]?.sentAt[sequence] = now()
        }
    }

    // MARK: Timers

    /// Drives debouncing, handshake retries, heartbeats, stale-peer detection and resyncs.
    public func tick() {
        guard isRunning else { return }
        let time = now()
        if let dirtySince, time - dirtySince >= configuration.debounceInterval { flush() }
        if let join = pendingJoin, time - join.startedAt >= configuration.joinTimeout { failJoin(.joinTimedOut) }

        dropSupersededLinks(at: time)

        for id in linkIDs {
            guard var link = links[id] else { continue }
            let retryInterval = link.timing?.handshakeRetryInterval ?? configuration.handshakeRetryInterval
            if let since = link.closingSince {
                if time - since >= retryInterval { drop(id) }
                continue
            }
            if link.awaitingApproval {
                if let request = link.request, time - request.at >= configuration.joinTimeout {
                    drop(id)
                }
                continue
            }
            if !link.isReady {
                guard time - link.lastHandshake >= retryInterval else { continue }
                if link.handshakeAttempts >= link.timing?.handshakeAttempts ?? configuration.handshakeAttempts {
                    drop(id, error: .stalePeer)
                    continue
                }
                link.handshakeAttempts += 1
                link.lastHandshake = time
                links[id] = link
                sendHello(on: id)
                if link.verified, let echo = link.peerNonce { send(.authOK, AuthOKMessage(echo: echo), on: id) }
                continue
            }
            if time - link.lastReceived >= link.timing?.staleTimeout ?? configuration.staleTimeout {
                drop(id, error: .stalePeer)
                continue
            }
            if time - link.lastHeartbeat >= link.timing?.heartbeatInterval ?? configuration.heartbeatInterval {
                links[id]?.lastHeartbeat = time
                // Pending edits would make the digest look divergent to the peer.
                flush()
                send(.heartbeat, HeartbeatMessage(digest: digest()), on: id)
            }
            let gapGrace = link.timing?.gapGracePeriod ?? configuration.gapGracePeriod
            if link.missing.values.contains(where: { time - $0 >= gapGrace }) {
                links[id]?.missing = [:]
                requestResync(on: id, reason: .sequenceGap)
            }
            if let resync = links[id]?.resync,
               time - resync.sentAt >= link.timing?.resyncRetryInterval ?? configuration.resyncRetryInterval {
                links[id]?.resync = (resync.reason, time)
                send(.resyncRequest, EmptyMessage(), on: id)
            }
        }

        // So that a crash or a forced quit doesn't forget what was edited and deleted.
        if unsaved, time - lastSave >= 5 {
            lastSave = time
            persist()
        }

        if time - lastPrune >= 60 {
            lastPrune = time
            merger.pruneTombstones(ttl: configuration.tombstoneTTL)
        }
    }

    /// A device that reconnected leaves its old connection behind. Once that one falls
    /// silent there is no reason to wait for it to time out.
    private func dropSupersededLinks(at time: TimeInterval) {
        func isQuiet(_ link: Link) -> Bool {
            time - link.lastReceived >= (link.timing?.heartbeatInterval ?? configuration.heartbeatInterval) * 1.5
        }
        let ready = links.values.filter(\.isReady).sorted { $0.order < $1.order }
        for link in ready where isQuiet(link) {
            if ready.contains(where: { $0.id != link.id && $0.device == link.device && !isQuiet($0) }) {
                drop(link.id)
            }
        }
    }

    // MARK: Transport events

    private func handle(_ event: SyncTransportEvent) {
        guard isRunning else { return }
        switch event {
        case .peerDiscovered(let id):
            onSyncEvent?(.peerDiscovered(id))
        case .connected(let id):
            let time = now()
            linksOpened += 1
            links[id] = Link(
                id: id, order: linksOpened, timing: transport.timing(for: id), isRemote: transport.isRemote(id),
                lastReceived: time, lastHeartbeat: time, lastHandshake: time)
            if let join = pendingJoin, join.connection == id {
                links[id]?.awaitingApproval = true
                send(.joinRequest, JoinRequestMessage(
                    peerID: peerID, peerName: deviceName,
                    publicKey: join.key.publicKey.rawRepresentation, deviceID: deviceID
                ), on: id)
            } else {
                sendHello(on: id)
            }
        case .disconnected(let id):
            remove(id)
            if pendingJoin?.connection == id { failJoin(.transport("the connection closed")) }
        case .nearbyChanged(let advertisements):
            visible = advertisements
            refreshNearby()
        case .received(let id, let data):
            guard let link = links[id], link.closingSince == nil else { return }
            do { try receive(data, on: id) }
            catch { dropFrame(error as? SyncError ?? .invalidPayload, on: id) }
        case .failed(let error):
            onSyncEvent?(.errorOccurred(error))
        }
    }

    private func dropFrame(_ error: SyncError, on id: SyncConnectionID) {
        diagnostics.corruptFramesDropped += 1
        onSyncEvent?(.errorOccurred(error))
        if links[id]?.isReady == true { requestResync(on: id, reason: .corruptFrame) }
    }

    private func drop(_ id: SyncConnectionID, error: SyncError? = nil) {
        guard links[id] != nil else { return }
        transport.disconnect(id)
        if let error { onSyncEvent?(.errorOccurred(error)) }
        remove(id)
        if pendingJoin?.connection == id { failJoin(error ?? .authenticationFailed("rejected")) }
    }

    private func remove(_ id: SyncConnectionID) {
        guard let link = links.removeValue(forKey: id) else { return }
        if link.isReady, let info = link.info { onSyncEvent?(.peerLeft(info)) }
        if let request = link.request { onJoinRequestWithdrawn?(request.info) }
        refreshState()
    }

    private func refreshState() {
        guard isRunning else { return }
        if links.values.contains(where: { $0.isReady && $0.resync != nil }) {
            state = .syncing
        } else {
            let peers = peers
            state = peers.isEmpty ? .searching : .connected(peers: peers)
        }
    }

    // MARK: Sending

    private func sendHello(on id: SyncConnectionID) {
        guard let link = links[id], let documentID = link.joiningDocumentID ?? documentID else { return }
        send(.hello, HelloMessage(
            peerID: peerID, deviceName: deviceName,
            documentHash: DocumentIdentity.advertisementHash(for: documentID),
            nonce: link.myNonce, deviceID: deviceID
        ), on: id)
    }

    @discardableResult
    private func send(_ type: SyncMessageType, _ message: some Encodable, on id: SyncConnectionID) -> Bool {
        guard var link = links[id] else { return false }
        do {
            var payload = try SyncCoding.encode(message)
            if type == .delta || type == .fullState { payload = SyncCoding.packed(payload) }
            var sequence: UInt64 = 0
            if type.isSealed {
                guard let key = link.key, let remote = link.peerID else { return false }
                link.sendSequence += 1
                sequence = link.sendSequence
                links[id] = link
                let sealed = try AES.GCM.seal(
                    payload, using: key,
                    authenticating: Self.associatedData(type, sequence, from: peerID, to: remote)
                )
                guard let combined = sealed.combined else { throw SyncError.invalidPayload }
                payload = combined
            }
            transport.send(try SyncFrame(type: type, sequence: sequence, payload: payload).encoded(), to: id)
            return true
        } catch {
            onSyncEvent?(.errorOccurred(error as? SyncError ?? .invalidPayload))
            return false
        }
    }

    private static func associatedData(_ type: SyncMessageType, _ sequence: UInt64, from: UUID, to: UUID) -> Data {
        var data = Data([type.rawValue])
        data.appendBigEndian(sequence)
        data.append(Data("\(from.uuidString)>\(to.uuidString)".utf8))
        return data
    }

    private func requestResync(on id: SyncConnectionID, reason: SyncResyncReason) {
        guard links[id]?.isReady == true, links[id]?.resync == nil else { return }
        links[id]?.resync = (reason, now())
        diagnostics.resyncsTriggered += 1
        onSyncEvent?(.resyncTriggered(reason))
        send(.resyncRequest, EmptyMessage(), on: id)
        refreshState()
    }

    private func sendFullState(on id: SyncConnectionID, isReply: Bool) {
        send(.fullState, StateMessage(records: merger.state.sortedRecords(), digest: digest(), isReply: isReply), on: id)
    }

    // MARK: Receiving

    private func receive(_ data: Data, on id: SyncConnectionID) throws {
        let frame = try SyncFrame.decode(data)
        // Only the answer to a join request matters until there is one.
        if links[id]?.awaitingApproval == true, frame.type != .joinAccepted, frame.type != .joinDenied { return }
        switch frame.type {
        case .joinRequest:
            try receiveJoinRequest(SyncCoding.decode(JoinRequestMessage.self, from: frame.payload), on: id)
        case .joinAccepted:
            try receiveJoinAccepted(SyncCoding.decode(JoinAcceptedMessage.self, from: frame.payload), on: id)
        case .joinDenied:
            let message = try SyncCoding.decode(JoinDeniedMessage.self, from: frame.payload)
            // Unauthenticated, so it only ever answers a pending request.
            if pendingJoin?.connection == id { failJoin(.joinDenied(message.reason)) }
        case .hello:
            try receiveHello(SyncCoding.decode(HelloMessage.self, from: frame.payload), on: id)
        case .challenge:
            try receiveChallenge(SyncCoding.decode(ChallengeMessage.self, from: frame.payload), on: id)
        case .authOK:
            let message = try SyncCoding.decode(AuthOKMessage.self, from: frame.payload)
            guard message.echo == links[id]?.myNonce else { return }
            links[id]?.accepted = true
            links[id]?.lastReceived = now()
            becomeReadyIfPossible(id)
        case .authReject:
            let message = try SyncCoding.decode(AuthRejectMessage.self, from: frame.payload)
            // Unauthenticated, so it cannot be allowed to end an established connection.
            guard links[id]?.isReady == false else { return }
            if message.reason == .removed {
                if let peer = links[id]?.peerID { transport.ignore(peer) }
                return drop(id)
            }
            drop(id, error: message.reason == .wrongDocument
                 ? .documentMismatch : .authenticationFailed("rejected by peer"))
        default:
            try receiveSealed(frame, on: id)
        }
    }

    private func receiveHello(_ hello: HelloMessage, on id: SyncConnectionID) throws {
        guard let link = links[id], let documentID = link.joiningDocumentID ?? documentID else { return }
        guard hello.peerID != peerID else { return drop(id) }
        guard hello.nonce.count == SyncAuth.nonceLength else { throw SyncError.invalidPayload }
        guard hello.documentHash == DocumentIdentity.advertisementHash(for: documentID) else {
            return refuse(id, .wrongDocument, error: .documentMismatch)
        }
        if let owner = usedNonces[hello.nonce], owner != id {
            return reject(id, "replayed nonce")
        }
        // A connection's handshake parameters never change once seen.
        if let known = link.peerNonce, known != hello.nonce { return }
        if usedNonces.count >= 4096 { usedNonces = [:] }
        usedNonces[hello.nonce] = id
        links[id]?.peerNonce = hello.nonce
        links[id]?.peerID = hello.peerID
        links[id]?.deviceID = hello.deviceID
        links[id]?.deviceName = String(hello.deviceName.prefix(64))
        links[id]?.lastReceived = now()
        if isRemoved(hello.deviceID ?? hello.peerID) { return turnAway(id, hello.peerID) }

        let token = try token(for: hello.peerID)
        send(.challenge, ChallengeMessage(
            peerID: peerID, deviceName: deviceName, echo: hello.nonce, nonce: link.myNonce,
            proof: SyncAuth.proof(
                token: token, documentID: documentID,
                verifierNonce: hello.nonce, proverNonce: link.myNonce,
                proverID: peerID, verifierID: hello.peerID),
            deviceID: deviceID
        ), on: id)
        if link.isReady { send(.authOK, AuthOKMessage(echo: hello.nonce), on: id) }
    }

    private func receiveChallenge(_ challenge: ChallengeMessage, on id: SyncConnectionID) throws {
        guard let link = links[id], let documentID = link.joiningDocumentID ?? documentID else { return }
        guard challenge.peerID != peerID else { return drop(id) }
        guard challenge.echo == link.myNonce else { return reject(id, "stale challenge") }
        if let owner = usedNonces[challenge.nonce], owner != id { return reject(id, "replayed nonce") }
        if let known = link.peerNonce, known != challenge.nonce { return }
        let token = try token(for: challenge.peerID)
        guard SyncAuth.verify(
            challenge.proof, token: token, documentID: documentID,
            verifierNonce: link.myNonce, proverNonce: challenge.nonce,
            proverID: challenge.peerID, verifierID: peerID
        ) else { return reject(id, "account token mismatch") }

        usedNonces[challenge.nonce] = id
        links[id]?.peerNonce = challenge.nonce
        links[id]?.peerID = challenge.peerID
        links[id]?.deviceID = challenge.deviceID
        links[id]?.deviceName = String(challenge.deviceName.prefix(64))
        if isRemoved(challenge.deviceID ?? challenge.peerID) { return turnAway(id, challenge.peerID) }
        links[id]?.key = SyncAuth.sessionKey(token: token, documentID: documentID, nonces: (link.myNonce, challenge.nonce))
        links[id]?.lastReceived = now()
        send(.authOK, AuthOKMessage(echo: challenge.nonce), on: id)
        becomeReadyIfPossible(id)
    }

    private func turnAway(_ id: SyncConnectionID, _ peer: UUID) {
        guard links[id]?.isReady == false, links[id]?.closingSince == nil else { return }
        transport.ignore(peer)
        send(.authReject, AuthRejectMessage(reason: .removed), on: id)
        links[id]?.closingSince = now()
    }

    private func reject(_ id: SyncConnectionID, _ reason: String) {
        diagnostics.authFailures += 1
        refuse(id, .authentication, error: .authenticationFailed(reason))
    }

    private func refuse(_ id: SyncConnectionID, _ reason: AuthRejectMessage.Reason, error: SyncError) {
        onSyncEvent?(.errorOccurred(error))
        // A stray handshake message does not end a connection that already authenticated.
        guard links[id]?.isReady == false else { return }
        send(.authReject, AuthRejectMessage(reason: reason), on: id)
        links[id]?.closingSince = now()
        if pendingJoin?.connection == id { failJoin(error) }
    }

    private func becomeReadyIfPossible(_ id: SyncConnectionID) {
        guard let link = links[id], link.verified, link.accepted, !link.isReady, let info = link.info else { return }
        // A reconnect can arrive before the old connection is noticed to be gone.
        for other in links.values where other.id != id && other.isReady && other.peerID == info.id {
            // A direct connection is never given up for one through iCloud.
            if link.isRemote && !other.isRemote { return drop(id) }
            drop(other.id)
        }
        links[id]?.isReady = true
        links[id]?.lastHeartbeat = now()
        if let joined = link.joiningDocumentID {
            links[id]?.joiningDocumentID = nil
            adoptHostDocument(joined, on: id)
        }
        transport.peerConnected(info.id, on: id)
        onSyncEvent?(.peerJoined(info))
        refreshState()
        if isOwnDevice(links[id]!), !revoked.isEmpty || !restored.isEmpty {
            send(.error, NoticeMessage(
                removed: false, revoked: revoked.sorted { $0.uuidString < $1.uuidString },
                restored: restored.sorted { $0.uuidString < $1.uuidString }), on: id)
        }
        sendFullState(on: id, isReply: false)
    }

    private func receiveSealed(_ frame: SyncFrame, on id: SyncConnectionID) throws {
        // Data can overtake the handshake; anything missed is recovered by the full state.
        guard let link = links[id], let key = link.key, let remote = link.peerID else { return }
        let payload: Data
        do {
            payload = try AES.GCM.open(
                AES.GCM.SealedBox(combined: frame.payload), using: key,
                authenticating: Self.associatedData(frame.type, frame.sequence, from: remote, to: peerID))
        } catch {
            throw SyncError.decryptionFailed
        }

        guard accept(sequence: frame.sequence, on: id) else { return }
        links[id]?.lastReceived = now()
        // Only a peer that accepted our proof sends sealed data.
        links[id]?.accepted = true
        becomeReadyIfPossible(id)

        switch frame.type {
        case .delta:
            let message = try SyncCoding.decode(StateMessage.self, from: SyncCoding.unpacked(payload))
            guard isReadable(message.records, on: id) else { return }
            diagnostics.deltasReceived += 1
            apply(message.records, from: id)
            send(.ack, AckMessage(sequence: frame.sequence), on: id)
        case .fullState:
            let message = try SyncCoding.decode(StateMessage.self, from: SyncCoding.unpacked(payload))
            guard isReadable(message.records, on: id) else { return }
            apply(message.records, from: id)
            if let join = pendingJoin, join.connection == id {
                pendingJoin = nil
                beforeJoin = nil
                lastGoodDocument = merger.document
                refreshAdvertisement()
                joinStatus = .joined(join.peerID)
            }
            if let resync = links[id]?.resync {
                links[id]?.resync = nil
                onSyncEvent?(.errorRecovered(resync.reason.error))
                refreshState()
            }
            links[id]?.missing = [:]
            links[id]?.digestMismatches = 0
            if !message.isReply, digest() != message.digest { sendFullState(on: id, isReply: true) }
        case .resyncRequest:
            flush()
            sendFullState(on: id, isReply: false)
        case .heartbeat:
            let message = try SyncCoding.decode(HeartbeatMessage.self, from: payload)
            if message.digest == digest() {
                links[id]?.digestMismatches = 0
                links[id]?.stuck = nil
                lastGoodDocument = merger.document
            } else {
                if isStuck(id, theirs: message.digest) { return giveUp() }
                links[id]?.digestMismatches += 1
                // One mismatch is normal while a delta is still in flight.
                if (links[id]?.digestMismatches ?? 0) >= 2 {
                    links[id]?.digestMismatches = 0
                    requestResync(on: id, reason: .digestMismatch)
                }
            }
        case .ack:
            let message = try SyncCoding.decode(AckMessage.self, from: payload)
            if let sent = links[id]?.sentAt.removeValue(forKey: message.sequence) {
                lastRoundTrip = max(0, now() - sent)
            }
        case .error:
            let notice = try SyncCoding.decode(NoticeMessage.self, from: payload)
            if notice.removed {
                // The other side removed this device: don't go back to it.
                transport.ignore(remote)
                return drop(id)
            }
            // Only this account's own devices may say who else stays out.
            guard let link = links[id], isOwnDevice(link), let documentID else { break }
            for device in notice.restored ?? [] { removedDevices.remove(device, from: documentID) }
            for device in notice.revoked ?? [] where device != deviceID && device != link.device {
                removeDevice(device)
            }
        case .hello, .challenge, .authOK, .authReject, .joinRequest, .joinAccepted, .joinDenied:
            break
        }
    }

    /// Editing moves the digests, so only a disagreement that stands still across several
    /// heartbeats, and therefore across resyncs, is one that can't be repaired.
    private func isStuck(_ id: SyncConnectionID, theirs: Data) -> Bool {
        let mine = digest()
        var count = 1
        if let stuck = links[id]?.stuck, stuck.mine == mine, stuck.theirs == theirs { count = stuck.count + 1 }
        links[id]?.stuck = (mine, theirs, count)
        return count >= 8
    }

    private func giveUp() {
        let lastGood = lastGoodDocument
        onSyncEvent?(.errorOccurred(.divergedState))
        stop()
        onUnrecoverableError?(lastGood)
    }

    /// Refuses replayed sequence numbers and notes the ones skipped over.
    private func accept(sequence: UInt64, on id: SyncConnectionID) -> Bool {
        guard var link = links[id] else { return false }
        if sequence > link.highestReceived {
            let gap = sequence - link.highestReceived - 1
            if gap > 0 {
                if gap <= 256 {
                    for missing in (link.highestReceived + 1)..<sequence { link.missing[missing] = now() }
                } else {
                    link.missing[sequence - 1] = -.infinity
                }
            }
            link.highestReceived = sequence
        } else if link.missing.removeValue(forKey: sequence) == nil {
            return false
        }
        links[id] = link
        return true
    }

    /// Guests share a secret with the host only, so the host passes edits between them and
    /// everyone else.
    private func relay(_ keys: [SyncKey], from source: SyncConnectionID) {
        func isGuestLink(_ link: Link) -> Bool { link.peerID.flatMap { grants[$0]?.peerIsGuest } == true }
        guard !keys.isEmpty, let origin = links[source] else { return }
        let targets = linkIDs.filter { id in
            guard id != source, let link = links[id], link.isReady else { return false }
            return isGuestLink(origin) || isGuestLink(link)
        }
        guard !targets.isEmpty else { return }
        flush()
        let message = StateMessage(records: keys.compactMap { merger.state.record(for: $0) }, digest: digest())
        for id in targets { send(.delta, message, on: id) }
    }

    /// A circuit from a newer app can't be saved faithfully here, so sharing with that
    /// device ends before any of it arrives.
    private func isReadable(_ records: [SyncRecord], on id: SyncConnectionID) -> Bool {
        let newer = records.contains {
            guard $0.key == SyncKey(.scalar, "schemaVersion"), let value = $0.value,
                  let version = try? SyncCoding.decode(Int.self, from: value) else { return false }
            return version > CircuitDocument.currentSchemaVersion
        }
        guard newer else { return true }
        if let peer = links[id]?.peerID { transport.ignore(peer) }
        drop(id, error: .newerDocument)
        return false
    }

    private func apply(_ records: [SyncRecord], from source: SyncConnectionID) {
        let before = merger.document
        let result = merger.merge(records)
        if result.rejected > 0 {
            diagnostics.corruptFramesDropped += 1
            onSyncEvent?(.errorOccurred(.invalidPayload))
        }
        for key in result.conflicts {
            diagnostics.conflictsResolved += 1
            onSyncEvent?(.conflictResolved(key))
        }
        for key in result.replaced { onSyncEvent?(.editReplaced(key)) }
        if !result.changed.isEmpty { unsaved = true }
        if merger.document != before {
            refreshAdvertisement()
            onRemoteDocumentApplied?(merger.document)
        }
        relay(result.changed, from: source)
    }
}
