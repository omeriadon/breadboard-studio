import AppKit
import CircuitCore
import CircuitSync

/// A device as the popover lists it.
struct LiveShareDevice: Equatable {
    var id: UUID
    var name: String
}

/// Someone waiting for an answer.
struct LiveShareRequest: Equatable {
    var id: UUID
    var name: String
}

/// What the toolbar and popover show about one document.
struct LiveSyncStatus: Equatable {
    var isEnabled = true
    var isPaused = false
    var devices: [LiveShareDevice] = []
    var requests: [LiveShareRequest] = []
    var errorMessage: String?

    var isOn: Bool { isEnabled && !isPaused }
    /// Whether the toolbar button is tinted.
    var isActive: Bool { isOn && !(devices.isEmpty && requests.isEmpty) }
}

extension SyncError {
    /// Only problems the user can act on are shown; everything else repairs itself.
    var userMessage: String? {
        switch self {
        case .transport:
            "Can’t reach nearby devices. Check Wi-Fi, and Local Network access in System Settings."
        case .unsupportedVersion, .newerDocument:
            "Update Breadboard Studio on both devices to share this circuit."
        default: nil
        }
    }

    /// Why a request to join didn't go through.
    var joinMessage: String {
        switch self {
        case .joinDenied: "Declined"
        case .joinTimedOut: "No answer"
        default: "Couldn’t connect"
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
        var requests: [(info: JoinRequestInfo, respond: @Sendable (Bool) -> Void)] = []
        /// Set while a local edit is being handed to the session.
        var isPushing = false
        var isStarting = false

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
    /// Someone is asking to join; show the question, then call `answer`. Set before attaching
    /// documents; without it no document is open to requests.
    var onJoinRequest: ((StudioViewModel) -> Void)?
    /// A host accepted. Open its circuit and hand the session to `attach(_:joined:)`.
    var onJoinedSession: ((DocumentSyncSession) -> Void)?
    /// A circuit could not be kept the same everywhere and is no longer shared. Offer
    /// `revert(_:to:)`.
    var onUnrecoverableError: ((StudioViewModel, CircuitDocument) -> Void)?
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
            deviceName: LiveSyncManager.deviceName,
            deviceID: DeviceIdentity.installID(hardware: hardwareID),
            removedDevices: DefaultsRemovedDeviceStore(),
            stateStore: FileSyncStateStore()
        )
    }

