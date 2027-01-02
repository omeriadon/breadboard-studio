#if os(macOS)
import AppKit
import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// High-performance AppKit circuit editing & live simulation canvas.
public final class CircuitCanvasNSView: NSView {
    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    var isDragIdle: Bool {
        if case .none = dragMode { return true }
        return false
    }

    // MARK: - State

    /// The last wire preview's corners, so a redraw does not search again.
    var routeCache: (from: GridPoint, to: GridPoint, placed: [GridPoint], mode: WireRoutingMode, waypoints: [GridPoint])?
    /// What new wires route around, gathered once per document.
    var routingFieldCache: RoutingField?
    var hoveredPill: CanvasPillAction? {
        didSet { if hoveredPill != oldValue { needsDisplay = true } }
    }

    public var document: CircuitDocument = CircuitDocument() {
        didSet {
            routeCache = nil
            routingFieldCache = nil
            if oldValue.units != document.units, lastReportedCursorGrid != nil { reportCursorGrid(at: hoverWorldPoint) }
            equationNets = nil
            labelSidesStale = true
            rebuildConnectedEndpointCache()
            recomputeHoveredNet()
            needsDisplay = true
        }
    }

    public var snapshot: SimulationSnapshot = .empty {
        didSet {
            if isSimulationActive {
                snapshotRing.append(snapshot)
            } else {
                snapshotRing.clear()
            }
            // A running animation timer already redraws; a second invalidation here doubles the frames.
            if isSimulationActive && animationTimer == nil {
                needsDisplay = true
            }
        }
    }

    public var tool: CanvasTool = .select {
        didSet {
            if tool != oldValue {
                cancelGrab()
            }
            if tool != .wire {
                cancelWiring()
            }
            if tool != .select {
                cancelEndpointDrag()
                hoveredEndpointHandle = nil
            }
            if tool == .wire || tool == .pan || tool == .probe {
                cancelInteractivePlacement()
            }
            window?.invalidateCursorRects(for: self)
            updateCursor()
            needsDisplay = true
        }
    }

    public var selection: CanvasSelection = CanvasSelection() {
        didSet { needsDisplay = true }
    }

    private var labelSides: [UUID: LabelSide] = [:]
    private var labelSidesStale = true

    /// Recomputed only after the document or label visibility changes, keeping earlier choices.
    private func currentLabelSides() -> [UUID: LabelSide] {
        guard labelSidesStale else { return labelSides }
        labelSidesStale = false
        labelSides = ComponentRenderer.componentLabelSides(
            in: document,
            avoidingWires: displayOptions.renderStyle == .schematic,
            telemetry: snapshot.componentTelemetry,
            isSimulating: isSimulationActive,
            showReferenceDesignators: displayOptions.showReferenceDesignators,
            showComponentValues: displayOptions.showComponentValues,
            previous: labelSides,
            probes: multimeterProbes
        )
        return labelSides
    }

    public var displayOptions: CanvasDisplayOptions = CanvasDisplayOptions() {
        didSet {
            if oldValue.showReferenceDesignators != displayOptions.showReferenceDesignators
                || oldValue.showComponentValues != displayOptions.showComponentValues
                || oldValue.isSimulating != displayOptions.isSimulating {
                labelSidesStale = true
            }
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

    /// Freezes current flow where it is and stops the frame timer until resumed.
    public var isSimulationPaused: Bool = false {
        didSet {
            guard oldValue != isSimulationPaused else { return }
            updateAnimationTimer()
            needsDisplay = true
        }
    }

    public var multimeterProbes: MultimeterProbes = MultimeterProbes() {
        didSet {
            if oldValue != multimeterProbes {
                labelSidesStale = true
                window?.invalidateCursorRects(for: self)
                updateCursor()
                needsDisplay = true
            }
        }
    }

    private var isSimulationActive: Bool {
        displayOptions.isSimulating || isSimulating
    }

    public var onZoomChange: ((CGFloat) -> Void)?

    /// A net picked outside the canvas (the Outline & Nets list), kept lit until cleared.
    public var highlightedNet: ElectricalNet? {
        didSet { if highlightedNet != oldValue { needsDisplay = true } }
    }

    /// In split view, what the pick in either pane relates to; everything else draws dimmed.
    public var crossProbe: CrossProbeHighlight? {
        didSet { if crossProbe != oldValue { needsDisplay = true } }
    }

    /// Told when this canvas takes the keyboard, so commands can follow the pane in use.
    public var onBecomeFocused: (() -> Void)?

    public override func becomeFirstResponder() -> Bool {
        onBecomeFocused?()
        return true
    }

    public var leftSidebarInset: CGFloat = 0
    public var rightSidebarInset: CGFloat = 0
    /// The toolbar, and whatever floats along the left edge beside the sidebar such as the tool
    /// rail. Only fitting uses these.
    public var topPanelInset: CGFloat = 0
    public var leadingToolInset: CGFloat = 0
    /// Height covered by bottom panels (the oscilloscope drawer); the mini-map sits above it.
    public var bottomPanelInset: CGFloat = 0 {
        didSet { if bottomPanelInset != oldValue { needsDisplay = true } }
    }

    // MARK: - Viewport Transform

    private(set) var zoom: CGFloat = 1.0 {
        didSet {
            onZoomChange?(zoom)
            needsDisplay = true
        }
    }
    private(set) var panOffset: CGPoint = CGPoint(x: 60, y: 60) {
        didSet { needsDisplay = true }
    }

    private let minZoom: CGFloat = 0.25
    private let maxZoom: CGFloat = 25.0

    // MARK: - Interaction State

    private var trackingArea: NSTrackingArea?
    private var connectedEndpoints: Set<PinEndpoint> = []

    // Hover state
    private var hoverViewPoint: CGPoint = .zero
    private var hoverWorldPoint: CGPoint = .zero
    private var isHoveringMiniMap: Bool = false
    private var hoveredComponentID: UUID?
    private var hoveredPin: (componentID: UUID, pinID: String)?
    private var hoveredBreadboardHole: (breadboardID: UUID, holeID: String, stripID: String)?
    private var hoveredWireID: UUID?
    private var hoveredWaypointHandle: (wireID: UUID, index: Int)?
    private var hoveredEndpointHandle: WireEndpointRef?
    private var hoveredMidpointHandle: (wireID: UUID, insertIndex: Int, gridPoint: GridPoint)?
    private var hoveredOrthogonalSegment: OrthogonalSegmentHit?
    private var hoveredNetWires: Set<UUID> = []
    private var hoveredNetStrips: [UUID: Set<String>] = [:]
    private var hoverTooltip: String?
    /// Where the pointer was when the hover target last changed; the tooltip stays put until then.
    private var hoverTooltipAnchor: CGPoint = .zero
    private var lastReportedHoverStatus: String?
    private var lastReportedCursorGrid: String?
    /// The pin, hole or junction last snapped to, so each new target ticks once.
    private var lastSnapKey: String?

    private struct OrthogonalSegmentHit: Equatable {
        let wireID: UUID
        let segmentIndex: Int
        let isHorizontal: Bool
    }

    private struct OrthogonalSegmentDragState {
        let wireID: UUID
        let segmentIndex: Int
        let isHorizontal: Bool
        let basePoints: [GridPoint]
        let startGrid: GridPoint
        let fixedStart: GridPoint
        let fixedEnd: GridPoint
        var didMove: Bool
    }

    private struct WireEndpointRef: Equatable {
        let wireID: UUID
        let atStart: Bool
    }

    private struct EndpointDragState {
        /// The endpoints moving together: one, or every endpoint on the node for an Option-drag.
        let moving: [WireEndpointRef]
        let original: PinEndpoint
        let originalWorld: GridPoint
        let startView: CGPoint
        var target: PinEndpoint?
        var didMove: Bool
    }

    private struct MoveDragState {
        let startWorld: CGPoint
        let startGrid: GridPoint
        let originalComponents: [UUID: GridPoint]
        let originalBreadboards: [UUID: GridPoint]
        let originalLabels: [UUID: GridPoint]
        let originalNetLabels: [UUID: GridPoint]
        let originalWireWaypoints: [UUID: [GridPoint]]
        let originalWireEndpoints: [UUID: (start: GridPoint, end: GridPoint)]
        /// The document before the move, and the jumper ends that travel with the moving parts.
        let originalDocument: CircuitDocument
        let followingEnds: Set<FollowingWireEnd>
        var freeOffset: CGPoint
        var didMove: Bool
    }

    private let freeFormDisabledHint = "Free-form disabled — place on a breadboard or enable Free-Form"

    // Drag / Pan / Marquee state
    private enum DragMode {
        case none
        case panning(startView: CGPoint, startPan: CGPoint)
        case miniMap
        case moving(MoveDragState)
        case draggingWaypoint(wireID: UUID, waypointIndex: Int, didMove: Bool)
        case draggingMidpoint(wireID: UUID, insertIndex: Int, startGrid: GridPoint, insertedIndex: Int?)
        case draggingOrthogonalSegment(OrthogonalSegmentDragState)
        case draggingEndpoint(EndpointDragState)
        /// `points` is the drag so far: its two ends for a box, every step for a lasso.
        case marquee(points: [CGPoint], rule: BoxSelectionRule, additive: Bool, baseSelection: CanvasSelection)
        case momentaryPress(componentID: UUID, startView: CGPoint, startWorld: CGPoint)
        case draggingComponentLabel(componentID: UUID, startWorld: CGPoint, originalOffset: GridPoint?)
        case probing(ProbeDragState)
    }

    private struct ProbeDragState {
        let node: ProbeNode?
        let componentID: UUID?
        let startView: CGPoint
        let option: Bool
        var didDrag = false
    }

    private struct GrabState {
        let original: CircuitDocument
        /// `original` with wire ends re-tied for the grab mode, before anything has moved.
        let prepared: CircuitDocument
        let move: MoveDragState
        var anchor: GridPoint?
        var delta = GridPoint.zero
        /// Detects edits made elsewhere (undo, menus), which end the grab.
        var lastApplied: CircuitDocument
    }
    private var grab: GrabState?
    public var isGrabbing: Bool { grab != nil }
    /// A wire pressed in Select mode while simulating; plotted if released without dragging.
    private var pendingWireProbe: (wireID: UUID, startView: CGPoint)?
    private var snapshotRing = SnapshotRing(capacity: 96)
    /// Nets for equation blocks, rebuilt only after the document changes.
    private var equationNets: [ElectricalNet]?
    private var hoverQuantity: ProbeQuantity?
    private var dragMode: DragMode = .none
    private var didRecordUndoForDrag = false
    /// Where the current move has got to, so each new square and alignment is felt once.
    private var feltMoveDelta = GridPoint.zero
    private var feltAlignments: Set<PartAlignment.Line> = []
    private var isDragOverSidebar = false
    private var isSpaceHeld = false

    // Wiring state
    private var wiringStart: PinEndpoint?
    private var wiringWaypoints: [GridPoint] = []
    private var wiringPreviewEndpoint: PinEndpoint?
    private var wiringFlipElbow: Bool = false
    private var wiringPreviewIsTJunction: Bool = false

    // Drag-and-drop preview from sidebar
    private enum DropPayload {
        /// `part` carries the settings of a saved part; `nil` places the catalog's defaults.
        case component(typeID: String, rotation: Rotation, part: SavedPart? = nil)
        case breadboard(kind: BreadboardKind)
    }
    private var activeDropPayload: DropPayload?
    private var activeDropGridPoint: GridPoint?
    private var activeDropWorldPoint: CGPoint?

    // Interactive keyboard-to-cursor placement
    private enum InteractivePlacement {
        case component(typeID: String, rotation: Rotation, part: SavedPart? = nil)
        case breadboard(kind: BreadboardKind)
    }
    private var interactivePlacement: InteractivePlacement?

    // Animation
    private var animationPhase: Double = 0
    private var animationTimer: Timer?
    private var lastTickTime: CFTimeInterval = CACurrentMediaTime()

    // Cached repeating grid tile (single tile image blitted via CGContext.draw(..., byTiling: true))
    private struct GridTileKey: Equatable {
        let style: CanvasGridStyle
        let interval: Int
        let zoomCenti: Int
        let backingScaleCenti: Int
        let themePreset: CanvasThemePreset
        let isDark: Bool
        let gridOpacityMilli: Int
    }
    private var cachedGridTile: (key: GridTileKey, image: CGImage)?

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

    isolated deinit {
        animationTimer?.invalidate()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(
                self,
                selector: #selector(windowOcclusionDidChange),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: window
            )
        }
        updateAnimationTimer()
    }

    @objc private func windowOcclusionDidChange(_ notification: Notification) {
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
        if hoveredPill != nil { return .pointingHand }
        if isHoveringMiniMap {
            return .pointingHand
        }
        if isSpaceHeld || tool == .pan {
            return .openHand
        }
        if interactivePlacement != nil {
            return .crosshair
        }
        if multimeterProbes.placementMode != .none {
            return .crosshair
        }
        if tool == .wire || tool == .probe || wiringStart != nil {
            return .crosshair
        }
        if tool == .select && isSimulationActive && isOptionHeld {
            return .crosshair
        }
        if hoveredEndpointHandle != nil || hoveredWaypointHandle != nil || hoveredMidpointHandle != nil {
            return .openHand
        }
        if let seg = hoveredOrthogonalSegment {
            return seg.isHorizontal ? .resizeUpDown : .resizeLeftRight
        }
        return .arrow
    }

    private var isOptionHeld = false

    public override func flagsChanged(with event: NSEvent) {
        let option = event.modifierFlags.contains(.option)
        if option != isOptionHeld {
            isOptionHeld = option
            window?.invalidateCursorRects(for: self)
            updateCursor()
        }
        super.flagsChanged(with: event)
    }

    private func updateCursor() {
        switch dragMode {
        case .panning, .draggingWaypoint, .draggingMidpoint, .draggingOrthogonalSegment, .draggingEndpoint, .miniMap:
            return
        default:
            desiredCursor().set()
        }
    }

    private var shouldHighlightWiringNode: Bool {
        multimeterProbes.placementMode == .none && (tool == .wire || wiringStart != nil)
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: desiredCursor())
    }

    var isAnimating: Bool { animationTimer != nil }

