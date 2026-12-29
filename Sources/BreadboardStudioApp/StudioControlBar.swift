import CircuitCanvas
import CircuitCore
import SwiftUI

/// Floating Liquid Glass control bar. Wraps onto extra rows when the space between
/// the sidebars gets narrow.
struct StudioControlBar: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var canvasController: CanvasController
    @ObservedObject var settings: StudioSettings

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    leftToggle; modeGroup; toolGroup; wireGroup; overlayGroup; zoomGroup; appGroup; rightToggle
                }
                VStack(spacing: 6) {
                    HStack(spacing: 6) { leftToggle; modeGroup; toolGroup; wireGroup; rightToggle }
                    HStack(spacing: 6) { overlayGroup; zoomGroup; appGroup }
                }
                VStack(spacing: 6) {
                    HStack(spacing: 6) { leftToggle; modeGroup; rightToggle }
                    HStack(spacing: 6) { toolGroup; wireGroup; appGroup }
                    HStack(spacing: 6) { overlayGroup; zoomGroup }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Groups

    private var leftToggle: some View {
        group {
            barButton("sidebar.left", "Toggle Component Library (⌘1)", isOn: viewModel.showLeftSidebar) {
                viewModel.showLeftSidebar.toggle()
            }
        }
    }

    private var rightToggle: some View {
        group {
            barButton("sidebar.right", "Toggle Inspector (⌘2)", isOn: viewModel.showRightSidebar) {
                viewModel.showRightSidebar.toggle()
            }
        }
    }

    private var modeGroup: some View {
        group {
            modeButton("Edit", "pencil", simulating: false)
            modeButton("Simulate", "play.fill", simulating: true)

            if viewModel.isSimulating {
                barButton(viewModel.isPaused ? "play.fill" : "pause.fill",
                          viewModel.isPaused ? "Resume Simulation" : "Pause Simulation") {
                    viewModel.togglePause()
                }
                barButton("forward.frame.fill", "Step Once (⌘])") { viewModel.stepOnce() }
                barButton("arrow.counterclockwise", "Reset Simulation (⌘K)") { viewModel.resetSimulation() }
            }
        }
    }

    private func modeButton(_ title: String, _ systemImage: String, simulating: Bool) -> some View {
        let selected = viewModel.isSimulating == simulating
        let shape = RoundedRectangle(cornerRadius: StudioTheme.controlRadius, style: .continuous)
        let fill: Color = !selected ? .clear : (simulating ? settings.accentColor : Color.primary.opacity(0.14))
        return Button {
            viewModel.setSimulating(simulating)
        } label: {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(height: 24)
                .foregroundStyle(selected && simulating ? Color.white : Color.primary)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help("\(title) Mode (⌘P)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var toolGroup: some View {
        group {
            ForEach(CanvasTool.allCases) { tool in
                barButton(tool.systemImage, toolHelp(tool), isOn: viewModel.tool == tool) {
                    viewModel.tool = tool
                }
                .accessibilityAddTraits(viewModel.tool == tool ? .isSelected : [])
            }
        }
    }

    private func toolHelp(_ tool: CanvasTool) -> String {
        switch tool {
        case .select: return settings.autoWireOnNodeClick ? "Select + Node Wiring (V)" : "Select (V)"
        case .wire:   return "Wire Only (W)"
        case .pan:    return "Pan (H)"
        }
    }

    private var wireGroup: some View {
        group {
            Menu {
                Picker("Wire Color", selection: viewModel.setting(\.wireColor)) {
                    ForEach(WireColor.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "circle.fill")
                    .foregroundStyle(StudioTheme.wireColor(settings.wireColor))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .padding(.horizontal, 5)
            .help("Wire Color: \(settings.wireColor.rawValue)")

            Menu {
                Picker("Routing", selection: viewModel.setting(\.wireRoutingStyle)) {
                    ForEach(WireRoutingStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: routingIcon)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .padding(.horizontal, 5)
            .help("Wire Routing: \(settings.wireRoutingStyle.rawValue)")
        }
    }

    private var routingIcon: String {
        switch settings.wireRoutingStyle {
        case .orthogonal:   return "arrow.turn.down.right"
        case .jumperCurved: return "point.topleft.down.curvedto.point.bottomright.up"
        case .straight:     return "line.diagonal"
        }
    }

    private var overlayGroup: some View {
        group {
            barButton("grid", "Toggle Grid", isOn: settings.gridStyle != .hidden) {
                viewModel.showsGrid.wrappedValue.toggle()
            }
            barButton("dot.squareshape", "Toggle Snap to Grid", isOn: settings.snapToGrid) {
                viewModel.setting(\.snapToGrid).wrappedValue.toggle()
            }
            barButton("waveform.path.ecg", "Oscilloscope & Diagnostics (⌥⌘O)", isOn: viewModel.showOscilloscopeDrawer) {
                viewModel.showOscilloscopeDrawer.toggle()
            }
            if viewModel.isSimulating {
                barButton("arrow.right.circle.dotted", "Current Flow Animation", isOn: settings.showCurrentFlow) {
                    viewModel.setting(\.showCurrentFlow).wrappedValue.toggle()
                }
                barButton("flame", "Voltage Heat-Map", isOn: settings.showVoltageColors) {
                    viewModel.setting(\.showVoltageColors).wrappedValue.toggle()
                }
            }
        }
    }

    private var zoomGroup: some View {
        group {
            barButton("minus.magnifyingglass", "Zoom Out (⌘−)") { canvasController.zoomOut() }
            Button { canvasController.resetZoom() } label: {
                Text("\(canvasController.zoomPercentage)%")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .frame(width: 40, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Actual Size (⌘0)")
            barButton("plus.magnifyingglass", "Zoom In (⌘+)") { canvasController.zoomIn() }
            barButton("arrow.up.left.and.arrow.down.right", "Zoom to Fit (⌘9)") { viewModel.zoomToFit() }
        }
    }

    private var appGroup: some View {
        group {
            barButton("shippingbox", "Package Selection as Custom IC…") { viewModel.showCreateICSheet = true }
                .disabled(viewModel.selection.componentIDs.isEmpty)
            barButton("sparkles.rectangle.stack", "Starter Templates… (⇧⌘T)") { viewModel.showTemplatesSheet = true }
            SettingsLink {
                Image(systemName: "gearshape")
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")
        }
    }

    // MARK: - Building Blocks

    private func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 2, content: content)
            .padding(4)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: StudioTheme.cardRadius, style: .continuous))
    }

    private func barButton(_ systemImage: String, _ help: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: StudioTheme.controlRadius, style: .continuous)
        return Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isOn ? settings.accentColor : Color.primary)
                .frame(width: 26, height: 24)
                .background(shape.fill(isOn ? settings.accentColor.opacity(0.15) : .clear))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}
