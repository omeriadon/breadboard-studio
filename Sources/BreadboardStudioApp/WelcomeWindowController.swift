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
    private static let iconSize: CGFloat = 160
    /// Space around the icon for its glow.
    private static let glowOutset: CGFloat = 24
    private static let documentIcon = Bundle.main.image(forResource: "BreadboardDocument")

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

        let icon = WelcomeIconView(image: NSApp.applicationIconImage, outset: Self.glowOutset)
        let title = UI.label("Breadboard Studio", size: 28, weight: .bold)
        let version = UI.label("Version 1.0", size: 12.5, color: .secondaryLabelColor)
        for label in [title, version] {
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        let pair = UI.stack([openButton(), newButton()], spacing: 8)
        pair.distribution = .fillEqually
        let rows = UI.column([
            pair,
            row("Starter Templates & Labs", "graduationcap", .templates),
            row("Guided Tour", "sparkles", .tour),
        ], spacing: 8)
        rows.setCustomSpacing(15, after: pair)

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

            icon.topAnchor.constraint(equalTo: left.topAnchor, constant: 36 - Self.glowOutset),
            icon.centerXAnchor.constraint(equalTo: left.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.iconSize + 2 * Self.glowOutset),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),

            title.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 12 - Self.glowOutset),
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

    // MARK: - Buttons

    private func row(_ title: String, _ symbol: String, _ action: WelcomeAction) -> NSView {
        let content = UI.stack([rowIcon(symbol), rowLabel(title), UI.spacer()], spacing: 10)
        return capsule(title, content: content) { [weak self] _ in self?.perform(action) }
    }

    private func openButton() -> NSView {
        let content = UI.stack([rowIcon("folder"), rowLabel("Open…")], spacing: 6)
        return capsule("Open…", content: content, centered: true) { [weak self] _ in self?.perform(.open) }
    }

    private func newButton() -> NSView {
        let chevron = UI.image("chevron.down", size: 9, color: .secondaryLabelColor, weight: .semibold)
        let content = UI.stack([rowIcon("plus"), rowLabel("New"), chevron], spacing: 6)
        return capsule("New", content: content, centered: true) { [weak self] button in
            self?.showNewMenu(below: button)
        }
    }

    private func rowIcon(_ symbol: String) -> NSImageView {
        let icon = UI.image(symbol, size: 15, color: StudioTheme.accent)
        icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return icon
    }

    private func rowLabel(_ title: String) -> NSTextField {
        UI.label(title, size: 13, weight: .medium)
    }

    /// A borderless material capsule with a hover fill.
    private func capsule(_ title: String, content: NSStackView, centered: Bool = false,
                         onClick: @escaping (NSView) -> Void) -> NSView {
        let row = WelcomeRowView()
        row.onClick = { [weak row] in
            if let row { onClick(row) }
        }
        if centered {
            content.setHuggingPriority(.required, for: .horizontal)
            row.addSubview(content)
            NSLayoutConstraint.activate([
                content.centerXAnchor.constraint(equalTo: row.centerXAnchor),
                content.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            ])
        } else {
            UI.pin(content, to: row, insets: NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14))
        }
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

    // MARK: - New Menu

    private func showNewMenu(below button: NSView) {
        let menu = NSMenu()
        for (title, action) in [
            ("Free-Form Circuit", #selector(newFreeForm)),
            ("Breadboard Circuit", #selector(newBreadboard)),
            ("Custom Size Breadboard…", #selector(newCustomBreadboard)),
        ] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 6), in: button)
        // The menu swallows the exit event.
        (button as? HoverRowView)?.isHovered = false
    }

    @objc private func newFreeForm() { perform(.newFreeForm) }

    @objc private func newBreadboard() { perform(.newBreadboard) }

    /// A blank circuit, then the studio's custom board sheet.
    @objc private func newCustomBreadboard() {
        perform(.newFreeForm)
        let studio = NSApp.windows.lazy.compactMap { $0.windowController as? StudioWindowController }.first
        // Still unsaved means the user cancelled the discard prompt.
        guard let viewModel = studio?.activeViewModel, !viewModel.hasUnsavedChanges else { return }
        viewModel.showCustomBreadboardSheet = true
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

    /// The bundled document icon, or Finder's icon when running unbundled.
    private static func recentIcon(for url: URL) -> NSImage {
        let source = documentIcon ?? NSWorkspace.shared.icon(forFile: url.path)
        return NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            source.draw(in: rect)
            return true
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { recents.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let url = recents[row]
        let icon = NSImageView(image: Self.recentIcon(for: url))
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

/// The app icon over a soft glow that follows the appearance: light in Dark Mode, dark in Light.
private final class WelcomeIconView: NSView {
    private let image: NSImage
    private let outset: CGFloat

    init(image: NSImage, outset: CGFloat) {
        self.image = image
        self.outset = outset
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .high
        let glow = NSShadow()
        glow.shadowColor = NSColor.labelColor.withAlphaComponent(0.18)
        glow.shadowBlurRadius = outset
        glow.set()
        image.draw(in: bounds.insetBy(dx: outset, dy: outset))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Draws a capsule button's hover fill.
private final class WelcomeRowView: HoverRowView {
    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}
