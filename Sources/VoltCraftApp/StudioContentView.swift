import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI

public struct StudioContentView: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var canvasController: CanvasController
    @ObservedObject var simulationStore: SimulationStore

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.canvasController = viewModel.canvasController
        self.simulationStore = viewModel.simulationStore
    }

    public var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                // Left Sidebar: Component Palette
                if viewModel.showLeftSidebar {
                    ComponentSidebarView(viewModel: viewModel)
                        .frame(minWidth: 230, idealWidth: 256, maxWidth: 320)
                }

                // Center Workspace: Canvas + Collapsible Oscilloscope Drawer
                VStack(spacing: 0) {
                    ZStack(alignment: .top) {
                        CircuitCanvasRepresentable(
                            document: viewModel.document,
                            snapshot: simulationStore.snapshot,
                            tool: viewModel.tool,
                            selection: viewModel.selection,
                            displayOptions: viewModel.displayOptions,
                            callbacks: viewModel.makeCanvasCallbacks(),
                            controller: canvasController,
                            isSimulating: viewModel.isSimulating
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        // Floating Toast Notification
                        if let toast = viewModel.statusToast {
                            HStack(spacing: 7) {
                                Image(systemName: "bolt.circle.fill")
                                    .foregroundStyle(StudioTheme.xcodeBlue)
                                Text(toast)
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(StudioTheme.xcodeBlue.opacity(0.35), lineWidth: 1))
                            .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
                            .padding(.top, 12)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }

                    if viewModel.showOscilloscopeDrawer {
                        Divider()
                        OscilloscopeDrawerView(viewModel: viewModel)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

                // Right Sidebar: Inspector
                if viewModel.showRightSidebar {
                    InspectorSidebarView(viewModel: viewModel)
                        .frame(minWidth: 260, idealWidth: 288, maxWidth: 360)
                }
            }

            Divider()

            // Bottom Status Bar
            StudioStatusBar(viewModel: viewModel, simulationStore: viewModel.simulationStore)
        }
        .navigationTitle(windowTitle)
        .navigationSubtitle(viewModel.currentFileURL?.lastPathComponent ?? "Unsaved Circuit")
        .toolbar {
            // Left Sidebar Toggle
            ToolbarItem(placement: .navigation) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        viewModel.showLeftSidebar.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .help("Toggle Component Sidebar")
            }

            // Tool Picker (Select / Wire / Pan)
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Picker("Tool", selection: $viewModel.tool) {
                        ForEach(CanvasTool.allCases) { t in
                            Label(t.displayName, systemImage: t.systemImage)
                                .tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 120)
                    .help("Tool: Select (V), Wire (W), Pan (H)")

                    // Wire Color Menu
                    Menu {
                        ForEach(WireColor.allCases) { wc in
                            Button {
                                viewModel.displayOptions.wireColor = wc
                            } label: {
                                HStack {
                                    Text(wc.rawValue)
                                    if viewModel.displayOptions.wireColor == wc {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(StudioTheme.wireColor(viewModel.displayOptions.wireColor))
                                .frame(width: 11, height: 11)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.8))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .help("Default Wire Color: \(viewModel.displayOptions.wireColor.rawValue)")

                    // Wire Routing Style Menu
                    Menu {
                        ForEach(WireRoutingStyle.allCases) { style in
                            Button {
                                viewModel.displayOptions.wireRoutingStyle = style
                            } label: {
                                HStack {
                                    Text(style.rawValue)
                                    if viewModel.displayOptions.wireRoutingStyle == style {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: wireStyleIcon)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .help("Wire Routing Style: \(viewModel.displayOptions.wireRoutingStyle.rawValue)")

                    Divider().frame(height: 18)

                    // Simulation Controls
                    HStack(spacing: 2) {
                        Button {
                            viewModel.toggleSimulation()
                        } label: {
                            Image(systemName: viewModel.isSimulating ? "pause.fill" : "play.fill")
                                .foregroundStyle(viewModel.isSimulating ? StudioTheme.xcodeBlue : .primary)
                        }
                        .help(viewModel.isSimulating ? "Pause Simulation" : "Run Simulation")

                        Button {
                            viewModel.stepOnce()
                        } label: {
                            Image(systemName: "forward.frame.fill")
                        }
                        .help("Step Simulation Once")

                        Button {
                            viewModel.resetSimulation()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .help("Reset Simulation")
                    }

                    Divider().frame(height: 18)

                    // Display Overlays
                    HStack(spacing: 2) {
                        toolbarToggle(
                            isOn: $viewModel.displayOptions.showGrid,
                            systemImage: "grid",
                            help: "Toggle Grid"
                        )
                        toolbarToggle(
                            isOn: $viewModel.displayOptions.snapToGrid,
                            systemImage: "dot.squareshape",
                            help: "Toggle Snap to Grid"
                        )
                        toolbarToggle(
                            isOn: $viewModel.displayOptions.showCurrentFlow,
                            systemImage: "arrow.right.circle.dotted",
                            help: "Toggle Current Flow Animation"
                        )
                        toolbarToggle(
                            isOn: $viewModel.displayOptions.showVoltageColors,
                            systemImage: "flame",
                            help: "Toggle Voltage Heat-Map"
                        )
                        toolbarToggle(
                            isOn: $viewModel.showOscilloscopeDrawer,
                            systemImage: "waveform.path.ecg",
                            help: "Toggle Oscilloscope & Diagnostics Drawer"
                        )
                    }
                }
            }

            // Right Toolbar Controls: Zoom, Create IC, Templates, Inspector Toggle
            ToolbarItemGroup(placement: .primaryAction) {
                HStack(spacing: 2) {
                    Button { canvasController.zoomOut() } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .help("Zoom Out")

                    Button { canvasController.resetZoom() } label: {
                        Text("\(canvasController.zoomPercentage)%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .frame(minWidth: 38)
                    }
                    .help("Reset Zoom to 100%")

                    Button { canvasController.zoomIn() } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .help("Zoom In")

                    Button { canvasController.zoomToFit() } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .help("Zoom to Fit")
                }

                Button {
                    viewModel.showCreateICSheet = true
                } label: {
                    Image(systemName: "shippingbox")
                }
                .disabled(viewModel.selection.componentIDs.isEmpty)
                .help("Package Selection as Custom IC…")

                Button {
                    viewModel.showTemplatesSheet = true
                } label: {
                    Image(systemName: "sparkles.rectangle.stack")
                }
                .help("Starter Templates…")

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        viewModel.showRightSidebar.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .help("Toggle Inspector Sidebar")
            }
        }
        .sheet(isPresented: $viewModel.showTemplatesSheet) {
            TemplatesSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showCreateICSheet) {
            CreateSubcircuitSheet(viewModel: viewModel)
        }
    }

    private var windowTitle: String {
        let base = viewModel.document.title.isEmpty ? "Breadboard Studio" : viewModel.document.title
        return viewModel.hasUnsavedChanges ? "\(base) — Edited" : base
    }

    private var wireStyleIcon: String {
        switch viewModel.displayOptions.wireRoutingStyle {
        case .orthogonal:   return "arrow.turn.down.right"
        case .jumperCurved: return "point.topleft.down.curvedto.point.bottomright.up"
        case .straight:     return "line.diagonal"
        }
    }

    private func toolbarToggle(isOn: Binding<Bool>, systemImage: String, help: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                isOn.wrappedValue.toggle()
            }
        } label: {
            Image(systemName: systemImage)
                .foregroundStyle(isOn.wrappedValue ? StudioTheme.xcodeBlue : .secondary)
        }
        .help(help)
    }
}

// MARK: - Bottom Status Bar

private struct StudioStatusBar: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var simulationStore: SimulationStore

    private var errorCount: Int {
        simulationStore.snapshot.diagnostics.filter { $0.severity == .error }.count
    }

    private var warningCount: Int {
        simulationStore.snapshot.diagnostics.filter { $0.severity == .warning }.count
    }

    var body: some View {
        HStack(spacing: 12) {
            // Hovered pin / node voltage
            HStack(spacing: 6) {
                Image(systemName: "cursorarrow.rays")
                    .font(.system(size: 10.5))
                    .foregroundStyle(StudioTheme.xcodeBlue)
                Text(viewModel.hoveredStatus ?? "Ready — Drag parts onto the breadboard or use Wire mode to connect pins.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(viewModel.hoveredStatus == nil ? .secondary : .primary)
                    .lineLimit(1)
            }

            Spacer()

            // Simulation state pill
            HStack(spacing: 5) {
                Circle()
                    .fill(viewModel.isSimulating ? StudioTheme.xcodeBlue : Color.orange)
                    .frame(width: 6.5, height: 6.5)
                Text(viewModel.isSimulating ? "Simulating" : "Paused")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(viewModel.isSimulating ? StudioTheme.xcodeBlue : .orange)
            }

            Divider().frame(height: 12)

            // Total Power
            Text("P = \(EngineeringFormatter.format(simulationStore.snapshot.totalPowerWatts, unit: "W"))")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)

            // Diagnostics Pill
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    viewModel.drawerTab = .diagnostics
                    viewModel.showOscilloscopeDrawer = true
                }
            } label: {
                HStack(spacing: 4) {
                    if errorCount > 0 {
                        Image(systemName: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                        Text("\(errorCount)")
                            .foregroundStyle(.red)
                    } else if warningCount > 0 {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("\(warningCount)")
                            .foregroundStyle(.orange)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("OK")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(errorCount > 0 ? Color.red.opacity(0.12) : (warningCount > 0 ? Color.orange.opacity(0.12) : Color.primary.opacity(0.06)))
                )
            }
            .buttonStyle(.plain)
            .help("Open Diagnostics")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
