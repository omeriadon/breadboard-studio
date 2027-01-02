import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine
import Foundation
import XCTest
@testable import BreadboardStudioApp
@testable import CircuitSync

/// Takes a picture of every screen of the Mac app, light and dark, for a visual review.
///
/// Run with `SCREEN_DIR=<folder> swift test --filter MacScreenTour`. Lines starting
/// `SCREEN_TOUR MISSED` name screens that could not be shown. Menus come last: see `MenuCamera`.
@MainActor
final class MacScreenTourTests: XCTestCase {
    // XCTest rather than Swift Testing: AppKit's waits for events leave stops queued on the
    // run loop, which end a Swift Testing run but only wake XCTest's waiter.
    // Numbered so that the menus run last.

    func test01StartWindowsLight() async throws {
        try await startWindows(look: .light)
    }

    func test01StartWindowsDark() async throws {
        try await startWindows(look: .dark)
    }

    func test02SettingsPagesLight() async throws {
        try await settingsPages(look: .light)
    }

    func test02SettingsPagesDark() async throws {
        try await settingsPages(look: .dark)
    }

    func test03StudioViewsLight() async throws {
        try await studioViews(look: .light)
    }

    func test03StudioViewsDark() async throws {
        try await studioViews(look: .dark)
    }

    func test04SidebarsLight() async throws {
        try await sidebars(look: .light)
    }

    func test04SidebarsDark() async throws {
        try await sidebars(look: .dark)
    }

    func test05SimulationLight() async throws {
        try await simulation(look: .light)
    }

    func test05SimulationDark() async throws {
        try await simulation(look: .dark)
    }

    func test06AnalyzerLight() async throws {
        try await analyzer(look: .light)
    }

    func test06AnalyzerDark() async throws {
        try await analyzer(look: .dark)
    }

    func test07BoardLayoutLight() async throws {
        try await boardLayout(look: .light)
    }

    func test07BoardLayoutDark() async throws {
        try await boardLayout(look: .dark)
    }

    func test08SheetsLight() async throws {
        try await sheets(look: .light)
    }

    func test08SheetsDark() async throws {
        try await sheets(look: .dark)
    }

    func test09PopoversLight() async throws {
        try await popovers(look: .light)
    }

    func test09PopoversDark() async throws {
        try await popovers(look: .dark)
    }

    func test10OverlaysLight() async throws {
        try await overlays(look: .light)
    }

    func test10OverlaysDark() async throws {
        try await overlays(look: .dark)
    }

    func test11BoardPreviewLight() async throws {
        try await boardPreview(look: .light)
    }

    func test11BoardPreviewDark() async throws {
        try await boardPreview(look: .dark)
    }

    func test12MenusLight() async throws {
        try await menus(look: .light)
    }

    func test12MenusDark() async throws {
        try await menus(look: .dark)
    }

    /// Runs part of the tour. Single screens may be missed, but not all of them.
    private func tour(_ look: TourLook, _ visit: @MainActor (ScreenTour) async throws -> Void) async throws {
        try XCTSkipIf(screenTourDirectory == nil, "the screen tour runs only on request")
        let tour = try ScreenTour(look)
        do {
            try await visit(tour)
        } catch {
            ScreenTour.missed("mac-\(look.rawValue), the rest of this group", "\(error)")
        }
        tour.finish()
        XCTAssertGreaterThan(tour.savedCount, 0, "No pictures were taken")
    }

    /// One screen in a studio window of its own.
    private func studioScreen(
        _ tour: ScreenTour, _ number: Int, _ name: String,
        circuit: CircuitDocument, size: NSSize = TourStudio.regularSize,
        _ prepare: @MainActor (TourStudio) async throws -> [NSWindow]
    ) async {
        var opened: TourStudio?
        do {
            let studio = try TourStudio(tour, circuit)
            opened = studio
            await studio.open(tour, size: size)
            await tour.screen(number, name) { try await prepare(studio) }
        } catch {
            ScreenTour.missed("mac-\(tour.look.rawValue)-\(number)-\(name)", "\(error)")
        }
        opened?.close()
        await tour.settle(0.2)
    }

    // MARK: - 01–09 Start, About and shortcuts

    private func startWindows(look: TourLook) async throws {
        try await tour(look) { tour in
            UserDefaults.standard.removeObject(forKey: "recentCircuitPaths")
            let empty = WelcomeWindowController { _ in }
            await tour.screen(1, "welcome") {
                guard let window = empty.window else { throw TourMiss("no window") }
                empty.showWindow(nil)
                await tour.show(window)
                return [window]
            }
            empty.close()

            let folder = try ScreenTour.temporaryFolder()
            let names = [
                "Blinker", "Bench Supply 5 V", "Motor Driver with Current Sensing and Over-Temperature Cut-Off",
                "RC Filter", "Shift Register Chaser", "Thermometer", "Traffic Lights", "Audio Amplifier",
                "Door Chime", "Light Meter", "Night Light", "Metronome",
            ]
            let paths = try names.map { name in
                let file = folder.appendingPathComponent("\(name).breadboard")
                try Data("{}".utf8).write(to: file)
                return file.path
            }
            UserDefaults.standard.set(paths, forKey: "recentCircuitPaths")
            let recents = WelcomeWindowController { _ in }
            await tour.screen(2, "welcome-recent-circuits") {
                guard let window = recents.window else { throw TourMiss("no window") }
                recents.showWindow(nil)
                await tour.show(window)
                return [window]
            }
            recents.close()

            let about = AboutWindowController()
            await tour.screen(3, "about") {
                guard let window = about.window else { throw TourMiss("no window") }
                await tour.show(window)
                return [window]
            }
            about.close()

            // The list is read from the menu bar, which only the delegate can build.
            let delegate = AppDelegate()
            let shortcuts = KeyboardShortcutsWindowController(menu: delegate.makeMainMenu())
            if let window = shortcuts.window {
                await tour.show(window)
                await tour.pages(4, "keyboard-shortcuts", of: [window], in: window.contentView)
            }
            shortcuts.close()
        }
    }

