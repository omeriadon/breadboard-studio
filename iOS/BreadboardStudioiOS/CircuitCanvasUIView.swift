import CircuitCanvas
import CircuitCore
import CircuitEngine
import Combine
import SwiftUI
import UIKit

/// The CoreGraphics circuit canvas, with touch, trackpad and Apple Pencil input.
@MainActor
final class CircuitCanvasUIView: UIView, UIGestureRecognizerDelegate, @MainActor UIPencilInteractionDelegate {
    private let model: EditorModel
    var mode: CanvasViewMode {
        didSet {
            guard oldValue != mode else { return }
            zoomToFit()
            setNeedsDisplay()
        }
    }
    private var observers: Set<AnyCancellable> = []
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    /// Keeps the whole circuit in view until the person moves the canvas or edits on it.
    private var followsContent = true
    private var fitted: (area: CGRect, content: CGRect?)?
    private var wasLandscape: Bool?
    /// The part of the window no chrome covers, in window coordinates.
    var visibleFrame: CGRect = .zero {
        didSet { if oldValue != visibleFrame { fitIfFollowing() } }
    }
    private enum Drag {
        case pan
        case move(start: CGPoint, original: CircuitDocument)
        case wire(start: PinEndpoint)
        /// `points` are in world coordinates: a box's two ends, or every step of a lasso.
        case marquee(points: [CGPoint], rule: BoxSelectionRule)
    }
    private var drag: Drag?
    private var feltEndpoint: PinEndpoint?
    /// A `UICanvasFeedbackGenerator`, held untyped because it needs iOS 17.5.
    private var canvasFeedback: Any?
    private var touchStart = CGPoint.zero
    private var usingPencil = false
    /// First end of a wire made with two taps.
    private var wireStart: PinEndpoint?
    private var wireTip: CGPoint?
    private var marquee: SelectionRegion?
    /// Magnifies what the finger covers while it drags a wire or a part.
    private var loupe: UITextLoupeSession?
    /// Runs while a wire or a part is dragged, to scroll the canvas at its edges.
    private var edgeScroll: CADisplayLink?
    private var dragLocation = CGPoint.zero

    /// The document as this view draws it.
    private var shown: CircuitDocument { model.drawnDocument(in: mode) }

