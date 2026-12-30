import AppKit
import CircuitCanvas
import CircuitCore

public enum ComponentAlignment: String, CaseIterable, Identifiable {
    case left, centerHorizontal, right, top, centerVertical, bottom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .left:             return "Align Left"
        case .centerHorizontal: return "Align Horizontal Centers"
        case .right:            return "Align Right"
        case .top:              return "Align Top"
        case .centerVertical:   return "Align Vertical Centers"
        case .bottom:           return "Align Bottom"
        }
    }

    public var systemImage: String {
        switch self {
        case .left:             return "align.horizontal.left"
        case .centerHorizontal: return "align.horizontal.center"
        case .right:            return "align.horizontal.right"
        case .top:              return "align.vertical.top"
        case .centerVertical:   return "align.vertical.center"
        case .bottom:           return "align.vertical.bottom"
        }
    }
}

public enum CommandPaletteMode: Equatable, Sendable {
    case all
    case addComponent
}

public enum EngineeringTab: String, CaseIterable, Identifiable {
    case bom = "Bill of Materials"
    case spice = "SPICE Netlist (.cir)"

    public var id: String { rawValue }
}

/// A selected component with its footprint in grid units.
private struct Footprint {
    var index: Int
    var minX, minY, maxX, maxY: Int
}

extension StudioViewModel {
    // MARK: - Align & Distribute

    public var canAlignSelection: Bool { selection.componentIDs.count >= 2 }
    public var canDistributeSelection: Bool { selection.componentIDs.count >= 3 }

    private func selectedFootprints() -> [Footprint] {
        // The board has its own footprints; aligning there would move parts in another view.
        guard partViewMode != .pcb else { return [] }
        let view = document.projected(for: partViewMode)
        return view.components.indices.compactMap { index in
            let component = view.components[index]
            guard selection.componentIDs.contains(component.id),
                  let descriptor = document.descriptor(for: component.typeID) else { return nil }
            let corners = [.zero, GridPoint(x: descriptor.bodySize.width, y: descriptor.bodySize.height)]
            let points = (corners + descriptor.pins.map(\.offset))
                .map { component.position + $0.rotated(by: component.rotation) }
            return Footprint(
                index: index,
                minX: points.map(\.x).min() ?? component.position.x,
                minY: points.map(\.y).min() ?? component.position.y,
                maxX: points.map(\.x).max() ?? component.position.x,
                maxY: points.map(\.y).max() ?? component.position.y
            )
        }
    }

    public func alignSelected(_ alignment: ComponentAlignment) {
        let items = selectedFootprints()
        guard items.count >= 2,
              let minX = items.map(\.minX).min(), let maxX = items.map(\.maxX).max(),
              let minY = items.map(\.minY).min(), let maxY = items.map(\.maxY).max() else { return }

        var updated = document.projected(for: partViewMode)
        for item in items {
            var dx = 0, dy = 0
            switch alignment {
            case .left:             dx = minX - item.minX
            case .right:            dx = maxX - item.maxX
            case .centerHorizontal: dx = gridRound(Double(minX + maxX - item.minX - item.maxX) / 2)
            case .top:              dy = minY - item.minY
            case .bottom:           dy = maxY - item.maxY
            case .centerVertical:   dy = gridRound(Double(minY + maxY - item.minY - item.maxY) / 2)
            }
            updated.components[item.index].position = updated.components[item.index].position + GridPoint(x: dx, y: dy)
        }
        applyDocumentChange(document.mergingViewEdit(updated, from: partViewMode), recordUndo: true)
    }

    /// Equalizes the gaps between neighbours, keeping the two outermost parts in place.
    public func distributeSelected(horizontally: Bool) {
        let low: (Footprint) -> Int = { horizontally ? $0.minX : $0.minY }
        let high: (Footprint) -> Int = { horizontally ? $0.maxX : $0.maxY }
        let items = selectedFootprints().sorted { low($0) + high($0) < low($1) + high($1) }
        guard items.count >= 3, let first = items.first, let last = items.last else { return }

        let inner = items.dropFirst().dropLast()
        let occupied = inner.reduce(0) { $0 + high($1) - low($1) }
        let gap = Double(low(last) - high(first) - occupied) / Double(items.count - 1)

        var updated = document.projected(for: partViewMode)
        var cursor = Double(high(first)) + gap
        for item in inner {
            let delta = gridRound(cursor) - low(item)
            let offset = horizontally ? GridPoint(x: delta, y: 0) : GridPoint(x: 0, y: delta)
            updated.components[item.index].position = updated.components[item.index].position + offset
            cursor += Double(high(item) - low(item)) + gap
        }
        applyDocumentChange(document.mergingViewEdit(updated, from: partViewMode), recordUndo: true)
    }

    private func gridRound(_ value: Double) -> Int {
        Int(value.rounded())
    }

    // MARK: - Multimeter

    public func setMultimeterVisible(_ visible: Bool) {
        showMultimeter = visible
        if !visible { multimeterProbes.placementMode = .none }
    }

    /// Arms a probe, or cancels if that probe is already armed.
    public func toggleProbePlacement(_ mode: MultimeterProbePlacementMode) {
        multimeterProbes.placementMode = multimeterProbes.placementMode == mode ? .none : mode
    }

    public func placeProbe(isRed: Bool, at endpoint: PinEndpoint) {
        var probes = multimeterProbes
        if isRed {
            probes.redEndpoint = endpoint
            // Carry on to the black lead if it has not been placed yet.
            probes.placementMode = probes.blackEndpoint == nil ? .placingBlack : .none
        } else {
            probes.blackEndpoint = endpoint
            probes.placementMode = .none
        }
        multimeterProbes = probes
    }

    public func swapProbes() {
        var probes = multimeterProbes
        (probes.redEndpoint, probes.blackEndpoint) = (probes.blackEndpoint, probes.redEndpoint)
        multimeterProbes = probes
    }

    public func clearProbes() {
        multimeterProbes = MultimeterProbes()
    }

    // MARK: - Panels & Sheets

    private var isSheetPresented: Bool {
        showTemplatesSheet || showCreateICSheet || showEngineeringSheet || showCustomBreadboardSheet
    }

    public func toggleCommandPalette() {
        if showCommandPalette {
            closeCommandPalette()
        } else if !isSheetPresented {
            responderBeforePalette = NSApp.keyWindow?.firstResponder
            commandPaletteMode = .all
            showCommandPalette = true
        }
    }

    /// Opens the Command Palette pre-filtered to Add Component for instant KiCad-style placement (`A`).
    public func openAddComponentPalette() {
        if showCommandPalette && commandPaletteMode == .addComponent {
            closeCommandPalette()
            return
        }
        guard !isSheetPresented else { return }
        if !showCommandPalette {
            responderBeforePalette = NSApp.keyWindow?.firstResponder
        }
        commandPaletteMode = .addComponent
        showCommandPalette = true
    }

    /// Closes the palette and hands keyboard focus back, so the canvas keeps its Delete key.
    public func closeCommandPalette() {
        showCommandPalette = false
        let previous = responderBeforePalette
        responderBeforePalette = nil
        DispatchQueue.main.async {
            if let view = previous as? NSView, let window = view.window {
                window.makeFirstResponder(view)
            }
        }
    }

    func showCircuitAnalyzer() {
        let controller = analyzerController ?? CircuitAnalyzerWindowController(viewModel: self)
        analyzerController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    public func showEngineering(_ tab: EngineeringTab) {
        engineeringTab = tab
        showEngineeringSheet = true
    }
}
