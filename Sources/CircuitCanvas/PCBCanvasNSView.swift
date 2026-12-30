#if os(macOS)
import AppKit
import CircuitCore
import CircuitEngine
import CoreGraphics

/// What the PCB canvas reports back.
public struct PCBCanvasCallbacks {
    public var onDocumentChange: (_ document: CircuitDocument, _ recordUndo: Bool) -> Void = { _, _ in }
    public var onBeginUndoGroup: () -> Void = {}
    /// Parts, traces and vias picked on the board.
    public var onSelectionChange: (_ components: Set<UUID>, _ traces: Set<UUID>, _ vias: Set<UUID>) -> Void = { _, _, _ in }
    public var onToolChange: (CanvasTool) -> Void = { _ in }
    public var onLayerChange: (PCBCopperLayer) -> Void = { _ in }
    public var onMessage: (String) -> Void = { _ in }

    public init() {}
}

/// The board layout: drag footprints, route copper, and see what is left as airwires.
public final class PCBCanvasNSView: NSView {
    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public var callbacks = PCBCanvasCallbacks()
    public var onBecomeFocused: (() -> Void)?
    public var onZoomChange: ((CGFloat) -> Void)?

    public var document = CircuitDocument() {
        didSet {
            guard document != oldValue else { return }
            rebuild()
            needsDisplay = true
        }
    }

    public var theme = CanvasDisplayOptions() {
        didSet { if theme != oldValue { needsDisplay = true } }
    }

