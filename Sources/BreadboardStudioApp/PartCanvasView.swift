import AppKit
import CircuitCanvas
import CircuitCore

enum PartTool: String, CaseIterable {
    case select = "Select"
    case line = "Line"
    case rectangle = "Rectangle"
    case circle = "Circle"
    case pin = "Pin"
    case value = "Value"

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .circle: return "circle"
        case .pin: return "smallcircle.filled.circle"
        case .value: return "textformat"
        }
    }
}

/// The drawing surface of the part designer. Shapes snap to half a grid step and pins to whole steps.
@MainActor
final class PartCanvasView: NSView {
    private enum Item: Equatable {
        case shape(Int)
        case pin(Int)
    }

    static let columns = 14
    static let rows = 10
    private static let unit: CGFloat = 30

    var part: CustomPartDefinition {
        didSet { needsDisplay = true }
    }
    var tool = PartTool.select {
        didSet {
            selected = nil
            needsDisplay = true
        }
    }
    /// The property a new value label shows.
    var boundKey: String?
    var onChange: (() -> Void)?

    private var selected: Item?
    private var dragStart: SymbolPoint?
    private var dragEnd: SymbolPoint?
    private var originalShape: SymbolShape?
    private var originalPin: SymbolPoint?

    init(part: CustomPartDefinition) {
        self.part = part
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: CGFloat(Self.columns) * Self.unit).isActive = true
        heightAnchor.constraint(equalToConstant: CGFloat(Self.rows) * Self.unit).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Part symbol drawing")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()

        NSColor.tertiaryLabelColor.setFill()
        for column in 0...Self.columns {
            for row in 0...Self.rows {
                NSRect(x: CGFloat(column) * Self.unit - 1, y: CGFloat(row) * Self.unit - 1, width: 2, height: 2).fill()
            }
        }

        let settings = StudioSettings.shared
        let theme = CanvasTheme.current(
            for: effectiveAppearance,
            override: settings.canvasOverride,
            accentHex: settings.accentHex,
            themePreset: settings.themePreset
        )
        var shapes = part.shapes
        if let preview = draftShape {
            shapes.append(preview)
        }
        let artwork = PartArtwork(
            shapes: shapes,
            pins: part.pins,
            texts: Dictionary(part.properties.map { ($0.key, $0.formattedValue) }, uniquingKeysWith: { first, _ in first }),
            units: [:],
            footprintID: part.defaultFootprintID
        )
        ctx.saveGState()
        let scale = Self.unit / ComponentRenderer.pitch
        ctx.scaleBy(x: scale, y: scale)
        CustomPartRenderer.draw(artwork, component: nil, in: ctx, theme: theme)
        ctx.restoreGState()