    private func updateAnimationTimer() {
        if let window, window.occlusionState.contains(.visible), isSimulationActive, !isSimulationPaused {
            if animationTimer == nil {
                lastTickTime = CACurrentMediaTime()
                let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.animationTick()
                    }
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
        guard isSimulationActive, !isSimulationPaused else {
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

    func viewToWorld(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: (pt.x - panOffset.x) / zoom, y: (pt.y - panOffset.y) / zoom)
    }

    func worldToView(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: pt.x * zoom + panOffset.x, y: pt.y * zoom + panOffset.y)
    }

    private func eventViewPoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    private func snappedGridPoint(for worldPoint: CGPoint) -> GridPoint {
        GridPoint.fromCanvasPoint(worldPoint)
    }

    private var hitToleranceScale: CGFloat {
        min(4.0, max(0.3, 1.0 / max(zoom, 0.25)))
    }

    private var shouldDrawCrosshair: Bool {
        guard displayOptions.crosshairMode != .off, !isHoveringMiniMap else { return false }
        if wiringStart != nil || interactivePlacement != nil || activeDropPayload != nil {
            return true
        }
        switch dragMode {
        case .moving, .draggingWaypoint, .draggingMidpoint, .draggingOrthogonalSegment, .draggingEndpoint, .draggingComponentLabel:
            return true
        default:
            return false
        }
    }

    /// Grid point in the middle of the canvas not covered by sidebars.
    public var visibleCenterGridPoint: GridPoint {
        let center = CGPoint(x: (leftSidebarInset + bounds.width - rightSidebarInset) / 2, y: bounds.midY)
        return snappedGridPoint(for: viewToWorld(center))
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
        if newZoom != zoom, newZoom == minZoom || newZoom == maxZoom { haptic(.limit) }
        zoom = newZoom
        panOffset = CGPoint(
            x: anchor.x - worldBefore.x * newZoom,
            y: anchor.y - worldBefore.y * newZoom
        )
    }

    /// Frames `area` and draws as if the pointer rested at `hover`, for a still preview.
    func showStill(of area: CGRect, hover: CGPoint?) {
        zoom = max(minZoom, min(maxZoom, min(bounds.width / area.width, bounds.height / area.height)))
        panOffset = CGPoint(x: bounds.midX - area.midX * zoom, y: bounds.midY - area.midY * zoom)
        guard let hover else { return }
        hoverWorldPoint = hover
        hoverViewPoint = worldToView(hover)
        updateHoverState(at: hover)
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

    /// Pans, without zooming, so a part sits in the middle of the area the panels leave clear.
    public func reveal(componentID: UUID) {
        guard let component = document.components.first(where: { $0.id == componentID }) else { return }
        let target = component.position.toCanvasPoint()
        let visibleX = (leftSidebarInset + bounds.width - rightSidebarInset) / 2
        let visibleY = (bounds.height - bottomPanelInset) / 2
        panOffset = CGPoint(x: visibleX - target.x * zoom, y: visibleY - target.y * zoom)
        needsDisplay = true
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

    /// Fits the circuit into the part of the view the floating panels leave clear.
    public func zoomToFitVisibleArea() {
        let leading = leftSidebarInset + leadingToolInset
        let area = CGRect(
            x: leading,
            y: topPanelInset,
            width: bounds.width - leading - rightSidebarInset,
            height: bounds.height - topPanelInset - bottomPanelInset
        )
        let content = CircuitExporter.contentBounds(for: document).insetBy(dx: -56, dy: -56)
        guard area.width > 40, area.height > 40, content.width > 0, content.height > 0 else { return }
        zoom = max(minZoom, min(1.5, min(area.width / content.width, area.height / content.height)))
        panOffset = CGPoint(x: area.midX - content.midX * zoom, y: area.midY - content.midY * zoom)
    }

    // MARK: - Interactive Placement Controls

    public func beginInteractivePlacement(typeID: String) {
        cancelWiring()
        multimeterProbes.placementMode = .none
        interactivePlacement = .component(typeID: typeID, rotation: .deg0)
        updatePlacementPreview(at: hoverWorldPoint)
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
        updateCursor()
        needsDisplay = true
    }

    /// Follows the pointer with a saved part until a click places it.
    public func beginInteractivePlacement(part: SavedPart) {
        beginInteractivePlacement(typeID: part.typeID)
        interactivePlacement = .component(typeID: part.typeID, rotation: part.template.rotation, part: part)
        updatePlacementPreview(at: hoverWorldPoint)
        needsDisplay = true
    }

    /// The document, plus whatever definitions a part being placed brings with it.
    private func placementDocument(for part: SavedPart?) -> CircuitDocument {
        part?.installingDefinitions(in: document) ?? document
    }

    public func beginInteractiveBreadboardPlacement(kind: BreadboardKind) {
        cancelWiring()
        multimeterProbes.placementMode = .none
        interactivePlacement = .breadboard(kind: kind)
        updatePlacementPreview(at: hoverWorldPoint)
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
        updateCursor()
        needsDisplay = true
    }

    public func cancelInteractivePlacement() {
        guard interactivePlacement != nil else { return }
        interactivePlacement = nil
        clearDropPreview()
        window?.invalidateCursorRects(for: self)
        updateCursor()
        needsDisplay = true
    }

    private func updatePlacementPreview(at cursorWorldPoint: CGPoint) {
        guard let placement = interactivePlacement else { return }
        let payload: DropPayload
        switch placement {
        case .component(let typeID, let rotation, let part):
            payload = .component(typeID: typeID, rotation: rotation, part: part)
        case .breadboard(let kind):
            payload = .breadboard(kind: kind)
        }
        let centeredWorld = centeredDropWorldPoint(for: payload, cursorWorldPoint: cursorWorldPoint)
        activeDropPayload = payload
        activeDropWorldPoint = centeredWorld
        activeDropGridPoint = snappedGridPoint(for: centeredWorld)
        notePlacementSnap()
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let theme = CanvasTheme.current(
            for: effectiveAppearance,
            override: displayOptions.appearanceOverride,
            accentHex: displayOptions.accentHex,
            themePreset: displayOptions.themePreset,
            gridOpacity: displayOptions.gridOpacity
        )
        let simActive = isSimulationActive
        let effectiveSnapshot: SimulationSnapshot = simActive ? snapshot : .empty
        let showVoltage = simActive && displayOptions.showVoltageColors

        // Background
        ctx.setFillColor(theme.canvasBackground)
        ctx.fill(bounds)

        ctx.saveGState()
        ctx.translateBy(x: panOffset.x, y: panOffset.y)
        ctx.scaleBy(x: zoom, y: zoom)
        ComponentRenderer.withViewZoom(zoom) {
            drawWorld(in: ctx, theme: theme, simActive: simActive, snapshot: effectiveSnapshot)
        }
        ctx.restoreGState()
        drawOverlays(in: ctx, theme: theme, showVoltage: showVoltage)
    }

    /// Everything in world coordinates.
    private func drawWorld(in ctx: CGContext, theme: CanvasTheme, simActive: Bool, snapshot effectiveSnapshot: SimulationSnapshot) {
        let showVoltage = simActive && displayOptions.showVoltageColors
        let showCurrent = simActive && displayOptions.showCurrentFlow
        let renderStyle = displayOptions.renderStyle
        let wireWidth = CGFloat(max(0.8, min(10.0, displayOptions.wireThickness)))

        // Grid
        if displayOptions.showGrid && displayOptions.gridStyle != .hidden && theme.gridOpacity > 0.001 {
            drawGrid(in: ctx, theme: theme)
        }

        // Compute aligned breadboard holes during dragging/drop preview
        let alignedPoints = computeAlignedBreadboardPoints()

        // Active unsnapped drag preview offset (when displayOptions.snapToGrid == false)
        let movingCompIDs: Set<UUID>
        let movingBBIDs: Set<UUID>
        let freeMovingComps: Set<UUID>
        let freeMovingBBs: Set<UUID>
        let freeFollowingEnds: Set<FollowingWireEnd>
        let freeDragOffset: CGPoint
        let movingLabelIDs: Set<UUID>
        if case .moving(let state) = dragMode {
            movingLabelIDs = Set(state.originalLabels.keys)
            movingCompIDs = Set(state.originalComponents.keys)
            movingBBIDs = Set(state.originalBreadboards.keys)
            if state.freeOffset != .zero {
                freeMovingComps = movingCompIDs
                freeMovingBBs = movingBBIDs
                freeFollowingEnds = state.followingEnds
                freeDragOffset = state.freeOffset
            } else {
                freeMovingComps = []
                freeMovingBBs = []
                freeFollowingEnds = []
                freeDragOffset = .zero
            }
        } else {
            movingLabelIDs = []
            movingCompIDs = []
            movingBBIDs = []
            freeMovingComps = []
            freeMovingBBs = []
            freeFollowingEnds = []
            freeDragOffset = .zero
        }

        // Compute live marquee highlight selection (without mutating persisted selection mid-drag)
        let effectiveSelection: CanvasSelection
        if case .marquee(let points, let rule, let additive, let baseSel) = dragMode {
            let region = SelectionRegion(rule: rule, points: points)
            if region.bounds.width > 2 || region.bounds.height > 2 {
                effectiveSelection = computeMarqueeSelection(in: region, additive: additive, baseSelection: baseSel)
            } else {
                effectiveSelection = baseSel
            }
        } else {
            effectiveSelection = selection
        }

        // 1. Breadboards
        for bb in document.breadboards {
            var stripIDs: Set<String> = highlightedNet?.strips[bb.id] ?? []
            if displayOptions.highlightConnectedNet {
                stripIDs.formUnion(hoveredNetStrips[bb.id] ?? [])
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
                isSelected: effectiveSelection.breadboardIDs.contains(bb.id),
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

        // An endpoint drag previews its result without touching the document until mouse up.
        let wireDocument: CircuitDocument
        let wireEndpoints: Set<PinEndpoint>
        if case .draggingEndpoint(let state) = dragMode, state.didMove, let target = state.target,
           let preview = documentMovingEndpoints(state, to: target) {
            wireDocument = preview
            wireEndpoints = Set(preview.wires.flatMap { [$0.start, $0.end] })
        } else {
            wireDocument = document
            wireEndpoints = connectedEndpoints
        }

        // 1b. PCB boards, copper, vias and silkscreen
        PCBRenderer.draw(document, in: ctx, theme: theme)

        // 2. Wires (those in a collapsed bus are drawn as the bus)
        let bundled = wireDocument.collapsedWireIDs
        var looseDocument = wireDocument
        if !bundled.isEmpty {
            looseDocument.wires.removeAll { bundled.contains($0.id) }
        }
        let appearance = displayOptions.wireAppearance
        let routes: [(wire: Wire, points: [CGPoint])] = looseDocument.wires.compactMap { wire in
            guard let startGrid = document.worldPosition(for: wire.start),
                  let endGrid = document.worldPosition(for: wire.end) else { return nil }
            let gridPts = WireRouter.route(from: startGrid, to: endGrid, style: wire.routingStyle, waypoints: wire.waypoints)
            var canvasPts = gridPts.map { $0.toCanvasPoint() }
            if freeDragOffset != .zero && !canvasPts.isEmpty {
                let startMoving = isEndpoint(wire.start, inComponents: freeMovingComps, breadboards: freeMovingBBs)
                    || freeFollowingEnds.contains(FollowingWireEnd(wireID: wire.id, isStart: true))
                let endMoving = isEndpoint(wire.end, inComponents: freeMovingComps, breadboards: freeMovingBBs)
                    || freeFollowingEnds.contains(FollowingWireEnd(wireID: wire.id, isStart: false))
                if startMoving && endMoving {
                    canvasPts = canvasPts.map { CGPoint(x: $0.x + freeDragOffset.x, y: $0.y + freeDragOffset.y) }
                } else if startMoving {
                    applyEndpointPreviewOffset(freeDragOffset, atStart: true, style: wire.routingStyle, to: &canvasPts)
                } else if endMoving {
                    applyEndpointPreviewOffset(freeDragOffset, atStart: false, style: wire.routingStyle, to: &canvasPts)
                }
            }
            return (wire, canvasPts)
        }
        let geometry = routes.map { WireGeometry.Input(id: $0.wire.id, points: $0.points, style: $0.wire.routingStyle) }
        let wirePaths = WireGeometryCache.shared.paths(for: geometry, appearance: appearance, wireWidth: wireWidth)

        for (wire, canvasPts) in routes {
            let wTel = simActive ? effectiveSnapshot.wireTelemetry[wire.id] : nil
            let voltageCol = showVoltage ? wTel.map { theme.voltageColor(for: $0.voltage) } : nil

            let dimWire = crossProbe.map { !$0.wireIDs.contains(wire.id) } ?? false
            drawDimmed(dimWire, in: Self.bounds(of: canvasPts), ctx: ctx) {
            ComponentRenderer.drawWire(
                points: canvasPts,
                style: wire.routingStyle,
                baseColor: theme.color(for: wire.color),
                voltageColor: voltageCol,
                current: wTel?.current ?? 0,
                showCurrentFlow: showCurrent,
                isSelected: effectiveSelection.wireIDs.contains(wire.id),
                isHovered: hoveredWireID == wire.id,
                isNetHighlighted: (displayOptions.highlightConnectedNet && hoveredNetWires.contains(wire.id))
                    || highlightedNet?.wireIDs.contains(wire.id) == true
                    || crossProbe?.wireIDs.contains(wire.id) == true,
                animationPhase: animationPhase,
                wireThickness: wireWidth,
                currentDotSpeed: displayOptions.currentDotSpeed,
                isSimulating: simActive,
                renderStyle: renderStyle,
                theme: theme,
                path: wirePaths[wire.id],
                currentDirection: displayOptions.currentDirection,
                in: ctx
            )
            }
        }

        // 2b. Crisp solder junction dots where 3+ wire endpoints meet
        for dimmed in crossProbe == nil ? [false] : [true, false] {
            var dotDocument = looseDocument
            if let crossProbe {
                dotDocument.wires.removeAll { crossProbe.wireIDs.contains($0.id) == dimmed }
            }
            drawDimmed(dimmed, in: nil, ctx: ctx) {
                ComponentRenderer.drawSolderJunctionDots(
                    for: dotDocument,
                    nodeVoltages: effectiveSnapshot.nodeVoltages,
                    showVoltageColors: showVoltage,
                    wireThickness: wireWidth,
                    isSimulating: simActive,
                    size: appearance.junction,
                    theme: theme,
                    in: ctx
                )
            }
        }

        drawCollapsedBuses(in: ctx, theme: theme, document: wireDocument, selection: effectiveSelection, wireWidth: wireWidth)

        // 3. Components
        let ink = CanvasInk(boards: document.breadboards, theme: theme, renderStyle: renderStyle)
        for comp in document.components {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            let hPin = (hoveredPin?.componentID == comp.id) ? hoveredPin?.pinID : nil
            let compOffset = freeMovingComps.contains(comp.id) ? freeDragOffset : .zero
            let dimForCancel = isDragOverSidebar && movingCompIDs.contains(comp.id)
            if compOffset != .zero {
                ctx.saveGState()
                ctx.translateBy(x: compOffset.x, y: compOffset.y)
            }
            let dimPart = crossProbe.map { !$0.componentIDs.contains(comp.id) } ?? false
            let dimBounds = dimPart
                ? ComponentRenderer.componentWorldBounds(component: comp, descriptor: desc).insetBy(dx: -60, dy: -40)
                : nil
            drawDimmed(dimPart, in: dimBounds, ctx: ctx) {
            ComponentRenderer.drawComponent(
                comp,
                descriptor: desc,
                telemetry: effectiveSnapshot.componentTelemetry[comp.id],
                nodeVoltages: effectiveSnapshot.nodeVoltages,
                in: ctx,
                theme: theme,
                isSelected: effectiveSelection.componentIDs.contains(comp.id),
                isHovered: hoveredComponentID == comp.id && hPin == nil,
                showPinLabels: displayOptions.showPinLabels,
                showReferenceDesignators: displayOptions.showReferenceDesignators,
                showComponentValues: displayOptions.showComponentValues,
                hoveredPinID: hPin,
                connectedEndpoints: wireEndpoints,
                animationPhase: animationPhase,
                ghostAlpha: dimForCancel ? 0.55 : 1.0,
                isSimulating: simActive,
                renderStyle: renderStyle,
                overload: simActive ? overload(of: comp, descriptor: desc) : nil,
                labelSide: currentLabelSides()[comp.id] ?? .above,
                ink: ink
            )
            }
            if compOffset != .zero {
                ctx.restoreGState()
            }
        }

        // 3b. Standalone canvas labels
        let equations = equationContext()
        let litPoints: Set<GridPoint> = crossProbe.map { probe in
            var points = Set(probe.pins.compactMap {
                document.worldPosition(for: .componentPin(componentID: $0.componentID, pinID: $0.pinID))
            })
            for wire in document.wires where probe.wireIDs.contains(wire.id) {
                points.formUnion([wire.start, wire.end].compactMap { document.worldPosition(for: $0) })
            }
            return points
        } ?? []
        for label in document.labels {
            let isFreeMoving = freeDragOffset != .zero && movingLabelIDs.contains(label.id)
            ctx.saveGState()
            if isFreeMoving {
                ctx.translateBy(x: freeDragOffset.x, y: freeDragOffset.y)
            }
            if isDragOverSidebar && movingLabelIDs.contains(label.id) {
                ctx.setAlpha(0.55)
            }
            if crossProbe != nil {
                ctx.setAlpha(CGFloat(CrossProbeHighlight.dimmedAlpha))
            }
            if let equations, let expression = EquationEvaluator.expression(inLabel: label.text) {
                ComponentRenderer.drawEquationCard(
                    label,
                    expression: expression,
                    result: EquationEvaluator.evaluate(expression, context: equations),
                    isSelected: effectiveSelection.labelIDs.contains(label.id),
                    theme: theme,
                    in: ctx
                )
            } else {
                ComponentRenderer.drawCanvasLabel(
                    label,
                    isSelected: effectiveSelection.labelIDs.contains(label.id),
                    theme: ink.theme(at: label.position.toCanvasPoint()),
                    in: ctx
                )
            }
            ctx.restoreGState()
        }

        // 3c. Net labels
        let movingNetLabelIDs: Set<UUID>
        if case .moving(let state) = dragMode {
            movingNetLabelIDs = Set(state.originalNetLabels.keys)
        } else {
            movingNetLabelIDs = []
        }
        for label in document.netLabels {
            let isMoving = movingNetLabelIDs.contains(label.id)
            ctx.saveGState()
            if isMoving && freeDragOffset != .zero {
                ctx.translateBy(x: freeDragOffset.x, y: freeDragOffset.y)
            }
            if isMoving && isDragOverSidebar {
                ctx.setAlpha(0.55)
            }
            if crossProbe != nil && !litPoints.contains(label.position) {
                ctx.setAlpha(CGFloat(CrossProbeHighlight.dimmedAlpha))
            }
            ComponentRenderer.drawNetLabel(
                label,
                isSelected: effectiveSelection.netLabelIDs.contains(label.id),
                theme: ink.theme(at: label.position.toCanvasPoint()),
                in: ctx
            )
            ctx.restoreGState()
        }

        // 4. Hovered wiring node glowing ring (pin or breadboard hole)
        if shouldHighlightWiringNode && !isHoveringMiniMap {
            if let hp = hoveredPin,
               let epPt = document.worldPosition(for: .componentPin(componentID: hp.componentID, pinID: hp.pinID)) {
                ComponentRenderer.drawHoveredNodeRing(at: epPt.toCanvasPoint(), isPin: true, theme: theme, in: ctx)
            } else if let hh = hoveredBreadboardHole,
                      let epPt = document.worldPosition(for: .breadboardHole(breadboardID: hh.breadboardID, holeID: hh.holeID)) {
                ComponentRenderer.drawHoveredNodeRing(at: epPt.toCanvasPoint(), isPin: false, theme: theme, in: ctx)
            }
        }

        // 4b. Selected wire waypoint handles (circles) & orthogonal midpoint bend handles (diamonds)
        drawSelectedWireHandles(in: ctx, theme: theme, wires: looseDocument.wires)
        drawWireEndpointHandles(in: ctx, theme: theme, document: looseDocument)

        // 4c. Placed multimeter probes (physical needles + color-coded insulated handles)
        if let redEP = multimeterProbes.redEndpoint,
           let redGrid = document.worldPosition(for: redEP) {
            ComponentRenderer.drawMultimeterProbe(at: redGrid.toCanvasPoint(), isRed: true, theme: theme, in: ctx)
        }
        if let blackEP = multimeterProbes.blackEndpoint,
           let blackGrid = document.worldPosition(for: blackEP) {
            ComponentRenderer.drawMultimeterProbe(at: blackGrid.toCanvasPoint(), isRed: false, theme: theme, in: ctx)
        }

        // 4c′. Rings on the pins of the net picked in the outline
        if let net = highlightedNet {
            ctx.setStrokeColor(theme.accentBlue)
            ctx.setLineWidth(1 / zoom)
            for pin in net.pins {
                guard let grid = document.worldPosition(for: .componentPin(componentID: pin.componentID, pinID: pin.pinID)) else { continue }
                let center = grid.toCanvasPoint()
                ctx.strokeEllipse(in: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12))
            }
        }

        // 4d. Active multimeter probe placement target ring
        if multimeterProbes.placementMode != .none && !isHoveringMiniMap {
            let target = resolveProbeTarget(at: hoverWorldPoint)
            ComponentRenderer.drawProbeTargetRing(
                at: target.worldGrid.toCanvasPoint(),
                isRed: multimeterProbes.placementMode == .placingRed,
                theme: theme,
                in: ctx
            )
        }

        // 5. Active wire preview
        if let startEP = wiringStart, let startGrid = document.worldPosition(for: startEP) {
            let endGrid = wiringPreviewEndpoint.flatMap { document.worldPosition(for: $0) } ?? snappedGridPoint(for: hoverWorldPoint)
            let style = displayOptions.effectiveWireStyle
            let route = buildWiringPreviewRoute(
                from: startGrid,
                to: endGrid,
                style: style,
                waypoints: wiringWaypoints,
                flipElbow: wiringFlipElbow
            ).map { $0.toCanvasPoint() }
            ComponentRenderer.drawWire(
                points: route,
                style: style,
                baseColor: theme.color(for: displayOptions.wireColor),
                showCurrentFlow: false,
                isPreview: true,
                wireThickness: wireWidth,
                isSimulating: false,
                renderStyle: renderStyle,
                theme: theme,
                path: WireGeometry.Input.previewPath(
                    points: route, style: style, over: geometry, appearance: appearance, wireWidth: wireWidth
                ),
                in: ctx
            )
            // Start & endpoint ring highlights
            let startPt = startGrid.toCanvasPoint()
            ctx.setStrokeColor(theme.accentBlue)
            ctx.setLineWidth(1 / zoom)
            ctx.strokeEllipse(in: CGRect(x: startPt.x - 6, y: startPt.y - 6, width: 12, height: 12))

            let endPt = endGrid.toCanvasPoint()
            if wiringPreviewIsTJunction, let dot = appearance.junction.radius(wireWidth: Double(wireWidth)) {
                ComponentRenderer.drawSolderJunctionDot(
                    at: endPt,
                    color: theme.color(for: displayOptions.wireColor),
                    radius: CGFloat(dot),
                    theme: theme,
                    in: ctx
                )
            }
            ctx.strokeEllipse(in: CGRect(x: endPt.x - 7, y: endPt.y - 7, width: 14, height: 14))
        }

        drawProbeLeads(in: ctx, theme: theme)

        // 6. Drag-and-drop / interactive placement ghost preview
        drawDragPreview(in: ctx, theme: theme, renderStyle: renderStyle)

        // 7. Box or lasso selection
        if case .marquee(let points, let rule, _, _) = dragMode {
            ComponentRenderer.drawSelectionRegion(
                SelectionRegion(rule: rule, points: points), zoom: zoom, theme: theme, in: ctx
            )
        }
    }

    /// Screen-coordinate overlays on top of the circuit.
    private func drawOverlays(in ctx: CGContext, theme: CanvasTheme, showVoltage: Bool) {
        // 7b. Full-canvas alignment hairlines (screen coordinates for crisp 1px guides at any zoom)
        if shouldDrawCrosshair {
            drawCrosshair(in: ctx, theme: theme)
        }

        // 7c. Bus name pills and the bundle button beside selected wires
        drawWiringPills(in: ctx, theme: theme)

        // 8. Canvas Mini-Map (screen coordinates, crisp bottom-right overlay)
        drawMiniMap(in: ctx, theme: theme)
        if showVoltage { drawVoltageLegend(in: ctx, theme: theme) }

        // 9. Status pill in screen coordinates (always crisp at any zoom)
        if isDragOverSidebar {
            drawCancelDragPill(in: ctx, theme: theme)
        } else if displayOptions.showHoverTooltips, wiringStart == nil, grab == nil, !isHoveringMiniMap,
                  let content = hoverContent() {
            drawTooltipPill(content, in: ctx, theme: theme)
        }
    }

    /// Draws `body` faded as one image, so overlapping strokes inside it do not show through.
    private func drawDimmed(_ dimmed: Bool, in rect: CGRect?, ctx: CGContext, _ body: () -> Void) {
        guard dimmed else {
            body()
            return
        }
        ctx.saveGState()
        ctx.setAlpha(CGFloat(CrossProbeHighlight.dimmedAlpha))
        if let rect {
            ctx.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        } else {
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        body()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private static func bounds(of points: [CGPoint]) -> CGRect? {
        guard let first = points.first else { return nil }
        return points.dropFirst()
            .reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            .insetBy(dx: -40, dy: -40)
    }

    private func drawCrosshair(in ctx: CGContext, theme: CanvasTheme) {
        let snapGrid: GridPoint
        if wiringStart != nil {
            snapGrid = wiringPreviewEndpoint.flatMap { document.worldPosition(for: $0) } ?? snappedGridPoint(for: hoverWorldPoint)
        } else if interactivePlacement != nil {
            snapGrid = snappedGridPoint(for: hoverWorldPoint)
        } else if activeDropPayload != nil {
            snapGrid = activeDropGridPoint ?? snappedGridPoint(for: hoverWorldPoint)
        } else {
            snapGrid = snappedGridPoint(for: hoverWorldPoint)
        }
        // The full guides mark the snap target; the compact one stays on the cursor at any zoom.
        let isCentered = displayOptions.crosshairMode == .centered
        let pt = isCentered ? hoverViewPoint : worldToView(snapGrid.toCanvasPoint())
        let horizontal = isCentered ? (pt.x - 20, pt.x + 20) : (bounds.minX, bounds.maxX)
        let vertical = isCentered ? (pt.y - 20, pt.y + 20) : (bounds.minY, bounds.maxY)
        let guideColor = theme.accentBlue.copy(alpha: theme.isDark ? 0.34 : 0.28) ?? theme.accentBlue

        ctx.saveGState()
        ctx.setStrokeColor(guideColor)
        ctx.setLineWidth(0.85)
        ctx.setLineDash(phase: 0, lengths: isCentered ? [] : [5, 4])
        ctx.beginPath()
        ctx.move(to: CGPoint(x: horizontal.0, y: pt.y))
        ctx.addLine(to: CGPoint(x: horizontal.1, y: pt.y))
        ctx.move(to: CGPoint(x: pt.x, y: vertical.0))
        ctx.addLine(to: CGPoint(x: pt.x, y: vertical.1))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setFillColor(theme.accentBlue.copy(alpha: 0.65) ?? theme.accentBlue)
        ctx.fillEllipse(in: CGRect(x: pt.x - 2.2, y: pt.y - 2.2, width: 4.4, height: 4.4))
        ctx.restoreGState()
    }

    /// The paths the wires are drawn along, for hit testing.
    private func drawnWirePaths() -> [UUID: WirePath] {
        WireGeometryCache.shared.paths(
            for: document.wireGeometryInputs(),
            appearance: displayOptions.wireAppearance,
            wireWidth: CGFloat(max(0.8, min(10.0, displayOptions.wireThickness)))
        )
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
        case .component(let typeID, let rotation, let part):
            if let desc = placementDocument(for: part).descriptor(for: typeID) {
                let ghost = part?.instance(label: desc.shortPrefix, position: gridPt, rotation: rotation)
                    ?? ComponentInstance(
                        typeID: typeID,
                        label: desc.shortPrefix,
                        position: gridPt,
                        rotation: rotation,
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
                    renderStyle: renderStyle,
                    ink: CanvasInk(boards: document.breadboards, theme: theme, renderStyle: renderStyle)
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

    private func gridTileImage(
        style: CanvasGridStyle,
        interval: Int,
        pitch: CGFloat,
        theme: CanvasTheme,
        backingScale: CGFloat
    ) -> CGImage? {
        let tileWorld = CGFloat(interval) * pitch
        let rawPx = tileWorld * zoom * backingScale
        guard rawPx >= 8 && rawPx <= 1024 else { return nil }

        let key = GridTileKey(
            style: style,
            interval: interval,
            zoomCenti: Int((zoom * 100.0).rounded()),
            backingScaleCenti: Int((backingScale * 100.0).rounded()),
            themePreset: theme.themePreset,
            isDark: theme.isDark,
            gridOpacityMilli: Int((theme.gridOpacity * 1000.0).rounded())
        )
        if let cached = cachedGridTile, cached.key == key {
            return cached.image
        }

        let pixelDim = max(8, Int(rawPx.rounded()))
        guard let tileCtx = CGContext(
            data: nil,
            width: pixelDim,
            height: pixelDim,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let scale = CGFloat(pixelDim) / tileWorld
        tileCtx.setShouldAntialias(true)
        tileCtx.setAllowsAntialiasing(true)
        tileCtx.scaleBy(x: scale, y: scale)

        switch style {
        case .hidden:
            return nil

        case .blueprintLines:
            let minorAlpha = CanvasGrid.minorAlpha(style: .blueprintLines, zoom: zoom)
            if minorAlpha > CanvasGrid.minimumAlpha && interval > 1 {
                let minorPath = CGMutablePath()
                for i in 1..<interval {
                    let p = CGFloat(i) * pitch
                    minorPath.move(to: CGPoint(x: p, y: 0))
                    minorPath.addLine(to: CGPoint(x: p, y: tileWorld))
                    minorPath.move(to: CGPoint(x: 0, y: p))
                    minorPath.addLine(to: CGPoint(x: tileWorld, y: p))
                }
                tileCtx.saveGState()
                tileCtx.setAlpha(minorAlpha)
                tileCtx.setStrokeColor(theme.gridMinorLine)
                tileCtx.setLineWidth(0.75 / zoom)
                tileCtx.addPath(minorPath)
                tileCtx.strokePath()
                tileCtx.restoreGState()
            }

            let majorPath = CGMutablePath()
            for edge in [CGFloat(0), tileWorld] {
                majorPath.move(to: CGPoint(x: edge, y: 0))
                majorPath.addLine(to: CGPoint(x: edge, y: tileWorld))
                majorPath.move(to: CGPoint(x: 0, y: edge))
                majorPath.addLine(to: CGPoint(x: tileWorld, y: edge))
            }
            tileCtx.setStrokeColor(theme.gridMajorLine)
            tileCtx.setLineWidth(1.0 / zoom)
            tileCtx.addPath(majorPath)
            tileCtx.strokePath()

            if zoom >= 0.7 {
                let dotR = 1.15 / zoom
                let dotD = dotR * 2
                var rects: [CGRect] = []
                rects.reserveCapacity((interval + 1) * (interval + 1))
                for x in 0...interval {
                    let px = CGFloat(x) * pitch - dotR
                    for y in 0...interval {
                        let py = CGFloat(y) * pitch - dotR
                        rects.append(CGRect(x: px, y: py, width: dotD, height: dotD))
                    }
                }
                tileCtx.setFillColor(theme.gridDot)
                tileCtx.fill(rects)
            }

        case .dots:
            let minorAlpha = CanvasGrid.minorAlpha(style: .dots, zoom: zoom)
            let minorR = 1.1 / zoom
            let minorD = minorR * 2
            let majorR = 1.9 / zoom
            let majorD = majorR * 2
            if minorAlpha > CanvasGrid.minimumAlpha {
                let minorPath = CGMutablePath()
                for x in 0...interval {
                    let px = CGFloat(x) * pitch - minorR
                    let xMajor = (x == 0 || x == interval)
                    for y in 0...interval where !(xMajor && (y == 0 || y == interval)) {
                        let py = CGFloat(y) * pitch - minorR
                        minorPath.addEllipse(in: CGRect(x: px, y: py, width: minorD, height: minorD))
                    }
                }
                tileCtx.setFillColor(theme.gridDot.copy(alpha: 0.55 * minorAlpha * CGFloat(theme.gridOpacity)) ?? theme.gridDot)
                tileCtx.addPath(minorPath)
                tileCtx.fillPath()
            }
            let majorPath = CGMutablePath()
            for x in [CGFloat(0), tileWorld] {
                for y in [CGFloat(0), tileWorld] {
                    majorPath.addEllipse(in: CGRect(x: x - majorR, y: y - majorR, width: majorD, height: majorD))
                }
            }
            tileCtx.setFillColor(theme.gridDot)
            tileCtx.addPath(majorPath)
            tileCtx.fillPath()

        case .crosshairs:
            let armMajor = 4.2 / zoom
            let armMinor = 2.0 / zoom
            let minorAlpha = CanvasGrid.minorAlpha(style: .crosshairs, zoom: zoom)
            if minorAlpha > CanvasGrid.minimumAlpha {
                let minorPath = CGMutablePath()
                for x in 0...interval {
                    let px = CGFloat(x) * pitch
                    let xMajor = (x == 0 || x == interval)
                    for y in 0...interval where !(xMajor && (y == 0 || y == interval)) {
                        let py = CGFloat(y) * pitch
                        minorPath.move(to: CGPoint(x: px - armMinor, y: py))
                        minorPath.addLine(to: CGPoint(x: px + armMinor, y: py))
                        minorPath.move(to: CGPoint(x: px, y: py - armMinor))
                        minorPath.addLine(to: CGPoint(x: px, y: py + armMinor))
                    }
                }
                tileCtx.saveGState()
                tileCtx.setAlpha(minorAlpha)
                tileCtx.setStrokeColor(theme.gridMinorLine)
                tileCtx.setLineWidth(0.8 / zoom)
                tileCtx.addPath(minorPath)
                tileCtx.strokePath()
                tileCtx.restoreGState()
            }
            let majorPath = CGMutablePath()
            for x in [CGFloat(0), tileWorld] {
                for y in [CGFloat(0), tileWorld] {
                    majorPath.move(to: CGPoint(x: x - armMajor, y: y))
                    majorPath.addLine(to: CGPoint(x: x + armMajor, y: y))
                    majorPath.move(to: CGPoint(x: x, y: y - armMajor))
                    majorPath.addLine(to: CGPoint(x: x, y: y + armMajor))
                }
            }
            tileCtx.setStrokeColor(theme.gridMajorLine)
            tileCtx.setLineWidth(1.15 / zoom)
            tileCtx.addPath(majorPath)
            tileCtx.strokePath()
        }

        guard let image = tileCtx.makeImage() else { return nil }
        cachedGridTile = (key, image)
        return image
    }

    private func drawGrid(in ctx: CGContext, theme: CanvasTheme) {
        let style = displayOptions.gridStyle
        guard style != .hidden, theme.gridOpacity > 0.001 else { return }

        let pitch = CGFloat(CircuitMetrics.gridPitch)
        let interval = CanvasGrid.majorStep(interval: displayOptions.majorGridInterval, zoom: zoom)

        // Fast-path: blit a single cached periodic tile across the visible viewport in 1 CoreGraphics draw call.
        let backingScale = window?.backingScaleFactor ?? max(1.0, hypot(ctx.ctm.a, ctx.ctm.b) / max(zoom, 0.01))
        if let tile = gridTileImage(style: style, interval: interval, pitch: pitch, theme: theme, backingScale: backingScale) {
            let tileWorld = CGFloat(interval) * pitch
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.draw(tile, in: CGRect(x: 0, y: 0, width: tileWorld, height: tileWorld), byTiling: true)
            ctx.restoreGState()
            return
        }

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
            // Smoothly fade minor grid lines below zoom < 0.65
            let minorAlpha = CanvasGrid.minorAlpha(style: .blueprintLines, zoom: zoom)

            if minorAlpha > CanvasGrid.minimumAlpha {
                var minorSegments: [CGPoint] = []
                minorSegments.reserveCapacity(((endX - startX + 1) + (endY - startY + 1)) * 2)
                for x in startX...endX where interval == 1 || x % interval != 0 {
                    let px = CGFloat(x) * pitch
                    minorSegments.append(CGPoint(x: px, y: topLeft.y))
                    minorSegments.append(CGPoint(x: px, y: bottomRight.y))
                }
                for y in startY...endY where interval == 1 || y % interval != 0 {
                    let py = CGFloat(y) * pitch
                    minorSegments.append(CGPoint(x: topLeft.x, y: py))
                    minorSegments.append(CGPoint(x: bottomRight.x, y: py))
                }
                ctx.saveGState()
                ctx.setAlpha(minorAlpha)
                ctx.setStrokeColor(theme.gridMinorLine)
                ctx.setLineWidth(0.75 / zoom)
                ctx.strokeLineSegments(between: minorSegments)
                ctx.restoreGState()
            }

            // Major grid lines every adaptive `interval` units
            var majorSegments: [CGPoint] = []
            for x in startX...endX where x % interval == 0 {
                let px = CGFloat(x) * pitch
                majorSegments.append(CGPoint(x: px, y: topLeft.y))
                majorSegments.append(CGPoint(x: px, y: bottomRight.y))
            }
            for y in startY...endY where y % interval == 0 {
                let py = CGFloat(y) * pitch
                majorSegments.append(CGPoint(x: topLeft.x, y: py))
                majorSegments.append(CGPoint(x: bottomRight.x, y: py))
            }
            ctx.saveGState()
            ctx.setStrokeColor(theme.gridMajorLine)
            ctx.setLineWidth(1.0 / zoom)
            ctx.strokeLineSegments(between: majorSegments)
            ctx.restoreGState()

            // Crisp dot accents at grid intersections when zoomed in enough (single CGContextFillRects batch)
            if zoom >= 0.7 {
                let dotR = 1.15 / zoom
                let dotD = dotR * 2
                let countX = max(0, endX - startX + 1)
                let countY = max(0, endY - startY + 1)
                var dotRects: [CGRect] = []
                dotRects.reserveCapacity(countX * countY)
                for x in startX...endX {
                    let px = CGFloat(x) * pitch - dotR
                    for y in startY...endY {
                        let py = CGFloat(y) * pitch - dotR
                        dotRects.append(CGRect(x: px, y: py, width: dotD, height: dotD))
                    }
                }
                ctx.setFillColor(theme.gridDot)
                ctx.fill(dotRects)
            }

        case .dots:
            let minorAlpha = CanvasGrid.minorAlpha(style: .dots, zoom: zoom)
            let minorR = 1.1 / zoom
            let majorR = 1.9 / zoom
            let countX = max(0, endX - startX + 1)
            let countY = max(0, endY - startY + 1)
            ctx.saveGState()
            ctx.setLineCap(.round)
            if minorAlpha > CanvasGrid.minimumAlpha {
                var minorSegments: [CGPoint] = []
                minorSegments.reserveCapacity(countX * countY * 2)
                for x in startX...endX {
                    let px = CGFloat(x) * pitch
                    let xMajor = (x % interval == 0)
                    for y in startY...endY where !(xMajor && y % interval == 0) {
                        let pt = CGPoint(x: px, y: CGFloat(y) * pitch)
                        minorSegments.append(pt)
                        minorSegments.append(pt)
                    }
                }
                ctx.setStrokeColor(theme.gridDot.copy(alpha: 0.55 * minorAlpha * CGFloat(theme.gridOpacity)) ?? theme.gridDot)
                ctx.setLineWidth(minorR * 2)
                ctx.strokeLineSegments(between: minorSegments)
            }
            var majorSegments: [CGPoint] = []
            for x in startX...endX where x % interval == 0 {
                let px = CGFloat(x) * pitch
                for y in startY...endY where y % interval == 0 {
                    let pt = CGPoint(x: px, y: CGFloat(y) * pitch)
                    majorSegments.append(pt)
                    majorSegments.append(pt)
                }
            }
            ctx.setStrokeColor(theme.gridDot)
            ctx.setLineWidth(majorR * 2)
            ctx.strokeLineSegments(between: majorSegments)
            ctx.restoreGState()

        case .crosshairs:
            let armMajor = 4.2 / zoom
            let armMinor = 2.0 / zoom
            let minorAlpha = CanvasGrid.minorAlpha(style: .crosshairs, zoom: zoom)
            if minorAlpha > CanvasGrid.minimumAlpha {
                let countX = max(0, endX - startX + 1)
                let countY = max(0, endY - startY + 1)
                var minorSegments: [CGPoint] = []
                minorSegments.reserveCapacity(countX * countY * 4)
                for x in startX...endX {
                    let px = CGFloat(x) * pitch
                    let xMajor = (x % interval == 0)
                    for y in startY...endY where !(xMajor && y % interval == 0) {
                        let py = CGFloat(y) * pitch
                        minorSegments.append(CGPoint(x: px - armMinor, y: py))
                        minorSegments.append(CGPoint(x: px + armMinor, y: py))
                        minorSegments.append(CGPoint(x: px, y: py - armMinor))
                        minorSegments.append(CGPoint(x: px, y: py + armMinor))
                    }
                }
                ctx.saveGState()
                ctx.setAlpha(minorAlpha)
                ctx.setStrokeColor(theme.gridMinorLine)
                ctx.setLineWidth(0.8 / zoom)
                ctx.strokeLineSegments(between: minorSegments)
                ctx.restoreGState()
            }
            var majorSegments: [CGPoint] = []
            for x in startX...endX where x % interval == 0 {
                let px = CGFloat(x) * pitch
                for y in startY...endY where y % interval == 0 {
                    let py = CGFloat(y) * pitch
                    majorSegments.append(CGPoint(x: px - armMajor, y: py))
                    majorSegments.append(CGPoint(x: px + armMajor, y: py))
                    majorSegments.append(CGPoint(x: px, y: py - armMajor))
                    majorSegments.append(CGPoint(x: px, y: py + armMajor))
                }
            }
            ctx.saveGState()
            ctx.setStrokeColor(theme.gridMajorLine)
            ctx.setLineWidth(1.15 / zoom)
            ctx.strokeLineSegments(between: majorSegments)
            ctx.restoreGState()
        }
    }

    struct HoverContent {
        var text: String
        var note: String?
        var samples: [ProbeSample] = []
    }

    private func overload(of component: ComponentInstance, descriptor: ComponentDescriptor) -> ComponentOverload? {
        OverloadDetector.overload(
            for: component,
            symbolKind: descriptor.symbolKind,
            telemetry: snapshot.componentTelemetry[component.id],
            power: snapshot.componentPowers[component.id]
        )
    }

    /// The hover readout with live numbers, so it keeps moving while the pointer rests.
    func hoverContent() -> HoverContent? {
        guard isSimulationActive, let quantity = hoverQuantity else {
            return hoverTooltip.map { HoverContent(text: $0) }
        }
        let volts = { (value: Double) in String(format: "%.2f V", value) }
        var text = hoverTooltip
        var note: String?
        var hasReading = false
        switch quantity {
        case .voltage(.wire(let id)):
            if let tel = snapshot.wireTelemetry[id] {
                text = "Wire • \(volts(tel.voltage)) • \(EngineeringFormatter.format(tel.current, unit: "A", precision: 1))"
                hasReading = true
            }
        case .voltage(.endpoint(let endpoint)):
            if let value = quantity.value(in: snapshot, document: document) {
                let name = ProbeNode.endpoint(endpoint).name(in: document)
                text = "\(name) • \(volts(value))"
                hasReading = true
            }
        case .current(let id):
            guard let component = document.component(id: id) else { break }
            if let tel = snapshot.componentTelemetry[id], abs(tel.current) > 1e-6 || abs(tel.voltageDrop) > 1e-4 {
                let power = snapshot.componentPowers[id] ?? tel.power
                text = "\(component.label) • \(volts(tel.voltageDrop)) • \(EngineeringFormatter.format(tel.current, unit: "A", precision: 1)) • \(EngineeringFormatter.format(power, unit: "W", precision: 1))"
                hasReading = true
            }
            if let descriptor = document.descriptor(for: component.typeID),
               let overload = overload(of: component, descriptor: descriptor) {
                note = overload.message
                text = text ?? component.label
            }
            if let temperature = snapshot.temperatureLabel(for: id) {
                text = "\(text ?? component.label) • \(temperature)"
            }
            if let failure = snapshot.failureLabel(for: id) {
                note = note.map { "\(failure) • \($0)" } ?? failure
                text = text ?? component.label
            }
        default:
            break
        }
        guard let text else { return nil }
        return HoverContent(
            text: text,
            note: note,
            samples: hasReading ? snapshotRing.samples(of: quantity, document: document) : []
        )
    }

    private static let sparklineSize = CGSize(width: 64, height: 20)

    private func drawTooltipPill(_ content: HoverContent, in ctx: CGContext, theme: CanvasTheme) {
        let font = ComponentRenderer.cachedMonospacedFont(size: 10.5, weight: .semibold)
        let nsColor = NSColor(cgColor: theme.textPrimary) ?? .labelColor
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: nsColor]
        let size = (content.text as NSString).size(withAttributes: attrs)
        let noteSize = content.note.map { ($0 as NSString).size(withAttributes: attrs) } ?? .zero
        let spark = content.samples.count >= 2 ? Self.sparklineSize : .zero
        let rowWidth = size.width + (spark.width > 0 ? spark.width + 8 : 0)
        let rowHeight = max(size.height, spark.height)
        let anchor: CGPoint
        if case .none = dragMode { anchor = hoverTooltipAnchor } else { anchor = hoverWorldPoint }
        let cursorView = worldToView(anchor)
        var pillOrigin = CGPoint(x: cursorView.x + 16, y: cursorView.y - 28)
        let pillW = max(rowWidth, noteSize.width) + 18
        let pillH = rowHeight + (content.note == nil ? 0 : noteSize.height + 2) + 8
        if pillOrigin.x + pillW > bounds.maxX - 8 {
            pillOrigin.x = cursorView.x - pillW - 14
        }
        pillOrigin.y = min(pillOrigin.y, bounds.maxY - pillH - 8)
        if pillOrigin.y < bounds.minY + 8 {
            pillOrigin.y = cursorView.y + 18
        }
        let pillRect = CGRect(x: pillOrigin.x, y: pillOrigin.y, width: pillW, height: pillH)
        let radius = content.note == nil ? pillH / 2 : 9
        let path = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let stroke = content.note == nil ? theme.accentBlue.copy(alpha: 0.55) ?? theme.accentBlue : theme.dangerRed

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(theme.isDark ? CGColor(red: 0.12, green: 0.15, blue: 0.21, alpha: 0.94) : CGColor(red: 1, green: 1, blue: 1, alpha: 0.94))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.addPath(path)
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        let rowMidY = pillRect.minY + 4 + rowHeight / 2
        let textX = pillRect.minX + 9 + (content.note != nil && noteSize.width > rowWidth ? (noteSize.width - rowWidth) / 2 : 0)
        ComponentRenderer.drawText(content.text, at: CGPoint(x: textX + size.width / 2, y: rowMidY), font: font, color: theme.textPrimary, in: ctx)

        if spark.width > 0 {
            let box = CGRect(x: textX + size.width + 8, y: rowMidY - spark.height / 2, width: spark.width, height: spark.height)
            drawSparkline(content.samples, in: box, color: theme.accentBlue, ctx: ctx)
        }
        if let note = content.note {
            ComponentRenderer.drawText(
                note,
                at: CGPoint(x: pillRect.midX, y: pillRect.maxY - 4 - noteSize.height / 2),
                font: font,
                color: theme.dangerRed,
                in: ctx
            )
        }
    }

    private func drawSparkline(_ samples: [ProbeSample], in box: CGRect, color: CGColor, ctx: CGContext) {
        let values = samples.map(\.value)
        guard let low = values.min(), let high = values.max(), let first = samples.first, let last = samples.last else { return }
        let span = max(high - low, max(abs(high), abs(low)) * 0.02, 1e-9)
        let middle = (high + low) / 2
        let duration = max(last.time - first.time, 1e-12)
        let inner = box.insetBy(dx: 1, dy: 2)
        ctx.saveGState()
        ctx.beginPath()
        for (index, sample) in samples.enumerated() {
            let point = CGPoint(
                x: inner.minX + inner.width * CGFloat((sample.time - first.time) / duration),
                y: inner.midY - inner.height * CGFloat((sample.value - middle) / span)
            )
            if index == 0 { ctx.move(to: point) } else { ctx.addLine(to: point) }
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.2)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Red and black leads while dragging a differential probe.
    private func drawProbeLeads(in ctx: CGContext, theme: CanvasTheme) {
        guard case .probing(let state) = dragMode, state.didDrag, let node = state.node else { return }
        let start = probePoint(of: node, near: viewToWorld(state.startView))
        let end = hoverWorldPoint
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        ctx.saveGState()
        ctx.setLineWidth(1.8)
        ctx.setLineDash(phase: 0, lengths: [5, 3])
        ctx.setStrokeColor(theme.dangerRed)
        ctx.move(to: start)
        ctx.addLine(to: middle)
        ctx.strokePath()
        ctx.setStrokeColor(theme.textPrimary)
        ctx.move(to: middle)
        ctx.addLine(to: end)
        ctx.strokePath()
        ctx.restoreGState()
        ComponentRenderer.drawMultimeterProbe(at: start, isRed: true, theme: theme, in: ctx)
        ComponentRenderer.drawMultimeterProbe(at: end, isRed: false, theme: theme, in: ctx)
    }

    private func probePoint(of node: ProbeNode, near world: CGPoint) -> CGPoint {
        if case .endpoint(let endpoint) = node, let grid = document.worldPosition(for: endpoint) {
            return grid.toCanvasPoint()
        }
        return world
    }

    // MARK: - Direct Probing

    private func probeHit(at wp: CGPoint) -> (node: ProbeNode?, component: ComponentInstance?) {
        if let pin = hitTestPin(worldPoint: wp) {
            return (.endpoint(.componentPin(componentID: pin.component.id, pinID: pin.pin.id)), nil)
        }
        if let component = hitTestComponent(worldPoint: wp) {
            return (nil, component)
        }
        if let wire = hitTestWire(worldPoint: wp) {
            return (.wire(wire.id), nil)
        }
        if let hole = hitTestBreadboardHole(worldPoint: wp) {
            return (.endpoint(.breadboardHole(breadboardID: hole.breadboard.id, holeID: hole.hole.id)), nil)
        }
        return (nil, nil)
    }

    /// Switches, buttons and the like keep working under the probe.
    private func isOperable(_ component: ComponentInstance) -> Bool {
        switch document.descriptor(for: component.typeID)?.symbolKind {
        case .switchSPST, .switchSPDT, .pushbutton, .dipSwitch4, .pirSensor, .hallSensor, .joystick, .rotaryEncoder:
            return true
        case .fuse:
            return component.boolProperty("blown", default: false) || snapshot.componentTelemetry[component.id]?.isBlown == true
        default:
            return false
        }
    }

    /// Starts a probe gesture if there is something to probe under the pointer.
    private func beginProbe(at wp: CGPoint, view vp: CGPoint, option: Bool) -> Bool {
        let hit = probeHit(at: wp)
        guard hit.node != nil || hit.component != nil else { return false }
        dragMode = .probing(ProbeDragState(node: hit.node, componentID: hit.component?.id, startView: vp, option: option))
        return true
    }

    private func finishProbe(_ state: ProbeDragState, at wp: CGPoint) {
        if state.didDrag {
            if let plus = state.node, let minus = probeHit(at: wp).node, minus != plus {
                callbacks.onProbe?(.differential(plus: plus, minus: minus))
            }
        } else if let id = state.componentID {
            callbacks.onProbe?(state.option ? .power(componentID: id) : .current(componentID: id))
        } else if let node = state.node {
            callbacks.onProbe?(.voltage(node))
        }
    }

    // MARK: - Grab (M detaches, G rubber-bands)

    public func beginGrab(_ mode: GrabMode) {
        guard grab == nil, case .none = dragMode, interactivePlacement == nil, !selection.componentIDs.isEmpty else { return }
        cancelWiring()
        let original = document
        let moving = collectDragOriginals(componentIDs: selection.componentIDs, breadboardIDs: selection.breadboardIDs)
        let prepared = original.preparedForGrab(mode, componentIDs: Set(moving.components.keys), selectedWireIDs: selection.wireIDs)
        callbacks.onBeginUndoGroup?()
        if prepared != original {
            document = prepared
            callbacks.onDocumentChange(prepared, false)
        }
        // A menu can start the grab while the pointer is elsewhere; anchor on its first move then.
        var anchor: GridPoint? = snappedGridPoint(for: hoverWorldPoint)
        if let window {
            let location = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            anchor = bounds.contains(location) && !isPointInSidebarExclusion(location)
                ? snappedGridPoint(for: viewToWorld(location))
                : nil
        }
        let move = collectMoveDragState(
            startWorld: hoverWorldPoint,
            startGrid: anchor ?? .zero,
            componentIDs: selection.componentIDs,
            breadboardIDs: selection.breadboardIDs,
            labelIDs: selection.labelIDs,
            netLabelIDs: selection.netLabelIDs,
            // M moves a part on its own.
            carriesWires: mode != .detach
        )
        grab = GrabState(original: original, prepared: prepared, move: move, anchor: anchor, lastApplied: prepared)
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func updateGrab(to wp: CGPoint) {
        guard var state = grab else { return }
        guard document == state.lastApplied else {
            grab = nil
            return
        }
        let point = snappedGridPoint(for: wp)
        let anchor = state.anchor ?? point
        state.anchor = anchor
        let delta = point - anchor
        if delta != state.delta {
            state.delta = delta
            didRecordUndoForDrag = true
            if delta == .zero {
                document = state.prepared
                callbacks.onDocumentChange(document, false)
            } else {
                applyMovedPositions(state: state.move, dx: delta.x, dy: delta.y)
            }
            state.lastApplied = document
        }
        grab = state
        needsDisplay = true
    }

    public func commitGrab() {
        guard let state = grab else { return }
        guard document == state.lastApplied else {
            grab = nil
            return
        }
        // Nothing moved: a detach must not silently disconnect.
        guard state.delta != .zero else {
            cancelGrab()
            return
        }
        if !displayOptions.allowFreeFormPlacement && !document.breadboards.isEmpty && state.move.originalBreadboards.isEmpty {
            guard let snap = resolveMovedComponentsBreadboardSnap(state: state.move, dx: state.delta.x, dy: state.delta.y) else {
                showFreeFormDisabledFeedback()
                return
            }
            if snap != .zero {
                applyMovedPositions(state: state.move, dx: state.delta.x + snap.x, dy: state.delta.y + snap.y)
            }
        }
        grab = nil
        simplifyModifiedOrthogonalWires(wireIDs: Set(state.move.originalWireWaypoints.keys))
        callbacks.onDocumentChange(document, false)
        callbacks.onEndUndoGroup?()
        didRecordUndoForDrag = false
        haptic(.place)
        needsDisplay = true
    }

    public func cancelGrab() {
        guard let state = grab else { return }
        grab = nil
        didRecordUndoForDrag = false
        if document == state.lastApplied {
            document = state.original
            callbacks.onDocumentChange(state.original, false)
            callbacks.onCancelUndoGroup?()
        }
        callbacks.onEndUndoGroup?()
        needsDisplay = true
    }

    // MARK: - Arrow Keys

    private var hasNudgeableSelection: Bool {
        !selection.componentIDs.isEmpty || !selection.breadboardIDs.isEmpty
            || !selection.labelIDs.isEmpty || !selection.netLabelIDs.isEmpty
    }

    /// Moves the selection by whole grid squares, as one undo step, with its wires following.
    public func nudgeSelection(dx: Int, dy: Int) {
        guard grab == nil, case .none = dragMode, hasNudgeableSelection else { return }
        let move = collectMoveDragState(
            startWorld: .zero,
            startGrid: .zero,
            componentIDs: selection.componentIDs,
            breadboardIDs: selection.breadboardIDs,
            labelIDs: selection.labelIDs,
            netLabelIDs: selection.netLabelIDs
        )
        let original = document
        applyMovedPositions(state: move, dx: dx, dy: dy)
        if !displayOptions.allowFreeFormPlacement && !document.breadboards.isEmpty && move.originalBreadboards.isEmpty {
            guard let snap = resolveMovedComponentsBreadboardSnap(state: move, dx: dx, dy: dy) else {
                document = original
                callbacks.onDocumentChange(original, false)
                callbacks.onCancelUndoGroup?()
                callbacks.onEndUndoGroup?()
                didRecordUndoForDrag = false
                showFreeFormDisabledFeedback()
                return
            }
            if snap != .zero {
                applyMovedPositions(state: move, dx: dx + snap.x, dy: dy + snap.y)
            }
        }
        simplifyModifiedOrthogonalWires(wireIDs: Set(move.originalWireWaypoints.keys))
        callbacks.onDocumentChange(document, false)
        callbacks.onEndUndoGroup?()
        didRecordUndoForDrag = false
        needsDisplay = true
    }

    /// The heat-map scale, beside the mini-map. Its range covers the recent samples, so an AC
    /// signal does not make the numbers flicker.
    private func drawVoltageLegend(in ctx: CGContext, theme: CanvasTheme) {
        guard !snapshot.nodeVoltages.isEmpty else { return }
        let size = VoltageLegend.size
        let trailing = miniMapRect().map { $0.minX - 10 } ?? bounds.maxX - rightSidebarInset - 14
        let rect = CGRect(
            x: trailing - size.width, y: bounds.maxY - 50 - bottomPanelInset - size.height,
            width: size.width, height: size.height
        )
        guard rect.minX >= leftSidebarInset + 8, rect.minY >= bounds.minY + 8 else { return }
        let samples = snapshotRing.snapshots.isEmpty ? [snapshot] : snapshotRing.snapshots
        let range = VoltageLegend.range(for: samples.lazy.flatMap(\.nodeVoltages.values))
        VoltageLegend.draw(range: range, in: rect, theme: theme, ctx: ctx)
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
        } else if case .component(let typeID, let rotation, let part) = activeDropPayload,
                  let gridPt = activeDropGridPoint,
                  let desc = placementDocument(for: part).descriptor(for: typeID) {
            let ghost = part?.instance(label: "", position: gridPt, rotation: rotation)
                ?? ComponentInstance(typeID: typeID, label: "", position: gridPt, rotation: rotation)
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

    // MARK: - Wire Waypoint & Midpoint Handles

    private struct WireMidpointHandle {
        let wireID: UUID
        let insertIndex: Int
        let canvasPoint: CGPoint
        let gridPoint: GridPoint
    }

    private func wireMidpointHandles(for wire: Wire) -> [WireMidpointHandle] {
        guard wire.routingStyle == .orthogonal,
              let startGrid = document.worldPosition(for: wire.start),
              let endGrid = document.worldPosition(for: wire.end) else {
            return []
        }

        let pitch = CGFloat(CircuitMetrics.gridPitch)
        let minSegLen = pitch * 1.25
        let existingWaypointPts = wire.waypoints.map { $0.toCanvasPoint() }
        let anchors = [startGrid] + wire.waypoints + [endGrid]
        var handles: [WireMidpointHandle] = []

        for intervalIndex in 0..<(anchors.count - 1) {
            let segRoute = WireRouter.route(from: anchors[intervalIndex], to: anchors[intervalIndex + 1], style: .orthogonal)
            let segCanvas = segRoute.map { $0.toCanvasPoint() }
            guard segCanvas.count >= 2 else { continue }
            for i in 0..<(segCanvas.count - 1) {
                let a = segCanvas[i]
                let b = segCanvas[i + 1]
                let len = hypot(b.x - a.x, b.y - a.y)
                guard len >= minSegLen else { continue }
                let mid = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
                let tooCloseToWaypoint = existingWaypointPts.contains { hypot($0.x - mid.x, $0.y - mid.y) < 12.0 }
                if !tooCloseToWaypoint {
                    handles.append(
                        WireMidpointHandle(
                            wireID: wire.id,
                            insertIndex: intervalIndex,
                            canvasPoint: mid,
                            gridPoint: snappedGridPoint(for: mid)
                        )
                    )
                }
            }
        }

        return handles
    }

    private func drawSelectedWireHandles(in ctx: CGContext, theme: CanvasTheme, wires: [Wire]) {
        guard !selection.wireIDs.isEmpty else { return }
        let invScale = 1.0 / zoom
        let wpRadius: CGFloat = 3.5 * invScale
        let diamondR: CGFloat = 3.5 * invScale

        for wire in wires where selection.wireIDs.contains(wire.id) {
            // 1. Midpoint diamond bend handles on orthogonal segments
            let midpoints = wireMidpointHandles(for: wire)
            for h in midpoints {
                let isHovered = (hoveredMidpointHandle?.wireID == wire.id
                    && hoveredMidpointHandle?.insertIndex == h.insertIndex
                    && hoveredMidpointHandle?.gridPoint == h.gridPoint)
                let r = isHovered ? diamondR * 1.25 : diamondR
                let diamond = CGMutablePath()
                diamond.move(to: CGPoint(x: h.canvasPoint.x, y: h.canvasPoint.y - r))
                diamond.addLine(to: CGPoint(x: h.canvasPoint.x + r, y: h.canvasPoint.y))
                diamond.addLine(to: CGPoint(x: h.canvasPoint.x, y: h.canvasPoint.y + r))
                diamond.addLine(to: CGPoint(x: h.canvasPoint.x - r, y: h.canvasPoint.y))
                diamond.closeSubpath()

                ctx.addPath(diamond)
                ctx.setFillColor(
                    isHovered
                        ? theme.accentBlue
                        : (theme.isDark ? CGColor(red: 0.14, green: 0.18, blue: 0.25, alpha: 0.96) : CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
                )
                ctx.fillPath()

                ctx.addPath(diamond)
                ctx.setStrokeColor(isHovered ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.95) : theme.accentBlue)
                ctx.setLineWidth(invScale)
                ctx.strokePath()
            }

            // 2. Draggable circular waypoint handles
            for (index, wp) in wire.waypoints.enumerated() {
                let p = wp.toCanvasPoint()
                let isDraggingThis: Bool
                if case .draggingWaypoint(let dwID, let dwIdx, _) = dragMode {
                    isDraggingThis = (dwID == wire.id && dwIdx == index)
                } else {
                    isDraggingThis = false
                }
                let isHovered = isDraggingThis || (hoveredWaypointHandle?.wireID == wire.id && hoveredWaypointHandle?.index == index)
                let r = isHovered ? wpRadius * 1.25 : wpRadius
                let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)

                ctx.setFillColor(
                    isHovered
                        ? theme.accentBlue
                        : (theme.isDark ? CGColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 1.0) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                )
                ctx.fillEllipse(in: rect)

                ctx.setStrokeColor(isHovered ? CGColor(red: 1, green: 1, blue: 1, alpha: 1) : theme.accentBlue)
                ctx.setLineWidth(invScale)
                ctx.strokeEllipse(in: rect)
            }
        }
    }

    private func hitTestWaypointHandle(worldPoint: CGPoint, tolerance: CGFloat? = nil) -> (wire: Wire, index: Int)? {
        let tolerance = tolerance ?? max(7, 8 / zoom)
        guard !selection.wireIDs.isEmpty else { return nil }
        let tol = tolerance * hitToleranceScale
        for wire in looseWires.reversed() where selection.wireIDs.contains(wire.id) {
            for (idx, wp) in wire.waypoints.enumerated().reversed() {
                let p = wp.toCanvasPoint()
                if hypot(worldPoint.x - p.x, worldPoint.y - p.y) <= tol {
                    return (wire, idx)
                }
            }
        }
        return nil
    }

    private func hitTestMidpointHandle(worldPoint: CGPoint, tolerance: CGFloat? = nil) -> WireMidpointHandle? {
        let tolerance = tolerance ?? max(7, 8 / zoom)
        guard !selection.wireIDs.isEmpty else { return nil }
        let tol = tolerance * hitToleranceScale
        for wire in looseWires.reversed() where selection.wireIDs.contains(wire.id) {
            for h in wireMidpointHandles(for: wire) {
                if hypot(worldPoint.x - h.canvasPoint.x, worldPoint.y - h.canvasPoint.y) <= tol {
                    return h
                }
            }
        }
        return nil
    }

    private func waypointInsertionIndex(for wire: Wire, worldPoint: CGPoint) -> Int {
        guard let startGrid = document.worldPosition(for: wire.start),
              let endGrid = document.worldPosition(for: wire.end) else {
            return wire.waypoints.count
        }
        let anchors = [startGrid] + wire.waypoints + [endGrid]
        var bestIndex = wire.waypoints.count
        var bestDist = CGFloat.greatestFiniteMagnitude

        for intervalIndex in 0..<(anchors.count - 1) {
            let pts = WireRouter.route(from: anchors[intervalIndex], to: anchors[intervalIndex + 1], style: wire.routingStyle).map { $0.toCanvasPoint() }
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
                    let d = distanceFromPoint(worldPoint, toSegment: prev, cur)
                    if d < bestDist {
                        bestDist = d
                        bestIndex = intervalIndex
                    }
                    prev = cur
                }
            } else {
                for i in 0..<max(0, pts.count - 1) {
                    let d = distanceFromPoint(worldPoint, toSegment: pts[i], pts[i + 1])
                    if d < bestDist {
                        bestDist = d
                        bestIndex = intervalIndex
                    }
                }
            }
        }
        return bestIndex
    }

    private func insertWaypoint(on wire: Wire, at worldPoint: CGPoint) {
        let gp = snappedGridPoint(for: worldPoint)
        setSelection(CanvasSelection(wireIDs: [wire.id]))
        guard let wireIdx = document.wires.firstIndex(where: { $0.id == wire.id }) else { return }
        let startGrid = document.worldPosition(for: wire.start)
        let endGrid = document.worldPosition(for: wire.end)
        if gp == startGrid || gp == endGrid || wire.waypoints.contains(gp) {
            return
        }
        let insertIdx = waypointInsertionIndex(for: wire, worldPoint: worldPoint)
        callbacks.onBeginUndoGroup?()
        var updated = document
        let safeIdx = max(0, min(updated.wires[wireIdx].waypoints.count, insertIdx))
        updated.wires[wireIdx].waypoints.insert(gp, at: safeIdx)
        document = updated
        callbacks.onDocumentChange(updated, false)
    }

    private func removeWaypoint(wireID: UUID, index: Int) {
        guard let wireIdx = document.wires.firstIndex(where: { $0.id == wireID }),
              index >= 0,
              index < document.wires[wireIdx].waypoints.count else {
            return
        }
        callbacks.onBeginUndoGroup?()
        var updated = document
        updated.wires[wireIdx].waypoints.remove(at: index)
        hoveredWaypointHandle = nil
        document = updated
        callbacks.onDocumentChange(updated, false)
        callbacks.onEndUndoGroup?()
    }

    // MARK: - Detachable Wire Endpoints

    private func drawWireEndpointHandles(in ctx: CGContext, theme: CanvasTheme, document doc: CircuitDocument) {
        guard tool == .select, !selection.wireIDs.isEmpty else { return }
        let invScale = 1.0 / zoom
        var dragged: [WireEndpointRef] = []
        if case .draggingEndpoint(let state) = dragMode {
            dragged = state.moving
        }

        for wire in doc.wires where selection.wireIDs.contains(wire.id) {
            for (atStart, endpoint) in [(true, wire.start), (false, wire.end)] {
                guard let grid = doc.worldPosition(for: endpoint) else { continue }
                let ref = WireEndpointRef(wireID: wire.id, atStart: atStart)
                ComponentRenderer.drawWireEndpointHandle(
                    at: grid.toCanvasPoint(),
                    isActive: hoveredEndpointHandle == ref || dragged.contains(ref),
                    scale: invScale,
                    theme: theme,
                    in: ctx
                )
            }
        }

        // Ring the snap target while dragging.
        if case .draggingEndpoint(let state) = dragMode, state.didMove,
           let target = state.target, let grid = document.worldPosition(for: target) {
            let center = grid.toCanvasPoint()
            let r = 7.0 * invScale
            ctx.setStrokeColor(theme.accentBlue)
            ctx.setLineWidth(invScale)
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }
    }

    /// Nearest endpoint handle of a selected wire; the topmost wire wins ties.
    private func hitTestEndpointHandle(worldPoint: CGPoint, tolerance: CGFloat? = nil) -> WireEndpointRef? {
        let tolerance = tolerance ?? max(7, 8 / zoom)
        guard tool == .select, !selection.wireIDs.isEmpty else { return nil }
        var bestDist = tolerance * hitToleranceScale
        var best: WireEndpointRef?
        for wire in looseWires.reversed() where selection.wireIDs.contains(wire.id) {
            for (atStart, endpoint) in [(true, wire.start), (false, wire.end)] {
                guard let p = document.worldPosition(for: endpoint)?.toCanvasPoint() else { continue }
                let d = hypot(worldPoint.x - p.x, worldPoint.y - p.y)
                if d < bestDist || (best == nil && d <= bestDist) {
                    bestDist = d
                    best = WireEndpointRef(wireID: wire.id, atStart: atStart)
                }
            }
        }
        return best
    }

    private func beginEndpointDrag(_ ref: WireEndpointRef, atView vp: CGPoint, shared: Bool) {
        guard let wire = document.wires.first(where: { $0.id == ref.wireID }) else { return }
        let original = ref.atStart ? wire.start : wire.end
        guard let originalWorld = document.worldPosition(for: original) else { return }

        var moving = [ref]
        if shared {
            moving = []
            for other in document.wires {
                if document.worldPosition(for: other.start) == originalWorld {
                    moving.append(WireEndpointRef(wireID: other.id, atStart: true))
                }
                if document.worldPosition(for: other.end) == originalWorld {
                    moving.append(WireEndpointRef(wireID: other.id, atStart: false))
                }
            }
        }

        dragMode = .draggingEndpoint(EndpointDragState(
            moving: moving,
            original: original,
            originalWorld: originalWorld,
            startView: vp,
            target: nil,
            didMove: false
        ))
        lastSnapKey = snapKey(original)
        hoverTooltip = nil
        NSCursor.closedHand.push()
        needsDisplay = true
    }

    private func dragEndpoint(_ state: EndpointDragState, toView vp: CGPoint, world wp: CGPoint) {
        var state = state
        // A click that wobbles must not detach the wire.
        guard state.didMove || hypot(vp.x - state.startView.x, vp.y - state.startView.y) > 3.0 else { return }
        state.didMove = true
        isDragOverSidebar = isPointInSidebarExclusion(vp)
        state.target = isDragOverSidebar ? nil : endpointDragTarget(at: wp, original: state.original)
        noteSnap(snapKey(state.target))
        dragMode = .draggingEndpoint(state)
        needsDisplay = true
    }

    private func endpointDragTarget(at wp: CGPoint, original: PinEndpoint) -> PinEndpoint {
        if let pinHit = hitTestPin(worldPoint: wp) {
            return .componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id)
        }
        if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
            return .breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id)
        }
        let grid = snappedGridPoint(for: wp)
        // With free-form off, an attached end pulls onto a nearby hole. Free junctions stay free.
        if requiresBreadboardTarget(original: original),
           let delta = nearestBreadboardHoleDelta(from: grid, maxRadius: 3, in: document) {
            let snapped = grid + delta
            for bb in document.breadboards.reversed() {
                if let hole = bb.hole(atWorldPoint: snapped) {
                    return .breadboardHole(breadboardID: bb.id, holeID: hole.id)
                }
            }
        }
        return .gridJunction(grid)
    }

    private func requiresBreadboardTarget(original: PinEndpoint) -> Bool {
        if case .gridJunction = original { return false }
        return !displayOptions.allowFreeFormPlacement && !document.breadboards.isEmpty
    }

    /// The document with the dragged endpoints moved to `target`, or `nil` if that would collapse a wire.
    private func documentMovingEndpoints(_ state: EndpointDragState, to target: PinEndpoint) -> CircuitDocument? {
        guard let newWorld = document.worldPosition(for: target),
              newWorld != state.originalWorld else { return nil }
        var updated = document
        for i in updated.wires.indices {
            let wire = updated.wires[i]
            let startMoved = state.moving.contains(WireEndpointRef(wireID: wire.id, atStart: true))
            let endMoved = state.moving.contains(WireEndpointRef(wireID: wire.id, atStart: false))
            guard startMoved || endMoved,
                  let oldStart = document.worldPosition(for: wire.start),
                  let oldEnd = document.worldPosition(for: wire.end) else { continue }
            let newStart = startMoved ? newWorld : oldStart
            let newEnd = endMoved ? newWorld : oldEnd
            guard newStart != newEnd else { return nil }
            if startMoved { updated.wires[i].start = target }
            if endMoved { updated.wires[i].end = target }
            if wire.routingStyle == .orthogonal {
                updated.wires[i].waypoints = rubberBandOrthogonalWaypoints(
                    origWaypoints: wire.waypoints,
                    origStart: oldStart,
                    origEnd: oldEnd,
                    newStart: newStart,
                    newEnd: newEnd,
                    startMoved: startMoved,
                    endMoved: endMoved,
                    dx: newWorld.x - state.originalWorld.x,
                    dy: newWorld.y - state.originalWorld.y
                )
            }
        }
        return updated
    }

    private func finishEndpointDrag(_ state: EndpointDragState, releasedAt vp: CGPoint) {
        lastSnapKey = nil
        guard state.didMove, !isPointInSidebarExclusion(vp), let target = state.target else { return }
        if requiresBreadboardTarget(original: state.original), case .gridJunction = target {
            showFreeFormDisabledFeedback()
            return
        }
        guard let updated = documentMovingEndpoints(state, to: target), updated != document else { return }
        document = updated
        callbacks.onDocumentChange(updated, true)
    }

    private func cancelEndpointDrag() {
        guard case .draggingEndpoint = dragMode else { return }
        dragMode = .none
        isDragOverSidebar = false
        lastSnapKey = nil
        NSCursor.pop()
        needsDisplay = true
    }

    // MARK: - Multimeter Probe Target Resolution

    private func resolveProbeTarget(at worldPoint: CGPoint) -> (endpoint: PinEndpoint, worldGrid: GridPoint) {
        if let pinHit = hitTestPin(worldPoint: worldPoint) {
            return (
                .componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id),
                pinHit.component.worldPosition(for: pinHit.pin)
            )
        }
        if let holeHit = hitTestBreadboardHole(worldPoint: worldPoint) {
            return (
                .breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id),
                holeHit.breadboard.worldPosition(for: holeHit.hole)
            )
        }
        let gp = snappedGridPoint(for: worldPoint)
        return (.gridJunction(gp), gp)
    }

    // MARK: - Canvas Mini-Map

    private struct MiniMapTransform {
        let mapRect: CGRect
        let innerRect: CGRect
        let worldRect: CGRect
        let scale: CGFloat
        let offsetX: CGFloat
        let offsetY: CGFloat

        func worldToMap(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: innerRect.minX + offsetX + (p.x - worldRect.minX) * scale,
                y: innerRect.minY + offsetY + (p.y - worldRect.minY) * scale
            )
        }

        func worldRectToMap(_ r: CGRect) -> CGRect {
            let tl = worldToMap(CGPoint(x: r.minX, y: r.minY))
            return CGRect(x: tl.x, y: tl.y, width: r.width * scale, height: r.height * scale)
        }

        func mapToWorld(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: worldRect.minX + (p.x - innerRect.minX - offsetX) / max(0.0001, scale),
                y: worldRect.minY + (p.y - innerRect.minY - offsetY) / max(0.0001, scale)
            )
        }
    }

    private func shouldShowMiniMap() -> Bool {
        displayOptions.showMiniMap && (!document.breadboards.isEmpty || !document.components.isEmpty
            || !document.pcbBoards.isEmpty || !document.labels.isEmpty || !document.netLabels.isEmpty)
    }

    /// Keeps the mini-map where it would cover the circuit, for the picture in Settings.
    var alwaysShowsMiniMap = false

    private func miniMapRect() -> CGRect? {
        guard shouldShowMiniMap() else { return nil }
        let width: CGFloat = 160
        let height: CGFloat = 104
        let x = bounds.maxX - rightSidebarInset - 14 - width
        let y = bounds.maxY - 50 - bottomPanelInset - height
        guard x >= leftSidebarInset + 8, y >= bounds.minY + 8 else { return nil }
        let rect = CGRect(x: x, y: y, width: width, height: height)
        // Never taken away while it is being dragged in.
        if case .miniMap = dragMode { return rect }
        return alwaysShowsMiniMap || !isMiniMapInTheWay(rect) ? rect : nil
    }

    /// The map steps aside rather than cover part of the circuit when it is of little use, as the
    /// circuit is all in view, or when docked panes or the split leave too little room for both.
    private func isMiniMapInTheWay(_ rect: CGRect) -> Bool {
        let topLeft = viewToWorld(CGPoint(x: rect.minX, y: rect.minY))
        let covered = CGRect(x: topLeft.x, y: topLeft.y, width: rect.width / zoom, height: rect.height / zoom)
        let coversBoard = document.breadboards.contains { board in
            let size = board.spec.gridSize
            return covered.intersects(CGRect(
                origin: board.position.toCanvasPoint(),
                size: CGSize(width: CGFloat(size.width) * ComponentRenderer.pitch,
                             height: CGFloat(size.height) * ComponentRenderer.pitch)
            ))
        }
        let coversCircuit = coversBoard || document.components.contains { component in
            guard let descriptor = document.descriptor(for: component.typeID) else { return false }
            return covered.intersects(ComponentRenderer.componentWorldBounds(component: component, descriptor: descriptor))
        }
        guard coversCircuit else { return false }

        let visible = CGRect(
            x: leftSidebarInset, y: topPanelInset,
            width: max(0, bounds.width - leftSidebarInset - rightSidebarInset),
            height: max(0, bounds.height - topPanelInset - bottomPanelInset)
        )
        if visible.width < rect.width * 3 || visible.height < rect.height * 4 { return true }
        let content = CircuitExporter.contentBounds(for: document)
        let contentOrigin = worldToView(content.origin)
        return visible.contains(CGRect(
            x: contentOrigin.x, y: contentOrigin.y, width: content.width * zoom, height: content.height * zoom
        ))
    }

    private func miniMapTransform() -> MiniMapTransform? {
        guard let mapRect = miniMapRect() else { return nil }
        let pad: CGFloat = 8
        let innerRect = mapRect.insetBy(dx: pad, dy: pad)
        var worldRect = CircuitExporter.contentBounds(for: document).insetBy(dx: -44, dy: -44)

        if let redEP = multimeterProbes.redEndpoint, let gp = document.worldPosition(for: redEP) {
            let p = gp.toCanvasPoint()
            worldRect = worldRect.union(CGRect(x: p.x - 40, y: p.y - 40, width: 80, height: 80))
        }
        if let blackEP = multimeterProbes.blackEndpoint, let gp = document.worldPosition(for: blackEP) {
            let p = gp.toCanvasPoint()
            worldRect = worldRect.union(CGRect(x: p.x - 40, y: p.y - 40, width: 80, height: 80))
        }

        let ww = max(120, worldRect.width)
        let wh = max(80, worldRect.height)
        let scale = min(innerRect.width / ww, innerRect.height / wh)
        let drawnW = ww * scale
        let drawnH = wh * scale
        let offsetX = (innerRect.width - drawnW) * 0.5
        let offsetY = (innerRect.height - drawnH) * 0.5

        return MiniMapTransform(
            mapRect: mapRect,
            innerRect: innerRect,
            worldRect: worldRect,
            scale: scale,
            offsetX: offsetX,
            offsetY: offsetY
        )
    }

    private func panToMiniMapViewPoint(_ viewPoint: CGPoint) {
        guard let tf = miniMapTransform() else { return }
        let targetWorld = tf.mapToWorld(viewPoint)
        let visibleMinX = bounds.minX + leftSidebarInset
        let visibleMaxX = bounds.maxX - rightSidebarInset
        let visibleCenterView = CGPoint(
            x: (visibleMinX + visibleMaxX) * 0.5,
            y: bounds.midY - bottomPanelInset * 0.5
        )
        panOffset = CGPoint(
            x: visibleCenterView.x - targetWorld.x * zoom,
            y: visibleCenterView.y - targetWorld.y * zoom
        )
    }

    private func drawMiniMap(in ctx: CGContext, theme: CanvasTheme) {
        guard let tf = miniMapTransform() else { return }
        let mapRect = tf.mapRect
        let bgPath = CGPath(roundedRect: mapRect, cornerWidth: 8, cornerHeight: 8, transform: nil)

        ctx.saveGState()

        // Translucent card background with crisp border
        ctx.saveGState()
        ctx.addPath(bgPath)
        ctx.setFillColor(
            theme.isDark
                ? CGColor(red: 0.086, green: 0.106, blue: 0.145, alpha: 0.84)
                : CGColor(red: 0.985, green: 0.990, blue: 1.0, alpha: 0.88)
        )
        ctx.fillPath()
        ctx.restoreGState()

        // Clip miniature scene cleanly inside rounded rect
        ctx.saveGState()
        ctx.addPath(bgPath)
        ctx.clip()

        // 1. Breadboards
        for bb in document.breadboards {
            let origin = bb.position.toCanvasPoint()
            let r = CGRect(
                x: origin.x,
                y: origin.y,
                width: CGFloat(bb.spec.gridSize.width) * ComponentRenderer.pitch,
                height: CGFloat(bb.spec.gridSize.height) * ComponentRenderer.pitch
            )
            let mr = tf.worldRectToMap(r)
            let p = CGPath(roundedRect: mr, cornerWidth: 2, cornerHeight: 2, transform: nil)
            let palette = BreadboardPalette(finish: bb.colorTheme)
            ctx.addPath(p)
            ctx.setFillColor(palette.body)
            ctx.fillPath()
            ctx.addPath(p)
            ctx.setStrokeColor(palette.border)
            ctx.setLineWidth(0.7)
            ctx.strokePath()
        }

        for board in document.pcbBoards where PCBRenderer.showsOnCircuitCanvas(document) {
            ctx.setFillColor(PCBRenderer.maskColor(board.solderMask))
            ctx.fill(tf.worldRectToMap(PCBRenderer.rect(of: board)))
        }

        // 2. Wires
        ctx.setLineWidth(1.0)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for wire in document.wires {
            guard let startGrid = document.worldPosition(for: wire.start),
                  let endGrid = document.worldPosition(for: wire.end) else { continue }
            let pts = WireRouter.route(from: startGrid, to: endGrid, style: wire.routingStyle, waypoints: wire.waypoints)
                .map { tf.worldToMap($0.toCanvasPoint()) }
            guard pts.count >= 2 else { continue }
            let wColor = theme.color(for: wire.color)
            ctx.setStrokeColor(wColor.copy(alpha: 0.82) ?? wColor)
            ctx.beginPath()
            ctx.move(to: pts[0])
            for pt in pts.dropFirst() {
                ctx.addLine(to: pt)
            }
            ctx.strokePath()
        }

        // 3. Components
        for comp in document.components {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            let wr = ComponentRenderer.componentWorldBounds(component: comp, descriptor: desc)
            var mr = tf.worldRectToMap(wr)
            if mr.width < 3.5 {
                let cx = mr.midX
                mr.origin.x = cx - 1.75
                mr.size.width = 3.5
            }
            if mr.height < 2.8 {
                let cy = mr.midY
                mr.origin.y = cy - 1.4
                mr.size.height = 2.8
            }
            let compColor: CGColor
            switch desc.category {
            case .power:
                compColor = theme.dangerRed.copy(alpha: 0.88) ?? theme.dangerRed
            case .boards:
                compColor = theme.okGreen.copy(alpha: 0.82) ?? theme.okGreen
            case .diodesLEDs:
                compColor = theme.warningAmber.copy(alpha: 0.88) ?? theme.warningAmber
            case .outputs:
                compColor = theme.electricCyan.copy(alpha: 0.85) ?? theme.electricCyan
            default:
                compColor = theme.isDark
                    ? CGColor(red: 0.66, green: 0.74, blue: 0.86, alpha: 0.85)
                    : CGColor(red: 0.28, green: 0.34, blue: 0.44, alpha: 0.82)
            }
            let cp = CGPath(roundedRect: mr, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            ctx.addPath(cp)
            ctx.setFillColor(compColor)
            ctx.fillPath()
        }

        // 4. Placed multimeter probe dots
        if let redEP = multimeterProbes.redEndpoint, let gp = document.worldPosition(for: redEP) {
            let p = tf.worldToMap(gp.toCanvasPoint())
            ctx.setFillColor(CGColor(red: 1.0, green: 0.231, blue: 0.188, alpha: 1.0))
            ctx.fillEllipse(in: CGRect(x: p.x - 2.6, y: p.y - 2.6, width: 5.2, height: 5.2))
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
            ctx.setLineWidth(0.7)
            ctx.strokeEllipse(in: CGRect(x: p.x - 2.6, y: p.y - 2.6, width: 5.2, height: 5.2))
        }
        if let blackEP = multimeterProbes.blackEndpoint, let gp = document.worldPosition(for: blackEP) {
            let p = tf.worldToMap(gp.toCanvasPoint())
            ctx.setFillColor(CGColor(red: 0.173, green: 0.173, blue: 0.180, alpha: 1.0))
            ctx.fillEllipse(in: CGRect(x: p.x - 2.6, y: p.y - 2.6, width: 5.2, height: 5.2))
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
            ctx.setLineWidth(0.7)
            ctx.strokeEllipse(in: CGRect(x: p.x - 2.6, y: p.y - 2.6, width: 5.2, height: 5.2))
        }

        // 5. Xcode-blue translucent viewport frame showing currently visible canvas area
        let visMinX = bounds.minX + leftSidebarInset
        let visMaxX = max(visMinX + 1, bounds.maxX - rightSidebarInset)
        let visTL = viewToWorld(CGPoint(x: visMinX, y: bounds.minY))
        let visMaxY = bounds.maxY - bottomPanelInset
        let visBR = viewToWorld(CGPoint(x: visMaxX, y: visMaxY))
        let visWorld = CGRect(x: visTL.x, y: visTL.y, width: visBR.x - visTL.x, height: visBR.y - visTL.y)
        // Keep the frame inside the card so it always reads as a closed rectangle,
        // not a lone edge when the visible area is larger than the map.
        let vpRect = tf.worldRectToMap(visWorld).intersection(mapRect.insetBy(dx: 3, dy: 3))
        let vpPath = CGPath(roundedRect: vpRect, cornerWidth: 2, cornerHeight: 2, transform: nil)
        ctx.addPath(vpPath)
        ctx.setFillColor(theme.accentBlue.copy(alpha: 0.14) ?? theme.selectionFill)
        ctx.fillPath()
        ctx.addPath(vpPath)
        ctx.setStrokeColor(theme.accentBlue.copy(alpha: 0.60) ?? theme.accentBlue)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        ctx.restoreGState()

        // Crisp outer frame stroke
        ctx.addPath(bgPath)
        ctx.setStrokeColor(
            theme.isDark
                ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.16)
                : CGColor(red: 0, green: 0, blue: 0, alpha: 0.14)
        )
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        ctx.restoreGState()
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
        return localToWorld(
            ComponentRenderer.mirroredLocalPoint(localPt, for: comp),
            origin: comp.position.toCanvasPoint(),
            rotation: comp.rotation
        )
    }

    private func hitTestGPIODot(worldPoint: CGPoint, tolerance: CGFloat = 7.0) -> (component: ComponentInstance, pin: PinDefinition)? {
        let tol = tolerance * hitToleranceScale
        for comp in document.components.reversed() {
            guard let desc = document.descriptor(for: comp.typeID),
                  desc.category == .boards else {
                continue
            }
            var best: (pin: PinDefinition, dist: CGFloat)?
            for pin in desc.pins where pin.role == .gpio {
                guard let dotWorld = gpioIndicatorDotWorldCenter(for: pin, on: comp, descriptor: desc) else { continue }
                let d = hypot(worldPoint.x - dotWorld.x, worldPoint.y - dotWorld.y)
                if d <= tol {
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
        let tol = tolerance * hitToleranceScale
        var best: (component: ComponentInstance, pin: PinDefinition, dist: CGFloat)?
        for comp in document.components.reversed() {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            for pin in desc.pins {
                let p = comp.worldPosition(for: pin).toCanvasPoint()
                let d = hypot(worldPoint.x - p.x, worldPoint.y - p.y)
                if d <= tol {
                    if let current = best {
                        if d < current.dist {
                            best = (comp, pin, d)
                        }
                    } else {
                        best = (comp, pin, d)
                    }
                }
            }
        }
        return best.map { ($0.component, $0.pin) }
    }

    private func hitTestBreadboardHole(worldPoint: CGPoint, tolerance: CGFloat = 9.0) -> (breadboard: BreadboardInstance, hole: BreadboardHole)? {
        let tol = tolerance * hitToleranceScale
        let centerGrid = GridPoint.fromCanvasPoint(worldPoint)
        let searchRadius = max(0, Int(ceil(tol / ComponentRenderer.pitch)))
        var best: (breadboard: BreadboardInstance, hole: BreadboardHole, dist: CGFloat)?
        for bb in document.breadboards.reversed() {
            for dy in -searchRadius...searchRadius {
                for dx in -searchRadius...searchRadius {
                    let gp = GridPoint(x: centerGrid.x + dx, y: centerGrid.y + dy)
                    if let hole = bb.hole(atWorldPoint: gp) {
                        let hp = bb.worldPosition(for: hole).toCanvasPoint()
                        let d = hypot(worldPoint.x - hp.x, worldPoint.y - hp.y)
                        if d <= tol {
                            if let current = best {
                                if d < current.dist {
                                    best = (bb, hole, d)
                                }
                            } else {
                                best = (bb, hole, d)
                            }
                        }
                    }
                }
            }
        }
        return best.map { ($0.breadboard, $0.hole) }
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

    private func hitTestCanvasLabel(worldPoint: CGPoint) -> CanvasLabel? {
        let equations = equationContext()
        return document.labels.reversed().first { labelWorldRect($0, equations: equations).contains(worldPoint) }
    }

    /// Present only while simulating a document that has equation blocks.
    private func equationContext() -> CircuitEquationContext? {
        guard isSimulationActive,
              document.labels.contains(where: { EquationEvaluator.expression(inLabel: $0.text) != nil })
        else { return nil }
        let nets = equationNets ?? CircuitSimulator.electricalNets(document: document)
        equationNets = nets
        return CircuitEquationContext(document: document, nets: nets, snapshot: snapshot)
    }

    private func labelWorldRect(_ label: CanvasLabel, equations: CircuitEquationContext?) -> CGRect {
        guard let equations, let expression = EquationEvaluator.expression(inLabel: label.text) else {
            return ComponentRenderer.canvasLabelWorldRect(label)
        }
        return ComponentRenderer.equationCardWorldRect(
            label, expression: expression, result: EquationEvaluator.evaluate(expression, context: equations)
        )
    }

    private func hitTestNetLabel(worldPoint: CGPoint) -> NetLabel? {
        document.netLabels.reversed().first { ComponentRenderer.netLabelWorldRect($0).contains(worldPoint) }
    }

    private func labelLayout(for comp: ComponentInstance) -> ComponentRenderer.ComponentLabelLayout? {
        guard let desc = document.descriptor(for: comp.typeID) else { return nil }
        return ComponentRenderer.componentLabelLayout(
            component: comp,
            descriptor: desc,
            telemetry: snapshot.componentTelemetry[comp.id],
            isSimulating: isSimulationActive,
            showReferenceDesignators: displayOptions.showReferenceDesignators,
            showComponentValues: displayOptions.showComponentValues,
            side: currentLabelSides()[comp.id] ?? .above
        )
    }

    /// Component whose reference / value text is under the pointer. Text still in its default spot
    /// over a breadboard hole only wins while its component is selected or hovered, so that
    /// ordinary clicks on holes keep starting wires.
    private func hitTestComponentLabel(worldPoint: CGPoint) -> ComponentInstance? {
        let overHole = hitTestBreadboardHole(worldPoint: worldPoint) != nil
        return document.components.reversed().first { comp in
            guard let layout = labelLayout(for: comp),
                  layout.rect.insetBy(dx: -2, dy: -1).contains(worldPoint) else { return false }
            return !overHole
                || layout.anchor != nil
                || selection.componentIDs.contains(comp.id)
                || hoveredComponentID == comp.id
        }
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
        let tol = tolerance * hitToleranceScale
        let paths = drawnWirePaths()
        return looseWires.reversed().first { paths[$0.id].map { $0.distance(to: worldPoint) <= tol } ?? false }
    }

    private func computeMarqueeSelection(in region: SelectionRegion, additive: Bool,
                                         baseSelection: CanvasSelection) -> CanvasSelection {
        var result = additive ? baseSelection : CanvasSelection()
        for comp in document.components {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            if region.picks(ComponentRenderer.componentWorldBounds(component: comp, descriptor: desc)) {
                result.componentIDs.insert(comp.id)
            }
        }
        // A board is big and always underneath, so every mode needs the whole of it.
        let whole = SelectionRegion(shape: region.shape, enclosing: true)
        for bb in document.breadboards {
            let origin = bb.position.toCanvasPoint()
            let bbRect = CGRect(
                x: origin.x,
                y: origin.y,
                width: CGFloat(bb.spec.gridSize.width) * ComponentRenderer.pitch,
                height: CGFloat(bb.spec.gridSize.height) * ComponentRenderer.pitch
            )
            if whole.picks(bbRect) {
                result.breadboardIDs.insert(bb.id)
            }
        }
        let paths = drawnWirePaths()
        for wire in looseWires where paths[wire.id].map({ region.picks(runs: $0.runs.map(\.points)) }) ?? false {
            result.wireIDs.insert(wire.id)
        }
        for bus in document.wireBuses where bus.collapsed && busIntersects(bus, region.bounds)
            && (!region.enclosing || bus.wireIDs.allSatisfy { id in
                paths[id].map { region.picks(runs: $0.runs.map(\.points)) } ?? true
            }) {
            result.wireIDs.formUnion(bus.wireIDs)
        }
        let equations = equationContext()
        for label in document.labels where region.picks(labelWorldRect(label, equations: equations)) {
            result.labelIDs.insert(label.id)
        }
        for label in document.netLabels where region.picks(ComponentRenderer.netLabelWorldRect(label)) {
            result.netLabelIDs.insert(label.id)
        }
        return result
    }

    func distanceFromPoint(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lenSq = abx * abx + aby * aby
        if lenSq < 0.0001 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * abx + (p.y - a.y) * aby) / lenSq))
        return hypot(p.x - (a.x + t * abx), p.y - (a.y + t * aby))
    }

    // MARK: - Mouse & Scroll Events

    public override func mouseMoved(with event: NSEvent) {
        // Something being carried or placed keeps following; nothing else reacts under a panel.
        if grab == nil, interactivePlacement == nil, isCovered(atWindowPoint: event.locationInWindow) {
            mouseExited(with: event)
            return
        }
        let vp = eventViewPoint(event)
        let wp = viewToWorld(vp)
        hoverViewPoint = vp
        hoverWorldPoint = wp

        let overMiniMap = miniMapRect()?.contains(vp) ?? false
        if overMiniMap != isHoveringMiniMap {
            isHoveringMiniMap = overMiniMap
            window?.invalidateCursorRects(for: self)
            updateCursor()
            needsDisplay = true
        }
        if overMiniMap {
            hoveredEndpointHandle = nil
            hoveredWaypointHandle = nil
            hoveredMidpointHandle = nil
            hoveredOrthogonalSegment = nil
            return
        }

        reportCursorGrid(at: wp)

        let pill = tool != .probe && wiringStart == nil && grab == nil && interactivePlacement == nil
            ? wiringPill(at: vp)?.action : nil
        if pill != hoveredPill {
            hoveredPill = pill
            updateCursor()
        }
        if pill != nil {
            return
        }

        if grab != nil {
            updateGrab(to: wp)
            return
        }

        if interactivePlacement != nil {
            updatePlacementPreview(at: wp)
            needsDisplay = true
            return
        }

        if multimeterProbes.placementMode != .none {
            updateHoverState(at: wp)
            needsDisplay = true
            return
        }

        updateHoverState(at: wp)

        // Check selected wire handles & orthogonal wire segment interiors for subtle hover highlight & cursor
        // (after updateHoverState so newly hovered wires get the resize cursor on the first frame)
        let newEndpointHover = wiringStart == nil && tool != .probe ? hitTestEndpointHandle(worldPoint: wp) : nil
        var newWPHover: (wireID: UUID, index: Int)?
        var newMidHover: (wireID: UUID, insertIndex: Int, gridPoint: GridPoint)?
        var newSegHover: OrthogonalSegmentHit?
        if tool != .wire && tool != .probe && wiringStart == nil && newEndpointHover == nil {
            if let wpHit = hitTestWaypointHandle(worldPoint: wp) {
                newWPHover = (wpHit.wire.id, wpHit.index)
            } else if let midHit = hitTestMidpointHandle(worldPoint: wp) {
                newMidHover = (midHit.wireID, midHit.insertIndex, midHit.gridPoint)
            } else if let segHit = hitTestOrthogonalWireSegment(worldPoint: wp, onlySelectedOrHovered: true) {
                newSegHover = OrthogonalSegmentHit(
                    wireID: segHit.wire.id,
                    segmentIndex: segHit.segmentIndex,
                    isHorizontal: segHit.isHorizontal
                )
            }
        }
        let handleChanged = (newWPHover?.wireID != hoveredWaypointHandle?.wireID || newWPHover?.index != hoveredWaypointHandle?.index)
            || (newMidHover?.wireID != hoveredMidpointHandle?.wireID
                || newMidHover?.insertIndex != hoveredMidpointHandle?.insertIndex
                || newMidHover?.gridPoint != hoveredMidpointHandle?.gridPoint)
            || (newSegHover != hoveredOrthogonalSegment)
            || (newEndpointHover != hoveredEndpointHandle)
        hoveredEndpointHandle = newEndpointHover
        hoveredWaypointHandle = newWPHover
        hoveredMidpointHandle = newMidHover
        hoveredOrthogonalSegment = newSegHover
        if handleChanged {
            window?.invalidateCursorRects(for: self)
            updateCursor()
            needsDisplay = true
        }

        if wiringStart != nil {
            updateWiringPreviewEndpoint(at: wp)
            needsDisplay = true
        }
    }

    public override func mouseExited(with event: NSEvent) {
        isHoveringMiniMap = false
        hoveredComponentID = nil
        hoveredPin = nil
        hoveredBreadboardHole = nil
        hoveredWireID = nil
        hoveredEndpointHandle = nil
        hoveredWaypointHandle = nil
        hoveredMidpointHandle = nil
        hoveredOrthogonalSegment = nil
        hoveredNetWires.removeAll()
        hoveredNetStrips.removeAll()
        hoverTooltip = nil
        hoverQuantity = nil
        lastReportedCursorGrid = nil
        reportHover(nil)
        callbacks.onCursorGridChange?(nil)
        callbacks.onCursorPositionChange?(nil)
        updateCursor()
        needsDisplay = true
    }

    private struct HoverSignature: Equatable {
        let componentID: UUID?
        let pinComponentID: UUID?
        let pinID: String?
        let breadboardID: UUID?
        let holeID: String?
        let wireID: UUID?
        let netWires: Set<UUID>
        let netStrips: [UUID: Set<String>]
        let tooltip: String?
    }

    private var hoverSignature: HoverSignature {
        HoverSignature(
            componentID: hoveredComponentID,
            pinComponentID: hoveredPin?.componentID,
            pinID: hoveredPin?.pinID,
            breadboardID: hoveredBreadboardHole?.breadboardID,
            holeID: hoveredBreadboardHole?.holeID,
            wireID: hoveredWireID,
            netWires: hoveredNetWires,
            netStrips: hoveredNetStrips,
            tooltip: hoverTooltip
        )
    }

    /// Re-hit-tests under the pointer, redrawing only if something visible changed.
    /// Waypoint and segment handles are compared in `mouseMoved`.
    private func updateHoverState(at wp: CGPoint) {
        let previous = hoverSignature
        applyHoverState(at: wp)
        if hoverSignature != previous {
            hoverTooltipAnchor = wp
            needsDisplay = true
        }
    }

    private func applyHoverState(at wp: CGPoint) {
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
            hoverQuantity = .voltage(.endpoint(.componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id)))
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
            return
        }

        // Hovering a component's text counts as hovering the component, which makes it draggable.
        let textOwner = tool == .select ? hitTestComponentLabel(worldPoint: wp) : nil

        if textOwner == nil, let holeHit = hitTestBreadboardHole(worldPoint: wp) {
            hoveredBreadboardHole = (holeHit.breadboard.id, holeHit.hole.id, holeHit.hole.stripID)
            hoveredPin = nil
            hoveredComponentID = nil
            hoveredWireID = nil
            recomputeHoveredNet()
            hoverQuantity = .voltage(.endpoint(.breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id)))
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
            return
        }

