import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine
import Combine
import Foundation
import UniformTypeIdentifiers

public enum DrawerTab: String, CaseIterable, Identifiable {
    case oscilloscope = "Oscilloscope"
    case logicAnalyzer = "Logic Analyzer"

    public var id: String { rawValue }
}

private struct ClipboardPayload {
    var components: [ComponentInstance]
    var breadboards: [BreadboardInstance]
    var wires: [Wire]
    var labels: [CanvasLabel]
    var netLabels: [NetLabel]
    var wireBuses: [WireBus]
}

/// Live solver output, kept apart from `StudioViewModel` so the 30 Hz ticks
/// only re-render views that show readings (and never the menu bar).
@MainActor
public final class SimulationStore: ObservableObject {
    @Published public var snapshot: SimulationSnapshot = .empty

    public init() {}
}

@MainActor
public final class StudioViewModel: ObservableObject {
    // MARK: - Published State

    @Published public var document: CircuitDocument {
        didSet {
            if !isReplacingDocument { onDocumentEdited?() }
        }
    }
    /// Set by live sync: called after every change to the open circuit.
    var onDocumentEdited: (() -> Void)?
    /// Set while undo or redo changes the document, so that Live Share can tell.
    private(set) var isRestoringHistory = false
    /// Set by live sync: called after a different circuit takes this one's place.
    var onDocumentReplaced: (() -> Void)?
    /// The schematic of the circuit, and the one held still under a drag.
    var schematicCache: SchematicSheet?
    var schematicGesture: SchematicSheet?
    var isDraggingOnCanvas = false
    private var isReplacingDocument = false
    @Published public var selection = CanvasSelection() {
        didSet {
            // The outline selects every annotation through `labelIDs`; net labels live in `netLabelIDs`.
            guard !selection.labelIDs.isEmpty else { return }
            let netIDs = selection.labelIDs.intersection(document.netLabels.map(\.id))
            guard !netIDs.isEmpty else { return }
            selection.netLabelIDs.formUnion(netIDs)
            selection.labelIDs.subtract(netIDs)
        }
    }
    /// Choosing Probe is how measuring starts, so the multimeter opens with it.
    @Published public var tool: CanvasTool = .select {
        didSet { if tool == .probe { showMultimeter = true } }
    }
    /// The main pane shows the board layout; otherwise `settings.renderStyle` picks the view.
    @Published var isPCBView = false
    @Published public internal(set) var isSplitView = false {
        didSet { settings.defaults.set(isSplitView, forKey: SessionKey.splitActive) }
    }
    @Published public internal(set) var secondaryViewMode: CanvasViewMode = .schematic {
        didSet { settings.defaults.set(secondaryViewMode.rawValue, forKey: SessionKey.splitSecondaryMode) }
    }
    @Published var pcbTraceSelection: Set<UUID> = []
    @Published var pcbViaSelection: Set<UUID> = []
    @Published var pcbRouteLayer: PCBCopperLayer = .frontCopper
    /// What the board's results panel is showing, if it is open.
    @Published var pcbPanel: PCBPanelContent?
    @Published var isAutoRouting = false
    var autoRouteTask: Task<Void, Never>?
    /// A net picked in the outline, for cross-probing.
    @Published var probedNetID: Int?
    /// The view in the pane that last had the keyboard; commands that move parts act on it.
    var focusedViewMode: (() -> CanvasViewMode)?
    var crossProbeNetCache: (document: CircuitDocument, nets: [CrossProbeNet])?
    @Published public var displayOptions = CanvasDisplayOptions()
    /// Kept in step with the `showFullCrosshair` setting, which only knows about `.full`.
    @Published public var crosshairMode: CanvasCrosshairMode = .off {
        didSet {
            guard crosshairMode != oldValue else { return }
            settings.syncedStore.set(crosshairMode.rawValue, forKey: Self.crosshairModeKey)
            if settings.showFullCrosshair != (crosshairMode == .full) {
                settings.showFullCrosshair = crosshairMode == .full
            }
            applySettings()
        }
    }
    /// The `studio.` prefix lets "Reset to Defaults" clear it along with the other settings.
    private static let crosshairModeKey = SyncedSettingsStore.crosshairModeKey
    /// `false` is Edit mode: no timers run and the canvas is completely still.
    @Published public private(set) var isSimulating: Bool = false
    /// Simulate mode with the solver temporarily held.
    @Published public private(set) var isPaused: Bool = false {
        didSet { updateSimulationTimer() }
    }
    @Published public var simulationSpeed: Double = 1.0
    @Published public var currentFileURL: URL? {
        // Reassigned on every open, save, rename and move, so the tracker is always current.
        didSet { fileTracker = currentFileURL.map { DocumentFileTracker(url: $0) } }
    }
    private(set) var fileTracker: DocumentFileTracker?
    /// An unsaved circuit that was given a name is no longer a disposable blank.
    var isRenamed = false
    @Published public var hasUnsavedChanges: Bool = false
    // Not published: these change on every mouse move and only the status bar shows them.
    public var hoveredStatus: String? {
        didSet { if hoveredStatus != oldValue { onStatusTextChange?() } }
    }
    /// Breadboard hole or grid cell under the cursor, e.g. "BB1 · E14".
    public var cursorPositionText: String? {
        didSet { if cursorPositionText != oldValue { onStatusTextChange?() } }
    }
    public var cursorLocationText: String? {
        didSet { if cursorLocationText != oldValue { onStatusTextChange?() } }
    }
    public var onStatusTextChange: (() -> Void)?
    /// Set by the studio window; the simulation loop rests while nothing of it is on screen.
    public var isWindowOccluded = false {
        didSet { if isWindowOccluded != oldValue { updateSimulationTimer() } }
    }
    @Published public var showOscilloscopeDrawer: Bool = false {
        didSet { settings.defaults.set(showOscilloscopeDrawer, forKey: SessionKey.scope) }
    }
    @Published public var drawerTab: DrawerTab = .oscilloscope
    @Published public var showTemplatesSheet: Bool = false
    @Published public var showCreateICSheet: Bool = false
    /// The checks being built in the testbench sheet. Saved to its own file, not the document.
    var testbench = CircuitTestbench(name: "Testbench", assertions: [])
    /// The guided lab the open circuit was started from.
    private(set) var activeLabID: String?
    @Published public var showCommandPalette: Bool = false
    /// The `?` shortcut overlay.
    @Published public var showCheatSheet: Bool = false
    @Published public var commandPaletteMode: CommandPaletteMode = .all
    @Published public private(set) var recentComponentIDs: [String] = []
    @Published public var showCustomBreadboardSheet: Bool = false
    @Published public var showCircuitAnalyzerPane: Bool = false {
        didSet { settings.defaults.set(showCircuitAnalyzerPane, forKey: SessionKey.analyzer) }
    }
    @Published public var showMultimeter: Bool = false {
        didSet { settings.defaults.set(showMultimeter, forKey: SessionKey.meter) }
    }
    @Published public var multimeterProbes = MultimeterProbes()
    @Published public var statusToast: String?
    @Published public var showLeftSidebar: Bool = true
    @Published public var showRightSidebar: Bool = true
    @Published public private(set) var canUndo: Bool = false
    @Published public private(set) var canRedo: Bool = false

    // MARK: - Controllers & Engine

    public let simulationStore = SimulationStore()
    public private(set) var snapshot: SimulationSnapshot {
        get { simulationStore.snapshot }
        set { simulationStore.snapshot = newValue }
    }
    public let canvasController = CanvasController()
    public let history = CircuitHistory()

    /// How an MCP caller names this document, whichever window is in front.
    let bridgeID = UUID().uuidString
    /// Set while the MCP bridge is carrying out a request.
    var isApplyingBridgeEdit = false
    /// The document when the current AI request started; `nil` when none is running.
    private var aiRequestStart: CircuitDocument?
    private var editedByUserDuringAIRequest = false
    public let settings: StudioSettings
    private let simulator = CircuitSimulator()
    private var simulationTimer: Timer?
    private var settingsObserver: AnyCancellable?
    private var remoteSyncObserver: NSObjectProtocol?
    private var scopeHistory: [OscilloscopeSample] = []
    private var toastTask: Task<Void, Never>?
    /// Traces probed directly on the canvas. Session state, never saved with the document.
    private(set) var probeRecorder = ProbeRecorder()
    /// The part `⇧D` places again.
    private var lastPlacement: ComponentInstance?
    /// Parts saved for reuse across documents.
    var savedParts = SavedPartsStore.shared
    /// Shared by every tab, so parts can be copied from one document into another.
    private static var clipboard: ClipboardPayload?
    weak var responderBeforePalette: NSResponder?
    private static var pasteCount: Int = 0
    /// Set by the window so files chosen with Open land in their own tab.
    var openInTab: ((URL) -> Bool)?
    /// Set by the window to show the `E` inline quick-edit value popover.
    var onRequestInlineValueEdit: (() -> Void)?
    /// Set by the window to show a just-saved part in the left sidebar, ready to rename.
    var onShowSavedPart: ((UUID) -> Void)?
    /// Set by the window to show the bill of materials in the right sidebar.
    var onShowBillOfMaterials: (() -> Void)?
    /// Set by the window to open the issue pill's list.
    var onShowDiagnostics: (() -> Void)?
    /// Document state from before an in-progress drag or slider edit, recorded on its first change.
    private var pendingUndoSnapshot: CircuitDocument?
    /// Names the text field an open group belongs to, so consecutive typing stays one step.
    private var pendingUndoKey: String?
    /// The document as last opened or saved; `nil` when it has never been on disk (an import).
    private var savedDocument: CircuitDocument?

    /// The simulation loop follows the Mac's display refresh rate.
    static var simulationRate: Int {
        min(120, max(30, NSScreen.main?.maximumFramesPerSecond ?? 60))
    }

    // MARK: - Init & Lifecycle

