import AppKit

/// The window's content view. Frames are computed by the window controller, which knows
/// which panels are showing.
final class StudioRootView: FlippedView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// The draggable edge of a floating sidebar.
final class ResizeHandleView: NSView {
    private let range: ClosedRange<Double>
    /// `1` when dragging right widens the panel, `-1` when dragging left does.
    private let direction: Double
    private let width: () -> Double
    private let setWidth: (Double) -> Void
    private var start: (x: CGFloat, width: Double)?
    private var isHovered = false { didSet { needsDisplay = true } }

    init(range: ClosedRange<Double>, direction: Double, width: @escaping () -> Double, setWidth: @escaping (Double) -> Void) {
        self.range = range
        self.direction = direction
        self.width = width
        self.setWidth = setWidth
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Resize sidebar")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered || start != nil else { return }
        NSColor.labelColor.withAlphaComponent(0.35).setFill()
        let grip = NSRect(x: bounds.midX - 1.5, y: bounds.midY - 22, width: 3, height: 44)
        NSBezierPath(roundedRect: grip, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func resetCursorRects() {
        let cursor: NSCursor = if #available(macOS 15.0, *) { .columnResize } else { .resizeLeftRight }
        addCursorRect(bounds, cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        start = (event.locationInWindow.x, width())
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        apply(start.width + Double(event.locationInWindow.x - start.x) * direction)
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        needsDisplay = true
    }

    override func accessibilityPerformIncrement() -> Bool {
        apply(width() + 10)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        apply(width() - 10)
        return true
    }

    private func apply(_ proposed: Double) {
        setWidth(min(range.upperBound, max(range.lowerBound, proposed)))
    }
}
