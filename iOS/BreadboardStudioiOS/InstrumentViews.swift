import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI

/// Edit/Simulate, transport and instruments, along the bottom of the canvas.
struct ControlBar: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: StudioSettings
    /// A small window shows one instrument at a time.
    let onToggleScope: () -> Void
    let onToggleMeter: () -> Void

    @ScaledMetric(relativeTo: .footnote) private var modeWidth: CGFloat = 176

    var body: some View {
        // Refreshes the clock while the simulation runs.
        let _ = model.readingsRevision
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                mode
                if model.isSimulating { transport; clock; divider; overlays }
                instruments
            }
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    mode
                    if model.isSimulating { transport } else { instruments }
                }
                if model.isSimulating {
                    HStack(spacing: 4) {
                        overlays
                        instruments
                        clock
                    }
                }
            }
        }
        .padding(6)
        .glassPanel()
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var mode: some View {
        GlassSegmented(
            label: "Mode",
            segments: [.init(value: false, title: model.canEdit ? "Edit" : "View"),
                       .init(value: true, title: "Simulate")],
            selection: Binding(get: { model.isSimulating }, set: { model.setSimulating($0) })
        )
        .frame(width: min(modeWidth, 230))
    }

    private var transport: some View {
        let running = !model.isPaused
        return HStack(spacing: 2) {
            PanelButton(title: running ? "Pause" : "Play", symbol: running ? "pause.fill" : "play.fill", isOn: running) {
                if running { model.pause() } else { model.play() }
            }
            .keyboardShortcut(.space, modifiers: [])
            PanelButton(title: "Step", symbol: "forward.frame.fill") { model.step() }
            PanelButton(title: "Reset", symbol: "arrow.counterclockwise") { model.reset() }
            Menu {
                Picker("Speed", selection: $model.simulationSpeed) {
                    ForEach(speeds, id: \.self) { Text("\($0.formatted())×").tag($0) }
                }
            } label: {
                Text("\(model.simulationSpeed.formatted())×")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .frame(minWidth: StudioUI.touch, minHeight: StudioUI.touch)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Simulation Speed")
        }
    }

    private var speeds: [Double] {
        let choices = [0.25, 0.5, 0.75, 1, 1.5, 2]
        return choices.contains(model.simulationSpeed) ? choices : (choices + [model.simulationSpeed]).sorted()
    }

    private var clock: some View {
        Text("t = \(model.snapshot.time.formatted(.number.precision(.fractionLength(2)))) s")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4)
    }

    private var divider: some View {
        Divider().frame(height: 28)
    }

    private var overlays: some View {
        HStack(spacing: 2) {
            PanelButton(title: "Current", symbol: "arrow.forward.circle", isOn: settings.showCurrentFlow, showsTitle: true) {
                settings.showCurrentFlow.toggle()
            }
            PanelButton(title: "Voltage", symbol: "v.circle", isOn: settings.showVoltageColors, showsTitle: true) {
                settings.showVoltageColors.toggle()
            }
        }
    }

    private var instruments: some View {
        HStack(spacing: 2) {
            PanelButton(title: "Scope", symbol: "waveform.path.ecg", isOn: model.showsProbe, showsTitle: true,
                        action: onToggleScope)
            PanelButton(title: "Meter", symbol: "gauge.with.dots.needle.50percent", isOn: model.showsMeter,
                        showsTitle: true, action: onToggleMeter)
        }
    }
}

/// The multimeter: V(red) − V(black), or the resistance between the two leads.
struct MeterView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let _ = model.readingsRevision
        let probes = model.multimeter
        let reading = MeterReading(
            document: model.document, snapshot: model.snapshot, mode: model.meterMode,
            red: probes.redEndpoint, black: probes.blackEndpoint, isSimulating: model.isSimulating
        )
        VStack(spacing: 8) {
            PanelHeader(title: "Multimeter", symbol: "gauge.with.dots.needle.50percent") { model.showsMeter = false }
            GlassSegmented(
                label: "Meter mode",
                segments: MeterMode.allCases.map { .init(value: $0, title: $0.rawValue) },
                selection: $model.meterMode
            )
            VStack(spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(reading.value)
                        .font(.system(.title, design: .monospaced, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if let tag = reading.tag {
                        Text(tag.text)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(tag == .continuity ? Color.green : .orange)
                    }
                }
                Text(probes.placementMode == .none ? reading.note : "Tap a pin or hole")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 6) {
                lead("Red", color: .red, endpoint: probes.redEndpoint, placement: .placingRed, volts: reading.redVolts)
                lead("Black", color: .primary, endpoint: probes.blackEndpoint, placement: .placingBlack,
                     volts: reading.blackVolts)
                PanelButton(title: "Swap probes", symbol: "arrow.left.arrow.right") {
                    model.multimeter = MultimeterProbes(
                        redEndpoint: probes.blackEndpoint, blackEndpoint: probes.redEndpoint
                    )
                    model.redraw.send()
                }
                PanelButton(title: "Clear probes", symbol: "trash") {
                    model.multimeter = MultimeterProbes()
                    model.redraw.send()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private func lead(
        _ name: String, color: Color, endpoint: PinEndpoint?, placement: MultimeterProbePlacementMode, volts: Double?
    ) -> some View {
        let armed = model.multimeter.placementMode == placement
        let place = endpoint.map(model.document.probeDescription) ?? "Place"
        return Button {
            model.multimeter.placementMode = armed ? .none : placement
        } label: {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(place).font(.caption.weight(.medium)).lineLimit(1)
                }
                if model.meterMode == .nodes, let volts {
                    Text(MeterReading.format(volts: volts)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: StudioUI.touch)
            .background(Color.primary.opacity(0.07), in: .capsule)
            .overlay { if armed { Capsule().strokeBorder(Color.studioAccent, lineWidth: 1.5) } }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) probe")
        .accessibilityValue(endpoint.map(model.document.probeDescription) ?? "Not placed")
        .accessibilityAddTraits(armed ? .isSelected : [])
    }
}

/// The title row of a floating instrument.
struct PanelHeader: View {
    let title: String
    let symbol: String
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            Text(title)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button("Close \(title)", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .foregroundStyle(.primary)
                .frame(width: StudioUI.touch, height: StudioUI.touch)
                .contentShape(.rect)
                .buttonStyle(.plain)
        }
        .font(.subheadline.weight(.semibold))
    }
}

struct ZoomControls: View {
    let handle: CanvasHandle

    var body: some View {
        VStack(spacing: 0) {
            PanelButton(title: "Zoom In", symbol: "plus") { handle.zoom(by: 1.25) }
                .keyboardShortcut("+", modifiers: .command)
            PanelButton(title: "Zoom Out", symbol: "minus") { handle.zoom(by: 0.8) }
                .keyboardShortcut("-", modifiers: .command)
            PanelButton(title: "Zoom to Fit", symbol: "arrow.up.left.and.down.right.magnifyingglass") {
                handle.zoomToFit()
            }
            .keyboardShortcut("0", modifiers: .command)
        }
        .padding(3)
        .glassPanel()
    }
}
