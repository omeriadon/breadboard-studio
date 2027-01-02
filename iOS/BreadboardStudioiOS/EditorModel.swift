import CircuitCanvas
import CircuitCore
import CircuitEngine
import CircuitSync
import Combine
import QuartzCore
import UIKit

enum Placement: Equatable {
    case component(typeID: String)
    case breadboard(BreadboardKind)
    case savedPart(SavedPart)
}

enum BoardResults: Equatable {
    /// The board check, kept up to date with the board.
    case check
    /// What the last update from the circuit changed.
    case changes([String])
    case message(String)
}

/// The ways of looking at the circuit.
enum StudioView: String, CaseIterable, Identifiable {
    case breadboard, schematic, pcb, board3D

    var id: String { rawValue }

    var title: String {
        switch self {
        case .breadboard: "Breadboard"
        case .schematic: "Schematic"
        case .pcb: "PCB"
        case .board3D: "3D"
        }
    }

    var symbol: String {
        switch self {
        case .breadboard: "rectangle.grid.3x2"
        case .schematic: "point.3.connected.trianglepath.dotted"
        case .pcb: "cpu"
        case .board3D: "cube"
        }
    }

    /// The layout the canvas draws and edits; `nil` for the views of the board.
    var circuitMode: CanvasViewMode? {
        switch self {
        case .breadboard: .breadboard
        case .schematic: .schematic
        case .pcb, .board3D: nil
        }
    }

    var isBoard: Bool { circuitMode == nil }
}

/// The open circuit: document, history, selection, simulation and sync.
@MainActor
final class EditorModel: ObservableObject {
    let file: BreadboardUIDocument
    let settings = StudioSettings.shared
    let sync = LiveSyncController()

    @Published private(set) var document: CircuitDocument
    @Published var selection = CanvasSelection()
    @Published var tool: CanvasTool = .select {
        didSet {
            guard oldValue != tool else { return }
            previousTool = oldValue
            isWiring = false
        }
    }
    @Published var placement: Placement?
    /// A short warning shown over the canvas.
    @Published var notice: String?
    /// Set by ⌘F until the component search field has taken the keyboard.
    @Published var wantsComponentSearch = false
    private var feltMoveDelta = GridPoint.zero
    private var feltAlignments: Set<PartAlignment.Line> = []
    /// Off on a device set up as a monitor, which never changes the circuit except through its
    /// switches and knobs.
    @Published var canEdit = false {
        didSet {
            guard oldValue != canEdit, !canEdit else { return }
            placement = nil
            selection.clear()
            tool = .select
        }
    }
    @Published private(set) var isSimulating = false
    @Published private(set) var isPaused = false
    @Published var showsProbe = false
    @Published var showsMeter = false {
        didSet { if !showsMeter { multimeter.placementMode = .none } }
    }
    @Published var multimeter = MultimeterProbes()
    @Published var meterMode = MeterMode.dcVoltage
    /// The playback speed of this session, starting from the setting.
    @Published var simulationSpeed = StudioSettings.shared.defaultSimulationSpeed
    /// `nil` shows the circuit drawing the render style setting picks.
    @Published private var boardView: StudioView?
    /// The second pane of split view.
    @Published var splitView: StudioView?
    /// The pane last touched, which rotating and flipping apply to.
    var focusedMode: CanvasViewMode?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// Bumped a few times a second while simulating, so readouts refresh without following every frame.
    @Published private(set) var readingsRevision = 0

    private(set) var snapshot: SimulationSnapshot = .empty
    private(set) var recorder = ProbeRecorder()
    private(set) var previousTool: CanvasTool = .select
    /// Dragging a finger across empty canvas selects instead of moving the view.
    @Published var dragSelects = false
    /// On a small screen a drag that starts on a part moves the view unless the part was tapped
    /// first, because there is little empty canvas to pan from.
    var movesOnlySelected = false
    /// A tap gave a wire its first end, and the next one ends it. Clearing this drops the wire.
    @Published var isWiring = false
    private(set) var animationPhase: Double = 0
    /// Fires whenever the canvases need drawing again.
    let redraw = PassthroughSubject<Void, Never>()
    /// Asks the canvases to bring a part into view.
    let reveal = PassthroughSubject<UUID, Never>()
    let savedParts = SavedPartsStore.shared
    /// The copper layer the board view draws on top.
    @Published var boardLayer = PCBCopperLayer.frontCopper
    /// What the board's results panel lists.
    @Published var boardResults: BoardResults?
    /// The spot last picked from the check results.
    @Published var boardMarker: PCBPointMM?
    @Published private(set) var isAutoRouting = false
    @Published private(set) var cameraPreset = PCB3DCameraPreset.isometric
    /// Counts camera presses, so pressing the current one aims again.
    @Published private(set) var cameraResets = 0
    /// `nil` shows the board's own solder mask.
    @Published var solderMask: PCB3DMask?
    private var autoRouteTask: Task<Void, Never>?
    private var preparedBoard: (source: CircuitDocument, board: CircuitDocument)?

