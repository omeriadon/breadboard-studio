import AppKit
import CircuitCore
import Testing
@testable import BreadboardStudioApp

@MainActor
@Suite struct SpeedScrollTests {
    private func wheel(_ lines: Int32) throws -> NSEvent {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0
        ))
        return try #require(NSEvent(cgEvent: event))
    }

    /// A scroll anywhere over the control reaches it, whichever view inside it is hit.
    @Test func scrollingOverTheControlChangesTheSpeed() throws {
        let viewModel = StudioViewModel()
        viewModel.simulationSpeed = 1
        let control = SpeedScrollView(viewModel: viewModel)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.titled], backing: .buffered, defer: false
        )
        let content = try #require(window.contentView)
        content.addSubview(control)
        NSLayoutConstraint.activate([
            control.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            control.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            control.heightAnchor.constraint(equalToConstant: 30),
        ])
        content.layoutSubtreeIfNeeded()

        let centre = NSPoint(x: control.frame.midX, y: control.frame.midY)
        let target = try #require(content.hitTest(centre))
        #expect(target === control || target.isDescendant(of: control))

        target.scrollWheel(with: try wheel(40))
        let faster = viewModel.simulationSpeed
        #expect(faster > 1 && faster < 1.5, "one small scroll lands between presets, got \(faster)")

        target.scrollWheel(with: try wheel(-40))
        #expect(viewModel.simulationSpeed < faster)
    }
}
