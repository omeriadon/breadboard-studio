import CircuitCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Carries a scroll across many small events and ticks once for each value it passes.
@MainActor
public final class SpeedScroller {
    private var current: SimulationSpeed?

    public init() {}

    /// The speed after `points` of scrolling from `speed`; positive points are faster.
    public func scroll(points: Double, from speed: Double, hapticsEnabled: Bool) -> Double {
        // A preset or a loaded setting moves the speed without scrolling, so start again from it.
        var next = current.flatMap { $0.value == speed ? $0 : nil } ?? SimulationSpeed(speed)
        let result = next.scroll(points: points)
        current = next
        if hapticsEnabled {
            if result.reachedLimit {
                Haptics.play(.limit)
            } else if result.changed {
                Haptics.play(.valueTick)
            }
        }
        return next.value
    }
}

/// The simulation speed in the transport bar. A click opens the presets; scrolling or dragging
/// up and down moves smoothly between them.
public struct SimulationSpeedControl: View {
    public static let presets: [Double] = [0.25, 0.5, 0.75, 1, 1.5, 2]

    @Binding private var speed: Double
    private let hapticsEnabled: Bool
    private let minimumSize: CGFloat

    @State private var scroller = SpeedScroller()
    @State private var dragged: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(speed: Binding<Double>, hapticsEnabled: Bool, minimumSize: CGFloat) {
        _speed = speed
        self.hapticsEnabled = hapticsEnabled
        self.minimumSize = minimumSize
    }

    public var body: some View {
        control
            .accessibilityLabel("Simulation Speed")
            .accessibilityValue(SimulationSpeed.label(speed))
            .accessibilityHint("Adjust up or down, or open for presets")
            .accessibilityAdjustableAction { direction in
                step(by: direction == .increment ? 20 : -20)
            }
            .onKeyPress(.upArrow) {
                step(by: 20)
                return .handled
            }
            .onKeyPress(.downArrow) {
                step(by: -20)
                return .handled
            }
    }

    // A Mac `Menu` hands its label to AppKit, which redraws it without any transition. A plain
    // button keeps the number in SwiftUI, so it rolls, and shows the same native menu itself.
    #if os(macOS)
    private var control: some View {
        Button {
            showPresets()
        } label: {
            value
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func showPresets() {
        let menu = NSMenu()
        var selected: NSMenuItem?
        for choice in choices {
            let item = PresetMenuItem(title: SimulationSpeed.label(choice)) {
                speed = choice
            }
            if choice == speed {
                item.state = .on
                selected = item
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: selected, at: NSEvent.mouseLocation, in: nil)
    }
    #else
    private var control: some View {
        Menu {
            Picker("Speed", selection: $speed) {
                ForEach(choices, id: \.self) { choice in
                    Text(SimulationSpeed.label(choice)).tag(choice)
                }
            }
            .pickerStyle(.inline)
        } label: {
            value
        }
        .highPriorityGesture(drag)
    }
    #endif

    private var value: some View {
        Text(SimulationSpeed.label(speed))
            .font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(.primary)
            .contentTransition(reduceMotion ? .identity : .numericText(value: speed))
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: speed)
            .frame(minWidth: minimumSize, minHeight: minimumSize)
            .contentShape(.rect)
    }

    private var choices: [Double] {
        Self.presets.contains(speed) ? Self.presets : (Self.presets + [speed]).sorted()
    }

    /// Positive points make the simulation faster.
    private func step(by points: Double) {
        let next = scroller.scroll(points: points, from: speed, hapticsEnabled: hapticsEnabled)
        if next != speed { speed = next }
    }

    #if !os(macOS)
    private var drag: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                step(by: dragged - value.translation.height)
                dragged = value.translation.height
            }
            .onEnded { _ in dragged = 0 }
    }
    #endif
}

#if os(macOS)
/// A menu item that runs a closure when chosen.
private final class PresetMenuItem: NSMenuItem {
    private let choose: () -> Void

    init(title: String, choose: @escaping () -> Void) {
        self.choose = choose
        super.init(title: title, action: #selector(chosen), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func chosen() {
        choose()
    }
}
#endif
