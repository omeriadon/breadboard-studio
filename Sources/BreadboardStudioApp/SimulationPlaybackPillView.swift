import AppKit
import CircuitCore

/// Floating playback controls shown under the toolbar in Simulate mode.
@MainActor
final class SimulationPlaybackPillView: NSView {
    static let height: CGFloat = 36
    private static let speeds: [Double] = [0.25, 0.5, 0.75, 1, 1.5, 2]

    private let viewModel: StudioViewModel
    private let pauseButton: TransportButton
    private var speedPopUp: ChoicePopUp<Double>!
    private let clock = UI.label("0.00 s", size: 12, weight: .medium, mono: true)
    private var showsPaused: Bool?

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        pauseButton = TransportButton("pause.fill", label: "Pause Simulation (⌥⌘P)", prominent: true) {
            viewModel.togglePause()
        }
        super.init(frame: .zero)

        let step = TransportButton("forward.frame.fill", label: "Step Once (⌥⇧⌘P)") { viewModel.stepOnce() }
        let reset = TransportButton("arrow.counterclockwise", label: "Reset Simulation (⇧⌘K)") { viewModel.resetSimulation() }
        speedPopUp = ChoicePopUp(Self.speeds, selected: viewModel.simulationSpeed, title: { String(format: "%g×", $0) }) {
            viewModel.simulationSpeed = $0
        }
        speedPopUp.controlSize = .small
        speedPopUp.isBordered = false
        speedPopUp.toolTip = "Simulation Speed"
        speedPopUp.setAccessibilityLabel("Simulation Speed")

        let prefix = UI.label("t =", size: 12, weight: .medium, mono: true)
        prefix.textColor = .secondaryLabelColor
        clock.textColor = .labelColor
        clock.alignment = .right
        clock.translatesAutoresizingMaskIntoConstraints = false
        clock.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let time = UI.stack([prefix, clock], spacing: 4)

        let row = UI.stack([pauseButton, divider(), step, reset, divider(), speedPopUp, divider(), time], spacing: 6,
                           insets: NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 14))
        row.setHuggingPriority(.required, for: .horizontal)
        row.heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        UI.pin(StudioTheme.glass(row, radius: min(StudioMetrics.paneRadius, Self.height / 2)), to: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func divider() -> NSView {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = StudioMetrics.hairlineColor
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return line
    }

    func update() {
        let paused = viewModel.isPaused
        if paused != showsPaused {
            showsPaused = paused
            let title = paused ? "Resume" : "Pause"
            pauseButton.setSymbol(paused ? "play.fill" : "pause.fill", description: title)
            pauseButton.toolTip = "\(title) Simulation (⌥⌘P)"
            pauseButton.setAccessibilityLabel("\(title) Simulation")
        }
        speedPopUp.select(viewModel.simulationSpeed)
        clock.stringValue = String(format: "%.2f s", viewModel.snapshot.time)
    }
}

/// A round transport button with a hover wash. The prominent one is filled with the accent.
private final class TransportButton: ActionButton {
    private static let side: CGFloat = 26
    private var isProminent = false
    private var isHovered = false { didSet { applyBackground() } }

    convenience init(_ symbol: String, label: String, prominent: Bool = false, handler: @escaping () -> Void) {
        self.init("", handler: handler)
        isProminent = prominent
        isBordered = false
        imagePosition = .imageOnly
        setButtonType(.momentaryChange)
        setSymbol(symbol, description: label)
        contentTintColor = prominent ? .white : .labelColor
        toolTip = label
        setAccessibilityLabel(label)
        wantsLayer = true
        layer?.cornerRadius = Self.side / 2
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.side).isActive = true
        heightAnchor.constraint(equalToConstant: Self.side).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
        applyBackground()
    }

    func setSymbol(_ symbol: String, description: String) {
        image = StudioTheme.symbol(symbol, size: 12, weight: .medium, description: description)
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func viewDidHide() {
        super.viewDidHide()
        isHovered = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
    }

    private func applyBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = if isProminent {
                isHovered ? StudioTheme.accent.blended(withFraction: 0.18, of: .white) ?? StudioTheme.accent : StudioTheme.accent
            } else {
                isHovered ? .labelColor.withAlphaComponent(0.12) : .clear
            }
            layer?.backgroundColor = color.cgColor
        }
    }
}
