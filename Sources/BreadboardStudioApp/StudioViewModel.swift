import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine
import Combine
import Foundation
import UniformTypeIdentifiers

public enum DrawerTab: String, CaseIterable, Identifiable {
    case oscilloscope = "Oscilloscope"
    case diagnostics = "Diagnostics"

    public var id: String { rawValue }
}

private struct ClipboardPayload {
    var components: [ComponentInstance]
    var breadboards: [BreadboardInstance]
    var wires: [Wire]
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

    @Published public var document: CircuitDocument
    @Published public var selection = CanvasSelection()
    @Published public var tool: CanvasTool = .select
    @Published public var displayOptions = CanvasDisplayOptions()
    /// `false` is Edit mode: no timers run and the canvas is completely still.
    @Published public private(set) var isSimulating: Bool = false
    /// Simulate mode with the solver temporarily held.
    @Published public private(set) var isPaused: Bool = false {
        didSet { updateSimulationTimer() }
    }
    @Published public var simulationSpeed: Double = 1.0
    @Published public var currentFileURL: URL?
    @Published public var hasUnsavedChanges: Bool = false
    @Published public var hoveredStatus: String?
    /// Breadboard hole or grid cell under the cursor, e.g. "BB1 · E14".
    @Published public var cursorLocationText: String?
    @Published public var showOscilloscopeDrawer: Bool = false
    @Published public var drawerTab: DrawerTab = .oscilloscope
    @Published public var showTemplatesSheet: Bool = false
    @Published public var showCreateICSheet: Bool = false
    @Published public var showCommandPalette: Bool = false
    @Published public var showEngineeringSheet: Bool = false
    @Published public var engineeringTab: EngineeringTab = .bom
    @Published public var showMultimeter: Bool = false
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
    public let settings: StudioSettings
    private let simulator = CircuitSimulator()
    var analyzerController: CircuitAnalyzerWindowController?
    private var simulationTimer: Timer?
    private var settingsObserver: AnyCancellable?
    private var scopeHistory: [OscilloscopeSample] = []
    private var toastTask: Task<Void, Never>?
    private var clipboard: ClipboardPayload?
    weak var responderBeforePalette: NSResponder?
    private var pasteCount: Int = 0
    /// Document state from before an in-progress drag or slider edit, recorded on its first change.
    private var pendingUndoSnapshot: CircuitDocument?

    // MARK: - Init & Lifecycle

