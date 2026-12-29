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
            needsDisplay = true
        }
    }

    public var snapshot: SimulationSnapshot = .empty {
        didSet {
            needsDisplay = true
        }
    }

    public var tool: CanvasTool = .select {
        didSet {
            if tool != .wire {
                cancelWiring()
            }
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }

    public var selection: CanvasSelection = CanvasSelection() {
        didSet { needsDisplay = true }
    }

    public var displayOptions: CanvasDisplayOptions = CanvasDisplayOptions() {
        didSet { needsDisplay = true }
    }

    public var callbacks: CanvasInteractionCallbacks = CanvasInteractionCallbacks()

    public var isSimulating: Bool = false {
        didSet {
            updateAnimationTimer()
            needsDisplay = true
        }
    }

    public var onZoomChange: ((CGFloat) -> Void)?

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
    private var hoverTooltip: String?
    private var lastReportedHoverStatus: String?

    // Drag / Pan / Marquee state
    private enum DragMode {
        case none
        case panning(startView: CGPoint, startPan: CGPoint)
        case moving(startGrid: GridPoint, originalComponents: [UUID: GridPoint], originalBreadboards: [UUID: GridPoint], didMove: Bool)
        case marquee(startWorld: CGPoint, currentWorld: CGPoint, additive: Bool)
        case momentaryPress(componentID: UUID)
    }
    private var dragMode: DragMode = .none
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

    public override func resetCursorRects() {
        let cursor: NSCursor
        if isSpaceHeld || tool == .pan {
            cursor = .openHand
        } else if tool == .wire || wiringStart != nil {
            cursor = .crosshair
        } else {
            cursor = .arrow
        }
        addCursorRect(bounds, cursor: cursor)
    }

    private func updateAnimationTimer() {
        if window != nil {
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
        }
    }

    private func animationTick() {
        let now = CACurrentMediaTime()
        let dt = min(0.1, max(0, now - lastTickTime))
        lastTickTime = now

        let hasLiveMotion = isSimulating
            || snapshot.wireTelemetry.values.contains { abs($0.current) > 1e-6 }
            || snapshot.componentTelemetry.values.contains { $0.isActive || $0.isOvercurrent || abs($0.motorRPM) > 1 }
            || document.components.contains { document.descriptor(for: $0.typeID)?.category == .boards }

        if hasLiveMotion {
            animationPhase += dt
            needsDisplay = true
        }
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
        let theme = CanvasTheme.current(for: effectiveAppearance)

        // Background
        ctx.setFillColor(theme.canvasBackground)
        ctx.fill(bounds)

        ctx.saveGState()
        ctx.translateBy(x: panOffset.x, y: panOffset.y)
        ctx.scaleBy(x: zoom, y: zoom)

        // Grid
        if displayOptions.showGrid {
            drawGrid(in: ctx, theme: theme)
        }

        // Compute aligned breadboard holes during dragging/drop preview
        let alignedPoints = computeAlignedBreadboardPoints()

        // 1. Breadboards
        for bb in document.breadboards {
            let stripID: String?
            if let hit = hoveredBreadboardHole, hit.breadboardID == bb.id {
                stripID = hit.stripID
            } else {
                stripID = nil
            }
            ComponentRenderer.drawBreadboard(
                bb,
                in: ctx,
                theme: theme,
                isSelected: selection.breadboardIDs.contains(bb.id),
                highlightedStripID: stripID,
                alignedWorldPoints: alignedPoints,
                nodeVoltages: snapshot.nodeVoltages,
                showVoltageColors: displayOptions.showVoltageColors
            )
        }

        // 2. Wires
        for wire in document.wires {
            guard let startGrid = document.worldPosition(for: wire.start),
                  let endGrid = document.worldPosition(for: wire.end) else { continue }
            let gridPts = WireRouter.route(from: startGrid, to: endGrid, style: wire.routingStyle, waypoints: wire.waypoints)
            let canvasPts = gridPts.map { $0.toCanvasPoint() }
            let wTel = snapshot.wireTelemetry[wire.id]
            let voltageCol = displayOptions.showVoltageColors ? wTel.map { theme.voltageColor(for: $0.voltage) } : nil

            ComponentRenderer.drawWire(
                points: canvasPts,
                style: wire.routingStyle,
                baseColor: theme.color(for: wire.color),
                voltageColor: voltageCol,
                current: wTel?.current ?? 0,
                showCurrentFlow: displayOptions.showCurrentFlow,
                isSelected: selection.wireIDs.contains(wire.id),
                isHovered: hoveredWireID == wire.id,
                animationPhase: animationPhase,
                theme: theme,
                in: ctx
            )
        }

        // 3. Components
        for comp in document.components {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            let hPin = (hoveredPin?.componentID == comp.id) ? hoveredPin?.pinID : nil
            ComponentRenderer.drawComponent(
                comp,
                descriptor: desc,
                telemetry: snapshot.componentTelemetry[comp.id],
                nodeVoltages: snapshot.nodeVoltages,
                in: ctx,
                theme: theme,
                isSelected: selection.componentIDs.contains(comp.id),
                isHovered: hoveredComponentID == comp.id && hPin == nil,
                showPinLabels: displayOptions.showPinLabels,
                hoveredPinID: hPin,
                connectedEndpoints: connectedEndpoints,
                animationPhase: animationPhase
            )
        }

        // 4. Active wire preview
        if let startEP = wiringStart, let startGrid = document.worldPosition(for: startEP) {
            let endGrid = wiringPreviewEndpoint.flatMap { document.worldPosition(for: $0) } ?? snappedGridPoint(for: hoverWorldPoint)
            let route = WireRouter.route(from: startGrid, to: endGrid, style: displayOptions.wireRoutingStyle, waypoints: wiringWaypoints)
            ComponentRenderer.drawWire(
                points: route.map { $0.toCanvasPoint() },
                style: displayOptions.wireRoutingStyle,
                baseColor: theme.color(for: displayOptions.wireColor),
                showCurrentFlow: false,
                isPreview: true,
                theme: theme,
                in: ctx
            )
            // Endpoint ring highlight
            let endPt = endGrid.toCanvasPoint()
            ctx.setStrokeColor(theme.accentBlue)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: CGRect(x: endPt.x - 7, y: endPt.y - 7, width: 14, height: 14))
        }

        // 5. Drag-and-drop ghost preview from sidebar
        if let payload = activeDropPayload, let gridPt = activeDropGridPoint {
            switch payload {
            case .component(let typeID):
                if let desc = document.descriptor(for: typeID) {
                    let ghost = ComponentInstance(
                        typeID: typeID,
                        label: desc.shortPrefix,
                        position: gridPt,
                        properties: desc.defaultPropertyMap
                    )
                    ComponentRenderer.drawComponent(
                        ghost,
                        descriptor: desc,
                        telemetry: nil,
                        in: ctx,
                        theme: theme,
                        showPinLabels: false,
                        ghostAlpha: 0.62
                    )
                }
            case .breadboard(let kind):
                let ghost = BreadboardInstance(kind: kind, label: kind.shortName, position: gridPt)
                ctx.saveGState()
                ctx.setAlpha(0.55)
                ComponentRenderer.drawBreadboard(ghost, in: ctx, theme: theme, isSelected: true)
                ctx.restoreGState()
            }
        }

        // 6. Marquee box selection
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

        // 7. Hover tooltip pill in screen coordinates (always crisp at any zoom)
        if let tooltip = hoverTooltip, wiringStart == nil {
            drawTooltipPill(tooltip, in: ctx, theme: theme)
        }
    }

    private func drawGrid(in ctx: CGContext, theme: CanvasTheme) {
        let pitch = CGFloat(CircuitMetrics.gridPitch)
        let topLeft = viewToWorld(CGPoint(x: bounds.minX, y: bounds.minY))
        let bottomRight = viewToWorld(CGPoint(x: bounds.maxX, y: bounds.maxY))

        let startX = Int(floor(topLeft.x / pitch)) - 1
        let endX = Int(ceil(bottomRight.x / pitch)) + 1
        let startY = Int(floor(topLeft.y / pitch)) - 1
        let endY = Int(ceil(bottomRight.y / pitch)) + 1

        // Fade minor lines smoothly when zoomed out
        let minorAlpha = max(0, min(1, (zoom - 0.35) / 0.45))

        if minorAlpha > 0.05 {
            ctx.saveGState()
            ctx.setAlpha(minorAlpha)
            ctx.setStrokeColor(theme.gridMinorLine)
            ctx.setLineWidth(0.75 / zoom)
            ctx.beginPath()
            for x in startX...endX where x % 5 != 0 {
                let px = CGFloat(x) * pitch
                ctx.move(to: CGPoint(x: px, y: topLeft.y))
                ctx.addLine(to: CGPoint(x: px, y: bottomRight.y))
            }
            for y in startY...endY where y % 5 != 0 {
                let py = CGFloat(y) * pitch
                ctx.move(to: CGPoint(x: topLeft.x, y: py))
                ctx.addLine(to: CGPoint(x: bottomRight.x, y: py))
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Major grid lines every 5 units
        ctx.saveGState()
        ctx.setStrokeColor(theme.gridMajorLine)
        ctx.setLineWidth(1.0 / zoom)
        ctx.beginPath()
        for x in startX...endX where x % 5 == 0 {
            let px = CGFloat(x) * pitch
            ctx.move(to: CGPoint(x: px, y: topLeft.y))
            ctx.addLine(to: CGPoint(x: px, y: bottomRight.y))
        }
        for y in startY...endY where y % 5 == 0 {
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
    }

    private func drawTooltipPill(_ text: String, in ctx: CGContext, theme: CanvasTheme) {
        let font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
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

    private func computeAlignedBreadboardPoints() -> Set<GridPoint> {
        var result = Set<GridPoint>()
        guard !document.breadboards.isEmpty else { return result }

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
            if let pinHit = hitTestPin(worldPoint: wp) {
                wiringPreviewEndpoint = .componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id)
            } else if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
                wiringPreviewEndpoint = .breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id)
            } else {
                wiringPreviewEndpoint = nil
            }
            needsDisplay = true
        }
    }

    public override func mouseExited(with event: NSEvent) {
        hoveredComponentID = nil
        hoveredPin = nil
        hoveredBreadboardHole = nil
        hoveredWireID = nil
        hoverTooltip = nil
        reportHover(nil)
        needsDisplay = true
    }

    private func updateHoverState(at wp: CGPoint) {
        if let pinHit = hitTestPin(worldPoint: wp) {
            hoveredPin = (pinHit.component.id, pinHit.pin.id)
            hoveredComponentID = pinHit.component.id
            hoveredBreadboardHole = nil
            hoveredWireID = nil
            let nodePt = pinHit.component.worldPosition(for: pinHit.pin)
            let v = snapshot.componentTelemetry[pinHit.component.id]?.pinVoltages[pinHit.pin.id] ?? snapshot.nodeVoltages[nodePt]
            let tip: String
            if let v {
                tip = "\(pinHit.component.label).\(pinHit.pin.label) • \(String(format: "%.2f V", v))"
            } else {
                tip = "\(pinHit.component.label).\(pinHit.pin.label)"
            }
            hoverTooltip = tip
            reportHover(tip)
            needsDisplay = true
            return
        }

        if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
            hoveredBreadboardHole = (holeHit.breadboard.id, holeHit.hole.id, holeHit.hole.stripID)
            hoveredPin = nil
            hoveredComponentID = nil
            hoveredWireID = nil
            let nodePt = holeHit.breadboard.worldPosition(for: holeHit.hole)
            let tip: String
            if let v = snapshot.nodeVoltages[nodePt] {
                tip = "\(holeHit.breadboard.label).\(holeHit.hole.displayLabel) • \(String(format: "%.2f V", v))"
            } else {
                tip = "\(holeHit.breadboard.label).\(holeHit.hole.displayLabel)"
            }
            hoverTooltip = tip
            reportHover(tip)
            needsDisplay = true
            return
        }

        if let comp = hitTestComponent(worldPoint: wp) {
            hoveredComponentID = comp.id
            hoveredPin = nil
            hoveredBreadboardHole = nil
            hoveredWireID = nil
            if let tel = snapshot.componentTelemetry[comp.id], abs(tel.current) > 1e-6 || abs(tel.voltageDrop) > 1e-4 {
                let tip = "\(comp.label) • \(String(format: "%.2f V", tel.voltageDrop)) • \(EngineeringFormatter.format(tel.current, unit: "A", precision: 1))"
                hoverTooltip = tip
                reportHover(tip)
            } else {
                let tip = comp.label
                hoverTooltip = nil
                reportHover(tip)
            }
            needsDisplay = true
            return
        }

        if let wire = hitTestWire(worldPoint: wp) {
            hoveredWireID = wire.id
            hoveredComponentID = nil
            hoveredPin = nil
            hoveredBreadboardHole = nil
            if let tel = snapshot.wireTelemetry[wire.id] {
                let tip = "Wire • \(String(format: "%.2f V", tel.voltage)) • \(EngineeringFormatter.format(tel.current, unit: "A", precision: 1))"
                hoverTooltip = tip
                reportHover(tip)
            } else {
                hoverTooltip = nil
                reportHover("Wire (\(wire.color.rawValue))")
            }
            needsDisplay = true
            return
        }

        if hoveredComponentID != nil || hoveredPin != nil || hoveredBreadboardHole != nil || hoveredWireID != nil || hoverTooltip != nil {
            hoveredComponentID = nil
            hoveredPin = nil
            hoveredBreadboardHole = nil
            hoveredWireID = nil
            hoverTooltip = nil
            reportHover(nil)
            needsDisplay = true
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

        // Click on pin starts wire (works in both .wire and .select modes!)
        if let pinHit = hitTestPin(worldPoint: wp) {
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

        // Check click on Raspberry Pi GPIO indicator dot (for quick interactive toggle without wiring)
        if let comp = hitTestComponent(worldPoint: wp) {
            if comp.typeID == "pushbutton" {
                setSelection(CanvasSelection(componentIDs: [comp.id]))
                mutateComponentProperty(id: comp.id, key: "closed", value: .bool(true), recordUndo: false)
                dragMode = .momentaryPress(componentID: comp.id)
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

            // Prepare moving drag
            var origComps: [UUID: GridPoint] = [:]
            for c in document.components where selection.componentIDs.contains(c.id) {
                origComps[c.id] = c.position
            }
            var origBBs: [UUID: GridPoint] = [:]
            for b in document.breadboards where selection.breadboardIDs.contains(b.id) {
                origBBs[b.id] = b.position
            }
            dragMode = .moving(startGrid: snappedGridPoint(for: wp), originalComponents: origComps, originalBreadboards: origBBs, didMove: false)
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

        // Breadboard hole click in .select mode starts a jumper wire immediately!
        if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
            beginWire(from: .breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id))
            return
        }

        // Breadboard body click selects & drags breadboard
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
            var origComps: [UUID: GridPoint] = [:]
            for c in document.components where selection.componentIDs.contains(c.id) {
                origComps[c.id] = c.position
            }
            var origBBs: [UUID: GridPoint] = [:]
            for b in document.breadboards where selection.breadboardIDs.contains(b.id) {
                origBBs[b.id] = b.position
            }
            dragMode = .moving(startGrid: snappedGridPoint(for: wp), originalComponents: origComps, originalBreadboards: origBBs, didMove: false)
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

        switch dragMode {
        case .panning(let startView, let startPan):
            panOffset = CGPoint(x: startPan.x + (vp.x - startView.x), y: startPan.y + (vp.y - startView.y))

        case .moving(let startGrid, let origComps, let origBBs, _):
            let currGrid = snappedGridPoint(for: wp)
            let dx = currGrid.x - startGrid.x
            let dy = currGrid.y - startGrid.y
            if dx == 0 && dy == 0 { return }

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
            document = updated
            callbacks.onDocumentChange(updated, false)
            dragMode = .moving(startGrid: startGrid, originalComponents: origComps, originalBreadboards: origBBs, didMove: true)

        case .marquee(let startW, _, let additive):
            dragMode = .marquee(startWorld: startW, currentWorld: wp, additive: additive)
            needsDisplay = true

        case .momentaryPress, .none:
            break
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let wp = viewToWorld(eventViewPoint(event))

        switch dragMode {
        case .panning:
            NSCursor.pop()

        case .moving(_, _, _, let didMove):
            if didMove {
                callbacks.onDocumentChange(document, true)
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
                    if rect.intersects(bbRect) {
                        newSel.breadboardIDs.insert(bb.id)
                    }
                }
                setSelection(newSel)
            }

        case .momentaryPress(let compID):
            mutateComponentProperty(id: compID, key: "closed", value: .bool(false), recordUndo: false)

        case .none:
            break
        }

        dragMode = .none
        needsDisplay = true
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
            let factor = pow(1.0 + 0.008, -event.scrollingDeltaY)
            zoomBy(factor: CGFloat(factor), anchorViewPoint: eventViewPoint(event))
        } else {
            panOffset = CGPoint(
                x: panOffset.x + event.scrollingDeltaX,
                y: panOffset.y + event.scrollingDeltaY
            )
        }
    }

    public override func magnify(with event: NSEvent) {
        let factor = max(0.5, min(2.0, 1.0 + event.magnification))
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
            }
        default:
            if chars == "r" && !selection.componentIDs.isEmpty {
                rotateSelectedComponents(clockwise: !event.modifierFlags.contains(.shift))
            } else {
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

    // MARK: - Drag and Drop Destination

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let payload = parseDropPayload(sender) else { return [] }
        activeDropPayload = payload
        let wp = viewToWorld(convert(sender.draggingLocation, from: nil))
        activeDropGridPoint = snappedGridPoint(for: wp)
        needsDisplay = true
        return .copy
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard activeDropPayload != nil else { return [] }
        let wp = viewToWorld(convert(sender.draggingLocation, from: nil))
        activeDropGridPoint = snappedGridPoint(for: wp)
        needsDisplay = true
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        activeDropPayload = nil
        activeDropGridPoint = nil
        needsDisplay = true
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer {
            activeDropPayload = nil
            activeDropGridPoint = nil
            needsDisplay = true
        }
        guard let payload = parseDropPayload(sender) else { return false }
        let wp = viewToWorld(convert(sender.draggingLocation, from: nil))
        let gp = snappedGridPoint(for: wp)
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

    // MARK: - Interactive Controls & Mutations

    private func beginWire(from endpoint: PinEndpoint) {
        wiringStart = endpoint
        wiringWaypoints = []
        wiringPreviewEndpoint = nil
        window?.invalidateCursorRects(for: self)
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
        needsDisplay = true
    }

    private func handleInteractiveClick(on comp: ComponentInstance, worldPoint: CGPoint) {
        guard let desc = document.descriptor(for: comp.typeID), desc.isInteractive else { return }

        switch desc.symbolKind {
        case .switchSPST:
            let next = !comp.boolProperty("closed", default: true)
            triggerToggle(compID: comp.id, propertyKey: "closed", fallbackValue: .bool(next))

        case .switchSPDT:
            let curr = comp.stringProperty("position", default: "A")
            let next = curr == "A" ? "B" : "A"
            triggerToggle(compID: comp.id, propertyKey: "position", fallbackValue: .string(next))

        case .fuse:
            let blown = comp.boolProperty("blown", default: false)
            if blown {
                triggerToggle(compID: comp.id, propertyKey: "blown", fallbackValue: .bool(false))
            }

        case .dipSwitch4:
            let localX = (worldPoint.x - comp.position.toCanvasPoint().x) / ComponentRenderer.pitch
            let swIndex = max(1, min(4, Int(localX.rounded())))
            let key = "sw\(swIndex)"
            let next = !comp.boolProperty(key, default: swIndex == 1)
            triggerToggle(compID: comp.id, propertyKey: key, fallbackValue: .bool(next))

        case .raspberryPiHeader, .raspberryPiPico, .arduinoUno, .esp32DevKit:
            // Find nearest GPIO pin dot/label inside body
            let hitPin = desc.pins
                .filter { $0.role == .gpio }
                .min { a, b in
                    let pa = comp.worldPosition(for: a).toCanvasPoint()
                    let pb = comp.worldPosition(for: b).toCanvasPoint()
                    return hypot(worldPoint.x - pa.x, worldPoint.y - pa.y) < hypot(worldPoint.x - pb.x, worldPoint.y - pb.y)
                }
            if let gpio = hitPin {
                let p = comp.worldPosition(for: gpio).toCanvasPoint()
                if hypot(worldPoint.x - p.x, worldPoint.y - p.y) < 34 {
                    let key = "mode_\(gpio.id)"
                    let curr = comp.stringProperty(key, default: desc.defaultPropertyMap[key]?.stringValue ?? "LOW")
                    let order = ["LOW", "HIGH", "BLINK", "INPUT"]
                    let next = order[((order.firstIndex(of: curr) ?? 0) + 1) % order.count]
                    triggerToggle(compID: comp.id, propertyKey: key, fallbackValue: .string(next))
                }
            }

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
