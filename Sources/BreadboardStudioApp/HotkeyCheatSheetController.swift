import AppKit

/// The translucent `?` overlay listing the shortcuts worth memorising.
@MainActor
final class HotkeyCheatSheetController {
    struct Column {
        let title: String
        let rows: [(keys: String, action: String)]
    }

    static let columns: [Column] = [
        Column(title: "Tools", rows: [
            ("V", "Select"), ("W", "Wire only"), ("H", "Pan"), ("P", "Probe"),
            ("A", "Quick add component"), ("T", "Add label"), ("L", "Add net label"),
            ("⇧P", "Power port"),
            ("⇥ / F", "Flip wire elbow while wiring"), ("↩", "Finish wire / PCB route"),
            ("Double-click wire", "Add wire bend"),
            ("⌥ Click bend", "Remove wire bend"),
        ]),
        Column(title: "Editing", rows: [
            ("E", "Quick edit value"), ("R / ⇧R", "Rotate"), ("X / Y", "Flip"),
            ("M", "Move, detaching wires"), ("G", "Drag, stretching wires"),
            ("⇧D", "Repeat last placement"), ("⌘D", "Duplicate"), ("⌫", "Delete"),
            ("Arrows / ⇧", "Move one / five squares"),
            ("⌥ Drag wire end", "Move shared wire ends"),
            ("⌘B", "Bundle / unbundle wire bus"),
            ("⌘Z / ⇧⌘Z", "Undo / redo"), ("⌘C / ⌘X / ⌘V", "Copy / cut / paste"),
        ]),
        Column(title: "Probing & Sim", rows: [
            ("⌘P", "Simulate / edit"), ("⌥⌘P", "Play / pause"), ("⌥⇧⌘P", "Single step"),
            ("Click", "Probe V or I (probe tool)"), ("Drag", "Probe V(A) − V(B)"),
            ("⌥ Click part", "Probe power (simulating)"), ("⇧⌘M", "Multimeter"),
            ("⇧⌘K", "Reset simulation"),
            ("⌘3", "Oscilloscope"), ("⌥⌘A", "Circuit analyzer"),
        ]),
        Column(title: "Navigation & Tabs", rows: [
            ("Space-drag", "Pan (canvas & PCB)"), ("⌘+ / ⌘−", "Zoom"), ("⌘0 / ⌘9", "Actual size / fit"),
            ("⌘1 / ⌘2", "Library / inspector"), ("⌃⌘M", "Mini-map"), ("⌘F", "Find component"),
            ("⌥⌘B", "Bill of materials"), ("⌥⌘I", "AI Assistant"), ("⇧⌘P", "Command palette"),
            ("⌃⌘1 / 2 / 3", "Breadboard / schematic / PCB"), ("⌃⌘4", "3D preview"),
            ("⌥⌘S", "Split view"), ("/", "Switch PCB copper layer"),
            ("⌘T / ⌘W", "New / close tab"), ("⌃⇥ / ⌃⇧⇥", "Next / previous tab"),
            ("⌘/ · ?", "All shortcuts · this sheet"), ("Esc", "Cancel or dismiss"),
        ]),
    ]

    let view: HotkeyCheatSheetView

    init(onDismiss: @escaping () -> Void) {
        view = HotkeyCheatSheetView(columns: Self.columns, onDismiss: onDismiss)
    }
}

/// Dims the window and floats the columns in the middle. `?`, Esc or a click dismisses it.
@MainActor
final class HotkeyCheatSheetView: NSView {
    private let onDismiss: () -> Void
    private let card: NSView

    override var acceptsFirstResponder: Bool { true }

    init(columns: [HotkeyCheatSheetController.Column], onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        let stacks: [NSView] = columns.map { column in
            let grid = NSGridView(views: column.rows.map { row in
                [UI.label(row.keys, size: 11, weight: .semibold, mono: true),
                 UI.label(row.action, size: 11.5, color: .studioSecondary)]
            })
            grid.rowSpacing = 7
            grid.columnSpacing = 10
            // Shorter columns end early instead of spreading their rows down to the longest one.
            grid.setContentHuggingPriority(.required, for: .vertical)
            // Labels truncate by default; here the grid must grow to fit them instead.
            for view in grid.subviews { view.setContentCompressionResistancePriority(.required, for: .horizontal) }
            return UI.column([UI.label(column.title, size: 12.5, weight: .bold), grid], spacing: 10)
        }
        let row = UI.stack(stacks, spacing: 28)
        row.alignment = .top
        let content = FlippedView()
        UI.pin(row, to: content, insets: NSEdgeInsets(top: 22, left: 26, bottom: 24, right: 26))
        card = StudioTheme.glass(content, radius: StudioMetrics.panelRadius, interactive: false)
        super.init(frame: .zero)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Keyboard shortcuts")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.45).setFill()
        bounds.fill(using: .sourceOver)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || event.characters == "?" { onDismiss() }
    }

    override func cancelOperation(_ sender: Any?) { onDismiss() }
    override func mouseDown(with event: NSEvent) { onDismiss() }
    override func scrollWheel(with event: NSEvent) {}
}
