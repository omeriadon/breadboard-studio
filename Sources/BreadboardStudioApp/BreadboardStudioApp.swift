import AppKit
import CircuitCanvas
import SwiftUI

final class BreadboardStudioAppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: StudioViewModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let proceed = viewModel?.confirmDiscardIfNeeded(actionTitle: "quitting") ?? true
        return proceed ? .terminateNow : .terminateCancel
    }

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
    @ObservedObject private var settings = StudioSettings.shared

    var body: some Scene {
        Window("Breadboard Studio", id: "main") {
            StudioContentView(viewModel: viewModel)
                .tint(settings.accentColor)
                .preferredColorScheme(settings.theme.colorScheme)
                .frame(minWidth: 1100, minHeight: 700)
                .onOpenURL { viewModel.openDocument(at: $0) }
                .background(WindowCloseGuard(viewModel: viewModel))
                .onAppear { appDelegate.viewModel = viewModel }
        }
        .windowToolbarStyle(.unified)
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
                    Divider()
                    Button("Export SPICE Netlist (.cir)…") { viewModel.exportSPICE() }
                    Button("Export BOM (Markdown)…") { viewModel.exportBOM(.markdown) }
                    Button("Export BOM (CSV)…") { viewModel.exportBOM(.csv) }
                }
            }

            // Edit Menu
            CommandGroup(replacing: .undoRedo) {
                // Not disabled when history is empty: that would also kill undo in text fields.
                Button("Undo") {
                    if isEditingText { sendToTextEditor(Selector(("undo:"))) } else { viewModel.undo() }
                }
                .keyboardShortcut("z", modifiers: .command)

                Button("Redo") {
                    if isEditingText { sendToTextEditor(Selector(("redo:"))) } else { viewModel.redo() }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }

            CommandGroup(replacing: .pasteboard) {
                // Cut/Copy/Paste/Select All stay enabled so text fields can always use them.
                Button("Cut") {
                    if isEditingText {
                        sendToTextEditor(#selector(NSText.cut(_:)))
                    } else {
                        viewModel.cutSelected()
                    }
                }
                .keyboardShortcut("x", modifiers: .command)

                Button("Copy") {
                    if isEditingText { sendToTextEditor(#selector(NSText.copy(_:))) } else { viewModel.copySelected() }
                }
                .keyboardShortcut("c", modifiers: .command)

                Button("Paste") {
                    if isEditingText { sendToTextEditor(#selector(NSText.paste(_:))) } else { viewModel.pasteClipboard() }
                }
                .keyboardShortcut("v", modifiers: .command)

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

                // Bare Delete is handled by the canvas when it has focus.
                Button("Delete") {
                    if isEditingText {
                        sendToTextEditor(#selector(NSResponder.deleteToBeginningOfLine(_:)))
                    } else {
                        viewModel.deleteSelected()
                    }
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!viewModel.hasSelection)

                Divider()

                Button("Select All") {
                    if isEditingText { sendToTextEditor(#selector(NSText.selectAll(_:))) } else { viewModel.selectAll() }
                }
                .keyboardShortcut("a", modifiers: .command)
            }

            // Simulation Menu
            CommandMenu("Simulation") {
                Button(viewModel.isSimulating ? "Switch to Edit Mode" : "Switch to Simulate Mode") {
                    viewModel.toggleSimulation()
                }
                .keyboardShortcut("p", modifiers: .command)

                Button(viewModel.isPaused ? "Resume Simulation" : "Pause Simulation") {
                    viewModel.togglePause()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!viewModel.isSimulating)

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
                Button(viewModel.showLeftSidebar ? "Hide Component Library" : "Show Component Library") {
                    viewModel.showLeftSidebar.toggle()
                }
                .keyboardShortcut("1", modifiers: .command)

                Button(viewModel.showRightSidebar ? "Hide Inspector" : "Show Inspector") {
                    viewModel.showRightSidebar.toggle()
                }
                .keyboardShortcut("2", modifiers: .command)

                Divider()

                Button("Zoom In") { viewModel.canvasController.zoomIn() }
                    .keyboardShortcut("+", modifiers: .command)

                Button("Zoom Out") { viewModel.canvasController.zoomOut() }
                    .keyboardShortcut("-", modifiers: .command)

                Button("Actual Size (100%)") { viewModel.canvasController.resetZoom() }
                    .keyboardShortcut("0", modifiers: .command)

                Button("Zoom to Fit") { viewModel.zoomToFit() }
                    .keyboardShortcut("9", modifiers: .command)

                Divider()

                Toggle("Show Grid", isOn: viewModel.showsGrid)
                Toggle("Show Current Flow", isOn: viewModel.setting(\.showCurrentFlow))
                Toggle("Show Voltage Heat-Map", isOn: viewModel.setting(\.showVoltageColors))
                Toggle("Show Oscilloscope Drawer", isOn: $viewModel.showOscilloscopeDrawer)
                    .keyboardShortcut("o", modifiers: [.command, .option])
            }
        }

        Settings {
            StudioSettingsView(settings: settings)
        }
    }

    /// True while a text field or editor (including a field editor in a sheet) has focus.
    private var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }

    private func sendToTextEditor(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }
}

/// Asks about unsaved changes before the window closes. Without this the window is already
/// gone by the time `applicationShouldTerminate` can offer Cancel.
private struct WindowCloseGuard: NSViewRepresentable {
    let viewModel: StudioViewModel

    func makeCoordinator() -> Proxy { Proxy() }

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.proxy = context.coordinator
        context.coordinator.viewModel = viewModel
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ProbeView: NSView {
        var proxy: Proxy?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let proxy, window.delegate !== proxy else { return }
            proxy.original = window.delegate
            window.delegate = proxy
        }
    }

    /// Intercepts `windowShouldClose` and forwards everything else to SwiftUI's own delegate.
    final class Proxy: NSObject, NSWindowDelegate {
        weak var viewModel: StudioViewModel?
        // Only touched on the main thread, as window delegate calls are.
        nonisolated(unsafe) weak var original: (any NSWindowDelegate)?

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard viewModel?.confirmDiscardIfNeeded(actionTitle: "closing") ?? true else { return false }
            return original?.windowShouldClose?(sender) ?? true
        }

        override func responds(to aSelector: Selector!) -> Bool {
            super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            original
        }
    }
}