    public init(settings: StudioSettings? = nil, document: CircuitDocument? = nil) {
        let settings = settings ?? .shared
        self.settings = settings
        var initial = document ?? settings.startupCircuit.makeDocument()
        if document == nil {
            Self.applyFinish(settings.breadboardFinish, to: &initial)
        }
        self.document = initial
        self.simulationSpeed = settings.defaultSimulationSpeed
        applySettings()
        snapshot = checked(simulator.solveDC(document: initial))
        updateHistoryFlags()
        // `objectWillChange` fires before the value lands, so apply on the next run loop turn.
        settingsObserver = settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.settingsDidChange() }
            }
        if settings.defaultStartInSimulateMode {
            setSimulating(true, announce: false)
        }
    }

    deinit {
        simulationTimer?.invalidate()
        toastTask?.cancel()
    }

    // MARK: - Settings

    private var appliedSettings: CanvasDisplayOptions?
    private var appliedRate = 0
    private var appliedSpeed: Double?
    private var appliedWarnings = true

    /// The canvas options the settings currently describe.
    private func optionsFromSettings() -> CanvasDisplayOptions {
        var options = CanvasDisplayOptions()
        options.showGrid = settings.gridStyle != .hidden
        options.gridStyle = settings.gridStyle
        options.majorGridInterval = settings.majorGridInterval
        options.snapToGrid = settings.snapToGrid
        options.showCurrentFlow = settings.showCurrentFlow
        options.showVoltageColors = settings.showVoltageColors
        options.showPinLabels = settings.showPinLabels
        options.showReferenceDesignators = settings.showReferenceDesignators
        options.showComponentValues = settings.showComponentValues
        options.showHoverTooltips = settings.showHoverTooltips
        options.highlightConnectedNet = settings.highlightConnectedNet
        options.zoomSensitivity = settings.zoomSensitivity
        options.invertScrollZoom = settings.invertScrollZoom
        options.autoWireOnNodeClick = settings.autoWireOnNodeClick
        options.wireColor = settings.wireColor
        options.wireRoutingStyle = settings.wireRoutingStyle
        options.wireThickness = settings.wireThickness
        options.currentDotSpeed = settings.currentFlowSpeed
        options.appearanceOverride = settings.theme.canvasOverride
        options.accentHex = settings.accent.rawValue
        options.renderStyle = settings.renderStyle
        options.isSimulating = isSimulating
        options.showMiniMap = settings.showMiniMap
        options.showFullCrosshair = settings.showFullCrosshair
        return options
    }

    private func applySettings() {
        let options = optionsFromSettings()
        if options != appliedSettings {
            appliedSettings = options
            displayOptions = options
        }
        appliedWarnings = settings.showOvercurrentWarnings
        if appliedSpeed != settings.defaultSimulationSpeed {
            appliedSpeed = settings.defaultSimulationSpeed
            simulationSpeed = settings.defaultSimulationSpeed
        }
    }

    private func settingsDidChange() {
        let warningsChanged = appliedWarnings != settings.showOvercurrentWarnings
        applySettings()
        if appliedRate != settings.simulationRate {
            updateSimulationTimer()
        }
        if scopeHistory.count > settings.scopeHistoryDepth {
            scopeHistory.removeFirst(scopeHistory.count - settings.scopeHistoryDepth)
            snapshot.oscilloscopeHistory = scopeHistory
        }
        if warningsChanged {
            refreshReadings()
        }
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

    private static func applyFinish(_ finish: String, to document: inout CircuitDocument) {
        for index in document.breadboards.indices {
            document.breadboards[index].colorTheme = finish
        }
    }

    // MARK: - Simulation Loop

    private func updateSimulationTimer() {
        simulationTimer?.invalidate()
        simulationTimer = nil
        appliedRate = settings.simulationRate
        guard isSimulating, !isPaused else { return }
        let timer = Timer(timeInterval: 1.0 / Double(max(1, appliedRate)), repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.simulationTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        simulationTimer = timer
    }

    private var stepDuration: Double {
        (1.0 / Double(max(1, settings.simulationRate))) * max(0.05, min(10.0, simulationSpeed))
    }

    private func simulationTick() {
        guard isSimulating, !isPaused else { return }
        advance(by: stepDuration)
    }

    /// Steps the solver and keeps a scope buffer of the user's chosen depth, which may
    /// be longer or shorter than the engine's own.
    private func advance(by dt: Double) {
        var next = simulator.step(document: document, dt: dt)
        if let sample = next.oscilloscopeHistory.last, sample.time != scopeHistory.last?.time {
            scopeHistory.append(sample)
            if scopeHistory.count > settings.scopeHistoryDepth {
                scopeHistory.removeFirst(scopeHistory.count - settings.scopeHistoryDepth)
            }
        }
        next.oscilloscopeHistory = scopeHistory
        snapshot = checked(next)
    }

    /// Adds the electrical rules checker's findings to the solver's, then applies the warning setting.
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
        return filtered(result)
    }

    private func filtered(_ solved: SimulationSnapshot) -> SimulationSnapshot {
        guard !settings.showOvercurrentWarnings else { return solved }
        var result = solved
        for (id, var reading) in result.componentTelemetry where reading.isOvercurrent {
            reading.isOvercurrent = false
            result.componentTelemetry[id] = reading
        }
        // Matches the engine's overcurrent and burnout messages.
        result.diagnostics.removeAll { diagnostic in
            ["exceeds its", "very high current", "is blown.", "dissipates more than its"].contains { diagnostic.message.contains($0) }
        }
        return result
    }

    private func resetEngine() {
        simulator.reset()
        scopeHistory = []
    }

    /// Re-solves without advancing time (Edit mode) or takes one tiny step (Simulate mode).
    private func refreshReadings() {
        if isSimulating {
            advance(by: 1.0 / 60.0)
        } else {
            var solved = simulator.solveDC(document: document)
            solved.oscilloscopeHistory = scopeHistory
            snapshot = checked(solved)
        }
    }

    public func setSimulating(_ simulating: Bool, announce: Bool = true) {
        guard simulating != isSimulating else { return }
        isSimulating = simulating
        displayOptions.isSimulating = simulating
        appliedSettings?.isSimulating = simulating
        isPaused = false
        updateSimulationTimer()
        resetEngine()
        refreshReadings()
        if announce {
            showToast(simulating ? "Simulate mode" : "Edit mode")
        }
    }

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
        var solved = simulator.solveDC(document: document)
        solved.oscilloscopeHistory = scopeHistory
        snapshot = checked(solved)
    }

    // MARK: - Mutation Helpers & Undo/Redo

    /// Starts a continuous edit: every following `recordUndo: false` change undoes as one step.
    /// The snapshot is only pushed once something changes, so a plain click leaves history alone.
    public func beginUndoGroup() {
        pendingUndoSnapshot = document
    }

    public func applyDocumentChange(_ updated: CircuitDocument, recordUndo: Bool = true) {
        guard updated != document else { return }
        if recordUndo {
            history.recordSnapshot(document)
        } else if let pendingUndoSnapshot {
            history.recordSnapshot(pendingUndoSnapshot)
        }
        pendingUndoSnapshot = nil
        document = updated
        hasUnsavedChanges = true
        updateHistoryFlags()
        refreshSolverAfterEdit()
    }

    public func undo() {
        guard let previous = history.undo(current: document) else { return }
        pendingUndoSnapshot = nil
        document = previous
        pruneSelection()
        hasUnsavedChanges = true
        updateHistoryFlags()
        refreshSolverAfterEdit()
        showToast("Undo")
    }

    public func redo() {
        guard let next = history.redo(current: document) else { return }
        pendingUndoSnapshot = nil
        document = next
        pruneSelection()
        hasUnsavedChanges = true
        updateHistoryFlags()
        refreshSolverAfterEdit()
        showToast("Redo")
    }

    private func updateHistoryFlags() {
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    private func pruneSelection() {
        let validComps = Set(document.components.map(\.id))
        let validBoards = Set(document.breadboards.map(\.id))
        let validWires = Set(document.wires.map(\.id))
        selection.componentIDs.formIntersection(validComps)
        selection.breadboardIDs.formIntersection(validBoards)
        selection.wireIDs.formIntersection(validWires)
    }

    public var hasSelection: Bool { !selection.isEmpty }

    public var hasClipboard: Bool {
        guard let clipboard else { return false }
        return !clipboard.components.isEmpty || !clipboard.breadboards.isEmpty
    }

    // MARK: - Placement & Editing

    public func addComponent(typeID: String, at position: GridPoint? = nil) {
        guard let desc = document.descriptor(for: typeID) else { return }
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
        showToast("Added \(desc.displayName) (\(label))")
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
        showToast("Added \(desc.displayName) (\(label))")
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

    /// Grid-unit rectangle with exclusive upper bounds.
    private struct GridRect {
        var minX, minY, maxX, maxY: Int

        func intersects(_ other: GridRect) -> Bool {
            minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
        }

        func offset(by point: GridPoint) -> GridRect {
            GridRect(minX: minX + point.x, minY: minY + point.y, maxX: maxX + point.x, maxY: maxY + point.y)
        }
    }

    /// Bounds of a component relative to its position, padded so pins never touch a neighbour.
    private func localBounds(of descriptor: ComponentDescriptor, rotation: Rotation = .deg0) -> GridRect {
        let corners = [.zero, GridPoint(x: descriptor.bodySize.width, y: descriptor.bodySize.height)]
        let points = (corners + descriptor.pins.map(\.offset)).map { $0.rotated(by: rotation) }
        return GridRect(
            minX: (points.map(\.x).min() ?? 0) - 1,
            minY: (points.map(\.y).min() ?? 0) - 1,
            maxX: (points.map(\.x).max() ?? 0) + 2,
            maxY: (points.map(\.y).max() ?? 0) + 2
        )
    }

    private func localBounds(of size: GridSize) -> GridRect {
        GridRect(minX: 0, minY: 0, maxX: size.width + 1, maxY: size.height + 1)
    }

    /// First free position for an item with bounds `local`, filling rows below the existing content.
    private func freePlacementPoint(for local: GridRect) -> GridPoint {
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

    public func rotateSelected(clockwise: Bool = true) {
        guard !selection.componentIDs.isEmpty else { return }
        var updated = document
        for idx in updated.components.indices where selection.componentIDs.contains(updated.components[idx].id) {
            updated.components[idx].rotation = clockwise
                ? updated.components[idx].rotation.nextClockwise
                : updated.components[idx].rotation.nextCounterClockwise
        }
        applyDocumentChange(updated, recordUndo: true)
    }

    public func deleteSelected() {
        guard !selection.isEmpty, confirmBreadboardRemoval() else { return }
        var updated = document
        if !selection.wireIDs.isEmpty {
            updated.removeWires(ids: selection.wireIDs)
        }
        if !selection.componentIDs.isEmpty {
            updated.removeComponents(ids: selection.componentIDs)
        }
        if !selection.breadboardIDs.isEmpty {
            updated.removeBreadboards(ids: selection.breadboardIDs)
        }
        selection.clear()
        applyDocumentChange(updated, recordUndo: true)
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
        guard !selection.componentIDs.isEmpty || !selection.breadboardIDs.isEmpty else { return }
        let payload = buildPayloadFromSelection()
        insertPayload(payload, offset: GridPoint(x: 3, y: 3), toastPrefix: "Duplicated")
    }

    public func copySelected() {
        guard !selection.componentIDs.isEmpty || !selection.breadboardIDs.isEmpty else { return }
        clipboard = buildPayloadFromSelection()
        pasteCount = 0
        let count = (clipboard?.components.count ?? 0) + (clipboard?.breadboards.count ?? 0)
        showToast("Copied \(count) item\(count == 1 ? "" : "s")")
    }

    public func cutSelected() {
        guard !selection.componentIDs.isEmpty || !selection.breadboardIDs.isEmpty else { return }
        copySelected()
        deleteSelected()
    }

    public func pasteClipboard() {
        guard let clipboard else { return }
        pasteCount += 1
        let delta = pasteCount * 2
        insertPayload(clipboard, offset: GridPoint(x: delta, y: delta), toastPrefix: "Pasted")
    }

    public func selectAll() {
        selection = CanvasSelection(
            componentIDs: Set(document.components.map(\.id)),
            breadboardIDs: Set(document.breadboards.map(\.id)),
            wireIDs: Set(document.wires.map(\.id))
        )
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
        return ClipboardPayload(components: comps, breadboards: boards, wires: internalWires)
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
            updated.breadboards.append(BreadboardInstance(
                id: newID,
                kind: bb.kind,
                label: label,
                position: bb.position + offset,
                colorTheme: bb.colorTheme
            ))
            newBoardIDs.insert(newID)
        }

        for comp in payload.components {
            let newID = UUID()
            compMap[comp.id] = newID
            let prefix = updated.descriptor(for: comp.typeID)?.shortPrefix ?? "U"
            let label = updated.nextLabel(forPrefix: prefix)
            updated.components.append(ComponentInstance(
                id: newID,
                typeID: comp.typeID,
                label: label,
                position: comp.position + offset,
                rotation: comp.rotation,
                properties: comp.properties
            ))
            newCompIDs.insert(newID)
        }

        for wire in payload.wires {
            let newID = UUID()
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

        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(componentIDs: newCompIDs, breadboardIDs: newBoardIDs, wireIDs: newWireIDs)
        let total = newCompIDs.count + newBoardIDs.count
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
        replaceDocument(newDoc, url: nil)
        if template.id == "rc_charging" || template.id == "raspberry_pi_breadboard" {
            showOscilloscopeDrawer = true
            drawerTab = .oscilloscope
        }
        if settings.zoomToFitOnLoad { scheduleZoomToFit() }
        showToast("Loaded “\(template.title)”")
        return true
    }

    private func replaceDocument(_ newDocument: CircuitDocument, url: URL?) {
        pendingUndoSnapshot = nil
        document = newDocument
        currentFileURL = url
        hasUnsavedChanges = false
        selection.clear()
        clearProbes()
        history.clear()
        updateHistoryFlags()
        resetEngine()
        refreshReadings()
    }

    private func scheduleZoomToFit() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.zoomToFit()
        }
    }

    // MARK: - Viewport

    /// Window size and the width of canvas not covered by sidebars, reported by the content view.
    public var canvasSize: CGSize = .zero
    public var unobstructedCanvasSize: CGSize = .zero

    /// The canvas fills the window behind the glass panels, so after fitting to the full
    /// view, step out until the circuit also fits between them.
    public func zoomToFit() {
        canvasController.zoomToFit()
        let content = CircuitExporter.contentBounds(for: document).insetBy(dx: -56, dy: -56)
        guard content.width > 0, content.height > 0,
              unobstructedCanvasSize.width > 100, unobstructedCanvasSize.height > 100 else { return }
        func fit(_ size: CGSize) -> CGFloat {
            min(1.5, min(size.width / content.width, size.height / content.height))
        }
        let ratio = fit(canvasSize) / fit(unobstructedCanvasSize)
        guard ratio > 1.04 else { return }
        for _ in 0..<min(4, Int((log(ratio) / log(1.25)).rounded(.up))) {
            canvasController.zoomOut()
        }
    }

    // MARK: - Native File I/O & Export

    /// Offers to save unsaved work. Returns `false` if the pending action should be abandoned.
    public func confirmDiscardIfNeeded(actionTitle: String) -> Bool {
        guard hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(document.title)” before \(actionTitle)?"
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
            return true
        default:
            return false
        }
    }

    public func newDocument() {
        guard confirmDiscardIfNeeded(actionTitle: "creating a new circuit") else { return }
        var blank = TemplateLibrary.makeBlankBreadboard()
        Self.applyFinish(settings.breadboardFinish, to: &blank)
        replaceDocument(blank, url: nil)
        scheduleZoomToFit()
        showToast("New breadboard circuit")
    }

    public func openDocument() {
        let panel = NSOpenPanel()
        panel.title = "Open Circuit Document"
        panel.allowedContentTypes = [.breadboard, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        openDocument(at: url)
    }

    /// Loads a circuit file, e.g. one opened from Finder.
    public func openDocument(at url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let loaded = try CircuitDocument.decodeJSON(data)
            guard confirmDiscardIfNeeded(actionTitle: "opening another circuit") else { return }
            replaceDocument(loaded, url: url)
            scheduleZoomToFit()
            showToast("Opened \(url.lastPathComponent)")
        } catch {
            presentError(title: "Failed to Open Circuit", message: error.localizedDescription)
        }
    }

    public func saveDocument() {
        if let url = currentFileURL {
            writeDocument(to: url)
        } else {
            saveDocumentAs()
        }
    }

    public func saveDocumentAs() {
        let panel = NSSavePanel()
        panel.title = "Save Circuit Document"
        panel.allowedContentTypes = [.breadboard]
        panel.nameFieldStringValue = "\(sanitizedFilename(document.title)).breadboard"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        writeDocument(to: url)
    }

    private func writeDocument(to url: URL) {
        do {
            let data = try document.encodeJSON()
            try data.write(to: url, options: .atomic)
            currentFileURL = url
            hasUnsavedChanges = false
            showToast("Saved \(url.lastPathComponent)")
        } catch {
            presentError(title: "Failed to Save Circuit", message: error.localizedDescription)
        }
    }

    private var exportsDark: Bool {
        switch settings.theme {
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
        } catch {
            presentError(title: "\(kind) Export Failed", message: error.localizedDescription)
        }
    }

    public func exportPNG() {
        export("PNG", type: .png, fileName: "\(sanitizedFilename(document.title)).png") {
            CircuitExporter.exportPNG(
                document: document,
                snapshot: exportSnapshot,
                scale: CGFloat(settings.exportScale),
                isDarkMode: exportsDark,
                showGrid: exportGrid,
                showVoltageColors: exportVoltageColors,
                showPinLabels: displayOptions.showPinLabels
            )
        }
    }

    public func exportPDF() {
        export("PDF", type: .pdf, fileName: "\(sanitizedFilename(document.title)).pdf") {
            CircuitExporter.exportPDF(
                document: document,
                snapshot: exportSnapshot,
                isDarkMode: exportsDark,
                showGrid: exportGrid,
                showVoltageColors: exportVoltageColors,
                showPinLabels: displayOptions.showPinLabels
            )
        }
    }

    public func exportSVG() {
        export("SVG", type: .svg, fileName: "\(sanitizedFilename(document.title)).svg") {
            Data(CircuitExporter.exportSVG(
                document: document,
                snapshot: exportSnapshot,
                isDarkMode: exportsDark,
                showGrid: exportGrid,
                showVoltageColors: exportVoltageColors,
                showPinLabels: displayOptions.showPinLabels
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

    private func sanitizedFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Circuit" : cleaned
    }

    private func presentError(title: String, message: String) {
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
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
    }

    // MARK: - Canvas Callbacks

    public func makeCanvasCallbacks() -> CanvasInteractionCallbacks {
        var callbacks = CanvasInteractionCallbacks(
            onDocumentChange: { [weak self] updated, recordUndo in
                self?.applyDocumentChange(updated, recordUndo: recordUndo)
            },
            onSelectionChange: { [weak self] newSelection in
                self?.selection = newSelection
            },
            onDropComponent: { [weak self] typeID, position in
                self?.addComponent(typeID: typeID, at: position)
            },
            onDropBreadboard: { [weak self] kind, position in
                self?.addBreadboard(kind: kind, at: position)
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
                self?.beginUndoGroup()
            },
            onToolChange: { [weak self] newTool in
                self?.tool = newTool
            }
        )
        callbacks.onProbePlaced = { [weak self] isRed, endpoint in
            self?.placeProbe(isRed: isRed, at: endpoint)
        }
        callbacks.onPlaceComponent = { [weak self] typeID, position, rotation in
            self?.addComponent(typeID: typeID, at: position, rotation: rotation)
        }
        callbacks.onCursorGridChange = { [weak self] text in
            if self?.cursorLocationText != text {
                self?.cursorLocationText = text
            }
        }
        return callbacks
    }

    // MARK: - Convenience Selection Accessors

    public var singleSelectedComponent: ComponentInstance? {
        guard selection.componentIDs.count == 1,
              selection.breadboardIDs.isEmpty,
              selection.wireIDs.isEmpty,
              let id = selection.componentIDs.first else { return nil }
        return document.component(id: id)
    }

    public var singleSelectedBreadboard: BreadboardInstance? {
        guard selection.breadboardIDs.count == 1,
              selection.componentIDs.isEmpty,
              selection.wireIDs.isEmpty,
              let id = selection.breadboardIDs.first else { return nil }
        return document.breadboard(id: id)
    }

    public var singleSelectedWire: Wire? {
        guard selection.wireIDs.count == 1,
              selection.componentIDs.isEmpty,
              selection.breadboardIDs.isEmpty,
              let id = selection.wireIDs.first else { return nil }
        return document.wires.first { $0.id == id }
    }

    public var selectedComponentsList: [ComponentInstance] {
        document.components.filter { selection.componentIDs.contains($0.id) }
    }
}