    public var tool: CanvasTool = .select {
        didSet {
            guard tool != oldValue else { return }
            if tool != .wire { route = nil }
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }

    public var selectedComponentIDs: Set<UUID> = [] {
        didSet { if selectedComponentIDs != oldValue { needsDisplay = true } }
    }
    public var selectedTraceIDs: Set<UUID> = [] {
        didSet { if selectedTraceIDs != oldValue { needsDisplay = true } }
    }
    public var selectedViaIDs: Set<UUID> = [] {
        didSet { if selectedViaIDs != oldValue { needsDisplay = true } }
    }

    /// In split view, what the pick relates to; everything else draws dimmed.
    public var crossProbe: CrossProbeHighlight? {
        didSet { if crossProbe != oldValue { needsDisplay = true } }
    }

    public var activeLayer: PCBCopperLayer = .frontCopper {
        didSet {
            guard activeLayer != oldValue else { return }
            route?.switchLayer(to: activeLayer)
            needsDisplay = true
        }
    }

    public var leftSidebarInset: CGFloat = 0
    public var rightSidebarInset: CGFloat = 0
    public var topInset: CGFloat = 0

    public private(set) var airwires: [RatsnestAirwire] = []
    public private(set) var completionPercentage = 100.0
    private var copper = PCBCopperModel(document: CircuitDocument())

    private var zoom: CGFloat = 1.5 {
        didSet {
            onZoomChange?(zoom)
            needsDisplay = true
        }
    }
    private var pan = CGPoint(x: 80, y: 120) {
        didSet { needsDisplay = true }
    }
    private var needsFit = true

    private enum Drag {
        case none
        case pan(start: CGPoint, origin: CGPoint)
        case footprints(start: PCBPointMM, origins: [UUID: PCBPointMM], began: Bool)
    }
    private var drag = Drag.none
    private var route: PCBRouteDraft?
    private var hover = PCBPointMM(x: 0, y: 0)
    private var isSpaceHeld = false

    public var isRouting: Bool { route != nil }

    public override func becomeFirstResponder() -> Bool {
        onBecomeFocused?()
        return true
    }

    private func rebuild() {
        copper = PCBCopperModel(document: document)
        let report = PCBSyncEngine.ratsnestReport(document: document)
        airwires = report.airwires
        completionPercentage = report.completionPercentage
    }

    // MARK: - Coordinates

    private static var pointsPerMM: CGFloat { PCBRenderer.pointsPerMillimetre }

    private func world(_ point: PCBPointMM) -> CGPoint {
        CGPoint(x: CGFloat(point.x) * Self.pointsPerMM, y: CGFloat(point.y) * Self.pointsPerMM)
    }

    private func millimetres(at view: CGPoint) -> PCBPointMM {
        PCBPointMM(
            x: Double((view.x - pan.x) / zoom / Self.pointsPerMM),
            y: Double((view.y - pan.y) / zoom / Self.pointsPerMM)
        )
    }

    private func eventPoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    // MARK: - Viewport

    public var zoomPercentage: Int { Int((zoom * 100).rounded()) }

    public func zoomBy(factor: CGFloat, anchor: CGPoint? = nil) {
        let anchor = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let next = max(0.25, min(20, zoom * factor))
        let scale = next / zoom
        zoom = next
        pan = CGPoint(x: anchor.x - (anchor.x - pan.x) * scale, y: anchor.y - (anchor.y - pan.y) * scale)
    }

    public func resetZoom() {
        zoomBy(factor: 1 / zoom)
    }

    public func zoomToFit() {
        var content = PCBRenderer.layoutBounds(of: document)
        for pad in copper.pads {
            let centre = world(pad.center)
            content = content.union(CGRect(x: centre.x - 10, y: centre.y - 10, width: 20, height: 20))
        }
        let area = CGRect(
            x: leftSidebarInset,
            y: topInset,
            width: bounds.width - leftSidebarInset - rightSidebarInset,
            height: bounds.height - topInset - 56
        ).insetBy(dx: 56, dy: 24)
        guard !content.isNull, content.width > 0, area.width > 20, area.height > 20 else { return }
        zoom = max(0.25, min(4, min(area.width / content.width, area.height / content.height)))
        pan = CGPoint(x: area.midX - content.midX * zoom, y: area.midY - content.midY * zoom)
        needsFit = false
    }

    public func reveal(componentID: UUID) {
        guard let placement = document.pcbFootprints.first(where: { $0.componentID == componentID }) else { return }
        let target = world(placement.positionMM)
        pan = CGPoint(x: bounds.midX - target.x * zoom, y: bounds.midY - target.y * zoom)
    }

    public override func layout() {
        super.layout()
        if needsFit, bounds.width > 100, !document.pcbBoards.isEmpty {
            zoomToFit()
        }
    }

    // MARK: - Drawing

    private func dim(_ isDimmed: Bool, _ ctx: CGContext) {
        ctx.setAlpha(isDimmed ? CGFloat(CrossProbeHighlight.dimmedAlpha) : 1)
    }

    private func isDimmed(net: String) -> Bool {
        crossProbe.map { !$0.pcbNetNames.contains(net) } ?? false
    }

    private func isDimmed(component: UUID) -> Bool {
        crossProbe.map { !$0.componentIDs.contains(component) } ?? false
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let canvasTheme = CanvasTheme.current(
            for: effectiveAppearance,
            override: theme.appearanceOverride,
            accentHex: theme.accentHex,
            themePreset: theme.themePreset
        )
        ctx.setFillColor(canvasTheme.canvasBackground)
        ctx.fill(bounds)

        guard !document.pcbBoards.isEmpty || !copper.pads.isEmpty else {
            ComponentRenderer.drawText(
                "No parts on the board yet. Add parts in Breadboard or Schematic, then Sync.",
                at: CGPoint(x: bounds.midX, y: bounds.midY),
                font: ComponentRenderer.cachedSystemFont(size: 13, weight: .medium),
                color: canvasTheme.textPrimary,
                in: ctx
            )
            return
        }

        ctx.saveGState()
        ctx.translateBy(x: pan.x, y: pan.y)
        ctx.scaleBy(x: zoom, y: zoom)

        for board in document.pcbBoards {
            PCBRenderer.drawBoard(board, in: ctx)
        }

        // Copper: the active layer is drawn last, on top.
        let layers: [PCBCopperLayer] = activeLayer == .frontCopper
            ? [.backCopper, .frontCopper]
            : [.frontCopper, .backCopper]
        for layer in layers {
            for trace in document.pcbTraces where trace.layer == layer {
                ctx.saveGState()
                dim(crossProbe.map { !$0.traceIDs.contains(trace.id) } ?? false, ctx)
                if selectedTraceIDs.contains(trace.id) {
                    stroke(trace.pointsMM, width: trace.widthMM + 0.6, color: canvasTheme.selectionRing, in: ctx)
                }
                stroke(trace.pointsMM, width: trace.widthMM, color: color(of: layer), in: ctx)
                ctx.restoreGState()
            }
        }
        for via in document.pcbVias {
            ctx.saveGState()
            dim(crossProbe.map { !$0.viaIDs.contains(via.id) } ?? false, ctx)
            PCBRenderer.drawVia(via, in: ctx)
            if selectedViaIDs.contains(via.id) {
                ring(world(PCBPointMM(via.position)), radius: 9, color: canvasTheme.selectionRing, in: ctx)
            }
            ctx.restoreGState()
        }

        drawFootprints(canvasTheme, in: ctx)
        drawAirwires(canvasTheme, in: ctx)
        drawRoute(canvasTheme, in: ctx)
        ctx.restoreGState()
    }

    private func color(of layer: PCBCopperLayer) -> CGColor {
        layer == .frontCopper
            ? PCBRenderer.color(0.85, 0.27, 0.23, 0.95)
            : PCBRenderer.color(0.23, 0.47, 0.91, 0.95)
    }

    private func stroke(_ points: [PCBPointMM], width: Double, color: CGColor, in ctx: CGContext) {
        guard let first = points.first else { return }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(max(1.5, CGFloat(width) * Self.pointsPerMM))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: world(first))
        for point in points.count == 1 ? [first] : Array(points.dropFirst()) {
            ctx.addLine(to: world(point))
        }
        ctx.strokePath()
    }

