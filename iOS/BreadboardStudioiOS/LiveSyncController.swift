import CircuitCore
import CircuitSync
import UIKit

/// Keeps the open circuit in step with the same circuit on other devices on this network.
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
    /// Another device's edits, or sync's tidied form of an edit made here.
    var onRemoteDocument: ((_ merged: CircuitDocument, _ isLocalNormalization: Bool) -> Void)?

    var summary: String {
        if !isRunning { return "Live LAN Sync is off" }
        return peers.isEmpty ? "Looking for your devices…" : "Connected to \(peers.count) peer\(peers.count == 1 ? "" : "s")"
    }

    func start(_ document: CircuitDocument) {
        if session == nil {
            let session = DocumentSyncSession(
                document: document,
                transport: BonjourSyncTransport(),
                deviceName: UIDevice.current.name
            )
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
        errorMessage = nil
        session?.start()
        session?.localDocumentDidChange(document)
        isRunning = true
        refresh()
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
        peers = session.peers.map { $0.deviceName.isEmpty ? "Unnamed device" : $0.deviceName }
        roundTrip = session.lastRoundTrip
        diagnostics = session.diagnostics
    }

    private static func message(for error: SyncError) -> String {
        switch error {
        case .authenticationFailed, .invalidAccountToken:
            "A nearby device could not be verified. Check that both use the same iCloud account."
        case .documentMismatch: "A nearby device offered a different circuit."
        case .stalePeer: "A device stopped responding."
        case .transport(let detail): "Network problem: \(detail). Check Local Network access in Settings."
        default: "Sync problem: \(String(describing: error))"
        }
    }
}
