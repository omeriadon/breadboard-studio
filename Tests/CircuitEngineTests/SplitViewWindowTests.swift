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

    @Test func theSecondPaneTearsOffAndDocksBack() async throws {
        let defaults = try #require(UserDefaults(suiteName: "split.\(UUID().uuidString)"))
        let viewModel = StudioViewModel()
        let controller = StudioWindowController(
            viewModel: viewModel, liveSync: LiveSyncManager(isEnabled: false), paneDefaults: defaults
        ) {}
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1200, height: 800))
        let root = try #require(window.contentView)
        func settle() async throws {
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(100))
                root.layoutSubtreeIfNeeded()
            }
        }
        func docked() throws -> Int {
            try #require(root.subviews.compactMap { $0 as? CanvasSplitView }.first).arrangedSubviews.count
        }

        viewModel.toggleSplitView()
        try await settle()
        controller.setSplitFloating(true)
        try await settle()
        #expect(try docked() == 1)
        let torn = try #require(controller.splitWindow?.window)
        #expect(torn.contentView is CanvasPaneView)

        controller.setSplitMinimised(true)
        try await settle()
        #expect(controller.splitWindow == nil)
        controller.setSplitMinimised(false)
        try await settle()
        #expect(controller.splitWindow != nil)

        controller.setSplitFloating(false)
        try await settle()
        #expect(controller.splitWindow == nil)
        #expect(try docked() == 2)

        controller.setSplitFloating(true)
        viewModel.toggleSplitView()
        try await settle()
        #expect(controller.splitWindow == nil)
        #expect(try docked() == 1)
    }
}
