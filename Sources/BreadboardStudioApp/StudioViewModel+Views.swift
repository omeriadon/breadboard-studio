import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine

/// Breadboard, schematic and board views, split view and cross-probing.
extension StudioViewModel {
    /// The circuit drawing the render style setting picks.
    var circuitViewMode: CanvasViewMode {
        settings.renderStyle == .schematic ? .schematic : .breadboard
    }

    /// What the main pane shows.
    public var viewMode: CanvasViewMode {
        isPCBView ? .pcb : circuitViewMode
    }

    /// The view that commands moving parts apply to.
    var partViewMode: CanvasViewMode {
        focusedViewMode?() ?? viewMode
    }

    public func setViewMode(_ mode: CanvasViewMode) {
        switch mode {
        case .pcb:
            setSimulating(false, announce: false)
            canvasController.cancelInteractivePlacement()
            preparePCB()
            isPCBView = true
        case .breadboard, .schematic:
            isPCBView = false
            setSetting(\.renderStyle, mode == .schematic ? .schematic : .physical)
        }
    }

    public func setSecondaryViewMode(_ mode: CanvasViewMode) {
        if mode == .pcb {
            setSimulating(false, announce: false)
            preparePCB()
        }
        secondaryViewMode = mode
    }

    public func toggleSplitView() {
        if !isSplitView {
            // Open beside whatever is showing, with something different.
            setSecondaryViewMode(viewMode == .schematic ? .breadboard : .schematic)
        }
        isSplitView.toggle()
    }

    /// Makes a board and places footprints the first time the layout is looked at.
    func preparePCB() {
        var updated = document
        if PCBSyncEngine.prepareBoard(document: &updated) {
            applyDocumentChange(updated)
            showToast("Placed \(updated.pcbFootprints.count) footprint\(updated.pcbFootprints.count == 1 ? "" : "s") on the board")
        } else if PCBSyncEngine.rearrangeLegacyBoardOnce(document: &updated, defaults: settings.defaults) {
            applyDocumentChange(updated)
            showToast("Laid out this older board again. Undo brings the old layout back.")
        }
    }

    func leavePCBViewToPlaceParts() {
        guard isPCBView else { return }
        isPCBView = false
        showToast("Parts are added in \(circuitViewMode.displayName); Sync brings them to the board")
    }

    /// Edits the document as the view in use draws it, then stores the result.
    func editInFocusedView(_ edit: (inout CircuitDocument, CanvasViewMode) -> Void) {
        let mode = partViewMode
        var updated = drawnDocument(mode)
        edit(&updated, mode)
        commitViewEdit(updated, from: mode)
    }

    func deleteSelectedCopper() {
        guard !pcbTraceSelection.isEmpty || !pcbViaSelection.isEmpty else {
            if !selection.componentIDs.isEmpty {
                showToast("Delete parts in Breadboard or Schematic")
            }
            return
        }
        var updated = document
        updated.pcbTraces.removeAll { pcbTraceSelection.contains($0.id) }
        updated.pcbVias.removeAll { pcbViaSelection.contains($0.id) }
        pcbTraceSelection = []
        pcbViaSelection = []
        applyDocumentChange(updated, recordUndo: true)
    }

    func makePCBCanvasCallbacks() -> PCBCanvasCallbacks {
        var callbacks = PCBCanvasCallbacks()
        callbacks.onDocumentChange = { [weak self] updated, recordUndo in
            self?.applyDocumentChange(updated, recordUndo: recordUndo)
        }
        callbacks.onBeginUndoGroup = { [weak self] in self?.beginUndoGroup() }
        callbacks.onSelectionChange = { [weak self] components, traces, vias in
            guard let self else { return }
            selection = CanvasSelection(componentIDs: components)
            pcbTraceSelection = traces
            pcbViaSelection = vias
            probedNetID = nil
        }
        callbacks.onToolChange = { [weak self] tool in self?.tool = tool }
        callbacks.onLayerChange = { [weak self] layer in self?.pcbRouteLayer = layer }
        callbacks.onMessage = { [weak self] message in self?.showToast(message) }
        return callbacks
    }

    /// What both panes light up in split view; `nil` dims nothing.
    public func crossProbeHighlight() -> CrossProbeHighlight? {
        guard isSplitView else { return nil }
        guard !selection.componentIDs.isEmpty || !selection.wireIDs.isEmpty || probedNetID != nil
            || !pcbTraceSelection.isEmpty else { return nil }
        if crossProbeNetCache?.document.components != document.components
            || crossProbeNetCache?.document.wires != document.wires
            || crossProbeNetCache?.document.breadboards != document.breadboards {
            let nets = CircuitSimulator.electricalNets(document: document).map { net in
                CrossProbeNet(
                    id: net.id,
                    pins: Set(net.pins.map { CrossProbePin(componentID: $0.componentID, pinID: $0.pinID) }),
                    wireIDs: net.wireIDs
                )
            }
            crossProbeNetCache = (document, nets)
        }
        let nets = crossProbeNetCache?.nets ?? []

        // A wire only the schematic has stands for the net of the pins it joins.
        var wireIDs = selection.wireIDs
        var netIDs: Set<Int> = probedNetID.map { [$0] } ?? []
        for id in selection.wireIDs where !document.wires.contains(where: { $0.id == id }) {
            guard let pins = schematicCache?.pins(ofWire: id), !pins.isEmpty else { continue }
            let wanted = Set(pins.map { CrossProbePin(componentID: $0.componentID, pinID: $0.pinID) })
            netIDs.formUnion(nets.filter { !$0.pins.isDisjoint(with: wanted) }.map(\.id))
            wireIDs.remove(id)
        }
        let query = CrossProbeQuery(
            componentIDs: selection.componentIDs, wireIDs: wireIDs, netIDs: netIDs, traceIDs: pcbTraceSelection
        )
        guard !query.isEmpty else { return nil }
        return CrossProbeHighlight.compute(query, document: document, nets: nets)
    }
}