    private let simulator = CircuitSimulator()
    private let history = CircuitHistory()
    private var pendingUndo: CircuitDocument?
    private var accumulator = 0.0
    private var sinceReadings = 0.0
    private var observers: Set<AnyCancellable> = []
    private var clock: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var isActive = true
    private var isDetached = false
    private var schematicCache: SchematicSheet?
    /// Held still under a drag, with `schematicPreview` showing where things have got to.
    private var schematicGesture: SchematicSheet?
    private var schematicPreview: CircuitDocument?

    /// - Parameter joined: a session that has already joined a host, whose circuit this file holds.
    init(file: BreadboardUIDocument, joined: DocumentSyncSession? = nil) {
        self.file = file
        if let joined {
            // The host may have edited since the file was written.
            file.circuit = joined.document
            file.updateChangeCount(.done)
        }
        var document = file.circuit
        // Byte-identical copies of a file saved without an identity arrive at the same one.
        if document.id == nil, (try? DocumentIdentity.ensureIdentity(of: &document)) != nil {
            file.circuit = document
            file.updateChangeCount(.done)
        }
        self.document = document

        file.onReload = { [weak self] loaded in self?.fileReloaded(loaded) }
        sync.onRemoteDocument = { [weak self] merged, isNormalization in
            self?.applyRemote(merged, isNormalization: isNormalization)
        }
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.updateSync()
                self?.changedAppearance()
            }
            .store(in: &observers)
        sync.onRevert = { [weak self] lastGood in self?.apply(lastGood) }
        sync.onEditReplaced = { [weak self] in self?.showNotice("Another device changed this too. Their version was kept.") }
        if let joined { sync.adopt(joined) }
        refreshReadings()
        updateSync()
    }

    private func changedAppearance() {
        objectWillChange.send()
        redraw.send()
    }

    // MARK: - Views

    var primaryView: StudioView {
        boardView ?? (settings.renderStyle == .schematic ? .schematic : .breadboard)
    }

    /// Switching to the PCB leaves Simulate mode, as on the Mac.
    func show(_ view: StudioView) {
        if view.isBoard {
            if isSimulating { stop() }
            if canEdit { prepareBoard() }
            placement = nil
            tool = .select
            boardView = view
        } else {
            boardView = nil
            settings.renderStyle = view == .schematic ? .schematic : .physical
        }
        focusedMode = view.circuitMode
        redraw.send()
    }

    func toggleSplit() {
        if splitView == nil {
            splitView = primaryView == .schematic ? .breadboard : .schematic
        } else {
            splitView = nil
        }
    }

    func showInSplit(_ view: StudioView) {
        if view.isBoard {
            if isSimulating { stop() }
            if canEdit { prepareBoard() }
        }
        splitView = view
    }

    /// Makes a board and places footprints the first time the layout is looked at.
    private func prepareBoard() {
        var updated = document
        if PCBSyncEngine.prepareBoard(document: &updated)
            || PCBSyncEngine.rearrangeLegacyBoardOnce(document: &updated, defaults: .standard) {
            apply(updated)
        }
    }

    /// The document the board views draw. A view-only window lays the board out without saving it.
    var boardDocument: CircuitDocument {
        guard document.pcbFootprints.isEmpty else { return document }
        if let preparedBoard, preparedBoard.source == document { return preparedBoard.board }
        var copy = document
        PCBSyncEngine.prepareBoard(document: &copy)
        preparedBoard = (document, copy)
        return copy
    }

    var boardMask: PCB3DMask {
        solderMask ?? PCB3DMask(document.pcbBoards.first?.solderMask ?? .classicGreen)
    }

    func aimCamera(_ preset: PCB3DCameraPreset) {
        cameraPreset = preset
        cameraResets += 1
    }

    // MARK: - Board actions

    func updateBoardFromCircuit() {
        var updated = document
        var changes = PCBSyncEngine.computeECO(document: updated).map(\.summary)
        if PCBSyncEngine.createBoard(document: &updated) {
            changes.insert("Created a board", at: 0)
        } else {
            PCBSyncEngine.smartSync(document: &updated)
        }
        guard updated != document else {
            boardResults = .message("The board already matches the circuit")
            return
        }
        apply(updated)
        boardResults = .changes(changes)
    }

    /// Routes what is still open, off the main thread. Calling it again cancels.
    func toggleAutoRoute() {
        if isAutoRouting {
            autoRouteTask?.cancel()
            autoRouteTask = nil
            isAutoRouting = false
            return
        }
        let start = document
        guard !PCBSyncEngine.computeRatsnest(document: start).isEmpty else {
            boardResults = .message("Nothing left to route")
            return
        }
        isAutoRouting = true
        autoRouteTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { PCBAutoRouter.route(document: start) }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            autoRouteTask = nil
            isAutoRouting = false
            guard let result else { return }
            finishAutoRoute(result, startingFrom: start)
        }
    }

    private func finishAutoRoute(_ result: PCBAutoRouter.Result, startingFrom start: CircuitDocument) {
        // Routes laid against an older board could now cross something.
        guard document.pcbBoards == start.pcbBoards, document.pcbFootprints == start.pcbFootprints,
              document.pcbTraces == start.pcbTraces, document.pcbVias == start.pcbVias else {
            boardResults = .message("The board changed while routing. Run Auto-Route again.")
            return
        }
        if !result.traces.isEmpty {
            var updated = document
            updated.pcbTraces += result.traces
            updated.pcbVias += result.vias
            apply(updated)
        }
        let left = result.unrouted.count
        boardResults = left == 0
            ? .message("Routed \(result.routedCount) connection\(result.routedCount == 1 ? "" : "s")")
            : .message("\(left) connection\(left == 1 ? "" : "s") could not be routed")
    }

    /// Builds the circuit on a breadboard, organised, as one undo step.
    /// Returns whether the breadboard layout changed.
    @discardableResult
    func layOutOnBreadboard() -> Bool {
        do {
            let current = drawnDocument(in: .breadboard)
            let result = try BreadboardAutoLayout.layOut(current)
            guard result.document != current else {
                showNotice("The circuit is already laid out")
                return false
            }
            haptic(.place)
            edit(in: .breadboard) { $0 = result.document }
            selection.clear()
            show(.breadboard)
            if !result.partsBesideBoard.isEmpty {
                showNotice("Beside the board: \(result.partsBesideBoard.joined(separator: ", "))")
            }
            return true
        } catch {
            showNotice(error.localizedDescription)
            return false
        }
    }

    /// A short message over the canvas that clears itself.
    private func showNotice(_ message: String) {
        notice = message
        UIAccessibility.post(notification: .announcement, argument: message)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if self?.notice == message { self?.notice = nil }
        }
    }

    func arrangeBoardParts() {
        var updated = document
        guard PCBSyncEngine.arrangeParts(document: &updated) else {
            boardResults = .message("There are no parts to arrange")
            return
        }
        apply(updated)
    }

    func fitBoardOutline() {
        var updated = document
        guard PCBSyncEngine.fitBoard(document: &updated) else {
            boardResults = .message(document.pcbBoards.count == 1 ? "The board already fits" : "Fitting needs a single board")
            return
        }
        apply(updated)
    }

    /// Selects the part a problem is on and marks its place.
    func showProblem(_ problem: PCBProblem) {
        boardMarker = problem.position
        selection = problem.componentID.map { CanvasSelection(componentIDs: [$0]) } ?? CanvasSelection()
    }

    var title: String { file.fileURL.deletingPathExtension().lastPathComponent }

    func close() {
        detach()
        file.close(completionHandler: nil)
    }

    /// Stops sync and flushes pending edits without closing the `UIDocument` (used when
    /// `UIDocumentViewController` owns the document lifecycle).
    func detach() {
        commitUndoGroup()
        // Nothing may bring a closed workspace's connection back: it would count as a second
        // device to everyone else.
        isDetached = true
        observers.removeAll()
        sync.stop()
        autoRouteTask?.cancel()
        stopClock()
        file.onReload = nil
        file.onStateChange = nil
        if file.hasUnsavedChanges {
            file.autosave(completionHandler: nil)
        }
    }

    /// Stops the network and the clock in the background.
    func setActive(_ active: Bool) {
        isActive = active
        updateSync()
        if !active, file.hasUnsavedChanges { file.autosave(completionHandler: nil) }
        updateClock()
        redraw.send()
    }

    private func updateSync() {
        let shouldRun = isActive && !isDetached && !sync.isPaused && settings.liveLANSync
        if shouldRun, !sync.isRunning { sync.start(document) }
        if !shouldRun, sync.isRunning { sync.stop() }
    }

    var isSharing: Bool { settings.liveLANSync && !sync.isPaused }

    func setSharing(_ on: Bool) {
        sync.isPaused = !on
        if on { settings.liveLANSync = true }
        updateSync()
    }

    // MARK: - Options

    var displayOptions: CanvasDisplayOptions {
        var options = CanvasDisplayOptions()
        options.showGrid = settings.gridStyle != .hidden
        options.gridStyle = settings.gridStyle
        options.gridOpacity = settings.gridOpacity
        options.majorGridInterval = settings.majorGridInterval
        options.showCurrentFlow = settings.showCurrentFlow
        options.showVoltageColors = settings.showVoltageColors
        options.showPinLabels = settings.showPinLabels
        options.showReferenceDesignators = settings.showReferenceDesignators
        options.showComponentValues = settings.showComponentValues
        options.wireColor = settings.wireColor
        options.wireRoutingStyle = settings.wireRoutingStyle
        options.wireThickness = settings.wireThickness
        options.routingMode = settings.wireRoutingMode
        options.wireAppearance = settings.wireAppearance
        options.currentDirection = settings.currentDirection
        options.currentDotSpeed = settings.currentFlowSpeed
        options.themePreset = settings.themePreset
        options.renderStyle = settings.renderStyle
        options.isSimulating = isSimulating
        return options
    }

    // MARK: - Views

    private var schematicSheet: SchematicSheet {
        if let schematicGesture { return schematicGesture }
        if let schematicCache, schematicCache.source == document { return schematicCache }
        let sheet = schematicCache?.updated(to: document) ?? SchematicSheet(document)
        schematicCache = sheet
        return sheet
    }

    /// The view that keys, menus and buttons act on.
    var editingMode: CanvasViewMode { focusedMode ?? primaryView.circuitMode ?? .breadboard }

    /// The circuit as a view of `mode` draws it.
    func drawnDocument(in mode: CanvasViewMode) -> CircuitDocument {
        mode == .schematic ? schematicPreview ?? schematicSheet.document : document
    }

    func drawnSnapshot(in mode: CanvasViewMode) -> SimulationSnapshot {
        mode == .schematic ? schematicSheet.snapshot(snapshot) : snapshot
    }

    /// Where a stored probe or meter lead shows in a view of `mode`.
    func drawnEndpoint(_ endpoint: PinEndpoint, in mode: CanvasViewMode) -> PinEndpoint? {
        mode == .schematic ? schematicSheet.viewEndpoint(endpoint) : endpoint
    }

    /// Stores `updated`, a changed copy of `drawnDocument(in:)`.
    private func applyDrawn(_ updated: CircuitDocument, in mode: CanvasViewMode, recordUndo: Bool) {
        guard mode == .schematic else {
            apply(updated, recordUndo: recordUndo)
            return
        }
        let sheet = schematicSheet
        if schematicGesture != nil { schematicPreview = updated }
        guard updated != sheet.document else {
            // Dragged back to where it started.
            if schematicGesture != nil { apply(sheet.source, recordUndo: recordUndo) }
            return
        }
        apply(sheet.merging(updated).document, recordUndo: recordUndo)
    }

    // MARK: - Document

    private func changed() {
        canUndo = history.canUndo || pendingUndo.map { $0 != document } ?? false
        canRedo = history.canRedo
        pruneSelection()
        if !isSimulating || isPaused { refreshReadings() }
        redraw.send()
    }

    private func save(restoring: Bool = false) {
        file.circuit = document
        file.updateChangeCount(.done)
        sync.documentDidChange(document, restoring: restoring)
    }

    func apply(_ updated: CircuitDocument, recordUndo: Bool = true) {
        var updated = updated
        if updated.id == nil { updated.id = document.id }
        guard updated != document else { return }
        if let schematicCache { updated = schematicCache.pinning(updated) }
        if recordUndo {
            commitUndoGroup()
            history.recordSnapshot(document)
        } else if pendingUndo == nil {
            pendingUndo = document
        }
        document = updated
        save()
        changed()
    }

    func beginUndoGroup(in mode: CanvasViewMode? = nil) {
        commitUndoGroup()
        feltMoveDelta = .zero
        pendingUndo = document
        if mode == .schematic { schematicGesture = schematicSheet }
    }

    func commitUndoGroup() {
        if let pendingUndo, pendingUndo != document { history.recordSnapshot(pendingUndo) }
        pendingUndo = nil
        schematicGesture = nil
        schematicPreview = nil
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    func undo() {
        commitUndoGroup()
        guard let previous = history.undo(current: document) else { return }
        document = previous
        save(restoring: true)
        changed()
    }

    func redo() {
        commitUndoGroup()
        guard let next = history.redo(current: document) else { return }
        document = next
        save(restoring: true)
        changed()
    }

    /// The file changed underneath, for example through iCloud Drive.
    private func fileReloaded(_ loaded: CircuitDocument) {
        // iCloud can lag behind a live peer, so while one is connected the open circuit wins.
        guard sync.devices.isEmpty else {
            file.circuit = document
            file.updateChangeCount(.done)
            return
        }
        applyRemote(loaded, isNormalization: false)
    }

    /// Replays another device's edits onto the undo history, so Undo only reverts what was done here.
    private func applyRemote(_ merged: CircuitDocument, isNormalization: Bool) {
        let before = document
        var merged = merged
        if merged.id == nil { merged.id = before.id }
        guard merged != before else { return }
        if !isNormalization {
            pendingUndo = pendingUndo?.rebasing(from: before, to: merged)
            history.rewrite(current: merged) { $0.rebasing(from: before, to: merged) }
        }
        document = merged
        file.circuit = merged
        file.updateChangeCount(.done)
        sync.documentDidChange(merged)
        changed()
    }

    private func pruneSelection() {
        var pruned = selection
        pruned.componentIDs.formIntersection(document.components.map(\.id))
        pruned.breadboardIDs.formIntersection(document.breadboards.map(\.id))
        pruned.wireIDs.formIntersection(document.wires.map(\.id) + (schematicCache?.wireNets.keys.map { $0 } ?? []))
        pruned.labelIDs.formIntersection(document.labels.map(\.id))
        pruned.netLabelIDs.formIntersection(document.netLabels.map(\.id) + (schematicCache?.labelPins.keys.map { $0 } ?? []))
        if pruned != selection { selection = pruned }
    }

    // MARK: - Editing

    /// Edits the document as a view draws it, then stores the result.
    func edit(in mode: CanvasViewMode, recordUndo: Bool = true, _ change: (inout CircuitDocument) -> Void) {
        let shown = drawnDocument(in: mode)
        var updated = shown
        change(&updated)
        guard updated != shown else { return }
        applyDrawn(updated, in: mode, recordUndo: recordUndo)
    }

    func place(_ placement: Placement, at position: GridPoint, in mode: CanvasViewMode) {
        haptic(.place)
        var placed: CanvasSelection?
        edit(in: mode) { updated in
            switch placement {
            case .component(let typeID):
                guard let descriptor = updated.descriptor(for: typeID) else { return }
                let instance = ComponentInstance(
                    typeID: typeID,
                    label: updated.nextLabel(forPrefix: descriptor.shortPrefix),
                    position: Self.origin(of: descriptor, centredOn: position),
                    properties: descriptor.defaultPropertyMap
                )
                updated.components.append(instance)
                placed = CanvasSelection(componentIDs: [instance.id])
            case .savedPart(let part):
                updated = part.installingDefinitions(in: updated)
                guard let descriptor = updated.descriptor(for: part.typeID) else { return }
                let instance = part.instance(
                    label: updated.nextLabel(forPrefix: descriptor.shortPrefix),
                    position: Self.origin(of: descriptor, centredOn: position)
                )
                updated.components.append(instance)
                placed = CanvasSelection(componentIDs: [instance.id])
            case .breadboard(let kind):
                let board = BreadboardInstance(
                    kind: kind,
                    label: updated.nextBreadboardLabel(),
                    position: GridPoint(x: position.x - kind.spec.gridSize.width / 2,
                                        y: position.y - kind.spec.gridSize.height / 2),
                    colorTheme: settings.breadboardFinish
                )
                updated.breadboards.append(board)
                placed = CanvasSelection(breadboardIDs: [board.id])
            }
        }
        if let placed { selection = placed }
        self.placement = nil
    }

    private static func origin(of descriptor: ComponentDescriptor, centredOn point: GridPoint) -> GridPoint {
        GridPoint(x: point.x - descriptor.bodySize.width / 2, y: point.y - descriptor.bodySize.height / 2)
    }

    /// Keeps a part on the board, with its settings, to place again in any circuit.
    func savePart(componentID: UUID) {
        guard let component = document.component(id: componentID),
              let descriptor = document.descriptor(for: component.typeID) else { return }
        let value = descriptor.valueText(for: component)
        let name = value.isEmpty ? descriptor.displayName : "\(descriptor.displayName) \(value)"
        savedParts.add(SavedPart(name: name, component: component, in: document))
    }

    /// Picked from the outline: selects it and brings it into view.
    func select(_ target: CircuitOutline.Target) {
        selection = switch target {
        case .breadboard(let id): CanvasSelection(breadboardIDs: [id])
        case .component(let id): CanvasSelection(componentIDs: [id])
        case .label(let id): CanvasSelection(labelIDs: [id])
        case .netLabel(let id): CanvasSelection(netLabelIDs: [id])
        }
        reveal.send(target.id)
    }

    /// Picked from Connections: selects the wires of the net.
    func select(net: ElectricalNet) {
        selection = CanvasSelection(wireIDs: net.wireIDs)
        if let first = net.wireIDs.first { reveal.send(first) }
    }

    /// The electrical nets, with live voltages while simulating.
    var nets: [ElectricalNet] {
        let found = CircuitSimulator.electricalNets(document: document)
        return isSimulating ? CircuitSimulator.applyingVoltages(to: found, snapshot: snapshot) : found
    }

    func addWire(from start: PinEndpoint, to end: PinEndpoint, in mode: CanvasViewMode) {
        warnIfShorting(from: start, to: end)
        let options = displayOptions
        edit(in: mode) { updated in
            guard start != end,
                  !updated.wires.contains(where: {
                      ($0.start == start && $0.end == end) || ($0.start == end && $0.end == start)
                  }) else { return }
            var waypoints: [GridPoint] = []
            // The schematic routes its own wires.
            if mode != .schematic, options.routingMode == .autoRoute,
               let a = updated.worldPosition(for: start), let b = updated.worldPosition(for: end) {
                waypoints = updated.newWireWaypoints(from: a, to: b, through: [], mode: .autoRoute, style: .orthogonal)
            }
            haptic(.connect)
            updated.wires.append(Wire(
                start: start, end: end, color: settings.wireColor,
                routingStyle: options.effectiveWireStyle, waypoints: waypoints, label: ""
            ))
        }
    }

    /// Moves the selection `delta` squares from where `original` had it. It works on the current
    /// document, so edits arriving from another device survive the move.
    /// Returns what the move felt like, if it reached a new square.
    @discardableResult
    func moveSelection(from original: CircuitDocument, by delta: GridPoint, in mode: CanvasViewMode) -> HapticEvent? {
        var componentIDs = selection.componentIDs
        // Parts plugged into a moving board ride along.
        for board in original.breadboards where selection.breadboardIDs.contains(board.id) {
            for component in original.components {
                guard let descriptor = original.descriptor(for: component.typeID) else { continue }
                let isPlugged = descriptor.pins.contains {
                    board.hole(atWorldPoint: component.worldPosition(for: $0)) != nil
                }
                if isPlugged { componentIDs.insert(component.id) }
            }
        }
        edit(in: mode, recordUndo: false) { updated in
            for item in original.breadboards where selection.breadboardIDs.contains(item.id) {
                if let index = updated.breadboards.firstIndex(where: { $0.id == item.id }) {
                    updated.breadboards[index].position = item.position + delta
                }
            }
            for item in original.components where componentIDs.contains(item.id) {
                if let index = updated.components.firstIndex(where: { $0.id == item.id }) {
                    updated.components[index].position = item.position + delta
                }
            }
            // Jumpers plugged into a moving leg's row go with it.
            // Only restore endpoints belonging to the active drag's following set so concurrent
            // Live Share edits on unrelated wires survive, and skip on schematic views.
            if mode != .schematic {
                let followingEnds = Set(
                    original.followingWireEnds(
                        movingComponents: componentIDs,
                        movingBoards: selection.breadboardIDs
                    ).keys
                )
                if !followingEnds.isEmpty {
                    let originalEnds = Dictionary(
                        original.wires.map { ($0.id, $0) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    for index in updated.wires.indices {
                        let wireID = updated.wires[index].id
                        guard let wire = originalEnds[wireID] else { continue }
                        if followingEnds.contains(FollowingWireEnd(wireID: wireID, isStart: true)) {
                            updated.wires[index].start = wire.start
                        }
                        if followingEnds.contains(FollowingWireEnd(wireID: wireID, isStart: false)) {
                            updated.wires[index].end = wire.end
                        }
                    }
                    updated.carryWireEnds(
                        from: original,
                        movingComponents: componentIDs,
                        movingBoards: selection.breadboardIDs
                    )
                }
            }
            for item in original.labels where selection.labelIDs.contains(item.id) {
                if let index = updated.labels.firstIndex(where: { $0.id == item.id }) {
                    updated.labels[index].position = item.position + delta
                }
            }
            for item in original.netLabels where selection.netLabelIDs.contains(item.id) {
                if let index = updated.netLabels.firstIndex(where: { $0.id == item.id }) {
                    updated.netLabels[index].position = item.position + delta
                }
            }
        }
        guard delta != feltMoveDelta else { return nil }
        // At the start of a move, what already lines up is not news.
        if feltMoveDelta == .zero {
            feltAlignments = PartAlignment.lines(moving: componentIDs, in: original)
        }
        feltMoveDelta = delta
        let alignments = PartAlignment.lines(moving: componentIDs, in: drawnDocument(in: mode))
        let event: HapticEvent = alignments.subtracting(feltAlignments).isEmpty ? .gridStep : .align
        haptic(event)
        feltAlignments = alignments
        return event
    }

    /// Moves the selection by whole grid squares, as one undo step.
    func nudgeSelection(dx: Int, dy: Int) {
        guard canEdit, !selection.isEmpty else { return }
        let mode = editingMode
        beginUndoGroup(in: mode)
        let original = drawnDocument(in: mode)
        moveSelection(from: original, by: GridPoint(x: dx, y: dy), in: mode)
        commitUndoGroup()
    }

    func haptic(_ event: HapticEvent) {
        guard settings.hapticFeedback else { return }
        Haptics.play(event)
    }

    /// A wire from one leg of a two-leg part to the other leaves the part doing nothing.
    private func warnIfShorting(from start: PinEndpoint, to end: PinEndpoint) {
        guard case .componentPin(let first, let firstPin) = start,
              case .componentPin(let second, let secondPin) = end,
              first == second, firstPin != secondPin,
              let component = document.component(id: first),
              document.descriptor(for: component.typeID)?.pins.count == 2 else { return }
        let message = "\(component.label) is shorted: the wire joins both of its pins."
        showNotice(message)
    }

    func rotateSelection() {
        haptic(.rotate)
        edit(in: editingMode) { updated in
            for index in updated.components.indices where selection.componentIDs.contains(updated.components[index].id) {
                updated.components[index].rotation = updated.components[index].rotation.nextClockwise
            }
        }
    }

    func flipSelection() {
        haptic(.rotate)
        edit(in: editingMode) { updated in
            for index in updated.components.indices where selection.componentIDs.contains(updated.components[index].id) {
                updated.components[index].toggleMirror(screenHorizontal: true)
            }
        }
    }

    func selectAll() {
        guard canEdit else { return }
        selection = CanvasSelection(
            componentIDs: Set(document.components.map(\.id)),
            breadboardIDs: Set(document.breadboards.map(\.id)),
            wireIDs: Set(document.wires.map(\.id)),
            labelIDs: Set(document.labels.map(\.id)),
            netLabelIDs: Set(document.netLabels.map(\.id))
        )
    }

    /// What can be copied: everything but loose wires, which mean nothing away from their ends.
    var canDuplicate: Bool {
        !selection.componentIDs.isEmpty || !selection.breadboardIDs.isEmpty
            || !selection.labelIDs.isEmpty || !selection.netLabelIDs.isEmpty
    }

    /// Copies the selection, with the wires between its parts, and selects the copy.
    func duplicateSelection() {
        guard canEdit, canDuplicate else { return }
        haptic(.place)
        var copied = CanvasSelection()
        edit(in: editingMode) { 
            copied = $0.insert(CircuitFragment(of: selection, in: $0), offset: GridPoint(x: 3, y: 3))
         }
        selection = copied
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        haptic(.delete)
        let doomed = selection
        selection.clear()
        edit(in: editingMode) { updated in
            updated.removeWires(ids: doomed.wireIDs)
            updated.removeComponents(ids: doomed.componentIDs)
            updated.removeBreadboards(ids: doomed.breadboardIDs)
            updated.removeLabels(ids: doomed.labelIDs)
            updated.removeNetLabels(ids: doomed.netLabelIDs)
        }
    }

    func applyBreadboardFinish() {
        var updated = document
        for index in updated.breadboards.indices { updated.breadboards[index].colorTheme = settings.breadboardFinish }
        apply(updated)
    }

    func setProperty(_ value: PropertyValue, key: String, of id: UUID, recordUndo: Bool = true) {
        var updated = document
        guard let index = updated.components.firstIndex(where: { $0.id == id }) else { return }
        updated.components[index].properties[key] = value
        apply(updated, recordUndo: recordUndo)
    }

    /// Returns whether the part had something to toggle.
    @discardableResult
    func toggle(componentID: UUID, pinID: String?) -> Bool {
        guard let component = document.component(id: componentID),
              let change = component.interactiveToggle(
                  pinID: pinID, descriptor: document.descriptor(for: component.typeID)
              ) else { return false }
        if component.typeID == "fuse" { resetEngine() }
        setProperty(change.value, key: change.key, of: componentID)
        return true
    }

    // MARK: - Simulation

    /// Choosing Simulate only switches mode; playing is a separate press.
    func setSimulating(_ simulating: Bool) {
        guard simulating != isSimulating else { return }
        if !simulating { return stop() }
        if primaryView == .pcb { boardView = nil }
        if splitView == .pcb { splitView = nil }
        placement = nil
        isSimulating = true
        isWiring = false
        isPaused = true
        resetEngine()
        refreshReadings()
        redraw.send()
    }

    func play() {
        if !isSimulating { setSimulating(true) }
        isPaused = false
        updateClock()
        redraw.send()
    }

    func pause() {
        isPaused = true
        updateClock()
        redraw.send()
    }

    func stop() {
        isSimulating = false
        isPaused = false
        updateClock()
        resetEngine()
        refreshReadings()
        redraw.send()
    }

    func step() {
        if !isSimulating { setSimulating(true) }
        pause()
        advance(by: stepDuration)
        readingsRevision &+= 1
        redraw.send()
    }

    func reset() {
        resetEngine()
        refreshReadings()
        redraw.send()
    }

    var needsFrames: Bool { isActive && isSimulating && !isPaused }

    private var stepDuration: Double { max(0.05, min(10, simulationSpeed)) / 60 }

    private func updateClock() {
        guard needsFrames else { return stopClock() }
        guard clock == nil else { return }
        let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.frame))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        clock = link
        lastFrame = 0
    }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
    }

    fileprivate func frame(_ link: CADisplayLink) {
        let elapsed = lastFrame == 0 ? link.duration : link.timestamp - lastFrame
        lastFrame = link.timestamp
        tick(elapsed: min(elapsed, 0.1))
        redraw.send()
    }

    /// Advances in fixed 1/60 s steps, whatever rate the screen refreshes at.
    func tick(elapsed: Double) {
        guard needsFrames else { return }
        animationPhase += elapsed
        accumulator = min(accumulator + elapsed, 4.0 / 60)
        while accumulator >= 1.0 / 60 {
            accumulator -= 1.0 / 60
            advance(by: stepDuration)
        }
        sinceReadings += elapsed
        if sinceReadings >= 0.1 {
            sinceReadings = 0
            readingsRevision &+= 1
        }
    }

    private func advance(by dt: Double) {
        snapshot = simulator.step(document: document, dt: dt)
        recorder.record(snapshot, document: document)
    }

    private func resetEngine() {
        simulator.reset()
        recorder.clearSamples()
        accumulator = 0
    }

    private func refreshReadings() {
        if isSimulating {
            advance(by: 1.0 / 60)
        } else {
            snapshot = simulator.solveDC(document: document)
            // Stopped probes show the current DC value, not a trace of past edits.
            recorder.clearSamples()
            recorder.record(snapshot, document: document)
        }
        readingsRevision &+= 1
    }

    // MARK: - Probes

    /// Where to mark each probe, following the part it is on.
    /// Where to mark each probe in a view of `mode`, following the part it is on.
    func probePoints(in mode: CanvasViewMode) -> [CGPoint] {
        let drawn = drawnDocument(in: mode)
        let sheet = mode == .schematic ? schematicSheet : nil
        return recorder.channels.compactMap {
            CircuitScene.anchor(of: sheet?.drawnQuantity($0.quantity) ?? $0.quantity, in: drawn)
        }
    }

    /// A probe placed on a view, in that view's own terms.
    func probe(_ quantity: ProbeQuantity, drawnIn mode: CanvasViewMode) {
        probe(mode == .schematic ? schematicSheet.storedQuantity(quantity) : quantity)
    }

    /// A meter lead placed on a view.
    func placeMeterProbe(on endpoint: PinEndpoint, drawnIn mode: CanvasViewMode) {
        let stored = mode == .schematic ? schematicSheet.storedEndpoint(endpoint) : endpoint
        if let stored { placeMeterProbe(on: stored) }
    }

    func probe(_ quantity: ProbeQuantity) {
        // A small window reads one thing at a time.
        if recorder.channels.count >= ProbeRecorder.colorNames.count { recorder.removeAll() }
        recorder.add(quantity, document: document)
        recorder.record(snapshot, document: document)
        showsProbe = true
        readingsRevision &+= 1
        redraw.send()
    }

    /// Puts the armed multimeter lead on `endpoint`, then arms the other one if it is free.
    func placeMeterProbe(on endpoint: PinEndpoint) {
        switch multimeter.placementMode {
        case .placingRed:
            multimeter.redEndpoint = endpoint
            multimeter.placementMode = multimeter.blackEndpoint == nil ? .placingBlack : .none
        case .placingBlack:
            multimeter.blackEndpoint = endpoint
            multimeter.placementMode = multimeter.redEndpoint == nil ? .placingRed : .none
        case .none:
            return
        }
        redraw.send()
    }

    func removeProbe(_ id: UUID) {
        recorder.remove(id: id)
        readingsRevision &+= 1
        redraw.send()
    }
}

/// `CADisplayLink` retains its target, so it holds this instead of the model.
@MainActor
private final class DisplayLinkProxy: NSObject {
    weak var model: EditorModel?
    init(_ model: EditorModel) { self.model = model }

    @objc func frame(_ link: CADisplayLink) {
        if let model { model.frame(link) } else { link.invalidate() }
    }
}
