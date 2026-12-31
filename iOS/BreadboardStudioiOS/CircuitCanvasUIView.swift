import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI
import UIKit

/// The CoreGraphics circuit canvas, with touch, trackpad and Apple Pencil input.
@MainActor
final class CircuitCanvasUIView: UIView, UIGestureRecognizerDelegate, @MainActor UIPencilInteractionDelegate {
    private let model: EditorModel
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
    private var displayLink: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0

    private enum Drag {
        case pan
        case move(start: CGPoint, original: CircuitDocument)
        case wire(start: PinEndpoint)
        case marquee(start: CGPoint)
    }
    private var drag: Drag?
    private var touchStart = CGPoint.zero
    private var usingPencil = false
    /// First end of a wire made with two taps.
    private var wireStart: PinEndpoint?
    private var wireTip: CGPoint?
    private var marquee: CGRect?

    init(model: EditorModel) {
        self.model = model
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Frames

    /// Redraws, and runs the display link only while something is moving.
    func refresh() {
        fitIfFollowing()
        setNeedsDisplay()
        let wanted = model.needsFrames && window != nil
        if wanted, displayLink == nil {
            let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.frame))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastFrame = 0
        } else if !wanted {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    fileprivate func frame(_ link: CADisplayLink) {
        let elapsed = lastFrame == 0 ? link.duration : link.timestamp - lastFrame
        lastFrame = link.timestamp
        model.tick(elapsed: min(elapsed, 0.1))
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

    /// The clear area, less the tool rail and the playback pill that float inside it.
    private var fitArea: CGRect {
        var area = bounds.inset(by: safeAreaInsets)
        if window != nil, !visibleFrame.isEmpty {
            let clear = convert(visibleFrame, from: nil).intersection(bounds)
            if !clear.isEmpty { area = clear }
        }
        return area.inset(by: UIEdgeInsets(top: 12, left: model.canEdit ? 72 : 16, bottom: 72, right: 16))
    }

    private func fitIfFollowing() {
        guard followsContent, bounds.width > 0, bounds.height > 0 else { return }
        let area = fitArea
        let content = CircuitScene.contentBounds(of: model.drawnDocument)
        guard area.width > 0, area.height > 0 else { return }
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

        var scene = CircuitScene(
            document: model.drawnDocument,
            theme: theme,
            snapshot: model.drawnSnapshot,
            selection: model.selection,
            options: model.displayOptions,
            animationPhase: model.animationPhase
        )
        scene.probePoints = model.probePoints
        scene.zoom = zoom
        if let wireStart, let wireTip { scene.wirePreview = (wireStart, wireTip) }
        scene.draw(in: ctx)

        if let marquee {
            ctx.setFillColor(theme.accentBlue.copy(alpha: 0.12) ?? theme.accentBlue)
            ctx.fill(marquee)
            ctx.setStrokeColor(theme.accentBlue)
            ctx.setLineWidth(1 / zoom)
            ctx.stroke(marquee)
        }
    }

    // MARK: - Hit testing

    private func hit(_ viewPoint: CGPoint) -> CircuitHit? {
        // A finger needs a bigger target than a Pencil.
        CircuitScene.hitTest(world(viewPoint), in: model.drawnDocument, tolerance: (usingPencil ? 9 : 16) / zoom)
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
        case .wire(let id): model.probeDrawn(.voltage(.wire(id)))
        case .component(let id): model.probe(.current(componentID: id))
        case .pin, .hole:
            if let endpoint = hit.endpoint { model.probeDrawn(.voltage(.endpoint(endpoint))) }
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

        if model.canEdit, let placement = model.placement {
            model.place(placement, at: GridPoint.fromCanvasPoint(point))
            return
        }
        if model.canEdit, model.tool == .wire {
            guard let endpoint = target?.endpoint else {
                wireStart = nil
                wireTip = nil
                setNeedsDisplay()
                return
            }
            if let start = wireStart {
                model.addWire(from: start, to: endpoint)
                wireStart = nil
                wireTip = nil
            } else {
                wireStart = endpoint
                wireTip = point
            }
            setNeedsDisplay()
            return
        }
        if model.tool == .probe {
            if let target { probe(target) }
            return
        }
        // Switches and buttons respond while simulating, and always in a view-only window.
        if model.isSimulating || !model.canEdit {
            switch target {
            case .component(let id) where model.toggle(componentID: id, pinID: nil): return
            case .pin(let id, let pin) where model.toggle(componentID: id, pinID: pin): return
            default: break
            }
        }
        if !model.canEdit {
            // Potentiometers have no tap action; their knob is in the readout sheet.
            if let target { probe(target) }
            return
        }
        select(target)
        setNeedsDisplay()
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: self)
        let translation = gesture.translation(in: self)
        switch gesture.state {
        case .began:
            followsContent = false
            drag = beginDrag(from: touchStart, isScroll: gesture.numberOfTouches == 0)
            fallthrough
        case .changed:
            switch drag {
            case .pan:
                offset.x += translation.x
                offset.y += translation.y
                gesture.setTranslation(.zero, in: self)
            case .move(let start, let original):
                move(from: original, by: CGPoint(x: world(location).x - start.x, y: world(location).y - start.y))
            case .wire(let start):
                wireStart = start
                wireTip = world(location)
            case .marquee(let start):
                let end = world(location)
                marquee = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                 width: abs(end.x - start.x), height: abs(end.y - start.y))
                if let marquee { model.selection = CircuitScene.selection(in: marquee, of: model.drawnDocument) }
            case nil:
                break
            }
        case .ended:
            if case .wire(let start) = drag {
                if let end = hit(location)?.endpoint { model.addWire(from: start, to: end) }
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

    private func beginDrag(from start: CGPoint, isScroll: Bool) -> Drag {
        guard !isScroll, model.canEdit, model.placement == nil else { return .pan }
        let target = hit(start)
        switch model.tool {
        case .wire:
            if let endpoint = target?.endpoint { return .wire(start: endpoint) }
        case .select:
            switch target {
            case .component, .pin, .label, .netLabel:
                if let target, !isSelected(target) { select(target) }
                return startMove(at: start)
            case .breadboard, .hole:
                // Boards fill the screen, so they move only once selected; otherwise the drag pans.
                if let target, isSelected(target) { return startMove(at: start) }
            case .wire, nil:
                break
            }
            // The Pencil draws a selection box; a finger moves the view.
            if usingPencil { return .marquee(start: world(start)) }
        case .pan, .probe:
            break
        }
        return .pan
    }

    private func startMove(at start: CGPoint) -> Drag {
        model.beginUndoGroup()
        return .move(start: world(start), original: model.drawnDocument)
    }

    /// Applies the drag to the current document, so edits arriving from another device survive it.
    private func move(from original: CircuitDocument, by translation: CGPoint) {
        let delta = GridPoint.fromCanvasPoint(translation)
        let selection = model.selection
        var updated = model.drawnDocument

        var componentIDs = selection.componentIDs
        // Parts plugged into a moving board ride along.
        for board in original.breadboards where selection.breadboardIDs.contains(board.id) {
            for component in original.components {
                guard let descriptor = original.descriptor(for: component.typeID) else { continue }
                let isPlugged = descriptor.pins.contains {
                    board.hole(atWorldPoint: component.worldPosition(for: $0)) != nil
                }
                if isPlugged { componentIDs.insert(component.id) }
            }
        }
        for item in original.breadboards where selection.breadboardIDs.contains(item.id) {
            if let index = updated.breadboards.firstIndex(where: { $0.id == item.id }) {
                updated.breadboards[index].position = item.position + delta
            }
        }
        for item in original.components where componentIDs.contains(item.id) {
            if let index = updated.components.firstIndex(where: { $0.id == item.id }) {
                updated.components[index].position = item.position + delta
            }
        }
        for item in original.labels where selection.labelIDs.contains(item.id) {
            if let index = updated.labels.firstIndex(where: { $0.id == item.id }) {
                updated.labels[index].position = item.position + delta
            }
        }
        for item in original.netLabels where selection.netLabelIDs.contains(item.id) {
            if let index = updated.netLabels.firstIndex(where: { $0.id == item.id }) {
                updated.netLabels[index].position = item.position + delta
            }
        }
        model.applyDrawn(updated, recordUndo: false)
    }

    private func endDrag() {
        if case .move = drag { model.commitUndoGroup() }
        drag = nil
        marquee = nil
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
        followsContent = false
        let anchor = gesture.location(in: self)
        let fixed = world(anchor)
        zoom = max(0.15, min(6, zoom * gesture.scale))
        gesture.scale = 1
        offset = CGPoint(x: anchor.x - fixed.x * zoom, y: anchor.y - fixed.y * zoom)
        setNeedsDisplay()
    }

    // MARK: - Apple Pencil

    /// Follows the double-tap action chosen in Settings. Actions with no circuit equivalent do nothing.
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        guard model.canEdit, UIPencilInteraction.preferredTapAction == .switchPrevious else { return }
        model.tool = model.previousTool
    }
}

/// `CADisplayLink` retains its target, so it holds this instead of the view.
@MainActor
private final class DisplayLinkProxy: NSObject {
    weak var view: CircuitCanvasUIView?
    init(_ view: CircuitCanvasUIView) { self.view = view }

    @objc func frame(_ link: CADisplayLink) {
        if let view { view.frame(link) } else { link.invalidate() }
    }
}

/// Lets SwiftUI chrome ask the canvas for view actions.
@MainActor
final class CanvasHandle {
    weak var view: CircuitCanvasUIView?
    var visibleFrame: CGRect = .zero {
        didSet { view?.visibleFrame = visibleFrame }
    }
}

struct CircuitCanvasView: UIViewRepresentable {
    let model: EditorModel
    let handle: CanvasHandle

    func makeUIView(context: Context) -> CircuitCanvasUIView {
        let view = CircuitCanvasUIView(model: model)
        handle.view = view
        view.visibleFrame = handle.visibleFrame
        model.onChange = { [weak view] in view?.refresh() }
        return view
    }

    func updateUIView(_ view: CircuitCanvasUIView, context: Context) {
        view.refresh()
    }
}
