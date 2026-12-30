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

    /// Empty unless a peer is connected.
    var indicatorTitle: String {
        peers.isEmpty ? "" : "\(peers.count) Peer\(peers.count == 1 ? "" : "s")"
    }

    var summary: String {
        if !isEnabled { return "Live LAN Sync is off in Settings" }
        if isPaused { return "Paused for this document" }
        if !isActive { return "Sync starts once the circuit has content" }
        if isResyncing { return "Catching up…" }
        return peers.isEmpty ? "Looking for your devices…" : "Connected to \(indicatorTitle.lowercased())"
    }
}

extension SyncError {
    var userMessage: String {
        switch self {
        case .authenticationFailed, .invalidAccountToken:
            "A nearby device could not be verified. Check that both use the same iCloud account."
        case .documentMismatch: "A nearby device offered a different circuit."
        case .stalePeer: "A device stopped responding."
        case .transport(let detail): "Network problem: \(detail). Check Local Network access in System Settings."
        default: "Sync problem: \(String(describing: self))"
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

        init(viewModel: StudioViewModel, onRemoteDocument: @escaping (CircuitDocument) -> Void) {
            self.viewModel = viewModel
            self.onRemoteDocument = onRemoteDocument
        }
    }

    typealias SessionFactory = @MainActor (CircuitDocument) -> DocumentSyncSession

    private var links: [ObjectIdentifier: Link] = [:]
    private let makeSession: SessionFactory
    private(set) var isEnabled: Bool
    /// Fired when a status may have changed.
    var onStatusChange: (() -> Void)?

    static let liveSession: SessionFactory = { document in
        DocumentSyncSession(
            document: document,
            transport: BonjourSyncTransport(),
            deviceName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        )
    }

    init(isEnabled: Bool, makeSession: @escaping SessionFactory = LiveSyncManager.liveSession) {
        self.isEnabled = isEnabled
        self.makeSession = makeSession
    }

    // MARK: - Documents

    /// - Parameter onRemoteDocument: called right after another device's edits reach the view
    ///   model, so a canvas mid-gesture never works from the older copy.
    func attach(_ viewModel: StudioViewModel, onRemoteDocument: @escaping (CircuitDocument) -> Void = { _ in }) {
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
        start(link)
    }

    func detach(_ viewModel: StudioViewModel) {
        guard let link = links.removeValue(forKey: ObjectIdentifier(viewModel)) else { return }
        viewModel.onDocumentEdited = nil
        viewModel.onDocumentReplaced = nil
        stop(link)
    }

    func stopAll() {
        links.values.forEach(stop)
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        for link in links.values {
            if enabled { start(link) } else { stop(link) }
        }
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

    func status(for viewModel: StudioViewModel) -> LiveSyncStatus {
        var status = LiveSyncStatus(isEnabled: isEnabled)
        guard let link = links[ObjectIdentifier(viewModel)] else { return status }
        status.isPaused = link.isPaused
        status.errorMessage = link.errorMessage
        status.lastReceived = link.lastReceived
        if let session = link.session {
            status.isActive = true
            status.peers = session.peers.map { $0.deviceName.isEmpty ? "Unnamed device" : $0.deviceName }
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
        link.session = session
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
        session.start()
    }

    private func stop(_ link: Link) {
        link.session?.stop()
        link.session?.onRemoteDocumentApplied = nil
        link.session?.onStateChange = nil
        link.session?.onSyncEvent = nil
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
