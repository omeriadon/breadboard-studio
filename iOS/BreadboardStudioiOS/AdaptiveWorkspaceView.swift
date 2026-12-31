import CircuitCanvas
import CircuitCore
import CircuitSync
import SwiftUI

/// One screen for every window size: a full editor when there is room, otherwise a clean viewer
/// that still simulates and probes.
struct AdaptiveWorkspaceView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: StudioSettings
    var showsNavigationChrome: Bool = true
    let onClose: () -> Void
    var onJoined: (DocumentSyncSession) -> Void = { _ in }

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var handle = CanvasHandle()
    @State private var showsLibrary = false
    @State private var showsInspector = false
    @State private var showsOutline = false
    @State private var showsSettings = false
    @State private var showsSync = false
    @State private var joined: DocumentSyncSession?
    @State private var mode: WorkspaceMode?

    var body: some View {
        ZStack {
            // The grid runs edge to edge; the chrome above it stays inside the safe area.
            CircuitCanvasView(model: model, handle: handle)
                .ignoresSafeArea()
            GeometryReader { proxy in
                let current = WorkspaceEditingPolicy.mode(
                    horizontalSizeClass: sizeClass.map { $0 == .regular ? .regular : .compact },
                    width: proxy.size.width,
                    height: proxy.size.height
                )
                let fitsBoth = proxy.size.width >= WorkspaceEditingPolicy.dualSidebarWidth
                VStack(spacing: 0) {
                    topBar(mode: current)
                    HStack(spacing: 0) {
                        if current == .fullEditor, showsLibrary {
                            ComponentLibraryView(model: model, store: settings.syncedStore)
                                .frame(width: 240)
                                .background(.background)
                            Divider()
                        }
                        canvasControls(mode: current)
                        if current == .fullEditor, showsInspector {
                            Divider()
                            InspectorView(model: model)
                                .frame(width: 280)
                                .background(.background)
                        }
                    }
                    if current == .fullEditor, model.showsProbe {
                        Divider()
                        ScopeView(model: model)
                            .frame(height: 220)
                            .background(.background)
                    }
                }
                .onChange(of: current, initial: true) { _, new in
                    adopt(new, fitsBoth: fitsBoth)
                }
                .onChange(of: showsLibrary) { _, shown in
                    if shown, !fitsBoth { showsInspector = false }
                }
                .onChange(of: showsInspector) { _, shown in
                    if shown, !fitsBoth { showsLibrary = false }
                }
                .sheet(isPresented: probeSheet(current)) {
                    ScopeView(model: model)
                        .presentationDetents([.height(280), .medium])
                        .presentationBackgroundInteraction(.enabled)
                }
            }
        }
        // The keyboard must not shrink the window into view-only mid-typing.
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(colorScheme)
        // The circuit is swapped only once the sheet is gone.
        .sheet(isPresented: $showsSync, onDismiss: {
            if let session = joined {
                joined = nil
                onJoined(session)
            }
        }) {
            LiveSyncSheet(sync: model.sync) { session in
                joined = session
                showsSync = false
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showsOutline) { OutlineView(model: model) }
        .sheet(isPresented: $showsSettings) {
            LuminareIOSSettingsView(model: model, settings: settings, presenterSizeClass: sizeClass)
                .modifier(PageSizedSheet())
        }
        .onChange(of: scenePhase) { _, phase in model.setActive(phase != .background) }
    }

    private var colorScheme: ColorScheme? {
        switch settings.effectiveTheme {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }

    private func probeSheet(_ current: WorkspaceMode) -> Binding<Bool> {
        Binding(
            get: { current == .viewOnly && model.showsProbe },
            set: { if !$0 { model.showsProbe = false } }
        )
    }

    private func adopt(_ new: WorkspaceMode, fitsBoth: Bool) {
        mode = new
        model.canEdit = new == .fullEditor
        showsLibrary = new == .fullEditor
        showsInspector = new == .fullEditor && fitsBoth
    }

    private func topBar(mode: WorkspaceMode) -> some View {
        HStack(spacing: 4) {
            if showsNavigationChrome {
                Button("Circuits", systemImage: "chevron.backward", action: onClose)
            }
            if mode == .fullEditor {
                Toggle("Library", systemImage: "sidebar.left", isOn: $showsLibrary)
            }
            if showsNavigationChrome {
                Text(model.title).font(.headline).lineLimit(1)
            }
            if showsNavigationChrome { Spacer(minLength: 0) }
            if mode == .fullEditor {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
                    .disabled(!model.canUndo)
                    .keyboardShortcut("z")
                Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
                    .disabled(!model.canRedo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            SyncBadge(sync: model.sync) {
                if mode == .viewOnly { model.showsProbe = false }
                showsSync = true
            }
            Button("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") {
                handle.view?.zoomToFit()
            }
            // Only one sheet can be up, so the compact probe readout makes way.
            Button("Outline", systemImage: "list.bullet.rectangle") {
                if mode == .viewOnly { model.showsProbe = false }
                showsOutline = true
            }
            Button("Settings", systemImage: "gearshape") {
                if mode == .viewOnly { model.showsProbe = false }
                showsSettings = true
            }
            if mode == .fullEditor {
                Toggle("Inspector", systemImage: "sidebar.right", isOn: $showsInspector)
            }
        }
        .labelStyle(BarIconLabelStyle())
        .toggleStyle(.button)
        .padding(.horizontal, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// The space the chrome leaves clear, which is where the circuit gets framed.
    private func canvasControls(mode: WorkspaceMode) -> some View {
        Color.clear
            .allowsHitTesting(false)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { handle.visibleFrame = $0 }
            .overlay(alignment: .leading) {
                if mode == .fullEditor { ToolRail(model: model).padding(10) }
            }
            .overlay(alignment: .top) {
                if model.placement != nil {
                    HStack {
                        Text("Tap the canvas to place")
                        Button("Cancel") { model.placement = nil }
                    }
                    .pill()
                    .padding(10)
                }
            }
            .overlay(alignment: .bottom) {
                SimulationPill(model: model, showsStop: mode == .fullEditor)
                    .padding(.bottom, 12)
            }
    }
}

/// An icon with a full-size touch target.
private struct BarIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon.frame(minWidth: 40, minHeight: 40)
    }
}

extension View {
    func pill() -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
    }
}

private struct ToolRail: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 4) {
            ForEach(CanvasTool.allCases) { tool in
                button(tool.displayName, tool.systemImage, isOn: model.tool == tool) { model.tool = tool }
            }
            if !model.selection.isEmpty {
                Divider().frame(width: 32)
                if !model.selection.componentIDs.isEmpty {
                    button("Rotate", "rotate.right") { model.rotateSelection() }
                        .keyboardShortcut("r", modifiers: [])
                    button("Flip", "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                        model.flipSelection()
                    }
                }
                button("Delete", "trash") { model.deleteSelection() }
                    .keyboardShortcut(.delete, modifiers: [])
            }
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func button(
        _ title: String, _ image: String, isOn: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .frame(width: 40, height: 40)
                .background(isOn ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .hoverEffect()
    }
}

private struct SimulationPill: View {
    @ObservedObject var model: EditorModel
    let showsStop: Bool

    var body: some View {
        HStack(spacing: 22) {
            let running = model.isSimulating && !model.isPaused
            Button(running ? "Pause" : "Play", systemImage: running ? "pause.fill" : "play.fill") {
                if running { model.pause() } else { model.play() }
            }
            Button("Step", systemImage: "forward.frame.fill") { model.step() }
            Button("Reset", systemImage: "arrow.counterclockwise") { model.reset() }
            if showsStop, model.isSimulating {
                Button("Stop", systemImage: "stop.fill") { model.stop() }
            }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .pill()
    }
}

private struct SyncBadge: View {
    @ObservedObject var sync: LiveSyncController
    let action: () -> Void

    var body: some View {
        Button {
            sync.refresh()
            action()
        } label: {
            HStack(spacing: 4) {
                if !sync.peers.isEmpty { Circle().fill(.green).frame(width: 8, height: 8) }
                Image(systemName: sync.errorMessage != nil ? "exclamationmark.triangle"
                      : sync.isRunning ? "antenna.radiowaves.left.and.right"
                      : "antenna.radiowaves.left.and.right.slash")
                if !sync.peers.isEmpty { Text("\(sync.peers.count)").monospacedDigit() }
            }
            .foregroundStyle(sync.peers.isEmpty ? Color.secondary : Color.green)
            .frame(minWidth: 40, minHeight: 40)
        }
        .accessibilityLabel(sync.summary)
    }
}

private struct LiveSyncSheet: View {
    @ObservedObject var sync: LiveSyncController
    let onJoined: (DocumentSyncSession) -> Void
    @StateObject private var join = NearbyJoinModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(sync.summary)
                    ForEach(sync.peers, id: \.self) { Label($0, systemImage: "desktopcomputer") }
                    if let error = sync.errorMessage { Text(error).foregroundStyle(.red) }
                }
                NearbyJoinSections(model: join, connected: sync.connectedPeerIDs)
                Section("Activity") {
                    if let roundTrip = sync.roundTrip {
                        LabeledContent("Round trip", value: "\(Int(roundTrip * 1000)) ms")
                    }
                    if let lastReceived = sync.lastReceived {
                        LabeledContent("Last change received") { Text(lastReceived, style: .time) }
                    }
                    LabeledContent(
                        "Changes sent / received",
                        value: "\(sync.diagnostics.deltasSent) / \(sync.diagnostics.deltasReceived)")
                }
            }
            .navigationTitle("Live LAN Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear {
            join.onJoined = onJoined
            join.start()
        }
        .onDisappear { join.stop() }
    }
}

/// A page-sized sheet on iPad, wide enough for a sidebar and its detail pane.
private struct PageSizedSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}