    public init(settings: StudioSettings? = nil, document: CircuitDocument? = nil) {
        let settings = settings ?? .shared
        self.settings = settings
        // What was open when the app last ran.
        _showOscilloscopeDrawer = Published(initialValue: settings.defaults.bool(forKey: SessionKey.scope))
        _showMultimeter = Published(initialValue: settings.defaults.bool(forKey: SessionKey.meter))
        _showCircuitAnalyzerPane = Published(initialValue: settings.defaults.bool(forKey: SessionKey.analyzer))
        _isSplitView = Published(initialValue: settings.defaults.bool(forKey: SessionKey.splitActive))
        _secondaryViewMode = Published(
            initialValue: settings.defaults.string(forKey: SessionKey.splitSecondaryMode)
                .flatMap(CanvasViewMode.init(rawValue:)) ?? .schematic
        )
        _recentComponentIDs = Published(initialValue: settings.defaults.stringArray(forKey: SessionKey.recents) ?? [])
        let initial = document ?? Self.blankDocument(settings.newDocumentKind, settings: settings)
        self.document = initial
        self.savedDocument = initial
        self.simulationSpeed = settings.defaultSimulationSpeed
        // Only the app's own documents keep recovery copies; a test's must not reach the real folder.
        autosaver = Autosaver(recovery: settings === StudioSettings.shared ? .standard : nil)
        applySettings()
        snapshot = checked(simulator.solveDC(document: initial))
        updateHistoryFlags()
        // `objectWillChange` fires before the value lands, so apply on the next run loop turn.
        settingsObserver = settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.settingsDidChange() }
            }
        remoteSyncObserver = NotificationCenter.default.addObserver(
            forName: SyncedSettingsStore.didPullRemoteChangesNotification,
            object: settings.syncedStore,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsDidChange() }
        }
        autosaver.attach(to: self)
        observeAppActivation()
    }

    isolated deinit {
        simulationTimer?.invalidate()
        toastTask?.cancel()
        if let remoteSyncObserver {
            NotificationCenter.default.removeObserver(remoteSyncObserver)
        }
        activationObservers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: - Settings

    /// Saves and keeps recovery copies in the background.
    private(set) var autosaver: Autosaver
    /// What the file held when it was last read or written here; `nil` when there is no file.
    var diskData: Data?
    /// The circuit as its file held it when it was opened here, whatever has been saved since.
    private(set) var openedDocument: CircuitDocument?
    private var activationObservers: [NSObjectProtocol] = []
    private var isAppInBackground = false
    private var appliedProblemLevel: ProblemLevel?

    private func observeAppActivation() {
        let states = [(NSApplication.didResignActiveNotification, true), (NSApplication.didBecomeActiveNotification, false)]
        activationObservers = states.map { name, inBackground in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setAppInBackground(inBackground) }
            }
        }
    }

    func setAppInBackground(_ inBackground: Bool) {
        isAppInBackground = inBackground
        if inBackground { autosaver.run() }
        if settings.pauseInBackground { updateSimulationTimer() }
    }

    /// Whether the frame loop is scheduled.
    var isSimulationLoopRunning: Bool { simulationTimer != nil }

    private var appliedSettings: CanvasDisplayOptions?
    private var appliedSpeed: Double?
    private var appliedFinish: String?

    /// The canvas options the settings currently describe.
    private func optionsFromSettings() -> CanvasDisplayOptions {
        var options = settings.canvasOptions
        options.isSimulating = isSimulating
        options.crosshairMode = crosshairMode
        return options
    }

    private var resolvedCrosshairMode: CanvasCrosshairMode {
        if settings.showFullCrosshair { return .full }
        let stored = settings.syncedStore.string(forKey: Self.crosshairModeKey)
        return stored == CanvasCrosshairMode.centered.rawValue ? .centered : .off
    }

    private func applySettings() {
        let mode = resolvedCrosshairMode
        if mode != crosshairMode { crosshairMode = mode }
        let options = optionsFromSettings()
        if options != appliedSettings {
            appliedSettings = options
            displayOptions = options
        }
        applyEngineSettings()
        if appliedSpeed != settings.defaultSimulationSpeed {
            appliedSpeed = settings.defaultSimulationSpeed
            simulationSpeed = settings.defaultSimulationSpeed
        }
        // Only a change to the setting repaints the boards, so finishes picked per board in the
        // inspector (or stored in an opened file) survive unrelated settings changes.
        if appliedFinish != settings.breadboardFinish {
            let isInitial = appliedFinish == nil
            appliedFinish = settings.breadboardFinish
            if !isInitial {
                var updated = document
                Self.applyFinish(settings.breadboardFinish, to: &updated)
                if updated != document { applyDocumentChange(updated) }
            }
        }
    }

    /// The settings the simulator, history and background saving read rather than the canvas.
    private func applyEngineSettings() {
        history.maxDepth = settings.undoDepth
        probeRecorder.depth = settings.scopeSamples
        autosaver.settingsDidChange(interval: settings.autosaveInterval)
        var resolve = false
        if simulator.options != settings.simulationOptions {
            simulator.options = settings.simulationOptions
            resolve = true
        }
        if appliedProblemLevel != settings.problemLevel {
            appliedProblemLevel = settings.problemLevel
            resolve = true
        }
        if isSimulating { updateSimulationTimer() }
        // The first pass runs from `init`, which solves the circuit itself.
        if resolve, appliedSettings != nil { refreshSolverAfterEdit() }
    }

    private func settingsDidChange() {
        applySettings()
        // Menus and views read several settings through the view model.
        objectWillChange.send()
    }

    /// Toolbar, menu and inspector toggles write through to the persisted setting.
    public func setSetting<Value>(_ keyPath: ReferenceWritableKeyPath<StudioSettings, Value>, _ value: Value) {
        settings[keyPath: keyPath] = value
        applySettings()
    }

    public var showsGrid: Bool {
        get { settings.gridStyle != .hidden }
        set { setSetting(\.gridStyle, newValue ? .blueprintLines : .hidden) }
    }

    static func applyFinish(_ finish: String, to document: inout CircuitDocument) {
        for index in document.breadboards.indices {
            document.breadboards[index].colorTheme = finish
        }
    }

    // MARK: - Simulation Loop

    private func updateSimulationTimer() {
        simulationTimer?.invalidate()
        simulationTimer = nil
        guard isSimulating, !isPaused, !isWindowOccluded,
              !(isAppInBackground && settings.pauseInBackground) else { return }
        tickInterval = 1.0 / Double(Self.simulationRate)
        let timer = Timer(timeInterval: tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.simulationTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        simulationTimer = timer
    }

    private var tickInterval = 1.0 / 60.0

    private var stepDuration: Double {
        tickInterval * max(0.05, min(10.0, simulationSpeed))
    }

    private func simulationTick() {
        guard isSimulating, !isPaused else { return }
        advance(by: stepDuration)
    }

    /// Steps the solver and keeps a scope buffer, which may be longer than the engine's own.
    private func advance(by dt: Double) {
        var next = simulator.step(document: document, dt: dt)
        if let sample = next.oscilloscopeHistory.last, sample.time != scopeHistory.last?.time {
            scopeHistory.append(sample)
            if scopeHistory.count > settings.scopeSamples {
                scopeHistory.removeFirst(scopeHistory.count - settings.scopeSamples)
            }
        }
        next.oscilloscopeHistory = scopeHistory
        probeRecorder.record(next, document: document)
        snapshot = checked(next)
    }

    /// Adds the electrical rules checker's findings to the solver's.
    private func checked(_ solved: SimulationSnapshot) -> SimulationSnapshot {
        var result = solved
        let key = { (item: SimulationDiagnostic) in
            "\(item.severity.rawValue)|\(item.message)|\(item.componentID?.uuidString ?? "")"
        }
        var seen = Set(result.diagnostics.map(key))
        for diagnostic in CircuitLinter.lint(document: document, snapshot: solved, catalog: .shared) {
            // The solver words board script mistakes without the checker's lead-in.
            var solverForm = diagnostic
            solverForm.message = solverForm.message.replacingOccurrences(of: " has a problem: ", with: ": ")
            guard !seen.contains(key(solverForm)), seen.insert(key(diagnostic)).inserted else { continue }
            result.diagnostics.append(diagnostic)
        }
        switch settings.problemLevel {
        case .all: break
        case .warnings: result.diagnostics.removeAll { $0.severity == .info }
        case .errors: result.diagnostics.removeAll { $0.severity != .error }
        }
        return result
    }

    private func resetEngine() {
        simulator.reset()
        scopeHistory = []
        probeRecorder.clearSamples()
    }

    /// Re-solves without advancing time (Edit mode or a simulation waiting for Play), or takes
    /// one tiny step (running).
    private func refreshReadings() {
        if isSimulating {
            if isPaused { solveInitialState() } else { advance(by: 1.0 / 60.0) }
        } else {
            var solved = simulator.solveDC(document: document)
            solved.oscilloscopeHistory = scopeHistory
            snapshot = checked(solved)
        }
    }

    /// The circuit at t = 0, before Play: capacitors still empty, nothing recorded on the scope.
    private func solveInitialState() {
        simulator.reset()
        var initial = simulator.step(document: document, dt: 1e-9)
        initial.time = 0
        initial.oscilloscopeHistory = []
        snapshot = checked(initial)
    }

    /// Entering Simulate only switches mode; nothing runs until Play (`togglePause`).
    public func setSimulating(_ simulating: Bool, announce: Bool = true) {
        guard simulating != isSimulating else { return }
        // The board layout has nothing to simulate.
        if simulating, isPCBView { isPCBView = false }
        isPaused = simulating
        isSimulating = simulating
        displayOptions.isSimulating = simulating
        appliedSettings?.isSimulating = simulating
        updateSimulationTimer()
        resetEngine()
        refreshReadings()
        if announce {
            showToast(simulating ? "Simulate mode" : "Edit mode")
        }
    }

    /// Simulating and past t = 0, so the readings come from a run rather than its starting state.
    var hasLiveReadings: Bool { isSimulating && snapshot.time > 0 }

    public func toggleSimulation() {
        setSimulating(!isSimulating)
    }

    public func togglePause() {
        guard isSimulating else { return }
        isPaused.toggle()
        showToast(isPaused ? "Simulation paused" : "Simulation running")
    }

    public func stepOnce() {
        if !isSimulating { setSimulating(true, announce: false) }
        isPaused = true
        advance(by: stepDuration)
        showToast("Stepped \(EngineeringFormatter.format(stepDuration, unit: "s", precision: 1))")
    }

    public func resetSimulation() {
        resetEngine()
        refreshReadings()
        showToast("Simulation reset")
    }

    public func clearOscilloscope() {
        resetEngine()
        refreshReadings()
        showToast("Oscilloscope trace cleared")
    }

    private func refreshSolverAfterEdit() {
        // A running loop picks the edit up on its next tick.
        guard !isSimulating || isPaused else { return }
        // Still waiting for Play: an edit shows the new circuit's starting state.
        if isSimulating, snapshot.time == 0 { return solveInitialState() }
        var solved = simulator.solveDC(document: document)
        solved.oscilloscopeHistory = scopeHistory
        snapshot = checked(solved)
    }

    // MARK: - Mutation Helpers & Undo/Redo

    /// Starts a continuous edit: every following `recordUndo: false` change undoes as one step.
    /// The snapshot is only pushed once the edit is over, so a plain click or a cancelled drag
    /// leaves history alone.
    public func beginUndoGroup() {
        commitUndoGroup()
        pendingUndoSnapshot = document
    }

    /// Abandons an open group, e.g. a drag that was cancelled, without recording it.
    public func cancelUndoGroup() {
        pendingUndoSnapshot = nil
        pendingUndoKey = nil
        updateHistoryFlags()
    }

    private func commitUndoGroup() {
        if let pendingUndoSnapshot, pendingUndoSnapshot != document {
            history.recordSnapshot(pendingUndoSnapshot)
        }
        pendingUndoSnapshot = nil
        pendingUndoKey = nil
    }

    public func applyDocumentChange(_ updated: CircuitDocument, recordUndo: Bool = true) {
        applyDocumentChange(updated, recordUndo: recordUndo, pinningSchematic: true)
    }

    /// - Parameter pinningSchematic: keep parts where the schematic has shown them.
    func applyDocumentChange(_ updated: CircuitDocument, recordUndo: Bool, pinningSchematic: Bool) {
        var updated = updated
        // An edit built from an older copy is still the same circuit to live sync.
        if updated.id == nil { updated.id = document.id }
        guard updated != document else { return }
        if pinningSchematic, let schematicCache { updated = schematicCache.pinning(updated) }
        if !isApplyingBridgeEdit { editedByUserDuringAIRequest = true }
        if recordUndo {
            commitUndoGroup()
            history.recordSnapshot(document)
        } else if pendingUndoSnapshot == nil {
            // Nothing may change without a way back.
            pendingUndoSnapshot = document
        }
        document = updated
        documentDidChange()
    }

    // MARK: - AI Edits

    /// Remembers where an AI request started, for `finishAIRequest(reply:)`.
    func beginAIRequest() {
        commitUndoGroup()
        aiRequestStart = document
        editedByUserDuringAIRequest = false
    }

    /// Applies the actions in `reply` and reports everything the request changed, including edits
    /// made through MCP tools. The whole request undoes as one step, unless the user also edited
    /// meanwhile; then their steps are left alone and only the reply's actions are reported.
    func finishAIRequest(reply: String) -> (report: AICircuitActionReport, result: CircuitDocument)? {
        commitUndoGroup()
        let start = aiRequestStart ?? document
        let isOnlyAI = aiRequestStart != nil && !editedByUserDuringAIRequest
        aiRequestStart = nil
        let toolResult = document

        let executor = AICircuitActionExecutor(wireColor: settings.wireColor, routingStyle: settings.wireRoutingStyle,
                                               breadboardFinish: settings.breadboardFinish)
        let applied = executor.apply(reply: reply, to: document)
        if let applied { applyDocumentChange(applied.document) }

        var report = applied?.report ?? AICircuitActionReport()
        if isOnlyAI, toolResult != start {
            history.collapse(to: start)
            updateHistoryFlags()
            report.countToolEdits(from: start, to: toolResult)
        }
        guard applied != nil || !report.summary.isEmpty else { return nil }
        if document != start { scheduleZoomToFit() }
        return (report, document)
    }

    // MARK: - Live Share

    /// Gives the open circuit its sync identity without making it look edited.
    func adoptSyncIdentity(_ id: UUID) {
        guard document.id != id else { return }
        savedDocument?.id = id
        pendingUndoSnapshot?.id = id
        history.rewrite(current: document) { var copy = $0; copy.id = id; return copy }
        document.id = id
    }

    /// Takes a document holding another device's edits.
    ///
    /// Undo stays snapshot based, so those edits are first replayed onto every undo and redo
    /// snapshot. Undo then only reverts what was done here; anything the other device added,
    /// changed or removed keeps the other device's version. Steps that end up changing nothing
    /// are dropped.
    func applyRemoteDocument(_ merged: CircuitDocument) {
        let before = document
        guard merged != before else { return }
        editedByUserDuringAIRequest = true
        pendingUndoSnapshot = pendingUndoSnapshot?.rebasing(from: before, to: merged)
        history.rewrite(current: merged) { $0.rebasing(from: before, to: merged) }
        document = merged
        pruneSelection()
        documentDidChange()
    }

    /// Takes sync's tidied form of an edit made here, leaving history alone.
    func applySyncNormalization(_ merged: CircuitDocument) {
        guard merged != document else { return }
        document = merged
        pruneSelection()
        documentDidChange()
    }

    public func undo() {
        if !isApplyingBridgeEdit { editedByUserDuringAIRequest = true }
        commitUndoGroup()
        guard let previous = history.undo(current: document) else { return }
        isRestoringHistory = true
        defer { isRestoringHistory = false }
        document = previous
        pruneSelection()
        documentDidChange()
        showToast("Undo")
    }

    public func redo() {
        editedByUserDuringAIRequest = true
        commitUndoGroup()
        guard let next = history.redo(current: document) else {
            updateHistoryFlags()
            return
        }
        isRestoringHistory = true
        defer { isRestoringHistory = false }
        document = next
        pruneSelection()
        documentDidChange()
        showToast("Redo")
    }

    private func documentDidChange() {
        hasUnsavedChanges = document != savedDocument
        updateHistoryFlags()
        refreshSolverAfterEdit()
    }

    private func updateHistoryFlags() {
        let groupHasChanges = pendingUndoSnapshot.map { $0 != document } ?? false
        canUndo = history.canUndo || groupHasChanges
        canRedo = history.canRedo && !groupHasChanges
    }

    private func pruneSelection() {
        let validComps = Set(document.components.map(\.id))
        let validBoards = Set(document.breadboards.map(\.id))
        let validWires = Set(document.wires.map(\.id)).union(schematicCache?.wireNets.keys.map { $0 } ?? [])
        selection.componentIDs.formIntersection(validComps)
        selection.breadboardIDs.formIntersection(validBoards)
        selection.wireIDs.formIntersection(validWires)
        selection.labelIDs.formIntersection(document.labels.map(\.id))
        selection.netLabelIDs.formIntersection(document.netLabels.map(\.id) + (schematicCache.map { $0.labelPins.keys.map { $0 } } ?? []))
        pcbTraceSelection.formIntersection(document.pcbTraces.map(\.id))
        pcbViaSelection.formIntersection(document.pcbVias.map(\.id))
    }

    public var hasSelection: Bool { !selection.isEmpty }

    public var hasClipboard: Bool {
        guard let clipboard = Self.clipboard else { return false }
        return !clipboard.components.isEmpty || !clipboard.breadboards.isEmpty || !clipboard.labels.isEmpty || !clipboard.netLabels.isEmpty
    }

    private var hasCopyableSelection: Bool {
        !selection.componentIDs.isEmpty || !selection.breadboardIDs.isEmpty || !selection.labelIDs.isEmpty
            || !selection.netLabelIDs.isEmpty
    }

    // MARK: - Placement & Editing

    public func addComponent(typeID: String, at position: GridPoint? = nil) {
        guard let desc = document.descriptor(for: typeID) else { return }
        // Without free-form placement the user picks the holes, not the app.
        if position == nil, !settings.allowFreeFormPlacement {
            canvasController.beginInteractivePlacement(typeID: typeID)
            return
        }
        let target = position ?? freePlacementPoint(for: localBounds(of: desc))
        let label = document.nextLabel(forPrefix: desc.shortPrefix)
        let instance = ComponentInstance(
            typeID: typeID,
            label: label,
            position: target,
            properties: desc.defaultPropertyMap
        )
        var updated = document
        updated.components.append(instance)
        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(componentIDs: [instance.id])
        lastPlacement = instance
        noteRecentComponent(typeID)
        showToast("Added \(desc.displayName) (\(label))")
    }

    private func addToSchematic(typeID: String, at position: GridPoint, rotation: Rotation) {
        guard let desc = document.descriptor(for: typeID) else { return }
        let instance = ComponentInstance(
            typeID: typeID,
            label: document.nextLabel(forPrefix: desc.shortPrefix),
            position: position,
            rotation: rotation,
            properties: desc.defaultPropertyMap
        )
        placeOnSchematic(instance)
        lastPlacement = instance
        noteRecentComponent(typeID)
    }

    /// Commits a part placed interactively on the canvas, keeping the rotation chosen while placing.
    public func addComponent(typeID: String, at position: GridPoint, rotation: Rotation) {
        guard let desc = document.descriptor(for: typeID) else { return }
        let label = document.nextLabel(forPrefix: desc.shortPrefix)
        let instance = ComponentInstance(
            typeID: typeID,
            label: label,
            position: position,
            rotation: rotation,
            properties: desc.defaultPropertyMap
        )
        var updated = document
        updated.components.append(instance)
        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(componentIDs: [instance.id])
        lastPlacement = instance
        noteRecentComponent(typeID)
        showToast("Added \(desc.displayName) (\(label))")
    }

    public var favoriteComponentIDs: [String] {
        settings.syncedStore.favoriteComponentIDs
    }

    public func isFavoriteComponent(_ typeID: String) -> Bool {
        settings.syncedStore.isFavorite(typeID)
    }

    @discardableResult
    public func toggleFavoriteComponent(_ typeID: String) -> Bool {
        let nowFavorite = settings.syncedStore.toggleFavorite(typeID)
        objectWillChange.send()
        return nowFavorite
    }

    // MARK: - Repeat Placement

    public var canRepeatPlacement: Bool { lastPlacement != nil }

    /// `⇧D`: another of the last placed part, stepped clear of everything, as one undo step.
    public func repeatLastPlacement() {
        guard let last = lastPlacement else {
            showToast("Place a part first, then ⇧D repeats it")
            return
        }
        // Edits made since (value, rotation, position) carry over to the next copy.
        let template = document.component(id: last.id) ?? last
        let needsBoard = !settings.allowFreeFormPlacement && !document.breadboards.isEmpty
        let copy = document.repeatPlacement(of: template) { candidate in
            guard needsBoard, let pins = document.descriptor(for: candidate.typeID)?.pins else { return true }
            return pins.contains { pin in
                document.breadboards.contains { $0.hole(atWorldPoint: candidate.worldPosition(for: pin)) != nil }
            }
        }
        guard let copy else {
            canvasController.beginInteractivePlacement(typeID: template.typeID)
            return
        }
        var updated = document
        updated.components.append(copy)
        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(componentIDs: [copy.id])
        lastPlacement = copy
        showToast("Placed \(copy.label)")
    }

    func noteLastPlacement(_ instance: ComponentInstance) {
        lastPlacement = instance
    }

    // MARK: - Direct Probing

    /// Plots `quantity` on the scope, opening the drawer if needed.
    public func addProbeChannel(_ quantity: ProbeQuantity) {
        objectWillChange.send()
        probeRecorder.add(quantity, document: document)
        saveProbes()
        if isSimulating { probeRecorder.record(snapshot, document: document) }
        drawerTab = .oscilloscope
        showOscilloscopeDrawer = true
        let title = quantity.title(in: document)
        showToast(isSimulating && !isPaused ? "Probing \(title)" : "Probing \(title). Press Play in Simulate mode to see it.")
    }

    public func removeProbeChannel(id: UUID) {
        objectWillChange.send()
        probeRecorder.remove(id: id)
        saveProbes()
    }

    // MARK: - Restored between launches

    private enum SessionKey {
        static let scope = "studio.session.showsScope"
        static let meter = "studio.session.showsMeter"
        static let analyzer = "studio.session.circuitAnalyzer"
        static let recents = "studio.session.recentParts"
        static let probes = "studio.session.probes."
        static let splitActive = "studio.pane.split.active"
        static let splitSecondaryMode = "studio.pane.split.secondaryMode"
    }

    /// Scope probes are remembered against the circuit's file, not written into it.
    private var probesKey: String? { currentFileURL.map { SessionKey.probes + $0.path } }

    private func saveProbes() {
        guard let probesKey else { return }
        let quantities = probeRecorder.channels.map(\.quantity)
        if quantities.isEmpty {
            settings.defaults.removeObject(forKey: probesKey)
        } else if let data = try? JSONEncoder().encode(quantities) {
            settings.defaults.set(data, forKey: probesKey)
        }
    }

    private func restoreProbes() {
        guard let probesKey, let data = settings.defaults.data(forKey: probesKey),
              let quantities = try? JSONDecoder().decode([ProbeQuantity].self, from: data) else { return }
        for quantity in quantities {
            probeRecorder.add(quantity, document: document)
        }
    }

    private func noteRecentComponent(_ typeID: String) {
        var list = recentComponentIDs
        list.removeAll { $0 == typeID }
        list.insert(typeID, at: 0)
        if list.count > 6 {
            list.removeSubrange(6...)
        }
        recentComponentIDs = list
        settings.defaults.set(list, forKey: SessionKey.recents)
    }

    public func addBreadboard(kind: BreadboardKind, at position: GridPoint? = nil) {
        let target = position ?? freePlacementPoint(for: localBounds(of: kind.spec.gridSize))
        let label = document.nextBreadboardLabel()
        let bb = BreadboardInstance(kind: kind, label: label, position: target, colorTheme: settings.breadboardFinish)
        var updated = document
        updated.breadboards.append(bb)
        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(breadboardIDs: [bb.id])
        showToast("Added \(kind.shortName) Breadboard (\(label))")
    }

    /// Places an already configured board, such as a custom size, in free space.
    public func addBreadboard(_ board: BreadboardInstance) {
        var board = board
        board.position = freePlacementPoint(for: localBounds(of: board.spec.gridSize))
        var updated = document
        updated.breadboards.append(board)
        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(breadboardIDs: [board.id])
        showToast("Added Breadboard (\(board.label))")
    }

    // MARK: - Standalone Labels

    /// Adds a label at `position`, or else in the middle of the visible canvas, and selects it.
    public func addLabel(text: String = "Label", at position: GridPoint? = nil) {
        var target = position
            ?? canvasController.canvasView?.visibleCenterGridPoint
            ?? freePlacementPoint(for: GridRect(minX: -3, minY: -1, maxX: 3, maxY: 1))
        // Repeated adds step downwards rather than stacking invisibly.
        while position == nil, document.labels.contains(where: { $0.position == target }) {
            target = target + GridPoint(x: 0, y: 2)
        }
        let label = CanvasLabel(text: text, position: target)
        var updated = document
        updated.labels.append(label)
        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(labelIDs: [label.id])
        showToast("Added label")
    }

    /// Changes only the arguments given. `colorHex: .some(nil)` returns to the theme color.
    public func updateLabel(id: UUID, text: String? = nil, fontSize: Double? = nil, colorHex: String?? = nil) {
        guard let index = document.labels.firstIndex(where: { $0.id == id }) else { return }
        var updated = document
        if let text {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { updated.labels[index].text = trimmed }
        }
        if let fontSize { updated.labels[index].fontSize = min(96, max(6, fontSize)) }
        if let colorHex { updated.labels[index].colorHex = colorHex }
        applyDocumentChange(updated, recordUndo: true)
    }

    private func promptForLabelText(id: UUID) {
        guard let label = document.label(id: id) else { return }
        let alert = NSAlert()
        alert.messageText = "Edit Label"
        let field = NSTextField(string: label.text)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.setAccessibilityLabel("Label Text")
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        updateLabel(id: id, text: field.stringValue)
    }

    // MARK: - Net Labels

    /// Adds a net label at `position`, or else in the middle of the visible canvas, and selects it.
    /// Adds a label that reads out a live expression while simulating, then asks for the expression.
    public func addEquationBlock() {
        addLabel(text: "= V(OUT) / V(IN)")
        guard let id = singleSelectedLabel?.id else { return }
        DispatchQueue.main.async { [weak self] in self?.promptForLabelText(id: id) }
    }

    public func addNetLabel(name: String? = nil, at position: GridPoint? = nil) {
        var target = position
            ?? canvasController.canvasView?.visibleCenterGridPoint
            ?? freePlacementPoint(for: GridRect(minX: 0, minY: -1, maxX: 5, maxY: 1))
        while position == nil, document.netLabels.contains(where: { $0.position == target }) {
            target = target + GridPoint(x: 0, y: 2)
        }
        // A fresh name never merges nets by accident.
        let used = Set(document.netLabels.map(\.normalizedName))
        var number = 1
        while used.contains("NET\(number)") { number += 1 }
        let label = NetLabel(name: name ?? "NET\(number)", position: target)
        var updated = document
        updated.netLabels.append(label)
        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(netLabelIDs: [label.id])
        showToast("Added net label \(label.name) — double-click to rename")
    }

    public func renameNetLabel(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let index = document.netLabels.firstIndex(where: { $0.id == id }) else {
            // A name the schematic made up; keeping it stores it on its pin.
            editInFocusedView { view, _ in
                for index in view.netLabels.indices where view.netLabels[index].id == id { view.netLabels[index].name = trimmed }
            }
            return
        }
        var updated = document
        updated.netLabels[index].name = trimmed
        applyDocumentChange(updated, recordUndo: true)
    }

    /// Live edits from the inspector. Consecutive typing in the name field undoes as one step.
    public func updateNetLabel(id: UUID, name: String? = nil, style: NetLabelStyle? = nil) {
        guard let index = document.netLabels.firstIndex(where: { $0.id == id }) else {
            editInFocusedView { view, _ in
                for index in view.netLabels.indices where view.netLabels[index].id == id {
                    if let name { view.netLabels[index].name = name }
                    if let style {
                        view.netLabels[index].style = style
                        view.netLabels[index].isGlobalPower = style == .globalPower
                    }
                }
            }
            return
        }
        var updated = document
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            updated.netLabels[index].name = name
        }
        if let style {
            updated.netLabels[index].style = style
            updated.netLabels[index].isGlobalPower = style == .globalPower
        }
        guard updated != document else { return }
        if name != nil {
            let key = "netLabel-\(id.uuidString)"
            if pendingUndoKey != key {
                beginUndoGroup()
                pendingUndoKey = key
            }
            applyDocumentChange(updated, recordUndo: false)
        } else {
            applyDocumentChange(updated, recordUndo: true)
        }
    }

    private func promptForNetLabelName(id: UUID) {
        guard let label = document.netLabel(id: id) ?? drawnDocument(partViewMode).netLabel(id: id) else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Net Label"
        alert.informativeText = "Labels with the same name are one net."
        let field = NSTextField(string: label.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.setAccessibilityLabel("Net Name")
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        renameNetLabel(id: id, name: field.stringValue)
    }

    // MARK: - Power Ports & Buses

    /// Set by the window, which knows where to anchor the picker.
    var onRequestPowerPortPicker: (() -> Void)?

    public func requestPowerPort() {
        onRequestPowerPortPicker?()
    }

    /// Places a supply or ground symbol; on a pin or hole it connects to it.
    public func addPowerPort(_ rail: PowerRail, at position: GridPoint? = nil) {
        var target = position
            ?? canvasController.canvasView?.visibleCenterGridPoint
            ?? freePlacementPoint(for: GridRect(minX: -2, minY: -2, maxX: 3, maxY: 2))
        while position == nil, document.netLabels.contains(where: { $0.position == target }) {
            target = target + GridPoint(x: 3, y: 0)
        }
        let port = rail.makePort(at: target)
        if let existing = document.netLabels.first(where: { $0.position == target && $0.netName == port.netName }) {
            selection = CanvasSelection(netLabelIDs: [existing.id])
            return
        }
        var updated = document
        updated.netLabels.append(port)
        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(netLabelIDs: [port.id])
        showToast("Added \(rail.name) power port")
    }

    var canBundleSelection: Bool {
        selection.wireIDs.count >= 2 && !document.wireBuses.contains { selection.wireIDs.isSubset(of: $0.wireIDs) }
    }

    var selectionHasBus: Bool {
        !document.wireBuses(containing: selection.wireIDs).isEmpty
    }

    /// `⌘B`: bundles the selected wires, or unbundles the buses they are already in.
    func toggleBundleSelection() {
        var updated = document
        if canBundleSelection {
            guard let bus = updated.bundleWires(selection.wireIDs) else { return }
            showToast("Bundled \(bus.wireIDs.count) wires into \(bus.name)")
        } else {
            for bus in document.wireBuses(containing: selection.wireIDs) {
                updated.unbundle(busID: bus.id)
            }
        }
        applyDocumentChange(updated, recordUndo: true)
    }

    // MARK: - Mirroring

    public func flipSelected(horizontal: Bool) {
        let before = document
        editInFocusedView { updated, mode in
            guard mode != .pcb else { return }
            // Only catalog parts can be mirrored; toggling a custom IC would record an empty undo step.
            for index in updated.components.indices where selection.componentIDs.contains(updated.components[index].id)
                && ComponentCatalog.shared.descriptor(for: updated.components[index].typeID) != nil {
                updated.components[index].toggleMirror(screenHorizontal: horizontal)
            }
        }
        guard before != document else { return }
        canvasController.canvasView?.performPlacementFeedback()
    }

    /// Grid-unit rectangle with exclusive upper bounds.
    struct GridRect {
        var minX, minY, maxX, maxY: Int

        func intersects(_ other: GridRect) -> Bool {
            minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
        }

        func offset(by point: GridPoint) -> GridRect {
            GridRect(minX: minX + point.x, minY: minY + point.y, maxX: maxX + point.x, maxY: maxY + point.y)
        }
    }

    /// Bounds of a component relative to its position, padded so pins never touch a neighbour.
    func localBounds(of descriptor: ComponentDescriptor, rotation: Rotation = .deg0) -> GridRect {
        let corners = [.zero, GridPoint(x: descriptor.bodySize.width, y: descriptor.bodySize.height)]
        let points = (corners + descriptor.pins.map(\.offset)).map { $0.rotated(by: rotation) }
        return GridRect(
            minX: (points.map(\.x).min() ?? 0) - 1,
            minY: (points.map(\.y).min() ?? 0) - 1,
            maxX: (points.map(\.x).max() ?? 0) + 2,
            maxY: (points.map(\.y).max() ?? 0) + 2
        )
    }

    func localBounds(of size: GridSize) -> GridRect {
        GridRect(minX: 0, minY: 0, maxX: size.width + 1, maxY: size.height + 1)
    }

    /// First free position for an item with bounds `local`, filling rows below the existing content.
    func freePlacementPoint(for local: GridRect) -> GridPoint {
        var occupied = document.breadboards.map { localBounds(of: $0.spec.gridSize).offset(by: $0.position) }
        occupied += document.components.compactMap { comp in
            document.descriptor(for: comp.typeID).map {
                localBounds(of: $0, rotation: comp.rotation).offset(by: comp.position)
            }
        }
        guard let minX = occupied.map(\.minX).min(),
              let maxX = occupied.map(\.maxX).max(),
              let maxY = occupied.map(\.maxY).max() else {
            return GridPoint(x: 8, y: 6)
        }

        let width = local.maxX - local.minX
        let lastX = max(minX, maxX - width)
        // Every row from `maxY` down is empty, so this always terminates with a hit.
        var y = (occupied.map(\.minY).min() ?? maxY)
        while true {
            for x in minX...lastX {
                let origin = GridPoint(x: x - local.minX, y: y - local.minY)
                let candidate = local.offset(by: origin)
                if !occupied.contains(where: candidate.intersects) {
                    return origin
                }
            }
            y += 1
        }
    }

    /// Where the app would put a new part or board that was given no position.
    func freePosition(for descriptor: ComponentDescriptor) -> GridPoint {
        freePlacementPoint(for: localBounds(of: descriptor))
    }

    func freePosition(for size: GridSize) -> GridPoint {
        freePlacementPoint(for: localBounds(of: size))
    }

    public func rotateSelected(clockwise: Bool = true) {
        guard !selection.componentIDs.isEmpty else { return }
        editInFocusedView { updated, mode in
            if mode == .pcb {
                PCBEditing.rotateFootprints(componentIDs: selection.componentIDs, clockwise: clockwise, in: &updated)
                return
            }
            for idx in updated.components.indices where selection.componentIDs.contains(updated.components[idx].id) {
                updated.components[idx].rotation = clockwise
                    ? updated.components[idx].rotation.nextClockwise
                    : updated.components[idx].rotation.nextCounterClockwise
            }
        }
        canvasController.canvasView?.performPlacementFeedback()
    }

    public func deleteSelected() {
        if focusedViewMode?() == .pcb {
            deleteSelectedCopper()
            return
        }
        guard !selection.isEmpty, confirmBreadboardRemoval() else { return }
        let mode = partViewMode
        var updated = drawnDocument(mode)
        if !selection.wireIDs.isEmpty {
            updated.removeWires(ids: selection.wireIDs)
        }
        if !selection.componentIDs.isEmpty {
            updated.removeComponents(ids: selection.componentIDs)
        }
        if !selection.breadboardIDs.isEmpty {
            updated.removeBreadboards(ids: selection.breadboardIDs)
        }
        if !selection.labelIDs.isEmpty {
            updated.removeLabels(ids: selection.labelIDs)
        }
        if !selection.netLabelIDs.isEmpty {
            updated.removeNetLabels(ids: selection.netLabelIDs)
        }
        selection.clear()
        commitViewEdit(updated, from: mode)
    }

    private func confirmBreadboardRemoval() -> Bool {
        guard settings.confirmBreadboardDelete else { return true }
        let holdsParts = document.breadboards
            .filter { selection.breadboardIDs.contains($0.id) }
            .contains(where: breadboardHoldsParts)
        guard holdsParts else { return true }
        let alert = NSAlert()
        alert.messageText = "Delete a breadboard that has parts on it?"
        alert.informativeText = "Wires into its holes are removed. You can undo this."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func breadboardHoldsParts(_ board: BreadboardInstance) -> Bool {
        let wired = document.wires.contains { wire in
            [wire.start, wire.end].contains {
                if case .breadboardHole(let id, _) = $0 { return id == board.id }
                return false
            }
        }
        return wired || document.components.contains { component in
            document.descriptor(for: component.typeID)?.pins.contains {
                board.hole(atWorldPoint: component.worldPosition(for: $0)) != nil
            } ?? false
        }
    }

    public func duplicateSelected() {
        guard hasCopyableSelection else { return }
        let payload = buildPayloadFromSelection()
        insertPayload(payload, offset: GridPoint(x: 3, y: 3), toastPrefix: "Duplicated")
    }

    public func copySelected() {
        guard hasCopyableSelection else { return }
        Self.clipboard = buildPayloadFromSelection()
        Self.pasteCount = 0
        let count = (Self.clipboard?.components.count ?? 0) + (Self.clipboard?.breadboards.count ?? 0)
            + (Self.clipboard?.labels.count ?? 0) + (Self.clipboard?.netLabels.count ?? 0)
        showToast("Copied \(count) item\(count == 1 ? "" : "s")")
    }

    public func cutSelected() {
        guard hasCopyableSelection else { return }
        copySelected()
        deleteSelected()
    }

    public func pasteClipboard() {
        guard let clipboard = Self.clipboard else { return }
        Self.pasteCount += 1
        let delta = Self.pasteCount * 2
        insertPayload(clipboard, offset: GridPoint(x: delta, y: delta), toastPrefix: "Pasted")
    }

    public func selectAll() {
        selection = CanvasSelection(
            componentIDs: Set(document.components.map(\.id)),
            breadboardIDs: Set(document.breadboards.map(\.id)),
            wireIDs: Set(document.wires.map(\.id)),
            labelIDs: Set(document.labels.map(\.id)),
            netLabelIDs: Set(document.netLabels.map(\.id))
        )
    }

    public func selectAllComponents() {
        selection = CanvasSelection(componentIDs: Set(document.components.map(\.id)))
    }

    public func selectAllWires() {
        selection = CanvasSelection(wireIDs: Set(document.wires.map(\.id)))
    }

    /// Sets the style for new wires and restyles the selected ones.
    public func applyWireStyle(color: WireColor? = nil, routingStyle: WireRoutingStyle? = nil) {
        if let color { setSetting(\.wireColor, color) }
        if let routingStyle { setSetting(\.wireRoutingStyle, routingStyle) }
        editInFocusedView { updated, _ in
            for index in updated.wires.indices where selection.wireIDs.contains(updated.wires[index].id) {
                if let color { updated.wires[index].color = color }
                if let routingStyle { updated.wires[index].routingStyle = routingStyle }
            }
        }
    }

    public func resetSelectedWaypoints() {
        editInFocusedView { updated, _ in
            for index in updated.wires.indices where selection.wireIDs.contains(updated.wires[index].id) {
                updated.wires[index].waypoints = []
            }
        }
    }

    public func runRulesCheck() {
        onShowDiagnostics?()
        let found = IssueList.issues(in: snapshot.diagnostics).count
        showToast(found == 0 ? "ERC: no problems found" : "ERC: \(found) issue\(found == 1 ? "" : "s")")
    }

    public var canRevert: Bool { currentFileURL != nil && hasUnsavedChanges }

    public func revertToSaved() {
        guard canRevert, syncFileLocation() != nil else { return }
        let alert = NSAlert()
        alert.messageText = "Revert to the saved version of “\(LabelMarkup.plainText(document.title))”?"
        alert.informativeText = "Your unsaved changes will be lost."
        alert.addButton(withTitle: "Revert").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // Looked up after the alert, in case the file moved while it was up.
        guard let url = syncFileLocation() else { return }
        do {
            replaceDocument(try CircuitDocument.decodeJSON(Data(contentsOf: url)), url: url)
            showToast("Reverted to saved")
        } catch {
            presentError(title: "Failed to Revert", message: error.localizedDescription)
        }
    }

    public var canRevertToOpened: Bool {
        guard currentFileURL != nil, var opened = openedDocument else { return false }
        // A rename since opening is not a change to the circuit.
        opened.title = document.title
        opened.id = document.id
        return opened != document
    }

    /// Goes back to the circuit as it was opened. It is an ordinary edit, so Undo brings the
    /// later work back and nothing is written until a save.
    public func revertToOpened() {
        guard canRevertToOpened, var opened = openedDocument else { return }
        opened.title = document.title
        opened.id = document.id
        applyDocumentChange(opened)
        showToast("Reverted to the version opened")
    }

    private func buildPayloadFromSelection() -> ClipboardPayload {
        let comps = document.components.filter { selection.componentIDs.contains($0.id) }
        let boards = document.breadboards.filter { selection.breadboardIDs.contains($0.id) }
        let compIDs = Set(comps.map(\.id))
        let boardIDs = Set(boards.map(\.id))
        let internalWires = document.wires.filter { wire in
            endpointIsContained(wire.start, compIDs: compIDs, boardIDs: boardIDs)
            && endpointIsContained(wire.end, compIDs: compIDs, boardIDs: boardIDs)
        }
        let labels = document.labels.filter { selection.labelIDs.contains($0.id) }
        let netLabels = document.netLabels.filter { selection.netLabelIDs.contains($0.id) }
        return ClipboardPayload(
            components: comps, breadboards: boards, wires: internalWires, labels: labels, netLabels: netLabels,
            wireBuses: document.wireBuses.filter { bus in
                Set(bus.wireIDs).isSubset(of: internalWires.map(\.id))
            }
        )
    }

    private func insertPayload(_ payload: ClipboardPayload, offset: GridPoint, toastPrefix: String) {
        var updated = document
        var compMap: [UUID: UUID] = [:]
        var boardMap: [UUID: UUID] = [:]
        var newCompIDs: Set<UUID> = []
        var newBoardIDs: Set<UUID> = []
        var newWireIDs: Set<UUID> = []

        for bb in payload.breadboards {
            let newID = UUID()
            boardMap[bb.id] = newID
            let label = updated.nextBreadboardLabel()
            var board = bb
            board.id = newID
            board.label = label
            board.position = bb.position + offset
            updated.breadboards.append(board)
            newBoardIDs.insert(newID)
        }

        for comp in payload.components {
            let newID = UUID()
            compMap[comp.id] = newID
            let prefix = updated.descriptor(for: comp.typeID)?.shortPrefix ?? "U"
            let label = updated.nextLabel(forPrefix: prefix)
            var copy = comp
            copy.id = newID
            copy.label = label
            copy.position = comp.position + offset
            copy.schematicPosition = comp.schematicPosition.map { $0 + offset }
            updated.components.append(copy)
            newCompIDs.insert(newID)
        }

        var wireMap: [UUID: UUID] = [:]
        for wire in payload.wires {
            let newID = UUID()
            wireMap[wire.id] = newID
            let mappedStart = remapEndpoint(wire.start, compMap: compMap, boardMap: boardMap, offset: offset)
            let mappedEnd = remapEndpoint(wire.end, compMap: compMap, boardMap: boardMap, offset: offset)
            updated.wires.append(Wire(
                id: newID,
                start: mappedStart,
                end: mappedEnd,
                color: wire.color,
                routingStyle: wire.routingStyle,
                waypoints: wire.waypoints.map { $0 + offset },
                label: wire.label
            ))
            newWireIDs.insert(newID)
        }

        for bus in payload.wireBuses {
            var copy = bus
            copy.id = UUID()
            copy.wireIDs = bus.wireIDs.compactMap { wireMap[$0] }
            updated.wireBuses.append(copy)
        }
        updated.pruneWireBuses()

        var newLabelIDs: Set<UUID> = []
        for label in payload.labels {
            var copy = label
            copy.id = UUID()
            copy.position = label.position + offset
            updated.labels.append(copy)
            newLabelIDs.insert(copy.id)
        }

        var newNetLabelIDs: Set<UUID> = []
        for label in payload.netLabels {
            var copy = label
            copy.id = UUID()
            copy.position = label.position + offset
            updated.netLabels.append(copy)
            newNetLabelIDs.insert(copy.id)
        }

        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(
            componentIDs: newCompIDs, breadboardIDs: newBoardIDs, wireIDs: newWireIDs, labelIDs: newLabelIDs,
            netLabelIDs: newNetLabelIDs
        )
        let total = newCompIDs.count + newBoardIDs.count + newLabelIDs.count + newNetLabelIDs.count
        showToast("\(toastPrefix) \(total) item\(total == 1 ? "" : "s")")
    }

    private func endpointIsContained(_ endpoint: PinEndpoint, compIDs: Set<UUID>, boardIDs: Set<UUID>) -> Bool {
        switch endpoint {
        case .componentPin(let cid, _): return compIDs.contains(cid)
        case .breadboardHole(let bid, _): return boardIDs.contains(bid)
        case .gridJunction: return false
        }
    }

    private func remapEndpoint(_ endpoint: PinEndpoint, compMap: [UUID: UUID], boardMap: [UUID: UUID], offset: GridPoint) -> PinEndpoint {
        switch endpoint {
        case .componentPin(let cid, let pid):
            return .componentPin(componentID: compMap[cid] ?? cid, pinID: pid)
        case .breadboardHole(let bid, let hid):
            return .breadboardHole(breadboardID: boardMap[bid] ?? bid, holeID: hid)
        case .gridJunction(let pt):
            return .gridJunction(pt + offset)
        }
    }

    // MARK: - Property Updates

    public func requestInlineValueEdit() {
        guard primaryEditableProperty != nil else { return }
        onRequestInlineValueEdit?()
    }

    public func updateComponentProperty(componentID: UUID, key: String, value: PropertyValue, recordUndo: Bool = true) {
        guard let idx = document.components.firstIndex(where: { $0.id == componentID }) else { return }
        var updated = document
        updated.components[idx].properties[key] = value
        applyDocumentChange(updated, recordUndo: recordUndo)
    }

    public func updateComponentLabel(componentID: UUID, label: String) {
        guard let idx = document.components.firstIndex(where: { $0.id == componentID }) else { return }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, updatedLabelDiffers(from: document.components[idx].label, to: trimmed) else { return }
        var updated = document
        updated.components[idx].label = trimmed
        applyDocumentChange(updated, recordUndo: true)
    }

    private func updatedLabelDiffers(from old: String, to new: String) -> Bool {
        old != new
    }

    public func updateBreadboard(id: UUID, label: String? = nil, colorTheme: String? = nil) {
        guard let idx = document.breadboards.firstIndex(where: { $0.id == id }) else { return }
        var updated = document
        if let label {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { updated.breadboards[idx].label = trimmed }
        }
        if let colorTheme {
            updated.breadboards[idx].colorTheme = colorTheme
        }
        applyDocumentChange(updated, recordUndo: true)
    }

    public func updateWire(id: UUID, color: WireColor? = nil, routingStyle: WireRoutingStyle? = nil, label: String? = nil) {
        guard let idx = document.wires.firstIndex(where: { $0.id == id }) else { return }
        var updated = document
        if let color { updated.wires[idx].color = color }
        if let routingStyle { updated.wires[idx].routingStyle = routingStyle }
        if let label { updated.wires[idx].label = label }
        applyDocumentChange(updated, recordUndo: true)
    }

    public func updateDocumentMetadata(title: String? = nil, notes: String? = nil) {
        var updated = document
        if let title { updated.title = title }
        if let notes { updated.notes = notes }
        guard updated != document else { return }
        let key = title != nil ? "title" : "notes"
        if pendingUndoKey != key {
            beginUndoGroup()
            pendingUndoKey = key
        }
        applyDocumentChange(updated, recordUndo: false)
    }

    // MARK: - Interactive Toggle Handler

    public func handleInteractiveToggle(componentID: UUID, pinID: String?) {
        guard let comp = document.component(id: componentID) else { return }

        switch comp.typeID {
        case "switch_spst":
            let next = !comp.boolProperty("closed", default: true)
            updateComponentProperty(componentID: componentID, key: "closed", value: .bool(next))
            showToast("\(comp.label): \(next ? "Closed" : "Open")")

        case "pushbutton":
            let next = !comp.boolProperty("closed", default: false)
            updateComponentProperty(componentID: componentID, key: "closed", value: .bool(next))

        case "sensor_pir":
            let next = !comp.boolProperty("motionDetected", default: false)
            updateComponentProperty(componentID: componentID, key: "motionDetected", value: .bool(next))
            showToast("\(comp.label): \(next ? "Motion" : "No motion")")

        case "sensor_hall":
            let next = !comp.boolProperty("magnetPresent", default: false)
            updateComponentProperty(componentID: componentID, key: "magnetPresent", value: .bool(next))
            showToast("\(comp.label): \(next ? "Magnet present" : "No magnet")")

        case "joystick_2axis":
            let next = !comp.boolProperty("pressed", default: false)
            updateComponentProperty(componentID: componentID, key: "pressed", value: .bool(next))
            showToast("\(comp.label): \(next ? "Pressed" : "Released")")

        case "rotary_encoder":
            let next = comp.intProperty("position", default: 0) + 1
            updateComponentProperty(componentID: componentID, key: "position", value: .int(next))
            showToast("\(comp.label): Step \(next)")

        case "switch_spdt":
            let curr = comp.stringProperty("position", default: "A")
            let next = (curr == "A") ? "B" : "A"
            updateComponentProperty(componentID: componentID, key: "position", value: .string(next))
            showToast("\(comp.label): Throw \(next)")

        case "dip_switch_4":
            let key: String
            if let pinID, ["sw1", "sw2", "sw3", "sw4"].contains(pinID) {
                key = pinID
            } else {
                key = "sw1"
            }
            let defaultVal = (key == "sw1")
            let next = !comp.boolProperty(key, default: defaultVal)
            updateComponentProperty(componentID: componentID, key: key, value: .bool(next))
            showToast("\(comp.label) \(key.uppercased()): \(next ? "ON" : "OFF")")

        case "fuse":
            updateComponentProperty(componentID: componentID, key: "blown", value: .bool(false))
            resetEngine()
            refreshSolverAfterEdit()
            showToast("\(comp.label) reset")

        case "raspberry_pi_4", "raspberry_pi_pico", "arduino_uno_r3", "esp32_devkit":
            guard let rawKey = pinID else { return }
            let propKey = rawKey.hasPrefix("mode_") ? rawKey : "mode_\(rawKey)"
            let fallback = document.descriptor(for: comp.typeID)?.defaultPropertyMap[propKey]?.stringValue ?? "LOW"
            let current = comp.stringProperty(propKey, default: fallback)
            let order = ["LOW", "HIGH", "BLINK", "INPUT"]
            let next = order[((order.firstIndex(of: current) ?? 0) + 1) % order.count]
            updateComponentProperty(componentID: componentID, key: propKey, value: .string(next))
            let pinLabel = propKey.replacingOccurrences(of: "mode_", with: "").uppercased()
            showToast("\(comp.label) \(pinLabel) → \(next)")

        default:
            break
        }
    }

    // MARK: - Subcircuit / Custom IC Creation

    public func createSubcircuit(
        name: String,
        summary: String,
        pinMappings: [SubcircuitPinMapping],
        replaceSelection: Bool
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !selection.componentIDs.isEmpty else { return }

        let selectedComps = document.components.filter { selection.componentIDs.contains($0.id) }
        let selectedBoards = document.breadboards.filter { selection.breadboardIDs.contains($0.id) }
        let compIDs = Set(selectedComps.map(\.id))
        let boardIDs = Set(selectedBoards.map(\.id))

        let internalWires = document.wires.filter { wire in
            endpointIsContained(wire.start, compIDs: compIDs, boardIDs: boardIDs)
            && endpointIsContained(wire.end, compIDs: compIDs, boardIDs: boardIDs)
        }

        let definition = SubcircuitDefinition(
            name: trimmedName,
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Custom reusable IC subcircuit"
                : summary.trimmingCharacters(in: .whitespacesAndNewlines),
            components: selectedComps,
            wires: internalWires + implicitWires(among: selectedComps, existing: internalWires),
            breadboards: selectedBoards,
            pinMappings: pinMappings
        )

        var updated = document
        updated.subcircuits.append(definition)

        if replaceSelection {
            // Compute centroid for the replacement chip
            let avgX = selectedComps.map(\.position.x).reduce(0, +) / max(1, selectedComps.count)
            let avgY = selectedComps.map(\.position.y).reduce(0, +) / max(1, selectedComps.count)
            let newIC = ComponentInstance(
                typeID: definition.typeID,
                label: updated.nextLabel(forPrefix: "IC"),
                position: GridPoint(x: avgX, y: avgY)
            )

            // Build lookup from internal (compID, pinID) -> external pinID to preserve external wiring
            var extLookup: [String: String] = [:]
            for mapping in pinMappings {
                extLookup["\(mapping.internalComponentID.uuidString):\(mapping.internalPinID)"] = mapping.externalPinID
            }

            var rewiredExternal: [Wire] = []
            for wire in updated.wires {
                let startInside = endpointIsContained(wire.start, compIDs: compIDs, boardIDs: boardIDs)
                let endInside = endpointIsContained(wire.end, compIDs: compIDs, boardIDs: boardIDs)
                if startInside != endInside {
                    var copy = wire
                    if case .componentPin(let cid, let pid) = wire.start, startInside,
                       let extID = extLookup["\(cid.uuidString):\(pid)"] {
                        copy.start = .componentPin(componentID: newIC.id, pinID: extID)
                        rewiredExternal.append(copy)
                    } else if case .componentPin(let cid, let pid) = wire.end, endInside,
                              let extID = extLookup["\(cid.uuidString):\(pid)"] {
                        copy.end = .componentPin(componentID: newIC.id, pinID: extID)
                        rewiredExternal.append(copy)
                    }
                }
            }

            updated.removeComponents(ids: compIDs)
            updated.removeBreadboards(ids: boardIDs)
            updated.components.append(newIC)
            updated.wires.append(contentsOf: rewiredExternal)
            selection = CanvasSelection(componentIDs: [newIC.id])
            applyDocumentChange(updated, recordUndo: true)
            showToast("Created & placed Custom IC “\(trimmedName)”")
        } else {
            applyDocumentChange(updated, recordUndo: true)
            showToast("Saved Custom IC “\(trimmedName)” to library")
        }
    }

    /// Wires making explicit every connection between the selected pins that the surrounding
    /// circuit provides (breadboard strips, overlapping pins, jumpers through holes or junctions),
    /// so a packaged IC still works without that copper.
    private func implicitWires(among components: [ComponentInstance], existing: [Wire]) -> [Wire] {
        enum Node: Hashable {
            case pin(UUID, String)
            case point(GridPoint)
            case strip(UUID, String)
        }
        var parent: [Node: Node] = [:]
        func find(_ node: Node) -> Node {
            guard let next = parent[node], next != node else { return node }
            let root = find(next)
            parent[node] = root
            return root
        }
        func union(_ a: Node, _ b: Node) {
            let rootA = find(a), rootB = find(b)
            if rootA != rootB { parent[rootB] = rootA }
        }
        func joinPoint(_ point: GridPoint, to node: Node) {
            union(node, .point(point))
            for board in document.breadboards {
                if let hole = board.hole(atWorldPoint: point) {
                    union(node, .strip(board.id, hole.stripID))
                }
            }
        }
        func node(for endpoint: PinEndpoint) -> Node? {
            switch endpoint {
            case .componentPin(let componentID, let pinID):
                return .pin(componentID, pinID)
            case .breadboardHole(let breadboardID, let holeID):
                return document.breadboard(id: breadboardID)?.spec.holeByID[holeID]
                    .map { .strip(breadboardID, $0.stripID) }
            case .gridJunction(let point):
                joinPoint(point, to: .point(point))
                return .point(point)
            }
        }

        for component in document.components {
            for pin in document.descriptor(for: component.typeID)?.pins ?? [] {
                joinPoint(component.worldPosition(for: pin), to: .pin(component.id, pin.id))
            }
        }
        for wire in document.wires {
            if let start = node(for: wire.start), let end = node(for: wire.end) {
                union(start, end)
            }
        }

        let pins = components.flatMap { component in
            (document.descriptor(for: component.typeID)?.pins ?? []).map { (component.id, $0.id) }
        }
        let netOfPin = pins.map { find(.pin($0.0, $0.1)) }

        // Skip pairs the copied wires already connect.
        parent = [:]
        for wire in existing {
            if case .componentPin(let a, let aPin) = wire.start,
               case .componentPin(let b, let bPin) = wire.end {
                union(.pin(a, aPin), .pin(b, bPin))
            }
        }

        var wires: [Wire] = []
        var firstPin: [Node: Int] = [:]
        for index in pins.indices {
            let net = netOfPin[index]
            guard let first = firstPin[net] else {
                firstPin[net] = index
                continue
            }
            let a = Node.pin(pins[first].0, pins[first].1)
            let b = Node.pin(pins[index].0, pins[index].1)
            guard find(a) != find(b) else { continue }
            union(a, b)
            wires.append(Wire(
                start: .componentPin(componentID: pins[first].0, pinID: pins[first].1),
                end: .componentPin(componentID: pins[index].0, pinID: pins[index].1)
            ))
        }
        return wires
    }

    // MARK: - Templates

    @discardableResult
    public func loadTemplate(_ template: CircuitTemplate) -> Bool {
        guard confirmDiscardIfNeeded(actionTitle: "opening a template") else { return false }
        var newDoc = template.build()
        Self.applyFinish(settings.breadboardFinish, to: &newDoc)
        newDoc.resolvedUnits = settings.newDocumentUnits
        replaceDocument(newDoc, url: nil)
        if template.id == "rc_charging" || template.id == "raspberry_pi_breadboard" {
            showOscilloscopeDrawer = true
            drawerTab = .oscilloscope
        }
        if settings.zoomToFitOnLoad { scheduleZoomToFit() }
        showToast("Loaded “\(template.title)”")
        return true
    }

    @discardableResult
    public func startLab(_ lab: CircuitLab) -> Bool {
        guard confirmDiscardIfNeeded(actionTitle: "starting a lab") else { return false }
        var newDoc = lab.starterDocument
        newDoc.notes = ([lab.description, "", "Objectives:"]
            + lab.objectives.map { "• \($0.title)" }
            + ["", "Hints:"]
            + lab.hints.map { "• \($0)" }).joined(separator: "\n")
        Self.applyFinish(settings.breadboardFinish, to: &newDoc)
        newDoc.resolvedUnits = settings.newDocumentUnits
        replaceDocument(newDoc, url: nil)
        activeLabID = lab.id
        if settings.zoomToFitOnLoad { scheduleZoomToFit() }
        showToast("Started lab “\(lab.title)”. Objectives are in the inspector notes.")
        return true
    }

    func replaceDocument(_ newDocument: CircuitDocument, url: URL?, isSaved: Bool = true) {
        autosaver.discardRecovery()
        diskData = url.flatMap { try? Data(contentsOf: $0) }
        pendingUndoSnapshot = nil
        pendingUndoKey = nil
        schematicCache = nil
        schematicGesture = nil
        isReplacingDocument = true
        document = newDocument
        isReplacingDocument = false
        activeLabID = nil
        testbench.assertions = []
        savedDocument = isSaved ? newDocument : nil
        openedDocument = url == nil ? nil : newDocument
        currentFileURL = url
        isRenamed = false
        hasUnsavedChanges = !isSaved
        selection.clear()
        clearProbes()
        probeRecorder.removeAll()
        restoreProbes()
        lastPlacement = nil
        history.clear()
        updateHistoryFlags()
        // Every incoming circuit opens stopped, whatever the previous one was doing.
        setSimulating(false, announce: false)
        resetEngine()
        refreshReadings()
        onDocumentReplaced?()
    }

    func scheduleZoomToFit() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.zoomToFit()
        }
    }

    // MARK: - Viewport

    /// Fits the circuit between the floating panels rather than under them.
    public func zoomToFit() {
        canvasController.zoomToFit()
    }

    // MARK: - Native File I/O & Export

    /// Renames the circuit everywhere it is remembered, without making it look edited.
    func retitle(_ title: String) {
        guard document.title != title else { return }
        savedDocument?.title = title
        pendingUndoSnapshot?.title = title
        history.retitle(title)
        document.title = title
    }

    /// `false` after "Don't Save", when the edits are being thrown away.
    var matchesSavedFile: Bool { document == savedDocument }

    /// A blank circuit nobody has touched, which an opened file may replace.
    var isUntouched: Bool {
        currentFileURL == nil && !isRenamed && !hasUnsavedChanges && !history.canUndo
            && document.components.isEmpty && document.breadboards.isEmpty
            && document.wires.isEmpty && document.labels.isEmpty && document.netLabels.isEmpty
    }

    /// Offers to save unsaved work. Returns `false` if the pending action should be abandoned.
    public func confirmDiscardIfNeeded(actionTitle: String) -> Bool {
        guard hasUnsavedChanges else { return true }
        // With autosave on, a circuit with a file needs no question, as long as writing is safe.
        if settings.autosave, currentFileURL != nil, autosaver.run() == .saved { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(LabelMarkup.plainText(document.title))” before \(actionTitle)?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            saveDocument()
            return !hasUnsavedChanges // still dirty if the save was cancelled or failed
        case .alertSecondButtonReturn:
            // Cleared so closing the window and then quitting only asks once.
            hasUnsavedChanges = false
            autosaver.discardRecovery()
            return true
        default:
            return false
        }
    }

    /// An empty circuit of the chosen kind, in the chosen units.
    static func blankDocument(_ kind: NewDocumentKind, settings: StudioSettings) -> CircuitDocument {
        var blank: CircuitDocument
        switch kind {
        case .freeForm:
            blank = TemplateLibrary.makeBlankFreeForm()
        case .breadboard:
            blank = CircuitDocument(breadboards: [
                BreadboardInstance(kind: settings.newBreadboardKind, label: "BB1", position: GridPoint(x: 6, y: 4)),
            ])
            applyFinish(settings.breadboardFinish, to: &blank)
        }
        blank.resolvedUnits = settings.newDocumentUnits
        return blank
    }

    public func newFreeFormDocument() {
        guard confirmDiscardIfNeeded(actionTitle: "creating a new circuit") else { return }
        replaceDocument(Self.blankDocument(.freeForm, settings: settings), url: nil)
        scheduleZoomToFit()
        showToast("New free-form circuit")
    }

    public func newBreadboardDocument() {
        guard confirmDiscardIfNeeded(actionTitle: "creating a new circuit") else { return }
        replaceDocument(Self.blankDocument(.breadboard, settings: settings), url: nil)
        scheduleZoomToFit()
        showToast("New breadboard circuit")
    }

    public func importSPICENetlist() {
        let panel = NSOpenPanel()
        panel.title = "Import SPICE Netlist or Model"
        panel.allowedContentTypes = ["cir", "sp", "spice", "net", "lib", "mod", "sub", "subckt", "model"]
            .compactMap { UTType(filenameExtension: $0) } + [.plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // Vendor libraries are often Latin-1 rather than UTF-8.
            let text = try (try? String(contentsOf: url, encoding: .utf8)) ?? String(contentsOf: url, encoding: .isoLatin1)
            switch SPICESubcircuitEngine.load(text, title: url.deletingPathExtension().lastPathComponent) {
            case .nothing(let warnings):
                presentError(title: "Nothing to Import", message: warnings.prefix(12).joined(separator: "\n"))
            case .circuit(var imported, let warnings):
                imported.resolvedUnits = settings.newDocumentUnits
                guard confirmDiscardIfNeeded(actionTitle: "importing a netlist") else { return }
                replaceDocument(imported, url: nil, isSaved: false)
                scheduleZoomToFit()
                showToast("Imported \(url.lastPathComponent)")
                presentImportWarnings(warnings)
            case .parts(let definitions, let warnings):
                addImportedParts(definitions)
                showToast("Added \(definitions.count) part\(definitions.count == 1 ? "" : "s") from \(url.lastPathComponent) to the library")
                presentImportWarnings(warnings)
            }
        } catch {
            presentError(title: "Failed to Import Netlist", message: error.localizedDescription)
        }
    }

    /// Adds imported SPICE parts to the document's custom ICs as one undoable step.
    func addImportedParts(_ definitions: [SubcircuitDefinition]) {
        var updated = document
        updated.subcircuits += definitions
        applyDocumentChange(updated)
    }

    private func presentImportWarnings(_ warnings: [String]) {
        guard !warnings.isEmpty else { return }
        let extra = warnings.count - 12
        presentError(
            title: "Imported with \(warnings.count) Warning\(warnings.count == 1 ? "" : "s")",
            message: warnings.prefix(12).joined(separator: "\n") + (extra > 0 ? "\n…and \(extra) more." : "")
        )
    }

    @discardableResult
    public func openDocument() -> Bool {
        let panel = NSOpenPanel()
        panel.title = "Open Circuit Document"
        panel.allowedContentTypes = [.breadboard, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return openInTab?(url) ?? openDocument(at: url)
    }

    /// Loads a circuit file, e.g. one opened from Finder.
    @discardableResult
    public func openDocument(at url: URL) -> Bool {
        do {
            let data = try Data(contentsOf: url)
            let loaded = try CircuitDocument.decodeJSON(data)
            guard confirmDiscardIfNeeded(actionTitle: "opening another circuit") else { return false }
            replaceDocument(loaded, url: url)
            diskData = data
            RecentDocumentsStore.shared.note(url)
            scheduleZoomToFit()
            showToast("Opened \(url.lastPathComponent)")
            return true
        } catch {
            presentError(title: "Failed to Open Circuit", message: error.localizedDescription)
            return false
        }
    }

    public func saveDocument() {
        if let url = syncFileLocation() {
            if let diskData, FileManager.default.fileExists(atPath: url.path),
               !DocumentAutosave.isUnchanged(url, from: diskData) {
                resolveOutsideChange(at: url)
            } else {
                writeDocument(to: url)
            }
        } else {
            saveDocumentAs()
        }
    }

    /// Asks before ⌘S writes over changes another app made.
    private func resolveOutsideChange(at url: URL) {
        let alert = NSAlert()
        alert.messageText = "“\(url.lastPathComponent)” was changed by another app."
        alert.informativeText = "Saving here replaces those changes. Save As keeps both."
        alert.addButton(withTitle: "Save As…")
        alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: saveDocumentAs()
        case .alertSecondButtonReturn: writeDocument(to: url)
        default: break
        }
    }

    public func saveDocumentAs() {
        syncFileLocation()
        let panel = NSSavePanel()
        panel.title = "Save Circuit Document"
        panel.allowedContentTypes = [.breadboard]
        panel.nameFieldStringValue = "\(sanitizedFilename(document.title)).breadboard"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        // A copy is a separate circuit: it must not keep syncing with the original.
        if let old = currentFileURL, old.standardizedFileURL != url.standardizedFileURL, document.id != nil {
            adoptSyncIdentity(UUID())
            writeDocument(to: url)
            onDocumentReplaced?()
            return
        }
        writeDocument(to: url)
    }

    func writeDocument(to url: URL) {
        do {
            let started = CFAbsoluteTimeGetCurrent()
            let data = try document.encodeJSON()
            // Through a link to the file it names, rather than replacing the link.
            try data.write(to: url.resolvingSymlinksInPath(), options: .atomic)
            markSaved(data, at: url)
            RecentDocumentsStore.shared.note(url)
            // Quick saves stay silent; only a noticeably slow one is worth announcing.
            if CFAbsoluteTimeGetCurrent() - started > 1.0 {
                showToast("Saved \(url.lastPathComponent)")
            }
        } catch {
            presentError(title: "Failed to Save Circuit", message: error.localizedDescription)
        }
    }

    /// The document now matches `data` on disk.
    func markSaved(_ data: Data, at url: URL) {
        diskData = data
        // Reassigned even when unchanged: an atomic write is a new file for the tracker to follow.
        currentFileURL = url
        saveProbes()
        savedDocument = document
        hasUnsavedChanges = false
        autosaver.discardRecovery()
    }

    private var exportsDark: Bool {
        switch settings.exportAppearance {
        case .light: return false
        case .dark: return true
        case .match: break
        }
        switch settings.effectiveTheme {
        case .dark: return true
        case .light: return false
        case .system: return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    private var exportSnapshot: SimulationSnapshot {
        settings.exportIncludesSimulation ? snapshot : .empty
    }

    private var exportGrid: Bool { settings.exportIncludesGrid && displayOptions.showGrid }

    private var exportVoltageColors: Bool {
        settings.exportIncludesSimulation && displayOptions.showVoltageColors
    }

    private func export(_ kind: String, type: UTType, fileName: String, data: () -> Data?) {
        let panel = NSSavePanel()
        panel.title = "Export \(kind)"
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = fileName

        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = data() else {
            presentError(title: "\(kind) Export Failed", message: "Could not render the circuit.")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            showToast("Exported \(url.lastPathComponent)")
            if settings.revealExports { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        } catch {
            presentError(title: "\(kind) Export Failed", message: error.localizedDescription)
        }
    }

    /// Exports draw the view on screen.
    private var exportStyle: ComponentRenderStyle { viewMode == .schematic ? .schematic : .physical }

    private var exportedSnapshot: SimulationSnapshot {
        viewMode == .schematic ? schematicSheet.snapshot(exportSnapshot) : exportSnapshot
    }

    public func exportPNG() {
        export("PNG", type: .png, fileName: "\(sanitizedFilename(document.title)).png") {
            CircuitExporter.exportPNG(
                document: drawnDocument(viewMode),
                snapshot: exportedSnapshot,
                scale: CGFloat(settings.exportScale),
                isDarkMode: exportsDark,
                showGrid: exportGrid,
                showVoltageColors: exportVoltageColors,
                showPinLabels: displayOptions.showPinLabels,
                wiring: displayOptions.wireAppearance,
                wireWidth: displayOptions.wireThickness,
                renderStyle: exportStyle
            )
        }
    }

    public func exportPDF() {
        export("PDF", type: .pdf, fileName: "\(sanitizedFilename(document.title)).pdf") {
            CircuitExporter.exportPDF(
                document: drawnDocument(viewMode),
                snapshot: exportedSnapshot,
                isDarkMode: exportsDark,
                showGrid: exportGrid,
                showVoltageColors: exportVoltageColors,
                showPinLabels: displayOptions.showPinLabels,
                wiring: displayOptions.wireAppearance,
                wireWidth: displayOptions.wireThickness,
                renderStyle: exportStyle
            )
        }
    }

    public func exportSVG() {
        export("SVG", type: .svg, fileName: "\(sanitizedFilename(document.title)).svg") {
            Data(CircuitExporter.exportSVG(
                document: drawnDocument(viewMode),
                snapshot: exportedSnapshot,
                isDarkMode: exportsDark,
                showGrid: exportGrid,
                showVoltageColors: exportVoltageColors,
                showPinLabels: displayOptions.showPinLabels,
                wiring: displayOptions.wireAppearance,
                wireWidth: displayOptions.wireThickness,
                renderStyle: exportStyle
            ).utf8)
        }
    }

    public func exportSPICE() {
        export(
            "SPICE Netlist",
            type: UTType(filenameExtension: "cir", conformingTo: .plainText) ?? .plainText,
            fileName: "\(sanitizedFilename(document.title)).cir"
        ) {
            Data(SPICEExporter.export(document: document).utf8)
        }
    }

    public func exportBOM(_ format: BOMFormat) {
        let name = sanitizedFilename(document.title)
        switch format {
        case .markdown:
            export(
                "BOM (Markdown)",
                type: UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText,
                fileName: "\(name) BOM.md"
            ) {
                Data(BOMExporter.exportMarkdown(document: document).utf8)
            }
        case .csv:
            export("BOM (CSV)", type: .commaSeparatedText, fileName: "\(name) BOM.csv") {
                Data(BOMExporter.exportCSV(document: document).utf8)
            }
        }
    }

    func sanitizedFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = LabelMarkup.plainText(raw)
            .components(separatedBy: invalid)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Circuit" : cleaned
    }

    func presentError(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Toast Notification

    public func showToast(_ message: String) {
        guard settings.showToasts else { return }
        toastTask?.cancel()
        statusToast = message
        let seconds = settings.toastDuration
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
    }

    // MARK: - Canvas Callbacks

    /// - Parameter mode: the view the canvas draws; `nil` follows the main pane.
    public func makeCanvasCallbacks(mode: (() -> CanvasViewMode)? = nil) -> CanvasInteractionCallbacks {
        var callbacks = CanvasInteractionCallbacks(
            onDocumentChange: { [weak self] updated, recordUndo in
                guard let self else { return }
                commitViewEdit(updated, from: mode?() ?? circuitViewMode, recordUndo: recordUndo)
            },
            onSelectionChange: { [weak self] newSelection in
                self?.selection = newSelection
                self?.pcbTraceSelection = []
                self?.pcbViaSelection = []
                self?.probedNetID = nil
            },
            onDropComponent: { [weak self] typeID, position in
                guard let self else { return }
                if (mode?() ?? circuitViewMode) == .schematic {
                    addToSchematic(typeID: typeID, at: position, rotation: .deg0)
                } else {
                    addComponent(typeID: typeID, at: position)
                }
            },
            onDropBreadboard: { [weak self] kind, position in
                guard let self else { return }
                if (mode?() ?? circuitViewMode) == .schematic {
                    showToast("Add breadboards in Breadboard view")
                } else {
                    addBreadboard(kind: kind, at: position)
                }
            },
            onToggleComponent: { [weak self] componentID, propertyKey in
                self?.handleInteractiveToggle(componentID: componentID, pinID: propertyKey)
            },
            onHoverStatusChange: { [weak self] status in
                if self?.hoveredStatus != status {
                    self?.hoveredStatus = status
                }
            },
            onBeginUndoGroup: { [weak self] in
                guard let self else { return }
                isDraggingOnCanvas = true
                if (mode?() ?? circuitViewMode) == .schematic { beginSchematicGesture() }
                beginUndoGroup()
            },
            onToolChange: { [weak self] newTool in
                self?.tool = newTool
            }
        )
        callbacks.onEndUndoGroup = { [weak self] in
            self?.endSchematicGesture()
        }
        callbacks.onCancelUndoGroup = { [weak self] in
            self?.cancelUndoGroup()
        }
        callbacks.onProbe = { [weak self] quantity in
            guard let self else { return }
            let isSchematic = (mode?() ?? circuitViewMode) == .schematic
            addProbeChannel(isSchematic ? schematicSheet.storedQuantity(quantity) : quantity)
        }
        callbacks.onToggleCheatSheet = { [weak self] in
            self?.showCheatSheet.toggle()
        }
        callbacks.onRepeatPlacement = { [weak self] in
            self?.repeatLastPlacement()
        }
        callbacks.onProbePlaced = { [weak self] isRed, endpoint in
            guard let self else { return }
            let isSchematic = (mode?() ?? circuitViewMode) == .schematic
            placeProbe(isRed: isRed, at: isSchematic ? schematicSheet.storedEndpoint(endpoint) ?? endpoint : endpoint)
        }
        callbacks.onPlaceComponent = { [weak self] typeID, position, rotation in
            guard let self else { return }
            if (mode?() ?? circuitViewMode) == .schematic {
                addToSchematic(typeID: typeID, at: position, rotation: rotation)
            } else {
                addComponent(typeID: typeID, at: position, rotation: rotation)
            }
        }
        callbacks.onPlacePart = { [weak self] part, position, rotation in
            guard let self else { return }
            guard (mode?() ?? circuitViewMode) == .schematic else {
                addSavedPart(part, at: position, rotation: rotation)
                return
            }
            let installed = part.installingDefinitions(in: document)
            guard let descriptor = installed.descriptor(for: part.typeID) else { return }
            placeOnSchematic(part.instance(
                label: installed.nextLabel(forPrefix: descriptor.shortPrefix), position: position, rotation: rotation
            ), from: installed)
            noteLastPlacement(part.instance(label: descriptor.shortPrefix, position: position, rotation: rotation))
        }
        callbacks.onSaveComponent = { [weak self] id in
            self?.savePart(componentID: id)
        }
        callbacks.onCursorGridChange = { [weak self] text in
            if self?.cursorLocationText != text {
                self?.cursorLocationText = text
            }
        }
        callbacks.onCursorPositionChange = { [weak self] text in
            self?.cursorPositionText = text
        }
        callbacks.onEditLabel = { [weak self] id in
            // A turn later, so the modal prompt does not run inside the canvas's mouse handling.
            DispatchQueue.main.async { self?.promptForLabelText(id: id) }
        }
        callbacks.onRequestPowerPort = { [weak self] in
            self?.requestPowerPort()
        }
        callbacks.symbolImage = { name in
            // Canvas drawing always happens on the main thread.
            MainActor.assumeIsolated { StudioTheme.symbol(name, size: 11, weight: .semibold) }
        }
        callbacks.onEditNetLabel = { [weak self] id in
            DispatchQueue.main.async { self?.promptForNetLabelName(id: id) }
        }
        return callbacks
    }

    // MARK: - Convenience Selection Accessors

    public var singleSelectedComponent: ComponentInstance? {
        guard selection.componentIDs.count == 1,
              selection.breadboardIDs.isEmpty,
              selection.wireIDs.isEmpty,
              selection.labelIDs.isEmpty,
              selection.netLabelIDs.isEmpty,
              let id = selection.componentIDs.first else { return nil }
        return document.component(id: id)
    }

    public var singleSelectedBreadboard: BreadboardInstance? {
        guard selection.breadboardIDs.count == 1,
              selection.componentIDs.isEmpty,
              selection.wireIDs.isEmpty,
              selection.labelIDs.isEmpty,
              selection.netLabelIDs.isEmpty,
              let id = selection.breadboardIDs.first else { return nil }
        return document.breadboard(id: id)
    }

    public var singleSelectedWire: Wire? {
        guard selection.wireIDs.count == 1,
              selection.componentIDs.isEmpty,
              selection.breadboardIDs.isEmpty,
              selection.labelIDs.isEmpty,
              selection.netLabelIDs.isEmpty,
              let id = selection.wireIDs.first else { return nil }
        return document.wires.first { $0.id == id } ?? drawnDocument(partViewMode).wires.first { $0.id == id }
    }

    public var singleSelectedLabel: CanvasLabel? {
        guard selection.labelIDs.count == 1,
              selection.componentIDs.isEmpty,
              selection.breadboardIDs.isEmpty,
              selection.wireIDs.isEmpty,
              selection.netLabelIDs.isEmpty,
              let id = selection.labelIDs.first else { return nil }
        return document.label(id: id)
    }

    public var singleSelectedNetLabel: NetLabel? {
        guard selection.netLabelIDs.count == 1,
              selection.componentIDs.isEmpty,
              selection.breadboardIDs.isEmpty,
              selection.wireIDs.isEmpty,
              selection.labelIDs.isEmpty,
              let id = selection.netLabelIDs.first else { return nil }
        return document.netLabel(id: id) ?? drawnDocument(partViewMode).netLabel(id: id)
    }

    public var selectedComponentsList: [ComponentInstance] {
        document.components.filter { selection.componentIDs.contains($0.id) }
    }
}
