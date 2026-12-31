#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI

/// What every wiring preview is drawn with.
public struct WiringPreviewLook {
    public var theme: CanvasTheme
    public var appearance: WireAppearance
    public var wireWidth: Double
    public var wireColor: WireColor
    public var cornerRadius: CGFloat

    public init(
        theme: CanvasTheme,
        appearance: WireAppearance = WireAppearance(),
        wireWidth: Double = 2.6,
        wireColor: WireColor = .green,
        cornerRadius: CGFloat = 10
    ) {
        self.theme = theme
        self.appearance = appearance
        self.wireWidth = wireWidth
        self.wireColor = wireColor
        self.cornerRadius = cornerRadius
    }
}

// MARK: - Scenes

/// A tiny circuit for one preview, drawn by the same code as the canvas.
struct WiringPreviewModel {
    var document: CircuitDocument
    var look: WiringPreviewLook
    var snapshot = SimulationSnapshot.empty
    var options = CanvasDisplayOptions()
    var newWire: (start: GridPoint, end: GridPoint)?
    /// The part of the circuit to show, in grid squares.
    var frame: CGRect

    var animates: Bool { options.isSimulating }

    private static func wire(
        _ from: GridPoint, _ to: GridPoint, _ color: WireColor,
        through waypoints: [GridPoint] = [], id: Int
    ) -> Wire {
        Wire(
            // Fixed IDs: the hop rule reads them, and a preview must not change between redraws.
            id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(id))),
            start: .gridJunction(from), end: .gridJunction(to),
            color: color, routingStyle: .orthogonal, waypoints: waypoints
        )
    }

    private static func point(_ x: Int, _ y: Int) -> GridPoint { GridPoint(x: x, y: y) }

    private init(wires: [Wire], components: [ComponentInstance] = [], look: WiringPreviewLook, frame: CGRect) {
        document = CircuitDocument(components: components, wires: wires)
        self.look = look
        self.frame = frame
        options.showGrid = false
        options.wireAppearance = look.appearance
        options.wireThickness = look.wireWidth
        options.wireColor = look.wireColor
        options.showPinLabels = false
        options.showReferenceDesignators = false
        options.showComponentValues = false
    }

    static func crossing(look: WiringPreviewLook) -> WiringPreviewModel {
        let other: WireColor = look.wireColor == .blue ? .orange : .blue
        return WiringPreviewModel(
            wires: [
                wire(point(0, 1), point(8, 1), look.wireColor, id: 1),
                wire(point(3, 0), point(3, 2), other, id: 2),
                wire(point(5, 0), point(5, 2), other, id: 3),
            ],
            look: look, frame: CGRect(x: 0, y: 0, width: 8, height: 2)
        )
    }

    static func junction(look: WiringPreviewLook) -> WiringPreviewModel {
        WiringPreviewModel(
            wires: [
                wire(point(0, 1), point(3, 1), look.wireColor, id: 1),
                wire(point(3, 1), point(5, 1), look.wireColor, id: 2),
                wire(point(3, 1), point(3, 2), look.wireColor, id: 3),
                wire(point(5, 1), point(8, 1), look.wireColor, id: 4),
                wire(point(5, 1), point(5, 0), look.wireColor, id: 5),
                wire(point(5, 1), point(5, 2), look.wireColor, id: 6),
            ],
            look: look, frame: CGRect(x: 0, y: 0, width: 8, height: 2)
        )
    }

    static func corner(look: WiringPreviewLook) -> WiringPreviewModel {
        WiringPreviewModel(
            wires: [wire(point(0, 2), point(8, 0), look.wireColor,
                         through: [point(3, 2), point(3, 0)], id: 1)],
            look: look, frame: CGRect(x: 0, y: 0, width: 8, height: 2)
        )
    }

    static func routing(mode: WireRoutingMode, look: WiringPreviewLook) -> WiringPreviewModel {
        let other: WireColor = look.wireColor == .blue ? .orange : .blue
        var model = WiringPreviewModel(
            wires: [wire(point(1, 1), point(11, 1), other, id: 1)],
            components: [ComponentInstance(
                id: UUID(uuid: (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
                typeID: "resistor", label: "R1", position: point(7, 3)
            )],
            look: look, frame: CGRect(x: 0, y: 0, width: 12, height: 6)
        )
        model.options.routingMode = mode
        model.options.wireRoutingStyle = .orthogonal
        model.newWire = (point(1, 2), point(11, 6))
        return model
    }

    /// Current leaving the + end, running round and returning to the − end.
    static func current(
        direction: CurrentDirection, speed: Double, look: WiringPreviewLook, showsDots: Bool = true
    ) -> WiringPreviewModel {
        var model = WiringPreviewModel(
            wires: [wire(point(1, 0), point(1, 2), look.wireColor,
                         through: [point(9, 0), point(9, 2)], id: 1)],
            look: look, frame: CGRect(x: 0, y: 0, width: 9, height: 2)
        )
        model.document.labels = [("+", 0, 0), ("−", 0, 2)].enumerated().map { index, label in
            CanvasLabel(
                id: UUID(uuid: (2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(index))),
                text: label.0, position: point(label.1, label.2), fontSize: 18
            )
        }
        model.options.isSimulating = true
        model.options.showCurrentFlow = showsDots
        model.options.currentDirection = direction
        model.options.currentDotSpeed = speed
        model.snapshot = SimulationSnapshot(
            wireTelemetry: Dictionary(uniqueKeysWithValues: model.document.wires.map {
                ($0.id, WireTelemetry(voltage: 5, current: 0.02))
            })
        )
        return model
    }

    func draw(in ctx: CGContext, size: CGSize, phase: Double) {
        ctx.setFillColor(look.theme.canvasBackground)
        ctx.fill(CGRect(origin: .zero, size: size))
        let pitch = ComponentRenderer.pitch
        let area = CGRect(x: frame.minX * pitch, y: frame.minY * pitch,
                          width: frame.width * pitch, height: frame.height * pitch)
            .insetBy(dx: -14, dy: -14)
        let zoom = min(1.8, size.width / area.width, size.height / area.height)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: size.width / 2 - area.midX * zoom, y: size.height / 2 - area.midY * zoom)
        ctx.scaleBy(x: zoom, y: zoom)

        var scene = CircuitScene(document: document, theme: look.theme, snapshot: snapshot,
                                 options: options, animationPhase: phase)
        scene.zoom = zoom
#if os(macOS)
        scene.routesDirectPreview = true
#endif
        if let newWire {
            scene.wirePreview = (.gridJunction(newWire.start), newWire.end.toCanvasPoint())
        }
        scene.draw(in: ctx)
    }
}

