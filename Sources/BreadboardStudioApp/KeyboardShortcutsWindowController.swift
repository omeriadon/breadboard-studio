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
            views.append(UI.label(title, size: 13, weight: .semibold))
            views += rows.map { name, keys in
                UI.stack([UI.label(name, size: 12), UI.spacer(),
                          UI.label(keys, size: 12, color: .secondaryLabelColor, mono: true)])
            }
        }
        for top in menu.items {
            guard let submenu = top.submenu else { continue }
            add(submenu.title, shortcuts(in: submenu))
        }
        add("Canvas", [("Select Tool", "V"), ("Wire Tool", "W"), ("Pan Tool", "H")])

        let content = FlippedView()
        UI.pin(UI.scroll(UI.column(views, spacing: 6, insets: NSEdgeInsets(top: 14, left: 18, bottom: 18, right: 18))),
               to: content)
        window.contentView = content
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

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
            keys += item.keyEquivalent == "\u{8}" ? "⌫" : item.keyEquivalent.uppercased()
            return [(item.title, keys)]
        }
    }
}