    private func ring(_ centre: CGPoint, radius: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.6)
        ctx.strokeEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
    }

    private func drawFootprints(_ canvasTheme: CanvasTheme, in ctx: CGContext) {
        let lightMask = document.pcbBoards.first?.solderMask == .arcticWhite
        let silk = lightMask ? PCBRenderer.color(0.12, 0.13, 0.15, 0.9) : PCBRenderer.color(0.96, 0.96, 0.94, 0.9)
        let ids = Dictionary(
            document.components.map { ($0.label, $0.id) },
            uniquingKeysWith: { first, _ in first }
        )

        for marking in copper.markings {
            let id = ids[marking.reference]
            ctx.saveGState()
            dim(id.map(isDimmed(component:)) ?? false, ctx)
            let points = marking.outline.map(world)
            guard let first = points.first else {
                ctx.restoreGState()
                continue
            }
            let selected = id.map(selectedComponentIDs.contains) ?? false
            ctx.setStrokeColor(selected ? canvasTheme.selectionRing : silk)
            ctx.setLineWidth(selected ? 2.4 : 1)
            ctx.move(to: first)
            points.dropFirst().forEach { ctx.addLine(to: $0) }
            ctx.strokePath()
            let minY = points.map(\.y).min() ?? first.y
            let xs = points.map(\.x)
            ComponentRenderer.drawText(
                marking.reference,
                at: CGPoint(x: ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2, y: minY - 6),
                font: ComponentRenderer.cachedSystemFont(size: 8, weight: .semibold),
                color: silk,
                in: ctx
            )
            ctx.restoreGState()
        }

        for pad in copper.pads {
            ctx.saveGState()
            dim(isDimmed(component: pad.componentID), ctx)
            let centre = world(pad.center)
            let rect = CGRect(
                x: centre.x - CGFloat(pad.halfWidthMM) * Self.pointsPerMM,
                y: centre.y - CGFloat(pad.halfHeightMM) * Self.pointsPerMM,
                width: CGFloat(pad.halfWidthMM * 2) * Self.pointsPerMM,
                height: CGFloat(pad.halfHeightMM * 2) * Self.pointsPerMM
            )
            let isFront = pad.layers.count > 1 || pad.layers.first == .frontCopper
            ctx.setFillColor(isFront ? PCBRenderer.color(0.86, 0.72, 0.32) : color(of: .backCopper))
            if pad.shape == .round {
                ctx.fillEllipse(in: rect)
            } else {
                ctx.fill(rect)
            }
            if pad.drillMM > 0 {
                PCBRenderer.fillCircle(
                    centre,
                    radius: CGFloat(pad.drillMM / 2) * Self.pointsPerMM,
                    color: PCBRenderer.color(0.05, 0.05, 0.06),
                    in: ctx
                )
            }
            ctx.restoreGState()
        }
    }

    private func drawAirwires(_ canvasTheme: CanvasTheme, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setLineDash(phase: 0, lengths: [5 / zoom, 3 / zoom])
        for airwire in airwires {
            let lit = crossProbe?.pcbNetNames.contains(airwire.netName) == true
            ctx.setAlpha(isDimmed(net: airwire.netName) ? CGFloat(CrossProbeHighlight.dimmedAlpha) : 1)
            ctx.setStrokeColor(lit ? PCBRenderer.color(1, 0.82, 0.25) : PCBRenderer.color(0.3, 0.85, 1))
            ctx.setLineWidth((lit ? 2 : 1.1) / zoom)
            ctx.move(to: world(airwire.from.positionMM))
            ctx.addLine(to: world(airwire.to.positionMM))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawRoute(_ canvasTheme: CanvasTheme, in ctx: CGContext) {
        guard var preview = route else { return }
        preview.extend(to: routeTarget(at: hover).point)
        for run in preview.runs {
            stroke(run.points, width: 0.4, color: color(of: run.layer), in: ctx)
        }
        for via in preview.vias {
            ring(world(via), radius: 5, color: PCBRenderer.color(0.82, 0.52, 0.27), in: ctx)
        }
        ring(world(preview.end), radius: 7, color: canvasTheme.selectionRing, in: ctx)
    }

    // MARK: - Hit testing

    private func pad(at point: PCBPointMM) -> PCBCopperPad? {
        let slack = Double(4 / zoom / Self.pointsPerMM)
        return copper.pads
            .filter { $0.copper.gap(to: .circle(point, diameter: slack * 2)) <= 0 }
            .min { $0.center.distance(to: point) < $1.center.distance(to: point) }
    }

    private func netName(of pad: PCBCopperPad) -> String {
        document.pcbFootprints.first { $0.componentID == pad.componentID }?
            .pads.first { $0.number == pad.number }?.netName ?? ""
    }

    private func via(at point: PCBPointMM) -> PCBVia? {
        document.pcbVias.last { PCBPointMM($0.position).distance(to: point) <= $0.outerDiameterMM / 2 + 0.3 }
    }

    private func trace(at point: PCBPointMM) -> PCBTrace? {
        let slack = Double(4 / zoom / Self.pointsPerMM)
        func hits(_ trace: PCBTrace) -> Bool {
            let points = trace.pointsMM
            let segments = points.count == 1 ? [(points[0], points[0])] : Array(zip(points, points.dropFirst()))
            return segments.contains {
                PCBShape.distance(point, toSegment: $0.0, $0.1) <= trace.widthMM / 2 + slack
            }
        }
        return document.pcbTraces.last { $0.layer == activeLayer && hits($0) }
            ?? document.pcbTraces.last(where: hits)
    }

    private func footprint(at point: PCBPointMM) -> PCBFootprintPlacement? {
        document.pcbFootprints.last { placement in
            let corners = placement.courtyard()
            guard !corners.isEmpty else { return false }
            let xs = corners.map(\.x)
            let ys = corners.map(\.y)
            return point.x >= xs.min()! && point.x <= xs.max()! && point.y >= ys.min()! && point.y <= ys.max()!
        }
    }

    /// Where a route click lands, and whether that finishes the track.
    private func routeTarget(at point: PCBPointMM) -> (point: PCBPointMM, pad: PCBCopperPad?) {
        if let pad = pad(at: point) {
            return (pad.center, pad)
        }
        return (PCBEditing.snapped(point, to: PCBGeometry.millimetresPerGridUnit), nil)
    }

    // MARK: - Mouse

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    public override func resetCursorRects() {
        let cursor: NSCursor = tool == .pan || isSpaceHeld ? .openHand : (tool == .wire ? .crosshair : .arrow)
        addCursorRect(bounds, cursor: cursor)
    }

    public override func mouseMoved(with event: NSEvent) {
        hover = millimetres(at: eventPoint(event))
        if route != nil { needsDisplay = true }
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let view = eventPoint(event)
        let point = millimetres(at: view)
        hover = point
        if tool == .pan || isSpaceHeld {
            drag = .pan(start: view, origin: pan)
            return
        }
        if tool == .wire {
            routeClick(at: point, finish: event.clickCount > 1)
            return
        }
        let shift = event.modifierFlags.contains(.shift)
        if let pad = pad(at: point), document.pcbFootprints.contains(where: { $0.componentID == pad.componentID }) {
            pickFootprint(pad.componentID, shift: shift, at: point)
        } else if let via = via(at: point) {
            select(traces: [], vias: [via.id])
        } else if let trace = trace(at: point) {
            select(traces: shift ? selectedTraceIDs.union([trace.id]) : [trace.id], vias: [])
        } else if let placement = footprint(at: point) {
            pickFootprint(placement.componentID, shift: shift, at: point)
        } else {
            select(components: [], traces: [], vias: [])
            drag = .pan(start: view, origin: pan)
        }
    }

    private func select(components: Set<UUID> = [], traces: Set<UUID>, vias: Set<UUID>) {
        selectedComponentIDs = components
        selectedTraceIDs = traces
        selectedViaIDs = vias
        callbacks.onSelectionChange(components, traces, vias)
    }

    private func pickFootprint(_ id: UUID, shift: Bool, at point: PCBPointMM) {
        var picked = selectedComponentIDs
        if shift {
            picked.formSymmetricDifference([id])
        } else if !picked.contains(id) {
            picked = [id]
        }
        select(components: picked, traces: [], vias: [])
        let origins = Dictionary(
            document.pcbFootprints.filter { picked.contains($0.componentID) }.map { ($0.componentID, $0.positionMM) },
            uniquingKeysWith: { first, _ in first }
        )
        drag = .footprints(start: point, origins: origins, began: false)
    }

    public override func mouseDragged(with event: NSEvent) {
        let view = eventPoint(event)
        switch drag {
        case .none:
            break
        case .pan(let start, let origin):
            pan = CGPoint(x: origin.x + view.x - start.x, y: origin.y + view.y - start.y)
        case .footprints(let start, let origins, var began):
            let point = millimetres(at: view)
            let delta = PCBEditing.snapped(PCBPointMM(x: point.x - start.x, y: point.y - start.y))
            var updated = document
            for (id, origin) in origins {
                PCBEditing.moveFootprint(
                    componentID: id,
                    to: PCBPointMM(x: origin.x + delta.x, y: origin.y + delta.y),
                    in: &updated
                )
            }
            guard updated != document else { return }
            if !began {
                callbacks.onBeginUndoGroup()
                began = true
                drag = .footprints(start: start, origins: origins, began: true)
            }
            document = updated
            callbacks.onDocumentChange(updated, false)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        drag = .none
    }

    private func routeClick(at point: PCBPointMM, finish: Bool) {
        let target = routeTarget(at: point)
        guard var draft = route else {
            var name = ""
            if let pad = target.pad {
                name = netName(of: pad)
            } else if let trace = trace(at: point) {
                name = trace.netName
            } else if via(at: point) == nil {
                callbacks.onMessage("Start a track on a pad, trace or via")
                return
            }
            route = PCBRouteDraft(start: target.point, layer: activeLayer, netName: name)
            needsDisplay = true
            return
        }
        if let pad = target.pad {
            let name = netName(of: pad)
            guard name == draft.netName else {
                callbacks.onMessage("That pad is on another net")
                return
            }
        }
        draft.extend(to: target.point)
        route = draft
        // Landing on a pad, or on copper already on this net, completes the track.
        let joins = target.pad != nil
            || (!draft.netName.isEmpty && trace(at: target.point)?.netName == draft.netName)
        if joins || finish {
            finishRoute()
        }
        needsDisplay = true
    }

    public func finishRoute() {
        guard let draft = route else { return }
        route = nil
        var updated = document
        draft.commit(to: &updated)
        needsDisplay = true
        guard updated != document else { return }
        document = updated
        callbacks.onDocumentChange(updated, true)
    }

    public override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command) {
            let delta = theme.invertScrollZoom ? event.scrollingDeltaY : -event.scrollingDeltaY
            zoomBy(factor: CGFloat(pow(1 + 0.008 * theme.zoomSensitivity, delta)), anchor: eventPoint(event))
        } else {
            pan = CGPoint(x: pan.x + event.scrollingDeltaX, y: pan.y + event.scrollingDeltaY)
        }
    }

    public override func magnify(with event: NSEvent) {
        zoomBy(factor: max(0.5, min(2, 1 + event.magnification)), anchor: eventPoint(event))
    }

    // MARK: - Keyboard

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:
            finishRoute()
        case 53:
            if route != nil {
                route = nil
                needsDisplay = true
            } else if tool != .select {
                callbacks.onToolChange(.select)
            } else {
                select(components: [], traces: [], vias: [])
            }
        case 51, 117:
            deleteSelectedCopper()
        case 49:
            isSpaceHeld = true
            window?.invalidateCursorRects(for: self)
        default:
            let modified = !event.modifierFlags.isDisjoint(with: [.command, .control, .option])
            guard !modified else { return super.keyDown(with: event) }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "v": callbacks.onToolChange(.select)
            case "w": callbacks.onToolChange(.wire)
            case "h": callbacks.onToolChange(.pan)
            case "/":
                callbacks.onLayerChange(activeLayer == .frontCopper ? .backCopper : .frontCopper)
            case "r":
                rotateSelected(clockwise: !event.modifierFlags.contains(.shift))
            default:
                super.keyDown(with: event)
            }
        }
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpaceHeld = false
            window?.invalidateCursorRects(for: self)
        } else {
            super.keyUp(with: event)
        }
    }

    public func rotateSelected(clockwise: Bool) {
        var updated = document
        PCBEditing.rotateFootprints(componentIDs: selectedComponentIDs, clockwise: clockwise, in: &updated)
        guard updated != document else { return }
        document = updated
        callbacks.onDocumentChange(updated, true)
    }

    /// Removes picked traces and vias. Footprints follow the schematic, so they stay.
    public func deleteSelectedCopper() {
        var updated = document
        updated.pcbTraces.removeAll { selectedTraceIDs.contains($0.id) }
        updated.pcbVias.removeAll { selectedViaIDs.contains($0.id) }
        guard updated != document else { return }
        document = updated
        select(components: selectedComponentIDs, traces: [], vias: [])
        callbacks.onDocumentChange(updated, true)
    }
}
#endif
