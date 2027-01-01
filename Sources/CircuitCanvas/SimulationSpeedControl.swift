import CircuitCore
import SwiftUI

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
        Menu {
            Picker("Speed", selection: $speed) {
                ForEach(choices, id: \.self) { Text(SimulationSpeed.label($0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(SimulationSpeed.label(speed))
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .contentTransition(reduceMotion ? .identity : .numericText(value: speed))
                .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: speed)
                .frame(minWidth: minimumSize, minHeight: minimumSize)
                .contentShape(.rect)
        }
        .accessibilityLabel("Simulation Speed")
        .accessibilityValue(SimulationSpeed.label(speed))
        .accessibilityHint("Swipe up or down to change, or open for presets")
        .accessibilityAdjustableAction { direction in
            step(by: direction == .increment ? 20 : -20)
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        #else
        .highPriorityGesture(drag)
        #endif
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
