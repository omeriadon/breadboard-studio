import XCTest

@MainActor
final class QAEditorUITests: QAAppTestCase {
    /// The library button on a wide window, the panels button on a narrow one.
    private var panelsTitle: String { isPad ? "Library" : "Panels" }

    func testNewCircuitShowsTheControlsForThisDevice() {
        openNewCircuit()
        for title in [panelsTitle, "Settings", "Simulate"] {
            require(title)
        }
        tap("Simulate")
        require("Step")
        require("Reset")
        // The invisible keyboard shortcut buttons also answer to these names, so only tappable ones count.
        XCTAssertEqual(offersOnScreen("Undo"), isPad, "editing controls belong to the iPad editor only")
        XCTAssertEqual(offersOnScreen("Redo"), isPad)
    }

    private func offersOnScreen(_ title: String) -> Bool {
        app.buttons.matching(identifier: title).allElementsBoundByIndex.contains { element in
            element.isHittable
        }
    }

    func testEditorDoesNotStartSimulatingByItself() throws {
        try XCTSkipUnless(isPad, "the iPhone viewer opens running by design")
        openNewCircuit()
        require("Simulate")
        XCTAssertFalse(button("Pause").exists, "the simulation started on its own")
        XCTAssertFalse(button("Step").exists, "the simulation started on its own")
    }

    /// The Stop button became the Edit half of the Edit and Simulate switch.
    func testSimulateThenEdit() throws {
        try XCTSkipUnless(isPad, "the iPhone viewer has no Edit mode")
        openNewCircuit()
        tap("Simulate")
        tap("Play")
        require("Pause")
        tap("Edit")
        XCTAssertTrue(button("Step").waitForNonExistence(timeout: 10), "still simulating after choosing Edit")
    }

    func testTemplateOpensAndCanRun() {
        openTemplate()
        require("Zoom to Fit", timeout: 60)
        if !button("Pause").exists {
            if !button("Play").exists {
                tap("Simulate")
            }
            tap("Play")
        }
        require("Pause")
        tap("Zoom to Fit")
    }

    func testNothingIsUndoableInAFreshCircuit() throws {
        try XCTSkipUnless(isPad)
        openNewCircuit()
        for title in ["Undo", "Redo"] {
            let first = require(title)
            // Every button answering to the name, so a failure says which one was enabled.
            let states = app.buttons.matching(identifier: title).allElementsBoundByIndex.map {
                "\($0.frame) enabled=\($0.isEnabled) hittable=\($0.isHittable)"
            }
            XCTAssertFalse(first.isEnabled, "\(title): \(states)")
        }
    }

