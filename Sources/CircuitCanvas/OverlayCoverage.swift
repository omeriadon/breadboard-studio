#if os(macOS)
import AppKit

extension NSView {
    /// Whether a panel floating above this view is over `windowPoint`.
    ///
    /// The canvas runs underneath the sidebars and bars. Tracking areas report the pointer to it
    /// regardless, and glass lets scrolls on its empty areas fall through, so the canvas asks.
    public func isCovered(atWindowPoint windowPoint: NSPoint) -> Bool {
        var view: NSView = self
        while let parent = view.superview {
            let point = parent.convert(windowPoint, from: nil)
            let above = parent.subviews.drop { $0 !== view }.dropFirst()
            let covered = above.contains { sibling in
                guard !sibling.isHidden, sibling.alphaValue > 0, sibling.frame.contains(point) else { return false }
                if sibling.hitTest(point) != nil { return true }
                if #available(macOS 26.0, *), sibling is NSGlassEffectView { return true }
                return sibling is NSVisualEffectView
            }
            if covered { return true }
            view = parent
        }
        return false
    }
}
#endif
