import AppKit
import CircuitCanvas
import CircuitCore
import SwiftUI

/// The window's native unified toolbar.
struct StudioToolbar: ViewModifier {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var canvasController: CanvasController
    @ObservedObject var settings: StudioSettings
    let windowWidth: CGFloat

    /// Below this, the four zoom controls would push the Inspector toggle into overflow.
    private var isCompact: Bool {
        windowWidth < (viewModel.isSimulating ? 1240 : 1110)
    }

    func body(content: Content) -> some View {
        content.toolbar {
            navigationItems
            principalItems
            actionItems
        }
    }

    // MARK: - Leading

    @ToolbarContentBuilder
    private var navigationItems: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Library", systemImage: "sidebar.left") {
                viewModel.showLeftSidebar.toggle()
            }
            .help("Toggle Component Library (⌘1)")

            Button("Templates", systemImage: "sparkles.rectangle.stack") {
                viewModel.showTemplatesSheet = true
            }
            .help("Starter Templates (⇧⌘T)")
        }
    }

    // MARK: - Center

    @ToolbarContentBuilder
    private var principalItems: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Mode", selection: Binding(
                get: { viewModel.isSimulating },
                set: { viewModel.setSimulating($0) }
            )) {
                Text("Edit").tag(false)
                Text("Simulate").tag(true)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help("Edit or Simulate (⌘P)")
        }

        if viewModel.isSimulating {
            ToolbarItemGroup(placement: .principal) {
                Button(viewModel.isPaused ? "Resume" : "Pause",
                       systemImage: viewModel.isPaused ? "play.fill" : "pause.fill") {
                    viewModel.togglePause()
                }
                .help(viewModel.isPaused ? "Resume Simulation (⇧⌘P)" : "Pause Simulation (⇧⌘P)")

                Button("Step", systemImage: "forward.frame.fill") { viewModel.stepOnce() }
                    .help("Step Once (⌘])")

                Button("Reset", systemImage: "arrow.counterclockwise") { viewModel.resetSimulation() }
                    .help("Reset Simulation (⌘K)")
            }
        }

        ToolbarSpacer(.fixed, placement: .principal)

        ToolbarItem(placement: .principal) {
            Picker("Tool", selection: $viewModel.tool) {
                ForEach(CanvasTool.allCases) { tool in
                    Label(tool.displayName, systemImage: tool.systemImage)
                        .labelStyle(.iconOnly)
                        .tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help(toolHelp)
        }
    }

    private var toolHelp: String {
        let select = settings.autoWireOnNodeClick ? "Select + Node Wiring (V)" : "Select (V)"
        return "\(select) · Wire (W) · Pan (H)"
    }

    // MARK: - Trailing

    @ToolbarContentBuilder
    private var actionItems: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("Wire Color", selection: viewModel.setting(\.wireColor)) {
                    ForEach(WireColor.allCases) { color in
                        Label {
                            Text(color.rawValue)
                        } icon: {
                            Image(nsImage: swatch(color))
                        }
                        .tag(color)
                    }
                }
                .pickerStyle(.inline)

                Picker("Routing", selection: viewModel.setting(\.wireRoutingStyle)) {
                    ForEach(WireRoutingStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)

                Section("Simulation Overlays") {
                    Toggle("Current Flow Animation", isOn: viewModel.setting(\.showCurrentFlow))
                    Toggle("Voltage Heat-Map", isOn: viewModel.setting(\.showVoltageColors))
                }
            } label: {
                Label {
                    Text("Wire Style")
                } icon: {
                    Image(nsImage: swatch(settings.wireColor))
                }
            }
            .help("Wire: \(settings.wireColor.rawValue), \(settings.wireRoutingStyle.rawValue)")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            Toggle("Grid", systemImage: "grid", isOn: viewModel.showsGrid)
                .help("Show Grid")
            Toggle("Snap", systemImage: "dot.squareshape", isOn: viewModel.setting(\.snapToGrid))
                .help("Snap to Grid")
            Toggle("Oscilloscope", systemImage: "waveform.path.ecg", isOn: $viewModel.showOscilloscopeDrawer)
                .help("Oscilloscope & Diagnostics (⌥⌘O)")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            if isCompact {
                Menu("\(canvasController.zoomPercentage)%") {
                    Button("Zoom In") { canvasController.zoomIn() }
                    Button("Zoom Out") { canvasController.zoomOut() }
                    Button("Actual Size") { canvasController.resetZoom() }
                    Button("Zoom to Fit") { viewModel.zoomToFit() }
                }
                .monospacedDigit()
                .help("Zoom")
            } else {
                ControlGroup {
                    Button("Zoom Out", systemImage: "minus") { canvasController.zoomOut() }
                        .help("Zoom Out (⌘−)")
                    Button { canvasController.resetZoom() } label: {
                        Text("\(canvasController.zoomPercentage)%")
                            .monospacedDigit()
                    }
                    .help("Actual Size (⌘0)")
                    Button("Zoom In", systemImage: "plus") { canvasController.zoomIn() }
                        .help("Zoom In (⌘+)")
                    Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") { viewModel.zoomToFit() }
                        .help("Zoom to Fit (⌘9)")
                }
            }
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Settings (⌘,)")

            Button("Inspector", systemImage: "sidebar.right") {
                viewModel.showRightSidebar.toggle()
            }
            .help("Toggle Inspector (⌘2)")
        }
    }

    /// Toolbar and menu icons are templated by default, which would drop the wire color.
    private func swatch(_ color: WireColor) -> NSImage {
        let fill = NSColor(StudioTheme.wireColor(color))
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            fill.setFill()
            circle.fill()
            NSColor.separatorColor.setStroke()
            circle.stroke()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = color.rawValue
        return image
    }
}
