import AppKit
import Luminare

/// Marks the windows that get `WindowCorners.radius` corners.
protocol ConcentricCornerWindow: NSWindow {}

extension LuminareCustomCornerRadiusWindow: ConcentricCornerWindow {}

/// Corners concentric with the traffic lights.
///
/// A window's `_cornerRadius` override alone no longer changes its shape: `NSThemeFrame`
/// computes its own. Its two private radius getters are replaced, for marked windows only.
/// Each is left alone if missing or if its signature differs.
@MainActor
enum WindowCorners {
    nonisolated static let radius: CGFloat = 26

    private static var isInstalled = false

    /// Call before creating a marked window.
    static func install() {
        guard !isInstalled, let themeFrame = NSClassFromString("NSThemeFrame") else { return }
        isInstalled = true
        replace("_cornerRadius", in: themeFrame)
        replace("_getCachedDefaultWindowCornerRadius", in: themeFrame)
    }

    private typealias Getter = @convention(c) (AnyObject, Selector) -> CGFloat

    private static func replace(_ name: String, in themeFrame: AnyClass) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(themeFrame, selector),
              let encoding = method_getTypeEncoding(method),
              String(cString: encoding) == "d16@0:8" else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let block: @convention(block) (NSView) -> CGFloat = { frame in
            let system = original(frame, selector)
            return MainActor.assumeIsolated {
                // Zero means square corners, as in full screen.
                frame.window is any ConcentricCornerWindow && system > 0 ? radius : system
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}
