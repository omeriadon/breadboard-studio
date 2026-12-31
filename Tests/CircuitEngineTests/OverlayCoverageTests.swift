import AppKit
import Testing
@testable import CircuitCanvas

@MainActor
@Suite("Panels over the canvas")
struct OverlayCoverageTests {
    @Test func thePointerUnderAPanelDoesNotReachTheCanvas() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = root
        let pane = NSView(frame: root.bounds)
        let canvas = NSView(frame: root.bounds)
        pane.addSubview(canvas)
        root.addSubview(pane)
        let sidebar = NSView(frame: NSRect(x: 300, y: 0, width: 100, height: 300))
        let status = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        root.addSubview(sidebar)
        root.addSubview(status)

        #expect(canvas.isCovered(atWindowPoint: NSPoint(x: 350, y: 150)))
        #expect(canvas.isCovered(atWindowPoint: NSPoint(x: 100, y: 10)))
        #expect(!canvas.isCovered(atWindowPoint: NSPoint(x: 100, y: 150)))
        sidebar.isHidden = true
        #expect(!canvas.isCovered(atWindowPoint: NSPoint(x: 350, y: 150)))
    }
}
