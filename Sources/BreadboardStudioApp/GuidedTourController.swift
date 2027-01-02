import AppKit

private struct TourStep {
    let title: String
    let body: String
    let symbol: String
    var reveal: (@MainActor (StudioViewModel) -> Void)?
}

/// A floating glass panel that walks through the studio, opening the area each step is about.
@MainActor
final class GuidedTourController: NSWindowController {
    private let viewModel: StudioViewModel
    private var index = 0
    private let hero = NSImageView()
    private let stepLabel = UI.label("", size: 11, weight: .semibold, color: .studioSecondary, digits: true)
    private let titleLabel = UI.wrapping("", size: 15, color: .labelColor)
    private let bodyLabel = UI.wrapping("", size: 12)
    private var back: ActionButton!
    private var next: ActionButton!
    private var skip: ActionButton!

    private var column: NSStackView!
    private weak var studio: NSWindow?

    private static let width: CGFloat = 440
    private static let margin: CGFloat = 20
    private static let iconSize: CGFloat = 44
    private static let iconSpacing: CGFloat = 14
    private static let textWidth = width - 2 * margin - iconSize - iconSpacing

    private let steps: [TourStep] = [
        TourStep(
            title: "Free-Form + Multi-Breadboard Canvas",
            body: "Place parts anywhere, or on as many breadboards as you like, and wire between them. "
                + "Circuit → Allow Free-Form Placement turns off-board placement on or off.",
            symbol: StudioTheme.breadboardSymbol
        ),
        TourStep(
            title: "Component Library & Custom Breadboards",
            body: "Click or drag a part from the library. “Custom Breadboard…” builds a board with the "
                + "columns, power rails and terminal strips you choose.",
            symbol: "square.grid.2x2",
            reveal: { $0.showLeftSidebar = true }
        ),
        TourStep(
            title: "Smart Node-Hover Wiring",
            body: "Hover a pin or hole to see its connected net, then click to start a wire. "
                + "V selects, W wires, H pans and R rotates.",
            symbol: "point.topleft.down.curvedto.point.bottomright.up",
            reveal: { $0.tool = .select }
        ),
        TourStep(
            title: "Edit vs. Simulate Mode",
            body: "Edit mode is completely still. Press ⌘P for Simulate mode, then Play: switches respond, "
                + "current flows and readings update. Pause or single-step at any time.",
            symbol: "play.circle"
        ),
        TourStep(
            title: "Lab Instruments, Analyzer & ERC",
            body: "Use the multimeter, oscilloscope, logic analyzer and Circuit Analyzer. Electrical "
                + "rules problems appear as a pill at the top right.",
            symbol: StudioTheme.oscilloscopeSymbol,
            reveal: { $0.showOscilloscopeDrawer = true }
        ),
        TourStep(
            title: "Command Palette & Shortcuts",
            body: "⇧⌘P searches every part, board, template and action. ⌘/ lists all keyboard shortcuts.",
            symbol: "command"
        ),
    ]

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        super.init(window: panel)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Starts from the first step, floating near the bottom of `parent`.
    func start(over parent: NSWindow) {
        guard let window else { return }
        end()
        index = 0
        studio = parent
        show()
        parent.addChildWindow(window, ordered: .above)
    }

    /// Near the bottom of the studio, but above the instruments while they run along it.
    private func place() {
        guard let window, let studio else { return }
        let covered = viewModel.showOscilloscopeDrawer ? StudioWindowController.instrumentsHeight : 0
        window.setFrameOrigin(NSPoint(x: (studio.frame.midX - Self.width / 2).rounded(),
                                      y: studio.frame.minY + 70 + covered))
    }

    private func end() {
        guard let window else { return }
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
    }

    private func build() {
        hero.contentTintColor = StudioTheme.accent
        hero.imageScaling = .scaleProportionallyUpOrDown
        skip = ActionButton("Skip") { [weak self] in self?.end() }
        back = ActionButton("Back") { [weak self] in self?.move(-1) }
        next = ActionButton("Next") { [weak self] in self?.move(1) }
        next.bezelColor = StudioTheme.accent

        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        for label in [titleLabel, bodyLabel] {
            label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.preferredMaxLayoutWidth = Self.textWidth
        }

        let text = UI.column([stepLabel, titleLabel, bodyLabel], spacing: 5)
        let header = NSView()
        for view in [hero, text] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        NSLayoutConstraint.activate([
            hero.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            hero.topAnchor.constraint(equalTo: header.topAnchor),
            hero.widthAnchor.constraint(equalToConstant: Self.iconSize),
            hero.heightAnchor.constraint(equalToConstant: Self.iconSize),
            hero.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor),
            text.leadingAnchor.constraint(equalTo: hero.trailingAnchor, constant: Self.iconSpacing),
            text.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            text.topAnchor.constraint(equalTo: header.topAnchor),
            text.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor),
        ])

        column = UI.column(
            [header, UI.stack([skip, UI.spacer(), back, next])],
            spacing: 14,
            insets: NSEdgeInsets(top: 16, left: Self.margin, bottom: 16, right: Self.margin)
        )
        let content = FlippedView()
        content.addSubview(column)
        // No bottom pin: `fitHeight` sizes the panel to the column.
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: content.topAnchor),
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            column.widthAnchor.constraint(equalToConstant: Self.width),
        ])

        window?.contentView = StudioTheme.glass(content, radius: StudioMetrics.panelRadius)
    }

    /// Resizes the panel to the current step's text, keeping its bottom edge in place.
    private func fitHeight() {
        guard let window else { return }
        column.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: Self.width, height: column.fittingSize.height.rounded(.up)))
    }

    private func move(_ delta: Int) {
        guard steps.indices.contains(index + delta) else { return end() }
        index += delta
        show()
    }

    private func show() {
        let step = steps[index]
        hero.image = StudioTheme.symbol(step.symbol, size: 32, description: step.title)
        stepLabel.stringValue = "\(index + 1) of \(steps.count)"
        titleLabel.stringValue = step.title
        bodyLabel.stringValue = step.body
        back.isEnabled = index > 0
        next.title = index == steps.count - 1 ? "Done" : "Next"
        skip.isHidden = index == steps.count - 1
        fitHeight()
        step.reveal?(viewModel)
        place()
    }
}