    init(model: EditorModel, mode: CanvasViewMode) {
        self.model = model
        self.mode = mode
        super.init(frame: .zero)
        isOpaque = true
        contentMode = .redraw
        isMultipleTouchEnabled = true

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = .all
        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(twoFingerPanned))
        twoFingerPan.minimumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for gesture in [tap, pan, twoFingerPan, pinch] as [UIGestureRecognizer] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: CircuitCanvasUIView, _) in
            view.setNeedsDisplay()
        }
        model.redraw.sink { [weak self] in self?.refresh() }.store(in: &observers)
        model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.setNeedsDisplay() }
            .store(in: &observers)
        model.$isWiring.removeDuplicates().dropFirst()
            .sink { [weak self] in if !$0 { self?.dropPendingWire() } }
            .store(in: &observers)
        model.reveal.sink { [weak self] id in self?.reveal(id) }.store(in: &observers)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Frames

    func refresh() {
        fitIfFollowing()
        setNeedsDisplay()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        // Turning the device can leave the circuit off screen, so it is framed again.
        let isLandscape = bounds.width > bounds.height
        if let wasLandscape, wasLandscape != isLandscape { followsContent = true }
        wasLandscape = isLandscape
        fitIfFollowing()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        fitIfFollowing()
    }

    func zoomToFit() {
        followsContent = true
        fitted = nil
        fitIfFollowing()
    }

    func zoomBy(_ factor: CGFloat) {
        let area = fitArea
        zoomBy(factor, around: CGPoint(x: area.midX, y: area.midY))
    }

    private func zoomBy(_ factor: CGFloat, around anchor: CGPoint) {
        followsContent = false
        let fixed = world(anchor)
        let next = max(0.15, min(6, zoom * factor))
        if next != zoom, next == 0.15 || next == 6 { model.haptic(.limit) }
        zoom = next
        offset = CGPoint(x: anchor.x - fixed.x * zoom, y: anchor.y - fixed.y * zoom)
        setNeedsDisplay()
    }

    /// Pans just enough to show the item, if it is out of sight.
    private func reveal(_ id: UUID) {
        let document = shown
        let selection = CanvasSelection(
            componentIDs: [id], breadboardIDs: [id], wireIDs: [id], labelIDs: [id], netLabelIDs: [id]
        )
        var only = CircuitDocument()
        only.components = document.components.filter { selection.componentIDs.contains($0.id) }
        only.breadboards = document.breadboards.filter { selection.breadboardIDs.contains($0.id) }
        only.labels = document.labels.filter { selection.labelIDs.contains($0.id) }
        only.netLabels = document.netLabels.filter { selection.netLabelIDs.contains($0.id) }
        only.subcircuits = document.subcircuits
        only.customParts = document.customParts
        var bounds = CircuitScene.contentBounds(of: only)
        if bounds == nil, let wire = document.wires.first(where: { $0.id == id }),
           let point = CircuitScene.wirePoints(wire, in: document)?.first {
            bounds = CGRect(origin: point, size: .zero)
        }
        guard let bounds else { return }
        let centre = CGPoint(x: bounds.midX * zoom + offset.x, y: bounds.midY * zoom + offset.y)
        let area = fitArea
        guard !area.contains(centre) else { return }
        followsContent = false
        offset.x += area.midX - centre.x
        offset.y += area.midY - centre.y
        setNeedsDisplay()
    }

    /// The clear area, less the tool rail and the playback pill that float inside it.
    private var fitArea: CGRect {
        clearFrame.inset(
            by: UIEdgeInsets(top: 8, left: hasRail ? 68 : 12, bottom: 8, right: 12)
        )
    }

    private var hasRail: Bool { model.canEdit && !model.isSimulating && !model.movesOnlySelected }

    /// The part of the view no chrome covers.
    private var clearFrame: CGRect {
        var area = bounds.inset(by: safeAreaInsets)
        if window != nil, !visibleFrame.isEmpty {
            let clear = convert(visibleFrame, from: nil).intersection(bounds)
            if !clear.isEmpty { area = clear }
        }
        return area
    }

    private func fitIfFollowing() {
        guard followsContent, bounds.width > 0, bounds.height > 0 else { return }
        var area = fitArea
        // Schematic names and values sit beside their parts, outside the bounds.
        let content = CircuitScene.contentBounds(of: shown)?
            .insetBy(dx: mode == .schematic ? -36 : 0, dy: mode == .schematic ? -12 : 0)
        guard area.width > 0, area.height > 0 else { return }
        if let content { area = CanvasFit.area(for: content.size, in: area, clearOf: clearFrame, limit: 2) }
        if let fitted, fitted.area == area, fitted.content == content { return }
        fitted = (area, content)
        if let content {
            zoom = max(0.15, min(2, min(area.width / max(content.width, 1), area.height / max(content.height, 1))))
            offset = CGPoint(x: area.midX - content.midX * zoom, y: area.midY - content.midY * zoom)
        } else {
            zoom = 1
            offset = CGPoint(x: area.midX, y: area.midY)
        }
        setNeedsDisplay()
    }

    private func world(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - offset.x) / zoom, y: (point.y - offset.y) / zoom)
    }

    // MARK: - Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let settings = model.settings
        let theme = CanvasTheme(
            isDark: settings.themePreset.forcesDarkAppearance ?? (traitCollection.userInterfaceStyle == .dark),
            accentHex: settings.accentHex,
            themePreset: settings.themePreset,
            gridOpacity: settings.gridOpacity
        )
        ctx.setFillColor(theme.canvasBackground)
        ctx.fill(bounds)
        ctx.translateBy(x: offset.x, y: offset.y)
        ctx.scaleBy(x: zoom, y: zoom)

        let document = shown
        var options = model.displayOptions
        options.renderStyle = mode == .schematic ? .schematic : .physical
        var scene = CircuitScene(
            document: document,
            theme: theme,
            snapshot: model.drawnSnapshot(in: mode),
            selection: model.selection,
            options: options,
            animationPhase: model.animationPhase
        )
        scene.probePoints = model.probePoints(in: mode)
        scene.zoom = zoom
        if let wireStart, let wireTip { scene.wirePreview = (wireStart, wireTip) }
        scene.draw(in: ctx)
        if model.showsMeter {
            let leads = [(model.multimeter.redEndpoint, true), (model.multimeter.blackEndpoint, false)]
            ComponentRenderer.withViewZoom(zoom) {
                for case (let endpoint?, let isRed) in leads {
                    guard let drawn = model.drawnEndpoint(endpoint, in: mode),
                          let point = document.worldPosition(for: drawn)?.toCanvasPoint() else { continue }
                    ComponentRenderer.drawProbeTargetRing(at: point, isRed: isRed, theme: theme, in: ctx)
                }
            }
        }

        if let marquee {
            ComponentRenderer.drawSelectionRegion(marquee, zoom: zoom, theme: theme, in: ctx)
        }
    }

    // MARK: - Hit testing

    /// What is exactly under the touch wins; otherwise the nearest thing within a finger's reach,
    /// which is preferred over the breadboard behind it.
    private func hit(_ viewPoint: CGPoint) -> CircuitHit? {
        let shownNow = shown
        let point = world(viewPoint)
        /// Without the wires and text that would hide the hole next to them.
        var endpointsOnly: CircuitDocument {
            var bare = shownNow
            bare.wires = []
            bare.labels = []
            bare.netLabels = []
            return bare
        }
        func test(_ reach: CGFloat, _ document: CircuitDocument? = nil) -> CircuitHit? {
            // The appearance in use, so a tap follows corners and crossing hops as they are drawn.
            CircuitScene.hitTest(
                point, in: document ?? shownNow, tolerance: reach / zoom,
                appearance: model.settings.wireAppearance,
                wireWidth: model.displayOptions.wireThickness
            )
        }
        // A Pencil is precise; a finger covers about 44 points.
        let reach: CGFloat = usingPencil ? 9 : 22
        // A finger lands just inside a part's body as often as on its leg, so while wiring or
        // probing, a pin or hole within reach wins over the body.
        let needsEndpoint = (model.canEdit && model.tool == .wire)
            || (model.showsMeter && model.multimeter.placementMode != .none)
        if needsEndpoint {
            let bare = endpointsOnly
            if let near = test(reach, bare), near.endpoint != nil { return near }
            if let hole = nearestHole(to: point, within: reach / zoom, in: bare) { return hole }
        }
        let exact = test(5)
        if let exact, !exact.isBoard { return exact }
        let near = test(reach)
        if let near, !near.isBoard { return near }
        return exact ?? near
    }

    /// A finger that lands in the gap of a board, or just off its edge, means the closest hole.
    private func nearestHole(to point: CGPoint, within reach: CGFloat, in document: CircuitDocument) -> CircuitHit? {
        let grid = GridPoint.fromCanvasPoint(point)
        var nearest: (hit: CircuitHit, distance: CGFloat)?
        for board in document.breadboards.reversed() {
            for dx in -1...1 {
                for dy in -1...1 {
                    guard let hole = board.hole(atWorldPoint: GridPoint(x: grid.x + dx, y: grid.y + dy)) else { continue }
                    let centre = board.worldPosition(for: hole).toCanvasPoint()
                    let distance = hypot(centre.x - point.x, centre.y - point.y)
                    if distance <= reach, distance < nearest?.distance ?? .infinity {
                        nearest = (.hole(breadboardID: board.id, holeID: hole.id), distance)
                    }
                }
            }
        }
        return nearest?.hit
    }

    private var isTooSmallForFinger: Bool {
        !usingPencil && CGFloat(CircuitMetrics.gridPitch) * zoom < WorkspaceEditingPolicy.fingerPitch
    }

    private func isNearCircuit(_ viewPoint: CGPoint) -> Bool {
        let reach = -22 / zoom
        return CircuitScene.contentBounds(of: shown)?.insetBy(dx: reach, dy: reach).contains(world(viewPoint)) ?? false
    }

    /// Whether another pin or hole is too close on screen for a finger to tell it from this one.
    private func isCrowded(_ endpoint: PinEndpoint, at viewPoint: CGPoint) -> Bool {
        let pitch = CGFloat(CircuitMetrics.gridPitch)
        guard isTooSmallForFinger else { return false }
        let document = shown
        let centre = document.worldPosition(for: endpoint)?.toCanvasPoint() ?? world(viewPoint)
        return [(1, 0), (-1, 0), (0, 1), (0, -1)].contains { dx, dy in
            let neighbour = CircuitScene.hitTest(
                CGPoint(x: centre.x + dx * pitch, y: centre.y + dy * pitch), in: document, tolerance: pitch / 4,
                appearance: model.settings.wireAppearance, wireWidth: model.displayOptions.wireThickness
            )?.endpoint
            return neighbour != nil && neighbour != endpoint
        }
    }

    private func zoomInToPick(at viewPoint: CGPoint) {
        zoomBy(WorkspaceEditingPolicy.comfortablePitch / (CGFloat(CircuitMetrics.gridPitch) * zoom), around: viewPoint)
        model.haptic(.tap)
    }

    private func dropPendingWire() {
        guard wireStart != nil else { return }
        wireStart = nil
        wireTip = nil
        setNeedsDisplay()
    }

    private func select(_ hit: CircuitHit?) {
        switch hit {
        case .component(let id), .pin(let id, _): model.selection = CanvasSelection(componentIDs: [id])
        case .wire(let id): model.selection = CanvasSelection(wireIDs: [id])
        case .breadboard(let id), .hole(let id, _): model.selection = CanvasSelection(breadboardIDs: [id])
        case .label(let id): model.selection = CanvasSelection(labelIDs: [id])
        case .netLabel(let id): model.selection = CanvasSelection(netLabelIDs: [id])
        case nil: model.selection.clear()
        }
    }

    private func isSelected(_ hit: CircuitHit) -> Bool {
        let selection = model.selection
        switch hit {
        case .component(let id), .pin(let id, _): return selection.componentIDs.contains(id)
        case .wire(let id): return selection.wireIDs.contains(id)
        case .breadboard(let id), .hole(let id, _): return selection.breadboardIDs.contains(id)
        case .label(let id): return selection.labelIDs.contains(id)
        case .netLabel(let id): return selection.netLabelIDs.contains(id)
        }
    }

    private func probe(_ hit: CircuitHit) {
        switch hit {
        case .wire(let id): model.probe(.voltage(.wire(id)), drawnIn: mode)
        case .component(let id): model.probe(.current(componentID: id))
        case .pin, .hole:
            if let endpoint = hit.endpoint { model.probe(.voltage(.endpoint(endpoint)), drawnIn: mode) }
        case .label, .netLabel, .breadboard: break
        }
    }

    // MARK: - Gestures

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        usingPencil = touch.type == .pencil
        touchStart = touch.location(in: self)
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: self)
        let point = world(location)
        let target = hit(location)
        // An edit made here shouldn't move the view under the finger.
        if model.canEdit { followsContent = false }

        model.focusedMode = mode
        if model.showsMeter, model.multimeter.placementMode != .none {
            if let endpoint = target?.endpoint { model.placeMeterProbe(on: endpoint, drawnIn: mode) }
            return
        }
        if model.canEdit, let placement = model.placement {
            model.place(placement, at: GridPoint.fromCanvasPoint(point), in: mode)
            return
        }
        if model.canEdit, model.tool == .wire {
            guard let endpoint = target?.endpoint else {
                // A near miss on something too small to pick from gets closer as well.
                if isTooSmallForFinger, isNearCircuit(location) { return zoomInToPick(at: location) }
                model.isWiring = false
                return
            }
            // The first tap gets close enough to pick a hole; the next one picks it.
            if isCrowded(endpoint, at: location) { return zoomInToPick(at: location) }
            if let start = wireStart {
                model.addWire(from: start, to: endpoint, in: mode)
                model.isWiring = false
            } else {
                wireStart = endpoint
                wireTip = point
                model.isWiring = true
                model.haptic(.tap)
            }
            setNeedsDisplay()
            return
        }
        if model.tool == .probe {
            if let target { probe(target) }
            return
        }
        // Switches and buttons respond while simulating, and always on a monitor.
        if model.isSimulating || !model.canEdit {
            switch target {
            case .component(let id) where model.toggle(componentID: id, pinID: nil): return
            case .pin(let id, let pin) where model.toggle(componentID: id, pinID: pin): return
            default: break
            }
        }
        // With the scope open, looking at a circuit means reading it.
        if model.showsProbe, model.isSimulating || !model.canEdit, let target { probe(target) }
        select(target)
        setNeedsDisplay()
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: self)
        let translation = gesture.translation(in: self)
        switch gesture.state {
        case .began:
            model.focusedMode = mode
            followsContent = false
            drag = beginDrag(from: touchStart, isScroll: gesture.numberOfTouches == 0)
            dragLocation = location
            startDragAids()
            fallthrough
        case .changed:
            dragLocation = location
            switch drag {
            case .pan:
                offset.x += translation.x
                offset.y += translation.y
                gesture.setTranslation(.zero, in: self)
            case .move, .wire:
                loupe?.move(to: location, withCaretRect: .null, trackingCaret: false)
                followDrag()
            case .marquee(var points, let rule):
                if rule == .lasso || points.count < 2 {
                    points.append(world(location))
                } else {
                    points[points.count - 1] = world(location)
                }
                drag = .marquee(points: points, rule: rule)
                let region = SelectionRegion(rule: rule, points: points)
                marquee = region
                model.selection = CircuitScene.selection(in: region, of: shown)
            case nil:
                break
            }
        case .ended:
            if case .wire(let start) = drag {
                if let end = hit(location)?.endpoint { model.addWire(from: start, to: end, in: mode) }
                wireStart = nil
                wireTip = nil
            }
            endDrag()
        case .cancelled, .failed:
            if case .wire = drag {
                wireStart = nil
                wireTip = nil
            }
            endDrag()
        default:
            break
        }
        setNeedsDisplay()
    }

    /// Takes the dragged wire or part to where the finger is.
    private func followDrag() {
        let point = world(dragLocation)
        switch drag {
        case .move(let start, let original):
            move(from: original, by: CGPoint(x: point.x - start.x, y: point.y - start.y), at: dragLocation)
        case .wire(let start):
            wireStart = start
            wireTip = point
            feelSnap(at: dragLocation, from: start)
        default:
            break
        }
    }

    private func startDragAids() {
        switch drag {
        case .move, .wire: break
        default: return
        }
        if !usingPencil, model.movesOnlySelected {
            loupe = UITextLoupeSession.begin(at: dragLocation, fromSelectionWidgetView: nil, in: self)
        }
        let link = CADisplayLink(target: self, selector: #selector(scrollAtEdge))
        link.add(to: .main, forMode: .common)
        edgeScroll = link
    }

    private func stopDragAids() {
        loupe?.invalidate()
        loupe = nil
        edgeScroll?.invalidate()
        edgeScroll = nil
    }

    /// Scrolls faster the closer the finger is to the edge of the clear area.
    @objc private func scrollAtEdge(_ link: CADisplayLink) {
        let area = clearFrame
        let margin: CGFloat = 36
        func speed(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            if value < low + margin { return min(1, (low + margin - value) / margin) }
            if value > high - margin { return -min(1, (value - high + margin) / margin) }
            return 0
        }
        let step = 420 * CGFloat(link.targetTimestamp - link.timestamp)
        let dx = speed(dragLocation.x, area.minX, area.maxX) * step
        let dy = speed(dragLocation.y, area.minY, area.maxY) * step
        guard dx != 0 || dy != 0 else { return }
        offset.x += dx
        offset.y += dy
        followDrag()
        setNeedsDisplay()
    }

    /// A tick each time the loose end of a wire reaches a different pin or hole.
    private func feelSnap(at location: CGPoint, from start: PinEndpoint) {
        let endpoint = hit(location)?.endpoint
        let snapped = endpoint == start ? nil : endpoint
        if snapped != nil, snapped != feltEndpoint {
            model.haptic(.snapPin)
            pencilFeedback(at: location)
        }
        feltEndpoint = snapped
    }

    /// Reaches Apple Pencil Pro and a Magic Keyboard trackpad, which the impact generators do not.
    private func pencilFeedback(at location: CGPoint) {
        guard model.settings.hapticFeedback, #available(iOS 17.5, *) else { return }
        let generator = canvasFeedback as? UICanvasFeedbackGenerator ?? UICanvasFeedbackGenerator(view: self)
        canvasFeedback = generator
        generator.alignmentOccurred(at: location)
    }

    private func beginDrag(from start: CGPoint, isScroll: Bool) -> Drag {
        guard !isScroll, model.canEdit, model.placement == nil else { return .pan }
        let target = hit(start)
        switch model.tool {
        case .wire:
            // With one end tapped, or holes too small to pick, a drag goes looking for the right one.
            if model.isWiring { return .pan }
            if let endpoint = target?.endpoint, !isCrowded(endpoint, at: start) { return .wire(start: endpoint) }
        case .select:
            switch target {
            case .component, .pin, .label, .netLabel:
                if let target, isSelected(target) { return startMove(at: start) }
                // Parts fill a small screen, so there a drag pans until one is tapped.
                if !model.movesOnlySelected || usingPencil {
                    select(target)
                    return startMove(at: start)
                }
            case .breadboard, .hole:
                // Boards fill the screen, so they move only once selected; otherwise the drag pans.
                if let target, isSelected(target) { return startMove(at: start) }
            case .wire, nil:
                break
            }
            // The Pencil draws a selection; a finger moves the view unless told to select.
            if usingPencil || model.dragSelects {
                return .marquee(points: [world(start)], rule: model.settings.boxSelection)
            }
        case .pan, .probe:
            break
        }
        return .pan
    }

    private func startMove(at start: CGPoint) -> Drag {
        model.beginUndoGroup(in: mode)
        return .move(start: world(start), original: shown)
    }

    private func move(from original: CircuitDocument, by translation: CGPoint, at location: CGPoint) {
        if model.moveSelection(from: original, by: GridPoint.fromCanvasPoint(translation), in: mode) == .align {
            pencilFeedback(at: location)
        }
    }

    private func endDrag() {
        stopDragAids()
        if case .move = drag { model.commitUndoGroup() }
        drag = nil
        marquee = nil
        feltEndpoint = nil
    }

    @objc private func twoFingerPanned(_ gesture: UIPanGestureRecognizer) {
        followsContent = false
        let translation = gesture.translation(in: self)
        offset.x += translation.x
        offset.y += translation.y
        gesture.setTranslation(.zero, in: self)
        setNeedsDisplay()
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        zoomBy(gesture.scale, around: gesture.location(in: self))
        gesture.scale = 1
    }

    // MARK: - Apple Pencil

    /// Follows the double-tap action chosen in Settings. Actions with no circuit equivalent do nothing.
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        guard model.canEdit, UIPencilInteraction.preferredTapAction == .switchPrevious else { return }
        model.tool = model.previousTool
    }
}

