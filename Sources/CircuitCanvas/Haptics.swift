import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Something the app can make the hand feel.
public enum HapticEvent: CaseIterable, Sendable {
    /// A dragged or arrow-moved part crossed to the next grid square.
    case gridStep
    /// A moving part's pin came level with another part's pin.
    case align
    /// A wire being drawn reached a pin or hole.
    case snapPin
    /// A wire was completed.
    case connect
    case delete
    /// A value or the zoom ran into the end of its range.
    case limit
    /// The simulation speed moved one step while scrolling.
    case valueTick
    case rotate
    case place
    /// Any other confirmed action.
    case tap

    /// The shortest gap between two of the same event, so a fast drag never buzzes.
    var minimumInterval: TimeInterval {
        switch self {
        case .gridStep, .valueTick: 0.04
        case .align: 0.1
        case .limit: 0.5
        default: 0.08
        }
    }
}

/// The one place the app asks for haptic feedback.
@MainActor
public enum Haptics {
    private static var lastPlayed: [HapticEvent: TimeInterval] = [:]
    private static var lastAny: TimeInterval = 0

    public static func play(_ event: HapticEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastPlayed[event], now - last < event.minimumInterval { return }
        // A passing tick never piles onto something that has just been felt.
        if event == .gridStep || event == .valueTick, now - lastAny < 0.03 { return }
        lastPlayed[event] = now
        lastAny = now
        #if os(macOS)
        playOnTrackpad(event)
        #elseif os(iOS)
        playOnDevice(event)
        #endif
    }

    #if os(macOS)
    private static func playOnTrackpad(_ event: HapticEvent) {
        #if PRIVATE_HAPTICS
        if TrackpadActuator.shared.play(event) { return }
        #endif
        let pattern: NSHapticFeedbackManager.FeedbackPattern = switch event {
        case .gridStep, .valueTick, .align: .alignment
        case .snapPin, .rotate, .limit: .levelChange
        case .connect, .delete, .place, .tap: .generic
        }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
    #elseif os(iOS)
    private static func playOnDevice(_ event: HapticEvent) {
        switch event {
        case .gridStep, .valueTick:
            UISelectionFeedbackGenerator().selectionChanged()
        case .align, .snapPin, .rotate:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .connect, .place, .tap:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .limit:
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        case .delete:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }
    #endif
}
