import AppKit
import CircuitCore
import CircuitSync

/// What the toolbar and popover show about one document.
struct LiveSyncStatus: Equatable {
    var isEnabled = true
    var isPaused = false
    /// A blank circuit nobody has touched has nothing to share yet.
    var isActive = false
    var peers: [String] = []
    var isResyncing = false
    var errorMessage: String?
    var diagnostics = SyncDiagnostics()
    var roundTrip: TimeInterval?
    var lastReceived: Date?
    var allowsRequests = true
    /// This circuit was shared by someone else, so it can't be re-shared from here.
    var isGuest = false

    /// Empty unless a peer is connected.
    var indicatorTitle: String {
        peers.isEmpty ? "" : "\(peers.count) Device\(peers.count == 1 ? "" : "s")"
    }

    var summary: String {
        if !isEnabled { return "Live Sync is off in Settings" }
        if isPaused { return "Paused for this document" }
        if !isActive { return "Sync starts once the circuit has content" }
        if isResyncing { return "Catching up…" }
        return peers.isEmpty ? "Looking for your devices…" : "Connected to \(indicatorTitle.lowercased())"
    }
}

extension SyncPeerInfo {
    var displayName: String {
        let name = deviceName.isEmpty ? "Unnamed device" : deviceName
        return isRemote ? "\(name) · through iCloud" : name
    }
}

extension SyncError {
    var userMessage: String {
        switch self {
        case .authenticationFailed, .invalidAccountToken:
            "A nearby device could not be verified. Check that both use the same iCloud account."
        case .documentMismatch: "A nearby device offered a different circuit."
        case .stalePeer: "A device stopped responding."
        case .joinDenied: "The request to join was declined."
        case .joinTimedOut: "The other device didn't answer in time."
        case .invalidPublicKey: "The secure connection couldn't be set up."
        case .transport:
            "Couldn’t connect to nearby devices. Check that Wi-Fi is on and that Breadboard Studio is allowed to find devices in System Settings."
        case .cloudUnavailable:
            "Couldn’t reach iCloud, so only nearby devices are syncing. Check that you’re signed in and online."
        default: "Something went wrong while syncing. Breadboard Studio will keep trying."
        }
    }
}

/// Runs one `DocumentSyncSession` for each open document.
///
/// Remote edits are replayed onto the undo history (see `StudioViewModel.applyRemoteDocument`),
/// so Undo only ever reverts what was done on this Mac.
@MainActor
final class LiveSyncManager {
    private final class Link {
        weak var viewModel: StudioViewModel?
        let onRemoteDocument: (CircuitDocument) -> Void
        var session: DocumentSyncSession?
        var isPaused = false
        var errorMessage: String?
        var lastReceived: Date?
        /// Set while a local edit is being handed to the session.
        var isPushing = false
        var isStarting = false
        var allowsRequests = true

        init(viewModel: StudioViewModel, onRemoteDocument: @escaping (CircuitDocument) -> Void) {
            self.viewModel = viewModel
            self.onRemoteDocument = onRemoteDocument
        }
    }

    typealias SessionFactory = @MainActor (CircuitDocument) -> DocumentSyncSession

    private var links: [ObjectIdentifier: Link] = [:]
    private let makeSession: SessionFactory
    private let makeJoiner: SessionFactory
    private(set) var isEnabled: Bool
    /// Fired when a status may have changed.
    var onStatusChange: (() -> Void)?
    /// Asks the user whether someone may join. Set before attaching documents; without it
    /// no document is open to requests.
    var onJoinRequest: ((StudioViewModel, JoinRequestInfo, @escaping @Sendable (Bool) -> Void) -> Void)?
    var onJoinRequestWithdrawn: ((JoinRequestInfo) -> Void)?
    /// A host accepted. Open its circuit and hand the session to `attach(_:joined:)`.
    var onJoinedSession: ((DocumentSyncSession) -> Void)?
    /// Looks for devices and carries this Mac's own request. It has its own blank document,
    /// so asking to join never touches an open circuit.
    private var joiner: DocumentSyncSession?

    static let liveSession: SessionFactory = { document in
        session(for: document, transport: SyncTransports.live())
    }

    /// Joining someone else's circuit only reaches devices nearby.
    static let joinerSession: SessionFactory = { document in
        session(for: document, transport: BonjourSyncTransport())
    }

    private static func session(for document: CircuitDocument, transport: any SyncTransport) -> DocumentSyncSession {
        DocumentSyncSession(
            document: document,
            transport: transport,
            deviceName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        )
    }

