import AppKit

enum WelcomeAction {
    case newFreeForm, newBreadboard, open, templates, tour
    case openRecent(URL)
}

/// The `⇧⌘1` window: ways to start on the left, recent circuits on the right,
/// over a frosted sheet that lets the desktop blur through.
@MainActor
final class WelcomeWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let perform: (WelcomeAction) -> Void
    private let table = NSTableView()
    private let emptyLabel = UI.label("No Recent Circuits", size: 13, color: .secondaryLabelColor)
    private var recents: [URL] = []

    private static let size = NSSize(width: 760, height: 580)

    init(perform: @escaping (WelcomeAction) -> Void) {
        self.perform = perform
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Breadboard Studio"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.isOpaque = false
        window.backgroundColor = .clear
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        super.init(window: window)
        build()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func showWindow(_ sender: Any?) {
        reload()
        super.showWindow(sender)
    }

    private func reload() {
        recents = RecentDocumentsStore.shared.urls
        table.reloadData()
        emptyLabel.isHidden = !recents.isEmpty
    }

    // MARK: - Layout

    private func build() {
        guard let window else { return }

        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.size))
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        window.contentView = backdrop
        let content: NSView = backdrop

        let frost = BoxView(fill: NSColor.windowBackgroundColor.withAlphaComponent(0.08), radius: 0)
        UI.pin(frost, to: content)

        let glow = GlowView(color: StudioTheme.accent)
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        let title = UI.label("Breadboard Studio", size: 28, weight: .bold)
        let version = UI.label("Version 1.0", size: 12.5, color: .secondaryLabelColor)
        for label in [title, version] {
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        let rows = UI.column([
            row("New Free-Form Circuit", "plus.square", .newFreeForm),
            row("New Breadboard Circuit", "rectangle.grid.3x2", .newBreadboard),
            row("Open Existing Circuit…", "folder", .open),
            row("Templates & Guided Labs…", "graduationcap", .templates),
            row("Take Guided Tour…", "sparkles", .tour),
        ], spacing: 8)

        let left = FlippedView()
        for view in [glow, icon, title, version, rows] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            left.addSubview(view)
        }

        table.addTableColumn(NSTableColumn(identifier: .init("recent")))
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 46
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(openClicked)
        table.setAccessibilityLabel("Recent Circuits")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let panel = BoxView(fill: NSColor.labelColor.withAlphaComponent(0.035), radius: 0)
        let divider = UI.divider()
        for view in [scroll, emptyLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(view)
        }
        for view in [left, panel, divider] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: Self.size.width),
            content.heightAnchor.constraint(equalToConstant: Self.size.height),

            left.topAnchor.constraint(equalTo: content.topAnchor),
            left.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            left.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            left.widthAnchor.constraint(equalToConstant: 440),

            panel.topAnchor.constraint(equalTo: content.topAnchor),
            panel.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            panel.leadingAnchor.constraint(equalTo: left.trailingAnchor),
            panel.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            divider.topAnchor.constraint(equalTo: content.topAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: left.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            icon.topAnchor.constraint(equalTo: left.topAnchor, constant: 44),
            icon.centerXAnchor.constraint(equalTo: left.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 128),
            icon.heightAnchor.constraint(equalToConstant: 128),
            glow.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            glow.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            glow.widthAnchor.constraint(equalToConstant: 250),
            glow.heightAnchor.constraint(equalToConstant: 250),

            title.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 12),
            title.centerXAnchor.constraint(equalTo: left.centerXAnchor),
            version.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            version.centerXAnchor.constraint(equalTo: left.centerXAnchor),

            rows.topAnchor.constraint(equalTo: version.bottomAnchor, constant: 24),
            rows.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 48),
            rows.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -48),

            scroll.topAnchor.constraint(equalTo: panel.topAnchor, constant: 34),
            scroll.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -8),
            scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: panel.centerYAnchor),
        ])
    }

    private func row(_ title: String, _ symbol: String, _ action: WelcomeAction) -> NSView {
        let row = WelcomeRowView()
        row.onClick = { [weak self] in self?.perform(action) }
        let icon = UI.image(symbol, size: 15, color: StudioTheme.accent)
        icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
        UI.pin(UI.stack([icon, UI.label(title, size: 13, weight: .medium), UI.spacer()], spacing: 10), to: row,
               insets: NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12))
        row.setAccessibilityLabel(title)
        let glass = StudioTheme.glass(row, radius: StudioTheme.panelRadius)
        glass.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return glass
    }

    // MARK: - Recents

    /// A single click opens, as in Xcode.
    @objc private func openClicked() {
        let row = table.clickedRow
        guard recents.indices.contains(row) else { return }
        table.deselectAll(nil)
        perform(.openRecent(recents[row]))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { recents.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let url = recents[row]
        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path))
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let name = UI.label(url.deletingPathExtension().lastPathComponent, size: 13, weight: .medium)
        let path = UI.label((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                            size: 11, color: .secondaryLabelColor)
        path.lineBreakMode = .byTruncatingMiddle
        let cell = NSTableCellView()
        cell.toolTip = url.path
        UI.pin(UI.stack([icon, UI.stack([name, path], .vertical, spacing: 1)], spacing: 8), to: cell,
               insets: NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4))
        return cell
    }
}

/// A soft radial halo behind the app icon.
private final class GlowView: NSView {
    private let color: NSColor

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSGradient(colorsAndLocations:
            (color.withAlphaComponent(0.55), 0),
            (color.withAlphaComponent(0.28), 0.45),
            (color.withAlphaComponent(0), 1)
        )?.draw(in: NSBezierPath(ovalIn: bounds), relativeCenterPosition: .zero)
    }
}

private final class WelcomeRowView: HoverRowView {
    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        StudioTheme.accent.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: StudioTheme.panelRadius, yRadius: StudioTheme.panelRadius).fill()
    }
}