        if let comp = textOwner ?? hitTestComponent(worldPoint: wp) {
            hoveredComponentID = comp.id
            hoveredPin = nil
            hoveredBreadboardHole = nil
            hoveredWireID = nil
            hoveredNetWires.removeAll()
            hoveredNetStrips.removeAll()
            hoverQuantity = .current(componentID: comp.id)
            if simActive, let tel = snapshot.componentTelemetry[comp.id], abs(tel.current) > 1e-6 || abs(tel.voltageDrop) > 1e-4 {
                let tip = "\(comp.label) • \(String(format: "%.2f V", tel.voltageDrop)) • \(EngineeringFormatter.format(tel.current, unit: "A", precision: 1))"
                hoverTooltip = tip
                reportHover(tip)
            } else {
                hoverTooltip = nil
                reportHover(comp.label)
            }
            updateCursor()
            return
        }

        if let wire = hitTestWire(worldPoint: wp) {
            hoveredWireID = wire.id
            hoveredComponentID = nil
            hoveredPin = nil
            hoveredBreadboardHole = nil
            recomputeHoveredNet()
            hoverQuantity = .voltage(.wire(wire.id))
            if simActive, let tel = snapshot.wireTelemetry[wire.id] {
                let tip = "Wire • \(String(format: "%.2f V", tel.voltage)) • \(EngineeringFormatter.format(tel.current, unit: "A", precision: 1))"
                hoverTooltip = tip
                reportHover(tip)
            } else {
                hoverTooltip = nil
                reportHover("Wire (\(wire.color.rawValue))")
            }
            updateCursor()
            return
        }

