import AppKit
import CircuitCore

/// Floating playback controls shown under the toolbar in Simulate mode.
@MainActor
final class SimulationPlaybackPillView: NSView {
    private static let speeds: [Double] = [0.25, 0.5, 0.75, 1, 1.5, 2]

    private let viewModel: StudioViewModel
    private var pauseButton: ActionButton!
    private var speedPopUp: ChoicePopUp<Double>!
    private let clock = UI.label("t = 0.00 s", size: 12, weight: .medium, mono: true)
    private var showsPaused: Bool?

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)

        pauseButton = ActionButton.icon("pause.fill", label: "Pause Simulation (⇧⌘P)") { viewModel.togglePause() }
        let step = ActionButton.icon("forward.frame.fill", label: "Step Once (⌘])") { viewModel.stepOnce() }
        let reset = ActionButton.icon("arrow.counterclockwise", label: "Reset Simulation (⇧⌘K)") { viewModel.resetSimulation() }
        speedPopUp = ChoicePopUp(Self.speeds, selected: viewModel.simulationSpeed, title: { String(format: "%g×", $0) }) {
            viewModel.simulationSpeed = $0
        }
        speedPopUp.controlSize = .small
        speedPopUp.isBordered = false
        speedPopUp.toolTip = "Simulation Speed"
        speedPopUp.setAccessibilityLabel("Simulation Speed")
        clock.alignment = .right
        clock.translatesAutoresizingMaskIntoConstraints = false
        clock.widthAnchor.constraint(equalToConstant: 92).isActive = true

        let row = UI.stack([pauseButton, step, reset, speedPopUp, clock], spacing: 6,
                           insets: NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 12))
        row.setHuggingPriority(.required, for: .horizontal)
        row.heightAnchor.constraint(equalToConstant: 34).isActive = true
        UI.pin(StudioTheme.glass(row), to: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update() {
        let paused = viewModel.isPaused
        if paused != showsPaused {
            showsPaused = paused
            let title = paused ? "Resume" : "Pause"
            pauseButton.image = StudioTheme.symbol(paused ? "play.fill" : "pause.fill", size: 12, description: title)
            pauseButton.toolTip = "\(title) Simulation (⇧⌘P)"
            pauseButton.setAccessibilityLabel("\(title) Simulation")
        }
        speedPopUp.select(viewModel.simulationSpeed)
        clock.stringValue = String(format: "t = %.2f s", viewModel.snapshot.time)
    }
}
