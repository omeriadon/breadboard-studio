import CircuitCore
import CircuitSync
import SwiftUI
import UIKit

/// Whether other people on this network may ask to edit the open circuit.
enum JoinPreferences {
    static let allowsRequestsKey = "allowNearbyJoinRequests"

    static var allowsRequests: Bool {
        UserDefaults.standard.object(forKey: allowsRequestsKey) as? Bool ?? true
    }
}

/// Looks for nearby devices and carries this device's own request to join one. It has its own
/// blank document, so asking to join never touches an open circuit.
@MainActor
final class NearbyJoinModel: ObservableObject {
    @Published private(set) var peers: [NearbyPeer] = []
    @Published private(set) var status = SyncJoinStatus.idle
    @Published private(set) var errorMessage: String?

    /// A host accepted. The receiver owns the session from here.
    var onJoined: ((DocumentSyncSession) -> Void)?
    private var session: DocumentSyncSession?

    func start() {
        guard session == nil, StudioSettings.shared.liveLANSync else { return }
        let session = DocumentSyncSession(
            document: CircuitDocument(id: UUID()),
            transport: BonjourSyncTransport(),
            deviceName: UIDevice.current.name
        )
        session.allowNearbyRequests = false
        session.onNearbyPeersChange = { [weak self] peers in self?.peers = peers }
        session.onStateChange = { [weak self] state in
            if case .error(let error) = state { self?.errorMessage = LiveSyncController.message(for: error) }
        }
        session.onJoinStatusChange = { [weak self] status in
            guard let self else { return }
            self.status = status
            guard case .joined = status, let joined = self.session else { return }
            self.session = nil
            joined.onNearbyPeersChange = nil
            joined.onStateChange = nil
            joined.onJoinStatusChange = nil
            onJoined?(joined)
        }
        self.session = session
        errorMessage = nil
        session.discoverNearbyPeers()
    }

    func stop() {
        session?.onJoinStatusChange = nil
        session?.onStateChange = nil
        session?.onNearbyPeersChange = nil
        session?.stop()
        session = nil
        peers = []
        status = .idle
    }

    func request(_ peer: NearbyPeer) { session?.requestToJoin(peer: peer) }

    func cancelRequest() { session?.cancelJoinRequest() }
}

/// The nearby devices and the "Allow Nearby Requests" switch, shared by both join screens.
struct NearbyJoinSections: View {
    @ObservedObject var model: NearbyJoinModel
    /// Devices already connected to the open circuit.
    var connected: Set<UUID> = []
    @AppStorage(JoinPreferences.allowsRequestsKey) private var allowsRequests = true

    private var listed: [NearbyPeer] {
        model.peers.filter {
            $0.acceptsRequests && !connected.contains($0.peerID) && !LiveSyncController.localPeerIDs.contains($0.peerID)
        }
    }

    var body: some View {
        Section {
            if !StudioSettings.shared.liveLANSync {
                Text("Turn on Live LAN Sync in Settings to join other devices.")
                    .foregroundStyle(.secondary)
            } else {
                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                ForEach(listed) { row($0) }
                if listed.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Searching…").foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Nearby on Local Network")
        } footer: {
            Text("The other device needs a circuit open and Allow Nearby Requests on.")
        }

        Section {
            Toggle("Allow Nearby Requests", isOn: $allowsRequests)
        } footer: {
            Text("Others on this network can see the open circuit’s name and ask to join.")
        }
    }

    private func row(_ peer: NearbyPeer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(peer.deviceName.isEmpty ? "Unnamed device" : peer.deviceName)
                    Text(peer.documentTitle ?? "Untitled circuit")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if model.status == .waiting(peer.peerID) {
                    ProgressView()
                    Button("Cancel") { model.cancelRequest() }
                } else {
                    Button("Request to Join") { model.request(peer) }
                        .disabled(isWaiting)
                }
            }
            if let detail = detail(for: peer) {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        // Without this a `List` row triggers its button wherever it is tapped.
        .buttonStyle(.borderless)
    }

    private var isWaiting: Bool {
        if case .waiting = model.status { true } else { false }
    }

    private func detail(for peer: NearbyPeer) -> String? {
        switch model.status {
        case .waiting(peer.peerID): "Waiting for approval…"
        case .failed(peer.peerID, .joinDenied): "Declined"
        case .failed(peer.peerID, .joinTimedOut): "Timed out"
        case .failed(peer.peerID, let error): LiveSyncController.message(for: error)
        default: nil
        }
    }
}

/// "Join Network" from the launch screen, before any circuit is open.
struct JoinNetworkSheet: View {
    let onJoined: (DocumentSyncSession) -> Void
    let onCancel: () -> Void
    @StateObject private var model = NearbyJoinModel()

    var body: some View {
        NavigationStack {
            List { NearbyJoinSections(model: model) }
                .navigationTitle("Join Network")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                }
        }
        .onAppear {
            model.onJoined = onJoined
            model.start()
        }
        .onDisappear { model.stop() }
    }
}