    // MARK: - 10–24 Settings

    private func settingsPages(look: TourLook) async throws {
        try await tour(look) { tour in
            let settings = try tour.makeSettings()
            let controller = SettingsWindowController(settings: settings)
            guard let window = controller.window else { throw TourMiss("no settings window") }

            @MainActor func open(_ tab: SettingsTab, query: String = "", size: NSSize = SettingsWindowController.defaultSize) async {
                window.contentView = tourSettingsView(LuminareSettingsView(settings: settings, tab: tab, query: query))
                await tour.show(window, size: size)
                // Previews and the search for installed assistants finish a little later.
                await tour.settle(tab == .ai ? 2 : 0.6)
            }

            for (index, tab) in SettingsTab.allCases.enumerated() {
                await open(tab)
                await tour.pages(10 + index, "settings-\(tab.rawValue.lowercased())", of: [window], in: window.contentView)
            }
            await open(.general, query: "wire")
            await tour.pages(20, "settings-search", of: [window], in: window.contentView, limit: 2)
            await open(.general, query: "zzzz")
            await tour.screen(21, "settings-search-nothing-found") { [window] }
            await open(.appearance, size: SettingsWindowController.minimumSize)
            await tour.screen(22, "settings-smallest-window") { [window] }
            controller.close()
        }
    }

    // MARK: - 25–49 The studio window

    private func studioViews(look: TourLook) async throws {
        try await tour(look) { tour in
            await studioScreen(tour, 25, "studio-empty", circuit: CircuitDocument(id: UUID())) { [$0.window] }
            await studioScreen(tour, 26, "studio-blank-breadboard", circuit: try TourCircuits.template("blank_breadboard")) {
                [$0.window]
            }
            await studioScreen(tour, 27, "studio-breadboard", circuit: try TourCircuits.labelled()) { [$0.window] }
            await studioScreen(tour, 28, "studio-schematic", circuit: try TourCircuits.template("shift_register_clock")) {
                $0.viewModel.setViewMode(.schematic)
                await tour.settle()
                $0.viewModel.zoomToFit()
                return [$0.window]
            }
            await studioScreen(tour, 29, "studio-pcb", circuit: try TourCircuits.template("ne555_blinker_pcb")) {
                $0.viewModel.setViewMode(.pcb)
                await tour.settle()
                $0.viewModel.zoomToFit()
                return [$0.window]
            }
            await studioScreen(tour, 30, "studio-sidebars-hidden", circuit: try TourCircuits.labelled()) {
                $0.viewModel.showLeftSidebar = false
                $0.viewModel.showRightSidebar = false
                await tour.settle()
                $0.viewModel.zoomToFit()
                return [$0.window]
            }

            // The smallest size the window allows, in each view and at its fullest.
            let smallest = NSSize(width: 1100, height: 700)
            for (index, mode) in CanvasViewMode.allCases.enumerated() {
                let circuit = try TourCircuits.template("ne555_blinker_pcb")
                await studioScreen(tour, 31 + index, "studio-smallest-\(mode.rawValue)", circuit: circuit, size: smallest) {
                    $0.viewModel.setViewMode(mode)
                    await tour.settle()
                    $0.viewModel.zoomToFit()
                    return [$0.window]
                }
            }
            let crowded = try TourCircuits.template("rc_charging")
            await studioScreen(tour, 34, "studio-smallest-everything-open", circuit: crowded, size: smallest) {
                $0.viewModel.toggleSplitView()
                $0.viewModel.showOscilloscopeDrawer = true
                $0.viewModel.setMultimeterVisible(true)
                await $0.simulate(tour)
                return [$0.window]
            }

            // Split view, docked, minimised and in a window of its own.
            let board = try TourCircuits.template("ne555_blinker_pcb")
            await studioScreen(tour, 35, "split-breadboard-schematic", circuit: board) {
                $0.viewModel.toggleSplitView()
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 36, "split-schematic-pcb-part-selected", circuit: board) {
                $0.viewModel.setViewMode(.schematic)
                $0.viewModel.toggleSplitView()
                $0.viewModel.setSecondaryViewMode(.pcb)
                try $0.selectComponent { _ in true }
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 37, "split-minimised", circuit: board) {
                $0.viewModel.toggleSplitView()
                await tour.settle()
                $0.controller.setSplitMinimised(true)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 38, "split-own-window", circuit: board) {
                $0.viewModel.toggleSplitView()
                await tour.settle()
                $0.controller.setSplitFloating(true)
                await tour.settle()
                guard let torn = $0.controller.splitWindow?.window else { throw TourMiss("the split has no window") }
                torn.orderFrontRegardless()
                return [torn]
            }

            await tabs(tour)

            for (index, preset) in CanvasThemePreset.allCases.enumerated() {
                let name = "canvas-theme-" + preset.rawValue.replacingOccurrences(of: "_", with: "-")
                await studioScreen(tour, 41 + index, name, circuit: try TourCircuits.template("breadboard_led")) {
                    $0.settings.themePreset = preset
                    await tour.settle()
                    return [$0.window]
                }
            }
        }
    }

