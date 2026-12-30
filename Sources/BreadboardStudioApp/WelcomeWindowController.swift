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
    private static let buttonHeight: CGFloat = 40
    private static let xcodeBlue = NSColor(srgbRed: 0, green: 0.478, blue: 1, alpha: 1)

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
        for view in [icon, title, version, rows] as [NSView] {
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
        let icon = UI.image(symbol, size: 15, color: Self.xcodeBlue)
        icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
        UI.pin(UI.stack([icon, UI.label(title, size: 13, weight: .medium), UI.spacer()], spacing: 10), to: row,
               insets: NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14))
        row.setAccessibilityLabel(title)

        let capsule = NSVisualEffectView()
        capsule.material = .menu
        capsule.blendingMode = .withinWindow
        capsule.state = .active
        capsule.maskImage = Self.capsuleMask(height: Self.buttonHeight)
        UI.pin(row, to: capsule)
        capsule.heightAnchor.constraint(equalToConstant: Self.buttonHeight).isActive = true
        return capsule
    }

    /// A stretchable capsule: fixed round ends, flexible middle.
    private static func capsuleMask(height: CGFloat) -> NSImage {
        let radius = height / 2
        let image = NSImage(size: NSSize(width: height + 1, height: height), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: 0, left: radius, bottom: 0, right: radius)
        image.resizingMode = .stretch
        return image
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

/// Draws a capsule button's hover fill and hairline border.
private final class WelcomeRowView: HoverRowView {
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let capsule = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        if isHovered {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            capsule.fill()
        }
        NSColor.separatorColor.setStroke()
        capsule.lineWidth = 0.5
        capsule.stroke()
    }
}
