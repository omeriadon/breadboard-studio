import CircuitCanvas
import CircuitCore
import SwiftUI

/// The settings that apply to this app. Each syncs through iCloud unless overridden here.
struct SettingsView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: StudioSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    row(.themePreset) {
                        Picker("Canvas Theme", selection: $settings.themePreset) {
                            ForEach(CanvasThemePreset.allCases) { Text($0.displayName).tag($0) }
                        }
                    }
                    row(.theme) {
                        Picker("Appearance", selection: $settings.theme) {
                            ForEach(ThemeChoice.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    row(.renderStyle) {
                        Picker("Parts", selection: $settings.renderStyle) {
                            ForEach(ComponentRenderStyle.allCases) { Text($0.displayName).tag($0) }
                        }
                    }
                    row(.breadboardFinish) {
                        Picker("Board Finish", selection: Binding(get: { settings.breadboardFinish }) { finish in
                            settings.breadboardFinish = finish
                            if model.canEdit { model.applyBreadboardFinish() }
                        }) {
                            ForEach(StudioSettings.finishes, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
                Section("Canvas") {
                    row(.gridStyle) {
                        Picker("Grid", selection: $settings.gridStyle) {
                            ForEach(CanvasGridStyle.allCases) { Text($0.displayName).tag($0) }
                        }
                    }
                    row(.gridOpacity) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Grid Opacity")
                                Spacer()
                                Text("\(Int((settings.gridOpacity * 100).rounded()))%")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Slider(value: $settings.gridOpacity, in: 0...1, step: 0.01)
                        }
                    }
                    row(.showPinLabels) { Toggle("Pin Labels", isOn: $settings.showPinLabels) }
                    row(.showDesignators) { Toggle("Designators", isOn: $settings.showReferenceDesignators) }
                    row(.showValues) { Toggle("Values", isOn: $settings.showComponentValues) }
                }
                Section("Wiring") {
                    row(.wireColor) {
                        Picker("Wire Color", selection: $settings.wireColor) {
                            ForEach(WireColor.allCases) { Text($0.rawValue).tag($0) }
                        }
                    }
                    row(.routingStyle) {
                        Picker("Routing", selection: $settings.wireRoutingStyle) {
                            ForEach(WireRoutingStyle.allCases) { Text($0.rawValue).tag($0) }
                        }
                    }
                }
                Section("Simulation") {
                    row(.simulationSpeed) {
                        Picker("Speed", selection: $settings.defaultSimulationSpeed) {
                            ForEach([0.1, 0.25, 0.5, 1, 2, 5, 10], id: \.self) { Text("\($0.formatted())×").tag($0) }
                        }
                    }
                    row(.showCurrentFlow) { Toggle("Current Flow", isOn: $settings.showCurrentFlow) }
                    row(.showVoltageColors) { Toggle("Voltage Heat Map", isOn: $settings.showVoltageColors) }
                }
                Section {
                    Toggle("Live LAN Sync", isOn: $settings.liveLANSync)
                } header: {
                    Text("This Device")
                } footer: {
                    Text("iCloud settings: \(settings.syncedStore.status.label). Turn on “This device only” under a setting to keep it from syncing.")
                }
                if settings.overriddenSettingCount > 0 {
                    Button("Use iCloud for All Settings") { settings.resetAllLocalOverrides() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func row(_ setting: SyncedSetting, @ViewBuilder control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            control()
            Toggle("This device only", isOn: Binding(
                get: { settings.isLocallyOverridden(setting) },
                set: { settings.setLocalOverride($0, for: setting) }
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .controlSize(.mini)
        }
    }
}
