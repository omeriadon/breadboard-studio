import AppKit

/// The split view's second pane in a window of its own.
@MainActor
final class SplitPaneWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    /// Closing the window docks the pane again.
    var onClose: (() -> Void)?
    var onBecomeKey: (() -> Void)?
    var onChange: (() -> Void)?
    var onFrameChange: (() -> Void)?

    init(content: NSView, frame: NSRect) {
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "Split View"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 420, height: 320)
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = [.width, .height]
        window.contentView = content
        window.setFrame(frame, display: false)
        window.delegate = self
    }

    var isVisible: Bool {
        window.isVisible && window.occlusionState.contains(.visible)
    }

    func setShown(_ shown: Bool) {
        if !shown {
            window.orderOut(nil)
        } else if !window.isVisible {
            window.orderFront(nil)
        }
    }

    /// Lets go of the pane and takes the window away.
    func close() {
        window.delegate = nil
        window.contentView = NSView()
        window.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onClose?()
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        onBecomeKey?()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        onChange?()
    }

    func windowDidMove(_ notification: Notification) {
        onFrameChange?()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        onFrameChange?()
    }
}
