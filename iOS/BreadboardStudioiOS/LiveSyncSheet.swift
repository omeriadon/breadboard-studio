import CircuitSync
import SwiftUI

struct LiveSyncSheet: View {
    @ObservedObject var sync: LiveSyncController
    @Binding var isOn: Bool
    let onJoined: (DocumentSyncSession) -> Void
    @StateObject private var join = NearbyJoinModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Live Share", isOn: $isOn)
                    if let error = sync.errorMessage { Text(error).foregroundStyle(.red) }
                }
                if !sync.requests.isEmpty {
                    Section("Wants to Join") {
                        ForEach(sync.requests) { request in
                            HStack(spacing: 16) {
                                Text(request.name)
                                Spacer(minLength: 0)
                                Button("Decline") { sync.answer(request.id, allow: false) }
                                Button("Allow") { sync.answer(request.id, allow: true) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                if !sync.devices.isEmpty {
                    Section("Devices") {
                        ForEach(sync.devices) { device in
                            HStack {
                                Text(device.name)
                                Spacer(minLength: 0)
                                Button("Remove \(device.name)", systemImage: "xmark.circle.fill") {
                                    sync.remove(device.id)
                                }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                                .buttonStyle(.borderless)
                            }
                            .swipeActions {
                                Button("Remove", role: .destructive) { sync.remove(device.id) }
                            }
                        }
                    }
                }
                if isOn {
                    NearbyJoinSections(model: join, connected: sync.connectedDeviceIDs)
                }
            }
            .navigationTitle("Live Share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }.tint(.primary)
                }
            }
        }
        .onAppear {
            join.onJoined = onJoined
            join.start()
        }
        .onChange(of: isOn) { _, on in
            if on { join.start() } else { join.stop() }
        }
        .onDisappear { join.stop() }
    }
}
