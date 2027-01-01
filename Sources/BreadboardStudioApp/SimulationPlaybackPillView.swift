import AppKit
import CircuitCanvas
import SwiftUI
import CircuitCore

/// Floating playback controls shown under the toolbar in Simulate mode.
@MainActor
final class SimulationPlaybackPillView: NSView {
    static let height: CGFloat = 36
    private let viewModel: StudioViewModel
    private let pauseButton: TransportButton
    private let speedControl: SpeedScrollView
    private let clock = UI.label("0.00 s", size: 12, weight: .medium, mono: true)
    private var showsPaused: Bool?

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        pauseButton = TransportButton("play.fill", label: "Play Simulation (⌥⌘P)", prominent: true) {
            viewModel.togglePause()
        }
        speedControl = SpeedScrollView(viewModel: viewModel)
        super.init(frame: .zero)

        let step = TransportButton("forward.frame.fill", label: "Step Once (⌥⇧⌘P)") { viewModel.stepOnce() }
        let reset = TransportButton("arrow.counterclockwise", label: "Reset Simulation (⇧⌘K)") { viewModel.resetSimulation() }
        let prefix = UI.label("t =", size: 12, weight: .medium, mono: true)
        prefix.textColor = .secondaryLabelColor
        clock.textColor = .labelColor
        clock.alignment = .right
        clock.translatesAutoresizingMaskIntoConstraints = false
        clock.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let time = UI.stack([prefix, clock], spacing: 4)

        let row = UI.stack([pauseButton, divider(), step, reset, divider(), speedControl, divider(), time], spacing: 6,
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
            let title = paused ? "Play" : "Pause"
            pauseButton.setSymbol(paused ? "play.fill" : "pause.fill", description: title)
            pauseButton.toolTip = "\(title) Simulation (⌥⌘P)"
            pauseButton.setAccessibilityLabel("\(title) Simulation")
        }
        clock.stringValue = String(format: "%.2f s", viewModel.snapshot.time)
    }
}

/// The speed control, which a mouse wheel or two fingers move smoothly between presets.
private final class SpeedScrollView: NSHostingView<SpeedControlHost> {
    private let viewModel: StudioViewModel
    private let scroller = SpeedScroller()

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(rootView: SpeedControlHost(viewModel: viewModel))
        toolTip = "Simulation Speed: click for presets, scroll to change"
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 58).isActive = true
    }

    required init(rootView: SpeedControlHost) { fatalError("init(rootView:) is not used") }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func scrollWheel(with event: NSEvent) {
        // Follow the fingers, whichever way scrolling is set to move content.
        var points = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        // A notched wheel reports lines; coasting after a swipe counts for less.
        if !event.hasPreciseScrollingDeltas { points *= 10 }
        if !event.momentumPhase.isEmpty { points *= 0.35 }
        guard points != 0 else { return }
        let next = scroller.scroll(
            points: points,
            from: viewModel.simulationSpeed,
            hapticsEnabled: viewModel.settings.hapticFeedback
        )
        if next != viewModel.simulationSpeed { viewModel.simulationSpeed = next }
    }
}

private struct SpeedControlHost: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        SimulationSpeedControl(
            speed: $viewModel.simulationSpeed,
            hapticsEnabled: viewModel.settings.hapticFeedback,
            minimumSize: 26
        )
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