        hoverQuantity = nil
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

    private func reportCursorGrid(at wp: CGPoint) {
        let hole = hitTestBreadboardHole(worldPoint: wp).map { "\($0.breadboard.label) · \($0.hole.displayLabel)" }
        let position = document.resolvedUnits.format(point: snappedGridPoint(for: wp))
        let report = "\(hole ?? "")|\(position)"
        if lastReportedCursorGrid != report {
            lastReportedCursorGrid = report
            callbacks.onCursorGridChange?(hole)
            callbacks.onCursorPositionChange?(position)
        }
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if grab != nil {
            let point = eventViewPoint(event)
            if !isPointInSidebarExclusion(point) {
                updateGrab(to: viewToWorld(point))
                commitGrab()
            }
            return
        }
        didRecordUndoForDrag = false
        isDragOverSidebar = false
        pendingWireProbe = nil
        let vp = eventViewPoint(event)
        let wp = viewToWorld(vp)
        hoverViewPoint = vp
        hoverWorldPoint = wp
        let shift = event.modifierFlags.contains(.shift)
        let option = event.modifierFlags.contains(.option)

        // 0. Mini-map click/drag smoothly pans the viewport
        if miniMapRect()?.contains(vp) == true {
            dragMode = .miniMap
            panToMiniMapViewPoint(vp)
            NSCursor.closedHand.push()
            return
        }

        // 1. Pan mode or Space-drag
        if tool == .pan || isSpaceHeld {
            dragMode = .panning(startView: vp, startPan: panOffset)
            NSCursor.closedHand.push()
            return
        }

        // 1b. Interactive keyboard-to-cursor placement commit
        if let placement = interactivePlacement {
            if isPointInSidebarExclusion(vp) {
                return
            }
            switch placement {
            case .component(let typeID, let rotation, let part):
                let centeredWorld = centeredDropWorldPoint(for: .component(typeID: typeID, rotation: rotation, part: part), cursorWorldPoint: wp)
                let centeredGrid = snappedGridPoint(for: centeredWorld)
                guard let resolvedGrid = resolveBreadboardConstrainedPosition(
                    typeID: typeID,
                    position: centeredGrid,
                    rotation: rotation,
                    in: placementDocument(for: part)
                ) else {
                    showFreeFormDisabledFeedback()
                    return
                }
                cancelInteractivePlacement()
                haptic(.place)
                if let part {
                    callbacks.onPlacePart?(part, resolvedGrid, rotation)
                } else if let onPlace = callbacks.onPlaceComponent {
                    onPlace(typeID, resolvedGrid, rotation)
                } else {
                    callbacks.onDropComponent(typeID, resolvedGrid)
                }
            case .breadboard(let kind):
                let centeredWorld = centeredDropWorldPoint(for: .breadboard(kind: kind), cursorWorldPoint: wp)
                let centeredGrid = snappedGridPoint(for: centeredWorld)
                cancelInteractivePlacement()
                haptic(.place)
                callbacks.onDropBreadboard(kind, centeredGrid)
            }
            return
        }

        // 2. Active multimeter probe placement
        if multimeterProbes.placementMode != .none {
            let isRed = multimeterProbes.placementMode == .placingRed
            let target = resolveProbeTarget(at: wp)
            multimeterProbes.placementMode = .none
            callbacks.onProbePlaced?(isRed, target.endpoint)
            window?.invalidateCursorRects(for: self)
            updateCursor()
            needsDisplay = true
            return
        }

        // 2a. Bus pills sit above everything on the canvas.
        if tool != .probe, wiringStart == nil, let pill = wiringPill(at: vp) {
            perform(pill.action)
            return
        }

        // 2b. Probe tool: switches still operate, everything else is measured.
        if tool == .probe {
            if let dot = hitTestGPIODot(worldPoint: wp, tolerance: 7.0), !option {
                cycleGPIO(dot)
                return
            }
            if !option, hitTestPin(worldPoint: wp) == nil, let comp = hitTestComponent(worldPoint: wp), isOperable(comp) {
                if comp.typeID == "pushbutton" {
                    mutateComponentProperty(id: comp.id, key: "closed", value: .bool(true), recordUndo: false)
                    haptic(.tap)
                    dragMode = .momentaryPress(componentID: comp.id, startView: vp, startWorld: wp)
                } else {
                    handleInteractiveClick(on: comp, worldPoint: wp)
                }
                return
            }
            _ = beginProbe(at: wp, view: vp, option: option)
            return
        }

        // 3. Check active wiring continuation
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
            if let wireHit = hitTestWire(worldPoint: wp) {
                branchWireTJunction(targetWire: wireHit, from: startEP, atWorldPoint: wp)
                return
            }
            // Empty click while wiring: double-click finishes the wire; single-click adds a waypoint.
            let clickedGrid = snappedGridPoint(for: wp)
            if event.clickCount >= 2 {
                if wiringWaypoints.isEmpty && clickedGrid != document.worldPosition(for: startEP) {
                    wiringWaypoints.append(clickedGrid)
                }
                commitWireAtLastWaypoint()
            } else {
                wiringWaypoints.append(clickedGrid)
                haptic(.tap)
                needsDisplay = true
            }
            return
        }

