import AppKit

/// Escape closes the window, as it does the stock About panel.
private final class AboutWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

/// Minimal About window displaying the app icon, name, version, GitHub link, credits and copyright.
@MainActor
final class AboutWindowController: NSWindowController {
    private static let width: CGFloat = 340
    private static let repository = "https://github.com/omeriadon/breadboard-studio"

    init() {
        let window = AboutWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 280),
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
        icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 96).isActive = true

        let title = UI.label("Breadboard Studio", size: 22, weight: .bold)
        let versionLabel = UI.label(versionText, size: 11, weight: .medium, color: .secondaryLabelColor, digits: true)
        versionLabel.isSelectable = true

        let github = ActionButton("GitHub", symbol: "arrow.up.forward.square") {
            if let url = URL(string: Self.repository) { NSWorkspace.shared.open(url) }
        }

        let credits = UI.label("Built with Luminare, Haze & SF Giant", size: 10.5, color: .secondaryLabelColor)
        let copyright = UI.label("© 2026 Adon Omeri", size: 10.5, color: .tertiaryLabelColor)

        let stack = UI.stack(
            [icon, title, versionLabel, github, credits, copyright],
            .vertical,
            spacing: 10,
            alignment: .centerX,
            insets: NSEdgeInsets(top: 30, left: 24, bottom: 20, right: 24)
        )
        stack.setCustomSpacing(6, after: title)
        stack.setCustomSpacing(16, after: versionLabel)
        stack.setCustomSpacing(16, after: github)
        stack.setCustomSpacing(8, after: credits)
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        return stack
    }
}