extension CircuitHit {
    var isBoard: Bool {
        switch self {
        case .breadboard, .hole: true
        default: false
        }
    }
}

/// Frames a circuit clear of the zoom buttons in the bottom right corner.
enum CanvasFit {
    /// The part of `area` in which content of this size shows largest without touching the buttons.
    /// `frame` is the clear part of the view, whose corner they sit in, and `limit` the largest zoom.
    static func area(for content: CGSize, in area: CGRect, clearOf frame: CGRect, limit: CGFloat) -> CGRect {
        let width = max(content.width, 1)
        let height = max(content.height, 1)
        let buttons = CGRect(
            x: frame.maxX - StudioUI.touch - 12, y: frame.maxY - StudioUI.touch * 3 - 12,
            width: StudioUI.touch + 12, height: StudioUI.touch * 3 + 12
        )
        var beside = area
        beside.size.width = buttons.minX - area.minX
        var above = area
        above.size.height = buttons.minY - area.minY

        var best: (area: CGRect, zoom: CGFloat)?
        for candidate in [area, beside, above] where candidate.width > 0 && candidate.height > 0 {
            let zoom = min(limit, candidate.width / width, candidate.height / height)
            let drawn = CGRect(
                x: candidate.midX - width * zoom / 2, y: candidate.midY - height * zoom / 2,
                width: width * zoom, height: height * zoom
            )
            guard !drawn.insetBy(dx: 0.5, dy: 0.5).intersects(buttons) else { continue }
            if zoom > (best?.zoom ?? 0) { best = (candidate, zoom) }
        }
        return best?.area ?? area
    }
}