    private func tabs(_ tour: ScreenTour) async {
        do {
            let first = try TourStudio(tour, try TourCircuits.template("breadboard_led"))
            await first.open(tour)
            let model = StudioViewModel(
                settings: try tour.makeSettings(), document: try TourCircuits.template("voltage_divider")
            )
            let second = first.controller.windows.newTab(for: model, beside: first.controller)
            model.setSimulating(true, announce: false)
            model.hasUnsavedChanges = true
            await tour.settle(1)
            await tour.screen(39, "studio-tabs") {
                guard let window = second.window else { throw TourMiss("the tab has no window") }
                return [window]
            }
            model.setSimulating(false, announce: false)
            second.window?.close()
            first.close()
            await tour.settle(0.2)
        } catch {
            ScreenTour.missed("mac-\(tour.look.rawValue)-39-studio-tabs", "\(error)")
        }
    }

    // MARK: - 50–69 Sidebars

    private func sidebars(look: TourLook) async throws {
        try await tour(look) { tour in
            @MainActor func search(_ text: String, in studio: TourStudio) async throws -> [NSWindow] {
                studio.controller.focusComponentSearch()
                guard let library = studio.root.tourViews(ComponentLibraryPanelView.self).first,
                      let field = library.tourViews(NSSearchField.self).first else {
                    throw TourMiss("no search field")
                }
                field.stringValue = text
                library.update()
                await tour.settle()
                return [studio.window]
            }
            let circuit = try TourCircuits.labelled()
            await studioScreen(tour, 50, "library-search", circuit: circuit) { try await search("led", in: $0) }
            await studioScreen(tour, 51, "library-nothing-found", circuit: circuit) { try await search("zzzz", in: $0) }

            await studioScreen(tour, 52, "saved-parts-none", circuit: circuit) {
                $0.controller.showLibraryPage(.saved)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 53, "saved-parts", circuit: circuit) {
                let document = $0.viewModel.document
                for part in document.components {
                    let title = document.descriptor(for: part.typeID)?.displayName ?? part.typeID
                    $0.viewModel.savedParts.add(SavedPart(name: "\(title) for the front panel", component: part, in: document))
                }
                $0.controller.showLibraryPage(.saved)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 54, "saved-parts-naming", circuit: circuit) {
                try $0.selectComponent { $0.typeID == "resistor" }
                guard let id = $0.viewModel.selection.componentIDs.first else { throw TourMiss("nothing selected") }
                $0.viewModel.savePart(componentID: id)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 55, "outline", circuit: circuit) {
                $0.controller.showLibraryPage(.outline)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 56, "outline-empty", circuit: CircuitDocument(id: UUID())) {
                $0.controller.showLibraryPage(.outline)
                await tour.settle()
                return [$0.window]
            }

            await inspector(tour, 57, "inspector-resistor", circuit) { document in
                CanvasSelection(componentIDs: Set(document.components.filter { $0.typeID == "resistor" }.prefix(1).map(\.id)))
            }
            await inspector(tour, 58, "inspector-microcontroller", circuit) { document in
                CanvasSelection(componentIDs: Set(document.components.filter { $0.typeID == "raspberry_pi_4" }.map(\.id)))
            }
            await inspector(tour, 59, "inspector-breadboard", circuit) { document in
                CanvasSelection(breadboardIDs: Set(document.breadboards.prefix(1).map(\.id)))
            }
            await inspector(tour, 60, "inspector-wire", circuit) { document in
                CanvasSelection(wireIDs: Set(document.wires.prefix(1).map(\.id)))
            }
            await inspector(tour, 61, "inspector-label", circuit) { document in
                CanvasSelection(labelIDs: Set(document.labels.prefix(1).map(\.id)))
            }
            await inspector(tour, 62, "inspector-net-label", circuit) { document in
                CanvasSelection(netLabelIDs: Set(document.netLabels.prefix(1).map(\.id)))
            }
            await inspector(tour, 63, "inspector-several-parts", circuit) { document in
                CanvasSelection(componentIDs: Set(document.components.map(\.id)), wireIDs: Set(document.wires.map(\.id)))
            }

            await studioScreen(tour, 64, "bill-of-materials", circuit: circuit) {
                $0.controller.showInspectorPage(.billOfMaterials)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 65, "bill-of-materials-empty", circuit: CircuitDocument(id: UUID())) {
                $0.controller.showInspectorPage(.billOfMaterials)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 66, "assistant-empty", circuit: circuit) {
                $0.controller.showInspectorPage(.assistant)
                // Looking for the assistant's program decides whether the setup note shows.
                await tour.settle(1.5)
                return [$0.window]
            }
            await assistantChat(tour, circuit)

            await studioScreen(tour, 68, "sidebars-narrowest", circuit: circuit) {
                $0.settings.leftSidebarWidth = StudioSettings.leftWidthRange.lowerBound
                $0.settings.rightSidebarWidth = StudioSettings.rightWidthRange.lowerBound
                try $0.selectComponent { $0.typeID == "raspberry_pi_4" }
                await tour.settle()
                return [$0.window]
            }
        }
    }

