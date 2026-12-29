import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI

public struct OscilloscopeDrawerView: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore

    private var probes: [ComponentInstance] {
        viewModel.document.components.filter { $0.typeID == "oscilloscope_probe" }
    }

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.simulationStore = viewModel.simulationStore
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Drawer Header
            HStack(spacing: 10) {
                Picker("Drawer Tab", selection: $viewModel.drawerTab) {
                    Text("Oscilloscope").tag(DrawerTab.oscilloscope)
                    Text("Diagnostics (\(simulationStore.snapshot.diagnostics.count))").tag(DrawerTab.diagnostics)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 260)
                .controlSize(.small)

                if viewModel.drawerTab == .oscilloscope {
                    Text(String(format: "t = %.2f s", simulationStore.snapshot.time))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if viewModel.drawerTab == .oscilloscope {
                    Button {
                        viewModel.clearOscilloscope()
                    } label: {
                        Label("Clear", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        viewModel.showOscilloscopeDrawer = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Close Drawer")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // Drawer Content
            Group {
                if viewModel.drawerTab == .oscilloscope {
                    oscilloscopeTabBody
                } else {
                    diagnosticsTabBody
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 205)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Oscilloscope Tab

    private var oscilloscopeTabBody: some View {
        HStack(spacing: 0) {
            if probes.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 28))
                        .foregroundStyle(StudioTheme.xcodeBlue.opacity(0.7))
                    Text("No oscilloscope probes placed yet")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Add an Oscilloscope Probe and wire it to any node to plot live waveforms.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Button {
                        viewModel.addComponent(typeID: "oscilloscope_probe")
                    } label: {
                        Label("Add Oscilloscope Probe", systemImage: "plus")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(StudioTheme.xcodeBlue)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioTheme.scopeBackground)
            } else {
                // Live Lab Graticule Canvas
                OscilloscopePlotView(
                    probes: probes,
                    samples: simulationStore.snapshot.oscilloscopeHistory
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                // Channel Readout Cards
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(probes) { probe in
                            ChannelReadoutCard(viewModel: viewModel, simulationStore: simulationStore, probe: probe)
                        }

                        Button {
                            viewModel.addComponent(typeID: "oscilloscope_probe")
                        } label: {
                            Label("Add Probe", systemImage: "plus")
                                .font(.system(size: 11, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(10)
                }
                .frame(width: 190)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
    }

    // MARK: - Diagnostics Tab

    @ViewBuilder
    private var diagnosticsTabBody: some View {
        let items = simulationStore.snapshot.diagnostics
        if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.green)
                Text("No circuit warnings or errors")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Simulation converged cleanly.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(items) { diag in
                Button {
                    if let cid = diag.componentID {
                        viewModel.selection = CanvasSelection(componentIDs: [cid])
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: StudioTheme.diagnosticSymbol(diag.severity))
                            .font(.system(size: 13))
                            .foregroundStyle(StudioTheme.diagnosticColor(diag.severity))
                        Text(diag.message)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if diag.componentID != nil {
                            Text("Select")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(StudioTheme.xcodeBlue)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(StudioTheme.xcodeBlue.opacity(0.12)))
                        }
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.inset)
        }
    }
}

private struct ChannelReadoutCard: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore
    let probe: ComponentInstance

    var body: some View {
        let chName = probe.stringProperty("channelColor", default: "Blue")
        let color = StudioTheme.channelColor(named: chName)
        let values = simulationStore.snapshot.oscilloscopeHistory.compactMap { $0.values[probe.id] }
        let currentV = values.last ?? (simulationStore.snapshot.componentTelemetry[probe.id]?.voltageDrop ?? 0)
        let minV = values.min() ?? currentV
        let maxV = values.max() ?? currentV

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text(probe.label)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                Spacer()
                Text(EngineeringFormatter.format(currentV, unit: "V"))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(color)
            }
            HStack {
                Text("Min \(String(format: "%.2f", minV))V")
                Spacer()
                Text("Max \(String(format: "%.2f", maxV))V")
            }
            .font(.system(size: 9.5, design: .monospaced))
            .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(color.opacity(0.32), lineWidth: 1)
                )
        )
        .onTapGesture {
            viewModel.selection = CanvasSelection(componentIDs: [probe.id])
        }
    }
}

private struct OscilloscopePlotView: View {
    let probes: [ComponentInstance]
    let samples: [OscilloscopeSample]

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(rect), with: .color(StudioTheme.scopeBackground))

            let padLeft: CGFloat = 46
            let padRight: CGFloat = 12
            let padTop: CGFloat = 12
            let padBottom: CGFloat = 18
            let plotRect = CGRect(
                x: padLeft,
                y: padTop,
                width: max(10, size.width - padLeft - padRight),
                height: max(10, size.height - padTop - padBottom)
            )

            // Determine vertical voltage range
            var minV = 0.0
            var maxV = 5.0
            let allValues = samples.flatMap { sample in
                probes.compactMap { sample.values[$0.id] }
            }
            if let dataMin = allValues.min(), let dataMax = allValues.max() {
                let span = max(1.0, dataMax - dataMin)
                minV = min(0.0, dataMin - span * 0.15)
                maxV = max(5.0, dataMax + span * 0.15)
                if dataMax - dataMin > 0.5 && dataMin > 0.5 {
                    minV = dataMin - span * 0.2
                }
            }
            let vRange = max(0.5, maxV - minV)

            // Draw Graticule Grid (8x4 divisions)
            let cols = 10
            let rows = 4
            var minorPath = Path()
            for c in 0...cols {
                let x = plotRect.minX + plotRect.width * CGFloat(c) / CGFloat(cols)
                minorPath.move(to: CGPoint(x: x, y: plotRect.minY))
                minorPath.addLine(to: CGPoint(x: x, y: plotRect.maxY))
            }
            for r in 0...rows {
                let y = plotRect.minY + plotRect.height * CGFloat(r) / CGFloat(rows)
                minorPath.move(to: CGPoint(x: plotRect.minX, y: y))
                minorPath.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            }
            context.stroke(minorPath, with: .color(StudioTheme.scopeGridMinor), lineWidth: 0.75)

            // Border
            context.stroke(Path(plotRect), with: .color(StudioTheme.scopeGridMajor), lineWidth: 1.0)

            // 0V baseline highlight if inside range
            if minV <= 0 && maxV >= 0 {
                let zeroY = plotRect.maxY - CGFloat((0 - minV) / vRange) * plotRect.height
                var zeroLine = Path()
                zeroLine.move(to: CGPoint(x: plotRect.minX, y: zeroY))
                zeroLine.addLine(to: CGPoint(x: plotRect.maxX, y: zeroY))
                context.stroke(zeroLine, with: .color(Color.white.opacity(0.22)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }

            // Y-axis voltage labels
            for r in 0...rows {
                let frac = CGFloat(r) / CGFloat(rows)
                let v = maxV - Double(frac) * vRange
                let y = plotRect.minY + plotRect.height * frac
                let text = Text(String(format: "%.1fV", v))
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.55))
                context.draw(text, at: CGPoint(x: padLeft - 6, y: y), anchor: .trailing)
            }

            // Plot channels
            guard samples.count >= 2 else { return }
            let count = samples.count
            for probe in probes {
                let chName = probe.stringProperty("channelColor", default: "Blue")
                let color = StudioTheme.channelColor(named: chName)
                var trace = Path()
                var started = false
                for (i, sample) in samples.enumerated() {
                    guard let v = sample.values[probe.id] else { continue }
                    let x = plotRect.minX + plotRect.width * CGFloat(i) / CGFloat(max(1, count - 1))
                    let normY = (v - minV) / vRange
                    let y = plotRect.maxY - CGFloat(max(0, min(1, normY))) * plotRect.height
                    if !started {
                        trace.move(to: CGPoint(x: x, y: y))
                        started = true
                    } else {
                        trace.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                // Subtle glow stroke
                context.stroke(trace, with: .color(color.opacity(0.28)), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                context.stroke(trace, with: .color(color), style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
