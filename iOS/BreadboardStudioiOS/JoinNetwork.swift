import CircuitCore
import CircuitSync
import SwiftUI
import UIKit

/// Whether other people nearby may ask to edit the open circuit.
enum JoinPreferences {
    static let allowsRequestsKey = "allowNearbyJoinRequests"

    static var allowsRequests: Bool {
        UserDefaults.standard.object(forKey: allowsRequestsKey) as? Bool ?? true
    }
}

/// How this iPhone or iPad introduces itself. iOS doesn't tell apps the name the user gave it,
/// so this is the name typed in the app, if any, with the model.
@MainActor
enum ThisDevice {
    static var id: UUID {
        DeviceIdentity.installID(hardware: UIDevice.current.identifierForVendor?.uuidString)
    }

    static var name: String {
        DeviceIdentity.displayName(
            custom: UserDefaults.standard.string(forKey: DeviceIdentity.customNameKey), model: model)
    }

    static let model: String = {
        var identifier = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
        if identifier == nil {
            var info = utsname()
            uname(&info)
            identifier = withUnsafeBytes(of: info.machine) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
        return identifier.flatMap(DeviceIdentity.modelName) ?? UIDevice.current.model
    }()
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
        // Joining someone else's circuit only reaches devices nearby.
        let session = LiveSyncController.makeSession(
            for: CircuitDocument(id: UUID()), transport: BonjourSyncTransport())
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

    func request(_ peer: NearbyPeer) {
        // The name may have just been typed.
        session?.deviceName = ThisDevice.name
        session?.requestToJoin(peer: peer)
    }

    func cancelRequest() { session?.cancelJoinRequest() }
}

/// This device's name and the devices that can be asked, shared by both join screens.
struct NearbyJoinSections: View {
    @ObservedObject var model: NearbyJoinModel
    /// Devices already connected to the open circuit.
    var connected: Set<UUID> = []
    @AppStorage(DeviceIdentity.customNameKey) private var deviceName = ""

    private var listed: [NearbyPeer] {
        var seen: Set<String> = []
        return model.peers.filter {
            $0.acceptsRequests && !connected.contains($0.deviceID) && $0.deviceID != ThisDevice.id
                && !LiveSyncController.localPeerIDs.contains($0.peerID)
                && seen.insert("\($0.deviceID) \($0.documentIDHash)").inserted
        }
    }

    var body: some View {
        Section("This Device") {
            LabeledContent("Name") {
                TextField(ThisDevice.model, text: $deviceName)
                    .multilineTextAlignment(.trailing)
                    .submitLabel(.done)
            }
        }

        Section("Join a Circuit") {
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            let names = DeviceIdentity.disambiguated(listed.map { ($0.deviceID, $0.deviceName) })
            ForEach(listed) { row($0, named: names[$0.deviceID] ?? $0.deviceName) }
            if listed.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Searching…").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ peer: NearbyPeer, named name: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.isEmpty ? "Device" : name)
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
        case .failed(peer.peerID, .joinDenied): "Declined"
        case .failed(peer.peerID, .joinTimedOut): "No answer"
        case .failed(peer.peerID, _): "Couldn’t connect"
        default: nil
        }
    }
}

/// "Join a Circuit" from the launch screen, before any circuit is open.
struct JoinNetworkSheet: View {
    let onJoined: (DocumentSyncSession) -> Void
    let onCancel: () -> Void
    @StateObject private var model = NearbyJoinModel()
    @ObservedObject private var settings = StudioSettings.shared

    var body: some View {
        NavigationStack {
            List {
                if settings.liveLANSync {
                    NearbyJoinSections(model: model)
                } else {
                    Toggle("Live Share", isOn: $settings.liveLANSync)
                }
            }
            .navigationTitle("Join a Circuit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
            }
        }
        .onAppear {
            model.onJoined = onJoined
            model.start()
        }
        .onChange(of: settings.liveLANSync) { _, on in
            if on { model.start() } else { model.stop() }
        }
        .onDisappear { model.stop() }
    }
}
