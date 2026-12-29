import CircuitCore
import CircuitEngine
import SwiftUI

/// Floating Liquid Glass status bar.
struct StudioStatusBar: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore

    private func count(_ severity: DiagnosticSeverity) -> Int {
        simulationStore.snapshot.diagnostics.filter { $0.severity == severity }.count
    }

    private var stateText: String {
        guard viewModel.isSimulating else { return "Editing" }
        return viewModel.isPaused ? "Paused" : "Simulating"
    }

    private var stateColor: Color {
        guard viewModel.isSimulating else { return .secondary }
        return viewModel.isPaused ? .orange : viewModel.settings.accentColor
    }

    private var fileText: String {
        let name = viewModel.currentFileURL?.lastPathComponent ?? "Unsaved Circuit"
        return viewModel.hasUnsavedChanges ? "\(name) — Edited" : name
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(viewModel.hoveredStatus ?? fileText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(viewModel.hoveredStatus == nil ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                Circle()
                    .fill(stateColor)
                    .frame(width: 6, height: 6)
                Text(stateText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(stateColor)
            }
            .fixedSize()

            Text("P = \(EngineeringFormatter.format(simulationStore.snapshot.totalPowerWatts, unit: "W"))")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()

            diagnosticsButton
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .glassPanel()
    }

    private var diagnosticsButton: some View {
        let errors = count(.error)
        let warnings = count(.warning)
        let color: Color = errors > 0 ? .red : (warnings > 0 ? .orange : .green)
        let symbol = errors > 0 ? "xmark.octagon.fill" : (warnings > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        return Button {
            viewModel.drawerTab = .diagnostics
            viewModel.showOscilloscopeDrawer = true
        } label: {
            Label(errors > 0 ? "\(errors)" : (warnings > 0 ? "\(warnings)" : "OK"), systemImage: symbol)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: StudioTheme.controlRadius, style: .continuous).fill(color.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Open Diagnostics")
    }
}
