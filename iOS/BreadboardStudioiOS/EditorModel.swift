import CircuitCanvas
import CircuitCore
import CircuitEngine
import CircuitSync
import Combine
import UIKit

enum Placement: Equatable {
    case component(typeID: String)
    case breadboard(BreadboardKind)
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
        didSet { if oldValue != tool { previousTool = oldValue } }
    }
    @Published var placement: Placement?
    /// Set from the window size. A view-only window never changes the circuit except through
    /// its switches and knobs.
    @Published var canEdit = false {
        didSet { if !canEdit { placement = nil; selection.clear(); tool = .select } }
    }
    @Published private(set) var isSimulating = false
    @Published private(set) var isPaused = false
    @Published var showsProbe = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// Bumped a few times a second while simulating, so readouts refresh without following every frame.
    @Published private(set) var readingsRevision = 0

    private(set) var snapshot: SimulationSnapshot = .empty
    private(set) var recorder = ProbeRecorder()
    private(set) var previousTool: CanvasTool = .select
    private(set) var animationPhase: Double = 0
    /// Lets the canvas redraw and re-arm its display link.
    var onChange: (() -> Void)?

    private let simulator = CircuitSimulator()
    private let history = CircuitHistory()
    private var pendingUndo: CircuitDocument?
    private var accumulator = 0.0
    private var sinceReadings = 0.0
    private var observers: Set<AnyCancellable> = []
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
                self?.onChange?()
            }
            .store(in: &observers)
        sync.onRevert = { [weak self] lastGood in self?.apply(lastGood) }
        if let joined { sync.adopt(joined) }
        refreshReadings()
        updateSync()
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
        onChange?()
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

    private var isSchematic: Bool { settings.renderStyle == .schematic }

    private var schematicSheet: SchematicSheet {
        if let schematicGesture { return schematicGesture }
        if let schematicCache, schematicCache.source == document { return schematicCache }
        let sheet = schematicCache?.updated(to: document) ?? SchematicSheet(document)
        schematicCache = sheet
        return sheet
    }

    /// The circuit as the canvas draws it.
    var drawnDocument: CircuitDocument {
        isSchematic ? schematicPreview ?? schematicSheet.document : document
    }

    var drawnSnapshot: SimulationSnapshot {
        isSchematic ? schematicSheet.snapshot(snapshot) : snapshot
    }

    /// Stores `updated`, a changed copy of `drawnDocument`.
    func applyDrawn(_ updated: CircuitDocument, recordUndo: Bool = true) {
        guard isSchematic else {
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
        onChange?()
    }

    private func save() {
        file.circuit = document
        file.updateChangeCount(.done)
        sync.documentDidChange(document)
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

    func beginUndoGroup() {
        commitUndoGroup()
        pendingUndo = document
        if isSchematic { schematicGesture = schematicSheet }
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
        save()
        changed()
    }

    func redo() {
        commitUndoGroup()
        guard let next = history.redo(current: document) else { return }
        document = next
        save()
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

    func place(_ placement: Placement, at position: GridPoint) {
        switch placement {
        case .component(let typeID):
            var updated = drawnDocument
            guard let descriptor = document.descriptor(for: typeID) else { return }
            let instance = ComponentInstance(
                typeID: typeID,
                label: document.nextLabel(forPrefix: descriptor.shortPrefix),
                position: GridPoint(x: position.x - descriptor.bodySize.width / 2,
                                    y: position.y - descriptor.bodySize.height / 2),
                properties: descriptor.defaultPropertyMap
            )
            updated.components.append(instance)
            applyDrawn(updated)
            selection = CanvasSelection(componentIDs: [instance.id])
        case .breadboard(let kind):
            var updated = document
            let board = BreadboardInstance(
                kind: kind,
                label: document.nextBreadboardLabel(),
                position: GridPoint(x: position.x - kind.spec.gridSize.width / 2,
                                    y: position.y - kind.spec.gridSize.height / 2),
                colorTheme: settings.breadboardFinish
            )
            updated.breadboards.append(board)
            apply(updated)
            selection = CanvasSelection(breadboardIDs: [board.id])
        }
        self.placement = nil
    }

    func addWire(from start: PinEndpoint, to end: PinEndpoint) {
        var updated = drawnDocument
        guard start != end,
              !updated.wires.contains(where: {
                  ($0.start == start && $0.end == end) || ($0.start == end && $0.end == start)
              }) else { return }
        let options = displayOptions
        var waypoints: [GridPoint] = []
        // The schematic routes its own wires.
        if !isSchematic, options.routingMode == .autoRoute,
           let a = updated.worldPosition(for: start), let b = updated.worldPosition(for: end) {
            waypoints = updated.newWireWaypoints(from: a, to: b, through: [], mode: .autoRoute, style: .orthogonal)
        }
        updated.wires.append(Wire(
            start: start, end: end, color: settings.wireColor,
            routingStyle: options.effectiveWireStyle, waypoints: waypoints, label: ""
        ))
        applyDrawn(updated)
    }

    func rotateSelection() {
        var updated = drawnDocument
        for index in updated.components.indices where selection.componentIDs.contains(updated.components[index].id) {
            updated.components[index].rotation = updated.components[index].rotation.nextClockwise
        }
        applyDrawn(updated)
    }

    func flipSelection() {
        var updated = drawnDocument
        for index in updated.components.indices where selection.componentIDs.contains(updated.components[index].id) {
            updated.components[index].toggleMirror(screenHorizontal: true)
        }
        applyDrawn(updated)
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        var updated = drawnDocument
        updated.removeWires(ids: selection.wireIDs)
        updated.removeComponents(ids: selection.componentIDs)
        updated.removeBreadboards(ids: selection.breadboardIDs)
        updated.removeLabels(ids: selection.labelIDs)
        updated.removeNetLabels(ids: selection.netLabelIDs)
        selection.clear()
        applyDrawn(updated)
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

    func play() {
        if !isSimulating {
            isSimulating = true
            resetEngine()
        }
        isPaused = false
        refreshReadings()
        onChange?()
    }

    func pause() {
        isPaused = true
        onChange?()
    }

    func stop() {
        isSimulating = false
        isPaused = false
        resetEngine()
        refreshReadings()
        onChange?()
    }

    func step() {
        if !isSimulating { play() }
        isPaused = true
        advance(by: stepDuration)
        readingsRevision &+= 1
        onChange?()
    }

    func reset() {
        resetEngine()
        refreshReadings()
        onChange?()
    }

    var needsFrames: Bool { isActive && isSimulating && !isPaused }

    private var stepDuration: Double { max(0.05, min(10, settings.defaultSimulationSpeed)) / 60 }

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
    var probePoints: [CGPoint] {
        let drawn = drawnDocument
        let sheet = isSchematic ? schematicSheet : nil
        return recorder.channels.compactMap {
            CircuitScene.anchor(of: sheet?.drawnQuantity($0.quantity) ?? $0.quantity, in: drawn)
        }
    }

    /// A probe placed on the canvas, in the canvas's own terms.
    func probeDrawn(_ quantity: ProbeQuantity) {
        probe(isSchematic ? schematicSheet.storedQuantity(quantity) : quantity)
    }

    func probe(_ quantity: ProbeQuantity) {
        // A small window reads one thing at a time.
        if !canEdit || recorder.channels.count >= ProbeRecorder.colorNames.count { recorder.removeAll() }
        recorder.add(quantity, document: document)
        recorder.record(snapshot, document: document)
        showsProbe = true
        readingsRevision &+= 1
        onChange?()
    }

    func removeProbe(_ id: UUID) {
        recorder.remove(id: id)
        if recorder.channels.isEmpty { showsProbe = false }
        readingsRevision &+= 1
        onChange?()
    }
}
