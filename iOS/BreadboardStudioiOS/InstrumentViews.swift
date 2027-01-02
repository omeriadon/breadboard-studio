import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI

/// Edit, Simulate or Monitor, transport and instruments, along the bottom of the canvas.
struct ControlBar: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: StudioSettings
    /// A small window shows one instrument at a time.
    let onToggleScope: () -> Void
    let onToggleMeter: () -> Void
    @AppStorage(WorkspaceEditingPolicy.monitorOnlyKey) private var isMonitor = false

    private enum Mode { case edit, simulate, monitor }

    var body: some View {
        // Refreshes the clock while the simulation runs.
        let _ = model.readingsRevision
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                mode
                if model.isSimulating { transport; clock; divider; overlays(showsTitles: true) }
                instruments(showsTitles: true)
            }
            // A single row of symbols before a second row.
            HStack(spacing: 4) {
                mode
                if model.isSimulating { transport; clock; overlays(showsTitles: false) }
                instruments(showsTitles: false)
            }
            HStack(spacing: 4) {
                mode
                if model.isSimulating { transport; overlays(showsTitles: false) }
                instruments(showsTitles: false)
            }
            twoRows(showsTitles: true)
            twoRows(showsTitles: false)
            threeRows
        }
        .padding(.horizontal, 6)
        .glassChrome(
            RoundedRectangle(cornerRadius: StudioUI.panelRadius, style: .continuous),
            trimming: .vertical,
            by: 1
        )
        // Any larger and the transport no longer fits across a phone.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func twoRows(showsTitles: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                mode
                instruments(showsTitles: showsTitles)
            }
            if model.isSimulating {
                HStack(spacing: 4) {
                    transport
                    overlays(showsTitles: showsTitles)
                }
            }
        }
    }

    /// The narrowest windows an iPad makes, where not even the mode and transport share a row.
    private var threeRows: some View {
        VStack(spacing: 0) {
            mode
            if model.isSimulating {
                transport
                HStack(spacing: 4) {
                    overlays(showsTitles: false)
                    instruments(showsTitles: false)
                }
            } else {
                instruments(showsTitles: false)
            }
        }
    }

    private var mode: some View {
        GlassSegmented(
            label: "Mode",
            segments: [.init(value: Mode.edit, title: "Edit"),
                       .init(value: .simulate, title: "Simulate"),
                       .init(value: .monitor, title: "Monitor")],
            selection: Binding(
                get: { isMonitor ? .monitor : model.isSimulating ? .simulate : .edit },
                set: { choose($0) }
            )
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Monitor watches the running circuit and never changes it, apart from switches and knobs.
    private func choose(_ mode: Mode) {
        isMonitor = mode == .monitor
        switch mode {
        case .edit: model.setSimulating(false)
        case .simulate: model.setSimulating(true)
        case .monitor: model.play()
        }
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
            SimulationSpeedControl(
                speed: $model.simulationSpeed,
                hapticsEnabled: settings.hapticFeedback,
                minimumSize: StudioUI.touch
            )
        }
    }

    private var clock: some View {
        Text("t = \(model.snapshot.time.formatted(.number.precision(.fractionLength(2)))) s")
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color.studioSecondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4)
    }

    private var divider: some View {
        Divider().frame(height: 28)
    }

    private func overlays(showsTitles: Bool) -> some View {
        HStack(spacing: 2) {
            PanelButton(title: "Current", symbol: "arrow.forward.circle", isOn: settings.showCurrentFlow, showsTitle: showsTitles) {
                settings.showCurrentFlow.toggle()
            }
            PanelButton(title: "Voltage", symbol: "v.circle", isOn: settings.showVoltageColors, showsTitle: showsTitles) {
                settings.showVoltageColors.toggle()
            }
        }
    }

    private func instruments(showsTitles: Bool) -> some View {
        HStack(spacing: 2) {
            PanelButton(title: "Scope", symbol: "waveform.path.ecg", isOn: model.showsProbe, showsTitle: showsTitles,
                        action: onToggleScope)
            PanelButton(title: "Meter", symbol: "gauge.with.dots.needle.50percent", isOn: model.showsMeter,
                        showsTitle: showsTitles, action: onToggleMeter)
        }
    }
}

/// The multimeter: V(red) − V(black), or the resistance between the two leads.
struct MeterView: View {
    @ObservedObject var model: EditorModel
    /// A phone on its side has no height to spare, so everything goes side by side.
    var isCompact = false

    var body: some View {
        let _ = model.readingsRevision
        let probes = model.multimeter
        let reading = MeterReading(
            document: model.document, snapshot: model.snapshot, mode: model.meterMode,
            red: probes.redEndpoint, black: probes.blackEndpoint, isSimulating: model.isSimulating
        )
        if isCompact {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    modes.frame(width: 190)
                    readout(reading).frame(width: 150)
                    leads(reading)
                    closeButton
                }
                VStack(spacing: 2) {
                    HStack(spacing: 8) {
                        modes
                        closeButton
                    }
                    HStack(spacing: 8) {
                        readout(reading).frame(width: 130)
                        leads(reading)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        } else {
            VStack(spacing: 8) {
                PanelHeader(title: "Multimeter", symbol: "gauge.with.dots.needle.50percent") { model.showsMeter = false }
                modes
                readout(reading)
                leads(reading)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private var modes: some View {
        GlassSegmented(
            label: "Meter mode",
            segments: MeterMode.allCases.map { .init(value: $0, title: $0.rawValue) },
            selection: $model.meterMode
        )
    }

    private var closeButton: some View {
        PanelButton(title: "Close Multimeter", symbol: "xmark") { model.showsMeter = false }
    }

    private func readout(_ reading: MeterReading) -> some View {
        VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(reading.value)
                    .font(.system(isCompact ? .title3 : .title, design: .monospaced, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let tag = reading.tag {
                    Text(tag.text)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(tag == .continuity ? Color.green : .orange)
                }
            }
            Text(model.multimeter.placementMode == .none ? reading.note : "Tap a pin or hole")
                .font(.caption)
                .foregroundStyle(Color.studioSecondary)
                .lineLimit(isCompact ? 1 : nil)
                .minimumScaleFactor(isCompact ? 0.7 : 1)
        }
        .accessibilityElement(children: .combine)
    }

    private func leads(_ reading: MeterReading) -> some View {
        let probes = model.multimeter
        return HStack(spacing: 6) {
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
                    Text(MeterReading.format(volts: volts)).font(.caption2.monospacedDigit()).foregroundStyle(Color.studioSecondary)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: StudioUI.touch)
            .background {
                Capsule()
                    .fill(Color.primary.opacity(0.07))
                    .padding(.vertical, StudioUI.trim)
            }
            .overlay {
                if armed {
                    Capsule()
                        .strokeBorder(Color.studioAccent, lineWidth: 1.5)
                        .padding(.vertical, StudioUI.trim)
                }
            }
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
                .foregroundStyle(Color.studioSecondary)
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
        .glassChrome(Capsule(), trimming: .horizontal)
    }
}