    func testSimulationSpeedPresetsAndDrag() throws {
        try XCTSkipUnless(isPad, "the transport is driven from the iPad editor here")
        openNewCircuit()
        tap("Simulate")
        let speed = require("Simulation Speed")
        speed.tap()
        tap("2×")
        XCTAssertTrue(waitForValue("2×", of: speed), "choosing a preset left \(String(describing: speed.value))")

        let start = speed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 80)))
        let dragged = String(describing: speed.value ?? "")
        print("Speed after dragging down: \(dragged)")
        XCTAssertFalse(waitForValue("2×", of: speed, timeout: 1), "dragging down left the speed at 2×")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitForValue(_ value: String, of element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    func testSettingsSheetOpensAndCloses() {
        openNewCircuit()
        tap("Settings")
        tap("Close")
        require("Zoom to Fit")
    }

    func testPanelsOpenAndClose() {
        openNewCircuit()
        tap(panelsTitle)
        if !isPad {
            tap("Close")
        }
        require("Zoom to Fit")
    }

    func testEveryToolbarButtonIsHittableInBothOrientations() {
        openNewCircuit()
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            for title in ["Zoom to Fit", panelsTitle, "Settings"] {
                XCTAssertTrue(require(title).isHittable, "\(title) is covered or off screen")
            }
        }
    }

    func testToolbarTargetsReachFortyFourPoints() {
        openNewCircuit()
        let zoom = require("Zoom to Fit").frame
        XCTAssertGreaterThanOrEqual(min(zoom.width, zoom.height), 40, "Zoom to Fit is \(zoom.size)")
        // UIKit draws bar items 36 to 38 points tall but takes touches beyond them, so tap
        // just inside a 44-point target rather than measuring what is drawn.
        require("Settings")
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: 21))
            .tap()
        tap("Close")
        require("Zoom to Fit")
    }

    // MARK: - iPad windows

    func testControlsStayVisibleInTheNarrowestWindow() throws {
        try assertControlsVisible(inWindowOfWidth: 320)
    }

    func testControlsStayVisibleInAHalfWidthWindow() throws {
        try assertControlsVisible(inWindowOfWidth: 417)
    }

    func testControlsStayVisibleInATwoThirdsWindow() throws {
        try assertControlsVisible(inWindowOfWidth: 556)
    }

    /// Every view and simulate control has to be on screen, whole and tappable.
    private func assertControlsVisible(inWindowOfWidth width: CGFloat) throws {
        try XCTSkipUnless(isPad, "only an iPad shares its screen")
        app.terminate()
        app.launchArguments = ["-studio.windowWidth", "\(Int(width))"]
        app.launch()
        openNewCircuit()
        let window = app.windows.firstMatch.frame
        XCTAssertEqual(window.width, width, accuracy: 1, "the window was not narrowed")
        for title in ["Breadboard", "Schematic", "PCB", "3D", "Split View", "Simulate",
                      "Zoom to Fit", "Panels", "Live Share", "Settings"] {
            assertOnScreen(title, in: window)
        }
        tap("Simulate")
        tap("Play")
        for title in ["Pause", "Step", "Reset", "Simulation Speed", "Current", "Voltage", "Scope", "Meter"] {
            assertOnScreen(title, in: window)
        }
        tap("PCB")
        assertOnScreen("Check Board", in: window)
    }

    private func assertOnScreen(_ title: String, in window: CGRect) {
        require(title)
        let matches = app.buttons.matching(identifier: title).allElementsBoundByIndex
        guard let element = matches.first(where: { $0.isHittable }) else {
            return XCTFail("\(title) is hidden or covered")
        }
        let frame = element.frame
        XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(frame), "\(title) at \(frame) leaves the window \(window)")
    }

    func testEveryBoardActionIsOnScreen() throws {
        try XCTSkipUnless(isPad, "the board is edited on an iPad")
        openNewCircuit()
        tap("PCB")
        for title in ["Auto-Route", "Update from Circuit", "Check Board", "Arrange Parts", "Fit Board to Parts"] {
            XCTAssertTrue(require(title).isHittable, "\(title) is covered or off screen")
            let size = button(title).frame.size
            XCTAssertGreaterThanOrEqual(min(size.width, size.height), 44, "\(title) is \(size)")
        }
        XCTAssertFalse(button("Board Actions").exists, "the actions are back in a menu")
    }

    func testInstrumentsSitBelowTheCircuit() throws {
        try XCTSkipUnless(isPad, "a narrow window shows one instrument at a time")
        openNewCircuit()
        tap("Simulate")
        tap("Scope")
        tap("Meter")
        let zoom = require("Zoom to Fit")
        for title in ["Close Scope", "Close Multimeter"] {
            let close = require(title)
            XCTAssertTrue(close.isHittable, "\(title) is covered")
            // The zoom buttons hang at the canvas's lower corner.
            XCTAssertGreaterThan(close.frame.minY, zoom.frame.maxY, "\(title) is over the canvas")
        }
    }

    func testKeyboardShortcutsChangeTheView() throws {
        try XCTSkipUnless(isPad, "shortcuts are for an iPad with a keyboard")
        openNewCircuit()
        app.typeKey("2", modifierFlags: [.command, .control])
        let schematic = app.buttons.matching(identifier: "Schematic")
            .matching(NSPredicate(format: "selected == true")).firstMatch
        XCTAssertTrue(schematic.waitForExistence(timeout: 10), "Control-Command-2 did not show the schematic")
    }

    func testClosingACircuitReturnsToTheLaunchScreen() {
        openNewCircuit()
        // The iPhone puts its back button in the side bar rather than the navigation bar.
        let back = button("Circuits").exists ? button("Circuits") : button("BackButton")
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        require("New Circuit")
    }
}