    private static var hardwareID: String? {
        var bytes = [UInt8](repeating: 0, count: 16)
        var wait = timespec()
        guard gethostuuid(&bytes, &wait) == 0 else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Announcing on the network makes macOS ask for permission, so it waits until this says yes.
    var allowsHosting: () -> Bool = { true }

    /// Starts every circuit that was waiting to be shared.
    func startWaiting() {
        links.values.forEach(start)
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

    /// Re-announces under the new name wherever no other device is connected or asking; a
    /// connected one sees it the next time it joins.
    func deviceNameDidChange() {
        stopBrowsing()
        for link in links.values where link.session != nil && !link.isPaused
            && link.session?.peers.isEmpty == true && link.requests.isEmpty {
            stop(link)
            start(link)
        }
    }

    static var deviceName: String {
        let mac = Host.current().localizedName ?? "Mac"
        let custom = UserDefaults.standard.string(forKey: DeviceIdentity.customNameKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? mac : DeviceIdentity.displayName(custom: custom, model: "Mac")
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

    // MARK: - Devices

    func remove(_ device: UUID, for viewModel: StudioViewModel) {
        links[ObjectIdentifier(viewModel)]?.session?.removeDevice(device)
        onStatusChange?()
    }

    func answer(_ request: UUID, allow: Bool, for viewModel: StudioViewModel) {
        guard let link = links[ObjectIdentifier(viewModel)],
              let index = link.requests.firstIndex(where: { $0.info.id == request }) else { return }
        let respond = link.requests.remove(at: index).respond
        respond(allow)
        onStatusChange?()
    }

    /// Puts back the last version every device agreed on, as one step that can be undone.
    func revert(_ viewModel: StudioViewModel, to lastGood: CircuitDocument) {
        viewModel.applyDocumentChange(lastGood)
    }

    // MARK: - Joining

    var joinStatus: SyncJoinStatus { joiner?.joinStatus ?? .idle }

    /// Devices that can be asked, leaving out this Mac and any already listed.
    var nearbyDevices: [NearbyPeer] {
        let own = links.values.compactMap(\.session)
        let ownPeers = Set(own.map(\.peerID) + [joiner?.peerID].compactMap(\.self))
        let ownDevice = joiner?.deviceID
        var seen: Set<String> = []
        return (joiner?.nearbyPeers ?? []).filter {
            $0.acceptsRequests && !ownPeers.contains($0.peerID) && $0.deviceID != ownDevice
                && seen.insert("\($0.deviceID) \($0.documentIDHash)").inserted
        }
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
        status.errorMessage = link.errorMessage
        let peers = link.session?.peers ?? []
        // Devices that would read the same are told apart, connected or asking.
        let names = DeviceIdentity.disambiguated(
            peers.map { ($0.deviceID, $0.deviceName.isEmpty ? "Device" : $0.deviceName) }
                + link.requests.map { ($0.info.deviceID, $0.info.peerName) })
        status.devices = peers.map { LiveShareDevice(id: $0.deviceID, name: names[$0.deviceID] ?? $0.deviceName) }
        status.requests = link.requests.map {
            LiveShareRequest(id: $0.info.id, name: names[$0.info.deviceID] ?? $0.info.peerName)
        }
        return status
    }

    func session(for viewModel: StudioViewModel) -> DocumentSyncSession? {
        links[ObjectIdentifier(viewModel)]?.session
    }

    // MARK: - Sessions

    private func start(_ link: Link) {
        guard isEnabled, allowsHosting(), !link.isPaused, link.session == nil, !link.isStarting,
              let viewModel = link.viewModel, !viewModel.isUntouched else { return }
        link.isStarting = true
        defer { link.isStarting = false }
        link.errorMessage = nil

        var document = viewModel.document
        if document.id == nil {
            if viewModel.currentFileURL != nil {
                // Byte-identical copies of an older file arrive at the same identity. Without
                // one the circuit just isn't shared.
                guard (try? DocumentIdentity.ensureIdentity(of: &document)) != nil else { return }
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
        if onJoinRequest != nil {
            session.onIncomingJoinRequest = { [weak self, weak link] info, respond in
                guard let self, let link, let viewModel = link.viewModel else { return respond(false) }
                link.requests.append((info, respond))
                onStatusChange?()
                onJoinRequest?(viewModel)
            }
            session.onJoinRequestWithdrawn = { [weak self, weak link] info in
                link?.requests.removeAll { $0.info.id == info.id }
                self?.onStatusChange?()
            }
        }
        session.onRemoteDocumentApplied = { [weak link] merged in
            guard let link, let viewModel = link.viewModel else { return }
            if link.isPushing {
                viewModel.applySyncNormalization(merged)
            } else {
                viewModel.applyRemoteDocument(merged)
            }
            link.onRemoteDocument(viewModel.document)
        }
        session.onUnrecoverableError = { [weak self, weak link] lastGood in
            guard let self, let link, let viewModel = link.viewModel else { return }
            link.isPaused = true
            onStatusChange?()
            onUnrecoverableError?(viewModel, lastGood)
        }
        session.onStateChange = { [weak self, weak link] state in
            if case .error(let error) = state { link?.errorMessage = error.userMessage }
            self?.onStatusChange?()
        }
        session.onSyncEvent = { [weak self, weak link] event in
            switch event {
            case .errorOccurred(let error): link?.errorMessage = error.userMessage ?? link?.errorMessage
            case .peerJoined, .errorRecovered: link?.errorMessage = nil
            case .editReplaced: link?.viewModel?.showToast("Another device changed this too. Their version was kept.")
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
        link.session?.onUnrecoverableError = nil
        link.session = nil
        link.errorMessage = nil
        link.requests = []
    }

    private func documentEdited(_ link: Link) {
        guard let viewModel = link.viewModel else { return }
        guard let session = link.session else { return start(link) }
        // A remote apply lands here too; the session sees no difference and sends nothing.
        let wasPushing = link.isPushing
        link.isPushing = true
        defer { link.isPushing = wasPushing }
        session.localDocumentDidChange(viewModel.document, restoring: viewModel.isRestoringHistory)
    }
}
