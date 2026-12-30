import AppKit
import CircuitCore
import CircuitEngine

/// Hover readout, cursor hole, mode, total power and the diagnostics badge.
@MainActor
final class StatusBarPanelView: FlippedView {
    private let viewModel: StudioViewModel
    private let message = UI.label("", size: 11, mono: true)
    private let cursor = UI.label("", size: 11, weight: .semibold, mono: true)
    private let dot = BoxView(fill: .secondaryLabelColor, radius: 3)
    private let state = UI.label("", size: 10.5, weight: .semibold)
    private let power = UI.label("", size: 10.5, weight: .medium, color: .secondaryLabelColor, mono: true)
    private var badge: ActionButton!
    private var freeForm: ActionButton!

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)

        badge = ActionButton("OK") { [weak viewModel] in
            viewModel?.drawerTab = .diagnostics
            viewModel?.showOscilloscopeDrawer = true
        }
        badge.bezelStyle = .accessoryBarAction
        badge.controlSize = .small
        badge.imagePosition = .imageLeading
        badge.toolTip = "Open Diagnostics"

        freeForm = ActionButton("Free-Form", symbol: "square.dashed") { [weak viewModel] in
            guard let viewModel else { return }
            viewModel.setSetting(\.allowFreeFormPlacement, !viewModel.settings.allowFreeFormPlacement)
        }
        freeForm.bezelStyle = .accessoryBarAction
        freeForm.controlSize = .small
        freeForm.setButtonType(.pushOnPushOff)
        freeForm.toolTip = "Allow Free-Form Placement"

        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 6).isActive = true

        message.lineBreakMode = .byTruncatingMiddle
        for label in [cursor, state, power] {
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let modeGroup = UI.stack([dot, state], spacing: 5)
        modeGroup.setHuggingPriority(.required, for: .horizontal)
        let row = UI.stack([message, UI.spacer(), cursor, freeForm, modeGroup, power, badge], spacing: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The hover readout and cursor location alone, cheap enough for every mouse move.
    func updateStatusText() {
        let name = viewModel.currentFileURL?.lastPathComponent ?? "Unsaved Circuit"
        message.stringValue = viewModel.hoveredStatus ?? (viewModel.hasUnsavedChanges ? "\(name) — Edited" : name)
        message.textColor = viewModel.hoveredStatus == nil ? .secondaryLabelColor : .labelColor
        cursor.stringValue = viewModel.cursorLocationText ?? ""
        // Over a tie point the hover status repeats the cursor location; show it once.
        let plain = { (text: String) in text.filter { $0.isLetter || $0.isNumber } }
        cursor.isHidden = viewModel.cursorLocationText.map { location in
            viewModel.hoveredStatus.map { plain($0) == plain(location) } ?? false
        } ?? true
    }

    func update() {
        updateStatusText()

        let color: NSColor
        if !viewModel.isSimulating {
            state.stringValue = "Editing"
            color = .secondaryLabelColor
        } else if viewModel.isPaused {
            state.stringValue = "Paused"
            color = .systemOrange
        } else {
            state.stringValue = "Simulating"
            color = StudioTheme.accent
        }
        state.textColor = color
        dot.fill = color

        let allowed = viewModel.settings.allowFreeFormPlacement
        freeForm.state = allowed ? .on : .off
        freeForm.contentTintColor = allowed ? StudioTheme.accent : .secondaryLabelColor

        let snapshot = viewModel.snapshot
        power.stringValue = "P = \(EngineeringFormatter.format(snapshot.totalPowerWatts, unit: "W"))"

        let errors = snapshot.diagnostics.filter { $0.severity == .error }.count
        let warnings = snapshot.diagnostics.filter { $0.severity == .warning }.count
        let title = errors > 0 ? "\(errors)" : (warnings > 0 ? "\(warnings)" : "OK")
        let symbol = errors > 0 ? "xmark.octagon.fill" : (warnings > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        if badge.title != title { badge.title = title }
        badge.image = StudioTheme.symbol(symbol, size: 11, description: "Diagnostics")
        badge.contentTintColor = errors > 0 ? .systemRed : (warnings > 0 ? .systemOrange : .systemGreen)
    }
}
