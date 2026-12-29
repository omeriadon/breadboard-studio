import AppKit

/// Accumulates one inspector: views plus the closures that keep them current. The panel
/// rebuilds only when the selection's shape changes, so typing and dragging are never
/// interrupted by a refresh.
@MainActor
final class InspectorForm {
    private(set) var sections: [NSView] = []
    private var rows: [NSView] = []
    private var updaters: [() -> Void] = []

    static let labelWidth: CGFloat = 78

    func onUpdate(_ updater: @escaping () -> Void) {
        updaters.append(updater)
        updater()
    }

    func update() {
        updaters.forEach { $0() }
    }

    /// A titled block closed by a hairline.
    func section(_ title: String? = nil, detail: String? = nil, _ build: () -> Void) {
        rows = []
        if let title {
            let heading = UI.label(title.uppercased(), size: 10, weight: .semibold, color: .secondaryLabelColor)
            var views: [NSView] = [heading, UI.spacer()]
            if let detail { views.append(UI.label(detail, size: 10, color: .secondaryLabelColor, digits: true)) }
            rows.append(UI.stack(views))
        }
        build()
        sections.append(UI.column(rows, spacing: 7, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)))
        sections.append(UI.divider())
        rows = []
    }

    func add(_ view: NSView) {
        rows.append(view)
    }

    /// Label column on the left, control flush right.
    func row(_ label: String, _ controls: [NSView], top: Bool = false) {
        let title = UI.label(label, color: .secondaryLabelColor)
        title.toolTip = label
        title.translatesAutoresizingMaskIntoConstraints = false
        title.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true

        let trailing = UI.stack(controls, spacing: 6)
        trailing.setViews([], in: .leading)
        for control in controls { trailing.addView(control, in: .trailing) }

        let row = UI.stack([title, trailing], spacing: 8, alignment: top ? .top : .centerY)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true
        add(row)
    }

    func value(_ label: String, _ text: @escaping () -> String) {
        let field = UI.label("", weight: .medium, digits: true)
        row(label, [field])
        onUpdate { field.stringValue = text() }
    }

    func note(_ text: String) {
        add(UI.wrapping(text))
    }

    func button(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> ActionButton {
        let button = ActionButton(title, symbol: symbol, handler: action)
        button.controlSize = .small
        return button
    }

    /// Equal-width buttons in a row.
    func buttonRow(_ buttons: [NSButton]) {
        let stack = UI.stack(buttons, spacing: 6)
        stack.distribution = .fillEqually
        add(stack)
    }

    /// Equal-width live readouts in a single bar.
    func readouts(_ items: [(title: String, value: () -> String)]) {
        let columns = items.map { item in
            let value = UI.label("", size: 11.5, weight: .semibold, digits: true)
            value.alignment = .center
            let title = UI.label(item.title, size: 9.5, color: .secondaryLabelColor)
            title.alignment = .center
            onUpdate { value.stringValue = item.value() }
            return UI.column([title, value], spacing: 1)
        }
        let stack = UI.stack(columns, spacing: 4, insets: NSEdgeInsets(top: 5, left: 4, bottom: 5, right: 4))
        stack.distribution = .fillEqually
        let box = BoxView(fill: NSColor.labelColor.withAlphaComponent(0.06))
        UI.pin(stack, to: box)
        add(box)
    }
}
