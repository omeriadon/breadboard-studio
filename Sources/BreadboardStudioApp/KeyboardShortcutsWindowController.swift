import AppKit

/// Every shortcut, read from the menu bar so the list cannot drift from it.
@MainActor
final class KeyboardShortcutsWindowController: NSWindowController {
    init(menu: NSMenu) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 540),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Keyboard Shortcuts"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)

        var views: [NSView] = []
        func add(_ title: String, _ rows: [(String, String)]) {
            guard !rows.isEmpty else { return }
            if !views.isEmpty { views.append(UI.divider()) }
            views.append(UI.sectionHeader(title))
            views += rows.map { name, keys in
                UI.stack([UI.label(name, size: StudioMetrics.bodySize), UI.spacer(),
                          UI.label(keys, size: StudioMetrics.bodySize, color: .studioSecondary, mono: true)])
            }
        }
        for top in menu.items {
            guard let submenu = top.submenu else { continue }
            add(submenu.title, shortcuts(in: submenu))
        }
        // Keys the canvases handle themselves never appear in the menu bar.
        add("Breadboard and Schematic Canvas", Self.canvasKeys)
        add("PCB Canvas", Self.pcbKeys)

        let content = FlippedView()
        UI.pin(UI.scroll(UI.column(views, spacing: StudioMetrics.spaceSM, insets: StudioMetrics.sheetInsets)),
               to: content)
        window.contentView = content
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    static let canvasKeys: [(String, String)] = [
        ("Move the selection one square", "↑ ↓ ← →"),
        ("Move the selection five squares", "⇧↑ ⇧↓ ⇧← ⇧→"),
        ("Finish a wire at its last bend", "↩"),
        ("Cancel a wire or gesture, then leave the tool", "esc"),
        ("Remove the last bend, or delete the selection", "⌫"),
        ("Flip the elbow while wiring", "⇥ or F"),
        ("Add a bend on a wire", "double-click wire"),
        ("Remove a wire bend", "⌥ click or right-click bend"),
        ("Move connected wire ends together", "⌥ drag wire end"),
        ("Edit a label", "double-click label"),
        ("Probe a part's power (simulating)", "⌥ click part"),
        ("Add to or remove from selection", "⇧ click"),
        ("Pan", "Space-drag"),
        ("Zoom", "⌥ or ⌘ scroll"),
    ]

    static let pcbKeys: [(String, String)] = [
        ("Select, route, pan", "V W H"),
        ("Switch copper layer", "/"),
        ("Rotate footprints", "R ⇧R"),
        ("Move footprints one or five squares", "arrows, ⇧ arrows"),
        ("Finish a route", "↩ or double-click"),
        ("Cancel a route, then leave the tool", "esc"),
        ("Delete traces and vias", "⌫"),
        ("Add to selection", "⇧ click"),
        ("Lasso select", "⌥ drag"),
        ("Pan", "Space-drag"),
        ("Zoom", "⌥ or ⌘ scroll"),
    ]

    private func shortcuts(in menu: NSMenu) -> [(String, String)] {
        menu.items.flatMap { item -> [(String, String)] in
            if let submenu = item.submenu { return shortcuts(in: submenu) }
            guard !item.keyEquivalent.isEmpty else { return [] }
            let flags = item.keyEquivalentModifierMask
            var keys = ""
            if flags.contains(.control) { keys += "⌃" }
            if flags.contains(.option) { keys += "⌥" }
            if flags.contains(.shift) { keys += "⇧" }
            if flags.contains(.command) { keys += "⌘" }
            switch item.keyEquivalent {
            case "\u{8}": keys += "⌫"
            case "\t", "\u{19}": keys += "⇥"
            default: keys += item.keyEquivalent.uppercased()
            }
            return [(item.title, keys)]
        }
    }
}
