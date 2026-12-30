import AppKit
import Haze
// Only for `UnitPoint`, which Haze's gradient mask is described in.
import SwiftUI

/// A progressive blur under the toolbar, fading out downwards. Clicks pass straight through.
final class ToolbarHazeView: NSView {
    private let haze = HazeEffectView(
        maskProvider: LinearGradientMaskProvider(startPoint: .top, endPoint: .bottom, startOpacity: 1, endOpacity: 0),
        variableBlur: VariableBlurEngine(maxBlurRadius: 14)
    )

    override init(frame: NSRect) {
        super.init(frame: frame)
        haze.autoresizingMask = [.width, .height]
        haze.frame = bounds
        addSubview(haze)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
