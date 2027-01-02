import CircuitCore
import CircuitSync
import Combine
import UIKit

/// Keeps the open circuit in step with the same circuit on other devices.
@MainActor
final class LiveSyncController: ObservableObject {
    struct Device: Identifiable, Equatable {
        var id: UUID
        var name: String
    }

    @Published private(set) var devices: [Device] = []
    /// People waiting for an answer.
    @Published private(set) var requests: [Device] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var isRunning = false
    /// Sharing was switched off for this circuit.
    @Published var isPaused = false

    private var session: DocumentSyncSession?
    private var isPushing = false
    private var pending: [(info: JoinRequestInfo, respond: @Sendable (Bool) -> Void)] = []
    private var joinAlerts: [UUID: UIAlertController] = [:]
    private var preferenceObserver: AnyCancellable?
    /// This app's own sessions, so it never offers to join itself.
    private(set) static var localPeerIDs: Set<UUID> = []
    /// Where to show the question when someone asks to join.
    var presenter: (() -> UIViewController?)?
    /// Another device's edits, or sync's tidied form of an edit made here.
    var onRemoteDocument: ((_ merged: CircuitDocument, _ isLocalNormalization: Bool) -> Void)?
    /// Puts back the last version every device agreed on.
    var onRevert: ((CircuitDocument) -> Void)?
    var onEditReplaced: (() -> Void)?

    var connectedDeviceIDs: Set<UUID> { Set(devices.map(\.id)) }
    /// Whether the toolbar button is tinted.
    var isActive: Bool { isRunning && !(devices.isEmpty && requests.isEmpty) }

    init() {
        preferenceObserver = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.session?.allowNearbyRequests = JoinPreferences.allowsRequests
                self?.session?.deviceName = ThisDevice.name
            }
    }

    static func makeSession(for document: CircuitDocument, transport: any SyncTransport) -> DocumentSyncSession {
        DocumentSyncSession(
            document: document,
            transport: transport,
            deviceName: ThisDevice.name,
            deviceID: ThisDevice.id,
            removedDevices: DefaultsRemovedDeviceStore(),
            stateStore: FileSyncStateStore()
        )
    }

    func start(_ document: CircuitDocument) {
        if session == nil {
            wire(Self.makeSession(for: document, transport: SyncTransports.live()))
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
            guard let self else { return }
            joinAlerts.removeValue(forKey: info.id)?.dismiss(animated: true)
            pending.removeAll { $0.info.id == info.id }
            refresh()
        }
        session.onRemoteDocumentApplied = { [weak self] merged in
            guard let self else { return }
            onRemoteDocument?(merged, isPushing)
        }
        session.onUnrecoverableError = { [weak self] lastGood in
            guard let self else { return }
            isPaused = true
            isRunning = false
            refresh()
            offerRevert(to: lastGood)
        }
        session.onStateChange = { [weak self] state in
            if case .error(let error) = state { self?.errorMessage = Self.message(for: error) }
            self?.refresh()
        }
        session.onSyncEvent = { [weak self] event in
            switch event {
            case .errorOccurred(let error):
                if let message = Self.message(for: error) { self?.errorMessage = message }
            case .peerJoined, .errorRecovered: self?.errorMessage = nil
            case .editReplaced: self?.onEditReplaced?()
            default: break
            }
            self?.refresh()
        }
        self.session = session
    }

    // MARK: - Devices

    /// The question stays in the sheet as well, so one that can't be shown now isn't lost.
    private func ask(_ info: JoinRequestInfo, respond: @escaping @Sendable (Bool) -> Void) {
        pending.append((info, respond))
        refresh()
        guard let presenter = presentableController() else { return }
        let name = requests.first { $0.id == info.id }?.name ?? info.peerName
        let title = info.documentTitle.isEmpty ? "this circuit" : "“\(info.documentTitle)”"
        let alert = UIAlertController(
            title: "“\(name)” wants to join",
            message: "Allow viewing and editing \(title)?",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Decline", style: .cancel) { [weak self] _ in
            self?.answer(info.id, allow: false)
        })
        alert.addAction(UIAlertAction(title: "Allow", style: .default) { [weak self] _ in
            self?.answer(info.id, allow: true)
        })
        joinAlerts[info.id] = alert
        presenter.present(alert, animated: true)
    }

    func answer(_ request: UUID, allow: Bool) {
        joinAlerts.removeValue(forKey: request)?.dismiss(animated: true)
        guard let index = pending.firstIndex(where: { $0.info.id == request }) else { return }
        let respond = pending.remove(at: index).respond
        respond(allow)
        refresh()
    }

    func remove(_ device: UUID) {
        session?.removeDevice(device)
        refresh()
    }

    private func presentableController() -> UIViewController? {
        guard let controller = presenter?(), !controller.isBeingDismissed, !controller.isBeingPresented,
              controller.presentedViewController == nil else { return nil }
        return controller
    }

    private func offerRevert(to lastGood: CircuitDocument) {
        Task { [weak self] in
            // A sheet on its way in or out would swallow the alert.
            while self != nil, self?.presentableController() == nil {
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard let self, let presenter = presentableController() else { return }
            let alert = UIAlertController(
                title: "Live Share stopped",
                message: "This circuit couldn’t be kept the same on all your devices.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Keep Current", style: .cancel))
            alert.addAction(UIAlertAction(title: "Revert to Last Good Version", style: .default) { [weak self] _ in
                self?.onRevert?(lastGood)
            })
            presenter.present(alert, animated: true)
        }
    }

    // MARK: - Lifecycle

    /// Keeps the session, so edits made meanwhile keep their history for the merge.
    func stop() {
        session?.stop()
        isRunning = false
        pending = []
        refresh()
    }

    func documentDidChange(_ document: CircuitDocument, restoring: Bool = false) {
        guard let session else { return }
        // A remote apply lands here too; the session sees no difference and sends nothing.
        let wasPushing = isPushing
        isPushing = true
        defer { isPushing = wasPushing }
        session.localDocumentDidChange(document, restoring: restoring)
    }

    func refresh() {
        guard let session else { return }
        let peers = session.peers
        // Devices that would read the same are told apart, connected or asking.
        let names = DeviceIdentity.disambiguated(
            peers.map { ($0.deviceID, $0.deviceName.isEmpty ? "Device" : $0.deviceName) }
                + pending.map { ($0.info.deviceID, $0.info.peerName) })
        let newDevices = peers.map { Device(id: $0.deviceID, name: names[$0.deviceID] ?? $0.deviceName) }
        let newRequests = pending.map {
            Device(id: $0.info.id, name: names[$0.info.deviceID] ?? $0.info.peerName)
        }
        if devices != newDevices { devices = newDevices }
        if requests != newRequests { requests = newRequests }
    }

    /// Only problems the user can act on are shown; everything else repairs itself.
    static func message(for error: SyncError) -> String? {
        switch error {
        case .transport: "Can’t reach nearby devices. Check Wi-Fi, and Local Network access in Settings."
        case .unsupportedVersion, .newerDocument: "Update Breadboard Studio on both devices to share this circuit."
        default: nil
        }
    }
}
