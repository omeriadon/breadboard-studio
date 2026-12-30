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
    private let stepLabel = UI.label("", size: 11, weight: .semibold, color: .secondaryLabelColor, digits: true)
    private let titleLabel = UI.label("", size: 15, weight: .bold)
    private let bodyLabel = UI.wrapping("", size: 12)
    private var back: ActionButton!
    private var next: ActionButton!
    private var skip: ActionButton!

    private static let size = NSSize(width: 440, height: 214)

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
            body: "Edit mode is completely still. Press ⌘P to simulate: switches respond, current flows "
                + "and readings update. Pause or single-step at any time.",
            symbol: "play.circle"
        ),
        TourStep(
            title: "Lab Instruments, Analyzer & ERC",
            body: "Use the multimeter, oscilloscope and Circuit Analyzer, and check the diagnostics "
                + "for electrical rules problems.",
            symbol: StudioTheme.oscilloscopeSymbol,
            reveal: { $0.showOscilloscopeDrawer = true }
        ),
        TourStep(
            title: "Command Palette & Shortcuts",
            body: "⌘K searches every part, board, template and action. ⌘/ lists all keyboard shortcuts.",
            symbol: "command"
        ),
    ]

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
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
        show()
        window.setFrameOrigin(NSPoint(x: (parent.frame.midX - Self.size.width / 2).rounded(),
                                      y: parent.frame.minY + 70))
        parent.addChildWindow(window, ordered: .above)
    }

    private func end() {
        guard let window else { return }
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
    }

    private func build() {
        hero.contentTintColor = StudioTheme.accent
        hero.imageScaling = .scaleProportionallyUpOrDown
        hero.translatesAutoresizingMaskIntoConstraints = false
        hero.widthAnchor.constraint(equalToConstant: 46).isActive = true
        hero.heightAnchor.constraint(equalToConstant: 46).isActive = true

        skip = ActionButton("Skip") { [weak self] in self?.end() }
        back = ActionButton("Back") { [weak self] in self?.move(-1) }
        next = ActionButton("Next") { [weak self] in self?.move(1) }
        next.bezelColor = StudioTheme.accent
        bodyLabel.preferredMaxLayoutWidth = 340

        let text = UI.column([stepLabel, titleLabel, bodyLabel], spacing: 5)
        let top = UI.stack([hero, text], spacing: 14, alignment: .top)
        let filler = NSView()
        filler.setContentHuggingPriority(.init(1), for: .vertical)
        let content = FlippedView()
        UI.pin(UI.column([top, filler, UI.stack([skip, UI.spacer(), back, next])], spacing: 10,
                         insets: NSEdgeInsets(top: 16, left: 18, bottom: 14, right: 18)), to: content)

        let glass = StudioTheme.glass(content, radius: 12)
        glass.frame = NSRect(origin: .zero, size: Self.size)
        window?.contentView = glass
    }

    private func move(_ delta: Int) {
        guard steps.indices.contains(index + delta) else { return end() }
        index += delta
        show()
    }

    private func show() {
        let step = steps[index]
        hero.image = StudioTheme.symbol(step.symbol, size: 34, description: step.title)
        stepLabel.stringValue = "\(index + 1) of \(steps.count)"
        titleLabel.stringValue = step.title
        bodyLabel.stringValue = step.body
        back.isEnabled = index > 0
        next.title = index == steps.count - 1 ? "Done" : "Next"
        skip.isHidden = index == steps.count - 1
        step.reveal?(viewModel)
    }
}
