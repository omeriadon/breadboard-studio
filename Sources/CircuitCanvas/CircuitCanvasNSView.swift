import AppKit
import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// High-performance AppKit circuit editing & live simulation canvas.
public final class CircuitCanvasNSView: NSView {
    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    // MARK: - State

    public var document: CircuitDocument = CircuitDocument() {
        didSet {
            rebuildConnectedEndpointCache()
            recomputeHoveredNet()
            needsDisplay = true
        }
    }

    public var snapshot: SimulationSnapshot = .empty {
        didSet {
            if isSimulationActive {
                needsDisplay = true
            }
        }
    }

    public var tool: CanvasTool = .select {
        didSet {
            if tool != .wire {
                cancelWiring()
            }
            window?.invalidateCursorRects(for: self)
            updateCursor()
            needsDisplay = true
        }
    }

    public var selection: CanvasSelection = CanvasSelection() {
        didSet { needsDisplay = true }
    }

    public var displayOptions: CanvasDisplayOptions = CanvasDisplayOptions() {
        didSet {
            if oldValue.isSimulating != displayOptions.isSimulating {
                updateAnimationTimer()
            }
            if oldValue.highlightConnectedNet != displayOptions.highlightConnectedNet {
                if !displayOptions.highlightConnectedNet {
                    hoveredNetWires.removeAll()
                    hoveredNetStrips.removeAll()
                } else {
                    recomputeHoveredNet()
                }
            }
            if oldValue.autoWireOnNodeClick != displayOptions.autoWireOnNodeClick {
                window?.invalidateCursorRects(for: self)
                updateCursor()
            }
            needsDisplay = true
        }
    }

    public var callbacks: CanvasInteractionCallbacks = CanvasInteractionCallbacks()

    public var isSimulating: Bool = false {
        didSet {
            updateAnimationTimer()
            needsDisplay = true
        }
    }

    private var isSimulationActive: Bool {
        displayOptions.isSimulating || isSimulating
    }

    public var onZoomChange: ((CGFloat) -> Void)?

    public var leftSidebarInset: CGFloat = 0
    public var rightSidebarInset: CGFloat = 0

    // MARK: - Viewport Transform

    private(set) var zoom: CGFloat = 1.0 {
        didSet {
            onZoomChange?(zoom)
            needsDisplay = true
        }
    }
    private var panOffset: CGPoint = CGPoint(x: 60, y: 60) {
        didSet { needsDisplay = true }
    }

    private let minZoom: CGFloat = 0.25
    private let maxZoom: CGFloat = 4.0

    // MARK: - Interaction State

    private var trackingArea: NSTrackingArea?
    private var connectedEndpoints: Set<PinEndpoint> = []

    // Hover state
    private var hoverWorldPoint: CGPoint = .zero
    private var hoveredComponentID: UUID?
    private var hoveredPin: (componentID: UUID, pinID: String)?
    private var hoveredBreadboardHole: (breadboardID: UUID, holeID: String, stripID: String)?
    private var hoveredWireID: UUID?
    private var hoveredNetWires: Set<UUID> = []
    private var hoveredNetStrips: [UUID: Set<String>] = [:]
    private var hoverTooltip: String?
    private var lastReportedHoverStatus: String?

    // Drag / Pan / Marquee state
    private enum DragMode {
        case none
        case panning(startView: CGPoint, startPan: CGPoint)
        case moving(
            startWorld: CGPoint,
            startGrid: GridPoint,
            originalComponents: [UUID: GridPoint],
            originalBreadboards: [UUID: GridPoint],
            freeOffset: CGPoint,
            didMove: Bool
        )
        case marquee(startWorld: CGPoint, currentWorld: CGPoint, additive: Bool)
        case momentaryPress(componentID: UUID, startView: CGPoint, startWorld: CGPoint)
    }
    private var dragMode: DragMode = .none
    private var didRecordUndoForDrag = false
    private var isDragOverSidebar = false
    private var isSpaceHeld = false

    // Wiring state
    private var wiringStart: PinEndpoint?
    private var wiringWaypoints: [GridPoint] = []
    private var wiringPreviewEndpoint: PinEndpoint?

    // Drag-and-drop preview from sidebar
    private enum DropPayload {
        case component(typeID: String)
        case breadboard(kind: BreadboardKind)
    }
    private var activeDropPayload: DropPayload?
    private var activeDropGridPoint: GridPoint?
    private var activeDropWorldPoint: CGPoint?

    // Animation
    private var animationPhase: Double = 0
    private var animationTimer: Timer?
    private var lastTickTime: CFTimeInterval = CACurrentMediaTime()