        // 3b. Endpoint handles of selected wires beat the pins and parts under them, so any wire can be detached.
        if let ref = hitTestEndpointHandle(worldPoint: wp) {
            beginEndpointDrag(ref, atView: vp, shared: option)
            return
        }

        // 4. Selected wire waypoint handles (Option-click removes; drag bends) & orthogonal midpoint diamond handles
        if tool != .wire {
            if let wpHit = hitTestWaypointHandle(worldPoint: wp) {
                if option {
                    removeWaypoint(wireID: wpHit.wire.id, index: wpHit.index)
                } else {
                    dragMode = .draggingWaypoint(wireID: wpHit.wire.id, waypointIndex: wpHit.index, didMove: false)
                    NSCursor.closedHand.push()
                }
                return
            }
            // ⌥ while simulating means probe, even over a bend handle.
            if !(option && isSimulationActive), let midHit = hitTestMidpointHandle(worldPoint: wp) {
                dragMode = .draggingMidpoint(
                    wireID: midHit.wireID,
                    insertIndex: midHit.insertIndex,
                    startGrid: midHit.gridPoint,
                    insertedIndex: nil
                )
                NSCursor.closedHand.push()
                return
            }
        }

        // ⌥-click and ⌥-drag probe straight from Select while simulating.
        if tool == .select, option, !shift, isSimulationActive, beginProbe(at: wp, view: vp, option: true) {
            return
        }
        if tool == .select, !shift, !option, isSimulationActive, event.clickCount == 1,
           hitTestPin(worldPoint: wp) == nil, hitTestComponent(worldPoint: wp) == nil,
           let wire = hitTestWire(worldPoint: wp) {
            pendingWireProbe = (wire.id, vp)
        }

