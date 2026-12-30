import AppKit
import CircuitCore
import Testing
@testable import BreadboardStudioApp

@MainActor @Suite struct SplitViewWindowTests {
    /// Opening the split once recursed through window layout until AppKit threw,
    /// and then opened with the main pane squeezed to its minimum.
    @Test(arguments: CanvasViewMode.allCases)
    func splitViewLaysOutEvenPanes(secondary: CanvasViewMode) async throws {
        let viewModel = StudioViewModel()
        viewModel.showLeftSidebar = false
        viewModel.showRightSidebar = false
        let controller = StudioWindowController(viewModel: viewModel, liveSync: LiveSyncManager(isEnabled: false)) {}
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1200, height: 800))
        let root = try #require(window.contentView)

        viewModel.toggleSplitView()
        viewModel.setSecondaryViewMode(secondary)
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(100))
            root.layoutSubtreeIfNeeded()
        }

        let split = try #require(root.subviews.compactMap { $0 as? CanvasSplitView }.first)
        let widths = split.arrangedSubviews.map(\.frame.width)
        #expect(widths.count == 2)
        #expect(widths.allSatisfy { abs($0 - root.bounds.width / 2) <= 2 })
    }
}
