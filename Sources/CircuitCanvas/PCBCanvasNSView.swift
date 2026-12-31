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
    private var silkLabels: [PCBSilkLabel] = []

    private enum Target: Equatable {
        case component(UUID)
        case trace(UUID)
        case via(UUID)
    }
    private var hovered: Target? {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }
    /// The spot last revealed from the check results.
    private var marker: PCBPointMM? {
        didSet { if marker != oldValue { needsDisplay = true } }
    }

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
        silkLabels = PCBSilkscreen.labels(boards: document.pcbBoards, model: copper)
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

    /// Centres on a spot, close enough to read, and rings it until the next click.
    public func reveal(point: PCBPointMM, componentID: UUID? = nil) {
        if zoom < 3 { zoom = 3 }
        let target = world(point)
        let middleX = leftSidebarInset + (bounds.width - leftSidebarInset - rightSidebarInset) / 2
        pan = CGPoint(x: middleX - target.x * zoom, y: bounds.midY - target.y * zoom)
        marker = point
        if let componentID {
            select(components: [componentID], traces: [], vias: [])
        }
        needsFit = false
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
                "No parts on the board",
                at: CGPoint(x: bounds.midX, y: bounds.midY),
                font: ComponentRenderer.cachedMonospacedFont(size: 13, weight: .medium),
                color: canvasTheme.textPrimary,
                in: ctx
            )
            return
        }

        ctx.saveGState()
        ctx.translateBy(x: pan.x, y: pan.y)
        ctx.scaleBy(x: zoom, y: zoom)

        ComponentRenderer.withViewZoom(zoom) {
            for board in document.pcbBoards {
                PCBRenderer.drawBoard(board, in: ctx)
            }
            // The layer being worked on goes last, at full strength.
            drawCopper(activeLayer == .frontCopper ? .backCopper : .frontCopper, alpha: 0.35, in: ctx)
            drawCopper(activeLayer, alpha: 1, in: ctx)
            drawPads(in: ctx)
            drawVias(in: ctx)
            drawSilkscreen(in: ctx)
            drawAirwires(in: ctx)
            drawOutlines(canvasTheme, in: ctx)
            drawRoute(canvasTheme, in: ctx)
        }
        ctx.restoreGState()
    }

    /// A whole layer at once, so overlapping tracks of a dimmed layer do not build up.
    private func drawCopper(_ layer: PCBCopperLayer, alpha: CGFloat, in ctx: CGContext) {
        let traces = document.pcbTraces.filter { $0.layer == layer }
        guard !traces.isEmpty else { return }
        for isLit in [false, true] {
            ctx.saveGState()
            ctx.setAlpha(alpha * (isLit ? 1 : crossProbe == nil ? 1 : CGFloat(CrossProbeHighlight.dimmedAlpha)))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            for trace in traces where (crossProbe?.traceIDs.contains(trace.id) ?? false) == isLit {
                PCBRenderer.drawTrace(trace, in: ctx)
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }

    private func drawPads(in ctx: CGContext) {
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
            // Plated through holes are on both sides; a surface pad belongs to one.
            if let only = pad.layers.count == 1 ? pad.layers.first : nil {
                ctx.setFillColor(PCBRenderer.copperColor(only))
                if only != activeLayer { ctx.setAlpha(0.35) }
            } else {
                ctx.setFillColor(PCBRenderer.color(0.80, 0.68, 0.34))
            }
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

    private func drawVias(in ctx: CGContext) {
        for via in document.pcbVias {
            ctx.saveGState()
            dim(crossProbe.map { !$0.viaIDs.contains(via.id) } ?? false, ctx)
            PCBRenderer.drawVia(via, in: ctx)
            ctx.restoreGState()
        }
    }

    private func drawSilkscreen(in ctx: CGContext) {
        let ink = PCBRenderer.silkscreenColor(on: document.pcbBoards.first?.solderMask ?? .classicGreen)
        for marking in copper.markings {
            ctx.saveGState()
            ctx.setAlpha(marking.side == activeLayer ? 1 : 0.35)
            if isDimmed(component: marking.componentID) { dim(true, ctx) }
            PCBRenderer.drawOutline(marking, color: ink, in: ctx)
            ctx.restoreGState()
        }
        for label in silkLabels {
            ctx.saveGState()
            ctx.setAlpha(label.side == activeLayer ? 1 : 0.35)
            if isDimmed(component: label.componentID) { dim(true, ctx) }
            PCBRenderer.drawLabel(label, color: ink, in: ctx)
            ctx.restoreGState()
        }
    }

    private var lightMask: Bool {
        document.pcbBoards.first?.solderMask == .arcticWhite
    }

    private func drawAirwires(in ctx: CGContext) {
        // Thin and quiet, unless the net is the one being looked at.
        let quiet = lightMask ? PCBRenderer.color(0, 0, 0, 0.4) : PCBRenderer.color(1, 1, 1, 0.45)
        let pickedNet = hoveredNet
        ctx.saveGState()
        for airwire in airwires {
            let lit = crossProbe?.pcbNetNames.contains(airwire.netName) == true || pickedNet == airwire.netName
            ctx.setAlpha(isDimmed(net: airwire.netName) ? CGFloat(CrossProbeHighlight.dimmedAlpha) : 1)
            ctx.setStrokeColor(lit ? PCBRenderer.color(1, 0.82, 0.25) : quiet)
            ctx.setLineWidth((lit ? 1.25 : 0.75) / zoom)
            ctx.move(to: world(airwire.from.positionMM))
            ctx.addLine(to: world(airwire.to.positionMM))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// The net under the pointer, through a track or a part's only connection.
    private var hoveredNet: String? {
        guard case .trace(let id) = hovered else { return nil }
        return document.pcbTraces.first { $0.id == id }?.netName
    }

    private func courtyard(of componentID: UUID) -> CGRect? {
        guard let outline = copper.markings.first(where: { $0.componentID == componentID })?.outline,
              let first = outline.first else { return nil }
        return outline.reduce(CGRect(origin: world(first), size: .zero)) {
            $0.union(CGRect(origin: world($1), size: .zero))
        }
    }

    /// Selection and hover, drawn the way the circuit canvas draws them.
    private func drawOutlines(_ canvasTheme: CanvasTheme, in ctx: CGContext) {
        func outline(_ target: Target, isHover: Bool) {
            switch target {
            case .component(let id):
                guard let rect = courtyard(of: id) else { return }
                let gap = 3 * ComponentRenderer.screenPoint
                ComponentRenderer.strokeOutline(
                    CGPath(rect: rect.insetBy(dx: -gap, dy: -gap), transform: nil),
                    isHover: isHover, theme: canvasTheme, in: ctx
                )
            case .trace(let id):
                guard let trace = document.pcbTraces.first(where: { $0.id == id }) else { return }
                ComponentRenderer.strokeWireOutline(
                    PCBRenderer.trackPath(trace.pointsMM),
                    width: max(1.5, CGFloat(trace.widthMM) * Self.pointsPerMM),
                    isHover: isHover, theme: canvasTheme, in: ctx
                )
            case .via(let id):
                guard let via = document.pcbVias.first(where: { $0.id == id }) else { return }
                let centre = world(PCBPointMM(via.position))
                let radius = CGFloat(via.outerDiameterMM / 2) * Self.pointsPerMM + 2 * ComponentRenderer.screenPoint
                ComponentRenderer.strokeOutline(
                    CGPath(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2), transform: nil),
                    isHover: isHover, theme: canvasTheme, in: ctx
                )
            }
        }
        let selected = selectedComponentIDs.map(Target.component)
            + selectedTraceIDs.map(Target.trace) + selectedViaIDs.map(Target.via)
        if let hovered, !selected.contains(hovered) {
            outline(hovered, isHover: true)
        }
        selected.forEach { outline($0, isHover: false) }

        if let marker {
            let centre = world(marker)
            let radius = 14 * ComponentRenderer.screenPoint
            ComponentRenderer.strokeOutline(
                CGPath(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2), transform: nil),
                theme: canvasTheme, in: ctx
            )
        }
    }

    private func drawRoute(_ canvasTheme: CanvasTheme, in ctx: CGContext) {
        guard var preview = route else { return }
        preview.extend(to: routeTarget(at: hover).point)
        for run in preview.runs {
            PCBRenderer.strokeTrack(run.points, widthMM: 0.4, color: PCBRenderer.copperColor(run.layer), in: ctx)
        }
        for via in preview.vias {
            PCBRenderer.fillCircle(world(via), radius: 0.4 * Self.pointsPerMM, color: PCBRenderer.color(0.74, 0.74, 0.76), in: ctx)
        }
        let centre = world(preview.end)
        let radius = 6 * ComponentRenderer.screenPoint
        ComponentRenderer.strokeOutline(
            CGPath(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2), transform: nil),
            theme: canvasTheme, in: ctx
        )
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
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    public override func resetCursorRects() {
        let cursor: NSCursor = tool == .pan || isSpaceHeld ? .openHand : (tool == .wire ? .crosshair : .arrow)
        addCursorRect(bounds, cursor: cursor)
    }

    public override func mouseMoved(with event: NSEvent) {
        hover = millimetres(at: eventPoint(event))
        if route != nil { needsDisplay = true }
        hovered = tool == .select && !isSpaceHeld ? target(at: hover) : nil
    }

    public override func mouseExited(with event: NSEvent) {
        hovered = nil
    }

    /// What a click would pick.
    private func target(at point: PCBPointMM) -> Target? {
        if let pad = pad(at: point) { return .component(pad.componentID) }
        if let via = via(at: point) { return .via(via.id) }
        if let trace = trace(at: point) { return .trace(trace.id) }
        return footprint(at: point).map { .component($0.componentID) }
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        marker = nil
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