    private func inspector(
        _ tour: ScreenTour, _ number: Int, _ name: String, _ circuit: CircuitDocument,
        selecting: (CircuitDocument) -> CanvasSelection
    ) async {
        do {
            let selection = selecting(circuit)
            guard !selection.isEmpty else { throw TourMiss("the circuit has nothing to select") }
            let studio = try TourStudio(tour, circuit)
            await studio.open(tour)
            studio.viewModel.selection = selection
            await tour.settle()
            let panel = studio.root.tourViews(InspectorPanelView.self).first
            await tour.pages(number, name, of: [studio.window], in: panel, limit: 4)
            studio.close()
            await tour.settle(0.2)
        } catch {
            ScreenTour.missed("mac-\(tour.look.rawValue)-\(number)-\(name)", "\(error)")
        }
    }

    /// A conversation with every kind of content, shown without being saved or sent anywhere.
    private func assistantChat(_ tour: ScreenTour, _ circuit: CircuitDocument) async {
        do {
            let studio = try TourStudio(tour, circuit)
            await studio.open(tour)
            studio.controller.showInspectorPage(.assistant)
            await tour.settle(1)
            guard let panel = studio.root.tourViews(AIPanelView.self).first else { throw TourMiss("no assistant panel") }
            panel.show(chat: Self.sampleChat)
            await tour.settle()
            await tour.pages(67, "assistant-chat", of: [studio.window], in: panel, limit: 4)
            studio.close()
            await tour.settle(0.2)
        } catch {
            ScreenTour.missed("mac-\(tour.look.rawValue)-67-assistant-chat", "\(error)")
        }
    }

    private static var sampleChat: AIChat {
        var report = AICircuitActionReport()
        report.componentsAdded = 2
        report.wiresAdded = 3
        report.errors = ["No part called “resistr”"]
        let answer = """
        ## Why the LED is dim

        The **220 Ω** resistor sets the current. At 3.3 V it works out as:

        ```
        I = (3.3 - 2.0) / 220 = 5.9 mA
        ```

        | Resistor | Current |
        | --- | --- |
        | 220 Ω | 5.9 mA |
        | 100 Ω | 13 mA |

        1. Swap `R1` for 100 Ω.
        2. Check the GPIO pin stays under 16 mA.
        """
        let parts: [AIPart] = [
            .tool(AIToolCall(id: "1", name: "get_circuit_state", input: "{}", result: "{\"components\": 7}", state: .done)),
            .text(answer),
            .tool(AIToolCall(id: "2", name: "update_component", input: "{\"label\": \"R1\"}", result: "No such part", state: .failed)),
        ]
        var chat = AIChat()
        chat.title = "Why is the red LED so dim"
        chat.documentTitle = "Raspberry Pi GPIO LEDs"
        chat.messages = [
            AIMessage(role: .user, text: "Why is the red LED so dim, and what should I change to make it brighter?"),
            AIMessage(role: .assistant, text: answer, parts: parts, applied: report),
            AIMessage(role: .user, text: "Do it."),
            AIMessage(role: .assistant, text: "Changing the resistor now.", note: "Stopped"),
        ]
        chat.attachments = [
            AIAttachment(filename: "datasheet for the red LED.pdf", byteCount: 1_240_000, content: .binary),
            AIAttachment(filename: "notes.txt", byteCount: 812, content: .text("Use 5 mm LEDs.")),
        ]
        return chat
    }

    // MARK: - 70–89 Simulation and instruments

    private func simulation(look: TourLook) async throws {
        try await tour(look) { tour in
            let charging = try TourCircuits.template("rc_charging")
            let divider = try TourCircuits.template("voltage_divider")
            let digital = try TourCircuits.template("shift_register_clock")

            await studioScreen(tour, 70, "simulate-ready", circuit: charging) {
                $0.viewModel.setSimulating(true, announce: false)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 71, "simulate-running", circuit: try TourCircuits.labelled()) {
                await $0.simulate(tour)
                return [$0.window]
            }
            await studioScreen(tour, 72, "simulate-schematic", circuit: charging) {
                $0.viewModel.setViewMode(.schematic)
                await $0.simulate(tour)
                $0.viewModel.zoomToFit()
                return [$0.window]
            }
            await studioScreen(tour, 73, "simulate-tuning-slider", circuit: divider) {
                await $0.simulate(tour)
                try $0.selectComponent { $0.typeID == "potentiometer" }
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 74, "simulate-burnt-part", circuit: TourCircuits.faulty()) {
                await $0.simulate(tour, seconds: 2)
                try $0.selectComponent { $0.typeID == "led_red" }
                await tour.settle()
                return [$0.window]
            }

            await studioScreen(tour, 75, "oscilloscope-nothing-probed", circuit: divider) {
                $0.viewModel.showOscilloscopeDrawer = true
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 76, "oscilloscope", circuit: charging) {
                try await Self.scope($0, tour)
                return [$0.window]
            }
            await studioScreen(tour, 77, "oscilloscope-trigger-and-cursors", circuit: charging) {
                try await Self.scope($0, tour)
                let pane = $0.controller.instrumentsPane.body
                try pane.tourPick("↗")
                pane.tourViews(ActionButton.self).first { $0.title == "Cursors" }?.state = .on
                try pane.tourPress("Cursors")
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 78, "logic-analyzer", circuit: digital) {
                $0.viewModel.showOscilloscopeDrawer = true
                $0.viewModel.drawerTab = .logicAnalyzer
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 79, "logic-analyzer-captured", circuit: digital) {
                $0.viewModel.showOscilloscopeDrawer = true
                $0.viewModel.drawerTab = .logicAnalyzer
                await tour.settle()
                try $0.controller.instrumentsPane.body.tourPress("Capture")
                await tour.settle(4)
                return [$0.window]
            }
            await studioScreen(tour, 80, "logic-analyzer-no-signals", circuit: CircuitDocument(id: UUID())) {
                $0.viewModel.showOscilloscopeDrawer = true
                $0.viewModel.drawerTab = .logicAnalyzer
                await tour.settle()
                return [$0.window]
            }

            await studioScreen(tour, 81, "multimeter-not-placed", circuit: divider) {
                $0.viewModel.setMultimeterVisible(true)
                await tour.settle()
                return [$0.window]
            }
            for (index, mode) in MeterMode.allCases.enumerated() {
                let name = "multimeter-\(mode)".lowercased()
                await studioScreen(tour, 82 + index, name, circuit: divider) {
                    Self.meter($0)
                    await $0.simulate(tour)
                    try $0.controller.meterPane.body.tourPick(mode.rawValue)
                    await tour.settle()
                    return [$0.window]
                }
            }
            await studioScreen(tour, 85, "panes-minimised", circuit: charging) {
                $0.viewModel.showOscilloscopeDrawer = true
                $0.viewModel.showCircuitAnalyzerPane = true
                $0.viewModel.setMultimeterVisible(true)
                await tour.settle()
                for pane in [$0.controller.instrumentsPane, $0.controller.meterPane, $0.controller.analyzerPane] {
                    pane.setMinimised(true)
                }
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 86, "oscilloscope-own-window", circuit: charging) {
                try await Self.scope($0, tour)
                return [try await Self.tearOff($0.controller.instrumentsPane, tour)]
            }
            await studioScreen(tour, 87, "multimeter-own-window", circuit: divider) {
                Self.meter($0)
                await $0.simulate(tour)
                return [try await Self.tearOff($0.controller.meterPane, tour)]
            }
        }
    }

