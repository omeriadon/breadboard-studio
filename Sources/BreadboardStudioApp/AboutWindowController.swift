import AppKit
import CircuitCore

/// Escape closes the window, as it does the stock About panel.
private final class AboutWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

/// The About window: a translucent card with the icon, version, highlights and links.
@MainActor
final class AboutWindowController: NSWindowController {
    private static let width: CGFloat = 420
    private static let repository = "https://github.com/omeriadon/breadboard-studio"

    init() {
        let window = AboutWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 440),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "About Breadboard Studio"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)

        let background = NSVisualEffectView()
        background.material = .underWindowBackground
        background.blendingMode = .behindWindow
        background.state = .followsWindowActiveState

        let content = makeContent()
        UI.pin(content, to: background)
        window.contentView = background
        window.setContentSize(NSSize(width: Self.width, height: content.fittingSize.height))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Content

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
    }

    private var build: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    private var versionText: String {
        build.map { "Version \(version) (Build \($0))" } ?? "\(version) Build"
    }

    private func makeContent() -> NSStackView {
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityLabel("Breadboard Studio icon")
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 108).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 108).isActive = true

        let title = UI.label("Breadboard Studio", size: 26, weight: .bold)

        let tagline = UI.wrapping(
            "Modular Circuit Design & Real-Time SPICE-Grade Simulation for macOS",
            size: 12.5
        )
        tagline.alignment = .center
        tagline.translatesAutoresizingMaskIntoConstraints = false
        tagline.widthAnchor.constraint(equalToConstant: 300).isActive = true

        let github = ActionButton("GitHub Repository", symbol: "arrow.up.forward.square") {
            if let url = URL(string: Self.repository) { NSWorkspace.shared.open(url) }
        }
        let copy = ActionButton("Copy Version Info", symbol: "doc.on.doc") {}
        copy.handler = { [weak self, weak copy] in self?.copyVersionInfo(confirmingOn: copy) }
        // Holds the width when the title changes to "Copied".
        copy.widthAnchor.constraint(greaterThanOrEqualToConstant: copy.intrinsicContentSize.width).isActive = true
        let buttons = NSStackView(views: [github, copy])
        buttons.spacing = 10
        // Hug the buttons so the pair centres instead of stretching from the leading edge.
        buttons.setHuggingPriority(.required, for: .horizontal)

        let footer = UI.label(
            "© 2026 Adon Omeri · Built with Luminare, Haze and SF Giant",
            size: 10.5,
            color: .tertiaryLabelColor
        )

        let pill = makePill(versionText)
        let highlights = makeHighlights()
        let stack = UI.stack(
            [icon, title, pill, tagline, highlights, buttons, footer],
            .vertical,
            spacing: 10,
            alignment: .centerX,
            insets: NSEdgeInsets(top: 34, left: 24, bottom: 18, right: 24)
        )
        stack.setCustomSpacing(6, after: title)
        stack.setCustomSpacing(12, after: pill)
        stack.setCustomSpacing(18, after: tagline)
        stack.setCustomSpacing(18, after: highlights)
        stack.setCustomSpacing(18, after: buttons)
        UI.fill(highlights, in: stack)
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        return stack
    }

    private func makePill(_ text: String) -> NSView {
        let label = UI.label(text, size: 11, weight: .medium, color: .secondaryLabelColor, digits: true)
        label.isSelectable = true
        return box(label, radius: 10, insets: NSEdgeInsets(top: 3, left: 10, bottom: 3, right: 10))
    }

    private func makeHighlights() -> NSView {
        let items = [
            ("\(ComponentCatalog.shared.allDescriptors.count)", "Built-in Components"),
            ("Live", "MNA Solver"),
            ("MCP", "Server"),
        ]
        let columns = items.map { value, caption in
            UI.stack(
                [UI.label(value, size: 17, weight: .semibold, digits: true),
                 UI.label(caption, size: 10.5, color: .secondaryLabelColor)],
                .vertical,
                spacing: 1,
                alignment: .centerX
            )
        }
        let row = NSStackView(views: columns)
        row.distribution = .fillEqually
        return box(row, radius: 10, insets: NSEdgeInsets(top: 10, left: 8, bottom: 10, right: 8))
    }

    /// A faint rounded fill behind `view`. `NSBox` resolves its colours again when the appearance changes.
    private func box(_ view: NSView, radius: CGFloat, insets: NSEdgeInsets) -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = radius
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = .quaternarySystemFill
        box.contentViewMargins = .zero
        let holder = NSView()
        UI.pin(view, to: holder, insets: insets)
        box.contentView = holder
        return box
    }

    // MARK: - Actions

    private func copyVersionInfo(confirmingOn button: NSButton?) {
        let info = "Breadboard Studio \(versionText)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info, forType: .string)
        button?.title = "Copied"
        Task { [weak button] in
            try? await Task.sleep(for: .seconds(1.5))
            button?.title = "Copy Version Info"
        }
    }
}
