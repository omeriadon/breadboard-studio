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
                          UI.label(keys, size: StudioMetrics.bodySize, color: .secondaryLabelColor, mono: true)])
            }
        }
        for top in menu.items {
            guard let submenu = top.submenu else { continue }
            add(submenu.title, shortcuts(in: submenu))
        }

        let content = FlippedView()
        UI.pin(UI.scroll(UI.column(views, spacing: StudioMetrics.spaceSM, insets: StudioMetrics.sheetInsets)),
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
            switch item.keyEquivalent {
            case "\u{8}": keys += "⌫"
            case "\t", "\u{19}": keys += "⇥"
            default: keys += item.keyEquivalent.uppercased()
            }
            return [(item.title, keys)]
        }
    }
}