    /// - Parameter makeSession: replaces both kinds of session, for tests.
    init(isEnabled: Bool, makeSession: SessionFactory? = nil) {
        self.isEnabled = isEnabled
        self.makeSession = makeSession ?? LiveSyncManager.liveSession
        makeJoiner = makeSession ?? LiveSyncManager.joinerSession
    }

    // MARK: - Documents

    /// - Parameter onRemoteDocument: called right after another device's edits reach the view
    ///   model, so a canvas mid-gesture never works from the older copy.
    func attach(
        _ viewModel: StudioViewModel, onRemoteDocument: @escaping (CircuitDocument) -> Void = { _ in },
        joined: DocumentSyncSession? = nil
    ) {
        let key = ObjectIdentifier(viewModel)
        guard links[key] == nil else { return }
        let link = Link(viewModel: viewModel, onRemoteDocument: onRemoteDocument)
        links[key] = link
        viewModel.onDocumentEdited = { [weak self, weak link] in
            guard let self, let link else { return }
            documentEdited(link)
        }
        viewModel.onDocumentReplaced = { [weak self, weak link] in
            guard let self, let link else { return }
            stop(link)
            link.isPaused = false
            start(link)
            onStatusChange?()
        }
        if let joined {
            wire(joined, to: link)
            onStatusChange?()
        } else {
            start(link)
        }
    }

    /// Takes over a session that has already joined a host, with `viewModel` showing its
    /// document.
    func attach(
        _ viewModel: StudioViewModel, joined session: DocumentSyncSession,
        onRemoteDocument: @escaping (CircuitDocument) -> Void = { _ in }
    ) {
        attach(viewModel, onRemoteDocument: onRemoteDocument, joined: session)
    }

    func detach(_ viewModel: StudioViewModel) {
        guard let link = links.removeValue(forKey: ObjectIdentifier(viewModel)) else { return }
        viewModel.onDocumentEdited = nil
        viewModel.onDocumentReplaced = nil
        stop(link)
    }

    func stopAll() {
        stopBrowsing()
        links.values.forEach(stop)
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        for link in links.values {
            if enabled { start(link) } else { stop(link) }
        }
        if !enabled { stopBrowsing() }
        onStatusChange?()
    }

    func setPaused(_ paused: Bool, for viewModel: StudioViewModel) {
        guard let link = links[ObjectIdentifier(viewModel)], link.isPaused != paused else { return }
        link.isPaused = paused
        link.errorMessage = nil
        if paused {
            // The session is kept so edits made meanwhile keep their history for the merge.
            link.session?.stop()
        } else if let session = link.session {
            session.start()
        } else {
            start(link)
        }
        onStatusChange?()
    }

    func setAllowsNearbyRequests(_ allows: Bool, for viewModel: StudioViewModel) {
        guard let link = links[ObjectIdentifier(viewModel)], link.allowsRequests != allows else { return }
        link.allowsRequests = allows
        link.session?.allowNearbyRequests = allows
        onStatusChange?()
    }

    // MARK: - Joining

    var joinStatus: SyncJoinStatus { joiner?.joinStatus ?? .idle }

    /// Devices that can be asked, leaving out this app's own tabs.
    var nearbyDevices: [NearbyPeer] {
        let own = Set(links.values.compactMap { $0.session?.peerID })
        return (joiner?.nearbyPeers ?? []).filter { $0.acceptsRequests && !own.contains($0.peerID) }
    }

    var browsingError: String? {
        if case .error(let error) = joiner?.state { return error.userMessage }
        return nil
    }

    func beginBrowsing() {
        guard isEnabled, joiner == nil else { return }
        let session = makeJoiner(CircuitDocument(id: UUID()))
        session.allowNearbyRequests = false
        session.onNearbyPeersChange = { [weak self] _ in self?.onStatusChange?() }
        session.onStateChange = { [weak self] _ in self?.onStatusChange?() }
        session.onJoinStatusChange = { [weak self] status in
            guard let self else { return }
            if case .joined = status, let session = joiner {
                joiner = nil
                session.onNearbyPeersChange = nil
                session.onStateChange = nil
                session.onJoinStatusChange = nil
                onJoinedSession?(session)
            }
            onStatusChange?()
        }
        joiner = session
        session.discoverNearbyPeers()
    }

    /// Stops looking, unless a request is still waiting for its answer.
    func endBrowsing() {
        if case .waiting = joinStatus { return }
        stopBrowsing()
    }

