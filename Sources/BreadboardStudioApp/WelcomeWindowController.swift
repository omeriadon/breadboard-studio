import AppKit

enum WelcomeAction {
    case newFreeForm, newBreadboard, open, templates
    case openRecent(URL)
}

/// The `⇧⌘1` window: ways to start on the left, recent circuits on the right.
@MainActor
final class WelcomeWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private static let showsKey = "showWelcomeOnLaunch"

    static var showsOnLaunch: Bool {
        UserDefaults.standard.object(forKey: showsKey) as? Bool ?? true
    }

    private let perform: (WelcomeAction) -> Void
    private let table = NSTableView()
    private let emptyLabel = UI.label("No Recent Circuits", size: 13, color: .secondaryLabelColor)
    private var recents: [URL] = []

    init(perform: @escaping (WelcomeAction) -> Void) {
        self.perform = perform
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 460),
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
        guard let content = window?.contentView else { return }

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 96).isActive = true

        let title = UI.label("Breadboard Studio", size: 26, weight: .bold)
        let version = UI.label("Version 1.0", size: 12.5, color: .secondaryLabelColor)
        for label in [title, version] {
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let header = UI.stack([icon, title, version], .vertical, spacing: 6, alignment: .centerX)

        let rows = UI.column([
            row("Create New Free-Form Circuit…", "plus.square", .newFreeForm),
            row("Create New Breadboard Circuit…", "rectangle.grid.3x2", .newBreadboard),
            row("Open Existing Circuit…", "folder", .open),
            row("Starter Templates & Guided Labs…", "graduationcap", .templates),
        ], spacing: 4)

        let checkbox = ActionCheckbox("Show this window when Breadboard Studio launches", isOn: Self.showsOnLaunch) {
            UserDefaults.standard.set($0, forKey: Self.showsKey)
        }
        checkbox.controlSize = .small
        checkbox.font = .systemFont(ofSize: 11)

        let left = FlippedView()
        for view in [header, rows, checkbox] as [NSView] {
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

        let panel = NSVisualEffectView()
        panel.material = .sidebar
        panel.blendingMode = .behindWindow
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
            content.widthAnchor.constraint(equalToConstant: 740),
            content.heightAnchor.constraint(equalToConstant: 460),

            left.topAnchor.constraint(equalTo: content.topAnchor),
            left.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            left.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            left.widthAnchor.constraint(equalToConstant: 430),

            panel.topAnchor.constraint(equalTo: content.topAnchor),
            panel.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            panel.leadingAnchor.constraint(equalTo: left.trailingAnchor),
            panel.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            divider.topAnchor.constraint(equalTo: content.topAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: left.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            header.topAnchor.constraint(equalTo: left.topAnchor, constant: 42),
            header.centerXAnchor.constraint(equalTo: left.centerXAnchor),

            rows.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 24),
            rows.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 40),
            rows.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -40),

            checkbox.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 18),
            checkbox.bottomAnchor.constraint(equalTo: left.bottomAnchor, constant: -14),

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
        let icon = UI.image(symbol, size: 15, color: .systemBlue)
        icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
        UI.pin(UI.stack([icon, UI.label(title, size: 13, weight: .medium), UI.spacer()], spacing: 10), to: row,
               insets: NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10))
        row.heightAnchor.constraint(equalToConstant: 36).isActive = true
        row.setAccessibilityLabel(title)
        return row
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

private final class WelcomeRowView: HoverRowView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(isHovered ? 0.1 : 0.045).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: StudioTheme.cardRadius, yRadius: StudioTheme.cardRadius).fill()
    }
}
