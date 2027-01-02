import UIKit
import XCTest

/// Walks through every screen the iPhone and iPad app can show and keeps a picture of each, so
/// that someone can look them over for layout mistakes. It checks nothing itself: a screen it
/// cannot reach is logged as `SCREEN_TOUR MISSED` and the tour goes on.
///
/// It only runs with `SCREEN_TOUR=1`. Pictures go to `SCREEN_DIR` and into the result bundle.
/// `xcodebuild` passes both on when they are set as `TEST_RUNNER_SCREEN_TOUR` and
/// `TEST_RUNNER_SCREEN_DIR`. The tests are numbered because Xcode runs them by name, and the
/// most useful screens should come first if time runs out.
@MainActor
final class ScreenTourUITests: QAAppTestCase {
    private enum Appearance: String {
        case light
        case dark
    }

    /// When the whole tour and each test have to stop.
    private static var tourEnd: Date?
    private static let tourMinutes = 85.0
    /// Set `SCREEN_KEEP_APPEARANCE=1` on someone's own phone, where light and dark are their setting.
    private static let keepsAppearance = ProcessInfo.processInfo.environment["SCREEN_KEEP_APPEARANCE"] == "1"
    private static let testSeconds: TimeInterval = 270

    private static let template = "Breadboard LED & Switch"
    private static let boardTemplate = "NE555 LED Blinker"
    private static let knobTemplate = "Potentiometer Voltage Divider"

    private var appearance = Appearance.light
    private var isLandscape = false
    private var group = 0
    private var shotIndex = 0
    private var testEnd = Date.distantFuture
    /// Put before the screen's name, for a second pass over the same screens.
    private var namePrefix = ""

    // MARK: - Setup

