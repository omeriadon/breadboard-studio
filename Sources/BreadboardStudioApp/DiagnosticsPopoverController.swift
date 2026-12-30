import AppKit
import CircuitCore
import CircuitEngine

/// The issues worth interrupting the user for: errors first, then warnings.
@MainActor
enum IssueList {
    static func issues(in diagnostics: [SimulationDiagnostic]) -> [SimulationDiagnostic] {
        diagnostics.filter { $0.severity == .error } + diagnostics.filter { $0.severity == .warning }
    }

    /// Such as "1 Error · 2 Warnings"; `nil` for a clean circuit.
    static func title(for diagnostics: [SimulationDiagnostic]) -> String? {
        let errors = diagnostics.filter { $0.severity == .error }.count
        let warnings = diagnostics.filter { $0.severity == .warning }.count
        var parts: [String] = []
        if errors > 0 { parts.append("\(errors) Error\(errors == 1 ? "" : "s")") }
        if warnings > 0 { parts.append("\(warnings) Warning\(warnings == 1 ? "" : "s")") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A floating capsule that exists only while the circuit has errors or warnings.
/// Clicking it lists them in a popover.
@MainActor
final class IssuePillView: HoverRowView {
    static let height: CGFloat = 26

    private let icon = NSImageView()
    private let title = UI.label("", size: 11.5, weight: .semibold)
    private var color = NSColor.systemRed
    private let list = DiagnosticsPopoverController()
    /// Selects and reveals the part a clicked row names.
    var onSelect: ((UUID) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UI.stack([icon, title], spacing: 6, insets: NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 11))
        UI.pin(row, to: self)
        isHidden = true
        onClick = { [weak self] in self?.showList() }
        list.onSelect = { [weak self] id in self?.onSelect?(id) }
        setAccessibilityLabel("Circuit issues")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Returns `true` when visibility or width changed, so the owner can lay out again.
    @discardableResult
    func update(_ diagnostics: [SimulationDiagnostic]) -> Bool {
        let issues = IssueList.issues(in: diagnostics)
        list.update(issues)
        guard let text = IssueList.title(for: issues) else {
            let changed = !isHidden
            isHidden = true
            title.stringValue = ""
            return changed
        }
        let severity = issues[0].severity
        let changed = isHidden || title.stringValue != text
        if changed {
            color = StudioTheme.diagnosticColor(severity)
            icon.image = StudioTheme.symbol(StudioTheme.diagnosticSymbol(severity), size: 12, description: text)
            icon.contentTintColor = color
            title.stringValue = text
            toolTip = "Show \(text)"
            setAccessibilityLabel("Circuit issues: \(text)")
            isHidden = false
            needsDisplay = true
        }
        return changed
    }

    func showList() {
        guard !isHidden, window != nil else { return }
        list.show(relativeTo: self)
    }

    func closeList() {
        list.close()
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        path.fill()
        color.withAlphaComponent(isHovered ? 0.28 : 0.16).setFill()
        path.fill()
        color.withAlphaComponent(0.55).setStroke()
        path.stroke()
    }
}

/// The popover behind the issue pill: one row per error or warning.
@MainActor
final class DiagnosticsPopoverController: NSObject {
    private static let width: CGFloat = 340
    private static let maximumHeight: CGFloat = 320

    var onSelect: ((UUID) -> Void)?

    private let popover = NSPopover()
    private let rows = UI.stack([], .vertical, spacing: 2, insets: NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8))
    private var issues: [SimulationDiagnostic] = []
    /// Solver passes give the same finding a new ID, so rows are compared by content.
    private var key = ""
    private var height: NSLayoutConstraint!

    override init() {
        super.init()
        let controller = NSViewController()
        let scroll = UI.scroll(rows)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        UI.pin(scroll, to: root)
        height = root.heightAnchor.constraint(equalToConstant: 80)
        NSLayoutConstraint.activate([height, root.widthAnchor.constraint(equalToConstant: Self.width)])
        controller.view = root
        popover.contentViewController = controller
        popover.behavior = .transient
    }

    var isShown: Bool { popover.isShown }

    func update(_ newIssues: [SimulationDiagnostic]) {
        issues = newIssues
        if issues.isEmpty { close() }
        if isShown { rebuild() }
    }

    func show(relativeTo view: NSView) {
        guard !issues.isEmpty else { return }
        if isShown {
            close()
            return
        }
        rebuild()
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    func close() {
        popover.performClose(nil)
    }

    private func rebuild() {
        let newKey = issues.map { "\($0.severity.rawValue)|\($0.message)|\($0.componentID?.uuidString ?? "")" }
            .joined(separator: "\n")
        guard newKey != key else { return }
        key = newKey
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for issue in issues {
            let row = IssueRowView(issue: issue, width: Self.width - 16)
            if let id = issue.componentID {
                row.onClick = { [weak self] in self?.onSelect?(id) }
            }
            rows.addArrangedSubview(row)
            UI.fill(row, in: rows)
        }
        rows.layoutSubtreeIfNeeded()
        height.constant = min(Self.maximumHeight, rows.fittingSize.height)
        popover.contentSize = NSSize(width: Self.width, height: height.constant)
    }
}

private final class IssueRowView: HoverRowView {
    init(issue: SimulationDiagnostic, width: CGFloat) {
        super.init(frame: .zero)
        let icon = UI.image(StudioTheme.diagnosticSymbol(issue.severity), size: 13, color: StudioTheme.diagnosticColor(issue.severity))
        let message = UI.wrapping(issue.message, size: 12, color: .labelColor)
        message.preferredMaxLayoutWidth = width - 44
        let row = UI.stack([icon, message], spacing: 8, alignment: .top, insets: NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8))
        UI.pin(row, to: self)
        toolTip = issue.componentID == nil ? nil : "Click to show this part on the canvas"
        setAccessibilityLabel("\(issue.severity.rawValue): \(issue.message)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