// MARK: - Platform view

#if os(macOS)
/// Draws a preview and, for the current ones, animates only while it can be seen.
final class WiringPreviewPlatformView: NSView {
    var model: WiringPreviewModel { didSet { needsDisplay = true; updateTimer() } }
    private var timer: Timer?
    private var phase = 0.0
    private var lastTick: CFTimeInterval = 0

    override var isFlipped: Bool { true }
    var isAnimating: Bool { timer != nil }

    init(model: WiringPreviewModel) {
        self.model = model
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        timer?.invalidate()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        model.draw(in: ctx, size: bounds.size, phase: phase)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(updateTimer),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        updateTimer()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateTimer()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateTimer()
    }

    @objc private func updateTimer() {
        let wanted = model.animates && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true
        if wanted, timer == nil {
            lastTick = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !wanted {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        phase += min(0.1, max(0, now - lastTick))
        lastTick = now
        // Scrolled out of sight, there is nothing to repaint.
        if !visibleRect.isEmpty { needsDisplay = true }
    }
}

private struct WiringPreviewRepresentable: NSViewRepresentable {
    let model: WiringPreviewModel

    func makeNSView(context: Context) -> WiringPreviewPlatformView { WiringPreviewPlatformView(model: model) }
    func updateNSView(_ view: WiringPreviewPlatformView, context: Context) { view.model = model }
}
#else
final class WiringPreviewPlatformView: UIView {
    var model: WiringPreviewModel { didSet { setNeedsDisplay(); updateLink() } }
    private var link: CADisplayLink?
    private var phase = 0.0

    var isAnimating: Bool { link != nil }
    override var isHidden: Bool { didSet { updateLink() } }

    init(model: WiringPreviewModel) {
        self.model = model
        super.init(frame: .zero)
        isOpaque = true
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        model.draw(in: ctx, size: bounds.size, phase: phase)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLink()
    }

    private func updateLink() {
        let wanted = model.animates && !isHidden && window != nil
        if wanted, link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !wanted {
            // The display link retains its target, so it must go as soon as the view is off screen.
            link?.invalidate()
            link = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        phase += min(0.1, max(0, link.targetTimestamp - link.timestamp))
        setNeedsDisplay()
    }
}

private struct WiringPreviewRepresentable: UIViewRepresentable {
    let model: WiringPreviewModel

    func makeUIView(context: Context) -> WiringPreviewPlatformView { WiringPreviewPlatformView(model: model) }
    func updateUIView(_ view: WiringPreviewPlatformView, context: Context) { view.model = model }
}
#endif

// MARK: - SwiftUI previews

extension EnvironmentValues {
    /// Set by a screen that gives its wiring previews a box of its own height.
    @Entry public var wiringPreviewHeight: CGFloat?
}

private struct WiringPreviewFrame: View {
    let model: WiringPreviewModel
    var height: CGFloat = 92
    @Environment(\.wiringPreviewHeight) private var givenHeight

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: model.look.cornerRadius, style: .continuous)
        WiringPreviewRepresentable(model: model)
            .frame(maxWidth: .infinity)
            .frame(height: givenHeight ?? height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.quaternary, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

public struct CrossingStylePreview: View {
    private let look: WiringPreviewLook
    public init(look: WiringPreviewLook) { self.look = look }
    public var body: some View { WiringPreviewFrame(model: .crossing(look: look)) }
}

public struct JunctionDotPreview: View {
    private let look: WiringPreviewLook
    public init(look: WiringPreviewLook) { self.look = look }
    public var body: some View { WiringPreviewFrame(model: .junction(look: look)) }
}

public struct CornerStylePreview: View {
    private let look: WiringPreviewLook
    public init(look: WiringPreviewLook) { self.look = look }
    public var body: some View { WiringPreviewFrame(model: .corner(look: look)) }
}

public struct RoutingModePreview: View {
    private let mode: WireRoutingMode
    private let look: WiringPreviewLook
    public init(mode: WireRoutingMode, look: WiringPreviewLook) {
        self.mode = mode
        self.look = look
    }
    public var body: some View { WiringPreviewFrame(model: .routing(mode: mode, look: look), height: 130) }
}

/// Animated dots between a + and a − end.
public struct CurrentDirectionPreview: View {
    private let direction: CurrentDirection
    private let look: WiringPreviewLook
    public init(direction: CurrentDirection, look: WiringPreviewLook) {
        self.direction = direction
        self.look = look
    }
    public var body: some View { WiringPreviewFrame(model: .current(direction: direction, speed: 1, look: look)) }
}

public struct CurrentSpeedPreview: View {
    private let speed: Double
    private let direction: CurrentDirection
    private let look: WiringPreviewLook
    private let showsDots: Bool
    public init(speed: Double, direction: CurrentDirection = .conventional, showsDots: Bool = true, look: WiringPreviewLook) {
        self.showsDots = showsDots
        self.speed = speed
        self.direction = direction
        self.look = look
    }
    public var body: some View {
        WiringPreviewFrame(model: .current(direction: direction, speed: speed, look: look, showsDots: showsDots))
    }
}