    /// Runs the circuit with the current and power of a resistor on the scope.
    private static func scope(_ studio: TourStudio, _ tour: ScreenTour) async throws {
        guard let part = studio.viewModel.document.components.first(where: { $0.typeID == "resistor" }) else {
            throw TourMiss("the circuit has no resistor")
        }
        studio.viewModel.showOscilloscopeDrawer = true
        studio.viewModel.drawerTab = .oscilloscope
        studio.viewModel.addProbeChannel(.current(componentID: part.id))
        studio.viewModel.addProbeChannel(.power(componentID: part.id))
        await studio.simulate(tour, seconds: 2)
    }

    /// Puts both leads across the potentiometer's output.
    private static func meter(_ studio: TourStudio) {
        studio.viewModel.setMultimeterVisible(true)
        guard let part = studio.viewModel.document.components.first(where: { $0.typeID == "potentiometer" }) else { return }
        studio.viewModel.placeProbe(isRed: true, at: .componentPin(componentID: part.id, pinID: "wiper"))
        studio.viewModel.placeProbe(isRed: false, at: .componentPin(componentID: part.id, pinID: "b"))
    }

    private static func tearOff(_ pane: DockablePane, _ tour: ScreenTour) async throws -> NSWindow {
        pane.setFloating(true)
        await tour.settle()
        guard let window = pane.floatingWindow else { throw TourMiss("the pane has no window") }
        window.orderFrontRegardless()
        return window
    }

    // MARK: - 90–99 Circuit Analyzer

    private func analyzer(look: TourLook) async throws {
        try await tour(look) { tour in
            let pages: [(tab: String, circuit: String, run: String)] = [
                ("DC Sweep", "voltage_divider", "Run Sweep"),
                ("AC Bode", "rc_low_pass", "Run Bode"),
                ("Truth Table", "npn_transistor_switch", "Generate Truth Table"),
                ("FFT", "rc_low_pass", "Run FFT"),
                ("Parametric", "rc_low_pass", "Run Sweep"),
                ("Monte Carlo", "voltage_divider", "Run Monte Carlo"),
                ("Logic Analyzer", "shift_register_clock", "Capture"),
            ]
            for (index, page) in pages.enumerated() {
                let name = "analyzer-" + page.tab.lowercased().replacingOccurrences(of: " ", with: "-")
                let circuit = try TourCircuits.template(page.circuit)
                await studioScreen(tour, 90 + index, name, circuit: circuit) { studio in
                    studio.viewModel.showCircuitAnalyzerPane = true
                    await tour.settle()
                    let pane = studio.controller.analyzerPane.body
                    try pane.tourPick(page.tab)
                    await tour.settle()
                    await tour.screen(90 + index, "\(name)-before-running") { [studio.window] }
                    try pane.tourPress(page.run)
                    await tour.settle(3)
                    return [studio.window]
                }
            }
            await studioScreen(tour, 97, "analyzer-empty-circuit", circuit: CircuitDocument(id: UUID())) {
                $0.viewModel.showCircuitAnalyzerPane = true
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 98, "analyzer-own-window", circuit: try TourCircuits.template("rc_low_pass")) {
                $0.viewModel.showCircuitAnalyzerPane = true
                await tour.settle()
                let window = try await Self.tearOff($0.controller.analyzerPane, tour)
                try $0.controller.analyzerPane.body.tourPick("AC Bode")
                try $0.controller.analyzerPane.body.tourPress("Run Bode")
                await tour.settle(2)
                return [window]
            }
        }
    }

    // MARK: - 100–109 Board layout

