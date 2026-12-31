import CircuitCore
import CircuitSync
import Combine
import UIKit

/// Keeps the open circuit in step with the same circuit on your other devices.
@MainActor
final class LiveSyncController: ObservableObject {
    @Published private(set) var peers: [String] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastReceived: Date?
    @Published private(set) var roundTrip: TimeInterval?
    @Published private(set) var diagnostics = SyncDiagnostics()
    @Published private(set) var isRunning = false

    private var session: DocumentSyncSession?
    private var isPushing = false
    private var joinAlerts: [UUID: UIAlertController] = [:]
    private var preferenceObserver: AnyCancellable?
    /// This app's own sessions, so it never offers to join itself.
    private(set) static var localPeerIDs: Set<UUID> = []
    /// Where to show the question when someone asks to join.
    var presenter: (() -> UIViewController?)?
    /// Another device's edits, or sync's tidied form of an edit made here.
    var onRemoteDocument: ((_ merged: CircuitDocument, _ isLocalNormalization: Bool) -> Void)?

    var connectedPeerIDs: Set<UUID> { Set(session?.peers.map(\.id) ?? []) }

    init() {
        preferenceObserver = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.session?.allowNearbyRequests = JoinPreferences.allowsRequests
            }
    }

    var summary: String {
        if !isRunning { return "Live Sync is off" }
        return peers.isEmpty ? "Looking for your devices…" : "Connected to \(peers.count) device\(peers.count == 1 ? "" : "s")"
    }

    func start(_ document: CircuitDocument) {
        if session == nil {
            wire(DocumentSyncSession(
                document: document,
                transport: SyncTransports.live(),
                deviceName: UIDevice.current.name
            ))
        }
        errorMessage = nil
        session?.start()
        session?.localDocumentDidChange(document)
        isRunning = true
        refresh()
    }

    /// Takes over a session that has already joined a host.
    func adopt(_ joined: DocumentSyncSession) {
        wire(joined)
        isRunning = true
        refresh()
    }

    private func wire(_ session: DocumentSyncSession) {
        Self.localPeerIDs.insert(session.peerID)
        session.allowNearbyRequests = JoinPreferences.allowsRequests
        session.onIncomingJoinRequest = { [weak self] info, respond in
            guard let self else { return respond(false) }
            ask(info, respond: respond)
        }
        session.onJoinRequestWithdrawn = { [weak self] info in
            self?.joinAlerts.removeValue(forKey: info.id)?.dismiss(animated: true)
        }
        session.onRemoteDocumentApplied = { [weak self] merged in
            guard let self else { return }
            if !isPushing { lastReceived = Date() }
            onRemoteDocument?(merged, isPushing)
        }
        session.onStateChange = { [weak self] state in
            if case .error(let error) = state { self?.errorMessage = Self.message(for: error) }
            self?.refresh()
        }
        session.onSyncEvent = { [weak self] event in
            switch event {
            case .errorOccurred(let error): self?.errorMessage = Self.message(for: error)
            case .peerJoined, .errorRecovered: self?.errorMessage = nil
            default: break
            }
            self?.refresh()
        }
        self.session = session
    }

    private func ask(_ info: JoinRequestInfo, respond: @escaping @Sendable (Bool) -> Void) {
        guard let presenter = presenter?(),
              !presenter.isBeingDismissed,
              !presenter.isBeingPresented,
              presenter.presentedViewController == nil else {
            return respond(false)
        }
        let title = info.documentTitle.isEmpty ? "this circuit" : "“\(info.documentTitle)”"
        let alert = UIAlertController(
            title: "“\(info.peerName)” wants to join live editing",
            message: "Allow “\(info.peerName)”, a device nearby, to view and edit \(title) with you?",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Deny", style: .cancel) { [weak self] _ in
            self?.joinAlerts[info.id] = nil
            respond(false)
        })
        alert.addAction(UIAlertAction(title: "Allow", style: .default) { [weak self] _ in
            self?.joinAlerts[info.id] = nil
            respond(true)
        })
        joinAlerts[info.id] = alert
        presenter.present(alert, animated: true)
    }

    /// Keeps the session, so edits made meanwhile keep their history for the merge.
    func stop() {
        session?.stop()
        isRunning = false
        refresh()
    }

    func documentDidChange(_ document: CircuitDocument) {
        guard isRunning, let session else { return }
        // A remote apply lands here too; the session sees no difference and sends nothing.
        let wasPushing = isPushing
        isPushing = true
        defer { isPushing = wasPushing }
        session.localDocumentDidChange(document)
    }

    func refresh() {
        guard let session else { return }
        peers = session.peers.map { peer in
            let name = peer.deviceName.isEmpty ? "Unnamed device" : peer.deviceName
            return peer.isRemote ? "\(name) · through iCloud" : name
        }
        roundTrip = session.lastRoundTrip
        diagnostics = session.diagnostics
    }

    static func message(for error: SyncError) -> String {
        switch error {
        case .authenticationFailed, .invalidAccountToken:
            "A nearby device could not be verified. Check that both use the same iCloud account."
        case .joinDenied: "The request to join was declined."
        case .joinTimedOut: "The other device didn't answer in time."
        case .invalidPublicKey: "The secure connection couldn't be set up."
        case .documentMismatch: "A nearby device offered a different circuit."
        case .stalePeer: "A device stopped responding."
        case .transport:
            "Couldn’t connect to nearby devices. Check that Wi-Fi is on and that Breadboard Studio is allowed to find devices in Settings."
        case .cloudUnavailable:
            "Couldn’t reach iCloud, so only nearby devices are syncing. Check that you’re signed in and online."
        default: "Something went wrong while syncing. Breadboard Studio will keep trying."
        }
    }
}