    func requestToJoin(_ peer: NearbyPeer) {
        joiner?.requestToJoin(peer: peer)
        onStatusChange?()
    }

    func cancelJoinRequest() {
        joiner?.cancelJoinRequest()
        onStatusChange?()
    }

    private func stopBrowsing() {
        joiner?.onJoinStatusChange = nil
        joiner?.onStateChange = nil
        joiner?.onNearbyPeersChange = nil
        joiner?.stop()
        joiner = nil
    }

    func status(for viewModel: StudioViewModel) -> LiveSyncStatus {
        var status = LiveSyncStatus(isEnabled: isEnabled)
        guard let link = links[ObjectIdentifier(viewModel)] else { return status }
        status.isPaused = link.isPaused
        status.allowsRequests = link.allowsRequests
        status.errorMessage = link.errorMessage
        status.lastReceived = link.lastReceived
        if let session = link.session {
            status.isActive = true
            status.isGuest = session.isGuest
            status.peers = session.peers.map(\.displayName)
            status.isResyncing = session.state == .syncing
            status.diagnostics = session.diagnostics
            status.roundTrip = session.lastRoundTrip
        }
        return status
    }

    func session(for viewModel: StudioViewModel) -> DocumentSyncSession? {
        links[ObjectIdentifier(viewModel)]?.session
    }

    // MARK: - Sessions

    private func start(_ link: Link) {
        guard isEnabled, !link.isPaused, link.session == nil, !link.isStarting,
              let viewModel = link.viewModel, !viewModel.isUntouched else { return }
        link.isStarting = true
        defer { link.isStarting = false }
        link.errorMessage = nil

        var document = viewModel.document
        if document.id == nil {
            if viewModel.currentFileURL != nil {
                // Byte-identical copies of an older file arrive at the same identity.
                do {
                    try DocumentIdentity.ensureIdentity(of: &document)
                } catch {
                    link.errorMessage = "This circuit can't be given a sync identity."
                    return
                }
            } else {
                // Never hashed: two similar unsaved circuits must not find each other.
                document.id = UUID()
            }
            if let id = document.id { viewModel.adoptSyncIdentity(id) }
        }

        let session = makeSession(viewModel.document)
        wire(session, to: link)
        session.start()
    }

    private func wire(_ session: DocumentSyncSession, to link: Link) {
        link.session = session
        session.allowNearbyRequests = link.allowsRequests
        if onJoinRequest != nil {
            session.onIncomingJoinRequest = { [weak self, weak link] info, respond in
                guard let self, let viewModel = link?.viewModel, let onJoinRequest else { return respond(false) }
                onJoinRequest(viewModel, info, respond)
            }
            session.onJoinRequestWithdrawn = { [weak self] in self?.onJoinRequestWithdrawn?($0) }
        }
        session.onRemoteDocumentApplied = { [weak link] merged in
            guard let link, let viewModel = link.viewModel else { return }
            if link.isPushing {
                viewModel.applySyncNormalization(merged)
            } else {
                link.lastReceived = Date()
                viewModel.applyRemoteDocument(merged)
            }
            link.onRemoteDocument(viewModel.document)
        }
        session.onStateChange = { [weak self, weak link] state in
            if case .error(let error) = state { link?.errorMessage = error.userMessage }
            self?.onStatusChange?()
        }
        session.onSyncEvent = { [weak self, weak link] event in
            switch event {
            case .errorOccurred(let error): link?.errorMessage = error.userMessage
            case .peerJoined, .errorRecovered: link?.errorMessage = nil
            default: break
            }
            self?.onStatusChange?()
        }
    }

    private func stop(_ link: Link) {
        link.session?.stop()
        link.session?.onRemoteDocumentApplied = nil
        link.session?.onStateChange = nil
        link.session?.onSyncEvent = nil
        link.session?.onIncomingJoinRequest = nil
        link.session?.onJoinRequestWithdrawn = nil
        link.session = nil
        link.errorMessage = nil
        link.lastReceived = nil
    }

    private func documentEdited(_ link: Link) {
        guard let viewModel = link.viewModel else { return }
        guard let session = link.session else { return start(link) }
        // A remote apply lands here too; the session sees no difference and sends nothing.
        let wasPushing = link.isPushing
        link.isPushing = true
        defer { link.isPushing = wasPushing }
        session.localDocumentDidChange(viewModel.document)
    }
}