    private func boardLayout(look: TourLook) async throws {
        try await tour(look) { tour in
            let circuit = try TourCircuits.template("regulated_5v_supply")
            await studioScreen(tour, 100, "pcb-new-board", circuit: circuit) {
                $0.viewModel.setViewMode(.pcb)
                await tour.settle()
                $0.viewModel.zoomToFit()
                return [$0.window]
            }
            await studioScreen(tour, 101, "pcb-updated-from-circuit", circuit: circuit) {
                // Opening the board syncs it, so the circuit has to change after that.
                $0.viewModel.setViewMode(.pcb)
                $0.viewModel.setViewMode(.breadboard)
                $0.viewModel.addComponent(typeID: "resistor")
                $0.viewModel.addComponent(typeID: "led_red")
                $0.viewModel.updateBoardFromCircuit()
                await tour.settle()
                guard $0.viewModel.pcbPanel != nil else { throw TourMiss("the update changed nothing") }
                return [$0.window]
            }
            await studioScreen(tour, 102, "pcb-problems", circuit: circuit) {
                $0.viewModel.checkBoard()
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 103, "pcb-auto-routed", circuit: circuit) { studio in
                studio.viewModel.setViewMode(.pcb)
                await tour.settle()
                studio.viewModel.zoomToFit()
                studio.viewModel.toggleAutoRoute()
                await tour.screen(103, "pcb-auto-routing") { [studio.window] }
                guard await tour.wait(upTo: 30, for: { !studio.viewModel.isAutoRouting }) else {
                    throw TourMiss("routing took over 30 seconds")
                }
                await tour.settle()
                return [studio.window]
            }
            let finished = try TourCircuits.template("ne555_blinker_pcb")
            await studioScreen(tour, 104, "pcb-check-finished-board", circuit: finished) {
                $0.viewModel.checkBoard()
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 105, "pcb-bottom-layer-part-selected", circuit: finished) {
                $0.viewModel.setViewMode(.pcb)
                $0.viewModel.pcbRouteLayer = .backCopper
                try $0.selectComponent { _ in true }
                await tour.settle()
                $0.viewModel.zoomToFit()
                return [$0.window]
            }
            await studioScreen(tour, 106, "pcb-split-smallest", circuit: finished, size: NSSize(width: 1100, height: 700)) {
                $0.viewModel.setViewMode(.pcb)
                $0.viewModel.toggleSplitView()
                $0.viewModel.checkBoard()
                await tour.settle()
                return [$0.window]
            }
        }
    }

    // MARK: - 110–129 Sheets

    private func sheets(look: TourLook) async throws {
        try await tour(look) { tour in
            let circuit = try TourCircuits.template("voltage_divider")
            for (number, name, tab) in [(110, "templates", "Templates"), (111, "guided-labs", "Guided Labs")] {
                do {
                    let studio = try TourStudio(tour, circuit)
                    defer { studio.close() }
                    await studio.open(tour)
                    studio.viewModel.showTemplatesSheet = true
                    let sheet = try await tour.sheet(of: studio.window)
                    try sheet.contentView?.tourPick(tab)
                    await tour.settle()
                    await tour.pages(number, name, of: [studio.window, sheet], in: sheet.contentView)
                } catch {
                    ScreenTour.missed("mac-\(look.rawValue)-\(number)-\(name)", "\(error)")
                }
                await tour.settle(0.3)
            }
            await studioScreen(tour, 112, "package-as-custom-ic", circuit: circuit) {
                $0.viewModel.selectAllComponents()
                $0.viewModel.showCreateICSheet = true
                return [$0.window, try await tour.sheet(of: $0.window)]
            }
            await studioScreen(tour, 113, "custom-breadboard", circuit: circuit) {
                $0.viewModel.showCustomBreadboardSheet = true
                return [$0.window, try await tour.sheet(of: $0.window)]
            }
            await studioScreen(tour, 114, "part-designer-pins", circuit: circuit) {
                PartDesignerSheetController.present(viewModel: $0.viewModel)
                return [$0.window, try await tour.sheet(of: $0.window)]
            }
            await studioScreen(tour, 115, "part-designer-properties", circuit: circuit) {
                PartDesignerSheetController.present(viewModel: $0.viewModel)
                let sheet = try await tour.sheet(of: $0.window)
                try sheet.contentView?.tourPick("Properties")
                await tour.settle()
                return [$0.window, sheet]
            }
            await studioScreen(tour, 116, "testbench", circuit: circuit) {
                TestbenchSheetController.present(viewModel: $0.viewModel)
                return [$0.window, try await tour.sheet(of: $0.window)]
            }
            await studioScreen(tour, 117, "check-lab-work", circuit: circuit) {
                guard let lab = CircuitLabs.lab(id: "voltage_divider") else { throw TourMiss("no such lab") }
                $0.viewModel.hasUnsavedChanges = false
                $0.viewModel.startLab(lab)
                LabCheckSheetController.present(viewModel: $0.viewModel)
                let sheet = try await tour.sheet(of: $0.window)
                await tour.settle(1.5)
                return [$0.window, sheet]
            }
            await studioScreen(tour, 118, "lab-started", circuit: circuit) {
                guard let lab = CircuitLabs.lab(id: "voltage_divider") else { throw TourMiss("no such lab") }
                $0.viewModel.hasUnsavedChanges = false
                $0.viewModel.startLab(lab)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 119, "live-share-stopped-alert", circuit: circuit) {
                $0.controller.offerRevert(to: $0.viewModel.document)
                return [$0.window, try await tour.sheet(of: $0.window)]
            }
        }
    }

    // MARK: - 120–129 Popovers