/// A view of the circuit that can be framed and zoomed from the chrome around it.
@MainActor
protocol ZoomableCanvas: UIView {
    var visibleFrame: CGRect { get set }
    func zoomToFit()
    func zoomBy(_ factor: CGFloat)
}

extension CircuitCanvasUIView: ZoomableCanvas {}

/// Lets SwiftUI chrome ask the canvases for view actions.
@MainActor
final class CanvasHandle {
    private let views = NSHashTable<UIView>.weakObjects()

    private var canvases: [any ZoomableCanvas] { views.allObjects.compactMap { $0 as? any ZoomableCanvas } }

    func register(_ view: any ZoomableCanvas) {
        views.add(view)
        view.visibleFrame = visibleFrame
    }

    var visibleFrame: CGRect = .zero {
        didSet { canvases.forEach { $0.visibleFrame = visibleFrame } }
    }

    func zoomToFit() { canvases.forEach { $0.zoomToFit() } }
    func zoom(by factor: CGFloat) { canvases.forEach { $0.zoomBy(factor) } }
}

struct CircuitCanvasView: UIViewRepresentable {
    let model: EditorModel
    let handle: CanvasHandle
    let mode: CanvasViewMode

    func makeUIView(context: Context) -> CircuitCanvasUIView {
        let view = CircuitCanvasUIView(model: model, mode: mode)
        handle.register(view)
        return view
    }

    func updateUIView(_ view: CircuitCanvasUIView, context: Context) {
        view.mode = mode
        view.refresh()
    }
}