        // 4b. Text is drawn on top, so standalone labels and component text win over what is beneath.
        // Pins and GPIO dots keep priority.
        if tool == .select, hitTestPin(worldPoint: wp) == nil, hitTestGPIODot(worldPoint: wp) == nil {
            if let label = hitTestNetLabel(worldPoint: wp) {
                mouseDownOnNetLabel(label, at: wp, shift: shift, clickCount: event.clickCount)
                return
            }
            if let label = hitTestCanvasLabel(worldPoint: wp) {
                mouseDownOnCanvasLabel(label, at: wp, shift: shift, clickCount: event.clickCount)
                return
            }
            if let comp = hitTestComponentLabel(worldPoint: wp) {
                mouseDownOnComponentLabel(comp, at: wp, shift: shift, clickCount: event.clickCount)
                return
            }
        }

        // 5. Double-clicking any wire inserts a waypoint at the clicked grid point and selects it
        if tool != .wire, event.clickCount == 2, let wire = hitTestWire(worldPoint: wp) {
            insertWaypoint(on: wire, at: wp)
            return
        }

        // Hit-test Raspberry Pi GPIO indicator dots so clicking a dot toggles GPIO mode.
        if tool != .wire, let gpioHit = hitTestGPIODot(worldPoint: wp, tolerance: 7.0) {
            cycleGPIO(gpioHit)
            return
        }

        // Only .wire mode starts wires: from a pin, a breadboard hole, or a grid junction.
        if tool == .wire {
            if let pinHit = hitTestPin(worldPoint: wp) {
                beginWire(from: .componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id))
            } else if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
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
                if isSimulationActive { haptic(.tap) }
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

