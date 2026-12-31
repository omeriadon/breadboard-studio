import AppKit
import CircuitCore
import CircuitEngine

/// Check results and update summaries, floating beside the board. Clicking a problem shows it.
final class PCBBoardPanelView: FlippedView {
    static let width: CGFloat = 320

    var onClose: (() -> Void)?
    var onReveal: ((PCBProblem) -> Void)?

    private let header = FlippedView()
    private let list = UI.stack([], .vertical, spacing: 2, insets: NSEdgeInsets(top: 4, left: 6, bottom: 8, right: 6))
    private var shown: (content: PCBPanelContent, document: CircuitDocument, clearance: Double)?
    private var paneHeader: PaneHeaderView?

    init() {
        super.init(frame: .zero)
        let scroll = UI.scroll(list)
        for view in [header, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: PaneHeaderView.height),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// How tall the panel would like to be.
    var idealHeight: CGFloat {
        list.layoutSubtreeIfNeeded()
        return PaneHeaderView.height + list.fittingSize.height
    }

    /// Returns whether the rows changed.
    @discardableResult
    func show(_ content: PCBPanelContent, document: CircuitDocument, clearanceMM: Double) -> Bool {
        if let shown, shown.content == content,
           content != .check || (shown.document == document && shown.clearance == clearanceMM) {
            return false
        }
        shown = (content, document, clearanceMM)
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let title: String
        switch content {
        case .check:
            let problems = PCBDRCEngine.problems(document: document, minClearanceMM: clearanceMM)
                .sorted { ($0.severity == .error ? 0 : 1) < ($1.severity == .error ? 0 : 1) }
            title = problems.isEmpty ? "Board Check" : "\(problems.count) Problem\(problems.count == 1 ? "" : "s")"
            for problem in problems {
                add(PCBPanelRowView(
                    symbol: StudioTheme.diagnosticSymbol(problem.severity),
                    color: StudioTheme.diagnosticColor(problem.severity),
                    text: problem.message
                ) { [weak self] in self?.onReveal?(problem) })
            }
            if problems.isEmpty {
                add(PCBPanelRowView(symbol: "checkmark.circle", color: .systemGreen, text: "No problems found"))
            }
        case .changes(let changes):
            title = "Updated from Circuit"
            for change in changes {
                add(PCBPanelRowView(symbol: "arrow.triangle.2.circlepath", color: .secondaryLabelColor, text: change))
            }
        }

        paneHeader?.removeFromSuperview()
        let next = PaneHeaderView(title: title)
        next.canMinimise = false
        next.onClose = { [weak self] in self?.onClose?() }
        UI.pin(next, to: header)
        paneHeader = next
        return true
    }

    private func add(_ row: NSView) {
        list.addArrangedSubview(row)
        UI.fill(row, in: list)
    }
}

/// One line of the panel; clickable when it has somewhere to go.
private final class PCBPanelRowView: FlippedView {
    private let action: (() -> Void)?
    private var isHovered = false { didSet { needsDisplay = true } }

    init(symbol: String, color: NSColor, text: String, action: (() -> Void)? = nil) {
        self.action = action
        super.init(frame: .zero)
        let label = UI.wrapping(text, size: 11.5, color: .labelColor)
        label.isSelectable = false
        UI.pin(
            UI.stack([UI.image(symbol, size: 12, color: color), label], spacing: 8, alignment: .top,
                     insets: NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)),
            to: self
        )
        if action != nil {
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(text)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        if action != nil {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { action?() }

    override func accessibilityPerformPress() -> Bool {
        action?()
        return action != nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: StudioMetrics.paneRadius, yRadius: StudioMetrics.paneRadius).fill()
    }
}