    private func popovers(look: TourLook) async throws {
        try await tour(look) { tour in
            let circuit = try TourCircuits.template("voltage_divider")
            await studioScreen(tour, 120, "popover-rename-document", circuit: circuit) {
                $0.controller.showDocumentPopover()
                return [$0.window, try await tour.popover()]
            }
            await studioScreen(tour, 121, "popover-live-share-off", circuit: circuit) {
                $0.controller.showLiveShare()
                return [$0.window, try await tour.popover()]
            }
            await liveShare(tour, circuit)
            await studioScreen(tour, 123, "popover-circuit-problems", circuit: TourCircuits.faulty()) {
                await $0.simulate(tour)
                $0.viewModel.onShowDiagnostics?()
                return [$0.window, try await tour.popover()]
            }
            await studioScreen(tour, 124, "popover-edit-value", circuit: circuit) {
                try $0.selectComponent { $0.typeID == "potentiometer" }
                await tour.settle()
                $0.viewModel.requestInlineValueEdit()
                return [$0.window, try await tour.popover()]
            }
            await studioScreen(tour, 125, "popover-power-port", circuit: circuit) {
                $0.viewModel.requestPowerPort()
                return [$0.window, try await tour.popover()]
            }
            await studioScreen(tour, 126, "popover-scale-and-units", circuit: circuit) {
                try $0.root.tourPress("Scale and Units")
                return [$0.window, try await tour.popover()]
            }
            await studioScreen(tour, 127, "popover-scope-statistics", circuit: try TourCircuits.template("rc_charging")) {
                try await Self.scope($0, tour)
                try $0.controller.instrumentsPane.body.tourPress("Stats")
                return [$0.window, try await tour.popover()]
            }
            await chatList(tour, circuit)
        }
    }

    /// Live Share on, with another device connected over an in-memory link.
    private func liveShare(_ tour: ScreenTour, _ circuit: CircuitDocument) async {
        let hub = Loopback()
        func manager(named name: String) -> LiveSyncManager {
            LiveSyncManager(isEnabled: true) { document in
                var configuration = SyncSessionConfiguration()
                configuration.debounceInterval = 0
                configuration.usesTimers = false
                return DocumentSyncSession(
                    document: document,
                    transport: hub.make(),
                    identity: StaticAccountTokenProvider(token: Data(repeating: 7, count: SyncAuth.tokenLength)),
                    deviceName: name,
                    configuration: configuration
                )
            }
        }
        var shared = circuit
        shared.id = UUID()
        let other = manager(named: "Workshop iPad Pro 13-inch")
        do {
            let studio = try TourStudio(tour, shared, liveSync: manager(named: "This Mac"))
            let remote = StudioViewModel(settings: try tour.makeSettings(), document: shared)
            other.attach(remote)
            hub.pump()
            await studio.open(tour)
            hub.pump()
            await tour.screen(122, "popover-live-share-connected") {
                studio.controller.showLiveShare()
                return [studio.window, try await tour.popover()]
            }
            studio.close()
            other.detach(remote)
            await tour.settle(0.2)
        } catch {
            ScreenTour.missed("mac-\(tour.look.rawValue)-122-popover-live-share-connected", "\(error)")
        }
        other.stopAll()
    }

    /// The assistant's saved chats, from a folder of the tour's own.
    private func chatList(_ tour: ScreenTour, _ circuit: CircuitDocument) async {
        await studioScreen(tour, 128, "popover-saved-chats", circuit: circuit) { studio in
            let store = AIChatStore(folder: try ScreenTour.temporaryFolder())
            let current = store.save(Self.sampleChat)
            for title in ["Add a low-pass filter", "What does this transistor do in the circuit", "Tidy the wiring"] {
                var chat = Self.sampleChat
                chat.title = title
                store.save(chat)
            }
            studio.controller.showInspectorPage(.assistant)
            await tour.settle(1)
            guard let panel = studio.root.tourViews(AIPanelView.self).first,
                  let button = panel.tourViews(ActionButton.self).first(where: { $0.toolTip == "Recent chats" }) else {
                throw TourMiss("no chat button")
            }
            let popover = NSPopover()
            popover.contentViewController = AIChatListController(store: store, current: current.id) { _ in }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            return [studio.window, try await tour.popover()]
        }
    }

    // MARK: - 130–149 Overlays and the guided tour

    private func overlays(look: TourLook) async throws {
        try await tour(look) { tour in
            let circuit = try TourCircuits.labelled()
            await studioScreen(tour, 130, "command-palette", circuit: circuit) {
                $0.viewModel.toggleCommandPalette()
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 131, "command-palette-add-part", circuit: circuit) {
                $0.viewModel.openAddComponentPalette()
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 132, "command-palette-nothing-found", circuit: circuit) {
                $0.viewModel.toggleCommandPalette()
                await tour.settle()
                guard let palette = $0.root.tourViews(CommandPalettePanelView.self).first,
                      let field = palette.tourViews(NSTextField.self).first(where: \.isEditable) else {
                    throw TourMiss("no palette field")
                }
                field.stringValue = "zzzz"
                palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 133, "shortcut-cheat-sheet", circuit: circuit) {
                $0.viewModel.showCheatSheet = true
                await tour.settle()
                return [$0.window]
            }
            let smallest = NSSize(width: 1100, height: 700)
            await studioScreen(tour, 134, "shortcut-cheat-sheet-smallest", circuit: circuit, size: smallest) {
                $0.viewModel.showCheatSheet = true
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 135, "message", circuit: circuit) {
                Self.showMessage($0)
                await tour.settle()
                return [$0.window]
            }
            await studioScreen(tour, 136, "message-while-simulating", circuit: TourCircuits.faulty()) {
                await $0.simulate(tour)
                Self.showMessage($0)
                await tour.settle()
                return [$0.window]
            }

            let studio = try TourStudio(tour, circuit)
            await studio.open(tour)
            let guide = GuidedTourController(viewModel: studio.viewModel)
            guide.start(over: studio.window)
            for step in 1...6 {
                await tour.screen(139 + step, "guided-tour-step-\(step)") {
                    guard let panel = guide.window, panel.isVisible else { throw TourMiss("the tour has ended") }
                    await tour.settle()
                    return [studio.window, panel]
                }
                try guide.window?.contentView?.tourPress(step == 6 ? "Done" : "Next")
            }
            studio.close()
        }
    }