    // MARK: - Init & Lifecycle

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        registerForDraggedTypes([.string])
    }

    deinit {
        animationTimer?.invalidate()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAnimationTimer()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func desiredCursor() -> NSCursor {
        if isSpaceHeld || tool == .pan {
            return .openHand
        }
        if tool == .wire || wiringStart != nil {
            return .crosshair
        }
        if tool == .select && displayOptions.autoWireOnNodeClick && (hoveredPin != nil || hoveredBreadboardHole != nil) {
            return .crosshair
        }
        return .arrow
    }

    private func updateCursor() {
        if case .panning = dragMode { return }
        desiredCursor().set()
    }

    private var shouldHighlightWiringNode: Bool {
        tool == .wire || wiringStart != nil || (tool == .select && displayOptions.autoWireOnNodeClick)
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: desiredCursor())
    }

    private func updateAnimationTimer() {
        if window != nil && isSimulationActive {
            if animationTimer == nil {
                lastTickTime = CACurrentMediaTime()
                let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                    self?.animationTick()
                }
                RunLoop.main.add(timer, forMode: .common)
                animationTimer = timer
            }
        } else {
            animationTimer?.invalidate()
            animationTimer = nil
            if !isSimulationActive {
                animationPhase = 0
            }
        }
    }

    private func animationTick() {
        guard isSimulationActive else {
            updateAnimationTimer()
            return
        }
        let now = CACurrentMediaTime()
        let dt = min(0.1, max(0, now - lastTickTime))
        lastTickTime = now
        animationPhase += dt
        needsDisplay = true
    }

    private func rebuildConnectedEndpointCache() {
        var set = Set<PinEndpoint>()
        for w in document.wires {
            set.insert(w.start)
            set.insert(w.end)
        }
        connectedEndpoints = set
    }

    // MARK: - Coordinate Conversion

    private func viewToWorld(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: (pt.x - panOffset.x) / zoom, y: (pt.y - panOffset.y) / zoom)
    }

    private func worldToView(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: pt.x * zoom + panOffset.x, y: pt.y * zoom + panOffset.y)
    }

    private func eventViewPoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    private func snappedGridPoint(for worldPoint: CGPoint) -> GridPoint {
        GridPoint.fromCanvasPoint(worldPoint)
    }

    private func isPointInSidebarExclusion(_ viewPoint: NSPoint) -> Bool {
        if leftSidebarInset > 0 && viewPoint.x < leftSidebarInset { return true }
        if rightSidebarInset > 0 && viewPoint.x > bounds.width - rightSidebarInset { return true }
        return false
    }

    // MARK: - Public Viewport Controls

    public func zoomBy(factor: CGFloat, anchorViewPoint: CGPoint? = nil) {
        let anchor = anchorViewPoint ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let worldBefore = viewToWorld(anchor)
        let newZoom = max(minZoom, min(maxZoom, zoom * factor))
        zoom = newZoom
        panOffset = CGPoint(
            x: anchor.x - worldBefore.x * newZoom,
            y: anchor.y - worldBefore.y * newZoom
        )
    }

    public func resetZoom() {
        let anchor = CGPoint(x: bounds.midX, y: bounds.midY)
        let worldBefore = viewToWorld(anchor)
        zoom = 1.0
        panOffset = CGPoint(x: anchor.x - worldBefore.x, y: anchor.y - worldBefore.y)
    }

    public func centerContent() {
        let content = CircuitExporter.contentBounds(for: document)
        guard !content.isEmpty else {
            panOffset = CGPoint(x: bounds.midX, y: bounds.midY)
            return
        }
        panOffset = CGPoint(
            x: bounds.midX - content.midX * zoom,
            y: bounds.midY - content.midY * zoom
        )
    }

    public func zoomToFit(animated: Bool = false) {
        guard bounds.width > 10 && bounds.height > 10 else { return }
        let content = CircuitExporter.contentBounds(for: document).insetBy(dx: -56, dy: -56)
        guard !content.isNull && content.width > 0 && content.height > 0 else {
            zoom = 1.0
            panOffset = CGPoint(x: 60, y: 60)
            return
        }
        let scaleX = bounds.width / content.width
        let scaleY = bounds.height / content.height
        let targetZoom = max(minZoom, min(1.5, min(scaleX, scaleY)))
        let targetPan = CGPoint(
            x: bounds.midX - content.midX * targetZoom,
            y: bounds.midY - content.midY * targetZoom
        )
        zoom = targetZoom
        panOffset = targetPan
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let theme = CanvasTheme.current(
            for: effectiveAppearance,
            override: displayOptions.appearanceOverride,
            accentHex: displayOptions.accentHex
        )
        let simActive = isSimulationActive
        let effectiveSnapshot: SimulationSnapshot = simActive ? snapshot : .empty
        let showVoltage = simActive && displayOptions.showVoltageColors
        let showCurrent = simActive && displayOptions.showCurrentFlow
        let renderStyle = displayOptions.renderStyle
        let wireWidth = CGFloat(max(0.8, min(10.0, displayOptions.wireThickness)))

        // Background
        ctx.setFillColor(theme.canvasBackground)
        ctx.fill(bounds)

        ctx.saveGState()
        ctx.translateBy(x: panOffset.x, y: panOffset.y)
        ctx.scaleBy(x: zoom, y: zoom)

        // Grid
        if displayOptions.showGrid && displayOptions.gridStyle != .hidden {
            drawGrid(in: ctx, theme: theme)
        }

        // Compute aligned breadboard holes during dragging/drop preview
        let alignedPoints = computeAlignedBreadboardPoints()

        // Active unsnapped drag preview offset (when displayOptions.snapToGrid == false)
        let movingCompIDs: Set<UUID>
        let movingBBIDs: Set<UUID>
        let freeMovingComps: Set<UUID>
        let freeMovingBBs: Set<UUID>
        let freeDragOffset: CGPoint
        if case .moving(_, _, let origComps, let origBBs, let offset, _) = dragMode {
            movingCompIDs = Set(origComps.keys)
            movingBBIDs = Set(origBBs.keys)
            if offset != .zero {
                freeMovingComps = movingCompIDs
                freeMovingBBs = movingBBIDs
                freeDragOffset = offset
            } else {
                freeMovingComps = []
                freeMovingBBs = []
                freeDragOffset = .zero
            }
        } else {
            movingCompIDs = []
            movingBBIDs = []
            freeMovingComps = []
            freeMovingBBs = []
            freeDragOffset = .zero
        }

        // 1. Breadboards
        for bb in document.breadboards {
            let stripIDs: Set<String>
            if displayOptions.highlightConnectedNet {
                stripIDs = hoveredNetStrips[bb.id] ?? []
            } else {
                stripIDs = []
            }
            let bbOffset = freeMovingBBs.contains(bb.id) ? freeDragOffset : .zero
            let dimForCancel = isDragOverSidebar && movingBBIDs.contains(bb.id)
            if bbOffset != .zero || dimForCancel {
                ctx.saveGState()
                if bbOffset != .zero {
                    ctx.translateBy(x: bbOffset.x, y: bbOffset.y)
                }
                if dimForCancel {
                    ctx.setAlpha(0.55)
                }
            }
            ComponentRenderer.drawBreadboard(
                bb,
                in: ctx,
                theme: theme,
                isSelected: selection.breadboardIDs.contains(bb.id),
                highlightedStripIDs: stripIDs,
                alignedWorldPoints: alignedPoints,
                nodeVoltages: effectiveSnapshot.nodeVoltages,
                showVoltageColors: showVoltage,
                showReferenceDesignators: displayOptions.showReferenceDesignators,
                isSimulating: simActive,
                renderStyle: renderStyle
            )
            if bbOffset != .zero || dimForCancel {
                ctx.restoreGState()
            }
        }

        // 2. Wires
        for wire in document.wires {
            guard let startGrid = document.worldPosition(for: wire.start),
                  let endGrid = document.worldPosition(for: wire.end) else { continue }
            let gridPts = WireRouter.route(from: startGrid, to: endGrid, style: wire.routingStyle, waypoints: wire.waypoints)
            var canvasPts = gridPts.map { $0.toCanvasPoint() }
            if freeDragOffset != .zero && !canvasPts.isEmpty {
                let startMoving = isEndpoint(wire.start, inComponents: freeMovingComps, breadboards: freeMovingBBs)
                let endMoving = isEndpoint(wire.end, inComponents: freeMovingComps, breadboards: freeMovingBBs)
                if startMoving && endMoving {
                    canvasPts = canvasPts.map { CGPoint(x: $0.x + freeDragOffset.x, y: $0.y + freeDragOffset.y) }
                } else if startMoving {
                    applyEndpointPreviewOffset(freeDragOffset, atStart: true, style: wire.routingStyle, to: &canvasPts)
                } else if endMoving {
                    applyEndpointPreviewOffset(freeDragOffset, atStart: false, style: wire.routingStyle, to: &canvasPts)
                }
            }
            let wTel = simActive ? effectiveSnapshot.wireTelemetry[wire.id] : nil
            let voltageCol = showVoltage ? wTel.map { theme.voltageColor(for: $0.voltage) } : nil

            ComponentRenderer.drawWire(
                points: canvasPts,
                style: wire.routingStyle,
                baseColor: theme.color(for: wire.color),
                voltageColor: voltageCol,
                current: wTel?.current ?? 0,
                showCurrentFlow: showCurrent,
                isSelected: selection.wireIDs.contains(wire.id),
                isHovered: hoveredWireID == wire.id,
                isNetHighlighted: displayOptions.highlightConnectedNet && hoveredNetWires.contains(wire.id),
                animationPhase: animationPhase,
                wireThickness: wireWidth,
                currentDotSpeed: displayOptions.currentDotSpeed,
                isSimulating: simActive,
                renderStyle: renderStyle,
                theme: theme,
                in: ctx
            )
        }

        // 3. Components
        for comp in document.components {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            let hPin = (hoveredPin?.componentID == comp.id) ? hoveredPin?.pinID : nil
            let compOffset = freeMovingComps.contains(comp.id) ? freeDragOffset : .zero
            let dimForCancel = isDragOverSidebar && movingCompIDs.contains(comp.id)
            if compOffset != .zero {
                ctx.saveGState()
                ctx.translateBy(x: compOffset.x, y: compOffset.y)
            }
            ComponentRenderer.drawComponent(
                comp,
                descriptor: desc,
                telemetry: effectiveSnapshot.componentTelemetry[comp.id],
                nodeVoltages: effectiveSnapshot.nodeVoltages,
                in: ctx,
                theme: theme,
                isSelected: selection.componentIDs.contains(comp.id),
                isHovered: hoveredComponentID == comp.id && hPin == nil,
                showPinLabels: displayOptions.showPinLabels,
                showReferenceDesignators: displayOptions.showReferenceDesignators,
                showComponentValues: displayOptions.showComponentValues,
                hoveredPinID: hPin,
                connectedEndpoints: connectedEndpoints,
                animationPhase: animationPhase,
                ghostAlpha: dimForCancel ? 0.55 : 1.0,
                isSimulating: simActive,
                renderStyle: renderStyle
            )
            if compOffset != .zero {
                ctx.restoreGState()
            }
        }

        // 4. Hovered wiring node glowing ring (pin or breadboard hole)
        if shouldHighlightWiringNode {
            if let hp = hoveredPin,
               let epPt = document.worldPosition(for: .componentPin(componentID: hp.componentID, pinID: hp.pinID)) {
                ComponentRenderer.drawHoveredNodeRing(at: epPt.toCanvasPoint(), isPin: true, theme: theme, in: ctx)
            } else if let hh = hoveredBreadboardHole,
                      let epPt = document.worldPosition(for: .breadboardHole(breadboardID: hh.breadboardID, holeID: hh.holeID)) {
                ComponentRenderer.drawHoveredNodeRing(at: epPt.toCanvasPoint(), isPin: false, theme: theme, in: ctx)
            }
        }

        // 5. Active wire preview
        if let startEP = wiringStart, let startGrid = document.worldPosition(for: startEP) {
            let endGrid = wiringPreviewEndpoint.flatMap { document.worldPosition(for: $0) } ?? snappedGridPoint(for: hoverWorldPoint)
            let route = WireRouter.route(from: startGrid, to: endGrid, style: displayOptions.wireRoutingStyle, waypoints: wiringWaypoints)
            ComponentRenderer.drawWire(
                points: route.map { $0.toCanvasPoint() },
                style: displayOptions.wireRoutingStyle,
                baseColor: theme.color(for: displayOptions.wireColor),
                showCurrentFlow: false,
                isPreview: true,
                wireThickness: wireWidth,
                isSimulating: false,
                renderStyle: renderStyle,
                theme: theme,
                in: ctx
            )
            // Start & endpoint ring highlights
            let startPt = startGrid.toCanvasPoint()
            ctx.setStrokeColor(theme.accentBlue.copy(alpha: 0.7) ?? theme.accentBlue)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: CGRect(x: startPt.x - 6, y: startPt.y - 6, width: 12, height: 12))

            let endPt = endGrid.toCanvasPoint()
            ctx.setStrokeColor(theme.accentBlue)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: CGRect(x: endPt.x - 7, y: endPt.y - 7, width: 14, height: 14))
        }

        // 6. Drag-and-drop ghost preview from sidebar
        drawDragPreview(in: ctx, theme: theme, renderStyle: renderStyle)

        // 7. Marquee box selection
        if case .marquee(let startW, let currW, _) = dragMode {
            let rect = CGRect(
                x: min(startW.x, currW.x),
                y: min(startW.y, currW.y),
                width: abs(currW.x - startW.x),
                height: abs(currW.y - startW.y)
            )
            let path = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(theme.selectionFill)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(theme.selectionRing)
            ctx.setLineWidth(1.2 / zoom)
            ctx.strokePath()
        }

        ctx.restoreGState()

        // 8. Status pill in screen coordinates (always crisp at any zoom)
        if isDragOverSidebar {
            drawCancelDragPill(in: ctx, theme: theme)
        } else if displayOptions.showHoverTooltips, let tooltip = hoverTooltip, wiringStart == nil {
            drawTooltipPill(tooltip, in: ctx, theme: theme)
        }
    }

    private func drawDragPreview(in ctx: CGContext, theme: CanvasTheme, renderStyle: ComponentRenderStyle) {
        guard let payload = activeDropPayload, let gridPt = activeDropGridPoint else { return }
        let ghostOffset: CGPoint
        if !displayOptions.snapToGrid, let worldPt = activeDropWorldPoint {
            let snappedPt = gridPt.toCanvasPoint()
            ghostOffset = CGPoint(x: worldPt.x - snappedPt.x, y: worldPt.y - snappedPt.y)
        } else {
            ghostOffset = .zero
        }

        let isSchematic = renderStyle == .schematic
        let outlineStroke = theme.accentBlue.copy(alpha: 0.78) ?? theme.accentBlue
        let outlineFill = theme.accentBlue.copy(alpha: 0.06) ?? theme.selectionFill

        ctx.saveGState()
        if ghostOffset != .zero {
            ctx.translateBy(x: ghostOffset.x, y: ghostOffset.y)
        }
        switch payload {
        case .component(let typeID):
            if let desc = document.descriptor(for: typeID) {
                let ghost = ComponentInstance(
                    typeID: typeID,
                    label: desc.shortPrefix,
                    position: gridPt,
                    properties: desc.defaultPropertyMap
                )
                let box = ComponentRenderer.componentWorldBounds(component: ghost, descriptor: desc).insetBy(dx: -6, dy: -6)
                let boxPath = CGPath(roundedRect: box, cornerWidth: isSchematic ? 4 : 8, cornerHeight: isSchematic ? 4 : 8, transform: nil)
                ctx.addPath(boxPath)
                ctx.setFillColor(outlineFill)
                ctx.fillPath()

                ComponentRenderer.drawComponent(
                    ghost,
                    descriptor: desc,
                    telemetry: nil,
                    in: ctx,
                    theme: theme,
                    showPinLabels: displayOptions.showPinLabels,
                    showReferenceDesignators: displayOptions.showReferenceDesignators,
                    showComponentValues: displayOptions.showComponentValues,
                    ghostAlpha: 0.85,
                    isSimulating: false,
                    renderStyle: renderStyle
                )

                ctx.addPath(boxPath)
                ctx.setStrokeColor(outlineStroke)
                ctx.setLineWidth(1.5 / zoom)
                ctx.setLineDash(phase: 0, lengths: [5 / zoom, 3.5 / zoom])
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            }
        case .breadboard(let kind):
            let ghost = BreadboardInstance(kind: kind, label: kind.shortName, position: gridPt)
            let origin = gridPt.toCanvasPoint()
            let pitch = CGFloat(CircuitMetrics.gridPitch)
            let bodyRect = CGRect(
                x: origin.x,
                y: origin.y,
                width: CGFloat(kind.spec.gridSize.width) * pitch,
                height: CGFloat(kind.spec.gridSize.height) * pitch
            )
            let outlineRect = bodyRect.insetBy(dx: -5, dy: -5)
            let outlinePath = CGPath(roundedRect: outlineRect, cornerWidth: isSchematic ? 7 : 12, cornerHeight: isSchematic ? 7 : 12, transform: nil)
            ctx.addPath(outlinePath)
            ctx.setFillColor(outlineFill)
            ctx.fillPath()

            ctx.saveGState()
            ctx.setAlpha(0.85)
            ComponentRenderer.drawBreadboard(
                ghost,
                in: ctx,
                theme: theme,
                isSelected: false,
                showReferenceDesignators: displayOptions.showReferenceDesignators,
                isSimulating: false,
                renderStyle: renderStyle
            )
            ctx.restoreGState()

            ctx.addPath(outlinePath)
            ctx.setStrokeColor(outlineStroke)
            ctx.setLineWidth(1.5 / zoom)
            ctx.setLineDash(phase: 0, lengths: [6 / zoom, 4 / zoom])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        ctx.restoreGState()
    }

    private func drawGrid(in ctx: CGContext, theme: CanvasTheme) {
        let style = displayOptions.gridStyle
        guard style != .hidden else { return }

        let pitch = CGFloat(CircuitMetrics.gridPitch)
        let interval = max(1, displayOptions.majorGridInterval)
        let topLeft = viewToWorld(CGPoint(x: bounds.minX, y: bounds.minY))
        let bottomRight = viewToWorld(CGPoint(x: bounds.maxX, y: bounds.maxY))

        let startX = Int(floor(topLeft.x / pitch)) - 1
        let endX = Int(ceil(bottomRight.x / pitch)) + 1
        let startY = Int(floor(topLeft.y / pitch)) - 1
        let endY = Int(ceil(bottomRight.y / pitch)) + 1

        switch style {
        case .hidden:
            return

        case .blueprintLines:
            // Fade minor lines smoothly when zoomed out
            let minorAlpha = max(0, min(1, (zoom - 0.35) / 0.45))

            if minorAlpha > 0.05 {
                ctx.saveGState()
                ctx.setAlpha(minorAlpha)
                ctx.setStrokeColor(theme.gridMinorLine)
                ctx.setLineWidth(0.75 / zoom)
                ctx.beginPath()
                for x in startX...endX where interval == 1 || x % interval != 0 {
                    let px = CGFloat(x) * pitch
                    ctx.move(to: CGPoint(x: px, y: topLeft.y))
                    ctx.addLine(to: CGPoint(x: px, y: bottomRight.y))
                }
                for y in startY...endY where interval == 1 || y % interval != 0 {
                    let py = CGFloat(y) * pitch
                    ctx.move(to: CGPoint(x: topLeft.x, y: py))
                    ctx.addLine(to: CGPoint(x: bottomRight.x, y: py))
                }
                ctx.strokePath()
                ctx.restoreGState()
            }

            // Major grid lines every `interval` units
            ctx.saveGState()
            ctx.setStrokeColor(theme.gridMajorLine)
            ctx.setLineWidth(1.0 / zoom)
            ctx.beginPath()
            for x in startX...endX where x % interval == 0 {
                let px = CGFloat(x) * pitch
                ctx.move(to: CGPoint(x: px, y: topLeft.y))
                ctx.addLine(to: CGPoint(x: px, y: bottomRight.y))
            }
            for y in startY...endY where y % interval == 0 {
                let py = CGFloat(y) * pitch
                ctx.move(to: CGPoint(x: topLeft.x, y: py))
                ctx.addLine(to: CGPoint(x: bottomRight.x, y: py))
            }
            ctx.strokePath()
            ctx.restoreGState()

            // Crisp dot accents at grid intersections when zoomed in enough
            if zoom >= 0.7 {
                let dotR = 1.15 / zoom
                ctx.setFillColor(theme.gridDot)
                for x in startX...endX {
                    let px = CGFloat(x) * pitch
                    for y in startY...endY {
                        let py = CGFloat(y) * pitch
                        ctx.fill(CGRect(x: px - dotR, y: py - dotR, width: dotR * 2, height: dotR * 2))
                    }
                }
            }

        case .dots:
            let showMinor = zoom >= 0.45
            let minorR = 1.1 / zoom
            let majorR = 1.9 / zoom
            if showMinor {
                ctx.setFillColor(theme.gridDot.copy(alpha: 0.55) ?? theme.gridDot)
                for x in startX...endX {
                    let px = CGFloat(x) * pitch
                    let xMajor = (x % interval == 0)
                    for y in startY...endY where !(xMajor && y % interval == 0) {
                        let py = CGFloat(y) * pitch
                        ctx.fillEllipse(in: CGRect(x: px - minorR, y: py - minorR, width: minorR * 2, height: minorR * 2))
                    }
                }
            }
            ctx.setFillColor(theme.gridDot)
            for x in startX...endX where x % interval == 0 {
                let px = CGFloat(x) * pitch
                for y in startY...endY where y % interval == 0 {
                    let py = CGFloat(y) * pitch
                    ctx.fillEllipse(in: CGRect(x: px - majorR, y: py - majorR, width: majorR * 2, height: majorR * 2))
                }
            }

        case .crosshairs:
            let armMajor = 4.2 / zoom
            let armMinor = 2.0 / zoom
            if zoom >= 0.65 {
                ctx.saveGState()
                ctx.setStrokeColor(theme.gridMinorLine)
                ctx.setLineWidth(0.8 / zoom)
                ctx.beginPath()
                for x in startX...endX {
                    let px = CGFloat(x) * pitch
                    let xMajor = (x % interval == 0)
                    for y in startY...endY where !(xMajor && y % interval == 0) {
                        let py = CGFloat(y) * pitch
                        ctx.move(to: CGPoint(x: px - armMinor, y: py))
                        ctx.addLine(to: CGPoint(x: px + armMinor, y: py))
                        ctx.move(to: CGPoint(x: px, y: py - armMinor))
                        ctx.addLine(to: CGPoint(x: px, y: py + armMinor))
                    }
                }
                ctx.strokePath()
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.setStrokeColor(theme.gridMajorLine)
            ctx.setLineWidth(1.15 / zoom)
            ctx.beginPath()
            for x in startX...endX where x % interval == 0 {
                let px = CGFloat(x) * pitch
                for y in startY...endY where y % interval == 0 {
                    let py = CGFloat(y) * pitch
                    ctx.move(to: CGPoint(x: px - armMajor, y: py))
                    ctx.addLine(to: CGPoint(x: px + armMajor, y: py))
                    ctx.move(to: CGPoint(x: px, y: py - armMajor))
                    ctx.addLine(to: CGPoint(x: px, y: py + armMajor))
                }
            }
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private func drawTooltipPill(_ text: String, in ctx: CGContext, theme: CanvasTheme) {
        let font = ComponentRenderer.cachedMonospacedFont(size: 10.5, weight: .semibold)
        let nsColor = NSColor(cgColor: theme.textPrimary) ?? .labelColor
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: nsColor]
        let size = (text as NSString).size(withAttributes: attrs)
        let cursorView = worldToView(hoverWorldPoint)
        var pillOrigin = CGPoint(x: cursorView.x + 16, y: cursorView.y - 28)
        let pillW = size.width + 18
        let pillH = size.height + 8
        if pillOrigin.x + pillW > bounds.maxX - 8 {
            pillOrigin.x = cursorView.x - pillW - 14
        }
        if pillOrigin.y < bounds.minY + 8 {
            pillOrigin.y = cursorView.y + 18
        }
        let pillRect = CGRect(x: pillOrigin.x, y: pillOrigin.y, width: pillW, height: pillH)
        let path = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.25))
        ctx.addPath(path)
        ctx.setFillColor(theme.isDark ? CGColor(red: 0.12, green: 0.15, blue: 0.21, alpha: 0.94) : CGColor(red: 1, green: 1, blue: 1, alpha: 0.94))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.addPath(path)
        ctx.setStrokeColor(theme.accentBlue.copy(alpha: 0.55) ?? theme.accentBlue)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        ComponentRenderer.drawText(text, at: CGPoint(x: pillRect.midX, y: pillRect.midY), font: font, color: theme.textPrimary, in: ctx)
    }

    private func drawCancelDragPill(in ctx: CGContext, theme: CanvasTheme) {
        let text = "Release to cancel"
        let font = ComponentRenderer.cachedMonospacedFont(size: 11.0, weight: .semibold)
        let textColor = theme.isDark
            ? CGColor(red: 1.0, green: 0.72, blue: 0.72, alpha: 1.0)
            : CGColor(red: 0.72, green: 0.12, blue: 0.14, alpha: 1.0)
        let nsColor = NSColor(cgColor: textColor) ?? .systemRed
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: nsColor]
        let size = (text as NSString).size(withAttributes: attrs)
        let pillW = size.width + 20
        let pillH = size.height + 10
        let cursorView = worldToView(hoverWorldPoint)

        let minX = (leftSidebarInset > 0 ? leftSidebarInset : bounds.minX) + 10
        let maxX = (rightSidebarInset > 0 ? bounds.maxX - rightSidebarInset : bounds.maxX) - pillW - 10
        let x = maxX >= minX ? max(minX, min(maxX, cursorView.x - pillW / 2)) : minX
        let y = max(bounds.minY + 12, min(bounds.maxY - pillH - 12, cursorView.y - pillH / 2))

        let pillRect = CGRect(x: x, y: y, width: pillW, height: pillH)
        let path = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.25))
        ctx.addPath(path)
        ctx.setFillColor(
            theme.isDark
                ? CGColor(red: 0.22, green: 0.08, blue: 0.09, alpha: 0.94)
                : CGColor(red: 1.0, green: 0.94, blue: 0.94, alpha: 0.96)
        )
        ctx.fillPath()
        ctx.restoreGState()

        ctx.addPath(path)
        ctx.setStrokeColor(
            theme.isDark
                ? CGColor(red: 0.95, green: 0.36, blue: 0.38, alpha: 0.72)
                : CGColor(red: 0.85, green: 0.20, blue: 0.22, alpha: 0.55)
        )
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        ComponentRenderer.drawText(
            text,
            at: CGPoint(x: pillRect.midX, y: pillRect.midY),
            font: font,
            color: textColor,
            in: ctx
        )
    }

    private func computeAlignedBreadboardPoints() -> Set<GridPoint> {
        var result = Set<GridPoint>()
        guard !document.breadboards.isEmpty, !isDragOverSidebar else { return result }

        var pinWorldPoints: [GridPoint] = []
        if case .moving = dragMode {
            for comp in document.components where selection.componentIDs.contains(comp.id) {
                if let desc = document.descriptor(for: comp.typeID) {
                    for pin in desc.pins {
                        pinWorldPoints.append(comp.worldPosition(for: pin))
                    }
                }
            }
        } else if case .component(let typeID) = activeDropPayload,
                  let gridPt = activeDropGridPoint,
                  let desc = document.descriptor(for: typeID) {
            let ghost = ComponentInstance(typeID: typeID, label: "", position: gridPt)
            for pin in desc.pins {
                pinWorldPoints.append(ghost.worldPosition(for: pin))
            }
        }

        for pt in pinWorldPoints {
            for bb in document.breadboards where bb.hole(atWorldPoint: pt) != nil {
                result.insert(pt)
            }
        }
        return result
    }

    // MARK: - Hit Testing

    private func localToWorld(_ local: CGPoint, origin: CGPoint, rotation: Rotation) -> CGPoint {
        switch rotation {
        case .deg0:   return CGPoint(x: origin.x + local.x, y: origin.y + local.y)
        case .deg90:  return CGPoint(x: origin.x - local.y, y: origin.y + local.x)
        case .deg180: return CGPoint(x: origin.x - local.x, y: origin.y - local.y)
        case .deg270: return CGPoint(x: origin.x + local.y, y: origin.y - local.x)
        }
    }

    private func worldToLocal(_ world: CGPoint, origin: CGPoint, rotation: Rotation) -> CGPoint {
        let dx = world.x - origin.x
        let dy = world.y - origin.y
        switch rotation {
        case .deg0:   return CGPoint(x: dx, y: dy)
        case .deg90:  return CGPoint(x: dy, y: -dx)
        case .deg180: return CGPoint(x: -dx, y: -dy)
        case .deg270: return CGPoint(x: -dy, y: dx)
        }
    }

    private func gpioIndicatorDotWorldCenter(
        for pin: PinDefinition,
        on comp: ComponentInstance,
        descriptor: ComponentDescriptor
    ) -> CGPoint? {
        guard pin.role == .gpio else { return nil }
        let pitch = ComponentRenderer.pitch
        let py = CGFloat(pin.offset.y) * pitch
        let localPt: CGPoint
        switch descriptor.symbolKind {
        case .raspberryPiHeader:
            let px = CGFloat(pin.offset.x) * pitch
            let isLeftCol = pin.offset.x == 6
            localPt = CGPoint(x: isLeftCol ? px + 9 : px - 8, y: py)
        case .raspberryPiPico, .arduinoUno, .esp32DevKit:
            let w = CGFloat(descriptor.bodySize.width) * pitch
            let isLeft = pin.offset.x == 0
            localPt = CGPoint(x: isLeft ? 10 : (w - 10), y: py)
        default:
            return nil
        }
        return localToWorld(localPt, origin: comp.position.toCanvasPoint(), rotation: comp.rotation)
    }

    private func hitTestGPIODot(worldPoint: CGPoint, tolerance: CGFloat = 7.0) -> (component: ComponentInstance, pin: PinDefinition)? {
        for comp in document.components.reversed() {
            guard let desc = document.descriptor(for: comp.typeID),
                  desc.category == .boards else {
                continue
            }
            var best: (pin: PinDefinition, dist: CGFloat)?
            for pin in desc.pins where pin.role == .gpio {
                guard let dotWorld = gpioIndicatorDotWorldCenter(for: pin, on: comp, descriptor: desc) else { continue }
                let d = hypot(worldPoint.x - dotWorld.x, worldPoint.y - dotWorld.y)
                if d <= tolerance {
                    if let current = best {
                        if d < current.dist {
                            best = (pin, d)
                        }
                    } else {
                        best = (pin, d)
                    }
                }
            }
            if let best {
                return (comp, best.pin)
            }
        }
        return nil
    }

    private func hitTestPin(worldPoint: CGPoint, tolerance: CGFloat = 10.5) -> (component: ComponentInstance, pin: PinDefinition)? {
        for comp in document.components.reversed() {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            for pin in desc.pins {
                let p = comp.worldPosition(for: pin).toCanvasPoint()
                if hypot(worldPoint.x - p.x, worldPoint.y - p.y) <= tolerance {
                    return (comp, pin)
                }
            }
        }
        return nil
    }

    private func hitTestBreadboardHole(worldPoint: CGPoint, tolerance: CGFloat = 9.0) -> (breadboard: BreadboardInstance, hole: BreadboardHole)? {
        let gp = GridPoint.fromCanvasPoint(worldPoint)
        for bb in document.breadboards.reversed() {
            if let hole = bb.hole(atWorldPoint: gp) {
                let hp = bb.worldPosition(for: hole).toCanvasPoint()
                if hypot(worldPoint.x - hp.x, worldPoint.y - hp.y) <= tolerance {
                    return (bb, hole)
                }
            }
        }
        return nil
    }

    private func hitTestComponent(worldPoint: CGPoint) -> ComponentInstance? {
        for comp in document.components.reversed() {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            let bounds = ComponentRenderer.componentWorldBounds(component: comp, descriptor: desc).insetBy(dx: -4, dy: -4)
            if bounds.contains(worldPoint) {
                return comp
            }
        }
        return nil
    }

    private func hitTestBreadboard(worldPoint: CGPoint) -> BreadboardInstance? {
        for bb in document.breadboards.reversed() {
            let origin = bb.position.toCanvasPoint()
            let rect = CGRect(
                x: origin.x,
                y: origin.y,
                width: CGFloat(bb.spec.gridSize.width) * ComponentRenderer.pitch,
                height: CGFloat(bb.spec.gridSize.height) * ComponentRenderer.pitch
            )
            if rect.contains(worldPoint) {
                return bb
            }
        }
        return nil
    }

    private func hitTestWire(worldPoint: CGPoint, tolerance: CGFloat = 7.0) -> Wire? {
        for wire in document.wires.reversed() {
            guard let startGrid = document.worldPosition(for: wire.start),
                  let endGrid = document.worldPosition(for: wire.end) else { continue }
            let pts = WireRouter.route(from: startGrid, to: endGrid, style: wire.routingStyle, waypoints: wire.waypoints).map { $0.toCanvasPoint() }
            if wire.routingStyle == .jumperCurved && pts.count == 2 {
                let a = pts[0]
                let b = pts[1]
                let dist = hypot(b.x - a.x, b.y - a.y)
                let lift = min(56.0, max(16.0, dist * 0.24))
                let ctrl = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - lift)
                var prev = a
                for i in 1...16 {
                    let t = CGFloat(i) / 16.0
                    let mt = 1 - t
                    let cur = CGPoint(
                        x: mt * mt * a.x + 2 * mt * t * ctrl.x + t * t * b.x,
                        y: mt * mt * a.y + 2 * mt * t * ctrl.y + t * t * b.y
                    )
                    if distanceFromPoint(worldPoint, toSegment: prev, cur) <= tolerance {
                        return wire
                    }
                    prev = cur
                }
            } else {
                for i in 0..<(pts.count - 1) {
                    if distanceFromPoint(worldPoint, toSegment: pts[i], pts[i + 1]) <= tolerance {
                        return wire
                    }
                }
            }
        }
        return nil
    }

    private func distanceFromPoint(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lenSq = abx * abx + aby * aby
        if lenSq < 0.0001 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * abx + (p.y - a.y) * aby) / lenSq))
        return hypot(p.x - (a.x + t * abx), p.y - (a.y + t * aby))
    }

    // MARK: - Mouse & Scroll Events

    public override func mouseMoved(with event: NSEvent) {
        let wp = viewToWorld(eventViewPoint(event))
        hoverWorldPoint = wp
        updateHoverState(at: wp)
        if wiringStart != nil {
            updateWiringPreviewEndpoint(at: wp)
            needsDisplay = true
        }
    }

    public override func mouseExited(with event: NSEvent) {
        hoveredComponentID = nil
        hoveredPin = nil
        hoveredBreadboardHole = nil
        hoveredWireID = nil
        hoveredNetWires.removeAll()
        hoveredNetStrips.removeAll()
        hoverTooltip = nil
        reportHover(nil)
        updateCursor()
        needsDisplay = true
    }

    private func updateHoverState(at wp: CGPoint) {
        let simActive = isSimulationActive
        if let pinHit = hitTestPin(worldPoint: wp) {
            hoveredPin = (pinHit.component.id, pinHit.pin.id)
            hoveredComponentID = pinHit.component.id
            // Still highlight the underlying breadboard's connected copper strip on occupied holes.
            if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
                hoveredBreadboardHole = (holeHit.breadboard.id, holeHit.hole.id, holeHit.hole.stripID)
            } else {
                hoveredBreadboardHole = nil
            }
            hoveredWireID = nil
            recomputeHoveredNet()
            let nodePt = pinHit.component.worldPosition(for: pinHit.pin)
            let v = simActive ? (snapshot.componentTelemetry[pinHit.component.id]?.pinVoltages[pinHit.pin.id] ?? snapshot.nodeVoltages[nodePt]) : nil
            let tip: String
            if let v {
                tip = "\(pinHit.component.label).\(pinHit.pin.label) • \(String(format: "%.2f V", v))"
            } else {
                tip = "\(pinHit.component.label).\(pinHit.pin.label)"
            }
            hoverTooltip = tip
            reportHover(tip)
            updateCursor()
            needsDisplay = true
            return
        }

        if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
            hoveredBreadboardHole = (holeHit.breadboard.id, holeHit.hole.id, holeHit.hole.stripID)
            hoveredPin = nil
            hoveredComponentID = nil
            hoveredWireID = nil
            recomputeHoveredNet()
            let nodePt = holeHit.breadboard.worldPosition(for: holeHit.hole)
            let tip: String
            if simActive, let v = snapshot.nodeVoltages[nodePt] {
                tip = "\(holeHit.breadboard.label).\(holeHit.hole.displayLabel) • \(String(format: "%.2f V", v))"
            } else {
                tip = "\(holeHit.breadboard.label).\(holeHit.hole.displayLabel)"
            }
            hoverTooltip = tip
            reportHover(tip)
            updateCursor()
            needsDisplay = true
            return
        }

        if let comp = hitTestComponent(worldPoint: wp) {
            hoveredComponentID = comp.id
            hoveredPin = nil
            hoveredBreadboardHole = nil
            hoveredWireID = nil
            hoveredNetWires.removeAll()
            hoveredNetStrips.removeAll()
            if simActive, let tel = snapshot.componentTelemetry[comp.id], abs(tel.current) > 1e-6 || abs(tel.voltageDrop) > 1e-4 {
                let tip = "\(comp.label) • \(String(format: "%.2f V", tel.voltageDrop)) • \(EngineeringFormatter.format(tel.current, unit: "A", precision: 1))"
                hoverTooltip = tip
                reportHover(tip)
            } else {
                hoverTooltip = nil
                reportHover(comp.label)
            }
            updateCursor()
            needsDisplay = true
            return
        }

        if let wire = hitTestWire(worldPoint: wp) {
            hoveredWireID = wire.id
            hoveredComponentID = nil
            hoveredPin = nil
            hoveredBreadboardHole = nil
            recomputeHoveredNet()
            if simActive, let tel = snapshot.wireTelemetry[wire.id] {
                let tip = "Wire • \(String(format: "%.2f V", tel.voltage)) • \(EngineeringFormatter.format(tel.current, unit: "A", precision: 1))"
                hoverTooltip = tip
                reportHover(tip)
            } else {
                hoverTooltip = nil
                reportHover("Wire (\(wire.color.rawValue))")
            }
            updateCursor()
            needsDisplay = true
            return
        }

        if hoveredComponentID != nil || hoveredPin != nil || hoveredBreadboardHole != nil || hoveredWireID != nil || hoverTooltip != nil || !hoveredNetWires.isEmpty || !hoveredNetStrips.isEmpty {
            hoveredComponentID = nil
            hoveredPin = nil
            hoveredBreadboardHole = nil
            hoveredWireID = nil
            hoveredNetWires.removeAll()
            hoveredNetStrips.removeAll()
            hoverTooltip = nil
            reportHover(nil)
            updateCursor()
            needsDisplay = true
        }
    }

    private func recomputeHoveredNet() {
        hoveredNetWires.removeAll()
        hoveredNetStrips.removeAll()
        guard displayOptions.highlightConnectedNet else { return }

        var seedPoints = Set<GridPoint>()
        if let hp = hoveredPin,
           let pt = document.worldPosition(for: .componentPin(componentID: hp.componentID, pinID: hp.pinID)) {
            seedPoints.insert(pt)
        }
        if let hh = hoveredBreadboardHole {
            hoveredNetStrips[hh.breadboardID, default: []].insert(hh.stripID)
            if let bb = document.breadboards.first(where: { $0.id == hh.breadboardID }) {
                for h in bb.spec.holes where h.stripID == hh.stripID {
                    seedPoints.insert(bb.worldPosition(for: h))
                }
            }
        }
        if let wireID = hoveredWireID,
           let wire = document.wires.first(where: { $0.id == wireID }) {
            hoveredNetWires.insert(wire.id)
            if let a = document.worldPosition(for: wire.start) { seedPoints.insert(a) }
            if let b = document.worldPosition(for: wire.end) { seedPoints.insert(b) }
        }
        guard !seedPoints.isEmpty else { return }

        // BFS over wires & breadboard strips
        var visitedPoints = seedPoints
        var queue = Array(seedPoints)
        var head = 0
        while head < queue.count {
            let pt = queue[head]
            head += 1

            for bb in document.breadboards {
                if let hole = bb.hole(atWorldPoint: pt) {
                    if hoveredNetStrips[bb.id, default: []].insert(hole.stripID).inserted {
                        for h in bb.spec.holes where h.stripID == hole.stripID {
                            let wp = bb.worldPosition(for: h)
                            if visitedPoints.insert(wp).inserted {
                                queue.append(wp)
                            }
                        }
                    }
                }
            }

            for wire in document.wires {
                guard let a = document.worldPosition(for: wire.start),
                      let b = document.worldPosition(for: wire.end) else { continue }
                if a == pt || b == pt {
                    hoveredNetWires.insert(wire.id)
                    let other = (a == pt) ? b : a
                    if visitedPoints.insert(other).inserted {
                        queue.append(other)
                    }
                }
            }
        }
    }

    private func reportHover(_ status: String?) {
        if lastReportedHoverStatus != status {
            lastReportedHoverStatus = status
            callbacks.onHoverStatusChange?(status)
        }
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        didRecordUndoForDrag = false
        isDragOverSidebar = false
        let vp = eventViewPoint(event)
        let wp = viewToWorld(vp)
        hoverWorldPoint = wp
        let shift = event.modifierFlags.contains(.shift)

        // Pan mode or Space-drag
        if tool == .pan || isSpaceHeld {
            dragMode = .panning(startView: vp, startPan: panOffset)
            NSCursor.closedHand.push()
            return
        }

        // Check active wiring continuation first
        if let startEP = wiringStart {
            if let pinHit = hitTestPin(worldPoint: wp) {
                let endEP = PinEndpoint.componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id)
                if endEP != startEP {
                    finishWire(from: startEP, to: endEP)
                }
                return
            }
            if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
                let endEP = PinEndpoint.breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id)
                if endEP != startEP {
                    finishWire(from: startEP, to: endEP)
                }
                return
            }
            // Add waypoint on empty click while wiring
            wiringWaypoints.append(snappedGridPoint(for: wp))
            needsDisplay = true
            return
        }

        // In .select mode, hit-test Raspberry Pi GPIO indicator dots BEFORE pin hit-testing
        // so clicking a dot toggles GPIO mode cleanly without starting a wire.
        if tool != .wire, let gpioHit = hitTestGPIODot(worldPoint: wp, tolerance: 7.0) {
            let key = "mode_\(gpioHit.pin.id)"
            let fallback = document.descriptor(for: gpioHit.component.typeID)?.defaultPropertyMap[key]?.stringValue ?? "LOW"
            let curr = gpioHit.component.stringProperty(key, default: fallback)
            let order = ["LOW", "HIGH", "BLINK", "INPUT"]
            let next = order[((order.firstIndex(of: curr) ?? 0) + 1) % order.count]
            triggerToggle(compID: gpioHit.component.id, propertyKey: key, fallbackValue: .string(next))
            return
        }

        // Click on pin starts wire (always in .wire mode, and in .select mode when autoWireOnNodeClick is enabled)
        if tool == .wire || displayOptions.autoWireOnNodeClick, let pinHit = hitTestPin(worldPoint: wp) {
            beginWire(from: .componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id))
            return
        }

        // In .wire mode, breadboard holes also start wires immediately
        if tool == .wire {
            if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
                beginWire(from: .breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id))
            } else {
                beginWire(from: .gridJunction(snappedGridPoint(for: wp)))
            }
            return
        }

        // Component selection / drag / momentary pushbutton press
        if let comp = hitTestComponent(worldPoint: wp) {
            if comp.typeID == "pushbutton" {
                setSelection(CanvasSelection(componentIDs: [comp.id]))
                mutateComponentProperty(id: comp.id, key: "closed", value: .bool(true), recordUndo: false)
                dragMode = .momentaryPress(componentID: comp.id, startView: vp, startWorld: wp)
                return
            }

            if !shift && !selection.componentIDs.contains(comp.id) {
                setSelection(CanvasSelection(componentIDs: [comp.id]))
            } else if shift {
                var newSel = selection
                if newSel.componentIDs.contains(comp.id) {
                    newSel.componentIDs.remove(comp.id)
                } else {
                    newSel.componentIDs.insert(comp.id)
                }
                setSelection(newSel)
            }

            let orig = collectDragOriginals(
                componentIDs: selection.componentIDs,
                breadboardIDs: selection.breadboardIDs
            )
            dragMode = .moving(
                startWorld: wp,
                startGrid: snappedGridPoint(for: wp),
                originalComponents: orig.components,
                originalBreadboards: orig.breadboards,
                freeOffset: .zero,
                didMove: false
            )
            return
        }

        // Check wire click
        if let wire = hitTestWire(worldPoint: wp) {
            var newSel = shift ? selection : CanvasSelection()
            if shift && newSel.wireIDs.contains(wire.id) {
                newSel.wireIDs.remove(wire.id)
            } else {
                newSel.wireIDs.insert(wire.id)
            }
            setSelection(newSel)
            return
        }

        // Breadboard hole click in .select mode starts a jumper wire immediately when autoWireOnNodeClick is enabled
        if displayOptions.autoWireOnNodeClick, let holeHit = hitTestBreadboardHole(worldPoint: wp) {
            beginWire(from: .breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id))
            return
        }

        // Breadboard body click selects & drags breadboard (plus plugged-in components)
        if let bb = hitTestBreadboard(worldPoint: wp) {
            if !shift && !selection.breadboardIDs.contains(bb.id) {
                setSelection(CanvasSelection(breadboardIDs: [bb.id]))
            } else if shift {
                var newSel = selection
                if newSel.breadboardIDs.contains(bb.id) {
                    newSel.breadboardIDs.remove(bb.id)
                } else {
                    newSel.breadboardIDs.insert(bb.id)
                }
                setSelection(newSel)
            }
            let orig = collectDragOriginals(
                componentIDs: selection.componentIDs,
                breadboardIDs: selection.breadboardIDs
            )
            dragMode = .moving(
                startWorld: wp,
                startGrid: snappedGridPoint(for: wp),
                originalComponents: orig.components,
                originalBreadboards: orig.breadboards,
                freeOffset: .zero,
                didMove: false
            )
            return
        }

        // Empty canvas drag -> Marquee box selection
        if !shift {
            setSelection(CanvasSelection())
        }
        dragMode = .marquee(startWorld: wp, currentWorld: wp, additive: shift)
    }

    public override func mouseDragged(with event: NSEvent) {
        let vp = eventViewPoint(event)
        let wp = viewToWorld(vp)
        hoverWorldPoint = wp

        // Support drag-to-wire preview while dragging out from a pin or breadboard hole
        if case .none = dragMode, wiringStart != nil {
            updateHoverState(at: wp)
            updateWiringPreviewEndpoint(at: wp)
            needsDisplay = true
            return
        }

        switch dragMode {
        case .panning(let startView, let startPan):
            panOffset = CGPoint(x: startPan.x + (vp.x - startView.x), y: startPan.y + (vp.y - startView.y))

        case .moving(let startWorld, let startGrid, let origComps, let origBBs, _, let prevDidMove):
            applyMoveDrag(
                toView: vp,
                toWorld: wp,
                startWorld: startWorld,
                startGrid: startGrid,
                origComps: origComps,
                origBBs: origBBs,
                prevDidMove: prevDidMove
            )

        case .marquee(let startW, _, let additive):
            dragMode = .marquee(startWorld: startW, currentWorld: wp, additive: additive)
            needsDisplay = true

        case .momentaryPress(let compID, let startView, let startWorld):
            if hypot(vp.x - startView.x, vp.y - startView.y) > 5.0 {
                // Release momentary press and transition seamlessly into moving the pushbutton
                mutateComponentProperty(id: compID, key: "closed", value: .bool(false), recordUndo: false)
                let startGrid = snappedGridPoint(for: startWorld)
                let orig = collectDragOriginals(componentIDs: [compID], breadboardIDs: [])
                dragMode = .moving(
                    startWorld: startWorld,
                    startGrid: startGrid,
                    originalComponents: orig.components,
                    originalBreadboards: orig.breadboards,
                    freeOffset: .zero,
                    didMove: false
                )
                applyMoveDrag(
                    toView: vp,
                    toWorld: wp,
                    startWorld: startWorld,
                    startGrid: startGrid,
                    origComps: orig.components,
                    origBBs: orig.breadboards,
                    prevDidMove: false
                )
            }

        case .none:
            break
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let vp = eventViewPoint(event)
        let wp = viewToWorld(vp)

        defer {
            dragMode = .none
            didRecordUndoForDrag = false
            isDragOverSidebar = false
            needsDisplay = true
        }

        // Drag-to-wire: releasing over a different pin or breadboard hole completes the wire in one gesture.
        if case .none = dragMode, let startEP = wiringStart {
            if let pinHit = hitTestPin(worldPoint: wp) {
                let endEP = PinEndpoint.componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id)
                if endEP != startEP {
                    finishWire(from: startEP, to: endEP)
                }
                return
            }
            if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
                let endEP = PinEndpoint.breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id)
                if endEP != startEP {
                    finishWire(from: startEP, to: endEP)
                }
                return
            }
        }

        switch dragMode {
        case .panning:
            NSCursor.pop()

        case .moving(_, _, let origComps, let origBBs, let freeOffset, let didMove):
            if isPointInSidebarExclusion(vp) {
                let restored = restoreOriginalPositions(origComps: origComps, origBBs: origBBs)
                if restored != document {
                    document = restored
                }
                callbacks.onDocumentChange(restored, false)
            } else if freeOffset != .zero {
                let pitch = CGFloat(CircuitMetrics.gridPitch)
                let dx = Int((freeOffset.x / pitch).rounded())
                let dy = Int((freeOffset.y / pitch).rounded())
                if dx != 0 || dy != 0 {
                    applyMovedPositions(origComps: origComps, origBBs: origBBs, dx: dx, dy: dy)
                } else if didMove {
                    callbacks.onDocumentChange(document, false)
                }
            } else if didMove {
                callbacks.onDocumentChange(document, false)
            } else if let comp = hitTestComponent(worldPoint: wp) {
                handleInteractiveClick(on: comp, worldPoint: wp)
            }

        case .marquee(let startW, let endW, let additive):
            let rect = CGRect(
                x: min(startW.x, endW.x),
                y: min(startW.y, endW.y),
                width: abs(endW.x - startW.x),
                height: abs(endW.y - startW.y)
            )
            if rect.width > 4 || rect.height > 4 {
                var newSel = additive ? selection : CanvasSelection()
                for comp in document.components {
                    guard let desc = document.descriptor(for: comp.typeID) else { continue }
                    if rect.intersects(ComponentRenderer.componentWorldBounds(component: comp, descriptor: desc)) {
                        newSel.componentIDs.insert(comp.id)
                    }
                }
                for bb in document.breadboards {
                    let origin = bb.position.toCanvasPoint()
                    let bbRect = CGRect(
                        x: origin.x,
                        y: origin.y,
                        width: CGFloat(bb.spec.gridSize.width) * ComponentRenderer.pitch,
                        height: CGFloat(bb.spec.gridSize.height) * ComponentRenderer.pitch
                    )
                    // Require full containment so marquee selection doesn't accidentally grab breadboards.
                    if rect.contains(bbRect) {
                        newSel.breadboardIDs.insert(bb.id)
                    }
                }
                setSelection(newSel)
            }

        case .momentaryPress(let compID, _, _):
            mutateComponentProperty(id: compID, key: "closed", value: .bool(false), recordUndo: false)

        case .none:
            break
        }
    }

    public override func otherMouseDown(with event: NSEvent) {
        // Middle mouse button pans
        if event.buttonNumber == 2 {
            let vp = eventViewPoint(event)
            dragMode = .panning(startView: vp, startPan: panOffset)
            NSCursor.closedHand.push()
        }
    }

    public override func otherMouseDragged(with event: NSEvent) {
        if case .panning(let startView, let startPan) = dragMode {
            let vp = eventViewPoint(event)
            panOffset = CGPoint(x: startPan.x + (vp.x - startView.x), y: startPan.y + (vp.y - startView.y))
        }
    }

    public override func otherMouseUp(with event: NSEvent) {
        if case .panning = dragMode {
            NSCursor.pop()
            dragMode = .none
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        if wiringStart != nil {
            cancelWiring()
            return
        }
        let vp = eventViewPoint(event)
        let wp = viewToWorld(vp)
        if let comp = hitTestComponent(worldPoint: wp), !selection.componentIDs.contains(comp.id) {
            setSelection(CanvasSelection(componentIDs: [comp.id]))
        }
        let menu = makeContextMenu()
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    public override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command) {
            let sensitivity = max(0.1, min(4.0, displayOptions.zoomSensitivity))
            let deltaY = displayOptions.invertScrollZoom ? event.scrollingDeltaY : -event.scrollingDeltaY
            let factor = pow(1.0 + 0.008 * sensitivity, deltaY)
            zoomBy(factor: CGFloat(factor), anchorViewPoint: eventViewPoint(event))
        } else {
            panOffset = CGPoint(
                x: panOffset.x + event.scrollingDeltaX,
                y: panOffset.y + event.scrollingDeltaY
            )
        }
    }

    public override func magnify(with event: NSEvent) {
        let sensitivity = max(0.1, min(4.0, displayOptions.zoomSensitivity))
        let factor = max(0.5, min(2.0, 1.0 + event.magnification * sensitivity))
        zoomBy(factor: factor, anchorViewPoint: eventViewPoint(event))
    }

    // MARK: - Keyboard Events

    public override func keyDown(with event: NSEvent) {
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch event.keyCode {
        case 53: // Escape
            if wiringStart != nil {
                cancelWiring()
            } else if !selection.isEmpty {
                setSelection(CanvasSelection())
            }
        case 51, 117: // Delete / Forward Delete
            deleteSelection()
        case 49: // Space
            if !isSpaceHeld {
                isSpaceHeld = true
                window?.invalidateCursorRects(for: self)
                updateCursor()
            }
        default:
            let hasModifiers = event.modifierFlags.contains(.command)
                || event.modifierFlags.contains(.control)
                || event.modifierFlags.contains(.option)
            if !hasModifiers {
                switch chars {
                case "v":
                    callbacks.onToolChange?(.select)
                    return
                case "w":
                    callbacks.onToolChange?(.wire)
                    return
                case "h":
                    callbacks.onToolChange?(.pan)
                    return
                case "r" where !selection.componentIDs.isEmpty:
                    rotateSelectedComponents(clockwise: !event.modifierFlags.contains(.shift))
                    return
                default:
                    break
                }
            }
            super.keyDown(with: event)
        }
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpaceHeld = false
            window?.invalidateCursorRects(for: self)
            updateCursor()
        } else {
            super.keyUp(with: event)
        }
    }

    // MARK: - Drag and Drop Destination

    private func clearDropPreview() {
        activeDropPayload = nil
        activeDropGridPoint = nil
        activeDropWorldPoint = nil
        needsDisplay = true
    }

    private func suppressSystemDragImage(for sender: NSDraggingInfo) {
        sender.animatesToDestination = false
        sender.enumerateDraggingItems(options: [], for: self, classes: [NSString.self], searchOptions: [:]) { item, _, _ in
            item.setDraggingFrame(.zero, contents: nil)
        }
    }

    private func centeredDropWorldPoint(for payload: DropPayload, cursorWorldPoint worldPt: CGPoint) -> CGPoint {
        let pitch = CGFloat(CircuitMetrics.gridPitch)
        switch payload {
        case .component(let typeID):
            guard let desc = document.descriptor(for: typeID) else { return worldPt }
            return CGPoint(
                x: worldPt.x - CGFloat(desc.bodySize.width) * pitch / 2.0,
                y: worldPt.y - CGFloat(desc.bodySize.height) * pitch / 2.0
            )
        case .breadboard(let kind):
            let spec = kind.spec
            return CGPoint(
                x: worldPt.x - CGFloat(spec.gridSize.width) * pitch / 2.0,
                y: worldPt.y - CGFloat(spec.gridSize.height) * pitch / 2.0
            )
        }
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let payload = parseDropPayload(sender) else { return [] }
        let localPt = convert(sender.draggingLocation, from: nil)
        if isPointInSidebarExclusion(localPt) {
            clearDropPreview()
            return []
        }
        suppressSystemDragImage(for: sender)
        let wp = viewToWorld(localPt)
        let centeredWorld = centeredDropWorldPoint(for: payload, cursorWorldPoint: wp)
        activeDropPayload = payload
        activeDropWorldPoint = centeredWorld
        activeDropGridPoint = snappedGridPoint(for: centeredWorld)
        needsDisplay = true
        return .copy
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let payload = activeDropPayload ?? parseDropPayload(sender) else { return [] }
        let localPt = convert(sender.draggingLocation, from: nil)
        if isPointInSidebarExclusion(localPt) {
            clearDropPreview()
            return []
        }
        suppressSystemDragImage(for: sender)
        let wp = viewToWorld(localPt)
        let centeredWorld = centeredDropWorldPoint(for: payload, cursorWorldPoint: wp)
        activeDropPayload = payload
        activeDropWorldPoint = centeredWorld
        activeDropGridPoint = snappedGridPoint(for: centeredWorld)
        needsDisplay = true
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        clearDropPreview()
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer {
            clearDropPreview()
        }
        guard let payload = parseDropPayload(sender) else { return false }
        let localPt = convert(sender.draggingLocation, from: nil)
        if isPointInSidebarExclusion(localPt) {
            clearDropPreview()
            return false
        }
        let wp = viewToWorld(localPt)
        let centeredWorld = centeredDropWorldPoint(for: payload, cursorWorldPoint: wp)
        let gp = snappedGridPoint(for: centeredWorld)
        switch payload {
        case .component(let typeID):
            callbacks.onDropComponent(typeID, gp)
            return true
        case .breadboard(let kind):
            callbacks.onDropBreadboard(kind, gp)
            return true
        }
    }

    private func parseDropPayload(_ sender: NSDraggingInfo) -> DropPayload? {
        guard let raw = sender.draggingPasteboard.string(forType: .string) else { return nil }
        if raw.hasPrefix("component:") {
            return .component(typeID: String(raw.dropFirst("component:".count)))
        } else if raw.hasPrefix("breadboard:") {
            let kindRaw = String(raw.dropFirst("breadboard:".count))
            if let kind = BreadboardKind(rawValue: kindRaw) {
                return .breadboard(kind: kind)
            }
        }
        return nil
    }

    // MARK: - Drag & Wiring Helpers

    private func collectDragOriginals(
        componentIDs: Set<UUID>,
        breadboardIDs: Set<UUID>
    ) -> (components: [UUID: GridPoint], breadboards: [UUID: GridPoint]) {
        var origBBs: [UUID: GridPoint] = [:]
        var draggedBBs: [BreadboardInstance] = []
        for bb in document.breadboards where breadboardIDs.contains(bb.id) {
            origBBs[bb.id] = bb.position
            draggedBBs.append(bb)
        }

        var origComps: [UUID: GridPoint] = [:]
        for comp in document.components {
            if componentIDs.contains(comp.id) {
                origComps[comp.id] = comp.position
            } else if !draggedBBs.isEmpty, let desc = document.descriptor(for: comp.typeID) {
                let pluggedIn = desc.pins.contains { pin in
                    let pinGrid = comp.worldPosition(for: pin)
                    return draggedBBs.contains { $0.hole(atWorldPoint: pinGrid) != nil }
                }
                if pluggedIn {
                    origComps[comp.id] = comp.position
                }
            }
        }
        return (origComps, origBBs)
    }

    private func applyMoveDrag(
        toView vp: CGPoint,
        toWorld wp: CGPoint,
        startWorld: CGPoint,
        startGrid: GridPoint,
        origComps: [UUID: GridPoint],
        origBBs: [UUID: GridPoint],
        prevDidMove: Bool
    ) {
        if isPointInSidebarExclusion(vp) {
            isDragOverSidebar = true
            let restored = restoreOriginalPositions(origComps: origComps, origBBs: origBBs)
            if restored != document {
                document = restored
                callbacks.onDocumentChange(restored, false)
            }
            dragMode = .moving(
                startWorld: startWorld,
                startGrid: startGrid,
                originalComponents: origComps,
                originalBreadboards: origBBs,
                freeOffset: .zero,
                didMove: prevDidMove
            )
            needsDisplay = true
            return
        }

        if isDragOverSidebar {
            isDragOverSidebar = false
            needsDisplay = true
        }

        if displayOptions.snapToGrid {
            let currGrid = snappedGridPoint(for: wp)
            let dx = currGrid.x - startGrid.x
            let dy = currGrid.y - startGrid.y
            if dx == 0 && dy == 0 {
                // Ensure items are at original positions if dragged straight back to start cell
                let restored = restoreOriginalPositions(origComps: origComps, origBBs: origBBs)
                if restored != document {
                    document = restored
                    callbacks.onDocumentChange(restored, false)
                }
                return
            }
            applyMovedPositions(origComps: origComps, origBBs: origBBs, dx: dx, dy: dy)
            dragMode = .moving(
                startWorld: startWorld,
                startGrid: startGrid,
                originalComponents: origComps,
                originalBreadboards: origBBs,
                freeOffset: .zero,
                didMove: true
            )
        } else {
            let offset = CGPoint(x: wp.x - startWorld.x, y: wp.y - startWorld.y)
            let moved = prevDidMove || hypot(offset.x, offset.y) > 3.0
            dragMode = .moving(
                startWorld: startWorld,
                startGrid: startGrid,
                originalComponents: origComps,
                originalBreadboards: origBBs,
                freeOffset: offset,
                didMove: moved
            )
            needsDisplay = true
        }
    }

    private func restoreOriginalPositions(
        origComps: [UUID: GridPoint],
        origBBs: [UUID: GridPoint]
    ) -> CircuitDocument {
        var restored = document
        for i in restored.components.indices {
            if let orig = origComps[restored.components[i].id] {
                restored.components[i].position = orig
            }
        }
        for i in restored.breadboards.indices {
            if let orig = origBBs[restored.breadboards[i].id] {
                restored.breadboards[i].position = orig
            }
        }
        return restored
    }

    private func applyMovedPositions(
        origComps: [UUID: GridPoint],
        origBBs: [UUID: GridPoint],
        dx: Int,
        dy: Int
    ) {
        var updated = document
        for i in updated.components.indices {
            if let orig = origComps[updated.components[i].id] {
                updated.components[i].position = GridPoint(x: orig.x + dx, y: orig.y + dy)
            }
        }
        for i in updated.breadboards.indices {
            if let orig = origBBs[updated.breadboards[i].id] {
                updated.breadboards[i].position = GridPoint(x: orig.x + dx, y: orig.y + dy)
            }
        }
        if !didRecordUndoForDrag {
            callbacks.onBeginUndoGroup?()
            didRecordUndoForDrag = true
        }
        document = updated
        callbacks.onDocumentChange(updated, false)
    }

    private func isEndpoint(
        _ endpoint: PinEndpoint,
        inComponents compIDs: Set<UUID>,
        breadboards bbIDs: Set<UUID>
    ) -> Bool {
        switch endpoint {
        case .componentPin(let compID, _): return compIDs.contains(compID)
        case .breadboardHole(let bbID, _): return bbIDs.contains(bbID)
        case .gridJunction: return false
        }
    }

    private func applyEndpointPreviewOffset(
        _ offset: CGPoint,
        atStart: Bool,
        style: WireRoutingStyle,
        to points: inout [CGPoint]
    ) {
        guard !points.isEmpty else { return }
        if atStart {
            if style == .orthogonal && points.count >= 3 {
                let firstVert = abs(points[1].x - points[0].x) < 0.5
                points[0].x += offset.x
                points[0].y += offset.y
                if firstVert {
                    points[1].x += offset.x
                } else {
                    points[1].y += offset.y
                }
            } else {
                points[0].x += offset.x
                points[0].y += offset.y
            }
        } else {
            let last = points.count - 1
            if style == .orthogonal && points.count >= 3 {
                let lastVert = abs(points[last].x - points[last - 1].x) < 0.5
                points[last].x += offset.x
                points[last].y += offset.y
                if lastVert {
                    points[last - 1].x += offset.x
                } else {
                    points[last - 1].y += offset.y
                }
            } else {
                points[last].x += offset.x
                points[last].y += offset.y
            }
        }
    }

    private func updateWiringPreviewEndpoint(at wp: CGPoint) {
        if let pinHit = hitTestPin(worldPoint: wp) {
            wiringPreviewEndpoint = .componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id)
        } else if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
            wiringPreviewEndpoint = .breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id)
        } else {
            wiringPreviewEndpoint = nil
        }
    }

    // MARK: - Interactive Controls & Mutations

    private func beginWire(from endpoint: PinEndpoint) {
        wiringStart = endpoint
        wiringWaypoints = []
        wiringPreviewEndpoint = nil
        window?.invalidateCursorRects(for: self)
        updateCursor()
        needsDisplay = true
    }

    private func finishWire(from start: PinEndpoint, to end: PinEndpoint) {
        let wire = Wire(
            start: start,
            end: end,
            color: displayOptions.wireColor,
            routingStyle: displayOptions.wireRoutingStyle,
            waypoints: wiringWaypoints
        )
        var updated = document
        updated.wires.append(wire)
        document = updated
        callbacks.onDocumentChange(updated, true)
        cancelWiring()
    }

    private func cancelWiring() {
        wiringStart = nil
        wiringWaypoints = []
        wiringPreviewEndpoint = nil
        window?.invalidateCursorRects(for: self)
        updateCursor()
        needsDisplay = true
    }

    private func handleInteractiveClick(on comp: ComponentInstance, worldPoint: CGPoint) {
        guard let desc = document.descriptor(for: comp.typeID), desc.isInteractive else { return }

        switch desc.symbolKind {
        case .switchSPST:
            let next = !comp.boolProperty("closed", default: true)
            triggerToggle(compID: comp.id, propertyKey: "closed", fallbackValue: .bool(next))

        case .pirSensor:
            let next = !comp.boolProperty("motionDetected", default: false)
            triggerToggle(compID: comp.id, propertyKey: "motionDetected", fallbackValue: .bool(next))

        case .hallSensor:
            let next = !comp.boolProperty("magnetPresent", default: false)
            triggerToggle(compID: comp.id, propertyKey: "magnetPresent", fallbackValue: .bool(next))

        case .joystick:
            let next = !comp.boolProperty("pressed", default: false)
            triggerToggle(compID: comp.id, propertyKey: "pressed", fallbackValue: .bool(next))

        case .rotaryEncoder:
            let next = comp.intProperty("position", default: 0) + 1
            triggerToggle(compID: comp.id, propertyKey: "position", fallbackValue: .int(next))

        case .switchSPDT:
            let curr = comp.stringProperty("position", default: "A")
            let next = curr == "A" ? "B" : "A"
            triggerToggle(compID: comp.id, propertyKey: "position", fallbackValue: .string(next))

        case .fuse:
            let blown = comp.boolProperty("blown", default: false)
            let telemetryBlown = snapshot.componentTelemetry[comp.id]?.isBlown == true
            if blown || telemetryBlown {
                triggerToggle(compID: comp.id, propertyKey: "blown", fallbackValue: .bool(false))
            }

        case .dipSwitch4:
            let localPt = worldToLocal(worldPoint, origin: comp.position.toCanvasPoint(), rotation: comp.rotation)
            let localX = localPt.x / ComponentRenderer.pitch
            let swIndex = max(1, min(4, Int(localX.rounded())))
            let key = "sw\(swIndex)"
            let next = !comp.boolProperty(key, default: swIndex == 1)
            triggerToggle(compID: comp.id, propertyKey: key, fallbackValue: .bool(next))

        case .raspberryPiHeader, .raspberryPiPico, .arduinoUno, .esp32DevKit:
            // GPIO indicator dots are hit-tested tightly on mouseDown before pin hit-testing;
            // body clicks select/drag the board without mutating GPIO states.
            break

        default:
            break
        }
    }

    private func triggerToggle(compID: UUID, propertyKey: String, fallbackValue: PropertyValue) {
        if let onToggle = callbacks.onToggleComponent {
            onToggle(compID, propertyKey)
        } else {
            mutateComponentProperty(id: compID, key: propertyKey, value: fallbackValue, recordUndo: true)
        }
    }

    private func mutateComponentProperty(id: UUID, key: String, value: PropertyValue, recordUndo: Bool) {
        var updated = document
        guard let idx = updated.components.firstIndex(where: { $0.id == id }) else { return }
        updated.components[idx].properties[key] = value
        document = updated
        callbacks.onDocumentChange(updated, recordUndo)
    }

    private func setSelection(_ newSelection: CanvasSelection) {
        selection = newSelection
        callbacks.onSelectionChange(newSelection)
    }

    private func deleteSelection() {
        guard !selection.isEmpty else { return }
        var updated = document
        updated.removeWires(ids: selection.wireIDs)
        updated.removeComponents(ids: selection.componentIDs)
        updated.removeBreadboards(ids: selection.breadboardIDs)
        document = updated
        setSelection(CanvasSelection())
        callbacks.onDocumentChange(updated, true)
    }

    private func rotateSelectedComponents(clockwise: Bool) {
        var updated = document
        for i in updated.components.indices where selection.componentIDs.contains(updated.components[i].id) {
            updated.components[i].rotation = clockwise
                ? updated.components[i].rotation.nextClockwise
                : updated.components[i].rotation.nextCounterClockwise
        }
        document = updated
        callbacks.onDocumentChange(updated, true)
    }

    private func duplicateSelection() {
        guard !selection.componentIDs.isEmpty else { return }
        var updated = document
        var newSelected = Set<UUID>()
        for comp in document.components where selection.componentIDs.contains(comp.id) {
            let desc = document.descriptor(for: comp.typeID)
            let newLabel = updated.nextLabel(forPrefix: desc?.shortPrefix ?? "C")
            let copy = ComponentInstance(
                typeID: comp.typeID,
                label: newLabel,
                position: GridPoint(x: comp.position.x + 2, y: comp.position.y + 2),
                rotation: comp.rotation,
                properties: comp.properties
            )
            updated.components.append(copy)
            newSelected.insert(copy.id)
        }
        document = updated
        setSelection(CanvasSelection(componentIDs: newSelected))
        callbacks.onDocumentChange(updated, true)
    }

    // MARK: - Context Menu

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        if !selection.componentIDs.isEmpty {
            menu.addItem(withTitle: "Rotate Clockwise (R)", action: #selector(ctxRotateCW), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Rotate Counter-Clockwise (⇧R)", action: #selector(ctxRotateCCW), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Duplicate", action: #selector(ctxDuplicate), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        if !selection.isEmpty {
            menu.addItem(withTitle: "Delete Selection", action: #selector(ctxDelete), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Zoom to Fit", action: #selector(ctxZoomToFit), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Reset Zoom (100%)", action: #selector(ctxResetZoom), keyEquivalent: "").target = self
        return menu
    }

    @objc private func ctxRotateCW() { rotateSelectedComponents(clockwise: true) }
    @objc private func ctxRotateCCW() { rotateSelectedComponents(clockwise: false) }
    @objc private func ctxDuplicate() { duplicateSelection() }
    @objc private func ctxDelete() { deleteSelection() }
    @objc private func ctxZoomToFit() { zoomToFit() }
    @objc private func ctxResetZoom() { resetZoom() }
}