        StudioTheme.accent.setStroke()
        for pin in part.pins {
            let dot = NSBezierPath(ovalIn: NSRect(x: pin.position.x * Self.unit - 4, y: pin.position.y * Self.unit - 4, width: 8, height: 8))
            dot.stroke()
        }
        if let selected, let box = box(of: selected) {
            let outline = NSBezierPath(rect: box.insetBy(dx: -5, dy: -5))
            outline.setLineDash([4, 3], count: 2, phase: 0)
            outline.stroke()
        }
    }

    private func box(of item: Item) -> NSRect? {
        let points: [SymbolPoint]
        switch item {
        case .shape(let index):
            guard part.shapes.indices.contains(index) else { return nil }
            points = part.shapes[index].extent
        case .pin(let index):
            guard part.pins.indices.contains(index) else { return nil }
            points = [part.pins[index].position]
        }
        let xs = points.map { $0.x * Self.unit }
        let ys = points.map { $0.y * Self.unit }
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return nil }
        return NSRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private var draftShape: SymbolShape? {
        guard let start = dragStart, let end = dragEnd, start != end else { return nil }
        switch tool {
        case .line:
            return .line(from: start, to: end)
        case .rectangle:
            return .rect(origin: SymbolPoint(x: min(start.x, end.x), y: min(start.y, end.y)),
                         width: abs(end.x - start.x), height: abs(end.y - start.y))
        case .circle:
            return .circle(center: start, radius: hypot(end.x - start.x, end.y - start.y))
        default:
            return nil
        }
    }

    // MARK: - Editing

    private func location(of event: NSEvent) -> SymbolPoint {
        let point = convert(event.locationInWindow, from: nil)
        return SymbolPoint(x: point.x / Self.unit, y: point.y / Self.unit)
    }

    private func snapped(_ point: SymbolPoint, step: Double) -> SymbolPoint {
        SymbolPoint(
            x: min(max((point.x / step).rounded() * step, 0), Double(Self.columns)),
            y: min(max((point.y / step).rounded() * step, 0), Double(Self.rows))
        )
    }

    private func item(at point: SymbolPoint) -> Item? {
        if let index = part.pins.lastIndex(where: { hypot($0.position.x - point.x, $0.position.y - point.y) < 0.4 }) {
            return .pin(index)
        }
        let target = NSPoint(x: point.x * Self.unit, y: point.y * Self.unit)
        // The smallest shape under the pointer wins, so one inside a body outline stays reachable.
        let hits = part.shapes.indices.compactMap { index -> (Int, CGFloat)? in
            guard let box = box(of: .shape(index)), box.insetBy(dx: -8, dy: -8).contains(target) else { return nil }
            return (index, (box.width + 1) * (box.height + 1))
        }
        return hits.min { $0.1 < $1.1 }.map { .shape($0.0) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = location(of: event)
        switch tool {
        case .select:
            selected = item(at: point)
            dragStart = point
            switch selected {
            case .shape(let index): originalShape = part.shapes[index]
            case .pin(let index): originalPin = part.pins[index].position
            case nil: break
            }
        case .line, .rectangle, .circle:
            dragStart = snapped(point, step: 0.5)
            dragEnd = dragStart
        case .pin:
            addPin(at: snapped(point, step: 1))
        case .value:
            if let boundKey {
                part.shapes.append(.dynamicText(position: snapped(point, step: 0.5), boundKey: boundKey))
                onChange?()
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let point = location(of: event)
        if tool == .select {
            let dx = point.x - start.x
            let dy = point.y - start.y
            switch selected {
            case .shape(let index):
                if let originalShape {
                    part.shapes[index] = originalShape.translated(dx: (dx * 2).rounded() / 2, dy: (dy * 2).rounded() / 2)
                }
            case .pin(let index):
                if let originalPin {
                    part.pins[index].position = snapped(SymbolPoint(x: originalPin.x + dx, y: originalPin.y + dy), step: 1)
                }
            case nil:
                break
            }
        } else {
            dragEnd = snapped(point, step: 0.5)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let shape = draftShape {
            part.shapes.append(shape)
        }
        dragStart = nil
        dragEnd = nil
        originalShape = nil
        originalPin = nil
        needsDisplay = true
        onChange?()
    }

    private func addPin(at position: SymbolPoint) {
        var number = part.pins.count + 1
        while part.pins.contains(where: { $0.number == "\(number)" || $0.id == "p\(number)" }) {
            number += 1
        }
        // The pin faces away from the middle of what has been drawn so far.
        let corners = part.shapes.flatMap(\.extent)
        let middleX = corners.isEmpty ? Double(Self.columns) / 2 : (corners.map(\.x).min()! + corners.map(\.x).max()!) / 2
        let middleY = corners.isEmpty ? Double(Self.rows) / 2 : (corners.map(\.y).min()! + corners.map(\.y).max()!) / 2
        let dx = position.x - middleX
        let dy = position.y - middleY
        let direction: SymbolPinDirection = abs(dx) >= abs(dy) ? (dx < 0 ? .left : .right) : (dy < 0 ? .up : .down)
        part.pins.append(SymbolPin(id: "p\(number)", name: "\(number)", number: "\(number)", position: position, direction: direction))
        onChange?()
    }

    /// Forgets the selection and any drag, whose indices only mean something for the part they were made on.
    func clearSelection() {
        selected = nil
        dragStart = nil
        dragEnd = nil
        originalShape = nil
        originalPin = nil
        needsDisplay = true
    }

    func deleteSelection() {
        switch selected {
        case .shape(let index) where part.shapes.indices.contains(index):
            part.shapes.remove(at: index)
        case .pin(let index) where part.pins.indices.contains(index):
            part.pins.remove(at: index)
        default:
            return
        }
        selected = nil
        needsDisplay = true
        onChange?()
    }

    override func keyDown(with event: NSEvent) {
        // Delete and forward delete.
        if event.keyCode == 51 || event.keyCode == 117 {
            deleteSelection()
        } else {
            super.keyDown(with: event)
        }
    }
}