    private static func showMessage(_ studio: TourStudio) {
        studio.settings.showToasts = true
        studio.settings.toastDuration = 30
        studio.viewModel.showToast("Added net label SENSOR_OUT — double-click to rename")
    }

    // MARK: - 150–152 3D board preview

    private func boardPreview(look: TourLook) async throws {
        try await tour(look) { tour in
            let model = StudioViewModel(
                settings: try tour.makeSettings(), document: try TourCircuits.template("ne555_blinker_pcb")
            )
            PCB3DPreviewWindowController.present(viewModel: model)
            guard let window = NSApp.windows.last(where: { $0.windowController is PCB3DPreviewWindowController }) else {
                throw TourMiss("no 3D preview window")
            }
            await tour.show(window)
            for (index, preset) in PCB3DCameraPreset.allCases.enumerated() {
                await tour.screen(150 + index, "3d-preview-\(preset.rawValue.lowercased())") {
                    try window.contentView?.tourPress(preset.rawValue)
                    await tour.settle(1)
                    return [window]
                }
            }
            window.close()
        }
    }

    // MARK: - 160 and up: menus, always last

    private func menus(look: TourLook) async throws {
        try await tour(look) { tour in
            let studio = try TourStudio(tour, try TourCircuits.labelled())
            await studio.open(tour)
            let screen = NSScreen.screens.first?.visibleFrame ?? .zero
            let corner = NSPoint(x: screen.minX + 60, y: screen.maxY - 20)

            try studio.selectComponent { $0.typeID == "resistor" }
            await tour.settle()
            await tour.menu(160, "menu-canvas-part") { try Self.rightClickSelection(in: studio) }
            await tour.menu(161, "menu-add-breadboard") {
                let item = studio.window.toolbar?.items.first { $0.itemIdentifier.rawValue == "addBoard" }
                guard let menu = (item as? NSMenuToolbarItem)?.menu else { throw TourMiss("no toolbar menu") }
                menu.popUp(positioning: nil, at: corner, in: nil)
            }
            await tour.menu(162, "menu-zoom") {
                let item = studio.window.toolbar?.items.first { $0.itemIdentifier.rawValue == "zoom" }
                let button = item?.view?.tourViews(NSButton.self).first { $0.toolTip == "Zoom" }
                guard let button, let action = button.action else { throw TourMiss("no zoom button") }
                NSApp.sendAction(action, to: button.target, from: button)
            }
            await tour.menu(163, "menu-pane-header") {
                let header = studio.controller.instrumentsPane.header
                guard let event = Self.click(.rightMouseDown, at: .zero, in: studio.window),
                      let menu = header.menu(for: event) else { throw TourMiss("no pane menu") }
                menu.popUp(positioning: nil, at: corner, in: nil)
            }
            studio.close()

            let welcome = WelcomeWindowController { _ in }
            if let window = welcome.window {
                welcome.showWindow(nil)
                await tour.show(window)
                await tour.menu(164, "menu-welcome-new") {
                    let button = window.contentView?.tourViews(HoverRowView.self).first { $0.accessibilityLabel() == "New" }
                    guard let button else { throw TourMiss("no New button") }
                    button.onClick?()
                }
            }
            welcome.close()

            // The menu bar's menus and every submenu. Most commands are dimmed, because the
            // delegate that owns them has no window of its own here.
            let delegate = AppDelegate()
            let bar = delegate.makeMainMenu()
            var number = 170
            for (name, menu) in Self.submenus(of: bar, under: "menu") {
                await tour.menu(number, name) {
                    menu.popUp(positioning: nil, at: corner, in: nil)
                }
                number += 1
            }
            withExtendedLifetime(delegate) {}
        }
    }

    private static func submenus(of menu: NSMenu, under name: String) -> [(name: String, menu: NSMenu)] {
        menu.items.flatMap { item -> [(name: String, menu: NSMenu)] in
            // macOS fills Services itself.
            guard let submenu = item.submenu, submenu.title != "Services" else { return [] }
            let title = item.title.isEmpty ? submenu.title : item.title
            let words = title.lowercased().split { !$0.isLetter && !$0.isNumber }
            let path = ([name] + words.map(String.init)).joined(separator: "-")
            return [(path, submenu)] + submenus(of: submenu, under: path)
        }
    }

    private static func click(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )
    }

    private static func rightClickSelection(in studio: TourStudio) throws {
        guard let canvas = studio.viewModel.canvasController.canvasView,
              let part = studio.viewModel.singleSelectedComponent else { throw TourMiss("nothing is selected") }
        let spot = canvas.viewRect(for: part.position)
        let point = canvas.convert(NSPoint(x: spot.midX, y: spot.midY), to: nil)
        guard let event = click(.rightMouseDown, at: point, in: studio.window) else { throw TourMiss("no click event") }
        canvas.rightMouseDown(with: event)
    }
}
