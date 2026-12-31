import CircuitCanvas
import CircuitCore
import CircuitSync
import SwiftUI

/// Bridges workspace toolbar state and actions between `AdaptiveWorkspaceView` and
/// `BreadboardDocumentViewController`'s native `UINavigationBar`.
@MainActor
final class WorkspaceChromeController: ObservableObject {
    @Published var mode: WorkspaceMode = .viewOnly
    @Published var showsLibrary = false
    @Published var showsInspector = false

    var onToggleLibrary: (() -> Void)?
    var onToggleInspector: (() -> Void)?
    var onZoomToFit: (() -> Void)?
    var onShowSync: (() -> Void)?
    var onShowOutline: (() -> Void)?
    var onShowSettings: (() -> Void)?
}

/// One screen for every window size: a full editor with floating Liquid Glass sidebars when
/// there is room, otherwise a clean viewer that still simulates and probes.
struct AdaptiveWorkspaceView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: StudioSettings
    @ObservedObject var chrome: WorkspaceChromeController
    var showsNavigationChrome: Bool = true
    let onClose: () -> Void
    var onJoined: (DocumentSyncSession) -> Void = { _ in }

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var handle = CanvasHandle()
    @State private var showsOutline = false
    @State private var showsSettings = false
    @State private var showsSync = false
    @State private var joined: DocumentSyncSession?
    @State private var mode: WorkspaceMode?

    private let libraryWidth: CGFloat = 260
    private let inspectorWidth: CGFloat = 280
    private let edgeInset: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            let current = WorkspaceEditingPolicy.mode(
                horizontalSizeClass: sizeClass.map { $0 == .regular ? .regular : .compact },
                width: proxy.size.width,
                height: proxy.size.height
            )
            let fitsBoth = proxy.size.width >= WorkspaceEditingPolicy.dualSidebarWidth
            let libraryVisible = current == .fullEditor && chrome.showsLibrary
            let inspectorVisible = current == .fullEditor && chrome.showsInspector
            let leadingClearance: CGFloat = libraryVisible ? (libraryWidth + edgeInset * 2) : edgeInset
            let trailingClearance: CGFloat = inspectorVisible ? (inspectorWidth + edgeInset * 2) : edgeInset
            let topBarAllowance: CGFloat = showsNavigationChrome ? 56 : 0

            ZStack {
                // Full-bleed canvas so the blueprint grid softly glows behind the Liquid Glass panels.
                CircuitCanvasView(model: model, handle: handle)
                    .ignoresSafeArea()

                // The space the chrome leaves clear is where the circuit gets framed.
                Color.clear
                    .allowsHitTesting(false)
                    .padding(.leading, leadingClearance)
                    .padding(.trailing, trailingClearance)
                    .padding(.top, topBarAllowance)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { handle.visibleFrame = $0 }

                // Floating workspace chrome inside the safe area (below the native navigation bar).
                ZStack {
                    // Floating vertical Tool Rail (left of canvas, 12pt past the left sidebar).
                    if current == .fullEditor {
                        HStack {
                            ToolRail(model: model)
                                .padding(.leading, leadingClearance)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .animation(.snappy(duration: 0.25), value: leadingClearance)
                    }

                    // Top placement banner centered in the visible canvas area.
                    if model.placement != nil {
                        VStack {
                            HStack(spacing: 10) {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Color.studioAccent)
                                Text("Tap the canvas to place")
                                    .font(.subheadline.weight(.medium))
                                Button("Cancel") {
                                    model.placement = nil
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.studioAccent)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .liquidGlassCapsule()
                            .padding(.top, edgeInset)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, leadingClearance)
                        .padding(.trailing, trailingClearance)
                        .animation(.snappy(duration: 0.25), value: leadingClearance)
                        .animation(.snappy(duration: 0.25), value: trailingClearance)
                    }

                    // Bottom floating Scope (when active in fullEditor) + Simulation Playback Pill.
                    VStack(spacing: 10) {
                        Spacer(minLength: 0)
                        if current == .fullEditor, model.showsProbe {
                            ScopeView(model: model)
                                .frame(height: 210)
                                .liquidGlassPanel(cornerRadius: 20)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        SimulationPill(model: model, showsStop: current == .fullEditor)
                    }
                    .padding(.leading, leadingClearance)
                    .padding(.trailing, trailingClearance)
                    .padding(.bottom, edgeInset)
                    .animation(.snappy(duration: 0.25), value: leadingClearance)
                    .animation(.snappy(duration: 0.25), value: trailingClearance)
                    .animation(.snappy(duration: 0.25), value: model.showsProbe)

                    // Floating Left Component Library Liquid Glass Sidebar.
                    if libraryVisible {
                        HStack {
                            ComponentLibraryView(model: model, store: settings.syncedStore)
                                .frame(width: libraryWidth)
                                .liquidGlassPanel(cornerRadius: 20)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, edgeInset)
                        .padding(.top, edgeInset)
                        .padding(.bottom, edgeInset)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    }

                    // Floating Right Inspector Liquid Glass Sidebar.
                    if inspectorVisible {
                        HStack {
                            Spacer(minLength: 0)
                            InspectorView(model: model)
                                .frame(width: inspectorWidth)
                                .liquidGlassPanel(cornerRadius: 20)
                        }
                        .padding(.trailing, edgeInset)
                        .padding(.top, edgeInset)
                        .padding(.bottom, edgeInset)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(.top, topBarAllowance)
                .animation(.snappy(duration: 0.25), value: libraryVisible)
                .animation(.snappy(duration: 0.25), value: inspectorVisible)

                // Standalone fallback top bar (only used if hosted outside BreadboardDocumentViewController).
                if showsNavigationChrome {
                    VStack(spacing: 0) {
                        fallbackTopBar(mode: current)
                        Spacer(minLength: 0)
                    }
                }
            }
            .onChange(of: current, initial: true) { _, new in
                adopt(new, fitsBoth: fitsBoth)
            }
            .onChange(of: chrome.showsLibrary) { _, shown in
                if shown, !fitsBoth { chrome.showsInspector = false }
            }
            .onChange(of: chrome.showsInspector) { _, shown in
                if shown, !fitsBoth { chrome.showsLibrary = false }
            }
            .onAppear {
                wireChromeCallbacks(mode: current)
            }
            .onChange(of: current) { _, new in
                wireChromeCallbacks(mode: new)
            }
            .sheet(isPresented: probeSheet(current)) {
                ScopeView(model: model)
                    .presentationDetents([.height(280), .medium])
                    .presentationBackgroundInteraction(.enabled)
            }
        }
        // Keep keyboard shortcuts available even when toolbar items live in UINavigationBar.
        .background {
            Group {
                Button("Undo") { model.undo() }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!model.canUndo)
                Button("Redo") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
            LiveSyncSheet(
                sync: model.sync,
                isOn: Binding(get: { model.isSharing }, set: { model.setSharing($0) })
            ) { session in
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

    private func wireChromeCallbacks(mode currentMode: WorkspaceMode) {
        chrome.onToggleLibrary = {
            withAnimation(.snappy(duration: 0.25)) {
                chrome.showsLibrary.toggle()
            }
        }
        chrome.onToggleInspector = {
            withAnimation(.snappy(duration: 0.25)) {
                chrome.showsInspector.toggle()
            }
        }
        chrome.onZoomToFit = {
            handle.view?.zoomToFit()
        }
        chrome.onShowSync = {
            model.sync.refresh()
            if currentMode == .viewOnly { model.showsProbe = false }
            showsSync = true
        }
        chrome.onShowOutline = {
            if currentMode == .viewOnly { model.showsProbe = false }
            showsOutline = true
        }
        chrome.onShowSettings = {
            if currentMode == .viewOnly { model.showsProbe = false }
            showsSettings = true
        }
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
        chrome.mode = new
        model.canEdit = new == .fullEditor
        chrome.showsLibrary = new == .fullEditor
        chrome.showsInspector = new == .fullEditor && fitsBoth
    }

    private func fallbackTopBar(mode: WorkspaceMode) -> some View {
        HStack(spacing: 12) {
            Button("Circuits", systemImage: "chevron.backward", action: onClose)
            if mode == .fullEditor {
                Button("Library", systemImage: "sidebar.left") {
                    chrome.onToggleLibrary?()
                }
                .foregroundStyle(chrome.showsLibrary ? Color.studioAccent : .primary)
            }
            Spacer(minLength: 0)
            if mode == .fullEditor {
                HStack(spacing: 14) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
                        .disabled(!model.canUndo)
                    Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
                        .disabled(!model.canRedo)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .liquidGlassCapsule()
            }
            HStack(spacing: 14) {
                SyncBadge(sync: model.sync) { chrome.onShowSync?() }
                Button("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") {
                    chrome.onZoomToFit?()
                }
                Button("Outline", systemImage: "list.bullet.rectangle") {
                    chrome.onShowOutline?()
                }
                Button("Settings", systemImage: "gearshape") {
                    chrome.onShowSettings?()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .liquidGlassCapsule()

            if mode == .fullEditor {
                Button("Inspector", systemImage: "sidebar.right") {
                    chrome.onToggleInspector?()
                }
                .foregroundStyle(chrome.showsInspector ? Color.studioAccent : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .liquidGlassCapsule()
            }
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct ToolRail: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 4) {
            ForEach(CanvasTool.allCases) { tool in
                toolButton(tool.displayName, tool.systemImage, isOn: model.tool == tool) {
                    withAnimation(.snappy(duration: 0.18)) {
                        model.tool = tool
                    }
                }
            }
            if !model.selection.isEmpty {
                Divider()
                    .frame(width: 26)
                    .opacity(0.5)
                    .padding(.vertical, 2)
                if !model.selection.componentIDs.isEmpty {
                    toolButton("Rotate", "rotate.right") { model.rotateSelection() }
                        .keyboardShortcut("r", modifiers: [])
                    toolButton("Flip", "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                        model.flipSelection()
                    }
                }
                toolButton("Delete", "trash", isDestructive: true) { model.deleteSelection() }
                    .keyboardShortcut(.delete, modifiers: [])
            }
        }
        .padding(6)
        .liquidGlassCapsule()
    }

    private func toolButton(
        _ title: String,
        _ image: String,
        isOn: Bool = false,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .font(.system(size: 16, weight: isOn ? .semibold : .medium))
                .foregroundStyle(
                    isOn ? Color.white : (isDestructive ? Color.red : Color.primary)
                )
                .frame(width: 38, height: 38)
                .background(
                    Circle().fill(isOn ? Color.studioAccent : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .hoverEffect(.highlight)
    }
}

private struct SimulationPill: View {
    @ObservedObject var model: EditorModel
    let showsStop: Bool

    var body: some View {
        let running = model.isSimulating && !model.isPaused
        HStack(spacing: 8) {
            Button {
                if running { model.pause() } else { model.play() }
            } label: {
                Image(systemName: running ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(running ? Color.white : Color.primary)
                    .frame(width: 36, height: 34)
                    .background(
                        Capsule().fill(running ? Color.studioAccent : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(running ? "Pause" : "Play")
            .hoverEffect(.highlight)

            pillIconButton("Step", systemImage: "forward.frame.fill") { model.step() }
            pillIconButton("Reset", systemImage: "arrow.counterclockwise") { model.reset() }

            if showsStop, model.isSimulating {
                pillIconButton("Stop", systemImage: "stop.fill", tint: .red) { model.stop() }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .liquidGlassCapsule()
    }

    private func pillIconButton(
        _ title: String,
        systemImage: String,
        tint: Color = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .hoverEffect(.highlight)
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
            Image(systemName: sync.errorMessage != nil ? "exclamationmark.triangle"
                  : sync.isRunning ? "antenna.radiowaves.left.and.right"
                  : "antenna.radiowaves.left.and.right.slash")
                .foregroundStyle(sync.isActive ? Color.white : Color.secondary)
                .frame(width: 40, height: 40)
                .background(sync.isActive ? Color.accentColor : .clear, in: Capsule())
        }
        .accessibilityLabel("Live Share")
        .accessibilityAddTraits(sync.isActive ? .isSelected : [])
    }
}

private struct LiveSyncSheet: View {
    @ObservedObject var sync: LiveSyncController
    @Binding var isOn: Bool
    let onJoined: (DocumentSyncSession) -> Void
    @StateObject private var join = NearbyJoinModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Live Share", isOn: $isOn)
                    if let error = sync.errorMessage { Text(error).foregroundStyle(.red) }
                }
                if !sync.requests.isEmpty {
                    Section("Wants to Join") {
                        ForEach(sync.requests) { request in
                            HStack(spacing: 16) {
                                Text(request.name)
                                Spacer(minLength: 0)
                                Button("Decline") { sync.answer(request.id, allow: false) }
                                Button("Allow") { sync.answer(request.id, allow: true) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                if !sync.devices.isEmpty {
                    Section("Devices") {
                        ForEach(sync.devices) { device in
                            HStack {
                                Text(device.name)
                                Spacer(minLength: 0)
                                Button("Remove \(device.name)", systemImage: "xmark.circle.fill") {
                                    sync.remove(device.id)
                                }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                                .buttonStyle(.borderless)
                            }
                            .swipeActions {
                                Button("Remove", role: .destructive) { sync.remove(device.id) }
                            }
                        }
                    }
                }
                if isOn {
                    NearbyJoinSections(model: join, connected: sync.connectedDeviceIDs)
                }
            }
            .navigationTitle("Live Share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear {
            join.onJoined = onJoined
            join.start()
        }
        .onChange(of: isOn) { _, on in
            if on { join.start() } else { join.stop() }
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
