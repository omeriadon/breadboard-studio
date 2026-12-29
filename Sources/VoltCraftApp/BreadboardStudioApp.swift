import AppKit
import CircuitCanvas
import SwiftUI

final class BreadboardStudioAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct BreadboardStudioApp: App {
    @NSApplicationDelegateAdaptor(BreadboardStudioAppDelegate.self) private var appDelegate
    @StateObject private var viewModel = StudioViewModel()

    var body: some Scene {
        Window("Breadboard Studio", id: "main") {
            StudioContentView(viewModel: viewModel)
                .tint(StudioTheme.xcodeBlue)
                .frame(minWidth: 1040, minHeight: 680)
                .onOpenURL { viewModel.openDocument(at: $0) }
        }
        .defaultSize(width: 1380, height: 860)
        .commands {
            // File Menu
            CommandGroup(replacing: .newItem) {
                Button("New Circuit") {
                    viewModel.newDocument()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Open Circuit…") {
                    viewModel.openDocument()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Starter Templates…") {
                    viewModel.showTemplatesSheet = true
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            }

            CommandGroup(replacing: .saveItem) {
                Button("Save") {
                    viewModel.saveDocument()
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Save As…") {
                    viewModel.saveDocumentAs()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Divider()

                Menu("Export") {
                    Button("Export as PNG…") { viewModel.exportPNG() }
                    Button("Export as PDF…") { viewModel.exportPDF() }
                    Button("Export as SVG…") { viewModel.exportSVG() }
                }
            }

            // Edit Menu
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { viewModel.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!viewModel.canUndo)

                Button("Redo") { viewModel.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!viewModel.canRedo)
            }

            CommandGroup(replacing: .pasteboard) {
                Button("Copy") { viewModel.copySelected() }
                    .keyboardShortcut("c", modifiers: .command)
                    .disabled(!viewModel.hasSelection)

                Button("Paste") { viewModel.pasteClipboard() }
                    .keyboardShortcut("v", modifiers: .command)
                    .disabled(!viewModel.hasClipboard)

                Button("Duplicate") { viewModel.duplicateSelected() }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(!viewModel.hasSelection)

                Divider()

                Button("Rotate Clockwise") { viewModel.rotateSelected(clockwise: true) }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(viewModel.selection.componentIDs.isEmpty)

                Button("Rotate Counter-Clockwise") { viewModel.rotateSelected(clockwise: false) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(viewModel.selection.componentIDs.isEmpty)

                Button("Delete") { viewModel.deleteSelected() }
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(!viewModel.hasSelection)

                Divider()

                Button("Select All") { viewModel.selectAll() }
                    .keyboardShortcut("a", modifiers: .command)
            }

            // Simulation Menu
            CommandMenu("Simulation") {
                Button(viewModel.isSimulating ? "Pause Simulation" : "Run Simulation") {
                    viewModel.toggleSimulation()
                }
                .keyboardShortcut(.space, modifiers: .command)

                Button("Step Once") {
                    viewModel.stepOnce()
                }
                .keyboardShortcut("]", modifiers: .command)

                Button("Reset Simulation") {
                    viewModel.resetSimulation()
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("Package Selection as Custom IC…") {
                    viewModel.showCreateICSheet = true
                }
                .disabled(viewModel.selection.componentIDs.isEmpty)
            }

            // View Menu
            CommandGroup(after: .toolbar) {
                Button("Zoom In") { viewModel.canvasController.zoomIn() }
                    .keyboardShortcut("+", modifiers: .command)

                Button("Zoom Out") { viewModel.canvasController.zoomOut() }
                    .keyboardShortcut("-", modifiers: .command)

                Button("Actual Size (100%)") { viewModel.canvasController.resetZoom() }
                    .keyboardShortcut("0", modifiers: .command)

                Button("Zoom to Fit") { viewModel.canvasController.zoomToFit() }
                    .keyboardShortcut("1", modifiers: .command)

                Divider()

                Toggle("Show Grid", isOn: $viewModel.displayOptions.showGrid)
                Toggle("Show Current Flow", isOn: $viewModel.displayOptions.showCurrentFlow)
                Toggle("Show Voltage Heat-Map", isOn: $viewModel.displayOptions.showVoltageColors)
                Toggle("Show Oscilloscope Drawer", isOn: $viewModel.showOscilloscopeDrawer)
                    .keyboardShortcut("o", modifiers: [.command, .option])
            }
        }
    }
}