    // The launch in the shared `setUp` is left out: each test launches the app its own way.
    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["SCREEN_TOUR"] == "1", "the screen tour runs only on request")
        let tourEnd = Self.tourEnd ?? Date().addingTimeInterval(Self.tourMinutes * 60)
        Self.tourEnd = tourEnd
        try XCTSkipIf(Date() > tourEnd, "SCREEN_TOUR MISSED: \(name) - the tour ran out of time")

        continueAfterFailure = true
        testEnd = min(tourEnd, Date().addingTimeInterval(Self.testSeconds))
        app = XCUIApplication()
        use(.light)
        rotate(toLandscape: false)
    }

    override func tearDown() async throws {
        guard app != nil else {
            return
        }
        if app.state == .notRunning {
            print("SCREEN_TOUR NOTE: the app was not running at the end of \(name)")
        }
        XCUIDevice.shared.orientation = .portrait
        if !Self.keepsAppearance {
            XCUIDevice.shared.appearance = .light
        }
    }

    /// A tap that misses is a missed screen, not a failed test. A crash is still a failure.
    nonisolated override func record(_ issue: XCTIssue) {
        if issue.compactDescription.localizedCaseInsensitiveContains("crash") {
            super.record(issue)
        } else {
            print("SCREEN_TOUR MISSED: step - \(issue.compactDescription)")
        }
    }

    // MARK: - Launch screen and its sheets

    func test01LaunchScreens() {
        begin(1)
        launch()
        guard waitForLaunchScreen() else {
            return
        }
        shoot("launch")
        rotate(toLandscape: true)
        shoot("launch")
        rotate(toLandscape: false)
        use(.dark)
        shoot("launch")
        use(.light)

        if showJoinSheet() {
            shoot("join-searching")
            use(.dark)
            shoot("join-searching")
            use(.light)
            if let name = visible(app.textFields, timeout: 3) {
                name.tap()
                shoot("join-name-keyboard")
            } else {
                missed("join-name-keyboard", "no name field")
            }
            press("Cancel")
        }

        // The file browser sits under the buttons and opens when pulled up.
        drag(from: CGPoint(x: 0.5, y: 0.94), to: CGPoint(x: 0.5, y: 0.25))
        shoot("launch-files-pulled-up")
    }

    func test02JoinWithSharingOff() {
        begin(2)
        launch(["-studio.liveLANSync", "<false/>"])
        guard waitForLaunchScreen(), showJoinSheet() else {
            return
        }
        shoot("join-sharing-off")
    }

    func test03StarterTemplates() {
        begin(3)
        launch()
        guard showTemplatesSheet() else {
            return
        }
        shoot("templates")
        drag(from: CGPoint(x: 0.5, y: 0.75), to: CGPoint(x: 0.5, y: 0.25))
        shoot("templates-scrolled")
        // Dragging the list back down can take the whole sheet with it, so it is opened afresh.
        app.terminate()
        launch()
        guard showTemplatesSheet() else {
            return
        }

        if press("Analog") {
            shoot("templates-category")
            press("All")
        }
        use(.dark)
        shoot("templates")
        use(.light)
        rotate(toLandscape: true)
        shoot("templates")
        rotate(toLandscape: false)

        if visible(app.searchFields, timeout: 1) == nil {
            drag(from: CGPoint(x: 0.5, y: 0.4), to: CGPoint(x: 0.5, y: 0.75))
        }
        guard let search = visible(app.searchFields) else {
            missed("templates-search", "no search field")
            return
        }
        search.tap()
        shoot("templates-search-keyboard")
        search.typeText("led")
        shoot("templates-search-results")
        search.typeText("zzzz")
        shoot("templates-search-no-results")
    }

    // MARK: - Editor views

    func test04CanvasViews() {
        begin(4)
        guard openTemplate(Self.template) else {
            return
        }
        shootViews()
        if press("Zoom In") {
            press("Zoom In")
            shoot("breadboard-zoomed-in")
            press("Zoom to Fit")
            for _ in 0..<4 {
                press("Zoom Out")
            }
            shoot("breadboard-zoomed-out")
            press("Zoom to Fit")
        }
        if isPad {
            hideSidebars()
            shoot("breadboard-no-sidebars")
        }
    }

    func test05BoardScreens() {
        begin(5)
        guard openTemplate(Self.boardTemplate) else {
            return
        }
        press("Schematic")
        shoot("board-schematic")
        guard press("PCB") else {
            return
        }
        shoot("board-routed-front")
        press("Back", last: true)
        shoot("board-routed-back")
        press("Front")

        if press("Check Board") {
            shoot("board-check")
            press(beginning: "Close ")
        }
        if isPad {
            shootBoardEdits()
        }

        guard press("3D") else {
            return
        }
        pause(1)
        shoot("board-3d-angled")
        for camera in ["Top", "Bottom"] where press(camera) {
            pause(0.5)
            shoot("board-3d-\(camera)")
        }
        press("Angled")
        if press("Solder Mask") {
            shoot("board-3d-mask-menu")
            press("White")
            shoot("board-3d-white-mask")
        }
    }

    /// The board actions that change the circuit, which only an iPad offers.
    private func shootBoardEdits() {
        if press("Arrange Parts") {
            shoot("board-arrange-question")
            press("Arrange")
            shoot("board-arranged")
        }
        if press("Auto-Route") {
            shoot("board-auto-routing")
            _ = button("Close Board").waitForExistence(timeout: 20)
            shoot("board-auto-routed")
            press("Close Board")
        }
        if press("Update from Circuit") {
            shoot("board-updated-from-circuit")
            press(beginning: "Close ")
        }
        if press("Fit Board to Parts") {
            shoot("board-fitted")
        }
        if press("Check Board") {
            shoot("board-check-after-edits")
            press(beginning: "Close ")
        }
    }

    func test06SplitViews() throws {
        begin(6)
        try XCTSkipUnless(isPad, "only a wide window has a split view")
        guard openTemplate(Self.template), press("Split View") else {
            return
        }
        shoot("split-breadboard-schematic")
        // The bar over the second pane repeats the names in the first, and comes after it.
        press("PCB", last: true)
        shoot("split-breadboard-pcb")
        press("3D", last: true)
        pause(1)
        shoot("split-breadboard-3d")
        hideSidebars()
        shoot("split-no-sidebars")
        rotate(toLandscape: true)
        shoot("split-breadboard-3d")
        press("Schematic", last: true)
        shoot("split-breadboard-schematic")
    }

    // MARK: - Panels

    func test07Panels() {
        begin(7)
        guard openTemplate(Self.template) else {
            return
        }
        if !isPad {
            guard press("Panels") else {
                return
            }
            shoot("panel-small")
            growPanel(by: 130)
            shoot("panel-medium")
            growPanel()
        }

        if showTab("Saved Parts") {
            shoot("panel-saved-parts-empty")
        }
        if showTab("Outline & Connections") {
            shoot("panel-outline")
            if press("Connections") {
                shoot("panel-connections")
            }
            press("Parts")
            if let filter = textField(beginning: "Filter parts") {
                filter.tap()
                filter.typeText("zzzz")
                shoot("panel-outline-no-matches")
                press("Clear search")
                filter.typeText("\n")
            }
            press(beginning: "R1")
            shoot("panel-outline-selected")
        }
        if showTab("Properties") {
            shoot("panel-properties-part")
            if pressScrolling("Save Part", in: panelScrollLine()) {
                if showTab("Saved Parts") {
                    shoot("panel-saved-parts")
                    shootSavedPartMenus()
                }
            }
        }
        if showTab("Outline & Connections"), press("Connections") {
            let nets = app.buttons.matching(NSPredicate(format: "label CONTAINS ' pins'"))
            if let net = visible(nets) {
                net.tap()
                if showTab("Properties") {
                    shoot("panel-properties-wire")
                }
            } else {
                missed("panel-properties-wire", "no connection to choose")
            }
        }
        if showTab("Bill of Materials") {
            shoot("panel-parts-list")
            if press("Copy") {
                shoot("panel-copy-menu")
                press("Copy CSV")
            }
        }
        if showTab("SPICE Netlist") {
            shoot("panel-netlist")
            if press("Share"), press("Netlist") {
                pause(2)
                shoot("share-sheet")
            }
        }
    }

    private func shootSavedPartMenus() {
        guard press(beginning: "Actions for") else {
            return
        }
        shoot("panel-saved-part-menu")
        if press("Rename") {
            shoot("panel-saved-part-rename")
            press("Cancel")
        }
        if let filter = textField(beginning: "Filter saved") {
            filter.tap()
            filter.typeText("zzzz")
            shoot("panel-saved-parts-no-matches")
            press("Clear search")
            filter.typeText("\n")
        }
        // Left empty, so that the next run starts with no saved parts.
        if press(beginning: "Actions for") {
            press("Delete")
        }
    }

    func test08PartLibrary() throws {
        begin(8)
        guard openTemplate(Self.template), showTab("Components") else {
            return
        }
        shoot("library")
        let sections = [
            "Breadboards", "Power & Sources", "Passives", "Diodes & LEDs", "Switches & Input",
            "Transistors & ICs", "Boards & MCUs", "Outputs & Probes",
        ]
        for section in sections {
            guard press(beginning: "\(section), ") else {
                continue
            }
            shoot("library-\(section)")
            press(beginning: "\(section), ")
        }

        guard let search = textField(beginning: "Search parts") else {
            missed("library-search", "no search field")
            return
        }
        search.tap()
        search.typeText("zzzz")
        shoot("library-no-results")
        press("Clear search")
        search.tap()
        search.typeText("blue led")
        shoot("library-search-results")
        search.typeText("\n")

        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Blue LED'"))
        guard let part = visible(row) else {
            missed("library-placing", "no part to place")
            return
        }
        part.press(forDuration: 1.2)
        shoot("library-part-menu")
        press("Add Favorite")
        part.tap()
        shoot("library-placing")
        tapCanvas(CGVector(dx: 40, dy: 60))
        shoot("library-placed")
        press("Clear search")
        if press(beginning: "Favorites, ") {
            shoot("library-favorites")
            if let favorite = visible(row) {
                favorite.press(forDuration: 1.2)
                press("Remove Favorite")
            }
        }
    }

    // MARK: - Editing

    func test09EditingTools() throws {
        begin(9)
        guard openFile(named: "Tour Resistor", Self.resistorCircuit) else {
            return
        }
        hideSidebars()
        press("Zoom to Fit")
        if press("Wire") {
            shoot("tool-wire")
            // The resistor is centred at twice its size, so its ends are about this far out.
            let reach: CGFloat = 96
            tapCanvas(CGVector(dx: -reach, dy: 0))
            shoot("tool-wire-started")
            tapCanvas(CGVector(dx: reach, dy: 0))
            // The warning goes away after four seconds.
            if !app.staticTexts.matching(Self.shortedWarning).firstMatch.waitForExistence(timeout: 2) {
                missed("warning-shorted-part", "the two taps did not join the resistor's ends")
            } else {
                shoot("warning-shorted-part", settle: 0)
            }
        }
        if press("Pan") {
            shoot("tool-pan")
        }
        if press("Select") {
            tapCanvas(.zero)
            shoot("tool-select-part-selected")
            press("Rotate")
            shoot("tool-part-rotated")
            press("Flip")
            press("Delete")
            shoot("canvas-after-delete")
            press("Undo")
            shoot("canvas-after-undo")
            // Back to how it lay before, so that the probe finds it.
            press("Undo")
            press("Undo")
        }
        if press("Probe") {
            shoot("tool-probe")
            tapCanvas(.zero)
            shoot("tool-probe-placed")
        }
    }

    private static let shortedWarning = NSPredicate(format: "label CONTAINS 'is shorted'")

    // MARK: - Simulation and instruments

    func test10Simulation() {
        begin(10)
        guard openTemplate(Self.template) else {
            return
        }
        stopSimulating()
        shoot("simulation-off")
        guard press("Simulate") else {
            return
        }
        shoot("simulation-paused")
        if press("Simulation Speed") {
            shoot("simulation-speed-menu")
            press("1×")
        }
        press("Play")
        shoot("simulation-playing")
        press("Voltage")
        shoot("simulation-voltage-toggled")
        press("Voltage")
        press("Current")
        shoot("simulation-current-toggled")
        press("Current")

        if press("Scope") {
            shoot("scope-empty")
            let note = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Tap a wire, pin or part'"))
            tapCanvas { note.firstMatch.exists == false }
            pause(2)
            shoot("scope-trace")
        }
        if press("Meter") {
            shoot("meter-empty")
            let black = button("Black probe")
            tapCanvas { (black.value as? String).map { $0 != "Not placed" } ?? false }
            shoot("meter-volts")
            for (mode, name) in [("Nodes", "nodes"), ("Ω", "ohms")] where press(mode) {
                shoot("meter-\(name)")
            }
        }
        press("Pause")
        press("Schematic")
        shoot("simulation-schematic")
        rotate(toLandscape: true)
        shoot("simulation-schematic-meter")
    }

    func test11KnobsAndHotParts() {
        begin(11)
        if openFile(named: "Tour Overload", Self.overloadCircuit) {
            selectInOutline("R1")
            closePanel()
            press("Simulate")
            press("Play")
            pause(3)
            if showTab("Properties") {
                shoot("hot-part-properties")
            }
            closePanel()
            shoot("hot-part-canvas")
        }
        if openTemplate(Self.knobTemplate) {
            selectInOutline("POT1")
            if showTab("Properties") {
                shoot("knob-properties")
            }
            closePanel()
            press("Simulate")
            press("Play")
            if press("Scope") {
                tapCanvas(.zero)
                pause(1)
                shoot("knob-scope")
            }
        }
    }

    // MARK: - Settings

    func test12Settings() {
        begin(12)
        guard openTemplate(Self.template), openSettings() else {
            return
        }
        shoot("settings")
        for page in Self.settingsPages where showSettingsPage(page) {
            shootScrolled("settings-\(page)", pages: 5)
        }

        if showSettingsPage("Canvas & Grid") {
            let field = app.textFields.matching(
                NSPredicate(format: "label == %@ OR placeholderValue == %@", "New Circuit Grid Square", "New Circuit Grid Square")
            )
            for _ in 0..<4 where visible(field, timeout: 1) == nil {
                scroll(settingsScrollLine())
            }
            if let spacing = visible(field, timeout: 1) {
                spacing.tap()
                shoot("settings-number-keyboard")
            } else {
                missed("settings-number-keyboard", "no grid square field")
            }
        }
    }

    func test13SettingsMenus() {
        begin(13)
        guard openTemplate(Self.template), openSettings() else {
            return
        }
        if showSettingsPage("Appearance"), press("iCloud sync for Canvas Theme") {
            shoot("settings-sync-menu")
            press("Keep on This Device")
            shoot("settings-kept-on-device")
            if showSettingsPage("General") {
                shoot("settings-general-kept")
                press("Resume Sync for All")
            }
        }
        if showSettingsPage("General") {
            if pressScrolling("Reset to Defaults…", in: settingsScrollLine()) {
                shoot("settings-reset-question")
                dismissOverlay()
            }
        }
        rotate(toLandscape: true)
        if button("Close").exists || openSettings() {
            shoot("settings")
            if showSettingsPage("Appearance") {
                shoot("settings-Appearance")
            }
        }
    }

    private static let settingsPages = ["General", "Appearance", "Canvas & Grid", "Wiring", "Simulation"]

    // MARK: - Sharing and document menus

    func test14SharingAndDocumentMenu() {
        begin(14)
        guard openTemplate(Self.template) else {
            return
        }
        if press("Live Share") {
            shoot("live-share-on")
            let share = app.switches["Live Share"].firstMatch
            if share.waitForExistence(timeout: 3) {
                // The row answers to the name as well; only the switch inside it can be thrown.
                let inner = share.switches.firstMatch
                (inner.exists ? inner : share).tap()
                shoot("live-share-off")
                (inner.exists ? inner : share).tap()
            } else {
                missed("live-share-off", "no switch")
            }
            if let name = visible(app.textFields) {
                name.tap()
                shoot("live-share-name-keyboard")
            }
            press("Close")
        }

        let title = app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", Self.template))
        if let menu = visible(title) {
            menu.tap()
            shoot("document-menu")
            if press("Rename") {
                shoot("document-rename")
                app.typeText("\n")
            } else {
                dismissOverlay()
            }
        } else {
            missed("document-menu", "the navigation bar shows no document title button")
        }

        let back = button("Circuits").exists ? "Circuits" : "BackButton"
        if press(back), waitForLaunchScreen() {
            shoot("launch-with-saved-circuit")
        }
    }

    // MARK: - Empty and error states

    func test15EmptyCircuit() {
        begin(15)
        launch()
        guard tapLaunchButton("New Circuit", expecting: "Zoom to Fit"), waitForEditor() else {
            return
        }
        shootViews(prefix: "empty-")
        if showTab("Outline & Connections") {
            growPanel()
            shoot("empty-outline")
            if press("Connections") {
                shoot("empty-connections")
            }
        }
        for (tab, name) in [("Properties", "properties"), ("Bill of Materials", "parts-list"), ("SPICE Netlist", "netlist")]
        where showTab(tab) {
            shoot("empty-\(name)")
        }
        closePanel()
        press("PCB")
        if press("Check Board") {
            shoot("empty-board-check")
        }
    }

    func test16FilesThatCannotBeOpened() {
        begin(16)
        let newer = #"{"schemaVersion":999,"title":"Newer","notes":"","breadboards":[],"components":[],"wires":[],"subcircuits":[]}"#
        for (name, contents) in [("Tour Newer", newer), ("Tour Damaged", "not a circuit")] {
            guard handOver(named: name, contents) else {
                continue
            }
            if app.alerts.firstMatch.waitForExistence(timeout: 20) {
                shoot("alert-\(name)")
                press("OK")
            } else {
                missed("alert-\(name)", "no alert")
            }
        }
    }

    // MARK: - Second passes over the main screens

    func test17DarkMainScreens() {
        begin(17)
        use(.dark)
        guard openTemplate(Self.template) else {
            return
        }
        shootMainScreens()
    }

    func test18LandscapeMainScreens() {
        begin(18)
        guard openTemplate(Self.template) else {
            return
        }
        rotate(toLandscape: true)
        shootMainScreens()
        use(.dark)
        app.terminate()
        guard openTemplate(Self.template) else {
            return
        }
        shootViews()
    }

    func test19LargeText() {
        begin(19)
        namePrefix = "large-text-"
        guard openTemplate(
            Self.template,
            arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        ) else {
            return
        }
        shootMainScreens()
    }

    /// Themes are saved as they are chosen, so this comes last and puts the first one back.
    func test20CanvasThemes() {
        begin(20)
        guard openTemplate(Self.template) else {
            return
        }
        let themes = [
            "Midnight Blueprint", "Warm Lab Paper", "Oscilloscope Phosphor", "Retro PCB", "Monochrome Ink",
        ]
        for theme in themes {
            guard chooseAppearance(theme) else {
                continue
            }
            shoot("theme-\(theme)-settings")
            press("Close")
            shoot("theme-\(theme)")
        }
        // Out of time or not, what was chosen has to go back.
        testEnd = .distantFuture
        if chooseAppearance("Xcode Electric Blue") {
            press("Close")
        }
        for finish in ["Slate Dark", "Translucent Blue", "Classic Ivory"] where chooseAppearance(finish) {
            press("Close")
            if finish != "Classic Ivory" {
                shoot("finish-\(finish)")
            }
        }
    }

    private func chooseAppearance(_ title: String) -> Bool {
        guard openSettings(), showSettingsPage("Appearance") else {
            return false
        }
        return pressScrolling(title, in: settingsScrollLine())
    }

    // MARK: - iPad windows and keyboards

    /// The widths an iPad's Split View divider leaves: a third, half and two thirds.
    func test21WindowWidths() throws {
        begin(21)
        try XCTSkipUnless(isPad, "only an iPad shares its screen")
        for landscape in [false, true] {
            rotate(toLandscape: landscape)
            app.terminate()
            launch()
            let full = app.frame.width
            for (name, share) in [("third", 1.0 / 3), ("half", 0.5), ("two-thirds", 2.0 / 3)] where Date() < testEnd {
                // Each width gets its own time, so a slow one cannot starve the rest.
                testEnd = min(Self.tourEnd ?? testEnd, Date().addingTimeInterval(Self.testSeconds))
                namePrefix = "window-\(name)-"
                shootWindow(width: max(320, (full * share).rounded()))
            }
        }
    }

    private func shootWindow(width: CGFloat) {
        app.terminate()
        guard openTemplate(Self.template, arguments: ["-studio.windowWidth", "\(Int(width))"]) else {
            return
        }
        shootViews()
        if press("Split View") {
            shoot("split")
            press("Split View")
        }
        if press("Simulate") {
            press("Play")
            shoot("simulation")
            press("Scope")
            press("Meter")
            shoot("scope-and-meter")
            press("Close Scope")
            press("Close Multimeter")
            press("Pause")
        }
        if openSettings() {
            shoot("settings")
            press("Close")
        }
        if press("Live Share") {
            shoot("live-share")
            press("Close")
        }
    }

    func test22KeyboardAndInstruments() throws {
        begin(22)
        try XCTSkipUnless(isPad, "shortcuts are for an iPad with a keyboard")
        guard openTemplate(Self.template) else {
            return
        }
        for (key, name) in [("2", "schematic"), ("3", "pcb"), ("4", "3d"), ("1", "breadboard")] {
            app.typeKey(key, modifierFlags: [.command, .control])
            shoot("keyboard-\(name)")
        }
        app.typeKey("f", modifierFlags: .command)
        shoot("keyboard-find-component")
        app.typeKey("\n", modifierFlags: [])
        if press("Simulate") {
            app.typeKey(" ", modifierFlags: [])
            shoot("keyboard-playing")
            press("Scope")
            press("Meter")
            shoot("scope-and-meter")
            rotate(toLandscape: true)
            shoot("scope-and-meter")
        }
    }

    // MARK: - Shared passes

    private func shootViews(prefix: String = "") {
        for view in ["Breadboard", "Schematic", "PCB", "3D"] where press(view) {
            if view == "3D" {
                pause(1)
            }
            shoot("\(prefix)view-\(view)")
        }
        press("Breadboard")
    }

    private func shootMainScreens() {
        shootViews()
        for tab in ["Outline & Connections", "Properties", "Bill of Materials"] where showTab(tab) {
            shoot("panel-\(tab)")
        }
        closePanel()
        if press("Simulate") {
            press("Play")
            shoot("simulation")
            if press("Scope") {
                shoot("simulation-scope")
            }
            if press("Meter") {
                shoot("simulation-meter")
                press("Meter")
            }
            press("Pause")
        }
        if openSettings() {
            shoot("settings")
            if showSettingsPage("Appearance") {
                shoot("settings-Appearance")
            }
            press("Close")
        }
        if press("Live Share") {
            shoot("live-share")
            press("Close")
        }
    }

    // MARK: - Launching and opening

    private func begin(_ number: Int) {
        group = number
        shotIndex = 0
        namePrefix = ""
    }

    /// Starts from the default look, whatever an earlier test chose.
    private func launch(_ arguments: [String] = []) {
        app.launchArguments = [
            "-studio.renderStyle", "physical",
            // The simulator's appearance does not always reach the app, so dark is asked for here too.
            "-studio.theme", appearance == .dark ? "dark" : Self.keepsAppearance ? "light" : "system",
            "-studio.themePreset", "xcode_blue",
        ] + arguments
        app.launch()
    }

    private func waitForLaunchScreen() -> Bool {
        guard button("New Circuit").waitForExistence(timeout: 30) else {
            missed("launch", "the launch screen never appeared")
            return false
        }
        // The browser under it loads late and can swallow a tap until then.
        let recents = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Recents"))
        _ = recents.firstMatch.waitForExistence(timeout: 8)
        clearSystemAlert()
        return true
    }

    private func tapLaunchButton(_ title: String, expecting next: String) -> Bool {
        guard waitForLaunchScreen() else {
            return false
        }
        for _ in 0..<3 {
            if let launchButton = visible(app.buttons.matching(identifier: title)) {
                launchButton.tap()
            }
            if button(next).waitForExistence(timeout: 20) {
                return true
            }
        }
        missed(title, "\(next) never followed")
        return false
    }

    private func showTemplatesSheet() -> Bool {
        tapLaunchButton("Starter Templates", expecting: "Cancel")
    }

    /// More than one button joins a circuit, and only the one in front works.
    private func showJoinSheet() -> Bool {
        let joins = app.buttons.matching(identifier: "Join a Circuit")
        for index in 0..<min(joins.count, 4) {
            let join = joins.element(boundBy: index)
            guard join.exists, join.isHittable else {
                continue
            }
            join.tap()
            if button("Cancel").waitForExistence(timeout: 6) {
                return true
            }
        }
        missed("join", "no Join button opened the sheet")
        return false
    }

    private func openTemplate(_ title: String, arguments: [String] = []) -> Bool {
        launch(arguments)
        guard showTemplatesSheet() else {
            return false
        }
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title))
        for _ in 0..<5 {
            if let row = visible(rows, timeout: 2) {
                row.tap()
                return waitForEditor()
            }
            drag(from: CGPoint(x: 0.5, y: 0.7), to: CGPoint(x: 0.5, y: 0.4))
        }
        missed(title, "the template is not in the list")
        return false
    }

    private func openFile(named name: String, _ contents: String) -> Bool {
        handOver(named: name, contents) && waitForEditor()
    }

    /// Opens a file the way Files does, with the app closed beforehand.
    private func handOver(named name: String, _ contents: String) -> Bool {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).breadboard")
        do {
            try Data(contents.utf8).write(to: file)
        } catch {
            missed(name, "the file could not be written: \(error)")
            return false
        }
        app.terminate()
        app.open(file)
        return true
    }

    private func waitForEditor() -> Bool {
        guard button("Zoom to Fit").waitForExistence(timeout: 45) else {
            missed("editor", "the circuit never opened")
            return false
        }
        clearSystemAlert()
        // The app remembers the last view, and the simulator keeps it between tests.
        press("Breadboard")
        pause(1)
        return true
    }

    /// The system may ask about the local network.
    private func clearSystemAlert() {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        guard alert.exists else {
            return
        }
        print("SCREEN_TOUR NOTE: answered a system alert, \(alert.label)")
        let allow = alert.buttons["Allow"].firstMatch
        (allow.exists ? allow : alert.buttons.firstMatch).tap()
    }

    // MARK: - Moving around the editor

    private func stopSimulating() {
        guard button("Step").exists else {
            return
        }
        press("Edit")
    }

    /// Brings up one page of the side panels, opening the panel it belongs to if need be.
    private func showTab(_ title: String) -> Bool {
        let tabs = app.buttons.matching(identifier: title)
        if visible(tabs, timeout: 1) == nil {
            if isPad {
                let isLibrary = ["Components", "Saved Parts", "Outline & Connections"].contains(title)
                press(isLibrary ? "Library" : "Inspector")
            } else {
                press("Panels")
            }
        }
        guard let tab = visible(tabs) else {
            missed(title, "the panel has no such page")
            return false
        }
        tab.tap()
        return true
    }

    private func closePanel() {
        if !isPad, visible(app.buttons.matching(identifier: "Close"), timeout: 1) != nil {
            press("Close")
        }
    }

    /// The sidebar buttons say whether they are on by being selected.
    private func hideSidebars() {
        for title in ["Library", "Inspector"] {
            if let toggle = visible(app.buttons.matching(identifier: title)), toggle.isSelected {
                toggle.tap()
            }
        }
        pause(0.5)
    }

    /// Pulls the iPhone's panel up to its next height.
    private func growPanel(by distance: CGFloat = 320) {
        guard !isPad, !isLandscape, let close = visible(app.buttons.matching(identifier: "Close")) else {
            return
        }
        let handle = CGPoint(x: app.frame.midX, y: max(close.frame.minY - 56, 60))
        dragPoints(from: handle, to: CGPoint(x: handle.x, y: max(handle.y - distance, 40)))
        pause(0.5)
    }

    private func selectInOutline(_ label: String) {
        guard showTab("Outline & Connections") else {
            return
        }
        growPanel()
        growPanel()
        press(beginning: label)
    }

    private func openSettings() -> Bool {
        if visible(app.buttons.matching(identifier: "Settings"), timeout: 1) == nil, button("Close").exists {
            return true
        }
        guard press("Settings") else {
            return false
        }
        guard button("Close").waitForExistence(timeout: 5) else {
            missed("settings", "the settings never opened")
            return false
        }
        return true
    }

    private func showSettingsPage(_ page: String) -> Bool {
        let pages = app.buttons.matching(identifier: page)
        if visible(pages, timeout: 1) == nil {
            // A narrow screen shows either the list or one page. The board's layer switch is
            // called Back as well, but it is behind the settings.
            if let back = visible(app.buttons.matching(identifier: "Back"), timeout: 1) {
                back.tap()
            }
        }
        guard let row = visible(pages) else {
            missed("settings-\(page)", "no such page in the list")
            return false
        }
        row.tap()
        pause(0.5)
        return true
    }

    // MARK: - The canvas

    /// The middle of the free part of the canvas, where the circuit is framed.
    private func canvasCentre() -> CGPoint? {
        let first = button("Breadboard")
        let last = button("3D")
        let mode = button("Simulate")
        guard first.exists, last.exists, mode.exists else {
            return nil
        }
        var bottom = mode.frame.minY
        for title in ["Close Scope", "Close Multimeter"] where button(title).exists {
            bottom = min(bottom, button(title).frame.minY)
        }
        return CGPoint(
            x: (first.frame.minX + last.frame.maxX) / 2,
            y: (first.frame.maxY + bottom) / 2
        )
    }

    private func tapCanvas(_ offset: CGVector) {
        guard let centre = canvasCentre() else {
            missed("canvas", "the canvas could not be found")
            return
        }
        // While editing, the circuit keeps clear of the tools on the left.
        let toolInset: CGFloat = button("Wire").exists ? 28 : 0
        // The split view button makes the iPad's bar wider than its four segments.
        let barInset: CGFloat = isPad ? 28 : 0
        point(CGPoint(x: centre.x + toolInset + barInset + offset.dx, y: centre.y + offset.dy)).tap()
        pause(0.3)
    }

    /// Tries a few spots around the middle of the circuit until something there answers.
    private func tapCanvas(until done: () -> Bool) {
        let offsets = [
            CGVector(dx: 0, dy: 20), CGVector(dx: -40, dy: 30), CGVector(dx: 40, dy: 30),
            CGVector(dx: -70, dy: -10), CGVector(dx: -20, dy: 60), CGVector(dx: 30, dy: -30),
        ]
        for offset in offsets where Date() < testEnd {
            tapCanvas(offset)
            if done() {
                return
            }
        }
        print("SCREEN_TOUR NOTE: no tap on the canvas found anything to read")
    }

    // MARK: - Finding and pressing

    /// The first element of `query` that can be tapped. Keyboard shortcut buttons and screens
    /// behind a sheet answer to the same names but cannot be.
    private func visible(_ query: XCUIElementQuery, timeout: TimeInterval = 3, last: Bool = false) -> XCUIElement? {
        guard Date() < testEnd, query.firstMatch.waitForExistence(timeout: timeout) else {
            return nil
        }
        if !last, query.firstMatch.isHittable {
            return query.firstMatch
        }
        let indices = Array(0..<min(query.count, 8))
        for index in last ? indices.reversed() : indices {
            let element = query.element(boundBy: index)
            if element.exists, element.isHittable {
                return element
            }
        }
        return nil
    }

    @discardableResult
    private func press(_ title: String, last: Bool = false) -> Bool {
        press(app.buttons.matching(identifier: title), named: title, last: last)
    }

    @discardableResult
    private func press(beginning prefix: String) -> Bool {
        press(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)), named: prefix)
    }

    private func press(_ query: XCUIElementQuery, named name: String, last: Bool = false) -> Bool {
        guard let element = visible(query, last: last) else {
            missed(name, Date() < testEnd ? "no such button on screen" : "out of time")
            return false
        }
        guard element.isEnabled else {
            missed(name, "the button is disabled")
            return false
        }
        element.tap()
        return true
    }

    private func pressScrolling(_ title: String, in line: ScrollLine?) -> Bool {
        for _ in 0..<5 {
            if visible(app.buttons.matching(identifier: title), timeout: 1) != nil {
                return press(title)
            }
            scroll(line)
        }
        missed(title, "not found by scrolling")
        return false
    }

    private func textField(beginning prompt: String) -> XCUIElement? {
        let format = "placeholderValue BEGINSWITH %@ OR label BEGINSWITH %@"
        return visible(app.textFields.matching(NSPredicate(format: format, prompt, prompt)))
    }

    /// Closes a menu or a question without choosing anything.
    private func dismissOverlay() {
        if let cancel = visible(app.buttons.matching(identifier: "Cancel"), timeout: 1) {
            cancel.tap()
        } else {
            point(CGPoint(x: app.frame.midX, y: app.frame.height * 0.12)).tap()
        }
        pause(0.5)
    }

    // MARK: - Scrolling

    /// Where a finger can drag a list without landing on a control.
    private struct ScrollLine {
        let x: CGFloat
        let top: CGFloat
        let bottom: CGFloat
    }

    private func settingsScrollLine() -> ScrollLine? {
        let close = button("Close")
        guard close.exists else {
            return nil
        }
        let header = close.frame
        // On an iPad the page is the wider column of a popover that ends at the Close button.
        let x = isPad ? header.maxX - 440 : header.maxX - app.frame.width + 28
        return ScrollLine(
            x: max(x, 24),
            top: header.maxY + 30,
            bottom: min(app.frame.height - 60, header.maxY + 540)
        )
    }

    private func panelScrollLine() -> ScrollLine? {
        guard let tab = visible(app.buttons.matching(identifier: "Properties")) else {
            return nil
        }
        return ScrollLine(x: tab.frame.minX, top: tab.frame.maxY + 110, bottom: app.frame.height - 120)
    }

    private func scroll(_ line: ScrollLine?) {
        guard let line, line.bottom > line.top, Date() < testEnd else {
            return
        }
        dragPoints(from: CGPoint(x: line.x, y: line.bottom), to: CGPoint(x: line.x, y: line.top))
        pause(0.5)
    }

    /// One picture a screenful, until scrolling changes nothing.
    private func shootScrolled(_ name: String, pages: Int) {
        var last = capture()
        save(last, as: name)
        for page in 2...pages where Date() < testEnd {
            scroll(settingsScrollLine())
            let next = capture()
            if next == last {
                return
            }
            save(next, as: "\(name)-part\(page)")
            last = next
        }
    }

    private func point(_ position: CGPoint) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: position.x, dy: position.y))
    }

    private func dragPoints(from start: CGPoint, to end: CGPoint) {
        point(start).press(forDuration: 0.05, thenDragTo: point(end))
    }

    /// A drag between two places given as fractions of the screen.
    private func drag(from start: CGPoint, to end: CGPoint) {
        guard Date() < testEnd else {
            return
        }
        let size = app.frame.size
        dragPoints(
            from: CGPoint(x: start.x * size.width, y: start.y * size.height),
            to: CGPoint(x: end.x * size.width, y: end.y * size.height)
        )
        pause(0.7)
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    // MARK: - Look and orientation

    private func use(_ new: Appearance) {
        appearance = new
        guard !Self.keepsAppearance else {
            return
        }
        XCUIDevice.shared.appearance = new == .dark ? .dark : .light
        pause(0.7)
    }

    private func rotate(toLandscape landscape: Bool) {
        isLandscape = landscape
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        pause(1)
    }

    // MARK: - Pictures

    private func missed(_ name: String, _ reason: String) {
        print("SCREEN_TOUR MISSED: \(namePrefix)\(name) - \(reason)")
    }

    private func shoot(_ name: String, settle: TimeInterval = 0.6) {
        guard Date() < testEnd else {
            missed(name, "out of time")
            return
        }
        pause(settle)
        save(capture(), as: name)
    }

    private func capture() -> Data {
        let screenshot = XCUIScreen.main.screenshot()
        guard isLandscape else {
            return screenshot.pngRepresentation
        }
        // The picture of a turned device is stored upright with a note to turn it, which not
        // every viewer follows. Drawing it again turns it for good.
        let image = screenshot.image
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    /// Files are named `iphone-light-portrait-401-view-breadboard.png`: the device, the look, the
    /// orientation, then the test's number with the picture's place in it.
    private func save(_ png: Data, as name: String) {
        shotIndex += 1
        let words = (namePrefix + name).lowercased().split { !($0.isLetter || $0.isNumber) }
        let parts = [
            isPad ? "ipad" : "iphone",
            appearance.rawValue,
            isLandscape ? "landscape" : "portrait",
            String(format: "%02d%02d", group, shotIndex),
            words.joined(separator: "-"),
        ]
        let fileName = parts.joined(separator: "-") + ".png"

        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = fileName
        attachment.lifetime = .keepAlways
        add(attachment)

        guard let path = ProcessInfo.processInfo.environment["SCREEN_DIR"], !path.isEmpty else {
            return
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: folder.appendingPathComponent(fileName))
            print("SCREEN_TOUR SHOT: \(fileName)")
        } catch {
            print("SCREEN_TOUR NOTE: \(fileName) is only in the result bundle: \(error)")
        }
    }

    // MARK: - Circuits

    /// One resistor on its own, so that both its ends are easy to hit.
    private static let resistorCircuit = """
    {
      "schemaVersion": 1, "title": "Tour Resistor", "notes": "", "breadboards": [], "wires": [], "subcircuits": [],
      "components": [
        {
          "id": "11111111-1111-4111-8111-111111111111", "typeID": "resistor", "label": "R1",
          "position": {"x": 10, "y": 10}, "rotation": 0, "properties": {"resistance": {"double": {"_0": 330}}}
        }
      ]
    }
    """

    /// Nine volts across ten ohms, far more than a quarter watt resistor can take.
    private static let overloadCircuit = """
    {
      "schemaVersion": 1, "title": "Tour Overload", "notes": "", "breadboards": [], "subcircuits": [],
      "components": [
        {
          "id": "22222222-2222-4222-8222-222222222222", "typeID": "battery_9v", "label": "BAT1",
          "position": {"x": 2, "y": 10}, "rotation": 0, "properties": {"voltage": {"double": {"_0": 9}}}
        },
        {
          "id": "11111111-1111-4111-8111-111111111111", "typeID": "resistor", "label": "R1",
          "position": {"x": 12, "y": 10}, "rotation": 0, "properties": {"resistance": {"double": {"_0": 10}}}
        }
      ],
      "wires": [
        {
          "id": "33333333-3333-4333-8333-333333333333", "color": "Red", "routingStyle": "Orthogonal",
          "waypoints": [], "label": "",
          "start": {"componentPin": {"componentID": "22222222-2222-4222-8222-222222222222", "pinID": "pos"}},
          "end": {"componentPin": {"componentID": "11111111-1111-4111-8111-111111111111", "pinID": "a"}}
        },
        {
          "id": "44444444-4444-4444-8444-444444444444", "color": "Black", "routingStyle": "Orthogonal",
          "waypoints": [{"x": 18, "y": 11}, {"x": 18, "y": 16}, {"x": 0, "y": 16}, {"x": 0, "y": 11}], "label": "",
          "start": {"componentPin": {"componentID": "11111111-1111-4111-8111-111111111111", "pinID": "b"}},
          "end": {"componentPin": {"componentID": "22222222-2222-4222-8222-222222222222", "pinID": "neg"}}
        }
      ]
    }
    """
}