            let moveState = collectMoveDragState(
                startWorld: wp,
                startGrid: snappedGridPoint(for: wp),
                componentIDs: selection.componentIDs,
                breadboardIDs: selection.breadboardIDs,
                labelIDs: selection.labelIDs,
                netLabelIDs: selection.netLabelIDs
            )
            dragMode = .moving(moveState)
            return
        }

        // Check wire click (orthogonal segment interior drag for selected/hovered wires)
        if let segHit = hitTestOrthogonalWireSegment(worldPoint: wp, onlySelectedOrHovered: true) {
            if shift {
                var newSel = selection
                if newSel.wireIDs.contains(segHit.wire.id) {
                    newSel.wireIDs.remove(segHit.wire.id)
                    setSelection(newSel)
                    return
                }
                newSel.wireIDs.insert(segHit.wire.id)
                setSelection(newSel)
            } else if !selection.wireIDs.contains(segHit.wire.id) {
                setSelection(CanvasSelection(wireIDs: [segHit.wire.id]))
            }
            let state = OrthogonalSegmentDragState(
                wireID: segHit.wire.id,
                segmentIndex: segHit.segmentIndex,
                isHorizontal: segHit.isHorizontal,
                basePoints: segHit.points,
                startGrid: snappedGridPoint(for: wp),
                fixedStart: segHit.points[0],
                fixedEnd: segHit.points[segHit.points.count - 1],
                didMove: false
            )
            dragMode = .draggingOrthogonalSegment(state)
            (segHit.isHorizontal ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push()
            return
        }

        if let bus = hitTestBus(worldPoint: wp) {
            let members = Set(bus.wireIDs)
            var newSel = shift ? selection : CanvasSelection()
            if shift && members.isSubset(of: newSel.wireIDs) {
                newSel.wireIDs.subtract(members)
            } else {
                newSel.wireIDs.formUnion(members)
            }
            setSelection(newSel)
            return
        }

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
            let moveState = collectMoveDragState(
                startWorld: wp,
                startGrid: snappedGridPoint(for: wp),
                componentIDs: selection.componentIDs,
                breadboardIDs: selection.breadboardIDs,
                labelIDs: selection.labelIDs,
                netLabelIDs: selection.netLabelIDs
            )
            dragMode = .moving(moveState)
            return
        }

        // Empty canvas drag -> Marquee box selection
        let baseSel = shift ? selection : CanvasSelection()
        if !shift {
            setSelection(CanvasSelection())
        }
        // ⌥-drag draws a lasso whatever the selection mode.
        dragMode = .marquee(points: [wp], rule: option ? .lasso : displayOptions.boxSelection,
                            additive: shift, baseSelection: baseSel)
    }

    private func cycleGPIO(_ hit: (component: ComponentInstance, pin: PinDefinition)) {
        let key = "mode_\(hit.pin.id)"
        let fallback = document.descriptor(for: hit.component.typeID)?.defaultPropertyMap[key]?.stringValue ?? "LOW"
        let current = hit.component.stringProperty(key, default: fallback)
        let order = ["LOW", "HIGH", "BLINK", "INPUT"]
        let next = order[((order.firstIndex(of: current) ?? 0) + 1) % order.count]
        triggerToggle(compID: hit.component.id, propertyKey: key, fallbackValue: .string(next))
    }

    private func mouseDownOnCanvasLabel(_ label: CanvasLabel, at wp: CGPoint, shift: Bool, clickCount: Int) {
        if shift {
            var newSel = selection
            if newSel.labelIDs.remove(label.id) != nil {
                setSelection(newSel)
                return
            }
            newSel.labelIDs.insert(label.id)
            setSelection(newSel)
        } else if !selection.labelIDs.contains(label.id) {
            setSelection(CanvasSelection(labelIDs: [label.id]))
        }

        if clickCount >= 2 {
            callbacks.onEditLabel?(label.id)
            return
        }

        dragMode = .moving(collectMoveDragState(
            startWorld: wp,
            startGrid: snappedGridPoint(for: wp),
            componentIDs: selection.componentIDs,
            breadboardIDs: selection.breadboardIDs,
            labelIDs: selection.labelIDs,
            netLabelIDs: selection.netLabelIDs
        ))
    }

    private func mouseDownOnNetLabel(_ label: NetLabel, at wp: CGPoint, shift: Bool, clickCount: Int) {
        if shift {
            var newSel = selection
            if newSel.netLabelIDs.remove(label.id) != nil {
                setSelection(newSel)
                return
            }
            newSel.netLabelIDs.insert(label.id)
            setSelection(newSel)
        } else if !selection.netLabelIDs.contains(label.id) {
            setSelection(CanvasSelection(netLabelIDs: [label.id]))
        }

        if clickCount >= 2 {
            callbacks.onEditNetLabel?(label.id)
            return
        }

        dragMode = .moving(collectMoveDragState(
            startWorld: wp,
            startGrid: snappedGridPoint(for: wp),
            componentIDs: selection.componentIDs,
            breadboardIDs: selection.breadboardIDs,
            labelIDs: selection.labelIDs,
            netLabelIDs: selection.netLabelIDs
        ))
    }

    private func mouseDownOnComponentLabel(_ comp: ComponentInstance, at wp: CGPoint, shift: Bool, clickCount: Int) {
        if !selection.componentIDs.contains(comp.id) {
            var newSel = shift ? selection : CanvasSelection()
            newSel.componentIDs.insert(comp.id)
            setSelection(newSel)
        }
        if clickCount >= 2 {
            resetLabelOffsets(componentIDs: [comp.id])
            return
        }
        // Dragged offsets are measured from the spot above the part. Starting from wherever the label
        // was placed automatically keeps it under the pointer.
        var start = wp
        if comp.labelOffset == nil, let descriptor = document.descriptor(for: comp.typeID),
           let layout = labelLayout(for: comp) {
            let above = LabelPlacer.rect(
                side: .above,
                bounds: ComponentRenderer.componentWorldBounds(component: comp, descriptor: descriptor),
                size: layout.rect.size
            )
            start.x -= layout.rect.minX - above.minX
            start.y -= layout.rect.minY - above.minY
        }
        dragMode = .draggingComponentLabel(componentID: comp.id, startWorld: start, originalOffset: comp.labelOffset)
    }

    private func dragComponentLabel(componentID: UUID, startWorld: CGPoint, originalOffset: GridPoint?, to wp: CGPoint) {
        guard let index = document.components.firstIndex(where: { $0.id == componentID }) else { return }
        let delta = GridPoint.fromCanvasPoint(CGPoint(x: wp.x - startWorld.x, y: wp.y - startWorld.y))
        let moved = (originalOffset ?? .zero) + delta
        let newOffset: GridPoint? = moved == .zero ? nil : moved
        guard document.components[index].labelOffset != newOffset else { return }
        if !didRecordUndoForDrag {
            callbacks.onBeginUndoGroup?()
            didRecordUndoForDrag = true
        }
        var updated = document
        updated.components[index].labelOffset = newOffset
        document = updated
        callbacks.onDocumentChange(updated, false)
    }

    private func finishComponentLabelDrag(componentID: UUID, originalOffset: GridPoint?, releasedAt vp: CGPoint) {
        guard didRecordUndoForDrag,
              let index = document.components.firstIndex(where: { $0.id == componentID }) else { return }
        var updated = document
        if isPointInSidebarExclusion(vp) {
            updated.components[index].labelOffset = originalOffset
            document = updated
        }
        callbacks.onDocumentChange(updated, false)
        if updated.components[index].labelOffset == originalOffset {
            callbacks.onCancelUndoGroup?()
        }
    }

    /// Snaps moved component text back to its default spot.
    private func resetLabelOffsets(componentIDs: Set<UUID>) {
        var updated = document
        for i in updated.components.indices where componentIDs.contains(updated.components[i].id) {
            updated.components[i].labelOffset = nil
        }
        guard updated != document else { return }
        document = updated
        callbacks.onDocumentChange(updated, true)
    }

    public override func mouseDragged(with event: NSEvent) {
        let vp = eventViewPoint(event)
        let wp = viewToWorld(vp)
        hoverViewPoint = vp
        hoverWorldPoint = wp
        if !(miniMapRect()?.contains(vp) ?? false) {
            reportCursorGrid(at: wp)
        }

        if grab != nil {
            updateGrab(to: wp)
            return
        }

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

        case .miniMap:
            panToMiniMapViewPoint(vp)

        case .draggingWaypoint(let wireID, let wpIndex, let prevMoved):
            let gp = snappedGridPoint(for: wp)
            guard let wireIdx = document.wires.firstIndex(where: { $0.id == wireID }),
                  wpIndex >= 0,
                  wpIndex < document.wires[wireIdx].waypoints.count else {
                break
            }
            if document.wires[wireIdx].waypoints[wpIndex] != gp {
                if !didRecordUndoForDrag {
                    callbacks.onBeginUndoGroup?()
                    didRecordUndoForDrag = true
                }
                var updated = document
                updated.wires[wireIdx].waypoints[wpIndex] = gp
                haptic(.gridStep)
                document = updated
                callbacks.onDocumentChange(updated, false)
                dragMode = .draggingWaypoint(wireID: wireID, waypointIndex: wpIndex, didMove: true)
            } else if !prevMoved {
                dragMode = .draggingWaypoint(wireID: wireID, waypointIndex: wpIndex, didMove: false)
            }

        case .draggingMidpoint(let wireID, let insertIndex, let startGrid, let insertedIndex):
            let gp = snappedGridPoint(for: wp)
            guard let wireIdx = document.wires.firstIndex(where: { $0.id == wireID }) else { break }
            if let activeIdx = insertedIndex {
                guard activeIdx >= 0, activeIdx < document.wires[wireIdx].waypoints.count else { break }
                if document.wires[wireIdx].waypoints[activeIdx] != gp {
                    var updated = document
                    updated.wires[wireIdx].waypoints[activeIdx] = gp
                    haptic(.gridStep)
                    document = updated
                    callbacks.onDocumentChange(updated, false)
                }
            } else if gp != startGrid {
                if !didRecordUndoForDrag {
                    callbacks.onBeginUndoGroup?()
                    didRecordUndoForDrag = true
                }
                var updated = document
                let safeIdx = max(0, min(updated.wires[wireIdx].waypoints.count, insertIndex))
                updated.wires[wireIdx].waypoints.insert(gp, at: safeIdx)
                document = updated
                callbacks.onDocumentChange(updated, false)
                dragMode = .draggingMidpoint(
                    wireID: wireID,
                    insertIndex: insertIndex,
                    startGrid: startGrid,
                    insertedIndex: safeIdx
                )
            }

        case .draggingOrthogonalSegment(var state):
            let gp = snappedGridPoint(for: wp)
            let delta = state.isHorizontal ? (gp.y - state.startGrid.y) : (gp.x - state.startGrid.x)
            guard let wireIdx = document.wires.firstIndex(where: { $0.id == state.wireID }) else { break }
            let movedPts = moveOrthogonalSegment(
                in: state.basePoints,
                segmentIndex: state.segmentIndex,
                isHorizontal: state.isHorizontal,
                delta: delta,
                fixedStart: state.fixedStart,
                fixedEnd: state.fixedEnd
            )
            let newWaypoints = Array(movedPts.dropFirst().dropLast())
            if document.wires[wireIdx].waypoints != newWaypoints {
                if !didRecordUndoForDrag {
                    callbacks.onBeginUndoGroup?()
                    didRecordUndoForDrag = true
                }
                var updated = document
                updated.wires[wireIdx].waypoints = newWaypoints
                document = updated
                callbacks.onDocumentChange(updated, false)
                state.didMove = true
                dragMode = .draggingOrthogonalSegment(state)
            }

        case .draggingEndpoint(let state):
            dragEndpoint(state, toView: vp, world: wp)

        case .moving(let state):
            applyMoveDrag(toView: vp, toWorld: wp, state: state)

        case .marquee(var points, let rule, let additive, let baseSel):
            if rule == .lasso || points.count < 2 {
                points.append(wp)
            } else {
                points[points.count - 1] = wp
            }
            dragMode = .marquee(points: points, rule: rule, additive: additive, baseSelection: baseSel)
            needsDisplay = true

        case .probing(var state):
            state.didDrag = state.didDrag || hypot(vp.x - state.startView.x, vp.y - state.startView.y) > 5.0
            dragMode = .probing(state)
            needsDisplay = true

        case .momentaryPress(let compID, let startView, let startWorld):
            if tool != .probe, hypot(vp.x - startView.x, vp.y - startView.y) > 5.0 {
                // Release momentary press and transition seamlessly into moving the pushbutton
                mutateComponentProperty(id: compID, key: "closed", value: .bool(false), recordUndo: false)
                let startGrid = snappedGridPoint(for: startWorld)
                let moveState = collectMoveDragState(
                    startWorld: startWorld,
                    startGrid: startGrid,
                    componentIDs: [compID],
                    breadboardIDs: []
                )
                dragMode = .moving(moveState)
                applyMoveDrag(toView: vp, toWorld: wp, state: moveState)
            }

        case .draggingComponentLabel(let compID, let startWorld, let originalOffset):
            dragComponentLabel(componentID: compID, startWorld: startWorld, originalOffset: originalOffset, to: wp)

        case .none:
            break
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let vp = eventViewPoint(event)
        let wp = viewToWorld(vp)
        // The click that drops a grab already did its work on mouse down.
        if grab != nil { return }

        defer {
            callbacks.onEndUndoGroup?()
            if let pending = pendingWireProbe, hypot(vp.x - pending.startView.x, vp.y - pending.startView.y) < 4.0 {
                callbacks.onProbe?(.voltage(.wire(pending.wireID)))
            }
            pendingWireProbe = nil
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
        case .panning, .miniMap:
            NSCursor.pop()

        case .draggingWaypoint(_, _, let didMove):
            NSCursor.pop()
            if didMove {
                callbacks.onDocumentChange(document, false)
            }

        case .draggingMidpoint(_, _, _, let insertedIndex):
            NSCursor.pop()
            if insertedIndex != nil {
                callbacks.onDocumentChange(document, false)
            }

        case .draggingOrthogonalSegment(let state):
            NSCursor.pop()
            if state.didMove {
                if let wireIdx = document.wires.firstIndex(where: { $0.id == state.wireID }) {
                    var updated = document
                    let wire = updated.wires[wireIdx]
                    if let startGrid = updated.worldPosition(for: wire.start),
                       let endGrid = updated.worldPosition(for: wire.end) {
                        let full = WireRouter.route(from: startGrid, to: endGrid, style: .orthogonal, waypoints: wire.waypoints)
                        let simplified = simplifyOrthogonalPolyline(full)
                        updated.wires[wireIdx].waypoints = Array(simplified.dropFirst().dropLast())
                        document = updated
                    }
                    callbacks.onDocumentChange(document, false)
                }
            }

        case .draggingEndpoint(let state):
            NSCursor.pop()
            finishEndpointDrag(state, releasedAt: vp)

        case .moving(let state):
            if isPointInSidebarExclusion(vp) {
                let restored = restoreOriginalPositions(state: state)
                if restored != document {
                    document = restored
                }
                callbacks.onDocumentChange(restored, false)
                if didRecordUndoForDrag {
                    callbacks.onCancelUndoGroup?()
                }
            } else {
                var targetDX = 0
                var targetDY = 0
                var shouldFinalizeMove = state.didMove
                if state.freeOffset != .zero {
                    let pitch = CGFloat(CircuitMetrics.gridPitch)
                    targetDX = Int((state.freeOffset.x / pitch).rounded())
                    targetDY = Int((state.freeOffset.y / pitch).rounded())
                    if targetDX != 0 || targetDY != 0 {
                        applyMovedPositions(state: state, dx: targetDX, dy: targetDY)
                        shouldFinalizeMove = true
                    }
                } else if state.didMove {
                    let currGrid = snappedGridPoint(for: wp)
                    targetDX = currGrid.x - state.startGrid.x
                    targetDY = currGrid.y - state.startGrid.y
                }

                if shouldFinalizeMove {
                    // Enforce allowFreeFormPlacement when moving components (not breadboards)
                    if !displayOptions.allowFreeFormPlacement && !document.breadboards.isEmpty && state.originalBreadboards.isEmpty {
                        if let snapDelta = resolveMovedComponentsBreadboardSnap(state: state, dx: targetDX, dy: targetDY) {
                            if snapDelta.x != 0 || snapDelta.y != 0 {
                                applyMovedPositions(state: state, dx: targetDX + snapDelta.x, dy: targetDY + snapDelta.y)
                            }
                            simplifyModifiedOrthogonalWires(wireIDs: Set(state.originalWireWaypoints.keys))
                            callbacks.onDocumentChange(document, false)
                            haptic(.place)
                        } else {
                            let restored = restoreOriginalPositions(state: state)
                            if restored != document {
                                document = restored
                            }
                            callbacks.onDocumentChange(restored, false)
                            if didRecordUndoForDrag {
                                callbacks.onCancelUndoGroup?()
                            }
                            showFreeFormDisabledFeedback()
                        }
                    } else {
                        simplifyModifiedOrthogonalWires(wireIDs: Set(state.originalWireWaypoints.keys))
                        callbacks.onDocumentChange(document, false)
                        haptic(.place)
                    }
                } else if hitTestCanvasLabel(worldPoint: wp) == nil, hitTestNetLabel(worldPoint: wp) == nil, let comp = hitTestComponent(worldPoint: wp) {
                    handleInteractiveClick(on: comp, worldPoint: wp)
                }
            }

        case .marquee(let points, let rule, let additive, let baseSel):
            let region = SelectionRegion(rule: rule, points: points)
            if region.bounds.width > 4 || region.bounds.height > 4 {
                setSelection(computeMarqueeSelection(in: region, additive: additive, baseSelection: baseSel))
            }

        case .momentaryPress(let compID, _, _):
            mutateComponentProperty(id: compID, key: "closed", value: .bool(false), recordUndo: false)

        case .probing(let state):
            finishProbe(state, at: wp)

        case .draggingComponentLabel(let compID, _, let originalOffset):
            finishComponentLabelDrag(componentID: compID, originalOffset: originalOffset, releasedAt: vp)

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
        if grab != nil {
            cancelGrab()
            return
        }
        if interactivePlacement != nil {
            cancelInteractivePlacement()
            return
        }
        if multimeterProbes.placementMode != .none {
            multimeterProbes.placementMode = .none
            window?.invalidateCursorRects(for: self)
            updateCursor()
            needsDisplay = true
            return
        }
        if wiringStart != nil {
            cancelWiring()
            return
        }
        let vp = eventViewPoint(event)
        let wp = viewToWorld(vp)

        // Right-clicking a waypoint handle removes it immediately
        if tool != .wire, let wpHit = hitTestWaypointHandle(worldPoint: wp) {
            removeWaypoint(wireID: wpHit.wire.id, index: wpHit.index)
            return
        }

        if let label = hitTestNetLabel(worldPoint: wp) {
            if !selection.netLabelIDs.contains(label.id) {
                setSelection(CanvasSelection(netLabelIDs: [label.id]))
            }
        } else if let label = hitTestCanvasLabel(worldPoint: wp) {
            if !selection.labelIDs.contains(label.id) {
                setSelection(CanvasSelection(labelIDs: [label.id]))
            }
        } else if let comp = hitTestComponentLabel(worldPoint: wp) ?? hitTestComponent(worldPoint: wp), !selection.componentIDs.contains(comp.id) {
            setSelection(CanvasSelection(componentIDs: [comp.id]))
        } else if let wire = hitTestWire(worldPoint: wp), !selection.wireIDs.contains(wire.id) {
            setSelection(CanvasSelection(wireIDs: [wire.id]))
        } else if let bus = hitTestBus(worldPoint: wp), !selection.wireIDs.isSuperset(of: bus.wireIDs) {
            setSelection(CanvasSelection(wireIDs: Set(bus.wireIDs)))
        }
        let menu = makeContextMenu()
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    public override func scrollWheel(with event: NSEvent) {
        guard !isCovered(atWindowPoint: event.locationInWindow) else { return }
        if let delta = displayOptions.zoomDelta(for: event) {
            let sensitivity = max(0.1, min(4.0, displayOptions.zoomSensitivity))
            let factor = pow(1.0 + 0.008 * sensitivity, delta)
            zoomBy(factor: CGFloat(factor), anchorViewPoint: eventViewPoint(event))
        } else {
            panOffset = CGPoint(
                x: panOffset.x + event.scrollingDeltaX,
                y: panOffset.y + event.scrollingDeltaY
            )
        }
    }

    public override func magnify(with event: NSEvent) {
        guard !isCovered(atWindowPoint: event.locationInWindow) else { return }
        let sensitivity = max(0.1, min(4.0, displayOptions.zoomSensitivity))
        let factor = max(0.5, min(2.0, 1.0 + event.magnification * sensitivity))
        zoomBy(factor: factor, anchorViewPoint: eventViewPoint(event))
    }

    // MARK: - Keyboard Events

    public override func keyDown(with event: NSEvent) {
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if grab != nil {
            switch event.keyCode {
            case 53: // Escape
                cancelGrab()
                return
            case 36, 76: // Return / Enter
                commitGrab()
                return
            case 49: // Space still pans.
                break
            default:
                cancelGrab()
            }
        }
        switch event.keyCode {
        case 36, 76: // Return / Enter
            if wiringStart != nil {
                if !wiringWaypoints.isEmpty {
                    commitWireAtLastWaypoint()
                } else {
                    cancelWiring()
                }
            } else {
                super.keyDown(with: event)
            }
        case 53: // Escape
            if case .draggingEndpoint = dragMode {
                cancelEndpointDrag()
            } else if case .probing = dragMode {
                dragMode = .none
                needsDisplay = true
            } else if tool == .probe {
                callbacks.onToolChange?(.select)
            } else if interactivePlacement != nil {
                cancelInteractivePlacement()
            } else if multimeterProbes.placementMode != .none {
                multimeterProbes.placementMode = .none
                window?.invalidateCursorRects(for: self)
                updateCursor()
                needsDisplay = true
            } else if tool == .wire {
                cancelWiring()
                callbacks.onToolChange?(.select)
            } else if wiringStart != nil {
                cancelWiring()
            } else if !selection.isEmpty {
                setSelection(CanvasSelection())
            }
        case 51, 117: // Delete / Forward Delete
            if wiringStart != nil {
                if !wiringWaypoints.isEmpty {
                    wiringWaypoints.removeLast()
                    updateWiringPreviewEndpoint(at: hoverWorldPoint)
                    needsDisplay = true
                } else {
                    cancelWiring()
                }
            } else {
                deleteSelection()
            }
        case 123, 124, 125, 126: // Arrows
            if wiringStart == nil, hasNudgeableSelection,
               event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
                let step = event.modifierFlags.contains(.shift) ? 5 : 1
                let dx = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
                let dy = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
                nudgeSelection(dx: dx, dy: dy)
            } else {
                super.keyDown(with: event)
            }
        case 48: // Tab
            if wiringStart != nil {
                wiringFlipElbow.toggle()
                needsDisplay = true
            } else {
                super.keyDown(with: event)
            }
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
                if event.characters == "?" {
                    callbacks.onToggleCheatSheet?()
                    return
                }
                switch chars {
                case "f" where wiringStart != nil:
                    wiringFlipElbow.toggle()
                    needsDisplay = true
                    return
                case "v":
                    callbacks.onToolChange?(.select)
                    return
                case "w":
                    callbacks.onToolChange?(.wire)
                    return
                case "h":
                    callbacks.onToolChange?(.pan)
                    return
                case "p" where event.modifierFlags.contains(.shift):
                    callbacks.onRequestPowerPort?()
                    return
                case "p":
                    callbacks.onToolChange?(tool == .probe ? .select : .probe)
                    return
                case "m" where !selection.componentIDs.isEmpty:
                    beginGrab(.detach)
                    return
                case "g" where !selection.componentIDs.isEmpty:
                    beginGrab(.rubberBand)
                    return
                case "d" where event.modifierFlags.contains(.shift):
                    callbacks.onRepeatPlacement?()
                    return
                case "x" where !selection.componentIDs.isEmpty:
                    flipSelectedComponents(horizontal: true)
                    return
                case "y" where !selection.componentIDs.isEmpty:
                    flipSelectedComponents(horizontal: false)
                    return
                case "r":
                    if case .component(let typeID, let rotation, let part) = interactivePlacement {
                        let next = event.modifierFlags.contains(.shift) ? rotation.nextCounterClockwise : rotation.nextClockwise
                        interactivePlacement = .component(typeID: typeID, rotation: next, part: part)
                        updatePlacementPreview(at: hoverWorldPoint)
                        haptic(.rotate)
                        needsDisplay = true
                        return
                    } else if !selection.componentIDs.isEmpty {
                        rotateSelectedComponents(clockwise: !event.modifierFlags.contains(.shift))
                        return
                    }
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
        lastSnapKey = nil
        needsDisplay = true
    }

    private func suppressSystemDragImage(for sender: NSDraggingInfo) {
        sender.animatesToDestination = false
    }

    private func centeredDropWorldPoint(for payload: DropPayload, cursorWorldPoint worldPt: CGPoint) -> CGPoint {
        let pitch = CGFloat(CircuitMetrics.gridPitch)
        switch payload {
        case .component(let typeID, let rotation, let part):
            guard let desc = placementDocument(for: part).descriptor(for: typeID) else { return worldPt }
            let localCenter = CGPoint(
                x: CGFloat(desc.bodySize.width) * pitch / 2.0,
                y: CGFloat(desc.bodySize.height) * pitch / 2.0
            )
            let rotatedOffset = localToWorld(localCenter, origin: .zero, rotation: rotation)
            return CGPoint(
                x: worldPt.x - rotatedOffset.x,
                y: worldPt.y - rotatedOffset.y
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
        notePlacementSnap()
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
        case .component(let typeID, let rotation, let part):
            guard let resolvedGrid = resolveBreadboardConstrainedPosition(
                typeID: typeID,
                position: gp,
                rotation: rotation,
                in: placementDocument(for: part)
            ) else {
                showFreeFormDisabledFeedback()
                return false
            }
            haptic(.place)
            if let part {
                callbacks.onPlacePart?(part, resolvedGrid, rotation)
            } else {
                callbacks.onDropComponent(typeID, resolvedGrid)
            }
            return true
        case .breadboard(let kind):
            haptic(.place)
            callbacks.onDropBreadboard(kind, gp)
            return true
        }
    }

    private func parseDropPayload(_ sender: NSDraggingInfo) -> DropPayload? {
        guard let raw = sender.draggingPasteboard.string(forType: .string) else { return nil }
        if let part = SavedPart(dragPayload: raw) {
            return .component(typeID: part.typeID, rotation: part.template.rotation, part: part)
        }
        if raw.hasPrefix("component:") {
            return .component(typeID: String(raw.dropFirst("component:".count)), rotation: .deg0)
        } else if raw.hasPrefix("breadboard:") {
            let kindRaw = String(raw.dropFirst("breadboard:".count))
            if let kind = BreadboardKind(rawValue: kindRaw) {
                return .breadboard(kind: kind)
            }
        }
        return nil
    }

    // MARK: - Free-Form Breadboard Constraint Helpers

    private func hasPinOnBreadboard(typeID: String, position: GridPoint, rotation: Rotation, in doc: CircuitDocument) -> Bool {
        guard let desc = doc.descriptor(for: typeID) else { return false }
        let testComp = ComponentInstance(typeID: typeID, label: "", position: position, rotation: rotation)
        return desc.pins.contains { pin in
            let wp = testComp.worldPosition(for: pin)
            return doc.breadboards.contains { $0.hole(atWorldPoint: wp) != nil }
        }
    }

    private func nearestBreadboardHoleDelta(from point: GridPoint, maxRadius: Int = 3, in doc: CircuitDocument) -> GridPoint? {
        var bestDelta: GridPoint?
        var bestDistSq = Int.max
        let maxDistSq = maxRadius * maxRadius
        for dy in -maxRadius...maxRadius {
            for dx in -maxRadius...maxRadius {
                let dSq = dx * dx + dy * dy
                guard dSq <= maxDistSq, dSq < bestDistSq else { continue }
                let candidate = GridPoint(x: point.x + dx, y: point.y + dy)
                if doc.breadboards.contains(where: { $0.hole(atWorldPoint: candidate) != nil }) {
                    bestDistSq = dSq
                    bestDelta = GridPoint(x: dx, y: dy)
                }
            }
        }
        return bestDelta
    }

    private func resolveBreadboardConstrainedPosition(
        typeID: String,
        position: GridPoint,
        rotation: Rotation,
        in doc: CircuitDocument
    ) -> GridPoint? {
        guard !displayOptions.allowFreeFormPlacement, !doc.breadboards.isEmpty else {
            return position
        }
        if hasPinOnBreadboard(typeID: typeID, position: position, rotation: rotation, in: doc) {
            return position
        }
        guard let desc = doc.descriptor(for: typeID), let firstPin = desc.pins.first else {
            return nil
        }
        let testComp = ComponentInstance(typeID: typeID, label: "", position: position, rotation: rotation)
        let firstPinWorld = testComp.worldPosition(for: firstPin)
        if let delta = nearestBreadboardHoleDelta(from: firstPinWorld, maxRadius: 3, in: doc) {
            return position + delta
        }
        return nil
    }

    /// Returns an extra snap delta (relative to `dx, dy`) if all dragged components can be on a breadboard,
    /// or `nil` if the drop should be reverted.
    private func resolveMovedComponentsBreadboardSnap(state: MoveDragState, dx: Int, dy: Int) -> GridPoint? {
        let movingIDs = Array(state.originalComponents.keys)
        guard !movingIDs.isEmpty else { return .zero }

        func allOnBreadboard(extraDelta: GridPoint) -> Bool {
            for id in movingIDs {
                guard let origPos = state.originalComponents[id],
                      let comp = document.components.first(where: { $0.id == id }) else { continue }
                let pos = GridPoint(x: origPos.x + dx + extraDelta.x, y: origPos.y + dy + extraDelta.y)
                if !hasPinOnBreadboard(typeID: comp.typeID, position: pos, rotation: comp.rotation, in: document) {
                    return false
                }
            }
            return true
        }

        if allOnBreadboard(extraDelta: .zero) {
            return .zero
        }

        // Try snapping the first off-board component's first pin to the nearest breadboard hole within 3 grid units.
        for id in movingIDs {
            guard let origPos = state.originalComponents[id],
                  let comp = document.components.first(where: { $0.id == id }),
                  let desc = document.descriptor(for: comp.typeID),
                  let firstPin = desc.pins.first else { continue }
            let pos = GridPoint(x: origPos.x + dx, y: origPos.y + dy)
            if hasPinOnBreadboard(typeID: comp.typeID, position: pos, rotation: comp.rotation, in: document) {
                continue
            }
            let testComp = ComponentInstance(typeID: comp.typeID, label: "", position: pos, rotation: comp.rotation)
            let firstPinWorld = testComp.worldPosition(for: firstPin)
            if let snapDelta = nearestBreadboardHoleDelta(from: firstPinWorld, maxRadius: 3, in: document),
               allOnBreadboard(extraDelta: snapDelta) {
                return snapDelta
            }
            break
        }
        return nil
    }

    private func showFreeFormDisabledFeedback() {
        haptic(.limit)
        hoverTooltip = freeFormDisabledHint
        reportHover(freeFormDisabledHint)
        needsDisplay = true
    }

    // MARK: - Orthogonal Wire Segment & Polyline Helpers

    private func simplifyOrthogonalPolyline(_ pts: [GridPoint]) -> [GridPoint] {
        var dedup: [GridPoint] = []
        for p in pts {
            if dedup.last != p {
                dedup.append(p)
            }
        }
        var result: [GridPoint] = []
        for p in dedup {
            while result.count >= 2 {
                let prev = result[result.count - 1]
                let prevPrev = result[result.count - 2]
                let collinearX = (prevPrev.x == prev.x && prev.x == p.x)
                let collinearY = (prevPrev.y == prev.y && prev.y == p.y)
                if collinearX || collinearY {
                    result.removeLast()
                } else {
                    break
                }
            }
            result.append(p)
        }
        return result
    }

    private func hitTestOrthogonalWireSegment(
        worldPoint: CGPoint,
        onlySelectedOrHovered: Bool,
        tolerance: CGFloat = 7.0
    ) -> (wire: Wire, segmentIndex: Int, isHorizontal: Bool, points: [GridPoint])? {
        let tol = tolerance * hitToleranceScale
        let endpointGuard = max(9.0 * hitToleranceScale, 9.0)

        let candidates: [Wire]
        if onlySelectedOrHovered {
            let selected = looseWires.reversed().filter { $0.routingStyle == .orthogonal && selection.wireIDs.contains($0.id) }
            let hovered = looseWires.reversed().filter { $0.routingStyle == .orthogonal && $0.id == hoveredWireID && !selection.wireIDs.contains($0.id) }
            candidates = Array(selected) + Array(hovered)
        } else {
            candidates = looseWires.reversed().filter { $0.routingStyle == .orthogonal }
        }

        for wire in candidates {
            guard let startGrid = document.worldPosition(for: wire.start),
                  let endGrid = document.worldPosition(for: wire.end) else { continue }
            let pts = WireRouter.route(from: startGrid, to: endGrid, style: .orthogonal, waypoints: wire.waypoints)
            guard pts.count >= 2 else { continue }
            let canvasPts = pts.map { $0.toCanvasPoint() }
            let waypointCanvas = wire.waypoints.map { $0.toCanvasPoint() }

            for segIdx in 0..<(pts.count - 1) {
                let aG = pts[segIdx]
                let bG = pts[segIdx + 1]
                let isHoriz = (aG.y == bG.y && aG.x != bG.x)
                let isVert = (aG.x == bG.x && aG.y != bG.y)
                guard isHoriz || isVert else { continue }

                let a = canvasPts[segIdx]
                let b = canvasPts[segIdx + 1]
                guard distanceFromPoint(worldPoint, toSegment: a, b) <= tol else { continue }

                // Exclude clicks near segment endpoints, wire endpoints, or existing waypoint handles
                let segLen = hypot(b.x - a.x, b.y - a.y)
                let endClearance = min(endpointGuard, segLen * 0.25)
                if hypot(worldPoint.x - a.x, worldPoint.y - a.y) < endClearance
                    || hypot(worldPoint.x - b.x, worldPoint.y - b.y) < endClearance {
                    continue
                }
                if let wpStart = canvasPts.first, hypot(worldPoint.x - wpStart.x, worldPoint.y - wpStart.y) < endpointGuard {
                    continue
                }
                if let wpEnd = canvasPts.last, hypot(worldPoint.x - wpEnd.x, worldPoint.y - wpEnd.y) < endpointGuard {
                    continue
                }
                if waypointCanvas.contains(where: { hypot(worldPoint.x - $0.x, worldPoint.y - $0.y) < endpointGuard }) {
                    continue
                }

                return (wire, segIdx, isHoriz, pts)
            }
        }
        return nil
    }

    private func moveOrthogonalSegment(
        in basePoints: [GridPoint],
        segmentIndex: Int,
        isHorizontal: Bool,
        delta: Int,
        fixedStart: GridPoint,
        fixedEnd: GridPoint
    ) -> [GridPoint] {
        guard segmentIndex >= 0, segmentIndex + 1 < basePoints.count else { return basePoints }
        if delta == 0 { return basePoints }

        let n = basePoints.count
        let a = basePoints[segmentIndex]
        let b = basePoints[segmentIndex + 1]

        var result: [GridPoint] = []
        if isHorizontal {
            let newY = a.y + delta
            if segmentIndex == 0 {
                result.append(fixedStart)
                result.append(GridPoint(x: a.x, y: newY))
            } else {
                result.append(contentsOf: basePoints[0..<segmentIndex])
                let prev = basePoints[segmentIndex - 1]
                if prev.x == a.x {
                    // Previous leg is vertical: lengthen/shorten it in place
                    result.append(GridPoint(x: a.x, y: newY))
                } else {
                    // Previous leg is horizontal: insert vertical corner leg
                    result.append(a)
                    result.append(GridPoint(x: a.x, y: newY))
                }
            }

            if segmentIndex + 1 == n - 1 {
                result.append(GridPoint(x: b.x, y: newY))
                result.append(fixedEnd)
            } else {
                let next = basePoints[segmentIndex + 2]
                if next.x == b.x {
                    // Next leg is vertical: lengthen/shorten it in place
                    result.append(GridPoint(x: b.x, y: newY))
                } else {
                    // Next leg is horizontal: insert vertical corner leg
                    result.append(GridPoint(x: b.x, y: newY))
                    result.append(b)
                }
                if segmentIndex + 2 < n {
                    result.append(contentsOf: basePoints[(segmentIndex + 2)..<n])
                }
            }
        } else {
            let newX = a.x + delta
            if segmentIndex == 0 {
                result.append(fixedStart)
                result.append(GridPoint(x: newX, y: a.y))
            } else {
                result.append(contentsOf: basePoints[0..<segmentIndex])
                let prev = basePoints[segmentIndex - 1]
                if prev.y == a.y {
                    result.append(GridPoint(x: newX, y: a.y))
                } else {
                    result.append(a)
                    result.append(GridPoint(x: newX, y: a.y))
                }
            }

            if segmentIndex + 1 == n - 1 {
                result.append(GridPoint(x: newX, y: b.y))
                result.append(fixedEnd)
            } else {
                let next = basePoints[segmentIndex + 2]
                if next.y == b.y {
                    result.append(GridPoint(x: newX, y: b.y))
                } else {
                    result.append(GridPoint(x: newX, y: b.y))
                    result.append(b)
                }
                if segmentIndex + 2 < n {
                    result.append(contentsOf: basePoints[(segmentIndex + 2)..<n])
                }
            }
        }

        // Deduplicate zero-length steps during live drag without losing segment stability prematurely
        var dedup: [GridPoint] = []
        for p in result {
            if dedup.last != p {
                dedup.append(p)
            }
        }
        return dedup
    }

    private func rubberBandOrthogonalWaypoints(
        origWaypoints: [GridPoint],
        origStart: GridPoint,
        origEnd: GridPoint,
        newStart: GridPoint,
        newEnd: GridPoint,
        startMoved: Bool,
        endMoved: Bool,
        dx: Int,
        dy: Int
    ) -> [GridPoint] {
        guard !origWaypoints.isEmpty else { return [] }
        var baseStart = origStart
        var baseEnd = origEnd
        var wps = origWaypoints
        var adjustStart = startMoved
        var adjustEnd = endMoved

        if startMoved && endMoved {
            let shiftedStart = GridPoint(x: origStart.x + dx, y: origStart.y + dy)
            let shiftedEnd = GridPoint(x: origEnd.x + dx, y: origEnd.y + dy)
            wps = origWaypoints.map { GridPoint(x: $0.x + dx, y: $0.y + dy) }
            if newStart == shiftedStart && newEnd == shiftedEnd {
                return wps
            }
            baseStart = shiftedStart
            baseEnd = shiftedEnd
            adjustStart = (newStart != shiftedStart)
            adjustEnd = (newEnd != shiftedEnd)
        }

        if adjustStart {
            let first = wps[0]
            let nextAnchor = wps.count >= 2 ? wps[1] : baseEnd
            let firstVert = (baseStart.x == first.x)
            let firstHoriz = (baseStart.y == first.y)
            if firstVert && first.y == nextAnchor.y {
                wps[0] = GridPoint(x: newStart.x, y: first.y)
            } else if firstHoriz && first.x == nextAnchor.x {
                wps[0] = GridPoint(x: first.x, y: newStart.y)
            } else if firstVert {
                wps.insert(GridPoint(x: newStart.x, y: first.y), at: 0)
            } else if firstHoriz {
                wps.insert(GridPoint(x: first.x, y: newStart.y), at: 0)
            } else if newStart.x != first.x && newStart.y != first.y {
                let corner = (abs(first.x - newStart.x) >= abs(first.y - newStart.y))
                    ? GridPoint(x: newStart.x, y: first.y)
                    : GridPoint(x: first.x, y: newStart.y)
                wps.insert(corner, at: 0)
            }
        }

        if adjustEnd {
            let lastIdx = wps.count - 1
            let last = wps[lastIdx]
            let prevAnchor = wps.count >= 2 ? wps[lastIdx - 1] : baseStart
            let lastVert = (baseEnd.x == last.x)
            let lastHoriz = (baseEnd.y == last.y)
            if lastVert && last.y == prevAnchor.y {
                wps[lastIdx] = GridPoint(x: newEnd.x, y: last.y)
            } else if lastHoriz && last.x == prevAnchor.x {
                wps[lastIdx] = GridPoint(x: last.x, y: newEnd.y)
            } else if lastVert {
                wps.append(GridPoint(x: newEnd.x, y: last.y))
            } else if lastHoriz {
                wps.append(GridPoint(x: last.x, y: newEnd.y))
            } else if newEnd.x != last.x && newEnd.y != last.y {
                let corner = (abs(newEnd.x - last.x) >= abs(newEnd.y - last.y))
                    ? GridPoint(x: newEnd.x, y: last.y)
                    : GridPoint(x: last.x, y: newEnd.y)
                wps.append(corner)
            }
        }

        let simplified = simplifyOrthogonalPolyline([newStart] + wps + [newEnd])
        return Array(simplified.dropFirst().dropLast())
    }

    private func simplifyModifiedOrthogonalWires(wireIDs: Set<UUID>) {
        guard !wireIDs.isEmpty else { return }
        var updated = document
        var changed = false
        for i in updated.wires.indices where wireIDs.contains(updated.wires[i].id) {
            let wire = updated.wires[i]
            guard wire.routingStyle == .orthogonal,
                  let startGrid = updated.worldPosition(for: wire.start),
                  let endGrid = updated.worldPosition(for: wire.end) else { continue }
            let full = WireRouter.route(from: startGrid, to: endGrid, style: .orthogonal, waypoints: wire.waypoints)
            let simplified = simplifyOrthogonalPolyline(full)
            let cleanWaypoints = Array(simplified.dropFirst().dropLast())
            if cleanWaypoints != wire.waypoints {
                updated.wires[i].waypoints = cleanWaypoints
                changed = true
            }
        }
        if changed {
            document = updated
        }
    }

    // MARK: - Drag & Wiring Helpers

    private func collectMoveDragState(
        startWorld: CGPoint,
        startGrid: GridPoint,
        componentIDs: Set<UUID>,
        breadboardIDs: Set<UUID>,
        labelIDs: Set<UUID> = [],
        netLabelIDs: Set<UUID> = [],
        carriesWires: Bool = true
    ) -> MoveDragState {
        let orig = collectDragOriginals(componentIDs: componentIDs, breadboardIDs: breadboardIDs)
        let movingComps = Set(orig.components.keys)
        let movingBBs = Set(orig.breadboards.keys)

        let following = carriesWires
            ? Set(document.followingWireEnds(movingComponents: movingComps, movingBoards: movingBBs).keys)
            : []

        var origWireWPs: [UUID: [GridPoint]] = [:]
        var origWireEndpoints: [UUID: (start: GridPoint, end: GridPoint)] = [:]
        for wire in document.wires where wire.routingStyle == .orthogonal && !wire.waypoints.isEmpty {
            let sMov = isEndpoint(wire.start, inComponents: movingComps, breadboards: movingBBs)
                || following.contains(FollowingWireEnd(wireID: wire.id, isStart: true))
            let eMov = isEndpoint(wire.end, inComponents: movingComps, breadboards: movingBBs)
                || following.contains(FollowingWireEnd(wireID: wire.id, isStart: false))
            if (sMov || eMov),
               let sGrid = document.worldPosition(for: wire.start),
               let eGrid = document.worldPosition(for: wire.end) {
                origWireWPs[wire.id] = wire.waypoints
                origWireEndpoints[wire.id] = (start: sGrid, end: eGrid)
            }
        }

        feltMoveDelta = .zero
        feltAlignments = PartAlignment.lines(moving: movingComps, in: document)
        return MoveDragState(
            startWorld: startWorld,
            startGrid: startGrid,
            originalComponents: orig.components,
            originalBreadboards: orig.breadboards,
            originalLabels: Dictionary(
                uniqueKeysWithValues: document.labels.filter { labelIDs.contains($0.id) }.map { ($0.id, $0.position) }
            ),
            originalNetLabels: Dictionary(
                uniqueKeysWithValues: document.netLabels.filter { netLabelIDs.contains($0.id) }.map { ($0.id, $0.position) }
            ),
            originalWireWaypoints: origWireWPs,
            originalWireEndpoints: origWireEndpoints,
            originalDocument: document,
            followingEnds: following,
            freeOffset: .zero,
            didMove: false
        )
    }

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
        state: MoveDragState
    ) {
        if isPointInSidebarExclusion(vp) {
            isDragOverSidebar = true
            let restored = restoreOriginalPositions(state: state)
            if restored != document {
                document = restored
                callbacks.onDocumentChange(restored, false)
            }
            var updatedState = state
            updatedState.freeOffset = .zero
            dragMode = .moving(updatedState)
            needsDisplay = true
            return
        }

        if isDragOverSidebar {
            isDragOverSidebar = false
            needsDisplay = true
        }

        if displayOptions.snapToGrid {
            let currGrid = snappedGridPoint(for: wp)
            let dx = currGrid.x - state.startGrid.x
            let dy = currGrid.y - state.startGrid.y
            if dx == 0 && dy == 0 {
                // Ensure items are at original positions if dragged straight back to start cell
                let restored = restoreOriginalPositions(state: state)
                if restored != document {
                    document = restored
                    callbacks.onDocumentChange(restored, false)
                }
                return
            }
            applyMovedPositions(state: state, dx: dx, dy: dy)
            var updatedState = state
            updatedState.freeOffset = .zero
            updatedState.didMove = true
            dragMode = .moving(updatedState)
        } else {
            let offset = CGPoint(x: wp.x - state.startWorld.x, y: wp.y - state.startWorld.y)
            let moved = state.didMove || hypot(offset.x, offset.y) > 3.0
            var updatedState = state
            updatedState.freeOffset = offset
            updatedState.didMove = moved
            dragMode = .moving(updatedState)
            needsDisplay = true
        }
    }

    private func restoreOriginalPositions(state: MoveDragState) -> CircuitDocument {
        var restored = document
        for i in restored.components.indices {
            if let orig = state.originalComponents[restored.components[i].id] {
                restored.components[i].position = orig
            }
        }
        for i in restored.breadboards.indices {
            if let orig = state.originalBreadboards[restored.breadboards[i].id] {
                restored.breadboards[i].position = orig
            }
        }
        for i in restored.labels.indices {
            if let orig = state.originalLabels[restored.labels[i].id] {
                restored.labels[i].position = orig
            }
        }
        for i in restored.netLabels.indices {
            if let orig = state.originalNetLabels[restored.netLabels[i].id] {
                restored.netLabels[i].position = orig
            }
        }
        restoreFollowingEnds(in: &restored, state: state)
        for i in restored.wires.indices {
            if let origWPs = state.originalWireWaypoints[restored.wires[i].id] {
                restored.wires[i].waypoints = origWPs
            }
        }
        return restored
    }

    private func restoreFollowingEnds(in document: inout CircuitDocument, state: MoveDragState) {
        guard !state.followingEnds.isEmpty else { return }
        let originals = Dictionary(state.originalDocument.wires.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for i in document.wires.indices {
            guard let original = originals[document.wires[i].id] else { continue }
            if state.followingEnds.contains(FollowingWireEnd(wireID: original.id, isStart: true)) {
                document.wires[i].start = original.start
            }
            if state.followingEnds.contains(FollowingWireEnd(wireID: original.id, isStart: false)) {
                document.wires[i].end = original.end
            }
        }
    }

    private func applyMovedPositions(state: MoveDragState, dx: Int, dy: Int) {
        var updated = document
        for i in updated.components.indices {
            if let orig = state.originalComponents[updated.components[i].id] {
                updated.components[i].position = GridPoint(x: orig.x + dx, y: orig.y + dy)
            }
        }
        for i in updated.breadboards.indices {
            if let orig = state.originalBreadboards[updated.breadboards[i].id] {
                updated.breadboards[i].position = GridPoint(x: orig.x + dx, y: orig.y + dy)
            }
        }
        for i in updated.labels.indices {
            if let orig = state.originalLabels[updated.labels[i].id] {
                updated.labels[i].position = orig + GridPoint(x: dx, y: dy)
            }
        }
        for i in updated.netLabels.indices {
            if let orig = state.originalNetLabels[updated.netLabels[i].id] {
                updated.netLabels[i].position = orig + GridPoint(x: dx, y: dy)
            }
        }
        let movingComps = Set(state.originalComponents.keys)
        let movingBBs = Set(state.originalBreadboards.keys)
        if !state.followingEnds.isEmpty {
            restoreFollowingEnds(in: &updated, state: state)
            updated.carryWireEnds(from: state.originalDocument, movingComponents: movingComps, movingBoards: movingBBs)
        }
        for i in updated.wires.indices {
            let wire = updated.wires[i]
            guard let origWPs = state.originalWireWaypoints[wire.id],
                  let origEP = state.originalWireEndpoints[wire.id] else { continue }
            let sMov = isEndpoint(wire.start, inComponents: movingComps, breadboards: movingBBs)
                || state.followingEnds.contains(FollowingWireEnd(wireID: wire.id, isStart: true))
            let eMov = isEndpoint(wire.end, inComponents: movingComps, breadboards: movingBBs)
                || state.followingEnds.contains(FollowingWireEnd(wireID: wire.id, isStart: false))
            let newStart = updated.worldPosition(for: wire.start)
                ?? (sMov ? GridPoint(x: origEP.start.x + dx, y: origEP.start.y + dy) : origEP.start)
            let newEnd = updated.worldPosition(for: wire.end)
                ?? (eMov ? GridPoint(x: origEP.end.x + dx, y: origEP.end.y + dy) : origEP.end)
            updated.wires[i].waypoints = rubberBandOrthogonalWaypoints(
                origWaypoints: origWPs,
                origStart: origEP.start,
                origEnd: origEP.end,
                newStart: newStart,
                newEnd: newEnd,
                startMoved: sMov,
                endMoved: eMov,
                dx: dx,
                dy: dy
            )
        }
        if !didRecordUndoForDrag {
            callbacks.onBeginUndoGroup?()
            didRecordUndoForDrag = true
        }
        document = updated
        callbacks.onDocumentChange(updated, false)
        feelMove(to: GridPoint(x: dx, y: dy), parts: Set(state.originalComponents.keys))
    }

    /// A tick for each grid square, and a firmer one where pins come level with another part's.
    private func feelMove(to delta: GridPoint, parts: Set<UUID>) {
        guard delta != feltMoveDelta else { return }
        feltMoveDelta = delta
        let alignments = PartAlignment.lines(moving: parts, in: document)
        haptic(alignments.subtracting(feltAlignments).isEmpty ? .gridStep : .align)
        feltAlignments = alignments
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
                let firstVert = abs(points[1].x - points[0].x) <= abs(points[1].y - points[0].y)
                points[0].x += offset.x
                points[0].y += offset.y
                if firstVert {
                    points[1].x += offset.x
                } else {
                    points[1].y += offset.y
                }
            } else if style == .orthogonal && points.count == 2 {
                let moved = CGPoint(x: points[0].x + offset.x, y: points[0].y + offset.y)
                let end = points[1]
                let corner = abs(end.x - moved.x) >= abs(end.y - moved.y)
                    ? CGPoint(x: moved.x, y: end.y)
                    : CGPoint(x: end.x, y: moved.y)
                points = [moved, corner, end]
            } else {
                points[0].x += offset.x
                points[0].y += offset.y
            }
        } else {
            let last = points.count - 1
            if style == .orthogonal && points.count >= 3 {
                let lastVert = abs(points[last].x - points[last - 1].x) <= abs(points[last].y - points[last - 1].y)
                points[last].x += offset.x
                points[last].y += offset.y
                if lastVert {
                    points[last - 1].x += offset.x
                } else {
                    points[last - 1].y += offset.y
                }
            } else if style == .orthogonal && points.count == 2 {
                let start = points[0]
                let moved = CGPoint(x: points[1].x + offset.x, y: points[1].y + offset.y)
                let corner = abs(moved.x - start.x) >= abs(moved.y - start.y)
                    ? CGPoint(x: moved.x, y: start.y)
                    : CGPoint(x: start.x, y: moved.y)
                points = [start, corner, moved]
            } else {
                points[last].x += offset.x
                points[last].y += offset.y
            }
        }
    }

    private func currentRoutingField() -> RoutingField {
        if let routingFieldCache { return routingFieldCache }
        let field = document.routingField()
        routingFieldCache = field
        return field
    }

    /// The new wire's waypoints in the current routing mode.
    private func routedWaypoints(from start: GridPoint, to end: GridPoint, through placed: [GridPoint]) -> [GridPoint] {
        let mode = displayOptions.routingMode
        if let cache = routeCache, cache.from == start, cache.to == end, cache.placed == placed, cache.mode == mode {
            return cache.waypoints
        }
        let waypoints = document.newWireWaypoints(
            from: start, to: end, through: placed, mode: mode,
            style: .orthogonal, field: currentRoutingField()
        )
        routeCache = (start, end, placed, mode, waypoints)
        return waypoints
    }

    private func buildWiringPreviewRoute(
        from start: GridPoint,
        to end: GridPoint,
        style: WireRoutingStyle,
        waypoints: [GridPoint],
        flipElbow: Bool
    ) -> [GridPoint] {
        guard style == .orthogonal else {
            return WireRouter.route(from: start, to: end, style: style, waypoints: waypoints)
        }
        guard flipElbow else {
            return WireRouter.route(from: start, to: end, style: style,
                                    waypoints: routedWaypoints(from: start, to: end, through: waypoints))
        }
        let lastAnchor = waypoints.last ?? start
        var previewWaypoints = waypoints
        if lastAnchor.x != end.x && lastAnchor.y != end.y {
            let dx = abs(end.x - lastAnchor.x)
            let dy = abs(end.y - lastAnchor.y)
            let corner = (dx >= dy)
                ? GridPoint(x: lastAnchor.x, y: end.y)
                : GridPoint(x: end.x, y: lastAnchor.y)
            if corner != lastAnchor && corner != end {
                previewWaypoints.append(corner)
            }
        }
        return WireRouter.route(from: start, to: end, style: style, waypoints: previewWaypoints)
    }

    private func committedWireWaypoints(
        start: PinEndpoint,
        end: PinEndpoint,
        waypoints: [GridPoint],
        style: WireRoutingStyle,
        flipElbow: Bool
    ) -> [GridPoint] {
        guard style == .orthogonal,
              let startGrid = document.worldPosition(for: start),
              let endGrid = document.worldPosition(for: end) else {
            return waypoints
        }
        guard flipElbow else {
            return routedWaypoints(from: startGrid, to: endGrid, through: waypoints)
        }
        let lastAnchor = waypoints.last ?? startGrid
        guard lastAnchor.x != endGrid.x && lastAnchor.y != endGrid.y else {
            return waypoints
        }
        let dx = abs(endGrid.x - lastAnchor.x)
        let dy = abs(endGrid.y - lastAnchor.y)
        let corner = (dx >= dy)
            ? GridPoint(x: lastAnchor.x, y: endGrid.y)
            : GridPoint(x: endGrid.x, y: lastAnchor.y)
        guard corner != lastAnchor && corner != endGrid else {
            return waypoints
        }
        return waypoints + [corner]
    }

    private func updateWiringPreviewEndpoint(at wp: CGPoint) {
        if let pinHit = hitTestPin(worldPoint: wp) {
            wiringPreviewEndpoint = .componentPin(componentID: pinHit.component.id, pinID: pinHit.pin.id)
            wiringPreviewIsTJunction = false
        } else if let holeHit = hitTestBreadboardHole(worldPoint: wp) {
            wiringPreviewEndpoint = .breadboardHole(breadboardID: holeHit.breadboard.id, holeID: holeHit.hole.id)
            wiringPreviewIsTJunction = false
        } else if hitTestWire(worldPoint: wp) != nil {
            wiringPreviewEndpoint = .gridJunction(snappedGridPoint(for: wp))
            wiringPreviewIsTJunction = true
        } else {
            wiringPreviewEndpoint = nil
            wiringPreviewIsTJunction = false
        }
        noteSnap(snapKey(wiringPreviewEndpoint))
    }

    // MARK: - Haptics

    private func haptic(_ event: HapticEvent) {
        guard displayOptions.hapticFeedback else { return }
        Haptics.play(event)
    }

    /// For edits made outside the canvas, such as rotating from the menu.
    public func performPlacementFeedback() {
        haptic(.place)
    }

    private func noteSnap(_ key: String?, _ event: HapticEvent = .snapPin) {
        guard key != lastSnapKey else { return }
        lastSnapKey = key
        if key != nil { haptic(event) }
    }

    private func snapKey(_ endpoint: PinEndpoint?) -> String? {
        endpoint.map { String(describing: $0) }
    }

    /// Ticks when a part being placed lands on a new breadboard hole.
    private func notePlacementSnap() {
        guard let grid = activeDropGridPoint,
              document.breadboards.contains(where: { $0.hole(atWorldPoint: grid) != nil }) else {
            noteSnap(nil)
            return
        }
        noteSnap("\(grid.x),\(grid.y)", .gridStep)
    }

    // MARK: - Interactive Controls & Mutations

    private func beginWire(from endpoint: PinEndpoint) {
        wiringStart = endpoint
        wiringWaypoints = []
        lastSnapKey = snapKey(endpoint)
        wiringPreviewEndpoint = nil
        wiringFlipElbow = false
        wiringPreviewIsTJunction = false
        window?.invalidateCursorRects(for: self)
        updateCursor()
        needsDisplay = true
    }

    private func finishWire(from start: PinEndpoint, to end: PinEndpoint) {
        let finalWaypoints = committedWireWaypoints(
            start: start,
            end: end,
            waypoints: wiringWaypoints,
            style: displayOptions.effectiveWireStyle,
            flipElbow: wiringFlipElbow
        )
        let wire = Wire(
            start: start,
            end: end,
            color: displayOptions.wireColor,
            routingStyle: displayOptions.effectiveWireStyle,
            waypoints: finalWaypoints
        )
        var updated = document
        updated.wires.append(wire)
        updated.cleanUpWires(scope: [wire.id])
        document = updated
        callbacks.onDocumentChange(updated, true)
        haptic(.connect)
        cancelWiring()
        leaveWireToolIfAsked()
    }

    private func branchWireTJunction(targetWire: Wire, from startEP: PinEndpoint, atWorldPoint wp: CGPoint) {
        guard let targetStartGrid = document.worldPosition(for: targetWire.start),
              let targetEndGrid = document.worldPosition(for: targetWire.end) else {
            return
        }
        let junctionGrid = snappedGridPoint(for: wp)
        if junctionGrid == targetStartGrid {
            if targetWire.start != startEP {
                finishWire(from: startEP, to: targetWire.start)
            }
            return
        }
        if junctionGrid == targetEndGrid {
            if targetWire.end != startEP {
                finishWire(from: startEP, to: targetWire.end)
            }
            return
        }
        let junctionEP = PinEndpoint.gridJunction(junctionGrid)
        guard startEP != junctionEP else { return }

        guard let targetIdx = document.wires.firstIndex(where: { $0.id == targetWire.id }) else { return }
        let splitIdx = max(0, min(targetWire.waypoints.count, waypointInsertionIndex(for: targetWire, worldPoint: wp)))
        let beforeWPs = targetWire.waypoints.prefix(splitIdx).filter { $0 != junctionGrid }
        let afterWPs = targetWire.waypoints.dropFirst(splitIdx).filter { $0 != junctionGrid }

        let wireA = Wire(
            start: targetWire.start,
            end: junctionEP,
            color: targetWire.color,
            routingStyle: targetWire.routingStyle,
            waypoints: Array(beforeWPs),
            label: targetWire.label
        )
        let wireB = Wire(
            start: junctionEP,
            end: targetWire.end,
            color: targetWire.color,
            routingStyle: targetWire.routingStyle,
            waypoints: Array(afterWPs)
        )
        let finalWaypoints = committedWireWaypoints(
            start: startEP,
            end: junctionEP,
            waypoints: wiringWaypoints,
            style: displayOptions.effectiveWireStyle,
            flipElbow: wiringFlipElbow
        )
        let newWire = Wire(
            start: startEP,
            end: junctionEP,
            color: displayOptions.wireColor,
            routingStyle: displayOptions.effectiveWireStyle,
            waypoints: finalWaypoints
        )

        var updated = document
        updated.wires.remove(at: targetIdx)
        updated.wires.insert(contentsOf: [wireA, wireB], at: targetIdx)
        updated.wires.append(newWire)
        updated.applyWireReplacements([targetWire.id: [wireA.id, wireB.id]])
        document = updated
        callbacks.onDocumentChange(updated, true)
        haptic(.connect)
        cancelWiring()
        leaveWireToolIfAsked()
    }

    private func commitWireAtLastWaypoint() {
        guard let startEP = wiringStart,
              let lastWaypoint = wiringWaypoints.last else {
            cancelWiring()
            return
        }
        let priorWaypoints = Array(wiringWaypoints.dropLast())
        let endEP = PinEndpoint.gridJunction(lastWaypoint)
        if endEP == startEP || (priorWaypoints.isEmpty && document.worldPosition(for: startEP) == lastWaypoint) {
            cancelWiring()
            return
        }

        callbacks.onBeginUndoGroup?()
        let wire = Wire(
            start: startEP,
            end: endEP,
            color: displayOptions.wireColor,
            routingStyle: displayOptions.effectiveWireStyle,
            waypoints: priorWaypoints
        )
        var updated = document
        updated.wires.append(wire)
        let cleanup = updated.cleanUpWires(scope: [wire.id])
        document = updated
        setSelection(CanvasSelection(wireIDs: Set(cleanup.replacements[wire.id] ?? [wire.id])))
        callbacks.onDocumentChange(updated, false)
        haptic(.connect)
        cancelWiring()
        leaveWireToolIfAsked()
    }

    private func leaveWireToolIfAsked() {
        if !displayOptions.wireToolStaysActive, tool == .wire {
            callbacks.onToolChange?(.select)
        }
    }

    private func cancelWiring() {
        lastSnapKey = nil
        wiringStart = nil
        wiringWaypoints = []
        wiringPreviewEndpoint = nil
        wiringFlipElbow = false
        wiringPreviewIsTJunction = false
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
            let localPt = ComponentRenderer.mirroredLocalPoint(
                worldToLocal(worldPoint, origin: comp.position.toCanvasPoint(), rotation: comp.rotation),
                for: comp
            )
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
        if isSimulationActive { haptic(.tap) }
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

    func setSelection(_ newSelection: CanvasSelection) {
        selection = newSelection
        callbacks.onSelectionChange(newSelection)
    }

    private func deleteSelection() {
        guard !selection.isEmpty else { return }
        var updated = document
        updated.removeWires(ids: selection.wireIDs)
        updated.removeComponents(ids: selection.componentIDs)
        updated.removeBreadboards(ids: selection.breadboardIDs)
        updated.removeLabels(ids: selection.labelIDs)
        updated.removeNetLabels(ids: selection.netLabelIDs)
        document = updated
        setSelection(CanvasSelection())
        callbacks.onDocumentChange(updated, true)
        haptic(.delete)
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
        haptic(.rotate)
    }

    private func flipSelectedComponents(horizontal: Bool) {
        var updated = document
        // Only catalog parts can be mirrored; toggling a custom IC would record an empty undo step.
        for i in updated.components.indices where selection.componentIDs.contains(updated.components[i].id)
            && ComponentCatalog.shared.descriptor(for: updated.components[i].typeID) != nil {
            updated.components[i].toggleMirror(screenHorizontal: horizontal)
        }
        guard updated != document else { return }
        document = updated
        callbacks.onDocumentChange(updated, true)
        haptic(.rotate)
    }

    private func duplicateSelection() {
        guard !selection.componentIDs.isEmpty || !selection.labelIDs.isEmpty || !selection.netLabelIDs.isEmpty else { return }
        var updated = document
        var newNetLabelIDs = Set<UUID>()
        for label in document.netLabels where selection.netLabelIDs.contains(label.id) {
            var copy = label
            copy.id = UUID()
            copy.position = label.position + GridPoint(x: 2, y: 2)
            updated.netLabels.append(copy)
            newNetLabelIDs.insert(copy.id)
        }
        var newLabelIDs = Set<UUID>()
        for label in document.labels where selection.labelIDs.contains(label.id) {
            var copy = label
            copy.id = UUID()
            copy.position = label.position + GridPoint(x: 2, y: 2)
            updated.labels.append(copy)
            newLabelIDs.insert(copy.id)
        }
        var newSelected = Set<UUID>()
        for comp in document.components where selection.componentIDs.contains(comp.id) {
            let desc = document.descriptor(for: comp.typeID)
            let newLabel = updated.nextLabel(forPrefix: desc?.shortPrefix ?? "C")
            var copy = comp
            copy.id = UUID()
            copy.label = newLabel
            copy.position = GridPoint(x: comp.position.x + 2, y: comp.position.y + 2)
            copy.schematicPosition = nil
            updated.components.append(copy)
            newSelected.insert(copy.id)
        }
        document = updated
        setSelection(CanvasSelection(componentIDs: newSelected, labelIDs: newLabelIDs, netLabelIDs: newNetLabelIDs))
        callbacks.onDocumentChange(updated, true)
    }

    // MARK: - Context Menu

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        if !selection.componentIDs.isEmpty {
            menu.addItem(withTitle: "Rotate Clockwise (R)", action: #selector(ctxRotateCW), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Rotate Counter-Clockwise (⇧R)", action: #selector(ctxRotateCCW), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Flip Horizontal (X)", action: #selector(ctxFlipHorizontal), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Flip Vertical (Y)", action: #selector(ctxFlipVertical), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Duplicate", action: #selector(ctxDuplicate), keyEquivalent: "").target = self
            if selection.componentIDs.count == 1, callbacks.onSaveComponent != nil {
                menu.addItem(withTitle: "Save Part", action: #selector(ctxSavePart), keyEquivalent: "").target = self
            }
            if document.components.contains(where: { selection.componentIDs.contains($0.id) && $0.labelOffset != nil }) {
                menu.addItem(withTitle: "Reset Label Position", action: #selector(ctxResetLabelPosition), keyEquivalent: "").target = self
            }
            menu.addItem(.separator())
        }
        if selection.totalCount == 1, !selection.labelIDs.isEmpty, callbacks.onEditLabel != nil {
            menu.addItem(withTitle: "Edit Label…", action: #selector(ctxEditLabel), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        if selection.totalCount == 1, !selection.netLabelIDs.isEmpty, callbacks.onEditNetLabel != nil {
            menu.addItem(withTitle: "Rename Net Label…", action: #selector(ctxEditNetLabel), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        if !selection.wireIDs.isEmpty {
            let selectedWires = document.wires.filter { selection.wireIDs.contains($0.id) }
            let hasWaypoints = selectedWires.contains { !$0.waypoints.isEmpty }
            let resetItem = menu.addItem(withTitle: "Reset Route (Clear Waypoints)", action: #selector(ctxResetWireRoute), keyEquivalent: "")
            resetItem.target = self
            resetItem.isEnabled = hasWaypoints

            let styleItem = NSMenuItem(title: "Change Routing Style", action: nil, keyEquivalent: "")
            let styleSubmenu = NSMenu()
            let currentStyle = selectedWires.count == 1 ? selectedWires[0].routingStyle : nil
            for style in WireRoutingStyle.allCases {
                let title: String
                switch style {
                case .orthogonal: title = "Orthogonal"
                case .jumperCurved: title = "Jumper"
                case .straight: title = "Straight"
                }
                let item = styleSubmenu.addItem(withTitle: title, action: #selector(ctxSetWireRoutingStyle(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = style.rawValue
                if currentStyle == style {
                    item.state = .on
                }
            }
            styleItem.submenu = styleSubmenu
            menu.addItem(styleItem)

            addWiringMenuItems(to: menu)

            let deleteWireTitle = selection.wireIDs.count == 1 ? "Delete Wire" : "Delete Wires"
            let delWireItem = menu.addItem(withTitle: deleteWireTitle, action: #selector(ctxDeleteSelectedWires), keyEquivalent: "")
            delWireItem.target = self
            menu.addItem(.separator())
        }
        if !selection.isEmpty && (selection.wireIDs.isEmpty || !selection.componentIDs.isEmpty || !selection.breadboardIDs.isEmpty || !selection.labelIDs.isEmpty || !selection.netLabelIDs.isEmpty) {
            menu.addItem(withTitle: "Delete Selection", action: #selector(ctxDelete), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Zoom to Fit", action: #selector(ctxZoomToFit), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Reset Zoom (100%)", action: #selector(ctxResetZoom), keyEquivalent: "").target = self
        return menu
    }

    @objc private func ctxRotateCW() { rotateSelectedComponents(clockwise: true) }
    @objc private func ctxRotateCCW() { rotateSelectedComponents(clockwise: false) }
    @objc private func ctxFlipHorizontal() { flipSelectedComponents(horizontal: true) }
    @objc private func ctxFlipVertical() { flipSelectedComponents(horizontal: false) }
    @objc private func ctxEditNetLabel() {
        guard let id = selection.netLabelIDs.first else { return }
        callbacks.onEditNetLabel?(id)
    }
    @objc private func ctxDuplicate() { duplicateSelection() }
    @objc private func ctxSavePart() {
        guard let id = selection.componentIDs.first else { return }
        callbacks.onSaveComponent?(id)
    }
    @objc private func ctxDelete() { deleteSelection() }
    @objc private func ctxResetLabelPosition() { resetLabelOffsets(componentIDs: selection.componentIDs) }
    @objc private func ctxEditLabel() {
        guard let id = selection.labelIDs.first else { return }
        callbacks.onEditLabel?(id)
    }
    @objc private func ctxResetWireRoute() {
        guard !selection.wireIDs.isEmpty else { return }
        var updated = document
        var changed = false
        for i in updated.wires.indices where selection.wireIDs.contains(updated.wires[i].id) {
            if !updated.wires[i].waypoints.isEmpty {
                updated.wires[i].waypoints.removeAll()
                changed = true
            }
        }
        if changed {
            document = updated
            callbacks.onDocumentChange(updated, true)
        }
    }
    @objc private func ctxSetWireRoutingStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = WireRoutingStyle(rawValue: raw),
              !selection.wireIDs.isEmpty else {
            return
        }
        var updated = document
        var changed = false
        for i in updated.wires.indices where selection.wireIDs.contains(updated.wires[i].id) {
            if updated.wires[i].routingStyle != style {
                updated.wires[i].routingStyle = style
                changed = true
            }
        }
        if changed {
            document = updated
            callbacks.onDocumentChange(updated, true)
        }
    }
    @objc private func ctxDeleteSelectedWires() {
        guard !selection.wireIDs.isEmpty else { return }
        var updated = document
        updated.removeWires(ids: selection.wireIDs)
        var newSel = selection
        newSel.wireIDs.removeAll()
        document = updated
        setSelection(newSel)
        callbacks.onDocumentChange(updated, true)
    }
    @objc private func ctxZoomToFit() { zoomToFit() }
    @objc private func ctxResetZoom() { resetZoom() }
}

extension CanvasDisplayOptions {
    /// How far a scroll zooms, or `nil` when it should pan. Holding ⌘ or ⌥ does the other thing
    /// for a mouse set to zoom, and zooms otherwise.
    func zoomDelta(for event: NSEvent) -> CGFloat? {
        let modified = event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command)
        let isWheel = !event.hasPreciseScrollingDeltas
        guard modified != (isWheel && mouseWheelZooms) else { return nil }
        // A wheel reports lines, about one per notch, where a trackpad reports points.
        let points = isWheel ? event.scrollingDeltaY * 10 : event.scrollingDeltaY
        return invertScrollZoom ? points : -points
    }
}
#endif
