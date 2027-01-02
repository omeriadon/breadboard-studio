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
                                    .frame(minWidth: StudioUI.touch, minHeight: StudioUI.touch)
                                    .contentShape(.rect)
                                Button("Allow") { sync.answer(request.id, allow: true) }
                                    .frame(minWidth: StudioUI.touch, minHeight: StudioUI.touch)
                                    .contentShape(.rect)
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
                                .frame(width: StudioUI.touch, height: StudioUI.touch)
                                .contentShape(.rect)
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
            // A popover's glass lets the canvas show through and washes out the text.
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Live Share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // A confirming button is filled, which in dark makes it a white disc.
                ToolbarItem(placement: .topBarTrailing) {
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
