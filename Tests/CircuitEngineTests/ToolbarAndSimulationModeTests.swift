import AppKit
import CircuitCore
import Testing
@testable import BreadboardStudioApp

@MainActor
@Suite struct ToolbarAndSimulationModeTests {
    private func circuit() -> CircuitDocument {
        TemplateLibrary.all[0].build()
    }

    @Test func enteringSimulateWaitsForPlay() async throws {
        let viewModel = StudioViewModel()
        viewModel.replaceDocument(circuit(), url: nil)
        viewModel.setSimulating(true)
        #expect(viewModel.isSimulating && viewModel.isPaused)
        try await Task.sleep(for: .milliseconds(150))
        #expect(viewModel.snapshot.time == 0)

        viewModel.togglePause()
        #expect(!viewModel.isPaused)
        for _ in 0..<200 where viewModel.snapshot.time == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(viewModel.snapshot.time > 0)

        // Reset while paused goes back to the start and stays there.
        viewModel.togglePause()
        viewModel.resetSimulation()
        #expect(viewModel.snapshot.time == 0)
    }

    @Test func steppingFromEditRunsOneStepAndStaysPaused() {
        let viewModel = StudioViewModel()
        viewModel.replaceDocument(circuit(), url: nil)
        viewModel.stepOnce()
        #expect(viewModel.isSimulating && viewModel.isPaused)
        #expect(viewModel.snapshot.time > 0)
    }

    @Test func pcbViewReturnsToEditAndSimulateLeavesIt() {
        let viewModel = StudioViewModel()
        viewModel.replaceDocument(circuit(), url: nil)
        viewModel.setSimulating(true)
        viewModel.setViewMode(.pcb)
        #expect(!viewModel.isSimulating && viewModel.viewMode == .pcb)

        viewModel.setSimulating(true)
        #expect(viewModel.viewMode != .pcb)

        viewModel.setSecondaryViewMode(.pcb)
        #expect(!viewModel.isSimulating)
    }

    @Test func zoomReadoutsHaveNoLeadingZero() {
        #expect(StudioToolbarController.zoomText(75) == "75%")
        #expect(StudioToolbarController.zoomText(100) == "100%")
        #expect(StudioToolbarController.zoomText(1250) == "1250%")
    }

    @Test func toolbarIsCustomisableWithExtras() {
        let toolbar = StudioToolbarController(viewModel: StudioViewModel())
        #expect(toolbar.toolbar.allowsUserCustomization && toolbar.toolbar.autosavesConfiguration)
        let defaults = toolbar.toolbarDefaultItemIdentifiers(toolbar.toolbar)
        let allowed = toolbar.toolbarAllowedItemIdentifiers(toolbar.toolbar)
        #expect(!defaults.map(\.rawValue).contains("palette"))
        #expect(Set(allowed).count == allowed.count)
        #expect(allowed.count > Set(defaults).count)
        for identifier in allowed where ![.space, .flexibleSpace].contains(identifier) {
            let item = toolbar.toolbar(toolbar.toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: false)
            #expect(item?.paletteLabel.isEmpty == false, "\(identifier.rawValue)")
        }
    }

    /// Every shortcut in the menu bar belongs to one command.
    @Test func menuShortcutsDoNotClash() {
        var seen: [String: String] = [:]
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { walk(submenu); continue }
                guard !item.keyEquivalent.isEmpty else { continue }
                let key = "\(item.keyEquivalentModifierMask.rawValue)|\(item.keyEquivalent)"
                #expect(seen[key] == nil, "\(item.title) clashes with \(seen[key] ?? "")")
                seen[key] = item.title
            }
        }
        walk(AppDelegate().makeMainMenu())
        #expect(seen.values.contains("New Circuit"))
    }
}
