import CircuitCanvas
import CircuitCore
import SwiftUI

/// How the workspace arranges itself, from the window alone, never from the device model.
enum WorkspaceArrangement: Equatable {
    /// Sidebars beside the canvas.
    case wide
    /// A short, wide window such as a phone on its side: one panel beside the canvas.
    case short
    /// Narrow: the panel is a sheet with resizable heights.
    case narrow

    init(size: CGSize) {
        if WorkspaceEditingPolicy.fitsSidebar(width: size.width, height: size.height) {
            self = .wide
        } else if size.width >= 560, size.width > size.height {
            self = .short
        } else {
            self = .narrow
        }
    }
}

/// Bridges workspace state between `AdaptiveWorkspaceView` and
/// `BreadboardDocumentViewController`'s native `UINavigationBar`.
@MainActor
final class WorkspaceChromeController: ObservableObject {
    @Published var arrangement = WorkspaceArrangement.narrow
    @Published var canEdit = false
    /// The leading sidebar of a wide window.
    @Published var showsLibrary = true
    /// The trailing sidebar of a wide window.
    @Published var showsInspector = true
    /// The one tabbed panel of a smaller window.
    @Published var showsPanel = false
}

/// One screen for every window size. Everything for viewing, simulating and editing is always
/// here; the size only decides where it goes. A device set up as a monitor leaves out editing.
struct AdaptiveWorkspaceView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: StudioSettings
    @ObservedObject var chrome: WorkspaceChromeController

    @AppStorage(WorkspaceEditingPolicy.monitorOnlyKey) private var isMonitor = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var handle = CanvasHandle()
    @State private var libraryTab = SidebarTab.components
    @State private var inspectorTab = SidebarTab.properties
    @State private var panelTab = SidebarTab.outline
    @State private var detent = PresentationDetent.height(Self.smallDetent)
    /// How tall the panel's sheet is now, down to the edge of the screen.
    @State private var sheetHeight = Self.smallDetent

    private static let smallDetent: CGFloat = 320
    private let sidebarWidth: CGFloat = 300
    private let inset: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            let arrangement = WorkspaceArrangement(size: proxy.size)
            let mode = WorkspaceEditingPolicy.mode(monitorOnly: isMonitor)
            let fitsBoth = proxy.size.width >= WorkspaceEditingPolicy.dualSidebarWidth
            let isSplit = model.splitView != nil
            ZStack {
                // Full bleed, so the grid runs on behind the glass.
                if !isSplit {
                    if model.primaryView == .board3D {
                        // The board itself stays between the sidebars, in the centre column.
                        Board3DBackdrop()
                            .ignoresSafeArea()
                    } else {
                        ViewContent(model: model, handle: handle, view: model.primaryView)
                            .ignoresSafeArea()
                    }
                }
                HStack(spacing: inset) {
                    if arrangement == .wide, chrome.showsLibrary {
                        sidebar(libraryTabs, selection: $libraryTab)
                            .transition(.move(edge: .leading))
                    }
                    centre(arrangement: arrangement, isSplit: isSplit)
                    if arrangement == .wide, chrome.showsInspector {
                        sidebar(SidebarTab.inspector, selection: $inspectorTab)
                            .transition(.move(edge: .trailing))
                    }
                    if arrangement == .short, chrome.showsPanel {
                        sidebar(panelTabs, selection: $panelTab) { chrome.showsPanel = false }
                            .transition(.move(edge: .trailing))
                    }
                }
                .padding(.horizontal, inset)
                .padding(.bottom, bottomGap(arrangement, proxy))
                // A sheet at its smaller heights must not cover the controls.
                .padding(.bottom, arrangement == .narrow && chrome.showsPanel ? sheetClearance(proxy) : 0)
                // A phone has no height to spare, so its bars sit just above the home indicator.
                .ignoresSafeArea(.container, edges: arrangement == .wide ? [] : .bottom)
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: chrome.showsLibrary)
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: chrome.showsInspector)
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: chrome.showsPanel)
            }
            .onChange(of: Arrangement(arrangement: arrangement, mode: mode), initial: true) { _, new in
                adopt(new, fitsBoth: fitsBoth)
            }
            // Each pane of a split frames the circuit in its own bounds.
            .onChange(of: isSplit) { _, split in
                if split { handle.visibleFrame = .zero }
            }
            .onChange(of: model.placement) { _, placing in
                // The panel covers the canvas the part goes on.
                if placing != nil { chrome.showsPanel = false }
            }
            .onChange(of: chrome.showsLibrary) { _, shown in
                if shown, !fitsBoth { chrome.showsInspector = false }
            }
            .onChange(of: chrome.showsInspector) { _, shown in
                if shown, !fitsBoth { chrome.showsLibrary = false }
            }
            .sheet(isPresented: sheetShown(arrangement)) {
                TabbedPanel(tabs: panelTabs, selection: $panelTab, model: model) { chrome.showsPanel = false }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.bottom } action: {
                        sheetHeight = $0
                    }
                    .presentationDetents([.height(Self.smallDetent), .medium, .large], selection: $detent)
                    .presentationDragIndicator(.visible)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    .preferredColorScheme(colorScheme)
            }
        }
        // Keyboard shortcuts work even when their buttons live in the navigation bar.
        .background {
            Group {
                Button("Undo") { model.undo() }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!model.canUndo)
                Button("Redo") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
                ForEach(Nudge.all) { nudge in
                    Button(nudge.title) { model.nudgeSelection(dx: nudge.dx, dy: nudge.dy) }
                        .keyboardShortcut(nudge.key, modifiers: nudge.modifiers)
                }
                .disabled(model.selection.isEmpty)
                Button("Cancel Placement") { model.placement = nil }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(model.placement == nil)
                Button("Breadboard View") { model.show(.breadboard) }
                    .keyboardShortcut("1", modifiers: [.command, .control])
                Button("Schematic View") { model.show(.schematic) }
                    .keyboardShortcut("2", modifiers: [.command, .control])
                Button("PCB View") { model.show(.pcb) }
                    .keyboardShortcut("3", modifiers: [.command, .control])
                Button("3D Preview") { model.show(.board3D) }
                    .keyboardShortcut("4", modifiers: [.command, .control])
                Button("Find Component") {
                    if chrome.arrangement == .wide {
                        libraryTab = .components
                        chrome.showsLibrary = true
                    } else {
                        openPanel(.components, detent: .large)
                    }
                    model.wantsComponentSearch = true
                }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(!model.canEdit)
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        // The keyboard must not rearrange the window mid-typing.
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(colorScheme)
        .onChange(of: scenePhase) { _, phase in model.setActive(phase != .background) }
    }

    // MARK: - Canvas column

    private func centre(arrangement: WorkspaceArrangement, isSplit: Bool) -> some View {
        VStack(spacing: inset) {
            viewBar(arrangement: arrangement)

            ZStack {
                if isSplit {
                    splitPanes(arrangement: arrangement)
                } else {
                    // The space the chrome leaves clear is where the circuit gets framed.
                    Color.clear
                        .allowsHitTesting(false)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { handle.visibleFrame = $0 }
                    if model.primaryView == .board3D {
                        ViewContent(model: model, handle: handle, view: .board3D)
                    }
                    EmptyViewHint(model: model, view: model.primaryView)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                if !isSplit, showsTools, arrangement == .wide { ToolRail(model: model, handle: handle) }
            }
            .overlay(alignment: .top) {
                if model.placement != nil {
                    banner("Tap the canvas to place") { model.placement = nil }
                } else if model.isWiring {
                    banner("Tap where the wire ends") { model.isWiring = false }
                } else if let notice = model.notice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassSurface(Capsule())
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !isSplit, model.primaryView != .board3D { ZoomControls(handle: handle) }
            }
            .overlay(alignment: .bottom) {
                if arrangement != .wide, showsTools, !model.selection.isEmpty {
                    SelectionBar(model: model) { openPanel(.properties, detent: .medium) }
                        // Clear of the zoom buttons on a phone's width.
                        .padding(.trailing, arrangement == .narrow ? StudioUI.touch + inset : 0)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !isSplit {
                    boardControls(for: model.primaryView)
                        // Clear of the zoom buttons in the other corner.
                        .padding(.trailing, model.primaryView == .board3D ? 0 : StudioUI.touch + inset)
                }
            }

            if model.boardResults != nil, model.primaryView == .pcb || (isSplit && model.splitView == .pcb) {
                BoardResultsView(model: model)
                    .frame(maxHeight: arrangement == .short ? 130 : 180)
                    .fixedSize(horizontal: false, vertical: true)
                    .glassPanel()
            }
            // The instruments sit under the circuit, never over it.
            if arrangement == .wide {
                if model.showsProbe || model.showsMeter { wideInstruments }
            } else if model.showsProbe {
                scope(height: arrangement == .short ? 140 : 200)
            }
            if arrangement != .wide, model.showsMeter {
                ScrollView {
                    MeterView(model: model, isCompact: arrangement == .short)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
                .glassPanel()
            }
            if arrangement == .wide || !model.canEdit || model.isSimulating || model.primaryView == .board3D {
                controlBar(arrangement)
            } else if arrangement == .short {
                HStack(spacing: inset) {
                    editBar
                    controlBar(arrangement)
                }
            } else {
                editBar
                controlBar(arrangement)
            }
        }
        .animation(.snappy(duration: 0.25), value: model.showsProbe)
        .animation(.snappy(duration: 0.25), value: model.showsMeter)
    }

    private func scope(height: CGFloat) -> some View {
        ScopeView(model: model)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .glassPanel()
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// The scope and meter of a wide window, side by side where there is width for both.
    private var wideInstruments: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: inset) {
                if model.showsProbe {
                    scope(height: 200)
                        .frame(minWidth: 240)
                }
                if model.showsMeter { meter.frame(width: 300) }
            }
            VStack(spacing: inset) {
                if model.showsProbe { scope(height: 150) }
                if model.showsMeter { meter.frame(maxWidth: .infinity) }
            }
        }
    }

    private var meter: some View {
        MeterView(model: model)
            .glassPanel()
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var editBar: some View {
        EditBar(model: model, handle: handle, showsTools: showsTools) {
            openPanel(.components, detent: .large)
        }
    }

    private func controlBar(_ arrangement: WorkspaceArrangement) -> some View {
        ControlBar(
            model: model,
            settings: settings,
            onToggleScope: {
                model.showsProbe.toggle()
                if arrangement != .wide, model.showsProbe { model.showsMeter = false }
            },
            onToggleMeter: {
                model.showsMeter.toggle()
                model.multimeter.placementMode = model.showsMeter && model.multimeter.redEndpoint == nil
                    ? .placingRed : .none
                if arrangement != .wide, model.showsMeter { model.showsProbe = false }
            }
        )
    }

    private func openPanel(_ tab: SidebarTab, detent: PresentationDetent) {
        panelTab = tab
        self.detent = detent
        chrome.showsPanel = true
    }

    private func viewBar(arrangement: WorkspaceArrangement) -> some View {
        HStack(spacing: arrangement == .wide ? inset : 6) {
            viewPicker(label: "View", selection: Binding(get: { model.primaryView }, set: { model.show($0) }))
            PanelButton(
                title: "Split View",
                symbol: arrangement == .narrow ? "rectangle.split.1x2" : "rectangle.split.2x1",
                isOn: model.splitView != nil
            ) {
                model.toggleSplit()
            }
            .glassChrome(Capsule(), trimming: .vertical)
        }
        .frame(maxWidth: 520)
    }

    private func viewPicker(label: String, selection: Binding<StudioView>) -> some View {
        GlassSegmented(
            label: label,
            segments: StudioView.allCases.map { .init(value: $0, title: $0.title, symbol: $0.symbol) },
            selection: selection
        )
    }

    private var showsTools: Bool {
        model.canEdit && !model.isSimulating && !model.primaryView.isBoard
    }

    @ViewBuilder
    private func boardControls(for view: StudioView) -> some View {
        switch view {
        case .pcb: BoardControls(model: model)
        case .board3D: Board3DControls(model: model)
        case .breadboard, .schematic: EmptyView()
        }
    }

    private func splitPanes(arrangement: WorkspaceArrangement) -> some View {
        let paneSpacing: CGFloat = arrangement == .short ? 4 : inset
        return GeometryReader { proxy in
            // Circuits are wide, so a narrow window stacks them even when it is a little wider than tall.
            let isSideBySide = proxy.size.width > proxy.size.height && proxy.size.width >= 640
            let layout = isSideBySide
                ? AnyLayout(HStackLayout(spacing: inset)) : AnyLayout(VStackLayout(spacing: inset))
            layout {
                pane(model.primaryView, isSecond: false, arrangement: arrangement)
                    // On wide windows, align both circuits horizontally below the second pane's picker.
                    // Short landscape phones have tight vertical space and use the full height.
                    .padding(.top, isSideBySide && arrangement == .wide ? StudioUI.touch + inset : 0)
                if let second = model.splitView {
                    VStack(spacing: paneSpacing) {
                        viewPicker(
                            label: "Split view",
                            selection: Binding(get: { second }, set: { model.showInSplit($0) })
                        )
                        pane(second, isSecond: true, arrangement: arrangement)
                    }
                }
            }
        }
    }

    /// One half of a split, with the controls that act on it inside its own bounds.
    private func pane(_ view: StudioView, isSecond: Bool, arrangement: WorkspaceArrangement) -> some View {
        let shape = RoundedRectangle(cornerRadius: StudioUI.panelRadius, style: .continuous)
        // One set of zoom buttons serves both panes. The 3D view has no use for them.
        let hasZoom = isSecond ? view != .board3D : model.splitView == .board3D && view != .board3D
        return ViewContent(model: model, handle: handle, view: view)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
            .overlay { EmptyViewHint(model: model, view: view) }
            .overlay(alignment: .topLeading) {
                if !isSecond, showsTools, arrangement == .wide {
                    ToolRail(model: model, handle: handle)
                        .padding(inset)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !isSecond || view != model.primaryView {
                    boardControls(for: view)
                        .padding(inset)
                        .padding(.trailing, hasZoom ? StudioUI.touch + inset : 0)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if hasZoom {
                    ZoomControls(handle: handle)
                        .padding(inset)
                }
            }
    }

    private func banner(_ text: String, onCancel: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.subheadline.weight(.medium))
            Button("Cancel", action: onCancel)
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: StudioUI.touch, minHeight: StudioUI.touch)
                .contentShape(.rect)
        }
        .padding(.horizontal, 16)
        .glassSurface(Capsule())
    }

    // MARK: - Sidebars

    private var libraryTabs: [SidebarTab] {
        // A monitor has no use for parts to place.
        model.canEdit ? SidebarTab.library : SidebarTab.library.filter { $0 != .components }
    }

    private var panelTabs: [SidebarTab] { libraryTabs + SidebarTab.inspector }

    private func sidebar(
        _ tabs: [SidebarTab], selection: Binding<SidebarTab>, onClose: (() -> Void)? = nil
    ) -> some View {
        TabbedPanel(tabs: tabs, selection: selection, model: model, onClose: onClose)
            .frame(width: sidebarWidth)
            .frame(maxHeight: .infinity)
            .glassPanel()
    }

    private func sheetShown(_ arrangement: WorkspaceArrangement) -> Binding<Bool> {
        Binding(
            get: { arrangement == .narrow && chrome.showsPanel },
            set: { if !$0, arrangement == .narrow { chrome.showsPanel = false } }
        )
    }

    private func bottomGap(_ arrangement: WorkspaceArrangement, _ proxy: GeometryProxy) -> CGFloat {
        arrangement != .wide && proxy.safeAreaInsets.bottom > 0 ? 14 : inset
    }

    private func sheetClearance(_ proxy: GeometryProxy) -> CGFloat {
        guard detent != .large else { return 0 }
        // The sheet floats a little above the screen's edge.
        return max(0, sheetHeight + 2 * inset - bottomGap(.narrow, proxy))
    }

    // MARK: - State

    private struct Arrangement: Equatable {
        let arrangement: WorkspaceArrangement
        let mode: WorkspaceMode
    }

    private func adopt(_ new: Arrangement, fitsBoth: Bool) {
        let canEdit = new.mode == .fullEditor
        model.canEdit = canEdit
        model.movesOnlySelected = new.arrangement != .wide
        // A monitor opens a circuit already running.
        if !canEdit, !model.isSimulating { model.play() }
        chrome.canEdit = canEdit
        chrome.arrangement = new.arrangement
        chrome.showsPanel = false
        chrome.showsLibrary = new.arrangement == .wide && (fitsBoth || canEdit)
        chrome.showsInspector = new.arrangement == .wide && fitsBoth
        // A narrow window shows one instrument at a time.
        if new.arrangement != .wide, model.showsProbe { model.showsMeter = false }
        handle.zoomToFit()
    }

    private var colorScheme: ColorScheme? {
        switch settings.effectiveTheme {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

/// One way of looking at the circuit.
struct ViewContent: View {
    @ObservedObject var model: EditorModel
    let handle: CanvasHandle
    let view: StudioView

    var body: some View {
        if let mode = view.circuitMode {
            CircuitCanvasView(model: model, handle: handle, mode: mode)
        } else if view == .pcb {
            BoardCanvasView(model: model, handle: handle)
        } else {
            Board3DView(model: model)
        }
    }
}

/// Says what to do about a view with nothing in it.
private struct EmptyViewHint: View {
    @ObservedObject var model: EditorModel
    let view: StudioView

    var body: some View {
        if isEmpty, model.placement == nil {
            VStack(spacing: 6) {
                Image(systemName: view.symbol)
                    .font(.title2)
                    .accessibilityHidden(true)
                Text("Nothing here yet")
                    .font(.headline)
                Text(model.canEdit ? "Choose a part, then tap the canvas." : "Switch to Edit to add parts.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(Color.studioSecondary)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.horizontal, 64)
            .frame(maxWidth: 420)
            .allowsHitTesting(false)
        }
    }

    private var isEmpty: Bool {
        let document = model.document
        switch view {
        case .breadboard:
            return document.components.isEmpty && document.breadboards.isEmpty && document.wires.isEmpty
                && document.labels.isEmpty && document.netLabels.isEmpty
        case .schematic:
            return document.components.isEmpty && document.labels.isEmpty && document.netLabels.isEmpty
        case .board3D:
            return document.components.isEmpty && document.pcbBoards.isEmpty && document.pcbFootprints.isEmpty
        case .pcb:
            // The layout says so itself.
            return false
        }
    }
}

/// One arrow key, alone or with Shift, and how far it moves the selection.
private struct Nudge: Identifiable {
    let id: Int
    let title: String
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let dx: Int
    let dy: Int

    static let all: [Nudge] = {
        let arrows: [(String, KeyEquivalent, Int, Int)] = [
            ("Left", .leftArrow, -1, 0),
            ("Right", .rightArrow, 1, 0),
            ("Up", .upArrow, 0, -1),
            ("Down", .downArrow, 0, 1),
        ]
        return arrows.enumerated().flatMap { index, arrow in
            [
                Nudge(id: index, title: "Move \(arrow.0)", key: arrow.1, modifiers: [], dx: arrow.2, dy: arrow.3),
                Nudge(
                    id: index + arrows.count, title: "Move \(arrow.0) Further", key: arrow.1, modifiers: .shift,
                    dx: arrow.2 * 5, dy: arrow.3 * 5
                ),
            ]
        }
    }()
}

/// How a drag across empty canvas selects, and whether a finger does it too.
private struct SelectionModeMenu: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: StudioSettings

    var body: some View {
        Menu {
            Picker("Selection Mode", selection: $settings.boxSelection) {
                ForEach(BoxSelectionRule.allCases, id: \.self) { rule in
                    Label(rule.title, systemImage: rule.systemImage)
                        .tag(rule)
                }
            }
            Toggle(isOn: $model.dragSelects) {
                Label("Select by Dragging a Finger", systemImage: "hand.draw")
            }
        } label: {
            Image(systemName: settings.boxSelection.systemImage)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(model.dragSelects ? Color.studioAccent : .primary)
                .frame(minWidth: StudioUI.touch, minHeight: StudioUI.touch)
                .contentShape(.rect)
        }
        .hoverEffect(.highlight)
        .accessibilityLabel("Selection mode")
        .accessibilityValue(settings.boxSelection.title)
        .accessibilityIdentifier("selection-mode")
    }
}

private struct ToolRail: View {
    @ObservedObject var model: EditorModel
    let handle: CanvasHandle

    var body: some View {
        ViewThatFits(in: .vertical) {
            buttons
            ScrollView { buttons }.scrollIndicators(.hidden)
        }
        .clipShape(.rect(cornerRadius: StudioUI.panelRadius, style: .continuous))
        .glassChrome(Capsule(), trimming: .horizontal)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var buttons: some View {
        VStack(spacing: 0) {
            ForEach(CanvasTool.allCases) { tool in
                PanelButton(title: tool.displayName, symbol: tool.systemImage, isOn: model.tool == tool) {
                    model.tool = tool
                }
            }
            SelectionModeMenu(model: model, settings: model.settings)
            PanelButton(title: "Lay Out on Breadboard", symbol: "wand.and.stars") {
                if model.layOutOnBreadboard() {
                    Task { @MainActor in handle.zoomToFit() }
                }
            }
            if !model.selection.isEmpty {
                Divider()
                    .frame(width: 26)
                    .padding(.vertical, 2)
                if !model.selection.componentIDs.isEmpty {
                    PanelButton(title: "Rotate", symbol: "rotate.right") { model.rotateSelection() }
                        .keyboardShortcut("r", modifiers: [])
                    PanelButton(title: "Flip", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                        model.flipSelection()
                    }
                }
                if model.canDuplicate {
                    PanelButton(title: "Duplicate", symbol: "plus.square.on.square") { model.duplicateSelection() }
                        .keyboardShortcut("d", modifiers: [.command])
                }
                PanelButton(title: "Delete", symbol: "trash", tint: .red) { model.deleteSelection() }
                    .keyboardShortcut(.delete, modifiers: [])
            }
        }
    }
}

/// The editing tools of a small window, within reach of a thumb. A phone keeps to one row; a
/// narrow iPad window has the height for a second, so nothing goes into a menu there.
private struct EditBar: View {
    @ObservedObject var model: EditorModel
    let handle: CanvasHandle
    /// The board views only have undo and redo.
    let showsTools: Bool
    let onAdd: () -> Void

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        toolButtons
                        if showsTools { divider }
                        actionButtons
                    }
                    VStack(spacing: 0) {
                        HStack(spacing: 0) { toolButtons }
                        HStack(spacing: 0) { actionButtons }
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    row(CanvasTool.allCases)
                    // Dragging pans anyway, and the scope probes with a tap, so these two can fold away.
                    row([.select, .wire])
                }
            }
        }
        .padding(.horizontal, 6)
        .glassChrome(
            RoundedRectangle(cornerRadius: StudioUI.panelRadius, style: .continuous), trimming: .vertical, by: 1)
    }

    private func row(_ tools: [CanvasTool]) -> some View {
        HStack(spacing: 0) {
            if showsTools {
                PanelButton(title: "Add Part", symbol: "plus", action: onAdd)
                ForEach(tools) { tool in
                    PanelButton(title: tool.displayName, symbol: tool.systemImage, isOn: model.tool == tool) {
                        model.tool = tool
                    }
                }
                more(CanvasTool.allCases.filter { !tools.contains($0) })
                divider
            }
            historyButtons
        }
    }

    private var divider: some View {
        Divider().frame(height: 26).padding(.horizontal, 2)
    }

    @ViewBuilder
    private var toolButtons: some View {
        if showsTools {
            PanelButton(title: "Add Part", symbol: "plus", action: onAdd)
            ForEach(CanvasTool.allCases) { tool in
                PanelButton(title: tool.displayName, symbol: tool.systemImage, isOn: model.tool == tool) {
                    model.tool = tool
                }
            }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if showsTools {
            SelectionModeMenu(model: model, settings: model.settings)
            PanelButton(title: "Lay Out on Breadboard", symbol: "wand.and.stars") { layOut() }
            PanelButton(title: "Select All", symbol: "checkmark.rectangle.stack") { model.selectAll() }
        }
        historyButtons
    }

    @ViewBuilder
    private var historyButtons: some View {
        PanelButton(title: "Undo", symbol: "arrow.uturn.backward") { model.undo() }
            .disabled(!model.canUndo)
            .opacity(model.canUndo ? 1 : 0.4)
        PanelButton(title: "Redo", symbol: "arrow.uturn.forward") { model.redo() }
            .disabled(!model.canRedo)
            .opacity(model.canRedo ? 1 : 0.4)
    }

    private func layOut() {
        if model.layOutOnBreadboard() {
            Task { @MainActor in handle.zoomToFit() }
        }
    }

    private func more(_ folded: [CanvasTool]) -> some View {
        Menu {
            ForEach(folded) { tool in
                Button(tool.displayName, systemImage: tool.systemImage) { model.tool = tool }
            }
            Button("Lay Out on Breadboard", systemImage: "wand.and.stars") { layOut() }
            Button("Select All", systemImage: "checkmark.rectangle.stack") { model.selectAll() }
            Toggle("Select by Dragging", systemImage: "hand.draw", isOn: $model.dragSelects)
            Picker("Selection Shape", selection: Binding(
                get: { model.settings.boxSelection }, set: { model.settings.boxSelection = $0 }
            )) {
                ForEach(BoxSelectionRule.allCases, id: \.self) { Label($0.title, systemImage: $0.systemImage).tag($0) }
            }
            .pickerStyle(.menu)
        } label: {
            // A folded tool that is in use shows here, or nothing would say which one is on.
            let active = folded.first { $0 == model.tool }
            Image(systemName: active?.systemImage ?? "ellipsis")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active != nil || model.dragSelects ? Color.studioAccent : .primary)
                .frame(minWidth: StudioUI.touch, minHeight: StudioUI.touch)
                .contentShape(.rect)
        }
        .accessibilityLabel("More Tools")
    }
}

/// What can be done to the selection, shown only while there is one.
private struct SelectionBar: View {
    @ObservedObject var model: EditorModel
    let onProperties: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            PanelButton(title: "Properties", symbol: "slider.horizontal.3", action: onProperties)
            if !model.selection.componentIDs.isEmpty {
                PanelButton(title: "Rotate", symbol: "rotate.right") { model.rotateSelection() }
                PanelButton(title: "Flip", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                    model.flipSelection()
                }
            }
            if model.canDuplicate {
                PanelButton(title: "Duplicate", symbol: "plus.square.on.square") { model.duplicateSelection() }
            }
            PanelButton(title: "Delete", symbol: "trash", tint: .red) { model.deleteSelection() }
        }
        .padding(.horizontal, 6)
        .glassChrome(Capsule(), trimming: .vertical, by: 1)
        .fixedSize()
    }
}
